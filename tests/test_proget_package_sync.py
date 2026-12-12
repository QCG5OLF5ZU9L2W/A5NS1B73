# SPDX-License-Identifier: AGPL-3.0-or-later
import importlib.machinery, importlib.util, tempfile, unittest
from datetime import datetime, timezone
from pathlib import Path

path = str(Path(__file__).resolve().parent.parent / 'roles' / 'proget_package_sync' / 'files' / 'proget-package-sync')
loader = importlib.machinery.SourceFileLoader('pps', path)
pps = importlib.util.module_from_spec(importlib.util.spec_from_loader('pps', loader))
loader.exec_module(pps)

class Versionen(unittest.TestCase):
    def test_vergleich(self):
        self.assertLess(pps.version('8.9.9'), pps.version('v8.9.9.1'))
        self.assertEqual(pps.version('162.0'), pps.version('162.0.0'))
        with self.assertRaises(ValueError):
            pps.version('1.0-beta')
    def test_bereiche(self):
        self.assertTrue(pps.fits('2.0', '1.5'))
        self.assertFalse(pps.fits('1.0', '1.5'))
        self.assertTrue(pps.fits('1.5', '[1.5]'))
        self.assertTrue(pps.fits('1.9', '[1.0,2.0)'))
        self.assertFalse(pps.fits('2.0', '[1.0,2.0)'))
        with self.assertRaises(ValueError):
            pps.fits('1.0', '(1.0]')

class Ergebnis(unittest.TestCase):
    def test_outcome(self):
        self.assertEqual(pps.outcome({'errors': 0, 'lagging': 0, 'cached_packages': [1]})[0], 'OK')
        self.assertEqual(pps.outcome({'errors': 1, 'lagging': 1, 'cached_packages': []})[0], 'PARTIAL')
        self.assertEqual(pps.outcome({'errors': 2, 'lagging': 1, 'cached_packages': []})[0], 'FAILED_ONLINE')
    def test_last_run(self):
        with tempfile.TemporaryDirectory() as d:
            state = Path(d) / 'status.json'
            t = datetime(2026, 1, 5, 12, 0, tzinfo=timezone.utc)
            pps.save_last_run(state, 'OK', 'gut', t)
            pps.save_last_run(state, 'FAILED_ONLINE', 'zwei\nZeilen', t)
            data = dict(l.split('=', 1) for l in (Path(d) / 'last-run').read_text().splitlines())
            self.assertEqual(data['result'], 'FAILED_ONLINE')
            self.assertEqual(data['attempts'], '2')
            self.assertEqual(data['last_ok_epoch'], str(int(t.timestamp())))
            self.assertEqual(data['message'], 'zwei Zeilen')

class Einstellungen(unittest.TestCase):
    def test_nur_https_ohne_zugangsdaten(self):
        for url in ('http://repo.example.org/nuget/x', 'https://u:p@repo.example.org/nuget/x'):
            with self.assertRaises(ValueError):
                pps.Sync({'feed_url': url, 'api_key_file': '/nonexistent'})
    def test_http_nur_lokal(self):
        pps.Sync({'feed_url': 'http://127.0.0.1:8624/nuget/x', 'api_key_file': '/nonexistent'})
        pps.Sync({'feed_url': 'http://[::1]:8624/nuget/x', 'api_key_file': '/nonexistent'})
        with self.assertRaises(ValueError):
            pps.Sync({'feed_url': 'http://127.0.0.1.example.org/nuget/x', 'api_key_file': '/nonexistent'})
    def test_unbekannte_herstellerquelle(self):
        s = pps.Sync({'feed_url': 'https://repo.example.org/nuget/x', 'api_key_file': '/nonexistent'})
        with self.assertRaises(ValueError):
            s.vendor('gibtsnicht')

if __name__ == '__main__':
    unittest.main()
