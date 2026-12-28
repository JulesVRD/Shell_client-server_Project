# LO14 · Réseau virtuel de machines en Bash

Projet de **Jules Ouvrard et Selyan Mouhali**, UTT, année 2026–2027.

`rvsh` simule des machines, des comptes et des connexions à partir de fichiers
locaux. Plusieurs terminaux partagent le même réseau et peuvent échanger des
messages. Le programme est écrit en Bash.

## Rapports

| Document | Accès |
|---|---|
| Rapport intermédiaire rendu en décembre | [Lire le PDF](rapports/rapport-intermediaire.pdf) |
| Proposition de rapport final, à relire avant remise | [Lire le PDF](rapports/rapport-final.pdf) · [Texte modifiable](rapports/rapport-final.md) |
| Sujet officiel LO14 2026–2027 | [Lire le sujet](docs/LO14-Projet-2026-2027.pdf) |

Le rapport intermédiaire est conservé à l'identique. La proposition de rapport
final décrit le code et les tests de cette branche ; elle reste à relire à deux.

## Essayer le projet

Sous **Linux ou WSL**, il faut Bash, OpenSSL, `flock` (util-linux) et les commandes
usuelles `grep`, `awk`, `sort`, `tr`, `date`, `mkdir`, `mv`, `rm` et `sleep`.
Python, Make et ShellCheck servent uniquement à la vérification.

Depuis le dossier du projet, lancer dans le premier terminal :

```bash
./rvsh -admin
```

Au premier lancement, choisir puis confirmer le mot de passe administrateur.
Le prompt devient `root@hostroot >`. Saisir les commandes suivantes une par une :

```text
host add machineA
host add machineB
user add alice
user grant alice machineA
user grant alice machineB
```

`user add alice` demande un mot de passe et sa confirmation.
Dans un deuxième terminal, depuis le même dossier :

```bash
./rvsh -connect machineA alice
```

Après authentification, le prompt devient `alice@machineA >`. On peut alors saisir :

```text
who
rconnect machineB
rusers
exit
exit
```

Le premier `exit` revient sur machineA ; le second quitte `rvsh`.
Depuis le terminal administrateur, `write alice@machineA Bonjour` envoie un
message lorsqu'Alice est connectée à cette machine.

Sur **macOS**, utiliser le Linux fourni par Docker : le [guide de démonstration](docs/DEMONSTRATION.md)
contient les commandes pour ouvrir les deux terminaux dans un même conteneur.

## Commandes disponibles

| Commande | Fonction |
|---|---|
| `who` | Connexions sur la machine courante. |
| `rusers` | Connexions sur toutes les machines. |
| `rhost` | Liste des machines du réseau. |
| `rconnect machine` | Ouvre une connexion supplémentaire ; `exit` revient à la précédente. |
| `su utilisateur` | Change de compte sur la même machine ; `exit` retrouve l'identité précédente. |
| `passwd` | Change le mot de passe du compte pour tout le réseau. |
| `finger [utilisateur]` | Affiche la fiche et les machines où ce compte est connecté. |
| `write utilisateur@machine message` | Envoie un message aux connexions du destinataire sur cette machine. |
| `history` | Affiche les commandes saisies dans ce terminal. |
| `help` | Affiche l'aide du shell virtuel. |
| `exit` | Ferme une connexion ; quitte le programme quand la pile est vide. |

Les commandes suivantes demandent une session administrateur avec l'identité root :

| Commande | Fonction |
|---|---|
| `host add machine`, `host del machine`, `host list` | Gère les machines virtuelles. |
| `user add nom`, `user del nom`, `user list` | Gère les comptes. |
| `user grant nom machine`, `user revoke nom machine` | Attribue ou retire un droit d'accès. |
| `user passwd nom` | Redéfinit le mot de passe d'un compte. |
| `afinger nom informations` | Renseigne la fiche d'un compte. |
| `wall message` | Diffuse un message aux connexions actives. |
| `wall -n message` | Diffuse aussi aux comptes hors ligne, à leur prochaine connexion. |

Le tiret long du sujet (`wall –n`) est également accepté. Les flèches haut/bas
rappellent les commandes. **Ctrl+C** annule une saisie ; **Ctrl+D** sur une ligne
vide quitte le programme. L'historique reste en mémoire et ne mémorise pas les
saisies masquées de mots de passe.

## Organisation et fonctionnement

```text
rvsh                         Point d'entrée et authentification
lib/storage.sh               Fichiers, droits et verrou
lib/session.sh               Connexions, saisie et réception des messages
lib/commands.sh              Commandes virtuelles
rapports/                    Rapports PDF et sources
docs/                       Explications, démonstration et validation
tests/                       Vérifications automatiques
```

Chaque terminal lance son propre processus `rvsh`. Les processus partagent un
dossier `data/`, créé au premier lancement et absent du dépôt. Les machines et
les comptes y sont représentés par des répertoires ; les connexions et messages,
par des fichiers texte. Un verrou `flock` protège les accès partagés.

Trois tableaux gardent la pile des connexions du terminal courant. Un petit
processus en arrière-plan consulte les boîtes de messages toutes les 0,2 seconde.
Il n'y a pas de serveur TCP ni de vrais comptes Linux créés par le programme.

## Comprendre le code

- [Guide de lecture](docs/GUIDE-LECTURE.md) : syntaxe Bash, fonctions et améliorations.
- [Explications détaillées](docs/EXPLICATIONS.md) : choix techniques, fichiers et exemples.
- [Démonstration à deux terminaux](docs/DEMONSTRATION.md) : étapes et résultats attendus.
- [Cahier des charges](docs/CAHIER-DES-CHARGES.md) : exigences et interprétations retenues.

Le code utilise des fonctions, conditions, boucles, `case`, tableaux et commandes
Unix. Les tests sont séparés du programme. `flock`, les descripteurs de fichiers,
les signaux et Readline demandent une explication supplémentaire : le guide
montre leur rôle dans ce projet.

## Vérification

```bash
make check
make lint
make test
```

La version présentée a réussi **11 contrôles de lancement et 14 scénarios
d'intégration sous Linux**. ShellCheck ne signale aucun diagnostic.
Les [commandes exécutées et la portée des tests](docs/VALIDATION-AMELIORATIONS.md)
sont documentées. Chaque scénario utilise des comptes fictifs et des fichiers
temporaires, indépendants du dossier `data/` du projet.

## Limites

Le réseau est simulé sur un même hôte avec un dossier partagé. Les processus
sont identifiés par leur PID ; la réattribution d'un ancien PID reste une limite.
Un message reçu peut couper visuellement une ligne en cours de saisie.
L'historique n'est pas conservé après fermeture du terminal.

La répétition de la démonstration et la relecture du rapport final restent à
faire par le binôme avant la soutenance et la remise.
