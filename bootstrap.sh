#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# bootstrap.sh - Ansible-Host einrichten und aktuell halten. Derselbe Aufruf fuer beides.
#
# Debian 13 oder neuer, direkt als root, ohne sudo:
#
#   curl -fsSL https://raw.githubusercontent.com/QCG5OLF5ZU9L2W/A5NS1B73/main/bootstrap.sh | bash
#   oder
#   apt-get install -y git && git clone https://github.com/QCG5OLF5ZU9L2W/A5NS1B73 /opt/a5ns1b73
#   /opt/a5ns1b73/bootstrap.sh
#
# Ablauf:
#   1. System pruefen (Debian, root, systemd, keine Wartung aktiv).
#   2. git, python3-venv u. a. aus den Debian-Quellen.
#   3. Repository nach /opt/a5ns1b73 holen bzw. aktualisieren und von dort weiterlaufen.
#   4. Ansible in einer eigenen Python-Umgebung bauen (nur, wenn noch keine aktiv ist).
#   5. Nur beim Erstlauf (kein Inventar): Maske fuer die Standortdaten, daraus das lokale
#      Inventar unter /etc/a5/inventory und den Vault (Kennung "host") anlegen.
#   6. Playbook playbooks/ansible_host.yml gegen diesen Host.
#
# Weitere Argumente gehen an ansible-playbook, z. B. "--check --diff"
# (bei curl: "... | bash -s -- --check --diff").
#
# Ohne Terminal kann der Erstlauf die Antworten aus einer Datei lesen
# (A5_ANTWORTEN=<datei>, Zeilen "schluessel=wert", Schluessel wie in der Maske).
set -Eeuo pipefail
umask 022

A5_DIR=/opt/a5ns1b73
A5_ETC=${A5_ETC:-/etc/a5}
INV=$A5_ETC/inventory
CRED=/etc/credstore.encrypted/a5-vault-host.cred
VENV=/opt/ansible-env/aktiv
MAINT_LOCK=/run/lock/a5-maintenance.lock
LOG_DIR=/var/log/a5
DEFAULT_REPO_URL=https://github.com/QCG5OLF5ZU9L2W/A5NS1B73
DEFAULT_REF=main
PACKAGES=(git ca-certificates curl openssl python3 python3-venv python3-apt)

say()  { echo "==> $*"; }
warn() { echo "WARNUNG: $*" >&2; }
die()  { echo "FEHLER: $*" >&2; exit 1; }

# ---- Einstellungen der Quelle ------------------------------------------------
# /etc/a5/bootstrap.conf haelt nur fest, woher der Host seinen Stand holt.
conf_get() {   # conf_get <datei> <schluessel> - ohne die Datei auszufuehren
    [[ -r $1 ]] || return 0
    sed -n "s/^$2=//p" "$1" | tail -n1
}

