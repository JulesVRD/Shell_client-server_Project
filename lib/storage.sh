# shellcheck shell=bash
# Stockage du réseau virtuel ; les opérations partagées passent par with_lock.
#
# lib/storage.sh : COUCHE DE STOCKAGE
# Tout l'état du réseau virtuel est rangé dans des fichiers sous $RVSH_DATA_DIR
# (par défaut ./data). Plusieurs terminaux lancent rvsh en même temps et lisent
# ou écrivent ces mêmes fichiers : on les protège avec un verrou exclusif (flock).
#
# Ce fichier fournit :
#   - fail, valid_name                 : utilitaires (erreur, validation des noms)
#   - with_lock                        : exécuter une fonction en tenant le verrou
#   - prepare_storage                  : créer et vérifier le dossier de données
#   - read_password, new_password_hash,
#     password_matches                 : saisie et hachage des mots de passe
#   - load_hash, write_hash            : lire et écrire le hachage d'un compte
#   - bootstrap_locked                 : création initiale de root et hostroot
#   - can_access                       : un utilisateur a-t-il le droit d'aller sur une machine ?
#   - prune_sessions, has_session      : nettoyage et recherche des sessions actives
#
# Convention de nommage : une fonction dont le nom finit par _locked doit être
# appelée via with_lock (elle suppose que le verrou est déjà pris).

# fail MESSAGE... : affiche "rvsh : MESSAGE" sur la sortie d'erreur (>&2) et renvoie 1.
#   "$*" = tous les arguments collés en une seule chaîne séparée par des espaces.
# On peut donc écrire : condition || { fail 'erreur'; return 1; }
fail() {
    printf 'rvsh : %s\n' "$*" >&2
    return 1
}

# valid_name NOM : vrai (code 0) si NOM est un nom de machine ou d'utilisateur autorisé.
#   =~ compare avec une expression régulière :
#   ^[A-Za-z]          commence par une lettre
#   [A-Za-z0-9_-]{0,31} puis 0 à 31 lettres, chiffres, _ ou -   (32 caractères au total)
#   $                  et rien après.
# Intérêt : un nom ne peut contenir ni "/", ni "..", ni espace, ni "$(...)" ;
# on peut donc l'utiliser sans risque dans un chemin de fichier.
valid_name() {
    [[ $1 =~ ^[A-Za-z][A-Za-z0-9_-]{0,31}$ ]]
}

# with_lock COMMANDE ARGS... : exécute COMMANDE en tenant le verrou exclusif.
# Le verrou porte sur le fichier data/lock, ouvert sur le descripteur 9 par
# prepare_storage ("exec 9>..."). flock agit sur ce descripteur.
# RVSH_LOCKED évite de reprendre le verrou si on le tient déjà (appels imbriqués).
with_lock() {
    # Code de retour de la commande protégée.
    local status
    # Déjà verrouillé : on exécute directement. ${VAR:-0} = 0 si VAR est vide ou non définie.
    if [[ ${RVSH_LOCKED:-0} -eq 1 ]]; then
        "$@"
        return $?
    fi
    # -x exclusif, -w 10 attend au plus 10 s, 9 = descripteur du fichier lock.
    if ! flock -x -w 10 9; then
        fail 'stockage occupé ; réessayer.'
        return 1
    fi
    # On note qu'on tient le verrou.
    RVSH_LOCKED=1
    # Exécute la commande et ses arguments tels quels.
    "$@"
    # Garde son code de retour.
    status=$?
    # On ne tient plus le verrou...
    RVSH_LOCKED=0
    # ...et on le libère (-u = unlock).
    flock -u 9
    # Renvoie le code de la commande protégée.
    return "$status"
}

