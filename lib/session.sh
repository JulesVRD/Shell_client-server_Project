# shellcheck shell=bash
#
# =============================================================================
# lib/session.sh : SESSIONS ET MESSAGES
# -----------------------------------------------------------------------------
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
# =============================================================================

# -----------------------------------------------------------------------------
# authenticated_session_locked UTILISATEUR MACHINE HACHAGE_ATTENDU
# Ouvre la première connexion, en vérifiant que le hachage n'a pas changé depuis
# la saisie du mot de passe (saisie faite hors verrou : l'admin aurait pu, entre-temps,
# changer le mot de passe ou supprimer le compte).
# -----------------------------------------------------------------------------
authenticated_session_locked() {
    local user=$1 host=$2 expected=$3
    load_hash "$user" && [[ $RVSH_HASH == "$expected" ]] || {      # Compte toujours présent ET hachage identique ?
        fail 'compte modifié ; recommencer la connexion.'; return 1;   # Sinon : refus.
    }
    push_session_locked "$user" "$host"                            # Empile la première connexion.
}

# Sessions imbriquées et réception des messages.

# current_identity : met à jour RVSH_USER et RVSH_HOST d'après le sommet de la pile.
# Ces deux variables sont utilisées partout (prompt, who, write...).
current_identity() {
    RVSH_USER=${RVSH_USERS[RVSH_DEPTH]}     # Dans [ ], un indice de tableau est évalué comme une expression arithmétique : pas besoin de $.
    RVSH_HOST=${RVSH_HOSTS[RVSH_DEPTH]}
}

# -----------------------------------------------------------------------------
# push_session_locked UTILISATEUR MACHINE : ouvre une nouvelle connexion (empile).
# Utilisée à la connexion initiale et par rconnect.
# -----------------------------------------------------------------------------
push_session_locked() {
    local user=$1 host=$2 id
    can_access "$user" "$host" || { fail "machine, utilisateur ou droit d’accès invalide."; return 1; }   # Vérifie le droit sur la machine cible.
    RVSH_SEQUENCE=$((RVSH_SEQUENCE + 1))                    # $(( )) = calcul arithmétique : compteur de connexions de ce processus.
    id="$$-$RVSH_SEQUENCE"                                  # $$ = PID du processus rvsh. Ex : 4242-1, 4242-2...
    # Enregistre la session sur disque : utilisateur, machine, date/heure de connexion, PID (séparés par des tabulations).
    printf '%s\t%s\t%s\t%s\n' "$user" "$host" "$(date '+%Y-%m-%d %H:%M:%S')" "$$" > "$RVSH_DATA_DIR/sessions/$id" || return 1
    RVSH_DEPTH=$((RVSH_DEPTH + 1))                          # Monte d'un cran dans la pile.
    RVSH_IDS[RVSH_DEPTH]=$id                                # Mémorise l'identifiant...
    RVSH_USERS[RVSH_DEPTH]=$user                            # ...l'utilisateur...
    RVSH_HOSTS[RVSH_DEPTH]=$host                            # ...et la machine de cette connexion.
    current_identity                                        # Le prompt affichera maintenant user@host.
    deliver_offline "$user" "$id"                           # Livre les éventuels messages "wall -n" en attente.
}

# deliver_offline UTILISATEUR ID : transfère data/mail/<user> (messages wall -n
# reçus hors ligne) dans la boîte de la session, puis vide mail/<user> pour ne
# livrer ces messages qu'une seule fois.
deliver_offline() {
    local user=$1 id=$2
    if [[ -s $RVSH_DATA_DIR/mail/$user ]]; then             # -s = fichier existant ET non vide.
        cat -- "$RVSH_DATA_DIR/mail/$user" >> "$RVSH_DATA_DIR/inbox/$id"   # >> ajoute à la fin du fichier.
        : > "$RVSH_DATA_DIR/mail/$user"                     # Vide le fichier (le message est consommé).
    fi
}

# -----------------------------------------------------------------------------
# pop_session_locked : ferme la connexion du sommet (commande exit).
# On revient à la connexion précédente ; si la pile devient vide (RVSH_DEPTH = -1),
# la boucle de run_session s'arrête et rvsh se termine.
# -----------------------------------------------------------------------------
pop_session_locked() {
    local id=${RVSH_IDS[RVSH_DEPTH]}                                    # Identifiant de la connexion à fermer.
    rm -f -- "$RVSH_DATA_DIR/sessions/$id" "$RVSH_DATA_DIR/inbox/$id"   # Supprime son fichier de session et sa boîte de messages.
    unset 'RVSH_IDS[RVSH_DEPTH]' 'RVSH_USERS[RVSH_DEPTH]' 'RVSH_HOSTS[RVSH_DEPTH]'   # Retire le sommet des trois tableaux (les quotes empêchent Bash d'interpréter les [ ]).
    RVSH_DEPTH=$((RVSH_DEPTH - 1))                                      # Descend d'un cran.
    if [[ $RVSH_DEPTH -ge 0 ]]; then current_identity; fi               # S'il reste une connexion, on reprend son identité.
}

