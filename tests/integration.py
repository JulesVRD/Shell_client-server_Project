#!/usr/bin/env python3
"""Tests fonctionnels par pseudo-terminaux, avec données et comptes jetables."""
# =============================================================================
# tests/integration.py : TESTS D'INTÉGRATION (scénarios complets)
# -----------------------------------------------------------------------------
# Python sert UNIQUEMENT à tester ; le programme lui-même est 100 % Bash.
# Idée : simuler de vrais terminaux (pseudo-terminaux, "pty") dans lesquels on
# lance ./rvsh, puis "taper" des commandes et lire ce qui s'affiche, comme le ferait
# un humain. Plusieurs terminaux en parallèle = plusieurs utilisateurs simultanés.
# Chaque test utilise un dossier de données temporaire (RVSH_DATA_DIR), supprimé
# à la fin : les tests ne touchent jamais à data/.
# Lancement : python3 tests/integration.py  (ou make test)
# =============================================================================
import errno                      # Codes d'erreur système (ici EIO = terminal fermé).
import os                         # Lecture/écriture bas niveau sur les descripteurs.
from pathlib import Path          # Manipulation de chemins de fichiers.
import pty                        # Création de pseudo-terminaux.
import select                     # Attendre que des données soient disponibles à la lecture.
import signal                     # Signaux (SIGKILL...).
import stat                       # Lecture des permissions (0o700, 0o600).
import subprocess                 # Lancement de ./rvsh comme processus fils.
import tempfile                   # Dossiers temporaires.
import time                       # Délais et horloge.
import unittest                   # Framework de tests standard de Python.

ROOT = Path(__file__).resolve().parents[1]   # Racine du projet (parent du dossier tests/).
# Identifiants synthétiques propres aux tests ; aucun compte réel n'est utilisé.
ADMIN_PASSWORD = 'rvsh-test-admin'
USER_PASSWORD = 'rvsh-test-user'
NEW_PASSWORD = 'rvsh-test-new'


class Terminal:
    """Un terminal simulé dans lequel tourne une instance de ./rvsh."""

    def __init__(self, env, *args):
        self.master, slave = pty.openpty()           # master = notre côté (clavier/écran) ; slave = côté vu par rvsh.
        self.process = subprocess.Popen(              # Lance ./rvsh avec les arguments donnés (-admin, -connect...).
            [str(ROOT / 'rvsh'), *args], stdin=slave, stdout=slave,
            stderr=slave, env=env, cwd='/', start_new_session=True,   # Nouvelle session : comme un vrai terminal séparé.
        )
        os.close(slave)                               # Seul rvsh garde le côté slave ouvert.
        self.buffer = ''                              # Texte affiché par rvsh, pas encore consommé par expect.

    def expect(self, text, timeout=8):
        """Attend que `text` apparaisse à l'écran (max `timeout` s) ; renvoie tout ce qui précède, text inclus."""
        deadline = time.monotonic() + timeout         # Heure limite.
        while text not in self.buffer:                # Tant que le texte attendu n'est pas arrivé...
            remaining = deadline - time.monotonic()
            if remaining <= 0:                        # Délai dépassé : le test échoue en montrant ce qu'on a reçu.
                raise AssertionError(f'Sortie attendue absente : {text!r}; sortie : {self.buffer!r}')
            ready, _, _ = select.select([self.master], [], [], min(remaining, .2))   # Attend des données (au plus 0,2 s).
            if ready:
                try:
                    data = os.read(self.master, 65536)   # Lit jusqu'à 64 Kio.
                except OSError as exc:
                    if exc.errno != errno.EIO:           # EIO = rvsh a fermé le terminal : on le traite comme "plus rien à lire".
                        raise
                    data = b''
                if not data:
                    raise AssertionError(f'Terminal fermé avant {text!r}; sortie : {self.buffer!r}')
                self.buffer += data.decode(errors='replace').replace('\r', '')   # Le terminal envoie \r\n : on garde \n.
        end = self.buffer.index(text) + len(text)     # Position juste après le texte trouvé.
        result, self.buffer = self.buffer[:end], self.buffer[end:]   # On consomme jusque-là, on garde la suite.
        return result

    def send(self, text):
        """Tape une ligne au clavier (texte + Entrée)."""
        os.write(self.master, (text + '\n').encode())

    def password(self, prompt, password):
        """Attend une invite de mot de passe puis le tape."""
        self.expect(prompt)
        # Laisser read -s configurer le terminal après l'affichage du prompt.
        time.sleep(.03)
        self.send(password)

    def command(self, text, prompt='root@hostroot > '):
        """Tape une commande et renvoie sa sortie (jusqu'au prompt suivant)."""
        self.send(text)
        return self.expect(prompt)

    def close(self):
        """Arrête rvsh s'il tourne encore (SIGTERM, puis SIGKILL si nécessaire)."""
        if self.process.poll() is None:               # poll() vaut None si le processus est encore vivant.
            self.process.terminate()                  # SIGTERM : rvsh nettoie ses sessions.
            try:
                self.process.wait(timeout=4)
            except subprocess.TimeoutExpired:
                os.killpg(self.process.pid, signal.SIGKILL)   # Tue tout le groupe (rvsh + notificateur).
                self.process.wait(timeout=4)
        os.close(self.master)