# prepare_storage : vérifie les outils nécessaires, crée le dossier de données
# avec des droits privés, refuse un dossier étranger, puis ouvre le verrou.
prepare_storage() {
    local entry
    # command -v = "ce programme existe-t-il ?"
    if ! command -v flock >/dev/null; then
        fail 'flock est requis (util-linux sous Linux).'
        return 1
    fi
    if ! command -v openssl >/dev/null; then
        fail 'OpenSSL est requis pour les mots de passe.'
        return 1
    fi
    # Si la variable d'environnement n'est pas fournie, on prend ./data.
    RVSH_DATA_DIR=${RVSH_DATA_DIR:-"$RVSH_PROJECT_DIR/data"}
    # -L = lien symbolique : refusé (il pourrait pointer n'importe où).
    if [[ -L $RVSH_DATA_DIR ]]; then
        fail 'le dossier de données ne doit pas être un lien symbolique.'
        return 1
    fi
    # Tout fichier créé ensuite sera privé (droits 600 ; 700 pour les dossiers).
    umask 077
    # -p : crée si besoin, sans erreur s'il existe. -- : fin des options.
    if ! mkdir -p -- "$RVSH_DATA_DIR"; then
        return 1
    fi
    # Ne jamais changer les permissions d'un dossier existant sans rapport avec rvsh.
    # Pas de marqueur : dossier neuf, ou dossier étranger.
    if [[ ! -f $RVSH_DATA_DIR/.rvsh-data ]]; then
        # Trois motifs couvrent les noms ordinaires, .nom et ..nom, sans les entrées . et ..
        for entry in "$RVSH_DATA_DIR/"* "$RVSH_DATA_DIR/".[!.]* "$RVSH_DATA_DIR/"..?*; do
            # -L détecte aussi un lien dont la cible n'existe plus.
            if [[ -e $entry || -L $entry ]]; then
                fail 'le dossier de données existe et contient des fichiers étrangers à rvsh.'
                return 1
            fi
        done
        # ":" ne fait rien ; "> fichier" crée un fichier vide : c'est le marqueur.
        if ! : > "$RVSH_DATA_DIR/.rvsh-data"; then
            return 1
        fi
    fi
    # Dossier accessible uniquement par son propriétaire.
    if ! chmod 700 -- "$RVSH_DATA_DIR"; then
        return 1
    fi
    # Chemin absolu réel (-P résout les liens), utile au processus de notification.
    RVSH_DATA_DIR=$(cd -- "$RVSH_DATA_DIR" && pwd -P) || return 1
    # exec sans commande : ouvre data/lock sur le descripteur 9 pour tout le processus.
    if ! exec 9>"$RVSH_DATA_DIR/lock"; then
        return 1
    fi
    # Crée les sous-dossiers sous verrou.
    with_lock create_directories
}

# create_directories : crée les sous-dossiers de data/ (s'ils n'existent pas déjà).
#   users/    un dossier par compte          hosts/  un dossier par machine
#   sessions/ un fichier par connexion       inbox/  messages en attente d'affichage par session
#   mail/     messages "wall -n" en attente pour les comptes hors ligne
# Le "\" en fin de ligne continue la commande sur la ligne suivante.
create_directories() {
    mkdir -p -- "$RVSH_DATA_DIR/users" "$RVSH_DATA_DIR/hosts" \
        "$RVSH_DATA_DIR/sessions" "$RVSH_DATA_DIR/inbox" "$RVSH_DATA_DIR/mail"
}

# read_password INVITE : lit un mot de passe sans l'afficher, dans RVSH_PASSWORD.
# L'invite est écrite sur stderr pour ne pas polluer la sortie standard.
# Isole le read masqué : Ctrl-C quitte cette fonction avec le code 130.
# Le programme appelant peut alors refuser la saisie et revenir au prompt.
read_password_input() {
    trap 'printf "\n"; return 130' INT
    IFS= read -r -s RVSH_PASSWORD
}

read_password() {
    # Texte de l'invite (ex : 'Mot de passe : ').
    local label=$1
    # Variable globale qui recevra la saisie.
    RVSH_PASSWORD=''
    # Affiche l'invite, sans retour à la ligne.
    printf '%s' "$label" >&2
    # IFS= garde les espaces ; -r garde les \ ; -s masque la saisie.
    read_password_input
    # 0 si une ligne a été lue, autre chose si fin de fichier (Ctrl-D).
    local status=$?
    # Retrouve le traitement habituel pendant les commandes.
    trap 'RVSH_INTERRUPTED=1; printf "\n"' INT
    # Retour à la ligne (la touche Entrée n'a pas été affichée avec -s).
    printf '\n' >&2
    if [[ $status -ne 0 ]]; then
        unset RVSH_PASSWORD
        fail 'saisie interrompue.'
        return 1
    fi
    if [[ ! -n $RVSH_PASSWORD ]]; then
        fail 'mot de passe vide refusé.'
        return 1
    fi
}

