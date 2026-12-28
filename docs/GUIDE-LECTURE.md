# Comprendre et expliquer rvsh

Ce guide accompagne le code de la branche `codex/lo14-ameliorations-annoncees`.
Le rapport intermédiaire déjà rendu reste inchangé. Le rapport final sera préparé
après votre relecture et votre démonstration à deux.

## Est-ce un code adapté à LO14 ?

Le programme utilise Bash, des fichiers texte, des fonctions, des boucles,
des conditions et trois tableaux pour la pile. Ce sont les notions à maîtriser
pour expliquer le fonctionnement. Il n'y a pas de serveur réseau, de framework,
de classes ni de langage supplémentaire dans le programme exécuté.

Les passages les plus avancés sont le verrou sur un descripteur de fichier,
le processus de notification, les signaux et la saisie avec Readline. Ils ont
une raison précise : plusieurs terminaux doivent partager les données, recevoir
des messages et rester utilisables. Il faut prendre le temps de les comprendre.
Un grand nombre de commentaires ne remplace pas cette compréhension.

Python sert aux tests : il ouvre plusieurs terminaux et vérifie leur sortie.
Docker fournit un Linux pour ces tests sur le Mac. Aucun des deux ne remplace
le programme Bash demandé par le sujet.

## Dans quel ordre lire les fichiers ?

1. [rvsh](../rvsh) : les trois `source`, `main`, `run_connect` et `run_admin`.
2. [session.sh](../lib/session.sh) : les tableaux, l'empilement, `exit`, la boucle de saisie.
3. [commands.sh](../lib/commands.sh) : `dispatch_command`, puis chaque commande.
4. [storage.sh](../lib/storage.sh) : les fichiers, les droits et le verrou.
5. [tests/integration.py](../tests/integration.py) : les scénarios qui contrôlent le résultat.

Les commentaires du code expliquent les instructions. Le document
[Explications complémentaires](../Explication_Complementaires.md) développe les
choix et les exemples. Ce guide insiste sur les changements depuis l'intermédiaire.

## Les expressions Bash à savoir expliquer

| Expression | Lecture |
|---|---|
| `$1`, `$2`, `$#`, `"$@"` | Premier argument, deuxième argument, nombre d'arguments, tous les arguments gardés séparés. |
| `local x=$1` | Variable limitée à la fonction, initialisée avec son premier argument. |
| `[[ condition ]]` | Test ; son code de retour vaut zéro s'il est vrai. |
| `commande || return 1` | Si la commande échoue, quitter la fonction avec un échec. |
| `a && b` | Exécuter `b` uniquement si `a` réussit. |
| `$?` | Code de retour de la dernière commande : à copier avant d'exécuter autre chose. |
| `case ... in ... esac` | Choisir le traitement correspondant à une commande connue. |
| `"${tableau[@]}"` | Tous les éléments du tableau, chacun gardé intact. |
| `${#tableau[@]}` | Nombre d'éléments du tableau. |
| `tableau+=("$valeur")` | Ajouter un élément à la fin du tableau. |
| `unset 'tableau[indice]'` | Retirer cet élément. Les guillemets évitent une interprétation du motif par le shell. |
| `$((x + 1))` | Calcul arithmétique. |
| `$(commande)` | Récupérer la sortie d'une commande. |
| `${chemin##*/}` | Retirer tout le préfixe jusqu'au dernier `/` pour garder le nom. |
| `${valeur:-defaut}` | Employer la valeur par défaut si la variable est absente ou vide. |
| `IFS=$'\t' read -r a b c d < fichier` | Lire les quatre champs d'une ligne, séparés par des tabulations. |
| `>`, `>>`, `2>/dev/null` | Écraser, ajouter, ignorer la sortie d'erreur. |
| `: > fichier` | Créer ou vider un fichier. |
| `printf '%-32s' "$nom"` | Afficher un texte aligné à gauche dans une largeur minimale de 32 caractères. |
| `sort -u` | Trier les lignes et enlever leurs doublons. |
| `$$`, `$!` | PID du processus Bash courant ; PID du dernier processus lancé en arrière-plan. |
| `( ... ) &` | Exécuter ce bloc dans un processus en arrière-plan. |
| `exec 9> fichier` | Ouvrir le fichier sur le descripteur 9 du processus, sans lancer un autre programme. |
| `flock -x -w 10 9`, `flock -u 9` | Prendre le verrou exclusif, avec une attente maximale de dix secondes ; le libérer. |
| `trap 'instructions' SIGNAL` | Exécuter ces instructions à la réception du signal. |
| `read -s`, `read -e`, `read -p` | Saisie masquée ; édition avec Readline ; texte du prompt. |
| `history -c`, `history -s "$ligne"`, `history` | Vider l'historique en mémoire ; ajouter une commande ; afficher la liste. |

