# A5NS1B73 – Ansible-Steuerhost für abgesicherte Wartung

Installer und Werkzeuge für einen gehärteten Ansible-Host auf **Debian** (12 oder neuer).

Leitsatz: **Eine Wartung darf fehlschlagen, aber nie dazu führen, dass ein Dienst nicht verfügbar ist.**
Das gilt auch für Ansible selbst: Eine neue Version wird erst gebaut und geprüft und dann
atomar aktiviert. Scheitert etwas, bleibt die bisherige Version aktiv.

Lizenz: AGPL-3.0-or-later.

## Installation

Direkt als `root`, ohne `sudo`:

```bash
apt-get update && apt-get install -y git
git clone https://github.com/QCG5OLF5ZU9L2W/A5NS1B73 /opt/a5ns1b73
/opt/a5ns1b73/install.sh
```

oder

```bash
curl -fsSL https://raw.githubusercontent.com/QCG5OLF5ZU9L2W/A5NS1B73/main/install.sh | bash
```

Der Installer ist wiederholbar. Er sichert jede Datei, die er ändert, nach
`/root/a5-backup-<Zeitstempel>/` und löscht nichts.

### Vollständig und reproduzierbar

Der Host wird aus drei Dingen gebaut. Nur das dritte liegt nicht in Git:

| Was | Wo | Wiederaufbau |
|---|---|---|
| Programme und Units | dieses Repository (Commit) | `A5_REF` |
| Einstellungen und exakte Versionen | **Bauplan** (`a5-bauplan`) | `A5_BAUPLAN=<Datei>` |
| Geheimnisse und Daten | SSH-Schlüssel, API-Keys, Vault, ProGet-Daten | von Hand bzw. aus der Sicherung |

**Einstellungen:** Der Installer schreibt die verwendeten Werte nach
`/etc/a5ns1b73/install.conf`. Ein späterer Lauf ohne Angaben baut deshalb denselben Host.
Wer mag, legt die Datei vorher an und startet nur den Einzeiler.

**Bauplan:** Nach jeder Installation und nach jeder erfolgreichen Ansible-Aktualisierung
schreibt `a5-bauplan` nach `/var/lib/a5ns1b73/bauplan/`: Einstellungen, Commit dieses
Repositorys, exakte Versionen von Ansible, Python-Paketen und Collections, Prüfsumme des
ProGet-Abbilds, Einstellungsdateien ohne Geheimnisse und die Debian-Paketliste.
Der Bauplan gehört in die Sicherung bzw. ins private Standort-Repository.

**Wiederaufbau** auf einer frischen Debian-VM:

```bash
apt-get update && apt-get install -y git
git clone https://github.com/QCG5OLF5ZU9L2W/A5NS1B73 /opt/a5ns1b73
A5_BAUPLAN=/root/bauplan-<Zeitstempel>.tgz /opt/a5ns1b73/install.sh
```

Das ergibt denselben Stand des Repositorys, dieselben Einstellungen, dieselben Versionen
und dasselbe ProGet-Abbild. Danach laufen die Aktualisierungen wieder normal weiter.
Debian-Pakete kommen in der dann aktuellen Fassung der Debian-Quellen; die Paketliste im
Bauplan dient dem Vergleich.

### Einstellungen des Installers

| Variable | Standard | Wirkung |
|---|---|---|
| `A5_REF` | `main` | Stand des Repositorys |
| `A5_SSH_HARDEN` | `yes` | SSH nur mit Schlüssel. Greift nur, wenn `/root/.ssh/authorized_keys` nicht leer ist |
| `A5_FIREWALL` | `yes` | nftables: eingehend nur SSH |
| `A5_SSH_FROM` | leer | SSH nur aus diesen IPv4-Netzen, z. B. `192.0.2.0/24` |
| `A5_KERBEROS` | `no` | Kerberos für WinRM |
| `A5_SKIP_ANSIBLE` | `no` | nur das System vorbereiten |
| `A5_PROGET_SYNC` | `no` | ProGet-Paketabruf installieren |
| `A5_PROGET` | `no` | ProGet als Container mit nginx davor |
| `A5_PROGET_HOST` | leer | DNS-Name für ProGet |
| `A5_HTTPS_FROM` | leer | HTTPS zu ProGet nur aus diesen IPv4-Netzen |

