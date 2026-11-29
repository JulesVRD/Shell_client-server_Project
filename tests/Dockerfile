# Image Docker pour lancer les tests dans un Linux propre (utile sur macOS ou sans WSL).
# Image de départ : Linux Alpine (très léger) avec Python 3.12 déjà installé.
FROM python:3.12-alpine
# Ajoute les outils dont rvsh a besoin : bash, openssl (hachage), util-linux (flock), make.
RUN apk add --no-cache bash openssl util-linux make
# Dossier de travail dans le conteneur, où le projet est monté (-v "$PWD:/project").
WORKDIR /project
# Commande lancée par défaut au démarrage du conteneur.
CMD ["make", "test"]
