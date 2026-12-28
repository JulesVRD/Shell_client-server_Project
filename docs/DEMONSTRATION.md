# Démonstration et prise en main

Utiliser un réseau de démonstration, avec des mots de passe choisis pour cet
exercice. Ne pas réutiliser les mots de passe de comptes personnels.

## Sur Linux ou WSL

Ouvrir deux terminaux dans le même dossier du projet. Dans chacun, définir le
même dossier de données de démonstration :

```bash
export RVSH_DATA_DIR="$PWD/data-demo"
```

Dans le premier, lancer `./rvsh -admin`. Dans le second, les connexions seront
ouvertes avec `./rvsh -connect machineA alice` après création des comptes.

## Sur macOS avec Docker

Docker fournit les commandes Linux. Les deux terminaux doivent entrer dans
le même conteneur pour partager les fichiers et les PID.

Depuis la racine du projet, construire l'image :

```bash
docker build -t rvsh-lo14 -f tests/Dockerfile .
```

Terminal 1 :

```bash
docker run --rm -it --name rvsh-demo \
  --network none --read-only --tmpfs /tmp:rw,nosuid,nodev \
  -e RVSH_DATA_DIR=/tmp/rvsh-demo \
  -v "$PWD:/project:ro" -w /project rvsh-lo14 bash
./rvsh -admin
```

Laisser ce terminal ouvert. Terminal 2 :

```bash
docker exec -it -w /project rvsh-demo bash
```

Le réseau est temporaire : il disparaît lorsque le conteneur est arrêté.
Le dossier du projet est monté en lecture seule.

## Préparer le réseau dans le terminal administrateur

Le premier lancement demande le nouveau mot de passe root et sa confirmation.
Saisir ensuite ces commandes une par une. `user add` demande un mot de passe :

```text
host add machineA
host add machineB
host add machineC
user add alice
user grant alice machineA
user grant alice machineB
user grant alice machineC
user add bob
user grant bob machineA
afinger alice Compte de démonstration LO14
```

À expliquer : une machine correspond à un dossier, un compte possède une fiche
et des droits. Créer le compte ne lui accorde pas automatiquement une machine.

## Connexions imbriquées

Dans le terminal 2 :

```bash
./rvsh -connect machineA alice
```

Après saisie du mot de passe d'Alice :

```text
who
rconnect machineB
rconnect machineC
rusers
exit
exit
```

Résultat : `rusers` montre Alice sur A, B et C. Les deux `exit` reviennent sur B,
puis A. Montrer les trois tableaux de la pile dans `session.sh` et expliquer
pourquoi les niveaux précédents ne sont pas supprimés au moment du `rconnect`.

## Changement de compte et contrôle des droits

Toujours depuis Alice sur A :

```text
su bob
```

Saisir le mot de passe de Bob. Le prompt devient `bob@machineA >`.

```text
rconnect machineB
host add interdit
exit
```

La connexion à B et la commande d'administration sont refusées. `exit` retrouve
Alice sur A. Expliquer la différence entre authentification et autorisation.

## Messagerie immédiate et différée

Depuis le terminal 1 :

```text
write alice@machineA Bonjour depuis le terminal administrateur
wall –n Réunion demain
```

Alice reçoit les messages sans taper de commande. Bob, désormais hors ligne,
recevra la diffusion lors de sa prochaine connexion.
Depuis Alice, faire `su bob`, puis `exit`, puis de nouveau `su bob`.
Le message différé n'apparaît qu'à la première connexion.
Revenir à Alice avec `exit`.

À expliquer : `write` remplit les boîtes des connexions, `wall -n` utilise aussi
un fichier par compte hors ligne. Le notificateur affiche les messages en attente.

## Confort de saisie et fin de session

Depuis Alice, commencer `rconnect machineB` sans Entrée et faire Ctrl+C.
Le programme doit afficher un nouveau prompt sur A. La connexion à B n'a pas
été ouverte. Essayer aussi d'annuler la saisie masquée de `su bob`.

Saisir `rhost`, rappeler cette commande avec la flèche haut et utiliser la flèche
bas pour retrouver la ligne vide. `history` affiche la liste des commandes,
sans les mots de passe entrés dans les invites masquées.

Comparer `who`, `rusers` et `finger alice`. Enfin, faire Ctrl+D sur une ligne vide.
Depuis l'administrateur, `rusers` ne doit plus montrer les connexions d'Alice.

## Questions à travailler à deux

Pour chaque étape, retrouver la fonction appelée et montrer les fichiers lus ou
écrits. Puis expliquer :

1. Pourquoi le projet fonctionne sans serveur réseau.
2. Pourquoi un verrou est nécessaire si deux terminaux modifient les mêmes droits.
3. Pourquoi un même utilisateur peut avoir plusieurs connexions distinctes.
4. Pourquoi la saisie d'un mot de passe ne conserve pas le verrou.
5. Pourquoi `exit` et Ctrl+D nettoient les connexions, et pourquoi SIGKILL est différent.
6. Pourquoi le fichier de messages différés doit être vidé après livraison.
7. Quelle différence il y a entre Bash (programme), Python (tests) et Docker (environnement Linux).

La démonstration doit être répétée par le binôme avant la soutenance. Les tests
automatiques complètent cet exercice ; ils ne prouvent pas qu'il a été effectué.
