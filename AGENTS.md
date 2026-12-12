# AGENTS.md

Regeln für alle, die in diesem Repository arbeiten – Menschen und KI-Agenten.
Dieses Repository ist **öffentlich**. Die Fassung mit Standortdetails liegt im privaten Repository.

## Leitsatz
Eine Wartung darf fehlschlagen, aber nie dazu führen, dass ein Dienst nicht verfügbar ist.

## Was hier nicht hineingehört
- Hostnamen, IP-Adressen, Domains, interne URLs, Kundennamen, Zeitfenster, Netzpläne.
- Zugangsdaten jeder Art – auch kein verschlüsselter Vault.
- Beispiele nur mit `example.org` und Dokumentationsnetzen (RFC 5737).
- Was einmal veröffentlicht war, gilt als kompromittiert und wird rotiert.

## Technische Regeln
1. **Debian, direkt als root, ohne sudo.**
2. **Herkunft der Software:** zuerst die Vorgabe des jeweiligen Projekts, sonst die der
   Community; Pakete aus den Debian-Quellen, soweit dort vorhanden.
3. **Wiederholbar:** Jeder Installer kann beliebig oft laufen und ändert nur Abweichungen.
4. **Nichts löschen:** Vor dem Überschreiben sichern. Einstellungen des Betreibers
   (`/etc/default/*`, `ansible.cfg`) nur anlegen, nie überschreiben.
5. **Erst prüfen, dann umschalten:** Änderungen an laufender Software werden gebaut, geprüft
   und atomar aktiviert; der vorherige Stand bleibt als Rückfall erhalten.
6. **Zeitlimits:** Jeder Schritt hat ein Zeitlimit. `TimeoutStartSec=infinity` ist verboten.
7. **Nicht während einer Wartung umschalten:** gemeinsame Sperre `/run/lock/a5-maintenance.lock`.
8. **Nichts fest verdrahten:** Zeitlimits, Fristen und Pfade sind Einstellungen mit Standardwert.
9. **Nur Mindestversionen** in `requirements.*`; die verwendeten Versionen werden je Lauf protokolliert.

## Ergebnisvertrag
Jeder Updater schreibt atomar eine `last-run`-Datei (`key=value`) mit
`time`, `epoch`, `result`, `message`, `last_ok_epoch`, `attempt_day`, `attempts`.

| Code | Bedeutung |
|---|---|
| `OK` | aktualisiert und geprüft |
| `PARTIAL` | System gesund und freigegeben, einzelne Pakete fehlgeschlagen |
| `RECOVERED` | manuelle Wiederherstellung erfolgreich |
| `FAILED_NO_CHANGE` | Abbruch vor jeder Änderung |
| `FAILED_ONLINE` | Fehler, Dienst war nie gesperrt |
| `FAILED_RELEASED` | Fehler, automatisch wiederhergestellt und freigegeben |
| `FAILED_ROLLED_BACK` | Fehler, auf vorherigen Stand zurückgesetzt |
| `FAILED_LOCKED` | Fehler und Wiederherstellung gescheitert; Sperre bleibt, Alarm |

## Aufbau
- `bootstrap.sh`: Installer und Updater in einem; baut Ansible und startet `playbooks/ansible_host.yml`.
- `roles/<name>/`: eine Rolle je Aufgabe, Variablen mit Standardwert in `defaults/main.yml`.
- Ein Modul ist eine Rolle plus eine Inventar-Gruppe. Das Inventar beschreibt Zustand, nie Ablauf.
- Neue Variablen nur, wo die Lebensrealität sie braucht; jede mit Standardwert und Kommentar.
- `archiv/`: abgelöste Ansätze, nur zum Nachlesen. Nichts löschen, verschieben.

## Vor jedem Commit
- `shellcheck`, `yamllint`, `ansible-lint` (Profil production), Syntax-Check, Unit-Tests (siehe README).
- Suche nach Standortbezug und Geheimnissen (z. B. `gitleaks`).
- Sprache in Kommentaren, Meldungen und Doku: Deutsch.
