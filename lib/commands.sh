# shellcheck shell=bash
# Commandes du shell virtuel. Aucune saisie ne passe par eval ou bash -c.
#
# lib/commands.sh : COMMANDES VIRTUELLES
# Point d'entrée : dispatch_command (en bas du fichier), appelée par run_session
# pour chaque ligne tapée. Elle choisit la fonction à exécuter avec un "case".
#
# Organisation :
#   - command_xxx  : vérifie les arguments, demande les mots de passe éventuels
#                    (HORS verrou), puis appelle la fonction _locked via with_lock ;
#   - xxx_locked   : fait le vrai travail sur les fichiers, verrou déjà pris.
#
# Sécurité : une commande inconnue est refusée. On n'exécute jamais la saisie
# avec eval ou bash -c : taper "ls" ou "rm -rf /" ne fait rien sur le vrai système.

# require_admin : vrai seulement si la session a été ouverte par "rvsh -admin"
# ET que l'utilisateur courant est root (après un "su alice", les commandes admin sont refusées).
require_admin() {
    if [[ $RVSH_ADMIN -ne 1 || $RVSH_USER != root ]]; then
        fail "commande réservée à l’administrateur."
        return 1
    fi
}

# list_hosts_locked : liste les machines (rhost et host list) = sous-dossiers de data/hosts.
list_hosts_locked() {
    local path
    # Pour chaque dossier, affiche son nom sans le chemin.
    for path in "$RVSH_DATA_DIR/hosts/"*; do
        if [[ -d $path ]]; then
            printf '%s\n' "${path##*/}"
        fi
    done
    # Force le code 0 (le dernier test [[ -d ]] aurait pu valoir 1).
    return 0
}

# host_locked add|del MACHINE : ajoute ou supprime une machine.
# Une machine = un dossier data/hosts/<nom>.
host_locked() {
    local action=$1 host=$2
    if ! valid_name "$host"; then
        fail 'nom de machine invalide (lettre puis lettres, chiffres, _ ou -, 32 caractères maximum).'
        return 1
    fi
    case "$action" in
        add)
            if [[ -d $RVSH_DATA_DIR/hosts/$host ]]; then
                fail 'machine déjà existante.'
                return 1
            fi
            # Création de la machine.
            mkdir -- "$RVSH_DATA_DIR/hosts/$host"
            ;;
        del)
            # hostroot est indispensable à l'admin.
            if [[ $host == hostroot ]]; then
                fail 'hostroot ne peut pas être supprimée.'
                return 1
            fi
            if [[ ! -d $RVSH_DATA_DIR/hosts/$host ]]; then
                fail 'machine inconnue.'
                return 1
            fi
            # Refus si quelqu'un y est connecté.
            if has_session '' "$host"; then
                fail 'machine utilisée par une session.'
                return 1
            fi
            local grants
            # Pour chaque fichier de droits de chaque utilisateur...
            for grants in "$RVSH_DATA_DIR/users/"*/grants; do
                if [[ ! -f $grants ]]; then
                    continue
                fi
                # ...awk recopie toutes les lignes différentes du nom de la machine (= supprime le droit),
                # dans un fichier temporaire qui remplace ensuite l'original.
                if ! awk -v host="$host" '$0 != host' "$grants" > "$grants.tmp"; then
                    return 1
                fi
                if ! mv -- "$grants.tmp" "$grants"; then
                    return 1
                fi
            done
            # Supprime le dossier (vide) de la machine.
            rmdir -- "$RVSH_DATA_DIR/hosts/$host"
            ;;
        *) fail 'usage : host add|del nom_machine ; host list' ;;
    esac
}

