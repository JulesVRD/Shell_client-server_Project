# Validation des améliorations du rapport intermédiaire

Base récupérée depuis GitHub : `cb992db7892914694a9194d26ea60ab5166efaeb`.
Branche locale : `codex/lo14-ameliorations-annoncees`.

Avant modification, la suite existante réussissait : 11 contrôles CLI et
7 scénarios d'intégration, en 5,487 secondes pour l'intégration.

## Commandes exécutées

Depuis la racine du worktree :

```bash
make check
make lint
git diff --check
docker build -t lo14-ameliorations-tests:local -f tests/Dockerfile .
docker run --rm --network none --read-only --tmpfs /tmp:rw,nosuid,nodev \
  -v /Users/selyan/Documents/Codex/2026-12-01/j-a/work/lo14-ameliorations:/project:ro \
  -w /project lo14-ameliorations-tests:local make test
```

## Résultats

Syntaxe Bash valide, ShellCheck sans diagnostic, différences sans erreur
d'espacement. La vérification de syntaxe locale utilise Bash 3.2 sur macOS ;
les scénarios fonctionnels tournent sous le Bash de l'image Linux.

Extrait de la sortie de la suite complète :

```text
11 vérifications réussies.
test_connexions_imbriquees_su_et_mot_de_passe_global ... ok
test_ctrl_c_annule_saisie_et_mot_de_passe_sans_quitter ... ok
test_dossier_existant_etranger_refuse_sans_modification ... ok
test_entree_par_tube_et_fin_de_fichier ... ok
test_historique_fleches_et_absence_de_mots_de_passe ... ok
test_initialisation_authentification_et_permissions ... ok
test_initialisation_incomplete_et_mode_sans_reseau ... ok
test_modifications_concurrentes_et_session_tuee ... ok
test_refus_droits_noms_et_suppression_en_cours ... ok
test_sessions_multiples_messages_et_livraison_differee ... ok
test_su_empilement_refus_et_retour_administrateur ... ok
test_tableaux_et_finger_connexions_actives ... ok
test_wall_tiret_long_et_message_differe_unique ... ok

Ran 13 tests in 10.275s

OK
```

## Portée de la vérification

Les terminaux de test possèdent maintenant un terminal de contrôle : les octets
Ctrl-C et Ctrl-D passent réellement par le terminal, plutôt qu'une simple
simulation de commande. Les tests vérifient l'annulation d'une ligne partielle
et d'une saisie masquée, puis la poursuite de la session.

L'historique est vérifié par les flèches haut/bas, par la commande `history`,
par l'absence des mots de passe synthétiques et par son isolation entre deux
terminaux. Aucun fichier d'historique n'est utilisé.

Les refus de `su` (mot de passe, droit et compte root), les empilements successifs,
le mélange `su`/`rconnect` et le retour aux droits administrateur sont contrôlés.
`finger` est vérifié avec plusieurs connexions sur une même machine, plusieurs
machines, un processus tué et un compte hors ligne. Les deux écritures de `wall -n`
s'appuient sur le mécanisme de livraison unique déjà testé.

Les tests utilisent des comptes synthétiques et des données temporaires dans
le conteneur. Le code hôte est monté en lecture seule et le conteneur de test
n'a pas de réseau. La répétition personnelle du binôme n'a pas été effectuée.

Les limites sur le PID, le stockage partagé et l'affichage des notifications
restent celles de la version initiale. Le rapport final n'a pas été généré.
