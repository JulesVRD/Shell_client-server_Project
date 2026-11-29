# =============================================================================
# Makefile : raccourcis pour vérifier et tester le projet.
#   make        -> affiche l'aide (première cible = cible par défaut)
#   make check  -> vérifie la syntaxe de tous les scripts Bash (bash -n, sans les exécuter)
#   make test   -> check, puis tests CLI (Bash) et tests d'intégration (Python)
#   make lint   -> analyse statique avec ShellCheck (à installer : sudo apt install shellcheck)
# Attention : dans un Makefile, les lignes de commande commencent par une TABULATION.
# =============================================================================

# Shell utilisé par make pour exécuter les commandes.
SHELL := /bin/sh
# ?= : valeur par défaut, modifiable (ex : make test PYTHON_BIN=python3.12).
BASH_BIN ?= bash
PYTHON_BIN ?= python3

# .PHONY : ces cibles sont des actions, pas des fichiers à produire.
.PHONY: help check test lint

# Le @ empêche make d'afficher la commande avant de l'exécuter.
help:
	@printf '%s\n' 'make check : syntaxe Bash' 'make test : tests CLI et intégration (Python 3)' 'make lint : ShellCheck' './rvsh --help : aide'

# $$file : dans un Makefile, $$ donne un $ au shell (un seul $ serait lu par make).
check:
	@for file in rvsh lib/*.sh tests/*.sh; do $(BASH_BIN) -n "$$file" || exit 1; done

# "test: check" : make lance d'abord check, puis les deux suites de tests.
test: check
	$(BASH_BIN) tests/cli.sh
	$(PYTHON_BIN) tests/integration.py

# -x suit les fichiers chargés par source ; -a vérifie aussi ces fichiers.
lint:
	shellcheck -x -a rvsh tests/cli.sh