# new_password_hash : saisie d'un nouveau mot de passe + confirmation, puis hachage.
# Résultat dans RVSH_NEW_HASH, au format "$6$sel$hachage" (SHA-512 crypt, comme /etc/shadow).
# Le sel aléatoire fait que deux comptes avec le même mot de passe ont des hachages différents.
new_password_hash() {
    local first salt
    if ! read_password 'Nouveau mot de passe : '; then
        return 1
    fi
    # Première saisie.
    first=$RVSH_PASSWORD
    if ! read_password 'Confirmation : '; then
        unset first RVSH_PASSWORD
        return 1
    fi
    # Les deux saisies diffèrent.
    if [[ $first != "$RVSH_PASSWORD" ]]; then
        # Effacement des mots de passe en clair.
        unset first RVSH_PASSWORD
        fail 'les mots de passe ne correspondent pas.'
        return 1
    fi
    # Sel aléatoire : 8 octets écrits en 16 caractères hexadécimaux.
    if ! salt=$(openssl rand -hex 8); then
        return 1
    fi
    # Le mot de passe passe par un tube (stdin), jamais en argument : il n'apparaît donc pas dans "ps".
    RVSH_NEW_HASH=$(printf '%s\n' "$first" | openssl passwd -6 -salt "$salt" -stdin)
    # Code de retour d'openssl.
    local status=$?
    unset first RVSH_PASSWORD
    # Le résultat doit commencer par $6$ (\$ = un vrai caractère $).
    if [[ $status -ne 0 || $RVSH_NEW_HASH != \$6\$* ]]; then
        fail 'hachage SHA-512 crypt indisponible dans OpenSSL.'
        return 1
    fi
}

