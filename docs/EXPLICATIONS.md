# Explications complémentaires — projet `rvsh`

> Document d'étude pour comprendre le projet et les améliorations du rapport intermédiaire.
> À utiliser pour préparer le rapport final et la soutenance de janvier 2027.
> Les explications **ligne par ligne** sont directement dans le code, sous forme de
> commentaires. Ce document donne la vue d'ensemble, les raisons des choix et le mode d'emploi.

**Sommaire**

1. [Comment le projet a été construit : choix, raisons, alternatives](#1-comment-le-projet-a-été-construit)
2. [Ce que contient chaque dossier et chaque fichier](#2-ce-que-contient-chaque-dossier-et-chaque-fichier)
3. [Le code expliqué : syntaxe Bash et raisonnement](#3-le-code-expliqué)
4. [Utiliser, tester et faire la démo](#4-utiliser-tester-et-faire-la-démo)
5. [Limites, améliorations possibles et questions probables du jury](#5-limites-améliorations-et-questions-probables)

---

## 1. Comment le projet a été construit

### 1.1 Le problème posé

Le sujet demande une commande `rvsh` **écrite en Bash**, qui simule un réseau de machines :

- `rvsh -connect machine utilisateur` : se connecter à une machine virtuelle ;
- `rvsh -admin` : administrer le réseau (machines, comptes, droits, messages).

Il faut donc résoudre quatre problèmes :

| Problème | Question concrète |
|---|---|
| **Représenter** le réseau | Où sont stockés les machines, les comptes, les droits, les mots de passe ? |
| **Partager** l'état entre terminaux | Si Alice est connectée dans le terminal 2, comment le terminal 1 le sait-il (`who`, `rusers`) ? |
| **Communiquer** | Comment un `write` du terminal 1 s'affiche-t-il dans le terminal 2 ? |
| **Sécuriser** | Mots de passe, droits d'accès, et empêcher l'utilisateur d'exécuter de vraies commandes. |

### 1.2 Vue d'ensemble de l'architecture

```
 Terminal 1                 Terminal 2                 Terminal 3
 ./rvsh -admin              ./rvsh -connect mA alice   ./rvsh -connect mA bob
      │                          │                          │
      ▼                          ▼                          ▼
 ┌──────────────────────── processus rvsh (un par terminal) ─────────────────┐
 │  rvsh            : arguments + authentification                           │
 │  lib/session.sh  : pile de connexions, boucle du prompt, notificateur     │
 │  lib/commands.sh : who, write, host, user, wall...                        │
 │  lib/storage.sh  : fichiers, verrou flock, mots de passe                  │
 └───────────────────────────────┬───────────────────────────────────────────┘
                                 │  verrou exclusif (flock sur data/lock)
                                 ▼
                     data/  (état partagé, sur disque)
                     ├── hosts/      machines
                     ├── users/      comptes, mots de passe, droits, infos finger
                     ├── sessions/   qui est connecté où (un fichier par connexion)
                     ├── inbox/      messages à afficher (un fichier par connexion)
                     └── mail/       messages wall -n en attente (un fichier par compte)
```

**Idée clé :** il n'y a **pas de serveur**. Chaque terminal lance son propre processus
`rvsh`, et tous ces processus se « parlent » à travers des **fichiers partagés**
dans `data/`. Le verrou `flock` évite que deux processus modifient les fichiers en même temps.

### 1.3 Les choix, leurs raisons et les alternatives écartées

#### Choix 1 — Bash pur, sans `eval` ; Python seulement pour les tests

- **Pourquoi :** le sujet impose Bash. Python sert seulement aux tests, qui ont besoin
  de simuler plusieurs terminaux en même temps (module `pty`), ce qui serait très pénible en Bash.
- **Alternative écartée :** des tests avec `expect` (outil Tcl). Il aurait fallu
  l'installer, et il est moins lisible.

#### Choix 2 — Un exécutable et trois bibliothèques

- **Pourquoi :** chaque fichier a une seule responsabilité (stockage, sessions,
  commandes). C'est plus facile à lire, à tester et à se répartir en binôme.
- **Alternative écartée :** un seul gros script de 600 lignes, difficile à parcourir.

#### Choix 3 — Une simulation sur une seule machine Linux

Les « machines virtuelles » sont de simples **dossiers** (`data/hosts/machineA`), et les
« utilisateurs » de simples dossiers dans `data/users/`.

| Alternative | Pourquoi elle a été écartée |
|---|---|
| Créer de vrais comptes Linux (`useradd`) | Il faut être root, cela modifie le système, c'est risqué et pas portable. |
| Lancer de vraies VM ou des conteneurs Docker | Très lourd, hors sujet : le sujet parle d'un réseau **virtuel**. |
| Un vrai réseau client/serveur TCP (`nc`, `socat`) | Beaucoup plus complexe (protocole, serveur toujours actif) pour un gain nul face au sujet. C'était d'ailleurs l'esprit de l'**ancien** sujet (serveur d'archives en C). |

**Conséquence :** tous les terminaux doivent être sur le **même ordinateur** et utiliser
le **même dossier `data/`**. C'est une limite connue et assumée.

#### Choix 4 — Une arborescence de petits fichiers plutôt qu'un gros fichier texte

```
data/users/alice/password   ← hachage
data/users/alice/grants     ← une machine autorisée par ligne
data/users/alice/info       ← texte affiché par finger
```

- **Pourquoi :**
  - modifier un mot de passe revient à réécrire **un seul petit fichier** ;
  - créer ou supprimer une machine revient à `mkdir` / `rmdir` ;
  - tester l'existence d'un compte revient à `[[ -d users/alice ]]` ;
  - il n'y a pas besoin de « parser » une ligne du type `alice:hash:mA,mB:info`.
- **Alternative écartée :** un fichier unique `users.txt` façon `/etc/passwd`. Chaque
  modification obligerait à le réécrire entièrement avec `sed`/`awk`, avec un risque de
  corruption si deux terminaux le font en même temps, et des problèmes si un champ contient
  le séparateur `:`.
- **Autre alternative écartée :** SQLite. Ce n'est plus du Bash pur et il faut une dépendance en plus.

#### Choix 5 — Un verrou exclusif avec `flock`

Plusieurs terminaux lisent et écrivent les mêmes fichiers. Sans protection, deux
`user grant` simultanés sur le même compte pourraient perdre une ligne : les deux
lisent, puis les deux réécrivent.

- **Solution :** toute lecture ou écriture de l'état partagé passe par `with_lock`. Cette
  fonction prend un verrou exclusif sur `data/lock` (`flock -x`), exécute l'opération, puis
  libère le verrou.
- **Pourquoi `flock` :** c'est l'outil standard Linux (paquet util-linux). Le verrou est
  libéré **automatiquement** par le noyau si le processus meurt, donc pas de verrou bloqué
  pour toujours.
- **Alternative écartée :** un verrou « maison » avec `mkdir data/lock.d`. Il est atomique,
  mais s'il reste après un crash, il faut le supprimer à la main.
- **Raffinement important :** les **mots de passe sont saisis hors verrou**. Si l'admin
  met deux minutes à taper un mot de passe, les autres terminaux ne sont pas bloqués. En
  contrepartie, juste avant d'écrire, on **revérifie** sous verrou que rien n'a changé
  (fonctions `authenticated_session_locked` (connexion et `su`), `change_password_locked`).
  Cette technique s'appelle la **concurrence optimiste**.
- **Convention de nommage :** toute fonction dont le nom finit par `_locked` suppose que
  le verrou est déjà pris. On l'appelle toujours via `with_lock nom_locked ...`.

#### Choix 6 — Des mots de passe hachés en SHA-512 crypt avec un sel

- Le format est `$6$<sel>$<hachage>` : c'est **le même format que `/etc/shadow`** sous Linux.
- Il est calculé par `openssl passwd -6`. Le **sel** aléatoire (`openssl rand -hex 8`) fait
  que deux comptes avec le même mot de passe ont des hachages différents.
- **Pour vérifier un mot de passe :** on lit le sel dans le hachage stocké, on hache le mot
  de passe saisi avec ce sel, puis on compare les deux résultats.
- La saisie est masquée (`read -s`). Le mot de passe passe par un tube (`printf | openssl ... -stdin`),
  **jamais en argument**, sinon il serait visible dans `ps`. Il est effacé (`unset`) dès qu'il ne sert plus.

| Alternative | Pourquoi elle a été écartée |
|---|---|
| Mots de passe en clair | Inacceptable. |
| `sha256sum` sans sel | Vulnérable aux tables précalculées, et deux mots de passe identiques donnent le même hachage. |
| `mkpasswd` (paquet whois) | Pas installé par défaut ; `openssl` est partout. |

- **Pas de mot de passe root par défaut :** il est choisi au premier `rvsh -admin`.

#### Choix 7 — Les sessions : un fichier par connexion et une pile en mémoire

- **Sur disque :** `data/sessions/<PID>-<n>` contient `utilisateur<TAB>machine<TAB>date<TAB>PID`.
  `who` et `rusers` lisent simplement ces fichiers. L'identifiant combine le PID du
  processus rvsh et un compteur. Il est donc **unique** même si Alice se connecte deux fois
  sur la même machine, ce qui était une exigence du sujet.
- **En mémoire :** trois tableaux (`RVSH_IDS`, `RVSH_USERS`, `RVSH_HOSTS`) forment une **pile** :

  ```
  connexion sur A          rconnect B            rconnect C            exit            exit
  ┌───┐                    ┌───┐                 ┌───┐                 ┌───┐           ┌───┐
  │ A │ ← sommet           │ B │ ← sommet        │ C │ ← sommet        │ B │ ← sommet  │ A │
  └───┘                    │ A │                 │ B │                 │ A │           └───┘
                           └───┘                 │ A │                 └───┘
                                                 └───┘
  ```

  C'est exactement le comportement demandé (« exit sort de C et revient sur B »).
  A et B restent visibles dans `rusers` tant qu'on ne les a pas quittées, comme une vraie
  connexion SSH imbriquée.
- **Sessions fantômes :** si un terminal est tué brutalement (`kill -9`, fenêtre fermée), son
  fichier de session reste. `prune_sessions` teste alors si le PID existe encore
  (`kill -0 PID`) et supprime les sessions mortes avant chaque `who`, `rusers`, `write` ou `wall`.
- **Alternative écartée :** un fichier unique `connectes.txt`. Il faudrait le réécrire à
  chaque connexion ou déconnexion, ce qui augmente le risque de conflit.

#### Choix 8 — Des messages livrés par boîte de réception et un processus de notification

Problème : quand Alice attend au prompt (`read`), son processus est bloqué. Comment
afficher un message **sans qu'elle tape quoi que ce soit** ?

- **Solution retenue :**
  1. `write alice@machineA salut` ajoute une ligne dans `data/inbox/<id de chaque session d'Alice sur machineA>` ;
  2. chaque rvsh lance en arrière-plan (`( ... ) &`) un petit **processus de notification** ;
  3. toutes les 0,2 s, ce processus lit les boîtes de son terminal, les affiche et les vide.

| Alternative | Pourquoi elle a été écartée |
|---|---|
| Afficher les messages seulement au prompt suivant | Simple, mais le destinataire ne voit rien tant qu'il ne tape pas Entrée. Ce mécanisme est quand même gardé en plus : `drain_messages_locked` est aussi appelée avant chaque prompt. |
| Écrire directement dans le terminal du destinataire (`/dev/pts/N`), comme le vrai `write` | Demande de connaître et d'avoir le droit d'écrire sur ce terminal, et c'est fragile. |
| Tubes nommés (FIFO, `mkfifo`) | Un écrivain bloque si personne ne lit, et c'est délicat avec plusieurs sessions. |
| Signaux (`kill -USR1`) pour réveiller le destinataire | Plus complexe, et `read` interrompu par un signal oblige à gérer la reprise de saisie. |

- **wall -n :** pour chaque compte **connecté nulle part**, le message est ajouté à
  `data/mail/<user>`. À la prochaine connexion, `deliver_offline` le déplace dans la boîte
  de la session, puis vide `mail/<user>`. Le message est donc livré **une seule fois**.

#### Choix 9 — La sécurité de la saisie

- **Aucun `eval`, aucun `bash -c` :** la ligne tapée est découpée en mots, et un `case`
  choisit une fonction connue. Taper `ls` ou `rm -rf /` affiche « commande virtuelle inconnue ».
- **Noms validés par une expression régulière** (`valid_name`) : une lettre, puis lettres,
  chiffres, `_` ou `-`, 32 caractères au maximum. Comme les noms servent de chemins de
  fichiers, cela empêche les noms `../../etc` ou `$(rm ...)`.
- **Données privées :** `umask 077`, dossier en `700`, fichiers en `600`.
- **Protection du dossier de données :** rvsh refuse un dossier de données qui est un lien
  symbolique, ou un dossier non vide qui ne contient pas le marqueur `.rvsh-data`. Si
  quelqu'un se trompe de `RVSH_DATA_DIR`, rvsh ne modifie donc pas ses fichiers.

#### Choix 10 — Les règles de fonctionnement retenues (interprétations du sujet)

| Règle | Raison |
|---|---|
| `hostroot` et le compte `root` sont créés au premier `-admin` | Le sujet dit que `hostroot` existe « dès le début ». |
| `root` se connecte uniquement par `rvsh -admin` | Le sujet réserve l'administration à ce mode, protégé par mot de passe. |
| `su root` est refusé hors d'une session admin | Sinon, `su` deviendrait une porte dérobée vers l'administration. |
| Après `su alice` dans une session admin, les commandes admin sont refusées | `require_admin` vérifie **les deux** conditions : session `-admin` ET utilisateur `root`. |
| `su` **empile** une connexion sur la même machine | L’identité précédente est conservée ; `exit` la retrouve, comme annoncé dans le rapport intermédiaire. |
| On ne peut pas supprimer une machine ou un compte en cours d'utilisation | Évite les sessions « orphelines » (connecté sur une machine qui n'existe plus). |
| `write` envoie le message à **toutes** les sessions du destinataire sur la machine visée | Cohérent avec « un utilisateur peut se connecter plusieurs fois ». |
| `passwd` modifie l'unique fichier `password` du compte | Le changement vaut donc « sur l'ensemble du réseau », comme demandé. |
| Codes de retour : 0 = succès, 1 = refus, 2 = mauvais arguments | Convention Unix. |
| Une fin de session par `exit`, Ctrl-D, fermeture du terminal ou SIGTERM nettoie les sessions ; Ctrl-C annule seulement la saisie | Grâce aux `trap` (voir §3). Après `kill -9`, c'est `prune_sessions` qui s'en charge. |

---

## 2. Ce que contient chaque dossier et chaque fichier

```
Shell_client-server_Project/
├── rvsh                       ← LE programme (exécutable)
├── lib/
│   ├── storage.sh             ← stockage, verrou, mots de passe, droits
│   ├── session.sh             ← pile de connexions, boucle du prompt, messages
│   └── commands.sh            ← toutes les commandes virtuelles
├── tests/
│   ├── cli.sh                 ← tests des arguments de la ligne de commande
│   ├── integration.py         ← scénarios complets avec plusieurs terminaux simulés
│   └── Dockerfile             ← environnement Linux minimal pour lancer les tests
├── docs/
│   ├── LO14-Projet-2026-2027.pdf   ← sujet officiel
│   ├── CAHIER-DES-CHARGES.md       ← exigences reformulées + choix retenus
│   ├── VALIDATION.md               ← preuves de tests réalisés par Selyan
│   └── REPRISE.md                  ← branches Git et historique (ancien projet C)
├── Makefile                   ← raccourcis : make check / make test / make lint
├── README.md                  ← présentation, installation, commandes, schémas
├── Explication_Complementaires.md  ← ce document
├── .gitignore                 ← fichiers que Git ne doit pas suivre (data/, *.log...)
├── .dockerignore              ← fichiers à ne pas copier dans une image Docker
├── .git/                      ← historique Git (ne pas modifier à la main)
├── LO14-Projet-2026-2027 (1).pdf   ← copie du sujet non suivie par Git (doublon, supprimable)
└── data/                      ← CRÉÉ À L'EXÉCUTION, ignoré par Git (voir ci-dessous)
```

### Les fichiers de code

| Fichier | Lignes du fichier, commentaires compris | Rôle | Fonctions principales |
|---|---|---|---|
| `rvsh` | 234 | Point d'entrée : lit `-connect`, `-admin`, `--help`, authentifie, lance la session. | `main`, `run_connect`, `run_admin`, `authenticate`, `print_usage` |
| `lib/storage.sh` | 335 | Tout ce qui touche au disque. | `with_lock`, `prepare_storage`, `read_password`, `new_password_hash`, `password_matches`, `load_hash`, `write_hash`, `bootstrap_locked`, `can_access`, `prune_sessions`, `has_session`, `valid_name`, `fail` |
| `lib/session.sh` | 292 | Vie d'une session : pile, prompt, messages, nettoyage. | `run_session`, `push_session_locked`, `pop_session_locked`, `authenticated_session_locked`, `start_notifier`, `drain_messages_locked`, `deliver_offline`, `show_sessions_locked`, `cleanup` |
| `lib/commands.sh` | 563 | Une fonction par commande virtuelle + l'aiguillage. | `dispatch_command`, `command_host`, `command_user`, `command_su`, `command_passwd`, `host_locked`, `user_locked`, `write_message_locked`, `wall_locked`, `finger_locked`, `afinger_locked`, `require_admin` |

**Qui appelle qui :**

```
rvsh: main
 ├─ run_connect ─┐
 └─ run_admin ───┴─► prepare_storage, authenticate ─► run_session (session.sh)
                                                         │
                                       boucle : read ligne ─► dispatch_command (commands.sh)
                                                                 │
                                    command_xxx ─► with_lock xxx_locked (storage.sh / session.sh)
```

### Le dossier `data/` (créé à l'exécution)

| Chemin | Contenu | Créé par | Lu par |
|---|---|---|---|
| `.rvsh-data` | vide (marqueur « ce dossier appartient à rvsh ») | `prepare_storage` | `prepare_storage` |
| `initialized` | vide (marqueur « réseau initialisé ») | `bootstrap_locked` | `run_admin`, `run_connect` |
| `lock` | vide (support du verrou `flock`) | `prepare_storage` | `with_lock`, notificateur |
| `hosts/<machine>/` | dossier vide = la machine existe | `host add` | `rhost`, `can_access` |
| `users/<u>/password` | `$6$sel$hachage` | `user add`, `passwd`, `user passwd` | authentification |
| `users/<u>/grants` | une machine autorisée par ligne | `user grant/revoke` | `can_access` |
| `users/<u>/info` | texte libre | `afinger` | `finger` |
| `sessions/<PID>-<n>` | `user⇥machine⇥AAAA-MM-JJ HH:MM:SS⇥PID` | connexion, `rconnect`, `su` | `who`, `rusers`, `write`, `wall` |
| `inbox/<PID>-<n>` | messages à afficher dans cette session | `write`, `wall`, `deliver_offline` | notificateur |
| `mail/<u>` | messages `wall -n` en attente | `wall -n` | `deliver_offline` à la connexion |

> Astuce démo : `ls -R data/` et `cat data/sessions/*` dans un autre terminal pendant la
> démonstration permettent de **montrer** au jury ce qui se passe « sous le capot ».

### Les autres fichiers

- **`Makefile`** : `make test` lance la vérification de syntaxe, puis les tests CLI, puis
  les tests d'intégration. `make lint` lance ShellCheck (outil d'analyse statique des
  scripts shell).
- **`tests/cli.sh`** : 11 vérifications des arguments (`--help`, mode inconnu, arguments
  manquants ou en trop) sur le code de retour et le message.
- **`tests/integration.py`** : 14 scénarios qui ouvrent de vrais pseudo-terminaux, tapent
  des commandes et vérifient les sorties. Chaque test a une petite description (docstring)
  en tête.
- **`tests/Dockerfile`** : permet de lancer les tests sans WSL (macOS par exemple).
- **`docs/`** : documentation écrite par Selyan. `CAHIER-DES-CHARGES.md` est une très bonne
  base pour le rapport intermédiaire.

---

## 3. Le code expliqué

Chaque ligne est commentée dans les fichiers. Cette partie rassemble **les notions de Bash**
utilisées (pour ne pas être perdu en lisant), puis **déroule des scénarios** pour suivre
l'exécution d'un bout à l'autre.

### 3.1 Aide-mémoire de la syntaxe Bash utilisée

#### Variables et substitutions

| Syntaxe | Signification | Exemple dans le projet |
|---|---|---|
| `local x=$1` | Variable locale à la fonction ; `$1` est le 1er argument. | Partout. |
| `$#`, `$@`, `"$@"` | Nombre d'arguments ; tous les arguments, chacun gardé intact. | `main`, `with_lock "$@"` |
| `$*` | Tous les arguments collés en une seule chaîne. | `fail` |
| `$?` | Code de retour de la dernière commande. | `status=$?` |
| `$$` | PID du processus rvsh (y compris dans un sous-shell). | identifiant de session |
| `$!` | PID du dernier processus lancé en arrière-plan. | `RVSH_NOTIFIER=$!` |
| `$(commande)` | Remplacé par ce qu'affiche la commande. | `salt=$(openssl rand -hex 8)` |
| `$((a + 1))` | Calcul arithmétique. | `RVSH_DEPTH=$((RVSH_DEPTH + 1))` |
| `${VAR:-défaut}` | Valeur de VAR, ou « défaut » si VAR est vide ou non définie. | `${RVSH_DATA_DIR:-.../data}` |
| `${var#motif}` / `${var##motif}` | Retire le plus court / le plus long **début** qui correspond. | `${file##*/}` = nom sans le chemin |
| `${var%motif}` / `${var%%motif}` | Retire la plus courte / la plus longue **fin** qui correspond. | `${target%%@*}` = partie avant `@` |
| `tab=()`, `tab[i]=x`, `${tab[i]}`, `${#tab[@]}`, `unset 'tab[i]'` | Tableaux : création, écriture, lecture, taille, suppression. | pile de sessions |

#### Tests et conditions

| Syntaxe | Signification |
|---|---|
| `[[ ... ]]` | Test (plus sûr que `[ ]` : pas de découpage des variables). |
| `-f` / `-d` / `-L` / `-s` | Fichier existant / dossier / lien symbolique / fichier non vide. |
| `-n` / `-z` | Chaîne non vide / vide. |
| `-eq -ne -gt -ge -le` | Comparaisons numériques. |
| `==`, `!=` | Comparaison de chaînes ; à droite, `*` est un joker (`$target == *@*`). |
| `=~` | Correspondance avec une expression régulière (`valid_name`). |
| `a && b` | b seulement si a réussit. |
| `a \|\| b` | b seulement si a échoue. |
| `cond \|\| { fail 'msg'; return 1; }` | **Motif omniprésent :** « si la condition est fausse, afficher l'erreur et sortir ». |
| `! cmd` | Inverse le résultat. |

#### Lecture, redirections et fichiers

| Syntaxe | Signification |
|---|---|
| `IFS= read -r ligne` | Lit une ligne entière, sans retirer les espaces (`IFS=`) ni interpréter les `\` (`-r`). |
| `read -s` | Saisie masquée (mots de passe). |
| `read -e -r -p invite ligne` | Readline édite la ligne ; les flèches rappellent les commandes. |
| `history -s "$ligne"`, `history`, `history -c` | Ajoute une commande en mémoire, affiche la liste, vide cette liste. Aucun fichier n’est écrit. |
| `IFS=$'\t' read -r a b c d < fichier` | Découpe la 1re ligne du fichier selon les tabulations. |
| `read -r cmd reste <<< "$ligne"` | `<<<` (here-string) : donne une chaîne à `read`. 1er mot dans `cmd`, **tout le reste** dans `reste`. |
| `read -r -a mots` | Découpe en tableau. |
| `cat <<'FIN' ... FIN` | Here-document : un bloc de texte affiché tel quel. |
| `> f` / `>> f` | Écrase / ajoute à la fin. |
| `: > f` | Crée ou vide le fichier `f` (`:` est une commande qui ne fait rien). |
| `>&2`, `2>/dev/null`, `2>&1` | Vers la sortie d'erreur ; jeter les erreurs ; fusionner l'erreur avec la sortie. |
| `exec 9> fichier` | Ouvre `fichier` sur le **descripteur 9** pour tout le processus (utilisé par `flock`). |
| `mkdir -p --`, `rm -f --` | `-p` : pas d'erreur si existe ; `--` : fin des options (sécurité si un nom commence par `-`). |
| `grep -Fxq -- "$host" fichier` | Cherche une ligne **exactement** égale (`-x`), texte littéral (`-F`), sans rien afficher (`-q`). |
| `awk -v host="$h" '$0 != host' f` | Recopie toutes les lignes différentes de `h` : c'est une suppression de ligne. |
| `tmp` + `mv tmp f` | Écriture **atomique** : un lecteur voit l'ancien fichier ou le nouveau, jamais un fichier à moitié écrit. |

#### Processus et signaux

| Syntaxe | Signification |
|---|---|
| `( ... )` | Sous-shell : processus fils, ses changements ne touchent pas le parent. |
| `( ... ) &` | Lancé en arrière-plan (le notificateur). |
| `kill -0 PID` | N'envoie rien : teste seulement si le processus existe. |
| `kill PID` / `wait PID` | Envoie SIGTERM / attend la fin. |
| `trap cleanup EXIT` | Exécute `cleanup` quand le script se termine, quelle qu'en soit la raison. |
| `trap 'printf "\n"; return 130' INT` | Dans une fonction de lecture : Ctrl-C quitte cette fonction avec le code 130. La boucle affiche ensuite un nouveau prompt. |
| `trap - EXIT` | Retire un piège. |
| `[[ -t 0 ]]` | L'entrée standard est-elle un vrai terminal ? (sinon on n'affiche pas le prompt) |
| `flock -x -w 10 9` / `flock -n 9` / `flock -u 9` | Verrou exclusif (attendre 10 s au maximum) / sans attendre / libérer. |

### 3.2 Scénario A — `./rvsh -connect machineA alice`

```
main
 └─ case -connect : vérifie 3 arguments non vides
     └─ run_connect machineA alice
         ├─ valid_name machineA, valid_name alice          (regex)
         ├─ alice ≠ root
         ├─ prepare_storage
         │    ├─ flock et openssl présents ?
         │    ├─ RVSH_DATA_DIR = ./data par défaut, pas un lien symbolique
         │    ├─ umask 077, mkdir -p, marqueur .rvsh-data, chmod 700
         │    ├─ exec 9>data/lock                         (descripteur du verrou)
         │    └─ with_lock create_directories
         ├─ data/initialized existe ?
         ├─ with_lock can_access alice machineA           (machineA dans users/alice/grants ?)
         ├─ authenticate alice
         │    ├─ with_lock load_hash alice                (lit $6$...)
         │    ├─ read_password                            (saisie masquée, HORS verrou)
         │    └─ password_matches                         (re-hache avec le même sel, compare)
         └─ run_session alice machineA <hachage>
              ├─ trap cleanup EXIT ; trap INT/TERM/HUP
              ├─ with_lock authenticated_session_locked   (hachage inchangé ? → push_session_locked)
              │    └─ crée data/sessions/<PID>-1, pile = [machineA], livre les wall -n
              ├─ start_notifier                           (fils en arrière-plan, toutes les 0,2 s)
              └─ boucle :  affiche messages → "alice@machineA > " → read → dispatch_command
```

### 3.3 Scénario B — `rconnect machineB` puis `exit`

1. `dispatch_command rconnect machineB` vérifie qu'il y a 1 argument et un nom valide.
2. `with_lock push_session_locked alice machineB` :
   - `can_access alice machineB` vérifie le droit ;
   - `RVSH_SEQUENCE` passe à 2, d'où l'identifiant `<PID>-2` ;
   - le fichier `data/sessions/<PID>-2` est créé ;
   - `RVSH_DEPTH` passe à 1, et les tableaux reçoivent `machineB` en position 1 ;
   - `current_identity` fait que le prompt devient `alice@machineB > `.
3. `exit` déclenche `with_lock pop_session_locked` :
   - `sessions/<PID>-2` et `inbox/<PID>-2` sont supprimés ;
   - `RVSH_DEPTH` revient à 0, et le prompt redevient `alice@machineA > `.
4. Un nouvel `exit` fait passer `RVSH_DEPTH` à -1. La condition `while [[ $RVSH_DEPTH -ge 0 ]]`
   devient fausse : la boucle s'arrête, `cleanup` arrête le notificateur, et rvsh se termine avec le code 0.

### 3.4 Scénario C — l'admin tape `write alice@machineA Bonjour à toi`

**Dans le terminal de l'admin :**

1. `run_session` lit la ligne, puis `read -r command arguments` donne :
   - `command = write`
   - `arguments = "alice@machineA Bonjour à toi"`
2. `dispatch_command` exécute `read -r target message`, ce qui donne :
   - `target = alice@machineA`
   - `message = "Bonjour à toi"` (le message garde ses espaces, car le dernier champ de `read` reçoit tout le reste).
3. `${target%%@*}` donne `alice` et `${target#*@}` donne `machineA`. Les deux noms sont validés.
4. `with_lock write_message_locked` :
   - appelle `prune_sessions` ;
   - pour chaque fichier de session `alice⇥machineA⇥…`, ajoute `root@hostroot : Bonjour à toi` dans `inbox/<id>`.

**Dans le terminal d'Alice, au plus 0,2 s plus tard :**

5. Le notificateur prend le verrou sans attendre (`flock -n`) et appelle `drain_messages_locked`.
6. Celle-ci trouve les sessions dont le PID est le sien, affiche `Messages pour alice@machineA :` puis le message, et vide la boîte.

### 3.5 Scénario D — `wall -n Réunion demain`, Bob étant hors ligne

1. `require_admin` est vrai : la session a été ouverte par `-admin` et l'utilisateur est root.
2. `read -r target message` donne `target = -n`, donc `offline = 1`.
3. `wall_locked 1 "Réunion demain"` :
   - ajoute une ligne `[wall]` dans **toutes** les boîtes `inbox/*` des sessions connectées ;
   - pour chaque compte, si `has_session compte ''` est faux, ajoute une ligne `[wall -n]` dans `mail/compte`.
4. Plus tard, `./rvsh -connect machineA bob` passe par `push_session_locked` puis `deliver_offline bob <id>` :
   - le contenu de `mail/bob` est ajouté à `inbox/<id>` ;
   - `mail/bob` est vidé ;
   - le message s'affiche au premier prompt de Bob, et une seule fois.

### 3.6 Scénario E — deux admins font `user grant` en même temps

Les deux processus appellent `with_lock user_locked grant ...`. `flock -x` garantit
qu'**un seul** exécute `user_locked` à la fois : le second attend que le premier ait fini
d'écrire `grants`. Le test `test_modifications_concurrentes_et_session_tuee` vérifie
qu'après 16 `grant` simultanés, le fichier contient bien 16 lignes.

---

## 4. Utiliser, tester et faire la démo

### 4.1 Prérequis (Ubuntu / WSL)

```bash
sudo apt update
sudo apt install -y bash openssl util-linux make python3 shellcheck
cd ~/LO14/Shell_client-server_Project
chmod +x rvsh tests/cli.sh      # au cas où les droits d'exécution auraient été perdus
```

> ⚠️ Travaillez dans le dossier Linux (`~/...`), **pas** dans `/mnt/c/...` : sur le disque
> Windows, les permissions `700`/`600` ne sont pas appliquées.
>
> Si `./rvsh` répond « Permission denied », c'est le bit d'exécution qui manque :
> relancez `chmod +x rvsh tests/cli.sh`. Cela arrive quand un fichier est modifié depuis
> un éditeur Windows.

### 4.2 Lancer les tests automatiques

```bash
make check     # syntaxe Bash de tous les scripts (bash -n)
make test      # check + 11 vérifications CLI + 14 scénarios d'intégration (~10 s)
make lint      # ShellCheck (après installation)
```

Résultat attendu : `11 vérifications réussies.` puis `Ran 14 tests ... OK`.
Les tests utilisent un dossier temporaire : ils ne touchent **pas** à `data/`.

### 4.3 Repartir d'un réseau vierge

```bash
rm -rf data/                     # supprime tout le réseau (machines, comptes, mots de passe)
```

Pour une démo sans toucher au réseau habituel :

```bash
export RVSH_DATA_DIR=/tmp/demo-rvsh   # à taper dans CHAQUE terminal de la démo
rm -rf /tmp/demo-rvsh
```

### 4.4 Script de démonstration (environ 15 minutes, 3 terminaux)

Ouvrez trois terminaux Ubuntu dans le dossier du projet. Si vous utilisez `RVSH_DATA_DIR`,
exportez la **même** valeur dans les trois.

**Terminal 1 — Administrateur : initialisation**

```text
$ ./rvsh -admin
Initialisation du réseau virtuel : définir le mot de passe de root.
Nouveau mot de passe :            (saisie invisible)
Confirmation :
root@hostroot > rhost
hostroot
root@hostroot > host add machineA
root@hostroot > host add machineB
root@hostroot > host add machineC
root@hostroot > user add alice          (mot de passe + confirmation)
root@hostroot > user add bob
root@hostroot > user grant alice machineA
root@hostroot > user grant alice machineB
root@hostroot > user grant alice machineC
root@hostroot > user grant bob machineA
root@hostroot > afinger alice Étudiante LO14, bureau H101
root@hostroot > user list
alice   machineA machineB machineC
bob     machineA
root    toutes les machines (administrateur)
```

**Terminal 2 — Alice : connexion et navigation**

```text
$ ./rvsh -connect machineA alice
alice@machineA > who
alice@machineA > finger
alice@machineA > rconnect machineB
alice@machineB > rconnect machineC
alice@machineC > rusers               ← alice apparaît sur A, B et C
alice@machineC > exit                 ← retour sur B
alice@machineB > exit                 ← retour sur A
alice@machineA > host add pirate      ← refusé : commande réservée à l'administrateur
alice@machineA > ls                   ← refusé : commande virtuelle inconnue
```

**Terminal 3 — Bob : refus puis connexion**

```text
$ ./rvsh -connect machineB bob        ← refusé : pas de droit sur machineB
$ ./rvsh -connect machineA bob        ← mauvais mot de passe : refusé
$ ./rvsh -connect machineA bob        ← bon mot de passe : bob@machineA >
bob@machineA > who                    ← alice et bob sur machineA
```

**Messages**

```text
T1 root@hostroot > write alice@machineA Bonjour Alice !   → s'affiche tout seul dans T2
T3 bob@machineA  > write alice@machineA Salut, c'est Bob  → s'affiche dans T2
T1 root@hostroot > wall Pause dans 5 minutes              → s'affiche dans T2 et T3
T3 bob@machineA  > exit                                   (bob se déconnecte)
T1 root@hostroot > wall -n Réunion demain 10h             → T2 le reçoit tout de suite
T3 $ ./rvsh -connect machineA bob                         → bob le reçoit à la connexion
T3 bob@machineA  > exit ; puis se reconnecter             → le message n'est PAS répété
```

**su et passwd**

```text
T2 alice@machineA > su bob             (mot de passe de bob)
T2 bob@machineA   > who
T2 bob@machineA   > passwd             (ancien, nouveau, confirmation)
   → « Mot de passe modifié sur le réseau. »
   → se reconnecter ensuite sur machineA avec le nouveau mot de passe
```

**Plusieurs sessions et nettoyage**

```text
Ouvrir un 4e terminal : ./rvsh -connect machineA alice
T1 root@hostroot > rusers             ← alice apparaît deux fois sur machineA
Fermer brutalement le 4e terminal (croix de la fenêtre)
T1 root@hostroot > rusers             ← la session fantôme a disparu
```

**Règles de l'administration**

```text
T1 root@hostroot > host del machineA   ← refusé : machine utilisée par une session
T1 root@hostroot > user del alice      ← refusé : utilisateur connecté
T1 root@hostroot > host del hostroot   ← refusé
T1 root@hostroot > host add ../hack    ← refusé : nom invalide
```

**Montrer les coulisses (dans un terminal à part)**

```bash
ls -la data/                      # droits 700
cat data/users/alice/password     # $6$... : aucun mot de passe en clair
cat data/users/alice/grants
cat data/sessions/*               # qui est connecté où, depuis quand, quel PID
```

### 4.5 Dépannage

| Symptôme | Cause et solution |
|---|---|
| `Permission denied` sur `./rvsh` | Bit d'exécution perdu : `chmod +x rvsh tests/cli.sh`. |
| `réseau non initialisé` | Lancer d'abord `./rvsh -admin`. |
| Les terminaux ne se voient pas (`who` vide) | Ils n'utilisent pas le même `data/` : vérifier le dossier et `RVSH_DATA_DIR`. |
| `fichiers étrangers à rvsh` | `RVSH_DATA_DIR` pointe vers un dossier non vide qui n'a pas été créé par rvsh. |
| `stockage occupé` | Un autre processus tient le verrou depuis plus de 10 s (rare). |
| Mot de passe root oublié | `rm -rf data/` (efface tout le réseau), puis relancer `./rvsh -admin`. |
| Un message coupe la ligne en cours de frappe | Normal (limite connue) : continuer à taper, la ligne est bien reçue. |

---

## 5. Limites, améliorations et questions probables

### 5.1 Limites connues (à mentionner honnêtement dans le rapport)

1. Tout fonctionne **sur une seule machine physique** : il n'y a pas de vrai réseau.
2. L'identification par **PID** : un PID réutilisé après un redémarrage pourrait faire
   croire qu'une vieille session est encore vivante (rare).
3. Après `kill -9`, la session n'est retirée qu'à la prochaine commande `who`, `rusers`,
   `write`, `wall` ou à une suppression.
4. Un message peut **couper visuellement** la ligne en cours de saisie.
5. Le notificateur interroge les boîtes toutes les 0,2 s : c'est du « polling », simple
   mais pas très économe.

### 5.2 Améliorations annoncées dans le rapport intermédiaire

| Amélioration | État | Où la lire |
|---|---|---|
| `su` empile ; `exit` retrouve l’identité précédente | Réalisé | `command_su` réutilise `authenticated_session_locked`, puis `push_session_locked` |
| `finger` indique les machines connectées sans doublons, ou l’absence de connexion | Réalisé | `finger_locked`, parcours des sessions et `sort -u` |
| En-tête et colonnes alignées pour `who` et `rusers` | Réalisé | `show_sessions_locked`, même format `printf` pour l’en-tête et les lignes |
| Ctrl-C annule la ligne ou une saisie masquée sans fermer la session | Réalisé | `read_command_line`, `read_password_input`, code de retour 130 |
| `wall –n` avec le tiret long du sujet | Réalisé | `dispatch_command`, branche `wall` |
| Historique, flèches haut/bas et commande `history` | Réalisé | `read -e`, `history -s`, `history -c` dans `run_session` |

Le journal des connexions (`last`) et une aide détaillée par commande ne sont pas
implémentés. Ils ne faisaient pas partie des améliorations annoncées.
Le [guide de lecture](GUIDE-LECTURE.md) explique les nouveaux passages et
propose un exercice pour vérifier chaque comportement au terminal.

### 5.3 Questions que le jury risque de poser

- **« Pourquoi pas de serveur ? »** — Fichiers partagés + verrou : c'est plus simple et
  plus robuste, et c'est suffisant pour simuler le réseau sur un hôte (voir §1.3, choix 3).
- **« Que se passe-t-il si deux personnes modifient en même temps ? »** — Tout passe par
  `with_lock` (verrou `flock` exclusif). C'est testé avec 16 `grant` simultanés.
- **« Comment sont stockés les mots de passe ? »** — En SHA-512 crypt avec sel, au même
  format que `/etc/shadow`. Montrer `cat data/users/alice/password`.
- **« Comment un message arrive-t-il sans que l'utilisateur tape quoi que ce soit ? »** —
  Grâce au processus de notification en arrière-plan qui lit `inbox/` toutes les 0,2 s.
- **« Que se passe-t-il si on ferme le terminal brutalement ? »** — Les `trap` nettoient
  les sessions. Pour `kill -9`, c'est `prune_sessions` qui s'en charge (avec `kill -0 PID`).
- **« Peut-on exécuter une vraie commande depuis rvsh ? »** — Non : il n'y a ni `eval` ni
  `bash -c`, seulement un `case` sur une liste de commandes connues, et les noms sont
  validés par une expression régulière.
- **« Comment fonctionne `exit` avec A → B → C ? »** — Avec une pile (trois tableaux et
  `RVSH_DEPTH`). Montrer `push_session_locked` et `pop_session_locked`.
- **« Pourquoi les mots de passe sont-ils saisis hors du verrou ? »** — Pour ne pas bloquer
  les autres terminaux. On revérifie le hachage sous verrou juste avant d'écrire
  (concurrence optimiste).

### 5.4 Base pour le rapport intermédiaire (4 décembre)

Le premier rapport doit décrire « la structure envisagée du programme et les choix
particuliers ». Plan suggéré, qui reprend ce document :

1. Rappel du sujet et des deux modes.
2. Architecture : un exécutable + trois modules (§1.2 et §2).
3. Représentation des données : l'arborescence `data/` (§2).
4. Choix techniques et alternatives : stockage, verrou, mots de passe, sessions, messages, sécurité (§1.3).
5. Règles d'interprétation du sujet (§1.3, choix 10).
6. Stratégie de test (§4.2).
7. Répartition du travail dans le binôme et planning jusqu'en janvier.
8. Limites et pistes d'amélioration (§5).
