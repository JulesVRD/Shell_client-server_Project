# LO14 : Réseau virtuel de machines en Bash

## Rapport final

Jules OUVRARD et Selyan MOUHALI

UTT · Année 2026–2027 · Décembre 2026

Version à relire avant remise

## 1. Objectif et fonctionnement général

Le projet consiste à écrire une commande Bash, `rvsh`, qui simule un réseau de machines Linux. Le mode `-admin` permet de gérer les machines, les comptes et leurs droits. Le mode `-connect machine utilisateur` ouvre une connexion après vérification du compte, du mot de passe et de l'autorisation sur la machine. Plusieurs terminaux peuvent utiliser le même réseau et échanger des messages.

Les machines et les utilisateurs sont représentés par des fichiers et des répertoires. Le programme ne crée pas de comptes sur le système Linux et ne lance pas de serveur TCP. Chaque terminal exécute son propre processus `rvsh`. Tous ces processus lisent et modifient le même dossier de données. Ce choix permet de traiter les connexions et les accès concurrents avec les outils du shell.

## 2. Organisation du programme

Le code est réparti dans un point d'entrée et trois fichiers de fonctions. La version finale conserve cette organisation et utilise des conditions et des boucles explicites pour faciliter la lecture.

| Fichier | Responsabilité |
|---|---|
| `rvsh` | Lecture des arguments, choix du mode, initialisation et authentification. |
| `lib/storage.sh` | Répertoires, mots de passe, droits d'accès et verrouillage. |
| `lib/session.sh` | Pile des connexions, saisie, nettoyage et réception des messages. |
| `lib/commands.sh` | Vérification des arguments et réalisation des commandes virtuelles. |

Le dossier de données contient `hosts/` pour les machines, `users/` pour les comptes, `sessions/` pour les connexions, `inbox/` pour leurs messages et `mail/` pour les diffusions à remettre aux comptes hors ligne. Un fichier `lock` sert au verrouillage. L'utilisateur peut choisir un autre dossier avec la variable `RVSH_DATA_DIR`.

Les instructions saisies sont séparées en un nom de commande et des arguments. Un `case` choisit la fonction correspondante. Une commande inconnue est refusée ; la ligne n'est pas transmise à un interpréteur de commandes système. Les noms de comptes et de machines sont contrôlés avant d'être utilisés dans un chemin.

<!-- pagebreak -->

## 3. Connexions, comptes et droits

Chaque terminal possède une pile décrite par trois tableaux : l'identifiant de la connexion, l'utilisateur et la machine. `rconnect` ajoute une connexion au sommet. `exit` la retire et revient au niveau précédent. Ainsi, après une connexion à A, puis à B et à C, les sorties successives ramènent sur B, sur A, puis au terminal Linux. Les connexions précédentes restent visibles tant qu'elles ne sont pas fermées.

La commande `su` utilise maintenant le même principe. Après vérification du mot de passe et du droit sur la machine courante, elle ajoute un niveau avec le nouveau compte. Un `exit` retrouve alors l'identité précédente. Un refus d'authentification ou d'accès ne modifie pas la pile.

Au premier lancement de `-admin`, le programme crée `hostroot` et le compte root. Les commandes d'administration exigent à la fois une session ouverte par `-admin` et l'identité courante root. Après un `su` vers un compte ordinaire, elles sont refusées jusqu'au retour à la connexion root. Un compte ordinaire ne peut pas ouvrir l'administration par `su root`.

Les mots de passe sont saisis sans affichage. OpenSSL calcule un hachage SHA-512 crypt avec un sel aléatoire. Le mot de passe n'est pas passé en argument au processus OpenSSL. Il existe un seul fichier de mot de passe par compte : un changement avec `passwd` vaut donc pour toutes les machines du réseau simulé.

## 4. Accès concurrents et messagerie

Les opérations sur les données partagées passent par `with_lock`. Cette fonction prend un verrou exclusif avec `flock`, exécute l'opération, puis libère le verrou en conservant son résultat. Un deuxième terminal attend au maximum dix secondes. La saisie d'un mot de passe se fait hors verrou ; les informations nécessaires sont vérifiées de nouveau avant l'écriture ou l'ouverture de la connexion.

`write` dépose une copie du message dans la boîte de chaque connexion du destinataire sur la machine indiquée. `wall` diffuse aux connexions actives. Avec `-n`, les comptes hors ligne disposent aussi d'un message dans `mail/`. Ce message est transféré à leur première connexion suivante, puis retiré de la file d'attente.

Un processus en arrière-plan consulte les boîtes toutes les 0,2 seconde. Il permet de recevoir un message sans saisir une nouvelle commande. Il ouvre son propre descripteur de verrou et utilise une prise non bloquante pour pouvoir être arrêté pendant le nettoyage.

<!-- pagebreak -->

## 5. Évolutions depuis le rapport intermédiaire