# password_matches HACHAGE_STOCKÉ MOT_DE_PASSE : vrai si le mot de passe est le bon.
# Principe : on extrait le sel du hachage stocké, on hache le mot de passe saisi
# avec ce même sel, et on compare les deux résultats.
password_matches() {
    local stored=$1 password=$2 salt computed
    # Format inattendu : refus.
    if [[ $stored != \$6\$* ]]; then
        return 1
    fi
    # ${var#motif} supprime le PLUS COURT préfixe : on retire "$6$".
    salt=${stored#\$6\$}
    # ${var%%motif} supprime le PLUS LONG suffixe : on garde tout avant le "$" suivant (le sel).
    salt=${salt%%\$*}
    if ! computed=$(printf '%s\n' "$password" | openssl passwd -6 -salt "$salt" -stdin); then
        return 1
    fi
    # Le code de retour de la fonction est celui de ce test.
    [[ $computed == "$stored" ]]
}

# load_hash UTILISATEUR : lit le hachage du compte dans RVSH_HASH. Échoue si le compte n'existe pas.
load_hash() {
    # -f = fichier ordinaire existant.
    if [[ ! -f $RVSH_DATA_DIR/users/$1/password ]]; then
        return 1
    fi
    # Lit la première ligne du fichier.
    IFS= read -r RVSH_HASH < "$RVSH_DATA_DIR/users/$1/password"
}

# Le fichier temporaire reste dans le même dossier pour un renommage atomique.
# write_hash UTILISATEUR HACHAGE : on écrit d'abord dans password.tmp, puis on le renomme
# en password. Le renommage (mv) dans un même dossier est atomique : un lecteur voit
# l'ancien fichier ou le nouveau, jamais un fichier à moitié écrit.
# Le remplacement n'a lieu que si l'écriture du fichier temporaire a réussi.
write_hash() {
    local user=$1 hash=$2
    if ! printf '%s\n' "$hash" > "$RVSH_DATA_DIR/users/$user/password.tmp"; then
        return 1
    fi
    mv -- "$RVSH_DATA_DIR/users/$user/password.tmp" "$RVSH_DATA_DIR/users/$user/password"
}

# bootstrap_locked : premier lancement de -admin. Crée le compte root et la machine hostroot.
# Renvoie 2 si le réseau est déjà initialisé (un autre terminal a été plus rapide).
# Le fichier "initialized" est créé EN DERNIER : s'il existe, tout le reste existe aussi.
bootstrap_locked() {
    # Déjà initialisé => code 2 (cas traité dans run_admin).
    if [[ -f $RVSH_DATA_DIR/initialized ]]; then
        return 2
    fi
    # Compte root et machine hostroot.
    if ! mkdir -p -- "$RVSH_DATA_DIR/users/root" "$RVSH_DATA_DIR/hosts/hostroot"; then
        return 1
    fi
    # Mot de passe de root.
    if ! write_hash root "$RVSH_NEW_HASH"; then
        return 1
    fi
    # Fichier des droits (vide : root a accès à tout, voir can_access).
    : > "$RVSH_DATA_DIR/users/root/grants"
    # Informations finger (vides au départ).
    : > "$RVSH_DATA_DIR/users/root/info"
    # Marqueur "réseau prêt".
    : > "$RVSH_DATA_DIR/initialized"
}

# can_access UTILISATEUR MACHINE : vrai si les deux existent et que le droit est accordé.
# Le fichier users/<u>/grants contient une machine autorisée par ligne.
can_access() {
    local user=$1 host=$2
    # -d = dossier existant.
    if [[ ! -d $RVSH_DATA_DIR/users/$user || ! -d $RVSH_DATA_DIR/hosts/$host ]]; then
        return 1
    fi
    # root : toujours autorisé. Sinon on cherche la ligne exacte : -F texte littéral, -x ligne entière, -q silencieux.
    if [[ $user == root ]]; then
        return 0
    fi
    grep -Fxq -- "$host" "$RVSH_DATA_DIR/users/$user/grants"
}

# prune_sessions : supprime les sessions "fantômes".
# Chaque fichier sessions/<id> contient : utilisateur<TAB>machine<TAB>date<TAB>PID.
# Si le processus rvsh correspondant n'existe plus (terminal tué brutalement,
# kill -9...), sa session et sa boîte de réception sont supprimées.
prune_sessions() {
    local file user host stamp pid
    # Parcourt tous les fichiers de session.
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        # Dossier vide : le motif * reste tel quel, on l'ignore.
        if [[ ! -f $file ]]; then
            continue
        fi
        # Découpe la ligne selon les tabulations ($'\t' = caractère TAB).
        IFS=$'\t' read -r user host stamp pid < "$file"
        # PID invalide, ou kill -0 (simple test d'existence, n'envoie aucun signal) échoue.
        if [[ ! $pid =~ ^[0-9]+$ ]] || ! kill -0 "$pid" 2>/dev/null; then
            # ${file##*/} = nom du fichier sans le chemin (= identifiant de la session).
            rm -f -- "$RVSH_DATA_DIR/inbox/${file##*/}" "$file"
        fi
    done
}

# has_session UTILISATEUR MACHINE : vrai s'il existe au moins une session active
# correspondante. Un argument vide ('') signifie "n'importe lequel".
#   has_session alice ''   => alice est-elle connectée quelque part ?
#   has_session '' mA      => quelqu'un est-il connecté sur mA ?
has_session() {
    local wanted_user=$1 wanted_host=$2 file user host stamp pid
    # On nettoie d'abord les sessions mortes.
    prune_sessions
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        if [[ ! -f $file ]]; then
            continue
        fi
        IFS=$'\t' read -r user host stamp pid < "$file"
        # -z = chaîne vide ; correspondance trouvée.
        if [[ ( -z $wanted_user || $user == "$wanted_user" ) && ( -z $wanted_host || $host == "$wanted_host" ) ]]; then
            return 0
        fi
    done
    # Aucune session correspondante.
    return 1
}
