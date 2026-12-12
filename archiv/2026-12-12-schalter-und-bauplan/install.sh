#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Installer fuer einen Ansible-Steuerhost auf Debian (12 oder neuer).
#
# Laeuft direkt als root, ohne sudo. Wiederholbar: ein zweiter Lauf aendert
# nur, was abweicht. Vorhandene Dateien werden vor dem Ueberschreiben gesichert,
# nichts wird geloescht.
#
#   git clone https://github.com/QCG5OLF5ZU9L2W/A5NS1B73 /opt/a5ns1b73 && /opt/a5ns1b73/install.sh
#   curl -fsSL https://raw.githubusercontent.com/QCG5OLF5ZU9L2W/A5NS1B73/main/install.sh | bash
#
# Einstellungen stehen in /etc/a5ns1b73/install.conf (NAME=wert). Der Installer
# schreibt die verwendeten Werte dorthin; ein spaeterer Lauf ohne Angaben baut
# deshalb denselben Host. Umgebungsvariablen haben Vorrang vor der Datei.
#
#   A5_BAUPLAN=<datei.tgz>  Host genau so wieder aufbauen, wie a5-bauplan ihn festgehalten hat
#   A5_REF=<tag|commit>     genau diesen Stand installieren (Reproduzierbarkeit; Standard: main)
#   A5_SSH_HARDEN=yes|no    SSH haerten (nur wenn root einen Schluessel hinterlegt hat; Standard: yes)
#   A5_FIREWALL=yes|no      eingehenden Verkehr mit nftables auf SSH beschraenken (Standard: yes)
#   A5_SSH_FROM=<CIDR,...>  SSH nur aus diesen IPv4-Netzen (Standard: von ueberall)
#   A5_KERBEROS=yes|no      Kerberos-Unterstuetzung fuer WinRM (Standard: no)
#   A5_SKIP_ANSIBLE=yes     nur das System vorbereiten, Ansible nicht bauen
#   A5_PROGET_SYNC=yes|no   ProGet-Paketabruf installieren (Standard: no)
#   A5_PROGET=yes|no        ProGet (offizielles Container-Abbild) mit nginx davor (Standard: no)
#   A5_PROGET_HOST=<name>   DNS-Name fuer ProGet, z. B. repo.example.org
#   A5_HTTPS_FROM=<CIDR,..> HTTPS zu ProGet nur aus diesen IPv4-Netzen (Standard: von ueberall)
set -Eeuo pipefail
umask 022

CONF=/etc/a5ns1b73/install.conf
LOCK_DIR=/etc/a5ns1b73/lock
SETTINGS=(A5_REPO_URL A5_REF A5_SSH_HARDEN A5_FIREWALL A5_SSH_FROM A5_KERBEROS A5_SKIP_ANSIBLE
          A5_PROGET_SYNC A5_PROGET A5_PROGET_HOST A5_HTTPS_FROM)
A5_BAUPLAN=${A5_BAUPLAN:-}
REF_GIVEN=${A5_REF+x}
load_conf() {   # Datei lesen, Umgebungsvariablen behalten Vorrang
    local v; local -A keep=()
    for v in "${SETTINGS[@]}"; do [[ -n ${!v+x} ]] && keep[$v]=${!v}; done
    # shellcheck disable=SC1090
    [[ -r $1 ]] && . "$1"
    for v in "${!keep[@]}"; do printf -v "$v" '%s' "${keep[$v]}"; done
}
if [[ -n $A5_BAUPLAN ]]; then
    [[ -r $A5_BAUPLAN ]] || { echo "FEHLER: Bauplan nicht lesbar: $A5_BAUPLAN" >&2; exit 1; }
    PLAN=$(mktemp -d)
    tar xzf "$A5_BAUPLAN" -C "$PLAN" --no-same-owner
    [[ -e $CONF ]] || load_conf "$PLAN/etc/install.conf"
    # Ohne andere Angabe genau den festgehaltenen Stand des Repositorys nehmen.
    if [[ -z $REF_GIVEN && -s $PLAN/repo-commit && $(cat "$PLAN/repo-commit") != unbekannt ]]; then
        A5_REF=$(cat "$PLAN/repo-commit")
    fi
