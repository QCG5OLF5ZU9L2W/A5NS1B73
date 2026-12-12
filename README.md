# A5NS1B73 – gehärteter Ansible-Host für abgesicherte Wartung

Leitsatz: **Eine Wartung darf fehlschlagen, aber nie dazu führen, dass ein Dienst nicht verfügbar ist.**

Lizenz: AGPL-3.0-or-later (siehe `LICENSE`).

> Stand: Grundaufbau. Noch nicht auf echtem Debian gelaufen.

## Installieren und aktualisieren: derselbe Aufruf

Debian 13 oder neuer, direkt als `root`, ohne `sudo`:

```bash
curl -fsSL https://raw.githubusercontent.com/QCG5OLF5ZU9L2W/A5NS1B73/main/bootstrap.sh | bash
```

oder

```bash
apt-get install -y git
git clone https://github.com/QCG5OLF5ZU9L2W/A5NS1B73 /opt/a5ns1b73
/opt/a5ns1b73/bootstrap.sh
```

`bootstrap.sh` macht immer dasselbe:

1. prüft das System (Debian, root, systemd, keine Wartung aktiv),
2. installiert `git`, `python3-venv` u. a. aus den Debian-Quellen,
3. holt bzw. aktualisiert den Stand nach `/opt/a5ns1b73` und läuft von dort weiter,
4. baut Ansible in einer eigenen Python-Umgebung, falls noch keine aktiv ist,
5. **nur beim Erstlauf** (kein Inventar vorhanden): zeigt eine kleine Eingabemaske für die
   Standortdaten und legt daraus das lokale Inventar und den Vault an,
6. startet `playbooks/ansible_host.yml` gegen diesen Host.

Jeder weitere Lauf ist derselbe Aufruf. Zusätzliche Argumente gehen an `ansible-playbook`,
z. B. ein Probelauf: `/opt/a5ns1b73/bootstrap.sh --check --diff`.

### Die Maske beim Erstlauf

```
 A5BOOT01                Ansible-Host einrichten                     12.12.26
                                                                     06:30:00
 Standortdaten eingeben, Eingabetaste druecken.

   Hostname . . . . . . . . . .   ansible______________________ Kurzname
   Domain . . . . . . . . . . .   example.org__________________ z.B. example.org
   Admin-Netze (SSH) . . . . .    192.0.2.0/24_________________ CIDR, Komma
   ntfy-Ziel . . . . . . . . .    https://ntfy.example.org/wart https://..., leer
   ntfy-Token . . . . . . . . .   ********_____________________ verdeckt, leer
   ProGet-Name . . . . . . . .    repo.example.org_____________ DNS-Name
   ProGet-Feed . . . . . . . .    chocolatey___________________ Feed in ProGet
   Netze fuer den Feed . . . .    198.51.100.0/24______________ CIDR, leer=lokal
   Zertifikatsquelle . . . . .    selbst_______________________ selbst, datei

 Geheimnisse landen verschluesselt im Vault, nicht im Inventar.

 J=Speichern   N=Aendern   A=Abbrechen
```

Die Maske verhindert, sich selbst auszusperren: Kommt die laufende SSH-Verbindung nicht aus
einem der Admin-Netze, wird nicht gespeichert. Ohne Terminal liest der Erstlauf die Antworten
aus einer Datei (`A5_ANTWORTEN=<datei>`, Zeilen `schluessel=wert`).

## Was auf dem Host liegt

| Pfad | Inhalt |
|---|---|
| `/opt/a5ns1b73` | dieses Repository (Stand, aus Git) |
| `/etc/a5/inventory` | Inventar des Standorts, lokales Git-Repository; Zustand, nie Ablauf |
| `/etc/a5/inventory/host_vars/<host>/vault.yml` | Geheimnisse, Vault-Kennung `host` |
| `/etc/credstore.encrypted/a5-vault-host.cred` | Schlüssel für die Kennung `host`, per `systemd-creds` an den Host bzw. das (v)TPM gebunden |
| `/opt/ansible-env/{aktiv,vorher}` | Ansible-Umgebungen (`ansible-version`) |
| `/var/log/a5` | Protokolle der Bootstrap-Läufe |

## Rollen des Ansible-Hosts

| Rolle | Aufgabe |
|---|---|
| `common` | Pakete aus Debian, Hostname, automatische Sicherheitsupdates, Journal, Zeit |
| `hardening` | SSH nur mit Schlüssel, nftables eingehend nur aus Admin-Netzen, auditd |
| `ntfy` | `a5-melden <Ergebnis> <Meldung>` für Meldungen per ntfy |
| `ansible_self` | Ansible monatlich bauen, prüfen, atomar aktivieren (`ansible-version`), Vault-Client |
| `proget` | ProGet als offizielles Container-Abbild (nur 127.0.0.1), nginx mit TLS davor |
| `proget_package_sync` | füllt ProGet aus dem Katalog (`app_katalog`), mit Hashprüfung, Timer, `last-run` |

ProGet und der Paketabruf sind fester Teil des Ansible-Hosts, kein Schalter. ProGet startet
leer; der Paketabruf füllt es aus dem Katalog. Den Feed (`proget_feed_name`, Verbindung zur
Chocolatey-Community-Quelle) einmalig in der ProGet-Oberfläche anlegen.

Jede Rolle hat wenige, dokumentierte Variablen mit Standardwert in `defaults/main.yml`.
Abweichungen pro Gruppe oder Host stehen im Inventar. Beispiel: `examples/inventory/`.

## Vaults und Freigabe

- **`host`**: wird für unbeaufsichtigte Läufe automatisch geöffnet (`a5-vault-client`).
- **jede andere Kennung**: nur mit ausdrücklicher Freigabe pro Lauf, z. B.
  `ansible-playbook --vault-id bereitstellung@/usr/local/sbin/a5-vault-client …`.
  Der Client fragt am Terminal oder ruft ein Freigabe-Programm
  `/etc/a5/vault-freigabe/<kennung>` auf (z. B. Bestätigung an einem FIDO2-Schlüssel).
  Ohne Terminal und ohne Freigabe-Programm gibt es kein Passwort.

Mehr dazu und zu Modulen: `docs/konzept.md`.

## ansible-version

```
ansible-version --status       aktive und vorherige Umgebung, letztes Ergebnis
ansible-version --update-now   bauen, prüfen, aktivieren
ansible-version --check        bauen und prüfen, nicht aktivieren
ansible-version --rollback     auf die vorherige Umgebung zurückschalten
```

Prüfungen vor dem Aktivieren: Start, Collections, lokaler Testlauf, WinRM-Bibliothek,
Syntax aller Playbooks, `ansible-lint` und ein nur lesender Probelauf von `ansible_host.yml`.
Aktiviert wird nur, wenn die Wartungssperre (`/run/lock/a5-maintenance.lock`) frei ist.

## Entwickeln

```bash
python3 -I tests/test_proget_package_sync.py
python3 -I tests/test_bootstrap.py          # braucht PyYAML
shellcheck bootstrap.sh roles/*/files/a5-* roles/ansible_self/files/ansible-version
yamllint . && ansible-lint
ANSIBLE_VAULT_IDENTITY_LIST=host@tests/vault-ci-passwort.txt \
  ansible-playbook -i examples/inventory playbooks/site.yml --syntax-check
```

Die CI (`.github/workflows/pruefung.yml`) führt das bei jedem Push aus, dazu `gitleaks`.

Der frühere Installer mit Schaltern und Bauplan liegt in `archiv/`.
