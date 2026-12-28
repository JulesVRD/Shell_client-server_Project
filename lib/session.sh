# shellcheck shell=bash
#
# lib/session.sh : SESSIONS ET MESSAGES
# Une "connexion" à une machine virtuelle est représentée de deux façons :
#   1. en mémoire, dans trois tableaux Bash utilisés comme une PILE :
#        RVSH_IDS[i]   identifiant de la connexion (ex : 4242-3)
#        RVSH_USERS[i] utilisateur de la connexion i
#        RVSH_HOSTS[i] machine de la connexion i
#      RVSH_DEPTH = indice du sommet de la pile (-1 = pile vide, 0 = 1re connexion...)
#   2. sur disque, dans le fichier data/sessions/<id> (lu par who/rusers/write
#      depuis les AUTRES terminaux).
#
#   rconnect = empiler (push_session_locked), exit = dépiler (pop_session_locked).
#   Exemple : A -> rconnect B -> rconnect C donne la pile [A, B, C] ; exit revient sur B.
#
# Identifiant de session : "<PID du processus rvsh>-<numéro de séquence>".
# Il est unique, même si le même utilisateur se connecte plusieurs fois.
#
# Messages : write et wall ajoutent une ligne dans data/inbox/<id>. Un processus
# fils (le "notificateur") vérifie ces fichiers toutes les 0,2 s et les affiche.

# authenticated_session_locked UTILISATEUR MACHINE HACHAGE_ATTENDU
# Ouvre une connexion (initiale ou su), en vérifiant que le hachage n'a pas changé depuis
# la saisie du mot de passe (saisie faite hors verrou : l'admin aurait pu, entre-temps,
# changer le mot de passe ou supprimer le compte).
authenticated_session_locked() {
    local user=$1 host=$2 expected=$3
    # Compte toujours présent ET hachage identique ?
    if ! load_hash "$user" || [[ $RVSH_HASH != "$expected" ]]; then
        # Sinon : refus.
        fail 'compte modifié ; recommencer la connexion.'; return 1;
    fi
    # Conserve la connexion précédente sous la nouvelle.
    push_session_locked "$user" "$host"
}

# Sessions imbriquées et réception des messages.

# current_identity : met à jour RVSH_USER et RVSH_HOST d'après le sommet de la pile.
# Ces deux variables sont utilisées partout (prompt, who, write...).
current_identity() {
    # Dans [ ], un indice de tableau est évalué comme une expression arithmétique : pas besoin de $.
    RVSH_USER=${RVSH_USERS[RVSH_DEPTH]}
    RVSH_HOST=${RVSH_HOSTS[RVSH_DEPTH]}
}

# push_session_locked UTILISATEUR MACHINE : ouvre une nouvelle connexion (empile).
# Utilisée à la connexion initiale, par rconnect et par su.
push_session_locked() {
    local user=$1 host=$2 id
    # Vérifie le droit sur la machine cible.
    if ! can_access "$user" "$host"; then
        fail "machine, utilisateur ou droit d’accès invalide."
        return 1
    fi
    # $(( )) = calcul arithmétique : compteur de connexions de ce processus.
    RVSH_SEQUENCE=$((RVSH_SEQUENCE + 1))
    # $$ = PID du processus rvsh. Ex : 4242-1, 4242-2...
    id="$$-$RVSH_SEQUENCE"
    # Enregistre la session sur disque : utilisateur, machine, date/heure de connexion, PID (séparés par des tabulations).
    if ! printf '%s\t%s\t%s\t%s\n' "$user" "$host" "$(date '+%Y-%m-%d %H:%M:%S')" "$$" > "$RVSH_DATA_DIR/sessions/$id"; then
        return 1
    fi
    # Monte d'un cran dans la pile.
    RVSH_DEPTH=$((RVSH_DEPTH + 1))
    # Mémorise l'identifiant...
    RVSH_IDS[RVSH_DEPTH]=$id
    # ...l'utilisateur...
    RVSH_USERS[RVSH_DEPTH]=$user
    # ...et la machine de cette connexion.
    RVSH_HOSTS[RVSH_DEPTH]=$host
    # Le prompt affichera maintenant user@host.
    current_identity
    # Livre les éventuels messages "wall -n" en attente.
    deliver_offline "$user" "$id"
}

# deliver_offline UTILISATEUR ID : transfère data/mail/<user> (messages wall -n
# reçus hors ligne) dans la boîte de la session, puis vide mail/<user> pour ne
# livrer ces messages qu'une seule fois.
deliver_offline() {
    local user=$1 id=$2
    # -s = fichier existant ET non vide.
    if [[ -s $RVSH_DATA_DIR/mail/$user ]]; then
        # >> ajoute à la fin du fichier.
        cat -- "$RVSH_DATA_DIR/mail/$user" >> "$RVSH_DATA_DIR/inbox/$id"
        # Vide le fichier (le message est consommé).
        : > "$RVSH_DATA_DIR/mail/$user"
    fi
}