`with_lock fonction arguments` ne lance pas un programme arbitraire tapé par
l'utilisateur. Les appelants sont les fonctions du projet. `dispatch_command`
choisit explicitement laquelle appeler à partir de la commande virtuelle.

## 1. Pourquoi su peut maintenant revenir en arrière

La pile contient trois tableaux parallèles : identifiants, utilisateurs et
machines. À un même indice, les trois valeurs décrivent une connexion.
`RVSH_DEPTH` est l'indice de la connexion courante.

Avant, `su bob` réécrivait la connexion d'Alice. Maintenant :

1. `command_su` vérifie le nom, puis demande le mot de passe de Bob.
2. `authenticated_session_locked` vérifie de nouveau le compte sous verrou.
3. `push_session_locked` vérifie le droit de Bob sur la machine courante.
4. Cette fonction crée une connexion supplémentaire et monte d'un indice.
5. `exit` appelle `pop_session_locked`, retire cette connexion et descend d'un indice.
6. `current_identity` retrouve Alice et la même machine.

Exemple : `[alice@A]`, puis `[alice@A, bob@A]`, puis `exit` redonne `[alice@A]`.
Un `rconnect B` depuis Bob ajoute encore un niveau ; chaque `exit` retire
exactement un niveau. Le mot de passe refusé ou un droit absent ne crée rien.

Dans une session ouverte par `-admin`, `su alice` suspend l'accès aux commandes
administrateur : l'identité courante n'est plus root. `exit` retrouve la connexion
root déjà authentifiée. Dans une session ordinaire, `su root` reste refusé.

## 2. Comment les colonnes et finger sont construits

`show_sessions_locked` nettoie les sessions mortes, imprime l'en-tête, puis
parcourt les fichiers de connexion. `who` conserve uniquement la machine
courante ; `rusers` conserve toutes les machines.

Chaque nom est limité à 32 caractères par `valid_name`. Le format
`'%-32s %-32s %s\n'` réserve donc une colonne à l'utilisateur, une à la machine,
puis affiche la date. Les fichiers de stockage restent séparés par des tabulations :
seul l'affichage a changé. Un terminal étroit peut replier une ligne longue.

`finger_locked` affiche d'abord la fiche du compte. Il parcourt ensuite les
sessions actives et ajoute la machine de chaque session de ce compte au tableau
`hosts`. `printf` produit une ligne par élément ; `sort -u` retire les doublons.
Si le tableau est vide, le message « Aucune connexion active. » est affiché.
Les anciennes connexions ne sont pas conservées : ce n'est pas un historique
de la dernière connexion.

## 3. Pourquoi Ctrl-C ne ferme plus le programme

`read_command_line` est une petite fonction dédiée à la saisie. Elle installe
un piège pour SIGINT, le signal envoyé par Ctrl-C. Ce piège affiche une nouvelle
ligne et fait `return 130` : il quitte la fonction de lecture.

Dans `run_session`, le code de retour est copié immédiatement dans `status`.
Si ce code vaut 130, `continue` reprend la boucle et affiche un nouveau prompt.
Le texte interrompu n'est ni exécuté ni ajouté à l'historique. La pile n'a pas changé.

Un simple drapeau dans le piège ne suffisait pas : `read -e` pouvait reprendre
son attente après le signal. Isoler la lecture permet de sortir réellement de
cette attente. `read_password_input` fait la même chose pour une saisie masquée.
Son appelant refuse alors la saisie interrompue sans ouvrir de connexion.

Après la lecture, `run_session` réinstalle le traitement habituel de SIGINT
pour les commandes. Une fin de fichier ou Ctrl-D sur une ligne vide reste une
sortie normale ; `cleanup` ferme toutes les connexions et arrête le notificateur.
SIGHUP et SIGTERM ferment aussi le programme. SIGKILL ne permet pas de nettoyage
immédiat ; les consultations suivantes retirent les sessions mortes.

## 4. D'où vient l'historique

Readline est la fonction d'édition fournie par Bash ; l'option `read -e` l'active.
Au début de la session, `history -c` vide la liste en mémoire. Après une saisie
complète et non vide, `history -s "$line"` ajoute le texte de la commande.
Les flèches permettent ensuite de le rappeler. La commande virtuelle `history`
appelle le builtin Bash pour afficher la liste.

Les lectures de mots de passe utilisent `read -s` et ne passent pas par
`history -s`. Elles ne sont donc pas mémorisées. L'historique appartient au
terminal courant, même après `su`, et disparaît à la fin du processus.
Le programme n'appelle ni `history -w` ni `history -r` et n'écrit pas de fichier
d'historique. Aucun développement d'historique de type `!!` n'est ajouté.

## 5. Comment le tiret long est reconnu

La branche `wall` sépare le premier argument du message. Si ce premier argument
vaut exactement `-n` ou `–n`, `offline` prend la valeur 1. `wall_locked` utilise
alors le mécanisme de livraison différée déjà existant.