# cleanup_sessions_locked : ferme toutes les connexions de ce processus (dépile jusqu'au bout).
cleanup_sessions_locked() {
    while [[ $RVSH_DEPTH -ge 0 ]]; do pop_session_locked; done
}

# -----------------------------------------------------------------------------
# cleanup : nettoyage de fin de programme (sortie normale, Ctrl-C, terminal fermé...).
# Arrête le notificateur, puis supprime toutes les sessions encore ouvertes.
# -----------------------------------------------------------------------------
cleanup() {
    if [[ -n ${RVSH_NOTIFIER:-} ]]; then                    # Le notificateur a-t-il été démarré ?
        kill "$RVSH_NOTIFIER" 2>/dev/null                   # Lui envoie SIGTERM (2>/dev/null masque l'erreur s'il est déjà mort).
        wait "$RVSH_NOTIFIER" 2>/dev/null                   # Attend qu'il soit vraiment terminé.
        RVSH_NOTIFIER=''                                    # Évite de recommencer si cleanup est rappelée.
    fi
    if [[ -n ${RVSH_DATA_DIR:-} && $RVSH_DEPTH -ge 0 ]]; then with_lock cleanup_sessions_locked; fi   # Reste-t-il des connexions ? On les ferme sous verrou.
}

# -----------------------------------------------------------------------------
# drain_messages_locked : affiche puis vide les boîtes de réception des sessions
# de CE processus (celles dont le PID enregistré est $$).
# Appelée par le notificateur en arrière-plan, et avant chaque prompt.
# -----------------------------------------------------------------------------
drain_messages_locked() {
    local file user host stamp pid id
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        [[ -f $file ]] || continue
        IFS=$'\t' read -r user host stamp pid < "$file"
        [[ $pid == "$$" ]] || continue                      # Session d'un autre terminal : on passe. ($$ vaut le PID du parent, même dans un sous-shell.)
        id=${file##*/}                                      # Identifiant = nom du fichier.
        if [[ -s $RVSH_DATA_DIR/inbox/$id ]]; then          # Des messages attendent ?
            printf '\nMessages pour %s@%s :\n' "$user" "$host"
            cat -- "$RVSH_DATA_DIR/inbox/$id"               # Les affiche...
            : > "$RVSH_DATA_DIR/inbox/$id"                  # ...puis vide la boîte.
        fi
    done
}

# -----------------------------------------------------------------------------
# start_notifier : lance en arrière-plan (&) un sous-shell qui, toutes les 0,2 s,
# affiche les messages reçus. Ainsi un "write" apparaît sans que le destinataire
# ait besoin de taper une commande.
# -----------------------------------------------------------------------------
start_notifier() {
    # Réouvrir le verrou : un descripteur hérité partagerait le verrou du parent.
    (
        trap - EXIT INT HUP                                 # Le fils ne doit pas exécuter cleanup (réservé au parent) : on retire ces pièges.
        trap 'exit 0' TERM                                  # Sur SIGTERM (envoyé par cleanup) : sortie propre.
        exec 9>"$RVSH_DATA_DIR/lock" || exit 1              # Nouveau descripteur 9, indépendant de celui du parent.
        while kill -0 "$$" 2>/dev/null; do                  # Tant que le processus parent existe...
            # Ne pas attendre un verrou dans le processus de notification : il doit
            # pouvoir s'arrêter immédiatement pendant le nettoyage du parent.
            if flock -n 9; then                             # -n : prendre le verrou SANS attendre ; s'il est pris, on réessaiera au tour suivant.
                drain_messages_locked                       # Affiche les messages.
                flock -u 9                                  # Relâche le verrou.
            fi
            sleep 0.2                                       # Pause de 0,2 s entre deux vérifications.
        done
    ) &
    RVSH_NOTIFIER=$!                                        # $! = PID du dernier processus lancé en arrière-plan.
}

# -----------------------------------------------------------------------------
# show_sessions_locked current|all : implémente who (current) et rusers (all).
# Affiche "utilisateur<TAB>machine<TAB>date heure" pour chaque session active.
# -----------------------------------------------------------------------------
show_sessions_locked() {
    local scope=$1 file user host stamp pid
    prune_sessions                                          # Retire d'abord les sessions mortes.
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        [[ -f $file ]] || continue
        IFS=$'\t' read -r user host stamp pid < "$file"
        [[ $scope == all || $host == "$RVSH_HOST" ]] || continue   # who : seulement la machine courante.
        printf '%s\t%s\t%s\n' "$user" "$host" "$stamp"
    done
}

# -----------------------------------------------------------------------------
# replace_user_locked UTILISATEUR HACHAGE_ATTENDU : implémente su.
# Remplace l'utilisateur de la connexion courante, sans changer de machine.
# Choix : on ne crée PAS de nouvelle connexion (exit ne revient donc pas à l'ancien utilisateur).
# -----------------------------------------------------------------------------
replace_user_locked() {
    local user=$1 expected_hash=$2 id=${RVSH_IDS[RVSH_DEPTH]}
    if ! load_hash "$user" || [[ $RVSH_HASH != "$expected_hash" ]] || ! can_access "$user" "$RVSH_HOST"; then   # Compte inchangé et droit sur la machine courante ?
        fail 'identité ou droits modifiés ; reconnexion refusée.'; return 1;
    fi
    printf '%s\t%s\t%s\t%s\n' "$user" "$RVSH_HOST" "$(date '+%Y-%m-%d %H:%M:%S')" "$$" > "$RVSH_DATA_DIR/sessions/$id"   # Réécrit le fichier de session avec le nouvel utilisateur.
    RVSH_USERS[RVSH_DEPTH]=$user                            # Met à jour la pile...
    current_identity                                        # ...et le prompt.
    deliver_offline "$user" "$id"                           # Le nouvel utilisateur reçoit ses messages wall -n en attente.
}

# -----------------------------------------------------------------------------
# run_session UTILISATEUR MACHINE HACHAGE : BOUCLE PRINCIPALE DU SHELL VIRTUEL.
#   1. installe les pièges (trap) pour toujours nettoyer en sortant ;
#   2. ouvre la première connexion ;
#   3. lance le notificateur ;
#   4. boucle : afficher les messages -> afficher le prompt -> lire une ligne
#      -> séparer commande et arguments -> dispatch_command (lib/commands.sh).
#   La boucle s'arrête quand la pile est vide (dernier exit) ou sur Ctrl-D (fin de saisie).
# -----------------------------------------------------------------------------
run_session() {
    local line command arguments
    RVSH_DEPTH=-1 RVSH_SEQUENCE=0                           # Pile vide, aucune connexion ouverte.
    RVSH_IDS=() RVSH_USERS=() RVSH_HOSTS=()                 # Tableaux vides.
    trap cleanup EXIT                                       # À la fin du script, quelle qu'en soit la cause : cleanup.
    trap 'exit 130' INT                                     # Ctrl-C (SIGINT) : on quitte (128 + 2), ce qui déclenche le piège EXIT.
    trap 'exit 143' TERM                                    # SIGTERM (kill) : 128 + 15.
    trap 'exit 129' HUP                                     # Terminal fermé (SIGHUP) : 128 + 1.
    with_lock authenticated_session_locked "$1" "$2" "$3" || return 1   # Première connexion.
    start_notifier                                          # Affichage des messages en arrière-plan.
    while [[ $RVSH_DEPTH -ge 0 ]]; do                       # Tant qu'il reste au moins une connexion.
        with_lock drain_messages_locked                     # Affiche les messages arrivés juste avant le prompt.
        if [[ -t 0 ]]; then printf '%s@%s > ' "$RVSH_USER" "$RVSH_HOST"; fi   # -t 0 : l'entrée est un vrai terminal. Si on envoie un fichier en entrée (tests), pas de prompt.
        if ! IFS= read -r line; then break; fi              # Lit une ligne ; Ctrl-D (fin de fichier) => on sort de la boucle.
        IFS=$' \t' read -r command arguments <<< "$line"    # <<< envoie la chaîne à read : 1er mot -> command, le reste -> arguments.
        [[ -n $command ]] || continue                       # Ligne vide : on réaffiche le prompt.
        dispatch_command "$command" "$arguments"            # Exécute la commande virtuelle (JAMAIS une commande système).
    done
    cleanup                                                 # Nettoyage explicite...
    trap - EXIT INT TERM HUP                                # ...puis retrait des pièges (pour ne pas nettoyer deux fois).
    return 0
}