# pop_session_locked : ferme la connexion du sommet (commande exit).
# On revient à la connexion précédente ; si la pile devient vide (RVSH_DEPTH = -1),
# la boucle de run_session s'arrête et rvsh se termine.
pop_session_locked() {
    # Identifiant de la connexion à fermer.
    local id=${RVSH_IDS[RVSH_DEPTH]}
    # Supprime son fichier de session et sa boîte de messages.
    rm -f -- "$RVSH_DATA_DIR/sessions/$id" "$RVSH_DATA_DIR/inbox/$id"
    # Retire le sommet des trois tableaux (les quotes empêchent Bash d'interpréter les [ ]).
    unset 'RVSH_IDS[RVSH_DEPTH]' 'RVSH_USERS[RVSH_DEPTH]' 'RVSH_HOSTS[RVSH_DEPTH]'
    # Descend d'un cran.
    RVSH_DEPTH=$((RVSH_DEPTH - 1))
    # S'il reste une connexion, on reprend son identité.
    if [[ $RVSH_DEPTH -ge 0 ]]; then
        current_identity
    fi
}

# cleanup_sessions_locked : ferme toutes les connexions de ce processus (dépile jusqu'au bout).
cleanup_sessions_locked() {
    while [[ $RVSH_DEPTH -ge 0 ]]; do
        pop_session_locked
    done
}

# cleanup : nettoyage de fin de programme (sortie normale, SIGTERM, terminal fermé...).
# Arrête le notificateur, puis supprime toutes les sessions encore ouvertes.
cleanup() {
    # Le notificateur a-t-il été démarré ?
    if [[ -n ${RVSH_NOTIFIER:-} ]]; then
        # Lui envoie SIGTERM (2>/dev/null masque l'erreur s'il est déjà mort).
        kill "$RVSH_NOTIFIER" 2>/dev/null
        # Attend qu'il soit vraiment terminé.
        wait "$RVSH_NOTIFIER" 2>/dev/null
        # Évite de recommencer si cleanup est rappelée.
        RVSH_NOTIFIER=''
    fi
    # Reste-t-il des connexions ? On les ferme sous verrou.
    if [[ -n ${RVSH_DATA_DIR:-} && $RVSH_DEPTH -ge 0 ]]; then
        with_lock cleanup_sessions_locked
    fi
}

