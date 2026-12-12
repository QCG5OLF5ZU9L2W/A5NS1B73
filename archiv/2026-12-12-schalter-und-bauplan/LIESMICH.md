# Archiv: Installer mit Schaltern und Bauplan (bis 12.12.2026)

Abgelöst durch `bootstrap.sh` und das Playbook `playbooks/ansible_host.yml`.
Nur zum Nachlesen aufbewahrt, nicht mehr verwenden.

- `install.sh`: Bash-Installer mit optionalen Bausteinen per Schalter (`A5_PROGET=yes` …).
  Abgelehnt: ProGet und Paketabruf sind fester Teil des Ansible-Hosts, keine Option.
- `a5-bauplan`: hielt Einstellungen und exakte Versionen fest. Abgelehnt: Git und das
  Inventar sind die Quelle, Ansible bleibt immer aktuell.
- `README.md`: Doku zu diesem Stand.

Was weiterlebt, ist in Rollen umgezogen (`roles/*/files`, `roles/*/templates`).
