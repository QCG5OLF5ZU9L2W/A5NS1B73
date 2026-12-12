# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests fuer bootstrap.sh (Pruefungen, Antwortdatei, Inventar) und a5-vault-client."""
import os, subprocess, tempfile, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BOOTSTRAP = ROOT / 'bootstrap.sh'
CLIENT = ROOT / 'roles' / 'ansible_self' / 'files' / 'a5-vault-client'


def bash(script, **env):
    """Fuehrt Bash mit den Funktionen von bootstrap.sh aus, ohne Terminal."""
    full = dict(os.environ, A5_NUR_FUNKTIONEN='1', **env)
    full.pop('SSH_CONNECTION', None)
    full.update(env)
    return subprocess.run(['setsid', 'bash', '-c', f'source "{BOOTSTRAP}"; set +e; {script}'],
                          env=full, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)


class Pruefungen(unittest.TestCase):
    def ok(self, func, value):
        return bash(f'{func} "$1"; echo rc=$?'.replace('"$1"', repr(value))).stdout.strip().endswith('rc=0')

    def test_hostname(self):
        self.assertTrue(self.ok('ist_hostname', 'ansible'))
        self.assertTrue(self.ok('ist_hostname', 'a5-ansible-01'))
        for bad in ('', 'Ansible', 'ansible.example.org', '-x', 'a b'):
            self.assertFalse(self.ok('ist_hostname', bad), bad)

    def test_domain(self):
        self.assertTrue(self.ok('ist_domain', 'example.org'))
        self.assertTrue(self.ok('ist_domain', 'intern.example.org'))
        for bad in ('', 'example', 'exa mple.org', 'example.org.', "x'.org"):
            self.assertFalse(self.ok('ist_domain', bad), bad)

    def test_url(self):
        self.assertTrue(self.ok('ist_url', ''))
        self.assertTrue(self.ok('ist_url', 'https://ntfy.example.org/wartung'))
        for bad in ('http://ntfy.example.org/x', 'https://u:p@ntfy.example.org/x', "https://x.org/'a"):
            self.assertFalse(self.ok('ist_url', bad), bad)

    def test_netze(self):
        r = bash('netze_normal "192.0.2.7/24, 2001:db8::/48" ja')
        self.assertEqual(r.stdout.strip(), '192.0.2.0/24,2001:db8::/48')
        self.assertNotEqual(bash('netze_normal "" ja').returncode, 0)
        self.assertEqual(bash('netze_normal "" nein').stdout.strip(), '')
        self.assertNotEqual(bash('netze_normal "0.0.0.0/0" ja').returncode, 0)
        self.assertNotEqual(bash('netze_normal "192.0.2.300/24" ja').returncode, 0)

    def test_aussperrung(self):
        r = bash('ssh_quelle_im_netz 192.0.2.0/24; echo rc=$?', SSH_CONNECTION='198.51.100.9 5000 192.0.2.1 22')
        self.assertIn('rc=1', r.stdout)
        r = bash('ssh_quelle_im_netz 198.51.100.0/24; echo rc=$?', SSH_CONNECTION='198.51.100.9 5000 192.0.2.1 22')
        self.assertIn('rc=0', r.stdout)


class Inventar(unittest.TestCase):
    def schreiben(self, antworten):
        d = tempfile.mkdtemp()
        datei = Path(d) / 'antworten'
        datei.write_text(antworten)
        r = bash(f'set -e; antworten_lesen "{datei}"; inventar_schreiben', A5_ETC=d)
        return d, r

    def test_inventar(self):
        import yaml
        d, r = self.schreiben('hostname=ansible\ndomain=example.org\nadmin_netze=192.0.2.0/24\n'
                              'proget_name=repo.example.org\nfeed_netze=198.51.100.0/24\n')
        self.assertEqual(r.returncode, 0, r.stderr)
        hosts = yaml.safe_load((Path(d) / 'inventory/hosts.yml').read_text())
        self.assertIn('ansible.example.org', hosts['all']['children']['ansible_host']['hosts'])
        hv = yaml.safe_load((Path(d) / 'inventory/host_vars/ansible.example.org/main.yml').read_text())
        self.assertEqual(hv['a5_admin_netze'], ['192.0.2.0/24'])
        self.assertEqual(hv['proget_feed_netze'], ['198.51.100.0/24'])
        self.assertEqual(hv['proget_feed_name'], 'chocolatey')
        self.assertEqual(hv['proget_tls_quelle'], 'selbst')
        self.assertNotIn('token', (Path(d) / 'inventory/host_vars/ansible.example.org/main.yml').read_text())
        kat = yaml.safe_load((Path(d) / 'inventory/group_vars/all/katalog.yml').read_text())
        self.assertEqual(kat['app_katalog'], [{'id': 'chocolatey'}])

    def test_fehlerhafte_antworten(self):
        _, r = self.schreiben('hostname=ansible\ndomain=example.org\nadmin_netze=\n')
        self.assertNotEqual(r.returncode, 0)
        _, r = self.schreiben('hostname=ansible\ndomain=example.org\nadmin_netze=192.0.2.0/24\nunsinn=1\n')
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('Unbekannter Schluessel', r.stderr)


class VaultClient(unittest.TestCase):
    def run_client(self, vault_id, **env):
        full = dict(os.environ, **env)
        return subprocess.run(['setsid', str(CLIENT), '--vault-id', vault_id], env=full,
                              capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)

    def test_ohne_terminal_keine_freigabe(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.run_client('bereitstellung', A5_FREIGABE_DIR=d)
            self.assertNotEqual(r.returncode, 0)
            self.assertEqual(r.stdout, '')
            self.assertIn('ausdrueckliche Freigabe', r.stderr)

    def test_freigabe_programm(self):
        with tempfile.TemporaryDirectory() as d:
            prog = Path(d) / 'bereitstellung'
            prog.write_text('#!/bin/sh\necho geheim-aus-freigabe\n')
            prog.chmod(0o700)
            r = self.run_client('bereitstellung', A5_FREIGABE_DIR=d)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(r.stdout.strip(), 'geheim-aus-freigabe')

    def test_host_ohne_credential(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.run_client('host', A5_CRED_DIR=d)
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('fehlt', r.stderr)

    def test_ungueltige_kennung(self):
        r = self.run_client('../host')
        self.assertNotEqual(r.returncode, 0)


if __name__ == '__main__':
    unittest.main()