## Was installiert wird

- **Aus den Debian-Quellen:** `git`, `python3`, `python3-venv`, `openssh-client`,
  `unattended-upgrades`, `nftables`, `auditd`.
- **Ansible** nach der Empfehlung des Projekts mit `pip` in einer eigenen Python-Umgebung
  (`/opt/ansible-env/<Zeitstempel>`), nicht aus dem Debian-Paket. `aktiv` und `vorher`
  sind Symlinks; `/usr/local/bin/ansible*` zeigt auf `aktiv`.
- **Collections** aus Ansible Galaxy in dieselbe Umgebung (siehe `requirements.yml`).
- **Härtung:** automatische Debian-Sicherheitsupdates, SSH nur mit Schlüssel,
  eingehende Firewall, auditd-Regeln, begrenztes Journal.

Ausgehende Firewall-Regeln, Inventar, Vault und Playbooks sind standortabhängig und
gehören in ein **privates** Repository.

## ansible-version

```
ansible-version --status       aktive und vorherige Umgebung, letztes Ergebnis
ansible-version --update-now   bauen, prüfen, aktivieren
ansible-version --check        bauen und prüfen, nicht aktivieren
ansible-version --rollback     auf die vorherige Umgebung zurückschalten
```

Ein Timer prüft täglich, ob ein Lauf fällig ist: am ersten Dienstag im Monat, nach einem
Fehlschlag täglich, spätestens nach 35 Tagen. Aktiviert wird nur, wenn die gemeinsame
Wartungssperre (`/run/lock/a5-maintenance.lock`) frei ist.

Prüfungen vor dem Aktivieren: Start von Ansible, Collections, lokaler Testlauf,
WinRM-Bibliothek. Mit `SITE_DIR` in `/etc/default/ansible-self` zusätzlich Syntaxprüfung
aller Playbooks, `ansible-lint` und optional ein nur lesender Probelauf (`CHECK_PLAYBOOK`).

Ergebnis in `/var/lib/ansible-self/last-run` (`key=value`):
`time`, `epoch`, `result`, `message`, `last_ok_epoch`, `attempt_day`, `attempts`, `versions`.

## ProGet

ProGet gibt es für Linux laut Hersteller nur als Container-Abbild. Mit `A5_PROGET=yes`
installiert der Installer `docker.io` und `nginx` aus den Debian-Quellen und startet das
offizielle Abbild als systemd-Dienst `proget.service`. Der Container lauscht nur auf
`127.0.0.1:8624`; nach außen spricht nginx mit TLS.

- Daten: `/var/lib/proget/{packages,database,backups}` – diese Verzeichnisse sichern.
- Einstellungen: `/etc/default/proget` (Abbild, Datenpfad, Port).
- Zertifikat: `/etc/nginx/proget-tls/current/fullchain.pem` und `key.pem`. Solange es fehlt,
  richtet der Installer nginx nicht ein; danach den Installer erneut starten.
- Ein Paketserver auf dem Steuerhost vergrößert dessen Angriffsfläche. `A5_HTTPS_FROM`
  auf die Netze beschränken, die Pakete abrufen.

## proget-package-sync

Ruft stabile Chocolatey-Pakete samt Abhängigkeiten über einen ProGet-Feed ab, damit ProGet
sie vorhält. Prüft Pakethash und Paketidentität, führt nie Paketskripte aus und vergleicht
auf Wunsch mit der Herstellerversion. Braucht nur HTTPS zum Feed; ProGet selbst läuft woanders.

- Einstellungen: `/etc/proget-package-sync.json` (Vorlage: `files/proget-package-sync.json.example`)
- API-Schlüssel (optional): `/etc/proget-package-sync.api-key`, nur für root lesbar
- Bericht: `/var/lib/proget-package-sync/status.json`, Ergebnis: `last-run` daneben
- `PARTIAL`: alles abgerufen, aber ein Paket liegt hinter der Herstellerversion
- Tests: `python3 -I tests/test_proget_package_sync.py`

## Regeln für Beiträge

Siehe `AGENTS.md`. Kurz: nichts Standortbezogenes (Hostnamen, Adressen, Domains, Zugangsdaten,
auch kein verschlüsselter Vault) in dieses Repository.