fi
load_conf "$CONF"
A5_REPO_URL=${A5_REPO_URL:-https://github.com/QCG5OLF5ZU9L2W/A5NS1B73}
A5_REF=${A5_REF:-main}
A5_DIR=/opt/a5ns1b73
A5_SSH_HARDEN=${A5_SSH_HARDEN:-yes}
A5_FIREWALL=${A5_FIREWALL:-yes}
A5_SSH_FROM=${A5_SSH_FROM:-}
A5_KERBEROS=${A5_KERBEROS:-no}
A5_SKIP_ANSIBLE=${A5_SKIP_ANSIBLE:-no}
A5_PROGET_SYNC=${A5_PROGET_SYNC:-no}
A5_PROGET=${A5_PROGET:-no}
A5_PROGET_HOST=${A5_PROGET_HOST:-}
A5_HTTPS_FROM=${A5_HTTPS_FROM:-}
BACKUP_DIR=/root/a5-backup-$(date +%Y%m%d-%H%M%S)
export DEBIAN_FRONTEND=noninteractive

say()  { echo "==> $*"; }
warn() { echo "WARNUNG: $*" >&2; }
die()  { echo "FEHLER: $*" >&2; exit 1; }
trap 'die "Abbruch in Zeile $LINENO. Bereits Erledigtes bleibt; der Installer kann erneut gestartet werden."' ERR

# ---- 1. Voraussetzungen -----------------------------------------------------
[[ $EUID == 0 ]] || die 'Direkt als root ausfuehren (kein sudo noetig).'
[[ -r /etc/os-release ]] || die '/etc/os-release fehlt.'
# shellcheck disable=SC1091
. /etc/os-release
[[ ${ID:-} == debian ]] || die "Nur Debian wird unterstuetzt (gefunden: ${ID:-unbekannt})."
[[ ${VERSION_ID%%.*} =~ ^[0-9]+$ ]] && (( ${VERSION_ID%%.*} >= 12 )) || die "Debian 12 oder neuer noetig (gefunden: ${VERSION_ID:-unbekannt})."
[[ -d /run/systemd/system ]] || die 'systemd wird benoetigt.'
for v in A5_SSH_HARDEN A5_FIREWALL A5_KERBEROS A5_SKIP_ANSIBLE A5_PROGET_SYNC A5_PROGET; do
    [[ ${!v} == yes || ${!v} == no ]] || die "$v muss yes oder no sein."
done
[[ -z $A5_SSH_FROM || $A5_SSH_FROM =~ ^[0-9./,]+$ ]] || die 'A5_SSH_FROM: nur IPv4-Netze, durch Komma getrennt.'
[[ -z $A5_HTTPS_FROM || $A5_HTTPS_FROM =~ ^[0-9./,]+$ ]] || die 'A5_HTTPS_FROM: nur IPv4-Netze, durch Komma getrennt.'
[[ -z $A5_PROGET_HOST || $A5_PROGET_HOST =~ ^[A-Za-z0-9.-]+$ ]] || die 'A5_PROGET_HOST: ungueltiger DNS-Name.'

apt_install() { apt-get install -y --no-install-recommends "$@"; }

backup() {   # vorhandene Datei sichern (Kopie), nie loeschen
    [[ -e $1 ]] || return 0
    mkdir -p "$BACKUP_DIR$(dirname "$1")"
    cp -a -- "$1" "$BACKUP_DIR$1"
}

put() {   # put <quelle> <ziel> <modus> - nur schreiben, wenn abweichend; vorher sichern
    if [[ -e $2 ]] && cmp -s "$1" "$2"; then return 0; fi
    backup "$2"
    install -D -m "$3" "$1" "$2"
    CHANGED+=("$2")
}

put_new() {   # nur anlegen, wenn die Datei fehlt (Einstellungen des Betreibers bleiben)
    [[ -e $2 ]] || { install -D -m "$3" "$1" "$2"; CHANGED+=("$2"); }
}
CHANGED=()

# ---- 1b. Bauplan: festgehaltene Einstellungen und Versionen bereitlegen -----
if [[ -n $A5_BAUPLAN ]]; then
    say "Bauplan vom $(cat "$PLAN/erstellt" 2>/dev/null || echo '?') wird angewendet"
    install -d -m 0755 /etc/a5ns1b73 "$LOCK_DIR"
    for f in versions.txt collections.yml proget-abbild repo-commit; do
        [[ -s $PLAN/$f ]] && install -m 0644 "$PLAN/$f" "$LOCK_DIR/$f"
    done
    [[ -s $PLAN/etc/ansible-self ]] && put_new "$PLAN/etc/ansible-self" /etc/default/ansible-self 0644
    [[ -s $PLAN/etc/proget-package-sync.json ]] && put_new "$PLAN/etc/proget-package-sync.json" /etc/proget-package-sync.json 0600
    if [[ -s $PLAN/etc/proget && ! -e /etc/default/proget ]]; then
        tmp=$(mktemp); cp "$PLAN/etc/proget" "$tmp"
        # Genau das festgehaltene Abbild (Pruefsumme) statt eines beweglichen Etiketts.
        [[ -s $PLAN/proget-abbild ]] && sed -i "s|^PROGET_IMAGE=.*|PROGET_IMAGE=$(cat "$PLAN/proget-abbild")|" "$tmp"
        put_new "$tmp" /etc/default/proget 0644; rm -f -- "$tmp"
    fi
fi
export A5_REF A5_BAUPLAN

# ---- 2. Start ueber curl: Repository holen und von dort weiterlaufen --------
SELF=${BASH_SOURCE[0]:-}
if [[ -z $SELF || ! -f $(dirname "$SELF")/bin/ansible-version ]]; then
    say "Hole $A5_REPO_URL ($A5_REF) nach $A5_DIR"
    apt-get update
    apt_install git ca-certificates
    if [[ -d $A5_DIR/.git ]]; then
        git -C "$A5_DIR" fetch --tags origin
    elif [[ -e $A5_DIR ]]; then
        die "$A5_DIR existiert, ist aber kein Git-Checkout. Bitte pruefen."
    else
        git clone "$A5_REPO_URL" "$A5_DIR"
    fi
    git -C "$A5_DIR" checkout --detach "$(git -C "$A5_DIR" rev-parse --verify "origin/$A5_REF^{commit}" 2>/dev/null \
        || git -C "$A5_DIR" rev-parse --verify "$A5_REF^{commit}")"
    exec "$A5_DIR/install.sh"
fi
SRC=$(cd "$(dirname "$SELF")" && pwd)
COMMIT=$(git -C "$SRC" rev-parse HEAD 2>/dev/null || echo unbekannt)
say "Installiere aus $SRC (Stand $COMMIT) auf Debian $VERSION_ID"
if [[ $SRC != "$A5_DIR" ]]; then
    warn "Checkout liegt nicht unter $A5_DIR; /etc/default/ansible-self verweist auf $SRC."
fi

# ---- 3. Pakete aus den Debian-Quellen ---------------------------------------
say 'Pakete aus den Debian-Quellen'
apt-get update
PACKAGES=(git ca-certificates curl python3 python3-venv openssh-client
          unattended-upgrades apt-listchanges nftables auditd)
if [[ $A5_KERBEROS == yes ]]; then PACKAGES+=(krb5-user libkrb5-dev gcc python3-dev); fi
apt_install "${PACKAGES[@]}"

# ---- 4. Dateien --------------------------------------------------------------
say 'Programme, Units und Einstellungen'
put "$SRC/bin/ansible-version" /usr/local/sbin/ansible-version 0755
put "$SRC/bin/a5-bauplan" /usr/local/sbin/a5-bauplan 0755
put "$SRC/files/ansible-self-update.service" /etc/systemd/system/ansible-self-update.service 0644
put "$SRC/files/ansible-self-update.timer" /etc/systemd/system/ansible-self-update.timer 0644
put "$SRC/files/journald-a5.conf" /etc/systemd/journald.conf.d/50-a5.conf 0644
put "$SRC/files/apt-auto-upgrades" /etc/apt/apt.conf.d/52a5-auto-upgrades 0644
put "$SRC/files/audit-a5.rules" /etc/audit/rules.d/50-a5.rules 0640
put_new "$SRC/files/ansible.cfg" /etc/ansible/ansible.cfg 0644
tmp=$(mktemp)
sed "s|^A5_REPO=.*|A5_REPO=$SRC|" "$SRC/files/ansible-self.default" > "$tmp"
put_new "$tmp" /etc/default/ansible-self 0644
rm -f -- "$tmp"
install -d -m 0755 /opt/ansible-env /var/log/ansible-self
install -d -m 0755 /var/lib/ansible-self
if ! grep -qs '^collections_path *= */opt/ansible-env/aktiv/collections' /etc/ansible/ansible.cfg; then
    warn '/etc/ansible/ansible.cfg war vorhanden und setzt collections_path nicht auf /opt/ansible-env/aktiv/collections.'
fi
systemctl daemon-reload
systemctl restart systemd-journald

# ---- 5. Automatische Sicherheitsupdates des Hosts ---------------------------
say 'Automatische Debian-Updates (unattended-upgrades)'
systemctl enable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer >/dev/null

# ---- 6. auditd ---------------------------------------------------------------
say 'auditd'
systemctl enable --now auditd.service >/dev/null
augenrules --load >/dev/null 2>&1 || warn 'audit-Regeln konnten nicht geladen werden (in Containern normal).'

# ---- 7. SSH ------------------------------------------------------------------
if [[ $A5_SSH_HARDEN == yes ]]; then
    if [[ ! -s /root/.ssh/authorized_keys ]]; then
        warn 'SSH NICHT gehaertet: /root/.ssh/authorized_keys ist leer. Schluessel hinterlegen, Installer erneut starten.'
    elif [[ ! -x /usr/sbin/sshd ]]; then
        warn 'SSH NICHT gehaertet: kein sshd installiert.'
    else
        say 'SSH: nur Schluessel, kein Passwort'
        before=$(mktemp); cp -a /etc/ssh/sshd_config.d/50-a5-hardening.conf "$before" 2>/dev/null || : > "$before"
        put "$SRC/files/sshd-a5.conf" /etc/ssh/sshd_config.d/50-a5-hardening.conf 0644
        if /usr/sbin/sshd -t; then
            systemctl reload ssh.service 2>/dev/null || systemctl reload sshd.service
        else
            if [[ -s $before ]]; then cp -a "$before" /etc/ssh/sshd_config.d/50-a5-hardening.conf
            else mv /etc/ssh/sshd_config.d/50-a5-hardening.conf "$BACKUP_DIR/sshd-a5.conf.abgelehnt"; fi
            warn 'SSH-Einstellungen von sshd abgelehnt; vorheriger Zustand wiederhergestellt.'
        fi
        rm -f -- "$before"
    fi
fi

# ---- 8. Firewall (eingehend) -------------------------------------------------
if [[ $A5_FIREWALL == yes ]]; then
    say 'nftables: eingehend nur SSH'
    tmp=$(mktemp)
    if [[ -n $A5_SSH_FROM ]]; then ssh_rule="ip saddr { $A5_SSH_FROM } tcp dport 22 accept"
    else ssh_rule='tcp dport 22 accept'; fi
    extra_rule='' forward_rule=''
    if [[ $A5_PROGET == yes ]]; then
        if [[ -n $A5_HTTPS_FROM ]]; then extra_rule="ip saddr { $A5_HTTPS_FROM } tcp dport 443 accept"
        else extra_rule='tcp dport 443 accept'; fi
        # Der ProGet-Container braucht ausgehenden Verkehr ueber die Docker-Bruecke.
        forward_rule='ct state established,related accept; iifname "docker0" accept'
    fi
    sed -e "s|@SSH_RULE@|$ssh_rule|" -e "s|@EXTRA_RULE@|$extra_rule|" -e "s|@FORWARD_RULE@|$forward_rule|" \
        "$SRC/files/nftables.conf.in" > "$tmp"
    if nft -c -f "$tmp" 2>/dev/null; then
        put "$tmp" /etc/nftables.conf 0755
        systemctl enable nftables.service >/dev/null
        nft -f /etc/nftables.conf
    else
        warn 'nftables-Regeln nicht anwendbar (in Containern normal); Firewall unveraendert.'
    fi
    rm -f -- "$tmp"
fi

# ---- 9. Ansible --------------------------------------------------------------
if [[ $A5_SKIP_ANSIBLE == no ]]; then
    if [[ -x /opt/ansible-env/aktiv/bin/ansible ]]; then
        say 'Ansible ist bereits installiert (Aktualisierung: ansible-version --update-now)'
    else
        say 'Ansible bauen, pruefen und aktivieren (dauert einige Minuten)'
        # Mit Bauplan: exakt die festgehaltenen Versionen. Spaetere Update-Laeufe sind davon frei.
        lock_env=()
        [[ -n $A5_BAUPLAN && -s $LOCK_DIR/versions.txt ]] && lock_env+=("A5_LOCK_PIP=$LOCK_DIR/versions.txt")
        [[ -n $A5_BAUPLAN && -s $LOCK_DIR/collections.yml ]] && lock_env+=("A5_LOCK_COLLECTIONS=$LOCK_DIR/collections.yml")
        env "${lock_env[@]}" /usr/local/sbin/ansible-version --install
    fi
    if [[ $A5_KERBEROS == yes ]]; then
        /opt/ansible-env/aktiv/bin/python -m pip install --quiet 'pywinrm[kerberos]'
    fi
    for path in /opt/ansible-env/aktiv/bin/ansible*; do
        name=$(basename "$path")
        target=/usr/local/bin/$name
        if [[ -e $target && ! -L $target ]]; then warn "$target existiert und ist kein Symlink; unveraendert."; continue; fi
        ln -sfn "/opt/ansible-env/aktiv/bin/$name" "$target"
    done
    systemctl enable --now ansible-self-update.timer >/dev/null
fi

# ---- 9b. ProGet (optional) ---------------------------------------------------
# ProGet gibt es fuer Linux laut Hersteller nur als Container-Abbild. Docker und
# nginx kommen aus den Debian-Quellen. Der Container lauscht nur auf 127.0.0.1;
# nach aussen spricht nginx mit TLS.
if [[ $A5_PROGET == yes ]]; then
    say 'ProGet: Docker und nginx aus den Debian-Quellen'
    apt_install docker.io nginx openssl
    put_new "$SRC/files/proget.default" /etc/default/proget 0644
    put "$SRC/files/proget.service" /etc/systemd/system/proget.service 0644
    # shellcheck disable=SC1091
    . /etc/default/proget
    install -d -m 0750 "$PROGET_DATA" "$PROGET_DATA/packages" "$PROGET_DATA/database" "$PROGET_DATA/backups"
    systemctl daemon-reload
    systemctl enable docker.service >/dev/null
    say 'ProGet starten (der erste Start laedt das Abbild)'
    systemctl enable --now proget.service || warn 'ProGet nicht gestartet; siehe: journalctl -u proget.service'
    if [[ -z $A5_PROGET_HOST ]]; then
        warn 'nginx fuer ProGet nicht eingerichtet: A5_PROGET_HOST fehlt.'
    elif [[ ! -s /etc/nginx/proget-tls/current/fullchain.pem || ! -s /etc/nginx/proget-tls/current/key.pem ]]; then
        warn 'nginx fuer ProGet nicht eingerichtet: Zertifikat fehlt unter /etc/nginx/proget-tls/current/ (fullchain.pem, key.pem). Danach Installer erneut starten.'
    else
        tmp=$(mktemp)
        sed -e "s|@HOST@|$A5_PROGET_HOST|g" -e "s|@PORT@|$PROGET_PORT|g" "$SRC/files/nginx-proget.conf.in" > "$tmp"
        old=$(mktemp); cp -a /etc/nginx/conf.d/proget.conf "$old" 2>/dev/null || : > "$old"
        put "$tmp" /etc/nginx/conf.d/proget.conf 0644
        if nginx -t 2>/dev/null; then
            systemctl enable nginx.service >/dev/null; systemctl reload-or-restart nginx.service
        else
            if [[ -s $old ]]; then cp -a "$old" /etc/nginx/conf.d/proget.conf
            else mv /etc/nginx/conf.d/proget.conf "$BACKUP_DIR/nginx-proget.conf.abgelehnt"; fi
            warn 'nginx-Einstellung abgelehnt; vorheriger Zustand wiederhergestellt.'
        fi
        rm -f -- "$tmp" "$old"
    fi
fi

# ---- 10. ProGet-Paketabruf (optional) ---------------------------------------
if [[ $A5_PROGET_SYNC == yes ]]; then
    say 'ProGet-Paketabruf'
    put "$SRC/bin/proget-package-sync" /usr/local/sbin/proget-package-sync 0755
    put "$SRC/files/proget-package-sync.service" /etc/systemd/system/proget-package-sync.service 0644
    put "$SRC/files/proget-package-sync.timer" /etc/systemd/system/proget-package-sync.timer 0644
    install -d -m 0700 /var/lib/proget-package-sync
    systemctl daemon-reload
    if [[ -e /etc/proget-package-sync.json ]]; then
        systemctl enable --now proget-package-sync.timer >/dev/null
    else
        warn "Noch nicht aktiv: /etc/proget-package-sync.json fehlt (Vorlage: $SRC/files/proget-package-sync.json.example). Danach Installer erneut starten."
    fi
fi

# ---- 11. Einstellungen und Bauplan festhalten --------------------------------
install -d -m 0755 /etc/a5ns1b73
tmp=$(mktemp)
{ echo '# Vom Installer geschrieben: mit diesen Einstellungen wurde der Host gebaut.'
  for v in "${SETTINGS[@]}"; do printf '%s=%q\n' "$v" "${!v}"; done; } > "$tmp"
put "$tmp" "$CONF" 0644; rm -f -- "$tmp"
/usr/local/sbin/a5-bauplan || warn 'Bauplan konnte nicht geschrieben werden.'

# ---- 12. Abschluss -----------------------------------------------------------
trap - ERR
echo
say 'Fertig.'
echo "  Stand:        $COMMIT"
[[ $A5_SKIP_ANSIBLE == yes ]] || /usr/local/sbin/ansible-version --status | sed 's/^/  /'
if (( ${#CHANGED[@]} )); then printf '  geaendert:    %s\n' "${CHANGED[@]}"; fi
[[ -d $BACKUP_DIR ]] && echo "  Sicherungen:  $BACKUP_DIR"
[[ -e /run/reboot-required ]] && echo '  Hinweis:      Neustart erforderlich (/run/reboot-required).'
exit 0
