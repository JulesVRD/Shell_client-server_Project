# shellcheck shell=bash
# Commandes du shell virtuel. Aucune saisie ne passe par eval ou bash -c.
#
# =============================================================================
# lib/commands.sh : COMMANDES VIRTUELLES
# -----------------------------------------------------------------------------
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
# =============================================================================

# require_admin : vrai seulement si la session a été ouverte par "rvsh -admin"
# ET que l'utilisateur courant est root (après un "su alice", les commandes admin sont refusées).
require_admin() {
    [[ $RVSH_ADMIN -eq 1 && $RVSH_USER == root ]] || { fail "commande réservée à l’administrateur."; return 1; }
}

# list_hosts_locked : liste les machines (rhost et host list) = sous-dossiers de data/hosts.
list_hosts_locked() {
    local path
    for path in "$RVSH_DATA_DIR/hosts/"*; do [[ -d $path ]] && printf '%s\n' "${path##*/}"; done   # Pour chaque dossier, affiche son nom sans le chemin.
    return 0                                                # Force le code 0 (le dernier test [[ -d ]] aurait pu valoir 1).
}

# -----------------------------------------------------------------------------
# host_locked add|del MACHINE : ajoute ou supprime une machine.
# Une machine = un dossier data/hosts/<nom>.
# -----------------------------------------------------------------------------
host_locked() {
    local action=$1 host=$2
    valid_name "$host" || { fail 'nom de machine invalide (lettre puis lettres, chiffres, _ ou -, 32 caractères maximum).'; return 1; }
    case "$action" in
        add)
            [[ ! -d $RVSH_DATA_DIR/hosts/$host ]] || { fail 'machine déjà existante.'; return 1; }
            mkdir -- "$RVSH_DATA_DIR/hosts/$host"            # Création de la machine.
            ;;
        del)
            [[ $host != hostroot ]] || { fail 'hostroot ne peut pas être supprimée.'; return 1; }   # hostroot est indispensable à l'admin.
            [[ -d $RVSH_DATA_DIR/hosts/$host ]] || { fail 'machine inconnue.'; return 1; }
            ! has_session '' "$host" || { fail 'machine utilisée par une session.'; return 1; }   # Refus si quelqu'un y est connecté.
            local grants
            for grants in "$RVSH_DATA_DIR/users/"*/grants; do   # Pour chaque fichier de droits de chaque utilisateur...
                [[ -f $grants ]] || continue
                # ...awk recopie toutes les lignes différentes du nom de la machine (= supprime le droit),
                # dans un fichier temporaire qui remplace ensuite l'original.
                awk -v host="$host" '$0 != host' "$grants" > "$grants.tmp" && mv -- "$grants.tmp" "$grants" || return 1
            done
            rmdir -- "$RVSH_DATA_DIR/hosts/$host"            # Supprime le dossier (vide) de la machine.
            ;;
        *) fail 'usage : host add|del nom_machine ; host list' ;;
    esac
}

# -----------------------------------------------------------------------------
# user_locked add|del|grant|revoke|passwd UTILISATEUR [MACHINE]
# Un compte = dossier data/users/<nom> contenant password, grants et info.
# Pour add et passwd, le nouveau hachage est déjà dans RVSH_NEW_HASH (saisi par command_user).
# -----------------------------------------------------------------------------
user_locked() {
    local action=$1 user=$2 host=${3:-} path               # ${3:-} = 3e argument, ou chaîne vide s'il n'existe pas.
    valid_name "$user" || { fail "nom d’utilisateur invalide (lettre puis lettres, chiffres, _ ou -, 32 caractères maximum)."; return 1; }
    [[ $user != root ]] || { fail 'le compte root est réservé ; utiliser passwd pour son mot de passe.'; return 1; }   # On ne touche jamais root ici.
    case "$action" in
        add)
            [[ ! -d $RVSH_DATA_DIR/users/$user ]] || { fail 'utilisateur déjà existant.'; return 1; }
            mkdir -- "$RVSH_DATA_DIR/users/$user" || return 1     # Dossier du compte.
            write_hash "$user" "$RVSH_NEW_HASH" || return 1       # Mot de passe haché.
            : > "$RVSH_DATA_DIR/users/$user/grants"                # Aucun droit au départ.
            : > "$RVSH_DATA_DIR/users/$user/info"                  # Aucune information finger.
            ;;
        del)
            [[ -d $RVSH_DATA_DIR/users/$user ]] || { fail 'utilisateur inconnu.'; return 1; }
            ! has_session "$user" '' || { fail 'utilisateur connecté.'; return 1; }   # On ne supprime pas un compte connecté.
            # Supprime les fichiers du compte, ses messages en attente, puis le dossier vide.
            rm -f -- "$RVSH_DATA_DIR/users/$user/password" "$RVSH_DATA_DIR/users/$user/grants" "$RVSH_DATA_DIR/users/$user/info" "$RVSH_DATA_DIR/mail/$user"
            rmdir -- "$RVSH_DATA_DIR/users/$user"
            ;;
        grant|revoke)
            valid_name "$host" && [[ -d $RVSH_DATA_DIR/hosts/$host && -d $RVSH_DATA_DIR/users/$user ]] || { fail 'machine ou utilisateur inconnu.'; return 1; }
            path="$RVSH_DATA_DIR/users/$user/grants"
            if [[ $action == grant ]]; then
                if ! grep -Fxq -- "$host" "$path"; then printf '%s\n' "$host" >> "$path"; fi   # Ajoute la ligne seulement si elle n'y est pas déjà (pas de doublon).
            else
                ! has_session "$user" "$host" || { fail 'droit utilisé par une session active.'; return 1; }
                awk -v host="$host" '$0 != host' "$path" > "$path.tmp" && mv -- "$path.tmp" "$path"   # Retire la ligne de la machine.
            fi
            ;;
        passwd)
            [[ -d $RVSH_DATA_DIR/users/$user ]] || { fail 'utilisateur inconnu.'; return 1; }
            write_hash "$user" "$RVSH_NEW_HASH"                    # L'admin redéfinit le mot de passe (sans connaître l'ancien).
            ;;
        *) fail 'usage : user add|del|passwd nom ; user grant|revoke nom machine ; user list' ;;
    esac
}