# user_locked add|del|grant|revoke|passwd UTILISATEUR [MACHINE]
# Un compte = dossier data/users/<nom> contenant password, grants et info.
# Pour add et passwd, le nouveau hachage est déjà dans RVSH_NEW_HASH (saisi par command_user).
user_locked() {
    # ${3:-} = 3e argument, ou chaîne vide s'il n'existe pas.
    local action=$1 user=$2 host=${3:-} path
    if ! valid_name "$user"; then
        fail "nom d’utilisateur invalide (lettre puis lettres, chiffres, _ ou -, 32 caractères maximum)."
        return 1
    fi
    # On ne touche jamais root ici.
    if [[ $user == root ]]; then
        fail 'le compte root est réservé ; utiliser passwd pour son mot de passe.'
        return 1
    fi
    case "$action" in
        add)
            if [[ -d $RVSH_DATA_DIR/users/$user ]]; then
                fail 'utilisateur déjà existant.'
                return 1
            fi
            # Dossier du compte.
            if ! mkdir -- "$RVSH_DATA_DIR/users/$user"; then
                return 1
            fi
            # Mot de passe haché.
            if ! write_hash "$user" "$RVSH_NEW_HASH"; then
                return 1
            fi
            # Aucun droit au départ.
            : > "$RVSH_DATA_DIR/users/$user/grants"
            # Aucune information finger.
            : > "$RVSH_DATA_DIR/users/$user/info"
            ;;
        del)
            if [[ ! -d $RVSH_DATA_DIR/users/$user ]]; then
                fail 'utilisateur inconnu.'
                return 1
            fi
            # On ne supprime pas un compte connecté.
            if has_session "$user" ''; then
                fail 'utilisateur connecté.'
                return 1
            fi
            # Supprime les fichiers du compte, ses messages en attente, puis le dossier vide.
            rm -f -- "$RVSH_DATA_DIR/users/$user/password" "$RVSH_DATA_DIR/users/$user/grants" "$RVSH_DATA_DIR/users/$user/info" "$RVSH_DATA_DIR/mail/$user"
            rmdir -- "$RVSH_DATA_DIR/users/$user"
            ;;
        grant|revoke)
            if ! valid_name "$host" || [[ ! -d $RVSH_DATA_DIR/hosts/$host || ! -d $RVSH_DATA_DIR/users/$user ]]; then
                fail 'machine ou utilisateur inconnu.'
                return 1
            fi
            path="$RVSH_DATA_DIR/users/$user/grants"
            if [[ $action == grant ]]; then
                # Ajoute la ligne seulement si elle n'y est pas déjà (pas de doublon).
                if ! grep -Fxq -- "$host" "$path"; then
                    printf '%s\n' "$host" >> "$path"
                fi
            else
                if has_session "$user" "$host"; then
                    fail 'droit utilisé par une session active.'
                    return 1
                fi
                # Retire la ligne de la machine.
                if ! awk -v host="$host" '$0 != host' "$path" > "$path.tmp"; then
                    return 1
                fi
                mv -- "$path.tmp" "$path"
            fi
            ;;
        passwd)
            if [[ ! -d $RVSH_DATA_DIR/users/$user ]]; then
                fail 'utilisateur inconnu.'
                return 1
            fi
            # L'admin redéfinit le mot de passe (sans connaître l'ancien).
            write_hash "$user" "$RVSH_NEW_HASH"
            ;;
        *) fail 'usage : user add|del|passwd nom ; user grant|revoke nom machine ; user list' ;;
    esac
}