Le reste du message est conservé tel quel. Un `–n` placé au milieu du message
n'est pas une option. Un message absent est refusé pour les deux écritures.

## Carte des autres fonctions

| Fichier | Fonctions | Rôle à expliquer |
|---|---|---|
| `rvsh` | `print_usage`, `usage_error`, `main` | Vérifier le nombre d'arguments, choisir le mode et afficher l'aide. |
| `rvsh` | `authenticate`, `run_connect`, `run_admin` | Vérifier l'accès ; distinguer initialisation et connexion à un réseau existant. |
| `storage.sh` | `fail`, `valid_name` | Message d'erreur et validation des noms utilisés comme noms de fichiers. |
| `storage.sh` | `with_lock` | Protéger une opération partagée et rendre son code de retour après libération du verrou. |
| `storage.sh` | `prepare_storage`, `create_directories`, `bootstrap_locked` | Préparer les répertoires ; créer root et hostroot au premier lancement. |
| `storage.sh` | `read_password_input`, `read_password`, `new_password_hash`, `password_matches` | Saisie masquée et utilisation d'OpenSSL pour enregistrer puis vérifier un mot de passe. |
| `storage.sh` | `load_hash`, `write_hash`, `can_access` | Lire ou remplacer le mot de passe enregistré ; vérifier le droit sur une machine. |
| `storage.sh` | `prune_sessions`, `has_session` | Retirer les processus morts ; rechercher une connexion active. |
| `session.sh` | `authenticated_session_locked`, `current_identity`, `push_session_locked`, `pop_session_locked` | Contrôler et modifier la pile. |
| `session.sh` | `cleanup_sessions_locked`, `cleanup` | Fermer toutes les connexions de ce terminal et arrêter son notificateur. |
| `session.sh` | `deliver_offline`, `drain_messages_locked`, `start_notifier` | Livrer les messages différés, afficher les boîtes et les surveiller. |
| `session.sh` | `show_sessions_locked`, `read_command_line`, `run_session` | Affichage des connexions et boucle du shell virtuel. |
| `commands.sh` | `require_admin`, `host_locked`, `user_locked`, `list_hosts_locked`, `list_users_locked` | Gérer les machines, comptes et droits. |
| `commands.sh` | `command_host`, `command_user`, `command_su`, `command_passwd`, `change_password_locked` | Vérifier les arguments et séparer la saisie de l'écriture sous verrou. |
| `commands.sh` | `finger_locked`, `afinger_locked` | Afficher ou renseigner la fiche d'un compte. |
| `commands.sh` | `write_message_locked`, `wall_locked` | Déposer les messages dans les boîtes des destinataires. |
| `commands.sh` | `print_commands`, `dispatch_command` | Aide et aiguillage des seules commandes acceptées. |

## Exercice avant la soutenance

Suivez la prise en main du README avec un réseau de démonstration séparé.
Choisissez vous-mêmes des mots de passe pour les comptes de démonstration.

1. Dans deux terminaux partageant le même réseau, expliquer pourquoi les données sont visibles des deux côtés.
2. Faire A → B → C, puis revenir avec `exit`, en dessinant les tableaux après chaque commande.
3. Faire `su bob`, puis `exit`, et montrer l'identité retrouvée.
4. Essayer une connexion sans droit et expliquer pourquoi aucun niveau n'est ajouté.
5. Ouvrir deux connexions du même compte sur A et une sur B ; comparer `who`, `rusers` et `finger`.
6. Commencer `rconnect B` sans Entrée, faire Ctrl-C et expliquer pourquoi la connexion reste sur A.
7. Annuler une saisie de mot de passe avec Ctrl-C ; vérifier que le compte courant reste identique.
8. Rappeler une commande avec la flèche haut, utiliser la flèche bas puis afficher `history`.
9. Envoyer `wall –n` à un compte hors ligne ; se connecter deux fois pour constater la livraison unique.
10. Quitter avec Ctrl-D et vérifier depuis l'autre terminal que les connexions ont disparu.

Pour chaque exercice, retrouver la fonction appelée, nommer les variables qui
changent et dire quels fichiers sont lus ou écrits. Si une instruction reste
incompréhensible, la travailler avant de présenter cette partie du programme.

## Limites à connaître

Le réseau est simulé sur une seule machine avec un stockage partagé.
L'identification des processus reste fondée sur leur PID ; le code ne résout
pas le cas d'un ancien PID réattribué. Le notificateur interroge les boîtes toutes
les 0,2 seconde et un message peut couper visuellement une ligne en cours.
L'interface n'ajoute ni autocomplétion ni historique persistant.

Les tests automatiques démontrent les scénarios exécutés. La démonstration
personnelle du binôme et votre compréhension de chaque fonction restent à faire.