class NetworkTests(unittest.TestCase):
    """Scénarios. unittest exécute chaque méthode test_* avec setUp avant et tearDown après."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='rvsh-tests-')    # Dossier jetable.
        self.data = Path(self.temp.name) / 'data'                         # Données du réseau de test.
        self.env = dict(os.environ, RVSH_DATA_DIR=str(self.data))         # rvsh utilisera ce dossier.
        self.terminals = []                                               # Terminaux à fermer à la fin.

    def tearDown(self):
        for terminal in reversed(self.terminals):
            terminal.close()
        self.temp.cleanup()                                               # Supprime le dossier temporaire.

    def terminal(self, *args):
        """Ouvre un nouveau terminal lançant ./rvsh *args."""
        term = Terminal(self.env, *args)
        self.terminals.append(term)
        return term

    def admin(self, initial=True):
        """Ouvre une session admin. initial=True : premier lancement (choix + confirmation du mot de passe root)."""
        term = self.terminal('-admin')
        if initial:
            term.password('Nouveau mot de passe : ', ADMIN_PASSWORD)
            term.password('Confirmation : ', ADMIN_PASSWORD)
        else:
            term.password('Mot de passe : ', ADMIN_PASSWORD)
        term.expect('root@hostroot > ')
        return term

    def add_user(self, admin, name, hosts=('machineA',)):
        """Depuis le terminal admin : crée un compte et lui donne accès aux machines `hosts`."""
        admin.send(f'user add {name}')
        admin.password('Nouveau mot de passe : ', USER_PASSWORD)
        admin.password('Confirmation : ', USER_PASSWORD)
        admin.expect('root@hostroot > ')
        for host in hosts:
            admin.command(f'user grant {name} {host}')

    def connect(self, user='alice', host='machineA', password=USER_PASSWORD):
        """Ouvre un terminal "rvsh -connect host user" et vérifie que le mot de passe n'est pas affiché."""
        term = self.terminal('-connect', host, user)
        term.password('Mot de passe : ', password)
        term.login_output = term.expect(f'{user}@{host} > ')
        self.assertNotIn(password, term.login_output)                     # La saisie doit être masquée.
        return term

    def test_initialisation_authentification_et_permissions(self):
        """Premier -admin, droits des fichiers (700/600), hachage $6$, refus d'un mauvais mot de passe."""
        admin = self.admin()
        self.assertIn('hostroot', admin.command('rhost'))                 # hostroot existe dès le départ.
        self.assertEqual(stat.S_IMODE(self.data.stat().st_mode), 0o700)   # Dossier privé.
        password_file = self.data / 'users/root/password'
        self.assertEqual(stat.S_IMODE(password_file.stat().st_mode), 0o600)   # Fichier privé.
        stored = password_file.read_text()
        self.assertTrue(stored.startswith('$6$'))                         # Hachage SHA-512 crypt.
        self.assertNotIn(ADMIN_PASSWORD, stored)                          # Jamais le mot de passe en clair.
        admin.send('exit')
        self.assertEqual(admin.process.wait(timeout=5), 0)                # Sortie propre (code 0).
        self.assertEqual(list((self.data / 'sessions').iterdir()), [])    # Plus aucune session enregistrée.
        bad = self.terminal('-admin')
        bad.password('Mot de passe : ', 'incorrect-test')
        bad.expect('authentification refusée')
        self.assertEqual(bad.process.wait(timeout=5), 1)
        good = self.admin(initial=False)
        self.assertIn('root', good.command('who'))

    def test_connexions_imbriquees_su_et_mot_de_passe_global(self):
        """finger/afinger, refus admin, A -> B -> C puis exit, su, passwd, user passwd."""
        admin = self.admin()
        for host in ('machineA', 'machineB', 'machineC'):
            admin.command(f'host add {host}')
        self.add_user(admin, 'alice', ('machineA', 'machineB', 'machineC'))
        self.add_user(admin, 'bob', ('machineA',))
        admin.command('afinger alice Alice Exemple — binôme LO14')
        user = self.connect()
        self.assertIn('Alice Exemple', user.command('finger', 'alice@machineA > '))
        self.assertIn('réservée', user.command('host add interdit', 'alice@machineA > '))   # Commande admin refusée.
        user.command('rconnect machineB', 'alice@machineB > ')
        user.command('rconnect machineC', 'alice@machineC > ')
        listing = user.command('rusers', 'alice@machineC > ')
        for host in ('machineA', 'machineB', 'machineC'):
            self.assertIn(f'alice\t{host}\t', listing)                    # Les 3 connexions restent actives.
        user.command('exit', 'alice@machineB > ')                         # exit : retour sur B...
        user.command('exit', 'alice@machineA > ')                         # ...puis sur A.
        user.send('su bob')
        user.password('Mot de passe : ', USER_PASSWORD)
        user.expect('bob@machineA > ')                                    # Même machine, autre utilisateur.
        self.assertIn('bob\tmachineA\t', user.command('who', 'bob@machineA > '))
        user.send('passwd')
        user.password('Mot de passe actuel : ', USER_PASSWORD)
        user.password('Nouveau mot de passe : ', NEW_PASSWORD)
        user.password('Confirmation : ', NEW_PASSWORD)
        user.expect('bob@machineA > ')
        user.send('exit')
        self.assertEqual(user.process.wait(timeout=5), 0)
        self.connect('bob', password=NEW_PASSWORD)                        # Le nouveau mot de passe fonctionne...
        old = self.terminal('-connect', 'machineA', 'bob')
        old.password('Mot de passe : ', USER_PASSWORD)
        old.expect('authentification refusée')                            # ...et l'ancien est refusé.
        self.assertEqual(old.process.wait(timeout=5), 1)
        admin.send('user passwd bob')                                     # L'admin redéfinit le mot de passe.
        admin.password('Nouveau mot de passe : ', ADMIN_PASSWORD)
        admin.password('Confirmation : ', ADMIN_PASSWORD)
        admin.expect('root@hostroot > ')
        self.connect('bob', password=ADMIN_PASSWORD)
        self.assertIn('alice', admin.command('user list'))
        self.assertIn('machineA', admin.command('host list'))

    def test_sessions_multiples_messages_et_livraison_differee(self):
        """2 sessions d'alice sur la même machine, write, wall, wall -n livré une seule fois, nettoyage après SIGTERM."""
        admin = self.admin()
        admin.command('host add machineA')
        self.add_user(admin, 'alice')
        self.add_user(admin, 'bob')
        one = self.connect()
        two = self.connect()                                              # Deuxième terminal, même compte, même machine.
        listing = admin.command('rusers')
        self.assertEqual(listing.count('alice\tmachineA\t'), 2)           # Deux sessions distinctes.
        admin.command('write alice@machineA Bonjour avec plusieurs mots')
        for term in (one, two):
            term.expect('root@hostroot : Bonjour avec plusieurs mots')    # Reçu dans les deux, sans rien taper.
        admin.command('wall Annonce immédiate')
        for term in (one, two):
            term.expect('[wall] : Annonce immédiate')
        admin.command('wall -n Message pour la prochaine connexion')      # bob est hors ligne à ce moment.
        for term in (one, two):
            term.expect('[wall] : Message pour la prochaine connexion')
        bob = self.connect('bob')
        self.assertIn('[wall -n] : Message pour la prochaine connexion', bob.login_output)   # Livré à la connexion.
        self.assertEqual((self.data / 'mail/bob').read_text(), '')        # Et retiré de la file d'attente.
        self.assertEqual(len(list((self.data / 'sessions').iterdir())), 4)   # root + 2 alice + bob.
        bob.send('exit')
        self.assertEqual(bob.process.wait(timeout=5), 0)
        again = self.connect('bob')
        self.assertNotIn('[wall -n]', again.login_output)                 # Pas livré une deuxième fois.
        output = again.command('who', 'bob@machineA > ')
        self.assertNotIn('[wall -n]', output)
        one.process.terminate()                                           # SIGTERM sur un des terminaux d'alice.
        self.assertEqual(one.process.wait(timeout=5), 143)                # 143 = 128 + 15 (trap 'exit 143' TERM).
        listing = admin.command('rusers')
        self.assertEqual(listing.count('alice\tmachineA\t'), 1)           # Sa session a bien été nettoyée.

    def test_refus_droits_noms_et_suppression_en_cours(self):
        """Refus sans droit, suppressions interdites, noms invalides, tentatives d'injection."""
        admin = self.admin()
        admin.command('host add machineA')
        admin.command('host add machineB')
        self.add_user(admin, 'alice')                                     # Droit sur machineA seulement.
        refused = self.terminal('-connect', 'machineB', 'alice')
        refused.expect('droit d’accès invalide')
        self.assertEqual(refused.process.wait(timeout=5), 1)
        user = self.connect()
        self.assertIn('droit d’accès invalide', user.command('rconnect machineB', 'alice@machineA > '))
        self.assertIn('session', admin.command('host del machineA'))      # Machine utilisée : refus.
        self.assertIn('connecté', admin.command('user del alice'))        # Compte connecté : refus.
        self.assertIn('session active', admin.command('user revoke alice machineA'))
        self.assertIn('ne peut pas', admin.command('host del hostroot'))
        self.assertIn('réservé', admin.command('user del root'))
        self.assertIn('invalide', admin.command('host add ../evasion'))   # Pas de sortie du dossier data/.
        self.assertIn('inconnue', user.command('touch /tmp/rvsh-interdit', 'alice@machineA > '))   # Pas de commande système.
        marker = Path(self.temp.name) / 'injection'
        self.assertIn('invalide', admin.command(f'host add $(touch${{IFS}}{marker})'))   # Tentative d'injection...
        self.assertFalse(marker.exists())                                 # ...qui n'a rien exécuté.
        user.send('exit')
        self.assertEqual(user.process.wait(timeout=5), 0)
        admin.command('user revoke alice machineA')                       # Maintenant que plus personne n'est connecté,
        admin.command('user del alice')                                   # les suppressions sont acceptées.
        admin.command('host del machineA')
        self.assertFalse((self.data / 'users/alice').exists())
        self.assertFalse((self.data / 'hosts/machineA').exists())

    def test_modifications_concurrentes_et_session_tuee(self):
        """Deux admins modifient en même temps : aucune perte (verrou flock). Session tuée par SIGKILL retirée."""
        admin = self.admin()
        second = self.admin(initial=False)
        # Envois simultanés dans deux processus ; aucune mise à jour ne doit se perdre.
        for index in range(8):
            admin.send(f'host add a{index}')
            second.send(f'host add b{index}')
            admin.expect('root@hostroot > ')
            second.expect('root@hostroot > ')
        hosts = admin.command('rhost')
        for index in range(8):
            self.assertIn(f'a{index}\n', hosts)
            self.assertIn(f'b{index}\n', hosts)
        self.add_user(admin, 'alice', ())
        for index in range(8):                                            # 16 grant simultanés sur le MÊME fichier grants.
            admin.send(f'user grant alice a{index}')
            second.send(f'user grant alice b{index}')
            admin.expect('root@hostroot > ')
            second.expect('root@hostroot > ')
        self.assertEqual(len((self.data / 'users/alice/grants').read_text().splitlines()), 16)
        for index in range(8):
            admin.send(f'user revoke alice a{index}')
            second.send(f'user revoke alice b{index}')
            admin.expect('root@hostroot > ')
            second.expect('root@hostroot > ')
        self.assertEqual((self.data / 'users/alice/grants').read_text(), '')
        admin.command('host add machineA')
        admin.command('user grant alice machineA')
        user = self.connect()
        user.process.kill()                                               # SIGKILL : rvsh ne peut pas nettoyer lui-même.
        user.process.wait(timeout=5)
        self.assertNotIn('alice\tmachineA\t', admin.command('rusers'))    # prune_sessions l'a retirée.
        self.assertEqual(len(list((self.data / 'sessions').iterdir())), 2)   # Il ne reste que les 2 admins.

    def test_dossier_existant_etranger_refuse_sans_modification(self):
        """RVSH_DATA_DIR pointe vers un dossier contenant autre chose : rvsh refuse et n'y touche pas."""
        self.data.mkdir(mode=0o755)
        marker = self.data / 'document-a-conserver'
        marker.write_text('contenu existant')
        original_mode = stat.S_IMODE(self.data.stat().st_mode)
        term = self.terminal('-admin')
        term.expect('fichiers étrangers')
        self.assertEqual(term.process.wait(timeout=5), 1)
        self.assertEqual(marker.read_text(), 'contenu existant')         # Fichier intact.
        self.assertEqual(stat.S_IMODE(self.data.stat().st_mode), original_mode)   # Droits intacts.
        self.assertFalse((self.data / '.rvsh-data').exists())            # Pas de marqueur ajouté.

    def test_initialisation_incomplete_et_mode_sans_reseau(self):
        """-connect avant toute initialisation ; confirmation différente : rien n'est créé."""
        term = self.terminal('-connect', 'machineA', 'alice')
        term.expect('réseau non initialisé')
        self.assertEqual(term.process.wait(timeout=5), 1)
        bad = self.terminal('-admin')
        bad.password('Nouveau mot de passe : ', ADMIN_PASSWORD)
        bad.password('Confirmation : ', 'autre-test')
        bad.expect('ne correspondent pas')
        self.assertEqual(bad.process.wait(timeout=5), 1)
        self.assertFalse((self.data / 'initialized').exists())
        self.admin()                                                      # Une nouvelle tentative correcte fonctionne.


if __name__ == '__main__':          # Exécuté seulement si on lance ce fichier directement.
    unittest.main(verbosity=2)      # verbosity=2 : affiche le nom de chaque test et son résultat.
