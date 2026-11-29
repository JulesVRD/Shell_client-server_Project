#!/usr/bin/env bash
# Vérifications du contrat de lancement, sans compte ni état persistant.
#
# =============================================================================
# tests/cli.sh : TESTS DE LA LIGNE DE COMMANDE
# -----------------------------------------------------------------------------
# On lance ./rvsh avec de bons et de mauvais arguments, puis on vérifie le code
# de retour et le message affiché. Aucun réseau n'est créé : ces cas s'arrêtent
# tous avant d'ouvrir le stockage. Lancement : bash tests/cli.sh (ou make test).
# =============================================================================
set -eu    # -e : arrêter au premier échec ; -u : erreur si une variable non définie est utilisée.

project_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)   # Dossier racine du projet (le parent de tests/).
checks=0                                                     # Compteur de vérifications réussies.

# expect CODE_ATTENDU TEXTE_ATTENDU LIBELLÉ ARGUMENTS_DE_RVSH...
# Lance rvsh avec les arguments et vérifie le code de retour + la présence du texte.
expect() {
    local expected_status=$1 expected_text=$2 label=$3
    shift 3                                                  # Retire les 3 premiers arguments : "$@" ne contient plus que ceux de rvsh.
    local output status
    if output=$("$project_dir/rvsh" "$@" 2>&1); then         # 2>&1 : capture aussi la sortie d'erreur. Le if évite l'arrêt dû à set -e.
        status=0
    else
        status=$?                                            # Code de retour non nul de rvsh.
    fi
    if [[ "$status" -ne "$expected_status" || "$output" != *"$expected_text"* ]]; then   # *texte* : "contient texte".
        printf 'ÉCHEC : %s (code attendu %s, reçu %s)\n%s\n' "$label" "$expected_status" "$status" "$output" >&2
        exit 1                                               # Un échec arrête tout le test.
    fi
    checks=$((checks + 1))
    printf 'OK : %s\n' "$label"
}

expect 0 'rvsh -connect' 'aide longue' --help                                  # --help affiche l'usage, code 0.
expect 0 'rvsh -admin' 'aide courte' -h                                        # -h aussi.
expect 2 'mode manquant' 'mode obligatoire'                                    # Aucun argument : code 2.
expect 2 'mode inconnu' 'ancien mode refusé' -list localhost 9000              # Mode de l'ancien projet C : refusé.
expect 2 'mode inconnu' 'mode arbitraire refusé' commande-inconnue
expect 2 'ne prend aucun argument' 'arguments superflus aide' --help extra
expect 2 'ne prend aucun argument' 'arguments superflus admin' -admin extra
expect 2 'attend un nom' 'machine seule refusée' -connect hostroot             # Il manque l'utilisateur.
expect 2 'attend un nom' 'machine vide refusée' -connect '' alice
expect 2 'attend un nom' 'utilisateur vide refusé' -connect hostroot ''
expect 2 'attend un nom' 'arguments superflus connect' -connect hostroot alice extra
printf '%s vérifications réussies.\n' "$checks"