Les commandes principales étaient déjà présentes dans la version décrite en décembre. Les améliorations annoncées ont été ajoutées et vérifiées. La présentation du code a aussi été revue : les tests d'erreur et les conditions compactes sont développés en blocs plus faciles à suivre.

| Amélioration annoncée | Comportement de la version finale |
|---|---|
| Retour après `su` | Une connexion est empilée ; `exit` retrouve l'utilisateur précédent. |
| Lisibilité de `who` et `rusers` | En-tête et colonnes alignées pour le compte, la machine et la date. |
| Informations de `finger` | Liste des machines connectées sans doublons, ou indication de l'absence de connexion. |
| Annulation par Ctrl+C | La saisie est abandonnée et le prompt revient sans fermer la session. |
| Historique | Flèches haut/bas et commande `history`, dans le terminal courant. |
| Tiret long du sujet | `wall –n` est accepté en plus de `wall -n`. |

L'édition de la ligne repose sur Readline, activé par `read -e`. Les commandes complètes sont ajoutées à l'historique en mémoire. Les saisies masquées de mots de passe n'y sont pas ajoutées. Aucun fichier d'historique n'est lu ou écrit par le programme.

Le traitement de Ctrl+C a demandé une vérification particulière. Un simple piège qui pose un drapeau peut laisser `read -e` en attente. La lecture est donc isolée dans une fonction ; le piège la quitte avec le code 130. La boucle reconnaît ce résultat et reprend au prompt. Le même principe permet d'annuler une saisie masquée. Ctrl+D sur une ligne vide reste une sortie normale.

## 6. Répartition du travail

La répartition retenue dans le rapport intermédiaire est conservée. Selyan prend en charge le stockage, le verrou et les sessions, ainsi que les scénarios de test à plusieurs terminaux. Jules prend en charge le point d'entrée, les deux modes, les commandes virtuelles et les messages, ainsi que les vérifications de lancement. La documentation et les rapports sont travaillés à deux.

La lecture du code et la préparation de la démonstration concernent les deux membres du binôme. Un guide de lecture relie les fonctions aux fichiers manipulés, et un scénario de démonstration permet de suivre le comportement avec deux terminaux.

<!-- pagebreak -->

## 7. Validation

Les tests d'intégration sont écrits en Python et ouvrent de vrais pseudo-terminaux. Ils lancent le programme Bash, saisissent des commandes et vérifient les résultats. Le terminal de contrôle permet notamment de tester les touches Ctrl+C et Ctrl+D. Python intervient dans la vérification, pas dans l'exécution de `rvsh`.

La suite a été exécutée sous Linux dans un conteneur Docker, sans réseau, avec le code monté en lecture seule. Les scénarios utilisent des comptes fictifs et des répertoires temporaires. La syntaxe a également été vérifiée avec le Bash local du Mac.

| Vérification | Résultat observé |
|---|---|
| Syntaxe des scripts avec `make check` | Aucune erreur. |
| Analyse avec `make lint` | Aucun diagnostic ShellCheck. |
| Interface de lancement | 11 contrôles réussis. |
| Scénarios d'intégration | 14 scénarios réussis. |

Les scénarios couvrent l'initialisation, l'authentification, les droits, les connexions imbriquées, les retours après `su`, le changement de mot de passe, les connexions multiples, les messages immédiats et différés, les modifications concurrentes et le nettoyage des sessions. Ils vérifient aussi l'historique, les colonnes, `finger`, les touches de contrôle et le refus d'un dossier existant contenant des fichiers étrangers, y compris cachés.

Les commandes de validation et leurs sorties sont conservées dans `docs/VALIDATION-AMELIORATIONS.md`. Ces résultats concernent les scénarios exécutés sous Linux. La répétition personnelle de la démonstration par le binôme reste à effectuer avant la soutenance.

## 8. Limites et bilan

Le réseau reste une simulation sur une seule machine : tous les terminaux doivent partager le même dossier. Les sessions sont identifiées par leur PID ; la réattribution d'un ancien PID peut faire confondre une entrée ancienne avec un processus actif. Après SIGKILL, le programme tué ne peut pas se nettoyer lui-même : une opération suivante retire ses sessions mortes.

Les notifications peuvent couper visuellement une ligne en cours de saisie. Leur réception utilise une consultation périodique des fichiers, même lorsqu'aucun message n'arrive. L'historique disparaît à la fermeture du terminal et aucune autocomplétion n'est ajoutée.

Le programme réalise les commandes demandées dans les deux modes et les améliorations annoncées dans l'intermédiaire. Le projet met en pratique les scripts Bash, la manipulation de fichiers, les processus, les droits et la synchronisation. Les tests permettent de vérifier les comportements avant la démonstration ; la préparation à l'oral consiste ensuite à relier chaque commande à ses fonctions et aux données qu'elle modifie.