# drain_messages_locked : affiche puis vide les boîtes de réception des sessions
# de CE processus (celles dont le PID enregistré est $$).
# Appelée par le notificateur en arrière-plan, et avant chaque prompt.
drain_messages_locked() {
    local file user host stamp pid id
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        if [[ ! -f $file ]]; then
            continue
        fi
        IFS=$'\t' read -r user host stamp pid < "$file"
        # Session d'un autre terminal : on passe. ($$ vaut le PID du parent, même dans un sous-shell.)
        if [[ $pid != "$$" ]]; then
            continue
        fi
        # Identifiant = nom du fichier.
        id=${file##*/}
        # Des messages attendent ?
        if [[ -s $RVSH_DATA_DIR/inbox/$id ]]; then
            printf '\nMessages pour %s@%s :\n' "$user" "$host"
            # Les affiche...
            cat -- "$RVSH_DATA_DIR/inbox/$id"
            # ...puis vide la boîte.
            : > "$RVSH_DATA_DIR/inbox/$id"
        fi
    done
}

# start_notifier : lance en arrière-plan (&) un sous-shell qui, toutes les 0,2 s,
# affiche les messages reçus. Ainsi un "write" apparaît sans que le destinataire
# ait besoin de taper une commande.
start_notifier() {
    # Réouvrir le verrou : un descripteur hérité partagerait le verrou du parent.
    (
        # Le fils ne doit pas exécuter cleanup (réservé au parent) : on retire ces pièges.
        trap - EXIT INT HUP
        # Sur SIGTERM (envoyé par cleanup) : sortie propre.
        trap 'exit 0' TERM
        # Nouveau descripteur 9, indépendant de celui du parent.
        if ! exec 9>"$RVSH_DATA_DIR/lock"; then
            exit 1
        fi
        # Tant que le processus parent existe...
        while kill -0 "$$" 2>/dev/null; do
            # Ne pas attendre un verrou dans le processus de notification : il doit
            # pouvoir s'arrêter immédiatement pendant le nettoyage du parent.
            # -n : prendre le verrou SANS attendre ; s'il est pris, on réessaiera au tour suivant.
            if flock -n 9; then
                # Affiche les messages.
                drain_messages_locked
                # Relâche le verrou.
                flock -u 9
            fi
            # Pause de 0,2 s entre deux vérifications.
            sleep 0.2
        done
    ) &
    # $! = PID du dernier processus lancé en arrière-plan.
    RVSH_NOTIFIER=$!
}

# show_sessions_locked current|all : implémente who (current) et rusers (all).
# printf réserve 32 caractères par nom (la longueur maximale autorisée).
# Le même format sert à l'en-tête et aux lignes : les colonnes restent alignées.
show_sessions_locked() {
    local scope=$1 file user host stamp pid
    # Retire d'abord les sessions mortes.
    prune_sessions
    printf '%-32s %-32s %s\n' 'UTILISATEUR' 'MACHINE' 'CONNEXION'
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        if [[ ! -f $file ]]; then
            continue
        fi
        IFS=$'\t' read -r user host stamp pid < "$file"
        # who : seulement la machine courante.
        if [[ $scope != all && $host != "$RVSH_HOST" ]]; then
            continue
        fi
        printf '%-32s %-32s %s\n' "$user" "$host" "$stamp"
    done
}

# read_command_line : lit la prochaine commande dans RVSH_LINE.
# Le return du piège quitte cette fonction si Readline reçoit Ctrl-C.
# Sans ce return, read -e peut rester en attente après l'interruption.
read_command_line() {
    trap 'printf "\n"; return 130' INT
    if [[ -t 0 ]]; then
        # -e active Readline : édition de la ligne et rappel par les flèches.
        IFS= read -e -r -p "$RVSH_USER@$RVSH_HOST > " RVSH_LINE
    else
        # Fichier ou tube : pas de prompt ni de Readline.
        IFS= read -r RVSH_LINE
    fi
}

# run_session UTILISATEUR MACHINE HACHAGE : BOUCLE PRINCIPALE DU SHELL VIRTUEL.
#   1. installe les pièges (trap) pour toujours nettoyer en sortant ;
#   2. ouvre la première connexion ;
#   3. lance le notificateur ;
#   4. boucle : afficher les messages -> afficher le prompt -> lire une ligne
#      -> séparer commande et arguments -> dispatch_command (lib/commands.sh).
#   La boucle s'arrête quand la pile est vide (dernier exit) ou sur Ctrl-D (fin de saisie).
run_session() {
    local line command arguments status
    # Pile vide, aucune connexion ouverte.
    RVSH_DEPTH=-1 RVSH_SEQUENCE=0
    # Tableaux vides.
    RVSH_IDS=() RVSH_USERS=() RVSH_HOSTS=()
    # À la fin du script, quelle qu'en soit la cause : cleanup.
    trap cleanup EXIT
    # Ctrl-C annule la saisie ; le drapeau distingue SIGINT de Ctrl-D (fin de fichier).
    trap 'RVSH_INTERRUPTED=1; printf "\n"' INT
    # SIGTERM (kill) : 128 + 15.
    trap 'exit 143' TERM
    # Terminal fermé (SIGHUP) : 128 + 1.
    trap 'exit 129' HUP
    # Première connexion.
    if ! with_lock authenticated_session_locked "$1" "$2" "$3"; then
        return 1
    fi
    # Historique privé à ce terminal, uniquement en mémoire.
    history -c
    # Affichage des messages en arrière-plan.
    start_notifier
    # Tant qu'il reste au moins une connexion.
    while [[ $RVSH_DEPTH -ge 0 ]]; do
        # Affiche les messages arrivés juste avant le prompt.
        with_lock drain_messages_locked
        RVSH_INTERRUPTED=0
        read_command_line
        status=$?
        # Pendant une commande (ex. read -s), marque simplement l'interruption.
        trap 'RVSH_INTERRUPTED=1; printf "\n"' INT
        if [[ $status -eq 130 || $RVSH_INTERRUPTED -eq 1 ]]; then
            continue
        fi
        # Ctrl-D ou fin de l'entrée : ferme les connexions.
        if [[ $status -ne 0 ]]; then
            break
        fi
        line=$RVSH_LINE
        # <<< envoie la chaîne à read : 1er mot -> command, le reste -> arguments.
        IFS=$' \t' read -r command arguments <<< "$line"
        # Ligne vide : on réaffiche le prompt.
        if [[ ! -n $command ]]; then
            continue
        fi
        # Mémorise le texte sans l'exécuter comme du Bash.
        history -s "$line"
        # Exécute la commande virtuelle (JAMAIS une commande système).
        dispatch_command "$command" "$arguments"
    done
    # Nettoyage explicite...
    cleanup
    # ...puis retrait des pièges (pour ne pas nettoyer deux fois).
    trap - EXIT INT TERM HUP
    return 0
}