# list_users_locked : "user list" -> un compte par ligne avec ses machines autorisées.
list_users_locked() {
    local path grants
    for path in "$RVSH_DATA_DIR/users/"*; do
        [[ -d $path ]] || continue
        grants=$(tr '\n' ' ' < "$path/grants")                         # tr remplace les retours à la ligne par des espaces : liste sur une ligne.
        [[ ${path##*/} != root ]] || grants='toutes les machines (administrateur)'   # Cas particulier de root.
        printf '%s\t%s\n' "${path##*/}" "$grants"
    done
}

# command_host ARGS... : vérifications avant host_locked / list_hosts_locked.
command_host() {
    require_admin || return 1
    if [[ $# -eq 1 && $1 == list ]]; then with_lock list_hosts_locked; return; fi   # "host list"
    [[ $# -eq 2 ]] || { fail 'usage : host add|del nom_machine ; host list'; return 1; }
    with_lock host_locked "$@"                                         # "host add X" ou "host del X"
}

# -----------------------------------------------------------------------------
# command_user ARGS... : vérifications avant user_locked.
# Point important : le mot de passe est saisi AVANT de prendre le verrou, sinon
# tous les autres terminaux seraient bloqués pendant que l'admin tape.
# -----------------------------------------------------------------------------
command_user() {
    require_admin || return 1
    if [[ $# -eq 1 && $1 == list ]]; then with_lock list_users_locked; return; fi   # "user list"
    [[ $# -ge 2 ]] || { fail 'usage : user add|del|passwd nom ; user grant|revoke nom machine ; user list'; return 1; }
    case "$1" in
        add|passwd)
            [[ $# -eq 2 ]] && valid_name "$2" && [[ $2 != root ]] || { fail 'utilisateur ou arguments invalides.'; return 1; }   # Vérifie avant de demander un mot de passe inutilement.
            # Ne pas immobiliser le stockage pendant une saisie de mot de passe.
            new_password_hash || return 1                              # Saisie + confirmation -> RVSH_NEW_HASH.
            with_lock user_locked "$@"                                 # Écriture sous verrou.
            unset RVSH_NEW_HASH
            ;;
        del)
            [[ $# -eq 2 ]] || { fail 'usage : user del utilisateur'; return 1; }
            with_lock user_locked "$@"
            ;;
        grant|revoke)
            [[ $# -eq 3 ]] || { fail 'usage : user grant|revoke utilisateur machine'; return 1; }
            with_lock user_locked "$@"
            ;;
        *) fail 'sous-commande user inconnue.' ;;
    esac
}

# finger_locked UTILISATEUR : affiche la fiche et les machines où le compte est connecté.
finger_locked() {
    local user=$1 file session_user host stamp pid
    local hosts=()
    valid_name "$user" && [[ -d $RVSH_DATA_DIR/users/$user ]] || { fail 'utilisateur inconnu.'; return 1; }
    printf 'Utilisateur : %s\n' "$user"
    if [[ -s $RVSH_DATA_DIR/users/$user/info ]]; then cat -- "$RVSH_DATA_DIR/users/$user/info"; else printf 'Aucune information complémentaire.\n'; fi
    prune_sessions
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        [[ -f $file ]] || continue
        IFS=$'\t' read -r session_user host stamp pid < "$file"
        if [[ $session_user == "$user" ]]; then hosts+=("$host"); fi
    done
    if [[ ${#hosts[@]} -eq 0 ]]; then
        printf 'Aucune connexion active.\n'
    else
        printf 'Machines connectées :\n'
        printf '%s\n' "${hosts[@]}" | sort -u                 # Une machine par ligne, sans doublons.
    fi
}

# afinger_locked UTILISATEUR TEXTE : remplace les informations finger du compte.
afinger_locked() {
    local user=$1 info=$2
    valid_name "$user" && [[ -d $RVSH_DATA_DIR/users/$user ]] || { fail 'utilisateur inconnu.'; return 1; }
    printf '%s\n' "$info" > "$RVSH_DATA_DIR/users/$user/info"          # > écrase le contenu précédent.
}

# -----------------------------------------------------------------------------
# command_su UTILISATEUR : empiler un utilisateur sur la même machine.
# exit retire cette connexion et retrouve l'identité précédente.
# su root n'est accepté que dans une session ouverte par -admin.
# -----------------------------------------------------------------------------
command_su() {
    if [[ $# -ne 1 ]] || ! valid_name "$1"; then fail 'usage : su nom_utilisateur'; return 1; fi
    [[ $1 != root || $RVSH_ADMIN -eq 1 ]] || { fail 'utiliser rvsh -admin pour le compte root.'; return 1; }
    local user=$1 stored
    with_lock load_hash "$user" || { fail 'utilisateur inconnu.'; return 1; }   # Hachage du compte cible.
    stored=$RVSH_HASH
    read_password 'Mot de passe : ' || return 1                        # Mot de passe du compte CIBLE (comme le su de Linux).
    if ! password_matches "$stored" "$RVSH_PASSWORD"; then unset RVSH_PASSWORD; fail 'authentification refusée.'; return 1; fi
    unset RVSH_PASSWORD
    with_lock authenticated_session_locked "$user" "$RVSH_HOST" "$stored"   # Vérifie encore le compte, puis empile une connexion.
}

# change_password_locked UTILISATEUR ANCIEN_HACHAGE : écrit le nouveau hachage
# seulement si le mot de passe n'a pas été modifié entre-temps par quelqu'un d'autre.
change_password_locked() {
    local user=$1 expected=$2
    load_hash "$user" && [[ $RVSH_HASH == "$expected" ]] || { fail 'compte modifié ; recommencer.'; return 1; }
    write_hash "$user" "$RVSH_NEW_HASH"
}

# -----------------------------------------------------------------------------
# command_passwd : l'utilisateur change son propre mot de passe.
# Comme il n'existe qu'un fichier password par compte, le changement vaut pour
# tout le réseau (exigence du sujet).
# -----------------------------------------------------------------------------
command_passwd() {
    [[ $# -eq 0 ]] || { fail 'usage : passwd'; return 1; }
    local stored user=$RVSH_USER
    with_lock load_hash "$user" || return 1
    stored=$RVSH_HASH
    read_password 'Mot de passe actuel : ' || return 1                 # On exige l'ancien mot de passe.
    if ! password_matches "$stored" "$RVSH_PASSWORD"; then unset RVSH_PASSWORD; fail 'authentification refusée.'; return 1; fi
    unset RVSH_PASSWORD
    new_password_hash || return 1                                      # Nouveau mot de passe + confirmation.
    if with_lock change_password_locked "$user" "$stored"; then printf 'Mot de passe modifié sur le réseau.\n'; fi
    unset RVSH_NEW_HASH
}

# -----------------------------------------------------------------------------
# write_message_locked UTILISATEUR MACHINE MESSAGE : dépose le message dans la boîte
# de CHAQUE session de UTILISATEUR sur MACHINE (il peut être connecté plusieurs fois).
# -----------------------------------------------------------------------------
write_message_locked() {
    local target_user=$1 target_host=$2 message=$3 file user host stamp pid found=0
    prune_sessions
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        [[ -f $file ]] || continue
        IFS=$'\t' read -r user host stamp pid < "$file"
        if [[ $user == "$target_user" && $host == "$target_host" ]]; then
            printf '%s@%s : %s\n' "$RVSH_USER" "$RVSH_HOST" "$message" >> "$RVSH_DATA_DIR/inbox/${file##*/}"   # "expéditeur@machine : message" ajouté à la boîte.
            found=1
        fi
    done
    [[ $found -eq 1 ]] || { fail 'destinataire non connecté sur cette machine.'; return 1; }
}

# -----------------------------------------------------------------------------
# wall_locked 0|1 MESSAGE : diffusion de l'administrateur.
#   0 = wall    : à toutes les sessions connectées.
#   1 = wall -n : en plus, ajout dans data/mail/<user> pour chaque compte hors ligne
#                 (livré à sa prochaine connexion par deliver_offline).
# -----------------------------------------------------------------------------
wall_locked() {
    local offline=$1 message=$2 file user host stamp pid path
    prune_sessions
    # Un exemplaire par session connectée ; un exemplaire différé par compte hors ligne.
    for file in "$RVSH_DATA_DIR/sessions/"*; do
        [[ -f $file ]] || continue
        printf '%s@%s [wall] : %s\n' "$RVSH_USER" "$RVSH_HOST" "$message" >> "$RVSH_DATA_DIR/inbox/${file##*/}"
    done
    if [[ $offline -eq 1 ]]; then
        for path in "$RVSH_DATA_DIR/users/"*; do                       # Pour chaque compte...
            [[ -d $path ]] || continue
            user=${path##*/}
            if ! has_session "$user" ''; then                          # ...s'il n'est connecté nulle part :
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

# -----------------------------------------------------------------------------
# dispatch_command COMMANDE "RESTE DE LA LIGNE" : aiguillage des commandes.
# words = le reste de la ligne découpé en mots (pour les commandes à arguments simples).
# Pour write, wall et afinger, on garde le message entier (espaces compris) :
# "read -r a b" met le 1er mot dans a et TOUT le reste dans b.
# -----------------------------------------------------------------------------
dispatch_command() {
    local command=$1 arguments=$2 target message user host offline=0
    local words=()
    IFS=$' \t' read -r -a words <<< "$arguments"                       # -a : découpe en tableau selon espaces/tabulations.
    case "$command" in
        history)
            [[ ${#words[@]} -eq 0 ]] || { fail 'usage : history'; return 1; }
            history                                        # Builtin Bash : affiche les commandes ajoutées par history -s.
            ;;
        help)
            [[ ${#words[@]} -eq 0 ]] || { fail 'usage : help'; return 1; }
            print_commands
            ;;
        who|rusers|rhost|exit)                                         # Commandes sans argument.
            [[ ${#words[@]} -eq 0 ]] || { fail "usage : $command"; return 1; }
            case "$command" in
                who) with_lock show_sessions_locked current ;;         # Sessions de la machine courante.
                rusers) with_lock show_sessions_locked all ;;          # Sessions de tout le réseau.
                rhost) with_lock list_hosts_locked ;;                  # Machines du réseau.
                exit) with_lock pop_session_locked ;;                  # Ferme la connexion courante.
            esac
            ;;
        rconnect)
            if [[ ${#words[@]} -ne 1 ]] || ! valid_name "${words[0]}"; then fail 'usage : rconnect nom_machine'; return 1; fi
            with_lock push_session_locked "$RVSH_USER" "${words[0]}"   # Nouvelle connexion, même utilisateur (droit vérifié dans push).
            ;;
        su) command_su "${words[@]}" ;;                                # "${words[@]}" = chaque mot comme argument séparé.
        passwd) command_passwd "${words[@]}" ;;
        host) command_host "${words[@]}" ;;
        user) command_user "${words[@]}" ;;
        finger)
            [[ ${#words[@]} -le 1 ]] || { fail 'usage : finger [utilisateur]'; return 1; }
            with_lock finger_locked "${words[0]:-$RVSH_USER}"          # Sans argument : l'utilisateur courant.
            ;;
        afinger)
            require_admin || return 1
            IFS=$' \t' read -r user message <<< "$arguments"           # 1er mot = utilisateur, reste = texte.
            [[ -n $user && -n $message ]] || { fail 'usage : afinger utilisateur informations'; return 1; }
            with_lock afinger_locked "$user" "$message"
            ;;
        write)
            IFS=$' \t' read -r target message <<< "$arguments"         # target = "user@machine", message = le reste.
            [[ $target == *@* && -n $message ]] || { fail 'usage : write utilisateur@machine message'; return 1; }   # *@* : contient un @.
            user=${target%%@*} host=${target#*@}                       # Avant le @ / après le @.
            if ! valid_name "$user" || ! valid_name "$host"; then fail 'destinataire invalide.'; return 1; fi
            with_lock write_message_locked "$user" "$host" "$message"
            ;;
        wall)
            require_admin || return 1
            IFS=$' \t' read -r target message <<< "$arguments"         # Le 1er mot est-il "-n" ?
            # Le sujet utilise aussi un tiret long : on accepte les deux écritures.
            if [[ $target == -n || $target == '–n' ]]; then offline=1; else message=$arguments; fi
            [[ -n $message ]] || { fail 'usage : wall [-n] message'; return 1; }
            with_lock wall_locked "$offline" "$message"
            ;;
        *) fail "commande virtuelle inconnue : $command (help pour l’aide)." ;;   # Tout le reste est refusé.
    esac
}