# ---- Pruefungen der Eingaben -------------------------------------------------
FEHLER=
ist_hostname() { [[ $1 =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || { FEHLER='Kurzname: Kleinbuchstaben, Ziffern, Bindestrich.'; return 1; }; }
ist_domain() {
    [[ ${#1} -le 200 && $1 =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]] \
        || { FEHLER='Domain ungueltig, z. B. example.org.'; return 1; }
}
ist_dnsname() { ist_domain "$1" || { FEHLER='DNS-Name ungueltig, z. B. repo.example.org.'; return 1; }; }
ist_url() {
    [[ -z $1 || $1 =~ ^https://[a-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]] \
        || { FEHLER='Nur https://-Adressen ohne Zugangsdaten, z. B. https://ntfy.example.org/thema.'; return 1; }
}
ist_token() { [[ ${#1} -le 200 && $1 =~ ^[A-Za-z0-9._~+/=-]*$ ]] || { FEHLER='Token enthaelt unzulaessige Zeichen.'; return 1; }; }
ist_feed() { [[ $1 =~ ^[A-Za-z0-9._-]{1,50}$ ]] || { FEHLER='Feedname: Buchstaben, Ziffern, . _ -'; return 1; }; }
ist_zertifikat() { [[ $1 == selbst || $1 == datei ]] || { FEHLER='Erlaubt: selbst oder datei.'; return 1; }; }

netze_normal() {   # netze_normal <liste> [pflicht] - gibt die bereinigte Liste aus
    python3 -I -c '
import ipaddress, sys
text, required = sys.argv[1], sys.argv[2] == "ja"
items = [x.strip() for x in text.replace(" ", ",").split(",") if x.strip()]
if required and not items:
    sys.exit("Mindestens ein Netz angeben, z. B. 192.0.2.0/24.")
try:
    nets = [ipaddress.ip_network(x, strict=False) for x in items]
except ValueError as error:
    sys.exit(f"Kein gueltiges Netz: {error}")
if any(n.prefixlen == 0 for n in nets):
    sys.exit("0.0.0.0/0 bzw. ::/0 ist kein Admin-Netz.")
print(",".join(str(n) for n in nets))
' "$1" "${2:-nein}"
}
ist_netze()       { local out; out=$(netze_normal "$1" ja 2>&1) || { FEHLER=$out; return 1; }; }
ist_netze_leer()  { local out; out=$(netze_normal "$1" nein 2>&1) || { FEHLER=$out; return 1; }; }

ssh_quelle_im_netz() {   # 0, wenn die aktuelle SSH-Verbindung aus einem der Netze kommt (oder keine besteht)
    local client=${SSH_CONNECTION:-}; client=${client%% *}
    [[ -n ${SSH_CONNECTION:-} && -n $client ]] || return 0
    python3 -I -c '
import ipaddress, sys
ip = ipaddress.ip_address(sys.argv[1])
sys.exit(0 if any(ip in ipaddress.ip_network(n) for n in sys.argv[2].split(",") if n) else 1)
' "$client" "$1"
}

# ---- Maske -------------------------------------------------------------------
FELDER=(hostname domain admin_netze ntfy_url ntfy_token proget_name proget_feed feed_netze zertifikat)
declare -A TEXT=(
    [hostname]='Hostname' [domain]='Domain' [admin_netze]='Admin-Netze (SSH)'
    [ntfy_url]='ntfy-Ziel' [ntfy_token]='ntfy-Token' [proget_name]='ProGet-Name'
    [proget_feed]='ProGet-Feed' [feed_netze]='Netze fuer den Feed' [zertifikat]='Zertifikatsquelle')
declare -A HILFE=(
    [hostname]='Kurzname' [domain]='z.B. example.org' [admin_netze]='CIDR, Komma'
    [ntfy_url]='https://..., leer' [ntfy_token]='verdeckt, leer' [proget_name]='DNS-Name'
    [proget_feed]='Feed in ProGet' [feed_netze]='CIDR, leer=lokal' [zertifikat]='selbst, datei')
declare -A PRUEFUNG=(
    [hostname]=ist_hostname [domain]=ist_domain [admin_netze]=ist_netze [ntfy_url]=ist_url
    [ntfy_token]=ist_token [proget_name]=ist_dnsname [proget_feed]=ist_feed
    [feed_netze]=ist_netze_leer [zertifikat]=ist_zertifikat)
declare -A WERT=()

vorgaben() {
    local h d
    h=$(hostname -s 2>/dev/null || true); d=$(hostname -d 2>/dev/null || true)
    WERT[hostname]=${WERT[hostname]:-${h,,}}
    WERT[domain]=${WERT[domain]:-${d,,}}
    WERT[admin_netze]=${WERT[admin_netze]:-}
    WERT[ntfy_url]=${WERT[ntfy_url]:-}
    WERT[ntfy_token]=${WERT[ntfy_token]:-}
    WERT[proget_name]=${WERT[proget_name]:-}
    WERT[proget_feed]=${WERT[proget_feed]:-chocolatey}
    WERT[feed_netze]=${WERT[feed_netze]:-}
    WERT[zertifikat]=${WERT[zertifikat]:-selbst}
}

pruefe_alle() {   # setzt FEHLER beim ersten Fehler
    local f
    for f in "${FELDER[@]}"; do
        if ! "${PRUEFUNG[$f]}" "${WERT[$f]}"; then FEHLER="${TEXT[$f]}: $FEHLER"; return 1; fi
    done
    WERT[admin_netze]=$(netze_normal "${WERT[admin_netze]}" ja)
    WERT[feed_netze]=$(netze_normal "${WERT[feed_netze]}" nein)
    if ! ssh_quelle_im_netz "${WERT[admin_netze]}"; then
        FEHLER="Ihre SSH-Verbindung (${SSH_CONNECTION%% *}) liegt nicht in den Admin-Netzen: Aussperrung."
        return 1
    fi
}

antworten_lesen() {   # antworten_lesen <datei>
    local key value
    [[ -r $1 ]] || die "Antwortdatei nicht lesbar: $1"
    while IFS='=' read -r key value; do
        [[ -z $key || $key == \#* ]] && continue
        [[ -n ${TEXT[$key]+x} ]] || die "Unbekannter Schluessel in $1: $key"
        WERT[$key]=$value
    done < "$1"
    vorgaben
    pruefe_alle || die "$1: $FEHLER"
}

# Bildschirm im Stil einer 5250-Maske: gruen auf schwarz, Eingabefelder unterstrichen,
# Meldungszeile unten, Funktionstasten in der letzten Zeile.
G=$'\e[0;32m' W=$'\e[1;37m' U=$'\e[0;4;32m' R=$'\e[0;7;37m' N=$'\e[0m'
SPALTE_FELD=33 BREITE=28
pos() { printf '\e[%d;%dH' "$1" "$2" >&3; }
zeile_feld() {   # zeile_feld <nr> <feld>
    local f=$2 zeile=$(( 5 + $1 )) anzeige label
    anzeige=${WERT[$f]}
    [[ $f == ntfy_token && -n $anzeige ]] && anzeige='********'
    (( ${#anzeige} > BREITE )) && anzeige="${anzeige:0:$((BREITE - 1))}>"
    label="${TEXT[$f]} "
    while (( ${#label} < 29 )); do label+='. '; done
    pos "$zeile" 1
    printf '\e[2K%s   %-29.29s %s%-*s%s %s%s%s' "$G" "$label" "$U" "$BREITE" "$anzeige" "$G" "$G" "${HILFE[$f]}" "$N" >&3
}
maske_zeichnen() {
    local i
    printf '\e[0m\e[2J\e[H' >&3
    pos 1 2; printf '%sA5BOOT01%s' "$W" "$N" >&3
    pos 1 26; printf '%sAnsible-Host einrichten%s' "$W" "$N" >&3
    pos 1 70; printf '%s%s%s' "$G" "$(date +%d.%m.%y)" "$N" >&3
    pos 2 70; printf '%s%s%s' "$G" "$(date +%H:%M:%S)" "$N" >&3
    pos 3 2; printf '%sStandortdaten eingeben, Eingabetaste druecken.%s' "$G" "$N" >&3
    for i in "${!FELDER[@]}"; do zeile_feld "$i" "${FELDER[$i]}"; done
    pos 18 2; printf '%sGeheimnisse landen verschluesselt im Vault, nicht im Inventar.%s' "$G" "$N" >&3
}
meldung() { pos 22 1; printf '\e[2K' >&3; [[ -z $1 ]] || printf ' %s%s%s' "$R" "$1" "$N" >&3; }
tasten()  { pos 23 1; printf '\e[2K %s%s%s' "$G" "$1" "$N" >&3; }

feld_bearbeiten() {   # feld_bearbeiten <nr>
    local i=$1 f=${FELDER[$1]} eingabe
    while :; do
        pos $(( 5 + i )) "$SPALTE_FELD"; printf '\e[K%s' "$U" >&3
        if [[ $f == ntfy_token ]]; then
            IFS= read -r -s eingabe <&3 || exit 1
            [[ -z $eingabe ]] && eingabe=${WERT[$f]}
        else
            IFS= read -r -e -i "${WERT[$f]}" eingabe <&3 || exit 1
        fi
        printf '%s' "$N" >&3
        eingabe=${eingabe#"${eingabe%%[![:space:]]*}"}; eingabe=${eingabe%"${eingabe##*[![:space:]]}"}
        [[ $f =~ ^(hostname|domain|proget_name)$ ]] && eingabe=${eingabe,,}
        if "${PRUEFUNG[$f]}" "$eingabe"; then
            WERT[$f]=$eingabe; meldung ''; zeile_feld "$i" "$f"; return 0
        fi
        meldung "$FEHLER"; zeile_feld "$i" "$f"
    done
}

maske() {
    local i antwort
    exec 3<>/dev/tty || die 'Erstlauf braucht ein Terminal (oder A5_ANTWORTEN=<datei>).'
    trap 'printf "\e[0m\e[2J\e[H" >&3; echo "Abgebrochen; nichts geschrieben." >&2; exit 1' INT
    vorgaben
    maske_zeichnen
    while :; do
        tasten 'Eingabe=Weiter   Strg+C=Abbrechen'
        for i in "${!FELDER[@]}"; do
            [[ ${FELDER[$i]} == proget_name && -z ${WERT[proget_name]} ]] && WERT[proget_name]="repo.${WERT[domain]}"
            feld_bearbeiten "$i"
        done
        if ! pruefe_alle; then meldung "$FEHLER"; continue; fi
        for i in "${!FELDER[@]}"; do zeile_feld "$i" "${FELDER[$i]}"; done
        tasten 'J=Speichern   N=Aendern   A=Abbrechen'
        meldung ''
        pos 20 2; printf '%sEingaben richtig? (J/N/A) %s' "$W" "$N" >&3
        IFS= read -r -n1 antwort <&3 || exit 1
        pos 20 1; printf '\e[2K' >&3
        case ${antwort,,} in
            j) break ;;
            a) printf '\e[0m\e[2J\e[H' >&3; die 'Abgebrochen; nichts geschrieben.' ;;
            *) ;;
        esac
    done
    printf '\e[0m\e[2J\e[H' >&3
    trap - INT
    exec 3>&-
}

# ---- Inventar und Vault schreiben -------------------------------------------
fqdn() { echo "${WERT[hostname]}.${WERT[domain]}"; }

yaml_liste() {   # yaml_liste <a,b,c> - als YAML-Flussliste
    local out='' x
    IFS=',' read -ra teile <<< "$1"
    for x in "${teile[@]}"; do [[ -n $x ]] && out+="${out:+, }'$x'"; done
    echo "[$out]"
}

inventar_schreiben() {   # Zustand, nie Ablauf. Geheimnisse nicht hier.
    local host hv
    host=$(fqdn); hv=$INV/host_vars/$host
    install -d -m 0750 "$INV" "$INV/group_vars/all" "$hv"
    cat > "$INV/hosts.yml" <<EOF
# Inventar dieses Standorts. Vom Erstlauf angelegt, danach von Hand bzw. aus Git gepflegt.
# Es beschreibt Zustand (welche Systeme, welche Abweichungen), nie einen Ablauf.
all:
  children:
    ansible_host:
      hosts:
        '$host':
EOF
    cat > "$hv/main.yml" <<EOF
# Standortdaten des Ansible-Hosts (aus der Maske des Erstlaufs).
ansible_connection: local
ansible_python_interpreter: /usr/bin/python3
a5_hostname: '${WERT[hostname]}'
a5_domain: '${WERT[domain]}'
a5_admin_netze: $(yaml_liste "${WERT[admin_netze]}")
a5_ntfy_url: '${WERT[ntfy_url]}'
proget_hostname: '${WERT[proget_name]}'
proget_feed_name: '${WERT[proget_feed]}'
proget_feed_netze: $(yaml_liste "${WERT[feed_netze]}")
proget_tls_quelle: '${WERT[zertifikat]}'
EOF
    if [[ ! -e $INV/group_vars/all/katalog.yml ]]; then
        cat > "$INV/group_vars/all/katalog.yml" <<'EOF'
# Anwendungskatalog (Chocolatey-Paket-IDs). Der Paketabruf haelt diese Pakete samt
# Abhaengigkeiten in ProGet vor. Weitere Felder (Erkennung, Parameter) folgen mit der
# Windows-Wartung.
app_katalog:
  - id: chocolatey
EOF
    fi
}

vault_schluessel() {   # Passwort fuer die Vault-Kennung "host" einmalig erzeugen
    [[ -s $CRED ]] && return 0
    command -v systemd-creds >/dev/null || die 'systemd-creds fehlt.'
    install -d -m 0700 "$(dirname "$CRED")"
    say 'Vault-Schluessel (Kennung host) erzeugen und an diesen Host binden'
    if systemd-creds has-tpm2 >/dev/null 2>&1; then say '(v)TPM gefunden: Bindung an Host und TPM.'
    else warn 'Kein (v)TPM: Bindung nur an den Host-Schluessel. vTPM fuer die VM empfohlen.'; fi
    openssl rand -base64 48 | tr -d '\n' \
        | systemd-creds encrypt --name=a5-vault-host --with-key=auto - "$CRED"
    chmod 0600 "$CRED"
}

vault_schreiben() {
    local ziel
    ziel=$INV/host_vars/$(fqdn)/vault.yml
    [[ -e $ziel ]] && return 0
    printf '%s\n' '# Geheimnisse dieses Hosts (Vault-Kennung host).' \
        "vault_ntfy_token: '${WERT[ntfy_token]}'" \
        "vault_proget_api_key: ''" \
        | "$VENV/bin/ansible-vault" encrypt --vault-id "host@/usr/local/sbin/a5-vault-client" \
            --encrypt-vault-id host --output "$ziel" -
    chmod 0600 "$ziel"
    WERT[ntfy_token]=
}

inventar_git() {   # das lokale Inventar ist ein Git-Repository: jede Aenderung ein Commit
    [[ -d $A5_ETC/.git ]] && return 0
    git -C "$A5_ETC" init -q -b main
    git -C "$A5_ETC" config user.name 'a5-bootstrap'
    git -C "$A5_ETC" config user.email "root@$(fqdn)"
    printf '%s\n' 'ntfy.token' 'ntfy.conf' 'bootstrap.conf' 'vault-freigabe/' > "$A5_ETC/.gitignore"
    git -C "$A5_ETC" add .gitignore inventory
    git -C "$A5_ETC" commit -q -m 'Erstlauf: Inventar aus der Maske'
}

# ---- Ablauf ------------------------------------------------------------------
system_pruefen() {
    [[ $EUID == 0 ]] || die 'Direkt als root ausfuehren (kein sudo).'
    [[ -r /etc/os-release ]] || die '/etc/os-release fehlt.'
    # shellcheck disable=SC1091
    . /etc/os-release
    [[ ${ID:-} == debian ]] || die "Nur Debian (gefunden: ${ID:-unbekannt})."
    if ! [[ ${VERSION_ID%%.*} =~ ^[0-9]+$ ]] || (( ${VERSION_ID%%.*} < 13 )); then
        die "Debian 13 oder neuer noetig (gefunden: ${VERSION_ID:-unbekannt})."
    fi
    [[ -d /run/systemd/system ]] || die 'systemd wird benoetigt.'
    wartung_frei || die "Eine Wartung laeuft ($MAINT_LOCK belegt). Spaeter erneut starten."
}

wartung_frei() {
    local frei=0
    exec 9>>"$MAINT_LOCK"
    flock -n 9 || frei=1
    exec 9>&-
    return "$frei"
}

pakete() {
    local fehlend=() p
    for p in "${PACKAGES[@]}"; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'ok installed' || fehlend+=("$p")
    done
    (( ${#fehlend[@]} )) || return 0
    say "Pakete aus den Debian-Quellen: ${fehlend[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get update -q
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${fehlend[@]}"
}

repo_holen() {   # holt den Stand und startet die Fassung aus dem Repository
    local url ref
    url=${A5_REPO_URL:-$(conf_get "$A5_ETC/bootstrap.conf" A5_REPO_URL)}; url=${url:-$DEFAULT_REPO_URL}
    ref=${A5_REF:-$(conf_get "$A5_ETC/bootstrap.conf" A5_REF)}; ref=${ref:-$DEFAULT_REF}
    if [[ -d $A5_DIR/.git ]]; then
        say "Aktualisiere $A5_DIR ($ref)"
        git -C "$A5_DIR" fetch --quiet --tags origin
    elif [[ -e $A5_DIR ]]; then
        die "$A5_DIR existiert, ist aber kein Git-Checkout."
    else
        say "Hole $url nach $A5_DIR"
        git clone --quiet "$url" "$A5_DIR"
    fi
    local ziel
    ziel=$(git -C "$A5_DIR" rev-parse --verify --quiet "origin/$ref^{commit}" \
        || git -C "$A5_DIR" rev-parse --verify --quiet "$ref^{commit}") || die "Stand '$ref' nicht gefunden."
    git -C "$A5_DIR" checkout --quiet --detach "$ziel" \
        || die "$A5_DIR hat lokale Aenderungen. Auf dem Host wird nichts von Hand geaendert."
    install -d -m 0755 "$A5_ETC"
    if [[ ! -e $A5_ETC/bootstrap.conf ]]; then
        printf '# Herkunft des Stands fuer bootstrap.sh\nA5_REPO_URL=%s\nA5_REF=%s\n' "$url" "$ref" > "$A5_ETC/bootstrap.conf"
    fi
    A5_ABGERUFEN=1 exec "$A5_DIR/bootstrap.sh" "$@"
}

ansible_bauen() {
    [[ -x $VENV/bin/ansible-playbook ]] && return 0
    say 'Ansible bauen, pruefen und aktivieren (einige Minuten)'
    A5_REPO=$SRC "$SRC/roles/ansible_self/files/ansible-version" --install
}

main() {
    system_pruefen
    pakete
    local self=${BASH_SOURCE[0]:-} src=''
    [[ -n $self && -f $self ]] && src=$(cd "$(dirname "$self")" && pwd)
    if [[ -z $src || ( $src == "$A5_DIR" && -z ${A5_ABGERUFEN:-} ) ]]; then
        repo_holen "$@"
    fi
    SRC=$src
    [[ $SRC == "$A5_DIR" ]] || warn "Laeuft aus $SRC statt $A5_DIR (Entwicklungsstand)."
    install -d -m 0750 "$LOG_DIR"
    LOG=$LOG_DIR/bootstrap-$(date +%Y%m%d-%H%M%S).log
    say "Stand $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo unbekannt), Protokoll: $LOG"

    local erstlauf=no
    if [[ ! -s $INV/hosts.yml ]]; then
        erstlauf=yes
        if [[ -n ${A5_ANTWORTEN:-} ]]; then antworten_lesen "$A5_ANTWORTEN"; else maske; fi
    fi
    exec > >(tee -a "$LOG") 2>&1

    ansible_bauen
    install -m 0755 "$SRC/roles/ansible_self/files/a5-vault-client" /usr/local/sbin/a5-vault-client
    vault_schluessel
    if [[ $erstlauf == yes ]]; then
        say "Inventar unter $INV anlegen"
        inventar_schreiben
        vault_schreiben
        inventar_git
    fi

    wartung_frei || die "Eine Wartung laeuft ($MAINT_LOCK belegt). Spaeter erneut starten."
    exec 9>>"$MAINT_LOCK"; flock -n 9 || die 'Wartungssperre nicht erhalten.'
    say 'Playbook ansible_host.yml'
    cd "$SRC"
    ANSIBLE_CONFIG=$SRC/ansible.cfg "$VENV/bin/ansible-playbook" playbooks/ansible_host.yml "$@"
    say 'Fertig. Derselbe Aufruf aktualisiert den Host spaeter wieder.'
}

trap 'echo "FEHLER: Abbruch in Zeile $LINENO. Erledigtes bleibt; bootstrap.sh kann erneut laufen." >&2' ERR
# Erst am Ende ausfuehren: ein abgebrochener Download (curl | bash) startet nichts.
if [[ -z ${A5_NUR_FUNKTIONEN:-} ]]; then main "$@"; fi
