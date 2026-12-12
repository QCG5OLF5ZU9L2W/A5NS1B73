# Konzept

## Installer = Updater

`bootstrap.sh` ist klein und konkret. Er bereitet nur vor, was Ansible selbst braucht, und
startet dann das Playbook. Alles andere ist Ansible. Der Erstlauf unterscheidet sich nur
durch die Maske, die das Inventar anlegt.

## Inventar: Zustand, nie Ablauf

- Das Inventar sagt, **welche** Systeme es gibt und **wo** sie vom Standard abweichen
  (Fakten, Abweichungen, Soll-Listen wie `apps:`).
- **Wie** gewartet wird, steht in den Rollen: fester Ablauf nach dem Updater-Vertrag
  (`Vorprüfung → Sperre → Sicherung → Änderung → Prüfung → Freigabe`).
- Jede Rolle hat wenige, dokumentierte Variablen mit Standardwert (Zeitlimits, Neustart
  erlaubt …). Werte pro Gruppe oder Host kommen aus dem Inventar.
- Ein Inventar, das Abläufe beschreibt (Schritte, Reihenfolgen, Bedingungen), wird
  vermieden: dann wäre es eine zweite, schlecht testbare Programmiersprache.

## Module

Ein Modul ist **eine Rolle plus eine Inventar-Gruppe**. Wer in der Gruppe steht, bekommt die
Rolle. `playbooks/site.yml` enthält je Modul ein Play.

Zwei Arten:

1. **Betriebssystem-Wartung** (generisch, je Betriebssystem eine Rolle):
   z. B. `linux_updates` (apt), `windows_maintenance` (eine Engine für alle Windows-Server).
2. **Anwendungs-Updater**: eine Rolle je Anwendung, mit Umsetzungen je Betriebssystem, z. B.

   ```
   roles/nextcloud_update/tasks/main.yml      wählt nach ansible_facts['os_family']
   roles/nextcloud_update/tasks/Debian.yml
   roles/nextcloud_update/tasks/Windows.yml
   roles/nextcloud_update/tasks/FreeBSD.yml
   ```

Jeder Updater läuft auch ohne Ansible (`--check`, `--run`, `--recover`) und schreibt
`last-run` nach dem Ergebnisvertrag (siehe `AGENTS.md`).

### Server und Arbeitsplätze

- **Server**: Soll-Zustand aus dem Inventar (`apps:` wird installiert, `apps_absent:` entfernt).
- **Arbeitsplätze**: Nutzer installieren ggf. selbst. Aktualisiert wird **alles Installierte,
  das im Katalog steht**, auch ohne Eintrag in `apps:`. Unbekannte Software wird gemeldet.
  Pflicht-Anwendungen stehen in `apps:`.

## Vault-Kennungen

| Kennung | Öffnet | Zweck |
|---|---|---|
| `host` | automatisch (`systemd-creds`, an Host/vTPM gebunden) | Geheimnisse für unbeaufsichtigte Wartung |
| jede andere, z. B. `bereitstellung` | nur mit ausdrücklicher Freigabe pro Lauf | Rechte, die nie unbeaufsichtigt genutzt werden sollen |

Freigabe über `a5-vault-client`: Abfrage am Terminal oder ein Freigabe-Programm unter
`/etc/a5/vault-freigabe/<kennung>`, das das Passwort erst nach einer Bestätigung ausgibt
(z. B. FIDO2-Schlüssel berühren). Der Schlüssel einer solchen Kennung liegt **nicht** auf dem
Host. Vaults mit eigener Kennung werden mit `--encrypt-vault-id <kennung>` verschlüsselt.

## Vorgesehen, noch nicht gebaut

Nur die Schnittstelle steht fest; die Module folgen einzeln.

- **Hardware-Inventur**: aus den Ansible-Facts, nur lesend, Bericht je Host.
- **VM-Bereitstellung** (Proxmox-Vorlagen mit cloud-init bzw. cloudbase-init, `community.general`):
  - nur auf ausdrücklichen Auslöser (eigenes Playbook, nie per Timer),
  - eigenes Proxmox-Token, auf einen Pool beschränkt, **ohne Löschrecht**,
  - Token in einem Vault mit eigener Kennung, Freigabe pro Lauf (siehe oben),
  - danach nimmt das normale Inventar die neue VM auf (Erstlauf meldet nur).
- **Wächter** (Überwachung von `last-run`, Timer, Erreichbarkeit) und Totmannschalter.
- **Ausgehende Firewall-Regeln** des Ansible-Hosts.

Fernsteuerung (Remote-Desktop, Fernwartungswerkzeuge) läuft **nie** auf dem Ansible-Host.