# list_users_locked : "user list" -> un compte par ligne avec ses machines autorisées.
list_users_locked() {
    local path grants
    for path in "$RVSH_DATA_DIR/users/"*; do
        if [[ ! -d $path ]]; then
            continue
        fi
        # tr remplace les retours à la ligne par des espaces : liste sur une ligne.
        grants=$(tr '\n' ' ' < "$path/grants")
        # Cas particulier de root.
        if [[ ${path##*/} == root ]]; then
            grants='toutes les machines (administrateur)'
        fi
        printf '%s\t%s\n' "${path##*/}" "$grants"
    done
}

# command_host ARGS... : vérifications avant host_locked / list_hosts_locked.
command_host() {
    if ! require_admin; then
        return 1
    fi
    # "host list"
    if [[ $# -eq 1 && $1 == list ]]; then
        with_lock list_hosts_locked
        return
    fi
    if [[ $# -ne 2 ]]; then
        fail 'usage : host add|del nom_machine ; host list'
        return 1
    fi
    # "host add X" ou "host del X"
    with_lock host_locked "$@"
}

# command_user ARGS... : vérifications avant user_locked.
# Point important : le mot de passe est saisi AVANT de prendre le verrou, sinon
# tous les autres terminaux seraient bloqués pendant que l'admin tape.
command_user() {
    if ! require_admin; then
        return 1
    fi
    # "user list"
    if [[ $# -eq 1 && $1 == list ]]; then
        with_lock list_users_locked
        return
    fi
    if [[ $# -lt 2 ]]; then
        fail 'usage : user add|del|passwd nom ; user grant|revoke nom machine ; user list'
        return 1
    fi
    case "$1" in
        add|passwd)
            # Vérifie avant de demander un mot de passe inutilement.
            if [[ $# -ne 2 ]]; then
                fail 'utilisateur ou arguments invalides.'
                return 1
            fi
            if ! valid_name "$2" || [[ $2 == root ]]; then
                fail 'utilisateur ou arguments invalides.'
                return 1
            fi
            # Ne pas immobiliser le stockage pendant une saisie de mot de passe.
            # Saisie + confirmation -> RVSH_NEW_HASH.
            if ! new_password_hash; then
                return 1
            fi
            # Écriture sous verrou.
            with_lock user_locked "$@"
            unset RVSH_NEW_HASH
            ;;
        del)
            if [[ $# -ne 2 ]]; then
                fail 'usage : user del utilisateur'
                return 1
            fi
            with_lock user_locked "$@"
            ;;
        grant|revoke)
            if [[ $# -ne 3 ]]; then
                fail 'usage : user grant|revoke utilisateur machine'
                return 1
            fi
            with_lock user_locked "$@"
            ;;
        *) fail 'sous-commande user inconnue.' ;;
    esac
}

# finger_locked UTILISATEUR : affiche la fiche et les machines où le compte est connecté.
finger_locked() {
    local user=$1 file session_user host stamp pid
    local hosts=()
    if ! valid_name "$user" || [[ ! -d $RVSH_DATA_DIR/users/$user ]]; then
        fail 'utilisateur inconnu.'
        return 1
    fi
    printf 'Utilisateur : %s\n' "$user"
    if [[ -s $RVSH_DATA_DIR/users/$user/info ]]; then
        cat -- "$RVSH_DATA_DIR/users/$user/info"
    else
        printf 'Aucune information complémentaire.\n'
    fi
    prune_sessions
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        if [[ ! -f $file ]]; then
            continue
        fi
        IFS=$'\t' read -r session_user host stamp pid < "$file"
        if [[ $session_user == "$user" ]]; then
            hosts+=("$host")
        fi
    done
    if [[ ${#hosts[@]} -eq 0 ]]; then
        printf 'Aucune connexion active.\n'
    else
        printf 'Machines connectées :\n'
        # Une machine par ligne, sans doublons.
        printf '%s\n' "${hosts[@]}" | sort -u
    fi
}

# afinger_locked UTILISATEUR TEXTE : remplace les informations finger du compte.
afinger_locked() {
    local user=$1 info=$2
    if ! valid_name "$user" || [[ ! -d $RVSH_DATA_DIR/users/$user ]]; then
        fail 'utilisateur inconnu.'
        return 1
    fi
    # > écrase le contenu précédent.
    printf '%s\n' "$info" > "$RVSH_DATA_DIR/users/$user/info"
}

# command_su UTILISATEUR : empiler un utilisateur sur la même machine.
# exit retire cette connexion et retrouve l'identité précédente.
# su root n'est accepté que dans une session ouverte par -admin.
command_su() {
    if [[ $# -ne 1 ]] || ! valid_name "$1"; then
        fail 'usage : su nom_utilisateur'
        return 1
    fi
    if [[ $1 == root && $RVSH_ADMIN -ne 1 ]]; then
        fail 'utiliser rvsh -admin pour le compte root.'
        return 1
    fi
    local user=$1 stored
    # Hachage du compte cible.
    if ! with_lock load_hash "$user"; then
        fail 'utilisateur inconnu.'
        return 1
    fi
    stored=$RVSH_HASH
    # Mot de passe du compte CIBLE (comme le su de Linux).
    if ! read_password 'Mot de passe : '; then
        return 1
    fi
    if ! password_matches "$stored" "$RVSH_PASSWORD"; then
        unset RVSH_PASSWORD
        fail 'authentification refusée.'
        return 1
    fi
    unset RVSH_PASSWORD
    # Vérifie encore le compte, puis empile une connexion.
    with_lock authenticated_session_locked "$user" "$RVSH_HOST" "$stored"
}

# change_password_locked UTILISATEUR ANCIEN_HACHAGE : écrit le nouveau hachage
# seulement si le mot de passe n'a pas été modifié entre-temps par quelqu'un d'autre.
change_password_locked() {
    local user=$1 expected=$2
    if ! load_hash "$user" || [[ $RVSH_HASH != "$expected" ]]; then
        fail 'compte modifié ; recommencer.'
        return 1
    fi
    write_hash "$user" "$RVSH_NEW_HASH"
}

# command_passwd : l'utilisateur change son propre mot de passe.
# Comme il n'existe qu'un fichier password par compte, le changement vaut pour
# tout le réseau (exigence du sujet).
command_passwd() {
    if [[ $# -ne 0 ]]; then
        fail 'usage : passwd'
        return 1
    fi
    local stored user=$RVSH_USER
    if ! with_lock load_hash "$user"; then
        return 1
    fi
    stored=$RVSH_HASH
    # On exige l'ancien mot de passe.
    if ! read_password 'Mot de passe actuel : '; then
        return 1
    fi
    if ! password_matches "$stored" "$RVSH_PASSWORD"; then
        unset RVSH_PASSWORD
        fail 'authentification refusée.'
        return 1
    fi
    unset RVSH_PASSWORD
    # Nouveau mot de passe + confirmation.
    if ! new_password_hash; then
        return 1
    fi
    if with_lock change_password_locked "$user" "$stored"; then
        printf 'Mot de passe modifié sur le réseau.\n'
    fi
    unset RVSH_NEW_HASH
}

# write_message_locked UTILISATEUR MACHINE MESSAGE : dépose le message dans la boîte
# de CHAQUE session de UTILISATEUR sur MACHINE (il peut être connecté plusieurs fois).
write_message_locked() {
    local target_user=$1 target_host=$2 message=$3 file user host stamp pid found=0
    prune_sessions
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        if [[ ! -f $file ]]; then
            continue
        fi
        IFS=$'\t' read -r user host stamp pid < "$file"
        if [[ $user == "$target_user" && $host == "$target_host" ]]; then
            # "expéditeur@machine : message" ajouté à la boîte.
            printf '%s@%s : %s\n' "$RVSH_USER" "$RVSH_HOST" "$message" >> "$RVSH_DATA_DIR/inbox/${file##*/}"
            found=1
        fi
    done
    if [[ $found -ne 1 ]]; then
        fail 'destinataire non connecté sur cette machine.'
        return 1
    fi
}

# wall_locked 0|1 MESSAGE : diffusion de l'administrateur.
#   0 = wall    : à toutes les sessions connectées.
#   1 = wall -n : en plus, ajout dans data/mail/<user> pour chaque compte hors ligne
#                 (livré à sa prochaine connexion par deliver_offline).
wall_locked() {
    local offline=$1 message=$2 file user host stamp pid path
    prune_sessions
    # Un exemplaire par session connectée ; un exemplaire différé par compte hors ligne.
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        if [[ ! -f $file ]]; then
            continue
        fi
        printf '%s@%s [wall] : %s\n' "$RVSH_USER" "$RVSH_HOST" "$message" >> "$RVSH_DATA_DIR/inbox/${file##*/}"
    done
    if [[ $offline -eq 1 ]]; then
        # Pour chaque compte...
        for path in "$RVSH_DATA_DIR/users/"*; do
            if [[ ! -d $path ]]; then
                continue
            fi
            user=${path##*/}
            # ...s'il n'est connecté nulle part :
            if ! has_session "$user" ''; then
                printf '%s@%s [wall -n] : %s\n' "$RVSH_USER" "$RVSH_HOST" "$message" >> "$RVSH_DATA_DIR/mail/$user"
            fi
        done
    fi
}

# print_commands : texte de la commande help (here-document, voir print_usage dans rvsh).
print_commands() {
    cat <<'HELP'
who | rusers | rhost | rconnect machine | su utilisateur | passwd
finger [utilisateur] | write utilisateur@machine message | history | exit | help
Administration (root) :
  host add|del machine ; host list
  user add|del|passwd utilisateur ; user list
  user grant|revoke utilisateur machine
  afinger utilisateur informations
  wall message ; wall -n message
Les noms ne contiennent pas d’espaces ; les messages peuvent en contenir.
HELP
}

# dispatch_command COMMANDE "RESTE DE LA LIGNE" : aiguillage des commandes.
# words = le reste de la ligne découpé en mots (pour les commandes à arguments simples).
# Pour write, wall et afinger, on garde le message entier (espaces compris) :
# "read -r a b" met le 1er mot dans a et TOUT le reste dans b.
dispatch_command() {
    local command=$1 arguments=$2 target message user host offline=0
    local words=()
    # -a : découpe en tableau selon espaces/tabulations.
    IFS=$' \t' read -r -a words <<< "$arguments"
    case "$command" in
        history)
            if [[ ${#words[@]} -ne 0 ]]; then
                fail 'usage : history'
                return 1
            fi
            # Builtin Bash : affiche les commandes ajoutées par history -s.
            history
            ;;
        help)
            if [[ ${#words[@]} -ne 0 ]]; then
                fail 'usage : help'
                return 1
            fi
            print_commands
            ;;
        # Commandes sans argument.
        who|rusers|rhost|exit)
            if [[ ${#words[@]} -ne 0 ]]; then
                fail "usage : $command"
                return 1
            fi
            case "$command" in
                # Sessions de la machine courante.
                who) with_lock show_sessions_locked current ;;
                # Sessions de tout le réseau.
                rusers) with_lock show_sessions_locked all ;;
                # Machines du réseau.
                rhost) with_lock list_hosts_locked ;;
                # Ferme la connexion courante.
                exit) with_lock pop_session_locked ;;
            esac
            ;;
        rconnect)
            if [[ ${#words[@]} -ne 1 ]] || ! valid_name "${words[0]}"; then
                fail 'usage : rconnect nom_machine'
                return 1
            fi
            # Nouvelle connexion, même utilisateur (droit vérifié dans push).
            with_lock push_session_locked "$RVSH_USER" "${words[0]}"
            ;;
        # "${words[@]}" = chaque mot comme argument séparé.
        su) command_su "${words[@]}" ;;
        passwd) command_passwd "${words[@]}" ;;
        host) command_host "${words[@]}" ;;
        user) command_user "${words[@]}" ;;
        finger)
            if [[ ${#words[@]} -gt 1 ]]; then
                fail 'usage : finger [utilisateur]'
                return 1
            fi
            # Sans argument : l'utilisateur courant.
            with_lock finger_locked "${words[0]:-$RVSH_USER}"
            ;;
        afinger)
            if ! require_admin; then
                return 1
            fi
            # 1er mot = utilisateur, reste = texte.
            IFS=$' \t' read -r user message <<< "$arguments"
            if [[ -z $user || -z $message ]]; then
                fail 'usage : afinger utilisateur informations'
                return 1
            fi
            with_lock afinger_locked "$user" "$message"
            ;;
        write)
            # target = "user@machine", message = le reste.
            IFS=$' \t' read -r target message <<< "$arguments"
            # *@* : contient un @.
            if [[ $target != *@* || -z $message ]]; then
                fail 'usage : write utilisateur@machine message'
                return 1
            fi
            # Avant le @ / après le @.
            user=${target%%@*} host=${target#*@}
            if ! valid_name "$user" || ! valid_name "$host"; then
                fail 'destinataire invalide.'
                return 1
            fi
            with_lock write_message_locked "$user" "$host" "$message"
            ;;
        wall)
            if ! require_admin; then
                return 1
            fi
            # Le 1er mot est-il "-n" ?
            IFS=$' \t' read -r target message <<< "$arguments"
            # Le sujet utilise aussi un tiret long : on accepte les deux écritures.
            if [[ $target == -n || $target == '–n' ]]; then
                offline=1
            else
                message=$arguments
            fi
            if [[ ! -n $message ]]; then
                fail 'usage : wall [-n] message'
                return 1
            fi
            with_lock wall_locked "$offline" "$message"
            ;;
        # Tout le reste est refusé.
        *) fail "commande virtuelle inconnue : $command (help pour l’aide)." ;;
    esac
}
