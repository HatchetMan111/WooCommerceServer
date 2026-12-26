#!/usr/bin/env bash
# =============================================================================
#  🛒 WooCommerce – One-Click-Installer (Proxmox VE)
#  https://github.com/HatchetMan111/WooCommerceServer
#
#  Erstellt einen unprivilegierten LXC-Container (Debian 13) und installiert
#  darin einen vollständigen WooCommerce-Shop:
#    - nginx + PHP-FPM (PHP 8.4) + MariaDB
#    - WordPress (offline via WP-CLI geladen) + WooCommerce + Storefront-Theme
#    - Admin-Konto, Grundkonfiguration (EUR, DE, Coming-Soon aus), Demo-Produkte
#    - PWA-/Mobile-Layer (Manifest, Service Worker, Offline-Seite, Icons)
#    - Update, Status, Backup, Logs, Deinstall
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 215 --port 80 --site-title "Mein Shop" --admin-password MeinPasswort1
#
#  Update / Status / Deinstall / Backup / Logs / Debug:
#    ... " --update | --status | --uninstall | --backup | --logs | --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="woocommerce"
CT_HOSTNAME="woocommerce"
REPO_OWNER="HatchetMan111"
REPO_NAME="WooCommerceServer"
REPO_REF="main"
CT_ID="${WC_CT_ID:-}"           # leer = nächste freie ID (pvesh get /cluster/nextid)
CT_STORAGE="${WC_STORAGE:-}"    # leer = automatisch (Thin-Pools mit Reserve vor dir)
CT_ROOTFS="${WC_DISK:-6}"       # GB – Debian 13 + nginx/PHP + MariaDB + WordPress/WooCommerce
CT_CORES="${WC_CORES:-2}"
CT_MEMORY="${WC_MEMORY:-2048}"  # MB – PHP-FPM + MariaDB + nginx
CT_SWAP="${WC_SWAP:-1024}"      # MB Puffer für apt/WP-Updates
CT_BRIDGE="vmbr0"
CT_IP="${WC_IP:-dhcp}"
CT_GATEWAY="${WC_GATEWAY:-}"    # nur bei statischer IP nötig
CT_PASSWORD="${WC_CT_PASSWORD:-}"
CT_SSHKEY=""
SSH_KEY_FILE=""
PORT="${WC_PORT:-80}"           # Web-Port im Container (nginx, WordPress erwartet 80)
PORT_GIVEN=false
if [ -n "${WC_PORT:-}" ]; then PORT_GIVEN=true; fi
SITE_TITLE="${WC_SITE_TITLE:-Mein Shop}"
TITLE_GIVEN=false
if [ -n "${WC_SITE_TITLE:-}" ]; then TITLE_GIVEN=true; fi
ADMIN_USER="${WC_ADMIN_USER:-admin}"
ADMIN_USER_GIVEN=false
if [ -n "${WC_ADMIN_USER:-}" ]; then ADMIN_USER_GIVEN=true; fi
ADMIN_PASSWORD="${WC_ADMIN_PASSWORD:-}"
ADMIN_PASSWORD_GIVEN=false
if [ -n "${WC_ADMIN_PASSWORD:-}" ]; then ADMIN_PASSWORD_GIVEN=true; fi
ADMIN_EMAIL="${WC_ADMIN_EMAIL:-admin@example.com}"
ADMIN_EMAIL_GIVEN=false
if [ -n "${WC_ADMIN_EMAIL:-}" ]; then ADMIN_EMAIL_GIVEN=true; fi
LOCALE="${WC_LOCALE:-de_DE}"
LOCALE_GIVEN=false
if [ -n "${WC_LOCALE:-}" ]; then LOCALE_GIVEN=true; fi
TIMEZONE="${WC_TIMEZONE:-Europe/Berlin}"
TIMEZONE_GIVEN=false
if [ -n "${WC_TIMEZONE:-}" ]; then TIMEZONE_GIVEN=true; fi
ROOT_URL="${WC_URL:-}"          # optional: öffentliche URL (Reverse-Proxy), z. B. https://shop.example.de
DEMO_PRODUCTS=true
DEMO_GIVEN=false
if [ "${WC_DEMO_PRODUCTS:-1}" = "0" ]; then DEMO_PRODUCTS=false; DEMO_GIVEN=true; fi
FORCE_RECREATE=false
UNINSTALL=false
UPDATE=false
STATUS_CHECK=false
BACKUP_MODE=false
BACKUP_FILE=""
SHOW_LOGS=false
LOGS_LINES=80
ASSUME_YES=false
TMP_DIR=""
LOG_FILE="/tmp/${APP_NAME}-installer-$(date +%Y%m%d-%H%M%S).log"
DB_PASSWORD_GEN=""
BASE_URL=""
TARGET_ROOT_URL=""
CURRENT_STAGE="Initialisierung"
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER="bash -c \"\$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_REF}/install/woocommerce.sh)\""

# ── Farben & Logging ────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'; BOLD='\033[1m'

info()  { echo -e "${BLUE}ℹ${NC}  $1"; }
ok()    { echo -e "${GREEN}✔${NC}  $1"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $1"; }
err()   { echo -e "${RED}✘${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }

mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
exec > >(tee "$LOG_FILE") 2>&1

# ── Cleanup & Fehlerkette ───────────────────────────────────────────────────
cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
    sleep 0.2 2>/dev/null || true
}
trap cleanup EXIT

on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    err "Phase     : ${CURRENT_STAGE}"
    err "CTID      : ${CT_ID:-<noch nicht gesetzt>}"
    if [[ -f "$LOG_FILE" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 30 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container-Diagnose:"
        pct exec "$CT_ID" -- sh -c '
            echo "--- Setup-Log (letzte 50 Zeilen) ---"
            tail -n 50 /var/log/woocommerce-setup.log 2>/dev/null || true
            echo "--- systemctl status (Auszug) ---"
            systemctl status nginx mariadb php*-fpm --no-pager -l 2>&1 | tail -n 30 || true
            echo "--- journalctl (letzte 25 Zeilen) ---"
            journalctl -u nginx -u mariadb -u "php*-fpm" --no-pager 2>/dev/null | tail -n 25 || true
            echo "--- nginx error.log (letzte 20 Zeilen) ---"
            tail -n 20 /var/log/nginx/error.log 2>/dev/null || true
            echo "--- PHP-FPM-Log (letzte 15 Zeilen) ---"
            tail -n 15 /var/log/php*-fpm.log 2>/dev/null || true
            echo "--- Listener ---"
            ss -tlnp 2>/dev/null | head -n 15 || true
        ' 2>/dev/null | sed 's/^/    /' || true
        info "Container $CT_ID wurde NICHT gelöscht – Inspektion: pct enter $CT_ID"
        info "Aufräumen: pct stop $CT_ID && pct destroy $CT_ID --purge"
    fi
    info "Vollständiges Log: $LOG_FILE"
    info "Neu ausführen mit vollem bash -x-Trace (exakter Befehl):"
    echo "    ${ONE_LINER} --debug"
    exit "$ec"
}
trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

if [[ "${1:-}" == "--debug" || "$0" == "--debug" ]]; then
    set -x
fi

# ── Hilfsfunktionen (Host) ─────────────────────────────────────────────────
find_ct_id_by_hostname() {
    pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" '$NF==h {print $1; exit}'
}

find_free_id() {
    local id="" used
    if command -v pvesh >/dev/null 2>&1; then
        id=$(pvesh get /cluster/nextid 2>/dev/null | tr -d '[:space:]' || true)
    fi
    if [[ ! "$id" =~ ^[0-9]+$ || "$id" -lt 100 ]]; then
        used=$({ pct list 2>/dev/null; qm list 2>/dev/null; } | awk 'NR>1 {print $1}' || true)
        id=100
        while grep -qx "$id" <<< "$used"; do
            id=$((id + 1))
        done
    fi
    while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
        id=$((id + 1))
    done
    echo "$id"
}

resolve_ct_id() {
    if [[ -n "$CT_ID" ]]; then
        if pct status "$CT_ID" &>/dev/null; then
            echo "$CT_ID"
        else
            warn "Kein Container mit ID $CT_ID gefunden."
        fi
        return 0
    fi
    find_ct_id_by_hostname
}

url_with_port() { # <ip> <port>
    if [[ "$2" == "80" ]]; then
        printf 'http://%s' "$1"
    else
        printf 'http://%s:%s' "$1" "$2"
    fi
}

url_host() { # http(s)://host[:port]/... -> host[:port]
    local u="$1"
    u="${u#*://}"
    u="${u%%/*}"
    printf '%s' "$u"
}

get_ct_ip() {
    local ct_id="$1"
    if [[ "$CT_IP" != "dhcp" ]]; then
        echo "${CT_IP%%/*}"
        return 0
    fi
    pct exec "$ct_id" -- hostname -I 2>/dev/null | awk '{print $1}' || true
    return 0
}

wait_for_ct_network() {
    local id="$1" tries=0 ip=""
    info "Warte auf Netzwerk im Container (DHCP) ..."
    while true; do
        ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
        if [[ -n "$ip" ]]; then
            ok "Container-IP: $ip"
            return 0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 60 ]]; then
            err "Container hat nach 60 s keine IP bekommen."
            info "Prüfe: pct exec $id -- ip a   und DHCP am Bridge-Interface ($CT_BRIDGE)"
            return 1
        fi
        sleep 1
    done
}

verify_ct_dns() {
    # 3 Erfolge hintereinander verlangen (einzelner getent-Erfolg ist flaky).
    local id="$1" ok_count=0 tries=0
    info "Prüfe DNS im Container (3x hintereinander) ..."
    while true; do
        if pct exec "$id" -- getent hosts github.com >/dev/null 2>&1; then
            ok_count=$((ok_count + 1))
            if [[ $ok_count -ge 3 ]]; then
                ok "DNS im Container funktioniert (3x bestätigt)"
                return 0
            fi
        else
            ok_count=0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 10 ]]; then
            break
        fi
        sleep 2
    done
    local host_ns ns_list
    host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
    ns_list="1.1.1.1 8.8.8.8 9.9.9.9"
    if [[ -n "$host_ns" ]]; then
        ns_list="$host_ns $ns_list"
    fi
    warn "DNS im Container defekt – schreibe Fallback-Nameserver ($ns_list) nach /etc/resolv.conf"
    pct exec "$id" -- sh -c "printf 'nameserver %s\n' $ns_list > /etc/resolv.conf"
    pct exec "$id" -- bash -c 'mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf "make_resolv_conf() { :; }\n" > /etc/dhcp/dhclient-enter-hooks.d/no-dns'
    if pct exec "$id" -- getent hosts github.com >/dev/null 2>&1; then
        ok "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt – Auflösung funktioniert"
        return 0
    fi
    die "DNS im Container weiterhin ohne Funktion (auch mit Fallback).\n  Prüfe: pct exec $id -- cat /etc/resolv.conf && pct exec $id -- ping -c2 1.1.1.1\n  Firewall/Router: ausgehende DNS-Anfragen (Port 53) am Bridge-Netz erlauben."
}

ensure_ct_running() {
    local ct_id="$1" state
    state=$(pct status "$ct_id" 2>/dev/null || echo "unknown")
    if [[ "$state" == *"running"* ]]; then
        return 0
    fi
    warn "Container $ct_id läuft nicht (Status: ${state}) – starte ihn ..."
    if ! pct start "$ct_id" 2>&1 | tail -2; then
        die "Container $ct_id konnte nicht gestartet werden.\n  Manuell prüfen: pct start $ct_id && pct status $ct_id"
    fi
    info "Warte auf Netzwerk des Containers ..."
    local i ip=""
    for i in $(seq 1 60); do
        ip=$(pct exec "$ct_id" -- hostname -I 2>/dev/null | tr -d ' \n' || true)
        if [[ -n "$ip" ]]; then
            ok "Container läuft (IP: ${ip%% *})"
            return 0
        fi
        sleep 1
    done
    die "Container $ct_id hat nach 60 s keine IP (Bridge/Netz prüfen: pct exec $ct_id -- ip a)"
}

host_arch() {
    case "$(uname -m 2>/dev/null || echo unbekannt)" in
        x86_64)        echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        *)             echo "" ;;
    esac
}

verify_ct_started() {
    local id="$1" state out=""
    state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" == "running" ]]; then
        ok "Container $id läuft (Status: running)"
        return 0
    fi
    warn "Container $id läuft NICHT (Status: ${state:-unbekannt}) – 'pct create --start 1' hat es nicht gestartet."
    out=$(pct start "$id" 2>&1 || true)
    while IFS= read -r line; do echo "    $line"; done <<< "$out"
    if pct status "$id" 2>/dev/null | grep -q 'status: running'; then
        warn "Container $id läuft nach manuellem pct start – fahre fort."
        return 0
    fi
    die "Container $id startet nicht.\n  pct start sagte: ${out:-<keine Ausgabe>}\n  Häufigste Ursache: Template-Architektur ≠ Host-Architektur ($(uname -m) → $(host_arch || echo unbekannt)).\n  Manuell prüfen: pct start $id && pct status $id"
}

# ── Storage-Wahl: Thin-Pools nur mit Reserve, sonst dir/lvm ────────────────
storage_rank() {
    case "$1" in
        lvmthin)                     echo 0 ;;
        zfspool)                     echo 1 ;;
        btrfs)                       echo 2 ;;
        lvm)                         echo 3 ;;
        cephfs)                      echo 4 ;;
        rbd)                         echo 5 ;;
        nfs|cifs|glusterfs|sheepdog) echo 6 ;;
        dir)                         echo 9 ;;
        *)                           echo 7 ;;
    esac
}

is_thin_type() {
    case "$1" in
        lvmthin|zfspool|btrfs) return 0 ;;
        *) return 1 ;;
    esac
}

format_gb() {
    LC_ALL=C awk -v mb="$1" 'BEGIN { printf "%.1f GB", mb / 1024 }'
}

# Wählt ein Storage mit genug Platz. Thin-Pools nur, wenn nach der Disk noch
# mindestens 25 % (min. 5 GB) frei bleiben. Gibt den Namen aus (leer = keiner).
detect_storage() {
    local need_mb="${1:-0}"
    local out="" rows="" name type total_mb avail_mb rank reserve_mb fits
    local fit_name="" fit_rank=99 fit_mb=-1
    out=$(pvesm status --content rootdir 2>/dev/null || true)
    if [[ -z "$out" ]]; then
        out=$(pvesm status 2>/dev/null || true)
    fi
    if [[ -z "$out" ]]; then
        printf ''
        return 0
    fi
    rows=$(LC_ALL=C awk '
        NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $3 != "active" { next }
        NF < 6 { next }
        {
            total = $4 + 0; avail = $(NF-1) + 0;
            div = kib ? 1024 : 1048576;
            printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div;
        }' <<< "$out")
    while read -r name type total_mb avail_mb; do
        [[ -n "${name:-}" ]] || continue
        rank=$(storage_rank "$type")
        if is_thin_type "$type"; then
            reserve_mb=$(LC_ALL=C awk -v t="$total_mb" 'BEGIN { r = t * 0.25; if (r < 5120) r = 5120; printf "%.1f", r }')
            fits=$(LC_ALL=C awk -v a="$avail_mb" -v n="$need_mb" -v r="$reserve_mb" \
                'BEGIN { print ((a - n) >= r) ? "1" : "0" }')
        else
            fits=$(LC_ALL=C awk -v a="$avail_mb" -v n="$need_mb" \
                'BEGIN { print (a >= n) ? "1" : "0" }')
        fi
        if [[ "$fits" == "1" ]]; then
            if [[ "$rank" -lt "$fit_rank" ]] || { [[ "$rank" -eq "$fit_rank" ]] && LC_ALL=C awk -v a="$avail_mb" -v b="$fit_mb" 'BEGIN { exit !(a > b) }'; }; then
                fit_name="$name"
                fit_rank="$rank"
                fit_mb="$avail_mb"
            fi
        fi
    done <<< "$rows"
    printf '%s' "$fit_name"
}

storage_free_mb() {
    local storage="$1" out avail
    out=$(pvesm status 2>/dev/null || true)
    avail=$(LC_ALL=C awk -v s="$storage" '
        NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $1 != s || $3 != "active" { next }
        {
            v = $(NF-1) + 0;
            div = kib ? 1024 : 1048576;
            printf "%.0f\n", v / div;
        }' <<< "$out" | head -1)
    printf '%s' "${avail:-0}"
}

storage_total_mb() {
    local storage="$1" out total
    out=$(pvesm status 2>/dev/null || true)
    total=$(LC_ALL=C awk -v s="$storage" '
        NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $1 != s || $3 != "active" { next }
        {
            v = $4 + 0;
            div = kib ? 1024 : 1048576;
            printf "%.0f\n", v / div;
        }' <<< "$out" | head -1)
    printf '%s' "${total:-0}"
}

storage_type() {
    pvesm status 2>/dev/null | awk -v s="$1" '$1==s {print $2; exit}' || true
}

find_template_storage() {
    local s=""
    s=$(pvesm status --content vztmpl 2>/dev/null | awk 'NR>1 && $1=="local" {print $1; exit}' || true)
    if [[ -z "$s" ]]; then
        s=$(pvesm status --content vztmpl 2>/dev/null | awk 'NR>1 {print $1; exit}' || true)
    fi
    echo "${s:-local}"
}

# WooCommerce 11.x braucht PHP >= 8.3 → nur Debian 13 (PHP 8.4) verwenden.
pick_template() {
    local arch="$1" input="" t=""
    input=$(cat)
    t=$(grep -o "debian-13-standard[^ ]*_${arch}\.tar[^ ]*" <<< "$input" | sort -rV | head -1 || true)
    printf '%s' "$t"
}

# Liest einen Wert aus /etc/woocommerce/install.env im Container.
get_ct_env() {
    local ct_id="$1" key="$2"
    case "$key" in
        STORED_PORT|STORED_TITLE|STORED_ADMIN_USER|STORED_ADMIN_EMAIL|STORED_ADMIN_PASSWORD|STORED_DB_PASSWORD|STORED_LOCALE|STORED_TIMEZONE|STORED_ROOT_URL|STORED_PHP_SVC|STORED_WP_VERSION|STORED_WC_VERSION|STORED_DEMO) ;;
        *) return 0 ;;
    esac
    pct exec "$ct_id" -- sed -n "s/^${key}='\(.*\)'/\1/p" /etc/woocommerce/install.env 2>/dev/null | head -1 || true
}

valid_cidr() {
    local v="$1" ip mask o
    [[ "$v" == */* ]] || return 1
    ip="${v%%/*}"; mask="${v##*/}"
    [[ "$mask" =~ ^[0-9]+$ && "$mask" -ge 1 && "$mask" -le 32 ]] || return 1
    IFS=. read -r -a parts <<< "$ip"
    [[ ${#parts[@]} -eq 4 ]] || return 1
    for o in "${parts[@]}"; do
        [[ "$o" =~ ^[0-9]+$ && "$o" -le 255 ]] || return 1
    done
    return 0
}

valid_ipv4() {
    local o
    IFS=. read -r -a parts <<< "$1"
    [[ ${#parts[@]} -eq 4 ]] || return 1
    for o in "${parts[@]}"; do
        [[ "$o" =~ ^[0-9]+$ && "$o" -le 255 ]] || return 1
    done
    return 0
}

valid_email() {
    [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]
}

gen_admin_pass() {
    local p=""
    p=$(openssl rand -base64 24 2>/dev/null | tr -dc 'A-Za-z0-9' | cut -c1-14 || true)
    if [[ ${#p} -lt 10 ]]; then
        p="Woo$(date +%s%N | cut -c1-12)"
    fi
    printf 'Woo-%s-9A!' "$p"
}

gen_db_pass() {
    local p=""
    p=$(openssl rand -hex 16 2>/dev/null | tr -dc 'a-f0-9' || true)
    if [[ ${#p} -lt 16 ]]; then
        p="woo$(date +%s%N)"
    fi
    printf '%s' "$p"
}

# ── Argumente parsen ───────────────────────────────────────────────────────
parse_args() {
    local args=("$@")
    # `bash -c "SCRIPT" -- --update` setzt $0="--" und übergibt Optionen in $@;
    # `bash -c "SCRIPT" --update` setzt $0="--update" direkt. Beides abfangen.
    if [[ "$0" == -* && "$0" != "--" && "$0" != "-s" && "$0" != "-c" ]]; then
        args=("$0" "${args[@]}")
    fi
    local i=0 n=${#args[@]} opt val
    while [[ $i -lt $n ]]; do
        opt="${args[$i]}"
        case "$opt" in
            ""|"--"|"\""|"'")  i=$((i + 1)) ;;
            --id|--hostname|--storage|--rootfs|--disk|--cores|--memory|--swap|--bridge|--ip|--gateway|--password|--sshkey|--port|--site-title|--admin-user|--admin-password|--admin-email|--locale|--timezone|--url)
                if [[ $((i + 1)) -ge $n ]]; then
                    die "Option $opt braucht einen Wert (–help zeigt alle Optionen)."
                fi
                val="${args[$((i + 1))]}"
                i=$((i + 2))
                case "$opt" in
                    --id)             CT_ID="$val" ;;
                    --hostname)       CT_HOSTNAME="$val" ;;
                    --storage)        CT_STORAGE="$val" ;;
                    --rootfs|--disk)  CT_ROOTFS="$val" ;;
                    --cores)          CT_CORES="$val" ;;
                    --memory)         CT_MEMORY="$val" ;;
                    --swap)           CT_SWAP="$val" ;;
                    --bridge)         CT_BRIDGE="$val" ;;
                    --ip)             CT_IP="$val" ;;
                    --gateway)        CT_GATEWAY="$val" ;;
                    --password)       CT_PASSWORD="$val" ;;
                    --sshkey)         CT_SSHKEY="$val" ;;
                    --port)           PORT="$val"; PORT_GIVEN=true ;;
                    --site-title)     SITE_TITLE="$val"; TITLE_GIVEN=true ;;
                    --admin-user)     ADMIN_USER="$val"; ADMIN_USER_GIVEN=true ;;
                    --admin-password) ADMIN_PASSWORD="$val"; ADMIN_PASSWORD_GIVEN=true ;;
                    --admin-email)    ADMIN_EMAIL="$val"; ADMIN_EMAIL_GIVEN=true ;;
                    --locale)         LOCALE="$val"; LOCALE_GIVEN=true ;;
                    --timezone)       TIMEZONE="$val"; TIMEZONE_GIVEN=true ;;
                    --url)            ROOT_URL="$val" ;;
                esac
                ;;
            --demo-products)      DEMO_PRODUCTS=true; DEMO_GIVEN=true; i=$((i + 1)) ;;
            --no-demo-products)   DEMO_PRODUCTS=false; DEMO_GIVEN=true; i=$((i + 1)) ;;
            --force)              FORCE_RECREATE=true; i=$((i + 1)) ;;
            --yes|-y|--non-interactive) ASSUME_YES=true; i=$((i + 1)) ;;
            --update)             UPDATE=true; i=$((i + 1)) ;;
            --uninstall)          UNINSTALL=true; i=$((i + 1)) ;;
            --status)             STATUS_CHECK=true; i=$((i + 1)) ;;
            --backup)
                BACKUP_MODE=true
                i=$((i + 1))
                if [[ $i -lt $n && "${args[$i]}" != -* ]]; then
                    BACKUP_FILE="${args[$i]}"
                    i=$((i + 1))
                fi
                ;;
            --logs)
                SHOW_LOGS=true
                i=$((i + 1))
                if [[ $i -lt $n && "${args[$i]}" =~ ^[0-9]+$ ]]; then
                    LOGS_LINES="${args[$i]}"
                    i=$((i + 1))
                fi
                ;;
            --debug)              set -x; i=$((i + 1)) ;;
            --help|-h)            print_help; exit 0 ;;
            *) die "Unbekannte Option: ${args[$i]}  (–help zeigt alle Optionen)" ;;
        esac
    done

    ROOT_URL="${ROOT_URL%/}"

    # ── Validierung ────────────────────────────────────────────────────────
    if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [[ "$PORT" -lt 1 || "$PORT" -gt 65535 ]]; then
        die "Ungültiger Port: '$PORT' (1–65535 erwartet, z. B. --port 80)"
    fi
    if ! [[ "$CT_CORES" =~ ^[0-9]+$ ]] || [[ "$CT_CORES" -lt 1 || "$CT_CORES" -gt 64 ]]; then
        die "Ungültige Core-Anzahl: '$CT_CORES' (1–64 erwartet)"
    fi
    if ! [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] || [[ "$CT_MEMORY" -lt 512 ]]; then
        die "Ungültiger RAM-Wert: '$CT_MEMORY' (MB, mindestens 512)"
    fi
    if ! [[ "$CT_SWAP" =~ ^[0-9]+$ ]]; then
        die "Ungültiger Swap-Wert: '$CT_SWAP' (MB, 0 erlaubt)"
    fi
    if ! [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] || [[ "$CT_ROOTFS" -lt 6 ]]; then
        die "Ungültige Disk-Größe: '$CT_ROOTFS' (GB, mindestens 6 – Debian 13 + nginx/PHP + MariaDB + WordPress/WooCommerce)"
    fi
    if ! [[ "$CT_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
        die "Ungültiger Hostname: '$CT_HOSTNAME' (lowercase a-z, 0-9, '-')"
    fi
    if [[ -n "$CT_ID" ]] && { ! [[ "$CT_ID" =~ ^[0-9]+$ ]] || [[ "$CT_ID" -lt 100 ]]; }; then
        die "Ungültige CT-ID: '$CT_ID' (numerisch, ≥ 100)"
    fi
    if [[ -z "$SITE_TITLE" || ${#SITE_TITLE} -gt 100 || "$SITE_TITLE" == *"'"* || "$SITE_TITLE" == *$'\n'* || "$SITE_TITLE" == *'\'* ]]; then
        die "Ungültiger Shop-Titel (1–100 Zeichen, ohne ' und \\)."
    fi
    if ! [[ "$ADMIN_USER" =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then
        die "Ungültiger Admin-Benutzer: '$ADMIN_USER' (A-Z a-z 0-9 . _ -; max. 32 Zeichen)"
    fi
    if ! valid_email "$ADMIN_EMAIL"; then
        die "Ungültige Admin-E-Mail: '$ADMIN_EMAIL'"
    fi
    if $ADMIN_PASSWORD_GIVEN && { ! [[ "$ADMIN_PASSWORD" =~ ^[A-Za-z0-9._@!#%+-]{8,128}$ ]]; }; then
        die "Ungültiges Admin-Passwort (8–128 Zeichen: A-Z a-z 0-9 . _ @ ! # % + -)."
    fi
    if ! [[ "$LOCALE" =~ ^[a-z]{2}(_[A-Z]{2})?$ ]]; then
        die "Ungültige Locale: '$LOCALE' (z. B. de_DE, en_US)"
    fi
    if [[ -n "$TIMEZONE" ]] && ! [[ "$TIMEZONE" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]]; then
        die "Ungültige Zeitzone: '$TIMEZONE' (z. B. Europe/Berlin)"
    fi
    if [[ -n "$ROOT_URL" ]] && ! [[ "$ROOT_URL" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?$ ]]; then
        die "Ungültige --url: '$ROOT_URL' (z. B. https://shop.example.de – ohne Pfad und ohne Slash am Ende)"
    fi
    if ! [[ "$LOGS_LINES" =~ ^[0-9]+$ ]] || [[ "$LOGS_LINES" -lt 1 || "$LOGS_LINES" -gt 5000 ]]; then
        die "Ungültige Zeilenzahl für --logs: '$LOGS_LINES'"
    fi
    if [[ "$CT_IP" != "dhcp" ]] && ! valid_cidr "$CT_IP"; then
        die "Ungültige IP: '$CT_IP' (dhcp oder CIDR wie 192.168.178.50/24 erwartet)"
    fi
    if [[ -n "$CT_GATEWAY" ]] && ! valid_ipv4 "$CT_GATEWAY"; then
        die "Ungültiges Gateway: '$CT_GATEWAY' (IPv4 wie 192.168.178.1 erwartet)"
    fi
    if [[ -n "$CT_GATEWAY" && "$CT_IP" == "dhcp" ]]; then
        die "--gateway geht nur zusammen mit einer statischen --ip (z. B. --ip 192.168.178.50/24)."
    fi
}

print_help() {
    cat <<'EOF'
🛒 WooCommerce – Proxmox-Installer (WordPress + WooCommerce + Storefront)

Installation:   bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)"

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " --id 215):
  --id ID              Container-ID (Default: nächste freie ID via pvesh)
  --hostname NAME      Container-Hostname (Default: woocommerce)
  --storage NAME       Storage für rootfs (Default: automatisch – Thin-Pool mit Reserve vor dir)
  --rootfs GB, --disk GB  Disk-Größe (Default: 6 – Debian 13 + nginx/PHP + MariaDB + WordPress/WooCommerce)
  --cores N            vCPUs (Default: 2)
  --memory MB          RAM (Default: 2048)
  --swap MB            Swap (Default: 1024)
  --bridge BR          Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR            Statt DHCP, z. B. 192.168.178.50/24 (+ --gateway 192.168.178.1)
  --gateway GW         Gateway für statische IP
  --password PW        Root-Passwort des Containers (Default: automatisch generiert)
  --sshkey PFAD|URL    Public-Key-Datei oder URL – SSH-Key-Login als root im CT
  --port PORT          Web-Port im Container (Default: 80 – WordPress-Standard)
  --site-title TITEL   Shop-/Website-Titel (Default: Mein Shop)
  --admin-user NAME    WordPress-Admin-Benutzer (Default: admin)
  --admin-password PW  WordPress-Admin-Passwort (Default: generiert; mind. 8 Zeichen)
  --admin-email MAIL   WordPress-Admin-E-Mail (Default: admin@example.com)
  --locale CODE        WordPress-Locale (Default: de_DE; z. B. en_US)
  --timezone TZ        Zeitzone (Default: Europe/Berlin)
  --url URL            Öffentliche URL (Reverse-Proxy/HTTPS), z. B. https://shop.example.de
                       (Default: http://<CT-IP>)
  --demo-products      Demo-Produkte anlegen (Default: an)
  --no-demo-products   Keine Demo-Produkte anlegen
  --force              Vorhandenen Container mit gleichem Hostname ersetzen (löscht ALLE Daten!)
  --yes / -y / --non-interactive  Rückfragen überspringen
  --update             WordPress, Plugins, Themes und WooCommerce im bestehenden Container aktualisieren
                       (Daten, Einstellungen und Zugangsdaten bleiben erhalten)
  --uninstall          Container stoppen und löschen (fragt nach, außer --yes)
  --status             Status, URL, Versionen und Zugangsdaten anzeigen
  --backup [DATEI]     Backup ziehen (MariaDB-Dump + wp-content + wp-config + Konfiguration)
  --logs [N]           Letzte N Log-Zeilen (nginx, PHP-FPM, MariaDB, Setup)
  --debug              Vollständiges bash -x-Trace

Env-Variablen für Automatisierung:
  WC_CT_ID, WC_PORT, WC_SITE_TITLE, WC_ADMIN_USER, WC_ADMIN_PASSWORD, WC_ADMIN_EMAIL,
  WC_LOCALE, WC_TIMEZONE, WC_URL, WC_DISK, WC_CORES, WC_MEMORY, WC_STORAGE

Modus:  Install (Default) / --update / --uninstall / --status / --backup / --logs
EOF
}

# ── In-Container-Setup-Script (idempotent) ─────────────────────────────────
# QUOTETER Heredoc ('INNEREOF') – nichts wird vom HOST expandiert; alle Werte
# kommen als Umgebungsvariablen via `pct exec -- env ...`.
write_inner_script() {
    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# WooCommerce In-Container-Setup (idempotent – safe für Update & Re-Install)
# env: WC_MODE (install|update), WC_PORT, WC_BASE_URL, WC_ROOT_URL, WC_SITE_TITLE,
#      WC_ADMIN_USER, WC_ADMIN_EMAIL, WC_LOCALE, WC_TIMEZONE, WC_DEMO_PRODUCTS,
#      WC_ADMIN_PASSWORD, WC_DB_PASSWORD, WC_HOST_DNS
# =============================================================================
set -Eeuo pipefail
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C.UTF-8
export LANG=C.UTF-8
umask 022

die(){ echo "✘ $1" >&2; exit 1; }
log(){ echo ">>> $*"; }
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

APP_DIR="/var/www/wordpress"
ENV_FILE="/etc/woocommerce/install.env"
WC_MODE="${WC_MODE:-install}"

: "${WC_PORT:?WC_PORT fehlt}"
: "${WC_BASE_URL:?WC_BASE_URL fehlt}"
[[ "$WC_PORT" =~ ^[0-9]+$ && "$WC_PORT" -ge 1 && "$WC_PORT" -le 65535 ]] || die "Ungültiger Port: $WC_PORT"
[[ "$WC_MODE" == "install" || "$WC_MODE" == "update" ]] || die "Ungültiger Modus: $WC_MODE"

# Bestehende Zugangsdaten/Setup-Werte übernehmen (Update / Re-Run)
# shellcheck disable=SC2034  # STORED_PORT wird nur geschrieben/gelesen (install.env)
STORED_PORT="" STORED_TITLE="" STORED_ADMIN_USER="" STORED_ADMIN_EMAIL=""
STORED_ADMIN_PASSWORD="" STORED_DB_PASSWORD="" STORED_LOCALE="" STORED_TIMEZONE=""
STORED_ROOT_URL="" STORED_PHP_SVC="" STORED_WP_VERSION="" STORED_WC_VERSION="" STORED_DEMO=""
if [ -f "$ENV_FILE" ]; then
    # shellcheck disable=SC1090
    . "$ENV_FILE"
fi

SITE_TITLE="${WC_SITE_TITLE:-${STORED_TITLE:-Mein Shop}}"
ADMIN_USER="${WC_ADMIN_USER:-${STORED_ADMIN_USER:-admin}}"
ADMIN_EMAIL="${WC_ADMIN_EMAIL:-${STORED_ADMIN_EMAIL:-admin@example.com}}"
LOCALE="${WC_LOCALE:-${STORED_LOCALE:-de_DE}}"
TIMEZONE="${WC_TIMEZONE:-${STORED_TIMEZONE:-Europe/Berlin}}"
ROOT_URL="${WC_ROOT_URL:-${STORED_ROOT_URL:-$WC_BASE_URL}}"
DB_PASSWORD="${STORED_DB_PASSWORD:-${WC_DB_PASSWORD:-}}"
ADMIN_PASSWORD="${STORED_ADMIN_PASSWORD:-${WC_ADMIN_PASSWORD:-}}"
DEMO_PRODUCTS="${WC_DEMO_PRODUCTS:-${STORED_DEMO:-1}}"

if [ ! -f "$APP_DIR/wp-config.php" ]; then
    [ -n "$DB_PASSWORD" ] || die "DB-Passwort fehlt (weder gespeichert noch übergeben)."
    [ -n "$ADMIN_PASSWORD" ] || die "Admin-Passwort fehlt (weder gespeichert noch übergeben)."
    [[ "$DB_PASSWORD" =~ ^[A-Za-z0-9]+$ ]] || die "DB-Passwort enthält unerlaubte Zeichen."
fi

mkdir -p /etc/woocommerce
( umask 077; cat > "$ENV_FILE" <<ENVEOF
STORED_PORT='${WC_PORT}'
STORED_TITLE='${SITE_TITLE}'
STORED_ADMIN_USER='${ADMIN_USER}'
STORED_ADMIN_EMAIL='${ADMIN_EMAIL}'
STORED_ADMIN_PASSWORD='${ADMIN_PASSWORD}'
STORED_DB_PASSWORD='${DB_PASSWORD}'
STORED_LOCALE='${LOCALE}'
STORED_TIMEZONE='${TIMEZONE}'
STORED_ROOT_URL='${ROOT_URL}'
STORED_PHP_SVC='${STORED_PHP_SVC}'
STORED_WP_VERSION='${STORED_WP_VERSION}'
STORED_WC_VERSION='${STORED_WC_VERSION}'
STORED_DEMO='${DEMO_PRODUCTS}'
ENVEOF
)
chmod 600 "$ENV_FILE"

if [ -n "${WC_HOST_DNS:-}" ]; then
    log "DNS festschreiben (DHCP-DNS nicht überschreiben) ..."
    mkdir -p /etc/dhcp/dhclient-enter-hooks.d
    printf '# WooCommerceServer: resolv.conf nicht von DHCP überschreiben lassen\nmake_resolv_conf() { :; }\n' > /etc/dhcp/dhclient-enter-hooks.d/no-dns
    printf 'nameserver %s\nnameserver 1.1.1.1\nnameserver 9.9.9.9\n' "$WC_HOST_DNS" > /etc/resolv.conf
fi

log "Pakete installieren (nginx, PHP-FPM, MariaDB, Werkzeuge) ..."
ok=0
for attempt in 1 2 3 4 5; do
    if apt-get update -qq -o Acquire::Retries=3 \
      && apt-get install -y -qq --no-install-recommends -o Acquire::Retries=3 \
           ca-certificates curl unzip openssl nginx mariadb-server mariadb-client \
           php-fpm php-cli php-mysql php-gd php-curl php-xml php-mbstring php-zip php-intl php-bcmath \
           fonts-dejavu-core; then
        ok=1
        break
    fi
    echo "apt-Versuch ${attempt} fehlgeschlagen (evtl. Lock) – warte 10 s" >&2
    sleep 10
done
[ "$ok" -eq 1 ] || die "Paketinstallation nach 5 Versuchen fehlgeschlagen."
apt-get check >/dev/null
echo "    Paketinstallation abgeschlossen."

php -r 'exit(version_compare(PHP_VERSION, "8.3.0", ">=") ? 0 : 1);' \
    || die "PHP >= 8.3 erforderlich, installiert ist $(php -v | head -1)."
PHP_VER="$(php -r 'echo PHP_MAJOR_VERSION . "." . PHP_MINOR_VERSION;')"
PHP_SOCK="/run/php/php${PHP_VER}-fpm.sock"
PHP_FPM_SVC="php${PHP_VER}-fpm"
sed -i "s/^STORED_PHP_SVC='.*'/STORED_PHP_SVC='${PHP_FPM_SVC}'/" "$ENV_FILE"
echo "    PHP ${PHP_VER}, FPM-Service ${PHP_FPM_SVC}"

log "PHP-FPM konfigurieren ..."
mkdir -p "/etc/php/${PHP_VER}/fpm/conf.d" "/etc/php/${PHP_VER}/cli/conf.d"
cat > "/etc/php/${PHP_VER}/fpm/conf.d/90-woocommerce.ini" <<INIEOF
upload_max_filesize = 128M
post_max_size = 128M
memory_limit = 512M
max_execution_time = 300
max_input_vars = 5000
max_file_uploads = 50
date.timezone = ${TIMEZONE}
expose_php = Off
INIEOF
cp "/etc/php/${PHP_VER}/fpm/conf.d/90-woocommerce.ini" "/etc/php/${PHP_VER}/cli/conf.d/90-woocommerce.ini"

log "MariaDB starten und Datenbank vorbereiten ..."
systemctl enable mariadb >/dev/null 2>&1 || true
systemctl start mariadb || true
for _ in $(seq 1 30); do
    mariadb -e 'SELECT 1' >/dev/null 2>&1 && break
    sleep 1
done
mariadb -e 'SELECT 1' >/dev/null 2>&1 || die "MariaDB nimmt keine Verbindungen an (journalctl -u mariadb)."

if [ -n "$DB_PASSWORD" ]; then
    log "Datenbank 'woocommerce' und Benutzer 'woo' anlegen/prüfen ..."
    mariadb <<SQL
CREATE DATABASE IF NOT EXISTS woocommerce CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'woo'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';
ALTER USER 'woo'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';
CREATE USER IF NOT EXISTS 'woo'@'127.0.0.1' IDENTIFIED BY '${DB_PASSWORD}';
ALTER USER 'woo'@'127.0.0.1' IDENTIFIED BY '${DB_PASSWORD}';
GRANT ALL PRIVILEGES ON woocommerce.* TO 'woo'@'localhost';
GRANT ALL PRIVILEGES ON woocommerce.* TO 'woo'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL
fi

if ! command -v wp >/dev/null 2>&1; then
    log "WP-CLI installieren (offizielles Phar) ..."
    curl -fsSL --retry 3 --retry-delay 2 -o /usr/local/bin/wp \
        https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
        || die "WP-CLI-Download fehlgeschlagen."
    chmod 0755 /usr/local/bin/wp
fi
command -v wp >/dev/null 2>&1 || die "wp nicht im PATH."
wp --info --allow-root >/dev/null 2>&1 || die "WP-CLI nicht funktionsfähig (wp --info)."

log "nginx konfigurieren (Port ${WC_PORT}) ..."
cat > /etc/nginx/sites-available/woocommerce.conf <<'NGINXEOF'
server {
    listen __PORT__ default_server;
    listen [::]:__PORT__ default_server;
    server_name _;

    root /var/www/wordpress;
    index index.php index.html;
    client_max_body_size 128m;

    location / {
        try_files $uri $uri/ /index.php?$args;
    }

    location = /sw.js {
        add_header Cache-Control "no-cache, no-store, must-revalidate";
        add_header Service-Worker-Allowed "/";
        try_files $uri =404;
    }
    location = /manifest.webmanifest {
        default_type application/manifest+json;
        add_header Cache-Control "no-cache";
        try_files $uri =404;
    }
    location = /offline.html {
        add_header Cache-Control "no-cache";
        try_files $uri =404;
    }
    location ^~ /icons/ {
        try_files $uri =404;
        expires 7d;
    }
    location = /favicon.ico { log_not_found off; access_log off; try_files $uri =404; }
    location = /robots.txt  { log_not_found off; access_log off; try_files $uri =404; }

    # Kein PHP unter wp-content/uploads ausführen, Uploads nie an PHP weiterreichen
    location ~* /wp-content/uploads/.*\.(php|phtml|phar)$ { deny all; }
    location /wp-content/uploads/ { try_files $uri =404; }

    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|webp|avif|woff|woff2)$ {
        try_files $uri =404;
        expires 7d;
        log_not_found off;
    }

    location = /xmlrpc.php { deny all; }
    location = /wp-config.php { deny all; }
    location ~ /\.(?!well-known) { deny all; }

    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:__SOCK__;
        fastcgi_read_timeout 300s;
        fastcgi_buffers 16 16k;
        fastcgi_buffer_size 32k;
    }
}
NGINXEOF
sed -i "s|__PORT__|${WC_PORT}|g; s|__SOCK__|${PHP_SOCK}|g" /etc/nginx/sites-available/woocommerce.conf
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/woocommerce.conf /etc/nginx/sites-enabled/woocommerce.conf
nginx -t || die "nginx-Konfiguration ungültig."
systemctl enable nginx "$PHP_FPM_SVC" mariadb >/dev/null 2>&1 || true
systemctl restart "$PHP_FPM_SVC"
systemctl restart nginx

wp_cli() { wp --path="$APP_DIR" --allow-root "$@"; }
mkdir -p "$APP_DIR"

NEED_INSTALL=0
if [ ! -f "$APP_DIR/wp-config.php" ] || ! wp_cli core is-installed >/dev/null 2>&1; then
    NEED_INSTALL=1
fi

if [ ! -f "$APP_DIR/wp-load.php" ]; then
    log "WordPress herunterladen (Locale ${LOCALE}) ..."
    if ! wp_cli core download --locale="$LOCALE" --force; then
        log "Locale-Paket nicht verfügbar – lade Standard-WordPress ..."
        wp_cli core download --force
    fi
fi
[ -f "$APP_DIR/wp-load.php" ] || die "WordPress-Core unvollständig (wp-load.php fehlt)."

if [ ! -f "$APP_DIR/wp-config.php" ]; then
    log "wp-config.php anlegen ..."
    [ -n "$DB_PASSWORD" ] || die "DB-Passwort fehlt."
    wp_cli config create --dbname=woocommerce --dbuser=woo --dbpass="$DB_PASSWORD" --dbhost=127.0.0.1 \
        --dbcharset=utf8mb4 --dbcollate=utf8mb4_unicode_ci --skip-check
    wp_cli config set FS_METHOD direct
    wp_cli config set DISALLOW_FILE_EDIT true --raw
    wp_cli config set WP_DEBUG false --raw
    wp_cli config set WP_MEMORY_LIMIT 256M
fi

ensure_wc_pages() {
    cat > /tmp/wc-pages.php <<'PHP'
<?php
$pages = array(
    'woocommerce_shop_page_id'      => array('Shop', 'Shop', ''),
    'woocommerce_cart_page_id'      => array('Warenkorb', 'Cart', '[woocommerce_cart]'),
    'woocommerce_checkout_page_id'  => array('Kasse', 'Checkout', '[woocommerce_checkout]'),
    'woocommerce_myaccount_page_id' => array('Mein Konto', 'My Account', '[woocommerce_my_account]'),
);
$is_de = (strpos(get_locale(), 'de') === 0);
foreach ($pages as $opt => $data) {
    $id = (int) get_option($opt, 0);
    if ($id > 0 && get_post($id)) {
        if ($is_de && $data[0] !== $data[1]) {
            $post = get_post($id);
            if ($post && strcasecmp($post->post_title, $data[1]) === 0) {
                wp_update_post(array('ID' => $id, 'post_title' => $data[0]));
            }
        }
        continue;
    }
    $slug = str_replace(array('woocommerce_', '_page_id'), '', $opt);
    $slug = ($slug === 'myaccount') ? 'my-account' : $slug;
    $new = wp_insert_post(array(
        'post_title'   => $is_de ? $data[0] : $data[1],
        'post_content' => $data[2],
        'post_status'  => 'publish',
        'post_type'    => 'page',
        'post_name'    => $slug,
    ));
    if (!is_wp_error($new) && $new) {
        update_option($opt, $new);
    }
}
PHP
    wp_cli eval-file /tmp/wc-pages.php >/dev/null
    rm -f /tmp/wc-pages.php
}

setup_store_menu() {
    cat > /tmp/wc-menu.php <<'PHP'
<?php
$is_de = (strpos(get_locale(), 'de') === 0);
$menu_name = $is_de ? 'Hauptmenü' : 'Main Menu';
$menu = wp_get_nav_menu_object($menu_name);
if ($menu) {
    $menu_id = (int) $menu->term_id;
} else {
    $menu_id = wp_create_nav_menu($menu_name);
}
if (is_wp_error($menu_id) || !$menu_id) {
    exit(0);
}
$items = wp_get_nav_menu_items($menu_id);
if (empty($items)) {
    wp_update_nav_menu_item($menu_id, 0, array(
        'menu-item-title'  => $is_de ? 'Start' : 'Home',
        'menu-item-url'    => home_url('/'),
        'menu-item-status' => 'publish',
        'menu-item-type'   => 'custom',
    ));
    $shop_id = (int) get_option('woocommerce_shop_page_id', 0);
    if ($shop_id > 0) {
        wp_update_nav_menu_item($menu_id, 0, array(
            'menu-item-object-id' => $shop_id,
            'menu-item-object'    => 'page',
            'menu-item-type'      => 'post_type',
            'menu-item-status'    => 'publish',
        ));
    }
    $account_id = (int) get_option('woocommerce_myaccount_page_id', 0);
    if ($account_id > 0) {
        wp_update_nav_menu_item($menu_id, 0, array(
            'menu-item-object-id' => $account_id,
            'menu-item-object'    => 'page',
            'menu-item-type'      => 'post_type',
            'menu-item-status'    => 'publish',
        ));
    }
}
$locations = get_theme_mod('nav_menu_locations', array());
if (empty($locations['primary'])) {
    $locations['primary'] = $menu_id;
    set_theme_mod('nav_menu_locations', $locations);
}
PHP
    wp_cli eval-file /tmp/wc-menu.php >/dev/null
    rm -f /tmp/wc-menu.php
}

setup_homepage() {
    cat > /tmp/wc-homepage.php <<'PHP'
<?php
if (get_option('woocommerce_proxmox_front_page_id')) {
    exit(0);
}
$is_de = (strpos(get_locale(), 'de') === 0);
$slug = $is_de ? 'startseite' : 'home';
$title = $is_de ? 'Startseite' : 'Home';
$page = get_page_by_path($slug);
if ($page) {
    $page_id = (int) $page->ID;
} else {
    $page_id = wp_insert_post(array(
        'post_title'   => $title,
        'post_content' => '',
        'post_status'  => 'publish',
        'post_type'    => 'page',
        'post_name'    => $slug,
    ));
}
if (!is_wp_error($page_id) && $page_id) {
    update_post_meta($page_id, '_wp_page_template', 'template-homepage.php');
    update_option('show_on_front', 'page');
    update_option('page_on_front', $page_id);
    update_option('woocommerce_proxmox_front_page_id', $page_id);
}
PHP
    wp_cli eval-file /tmp/wc-homepage.php >/dev/null
    rm -f /tmp/wc-homepage.php
}

create_demo_products() {
    cat > /tmp/wc-demo-products.php <<'PHP'
<?php
if (!class_exists('WC_Product_Simple')) {
    fwrite(STDERR, "WooCommerce nicht geladen\n");
    exit(1);
}
require_once ABSPATH . 'wp-admin/includes/file.php';
require_once ABSPATH . 'wp-admin/includes/image.php';
require_once ABSPATH . 'wp-admin/includes/media.php';
$font = '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf';
$items = array(
    array('Demo-Produkt: Kaffeebecher', '14.90', 'Keramikbecher mit 350 ml – Beispielprodukt zum Testen des Shops.', 'Kaffeebecher', 'demo-kaffeebecher', array(0x7f, 0x54, 0xb3)),
    array('Demo-Produkt: T-Shirt', '24.90', 'Baumwoll-T-Shirt in Bio-Qualität – Beispielprodukt.', 'T-Shirt', 'demo-t-shirt', array(0x2f, 0x7d, 0x6b)),
    array('Demo-Produkt: Notizbuch', '9.90', 'Notizbuch im A5-Format – Beispielprodukt.', 'Notizbuch', 'demo-notizbuch', array(0xc2, 0x5b, 0x4e)),
    array('Demo-Produkt: Trinkflasche', '19.90', 'Edelstahl-Trinkflasche mit 500 ml – Beispielprodukt.', 'Trinkflasche', 'demo-trinkflasche', array(0x3d, 0x6b, 0x9e)),
);
function wc_demo_image($file, $label, $rgb, $font) {
    $size = 800;
    $im = imagecreatetruecolor($size, $size);
    $bg = imagecolorallocate($im, $rgb[0], $rgb[1], $rgb[2]);
    imagefill($im, 0, 0, $bg);
    $light = imagecolorallocatealpha($im, 255, 255, 255, 105);
    imagefilledellipse($im, 650, 150, 380, 380, $light);
    $white = imagecolorallocate($im, 255, 255, 255);
    $sub = imagecolorallocatealpha($im, 255, 255, 255, 55);
    $fs = 58;
    while ($fs > 30) {
        $bbox = imagettfbbox($fs, 0, $font, $label);
        if (($bbox[2] - $bbox[0]) <= 700) { break; }
        $fs -= 2;
    }
    $bbox = imagettfbbox($fs, 0, $font, $label);
    $w = $bbox[2] - $bbox[0];
    $x = (int) round(($size - $w) / 2 - $bbox[0]);
    imagettftext($im, $fs, 0, $x, 400, $white, $font, $label);
    $fs2 = 24;
    $bbox = imagettfbbox($fs2, 0, $font, 'DEMO-PRODUKT');
    $w = $bbox[2] - $bbox[0];
    $x = (int) round(($size - $w) / 2 - $bbox[0]);
    imagettftext($im, $fs2, 0, $x, 560, $sub, $font, 'DEMO-PRODUKT');
    imagejpeg($im, $file, 86);
    imagedestroy($im);
}
foreach ($items as $item) {
    $existing = get_posts(array(
        'post_type'   => 'product',
        'post_status' => 'any',
        'title'       => $item[0],
        'numberposts' => 1,
        'fields'      => 'ids',
    ));
    if (!empty($existing)) {
        continue;
    }
    $product = new WC_Product_Simple();
    $product->set_name($item[0]);
    $product->set_regular_price($item[1]);
    $product->set_description($item[2]);
    $product->set_short_description($item[2]);
    $product->set_status('publish');
    $product->set_catalog_visibility('visible');
    $product->set_stock_status('instock');
    $product->save();
    if (function_exists('imagettftext') && is_file($font)) {
        $img = '/tmp/wc-' . $item[4] . '.jpg';
        wc_demo_image($img, $item[3], $item[5], $font);
        $att = media_handle_sideload(array('name' => basename($img), 'tmp_name' => $img), $product->get_id());
        if (is_wp_error($att)) {
            if (is_file($img)) { @unlink($img); }
        } else {
            $product->set_image_id($att);
            $product->save();
        }
    }
    echo "    Demo-Produkt angelegt: {$item[0]}\n";
}
PHP
    wp_cli eval-file /tmp/wc-demo-products.php
    rm -f /tmp/wc-demo-products.php
}

if [ "$NEED_INSTALL" = "1" ]; then
    [ -n "$ADMIN_PASSWORD" ] || die "Admin-Passwort fehlt."
    log "WordPress installieren (${SITE_TITLE}) ..."
    wp_cli core install --url="$ROOT_URL" --title="$SITE_TITLE" --admin_user="$ADMIN_USER" \
        --admin_password="$ADMIN_PASSWORD" --admin_email="$ADMIN_EMAIL" --skip-email
    log "Standard-Beispielinhalte von WordPress entfernen ..."
    wp_cli eval 'foreach (array(1,2) as $id) { $p = get_post($id); if (!$p) continue; if ($p->post_type === "post" && in_array($p->post_name, array("hello-world","hallo-welt"), true)) wp_delete_post($id, true); if ($p->post_type === "page" && in_array($p->post_name, array("sample-page","beispielseite"), true)) wp_delete_post($id, true); }' >/dev/null 2>&1 || true
    if [ "$LOCALE" != "en_US" ]; then
        wp_cli language core install "$LOCALE" --activate >/dev/null 2>&1 || true
    fi
    wp_cli option update timezone_string "$TIMEZONE" >/dev/null
    wp_cli option update blogdescription "Selbstgehosteter WooCommerce-Shop" >/dev/null
    wp_cli rewrite structure '/%postname%/' --hard >/dev/null
    if ! wp_cli theme install storefront --activate >/dev/null 2>&1; then
        log "Hinweis: Storefront-Theme nicht installierbar – Standard-Theme bleibt aktiv."
    fi
    log "WooCommerce installieren und aktivieren ..."
    wp_cli plugin install woocommerce --activate
    if [ "$LOCALE" != "en_US" ]; then
        wp_cli language plugin install woocommerce "$LOCALE" >/dev/null 2>&1 || true
        wp_cli language theme install storefront "$LOCALE" >/dev/null 2>&1 || true
    fi
    log "WooCommerce-Grundeinstellungen (EUR, DE, Coming-Soon aus, Onboarding übersprungen) ..."
    wp_cli option update woocommerce_default_country "DE" >/dev/null
    wp_cli option update woocommerce_currency "EUR" >/dev/null
    wp_cli option update woocommerce_weight_unit "kg" >/dev/null
    wp_cli option update woocommerce_dimension_unit "cm" >/dev/null
    wp_cli option update woocommerce_coming_soon "no" >/dev/null
    wp_cli option update woocommerce_allow_tracking "no" >/dev/null
    wp_cli option update woocommerce_onboarding_profile '{"skipped":true}' --format=json >/dev/null 2>&1 || true
    wp_cli option update woocommerce_task_list_hidden "yes" >/dev/null 2>&1 || true
    ensure_wc_pages
    if [ "$DEMO_PRODUCTS" = "1" ]; then
        log "Demo-Produkte anlegen ..."
        create_demo_products
    fi
else
    log "WordPress ist bereits installiert."
    if [ "$WC_MODE" = "update" ]; then
        log "Aktualisiere WordPress-Core, Plugins, Themes und Übersetzungen ..."
        wp_cli core update
        wp_cli core update-db
        wp_cli plugin update --all
        if ! theme_update_out=$(wp_cli theme update --all 2>&1); then
            case "$theme_update_out" in
                *"No themes updated"*) : ;;
                *) echo "    Hinweis: Theme-Update meldete Probleme: ${theme_update_out}" >&2 ;;
            esac
        fi
        wp_cli language core update >/dev/null 2>&1 || true
        wp_cli language plugin update --all >/dev/null 2>&1 || true
    fi
    if ! wp_cli plugin is-installed woocommerce >/dev/null 2>&1; then
        log "WooCommerce-Plugin installieren ..."
        wp_cli plugin install woocommerce --activate
    elif ! wp_cli plugin is-active woocommerce >/dev/null 2>&1; then
        wp_cli plugin activate woocommerce
    fi
    current_home=$(wp_cli option get home 2>/dev/null || true)
    current_site=$(wp_cli option get siteurl 2>/dev/null || true)
    if [ "$WC_MODE" = "update" ] && { [ "$current_home" != "$ROOT_URL" ] || [ "$current_site" != "$ROOT_URL" ]; }; then
        log "Site-URL aktualisieren: ${current_home:-?} -> ${ROOT_URL}"
        wp_cli option update home "$ROOT_URL" >/dev/null
        wp_cli option update siteurl "$ROOT_URL" >/dev/null
        wp_cli rewrite flush --hard >/dev/null 2>&1 || true
    fi
    ensure_wc_pages
fi
setup_store_menu
setup_homepage
wp_cli plugin is-active woocommerce >/dev/null 2>&1 || die "WooCommerce-Plugin ist nicht aktiv."

setup_pwa_and_mobile() {
    log "PWA-Bausteine (Manifest, Service Worker, Icons) und Mobile-CSS einrichten ..."
    mkdir -p "$APP_DIR/icons" "$APP_DIR/wp-content/mu-plugins" "$APP_DIR/wp-content/uploads"

    FONT=/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf
    [ -f "$FONT" ] || die "Schriftart $FONT fehlt (Paket fonts-dejavu-core)."
    cat > /tmp/wc-icons.php <<'PHP'
<?php
$dir = $argv[1];
$font = $argv[2];
function wc_icon($path, $size, $font, $maskable) {
    $im = imagecreatetruecolor($size, $size);
    $bg = imagecolorallocate($im, 0x7f, 0x54, 0xb3);
    imagefill($im, 0, 0, $bg);
    $white = imagecolorallocate($im, 255, 255, 255);
    $fs = $maskable ? (int) round($size * 0.42) : (int) round($size * 0.56);
    $bbox = imagettfbbox($fs, 0, $font, 'W');
    $w = $bbox[2] - $bbox[0];
    $h = $bbox[1] - $bbox[7];
    $x = (int) round(($size - $w) / 2 - $bbox[0]);
    $y = (int) round(($size - $h) / 2 - $bbox[7]);
    imagettftext($im, $fs, 0, $x, $y, $white, $font, 'W');
    imagepng($im, $path);
    imagedestroy($im);
}
wc_icon($dir . '/icon-192.png', 192, $font, false);
wc_icon($dir . '/icon-512.png', 512, $font, false);
wc_icon($dir . '/icon-maskable-512.png', 512, $font, true);
wc_icon($dir . '/apple-touch-icon-180.png', 180, $font, false);
PHP
    php /tmp/wc-icons.php "$APP_DIR/icons" "$FONT"
    rm -f /tmp/wc-icons.php
    local f
    for f in icon-192.png icon-512.png icon-maskable-512.png apple-touch-icon-180.png; do
        [ -s "$APP_DIR/icons/$f" ] || die "Icon $f wurde nicht erzeugt."
    done

    cat > /tmp/wc-manifest.php <<'PHP'
<?php
$name = $argv[1];
$manifest = array(
    'name' => $name,
    'short_name' => 'Shop',
    'description' => 'Selbstgehosteter WooCommerce-Shop',
    'start_url' => '/',
    'scope' => '/',
    'display' => 'standalone',
    'orientation' => 'any',
    'theme_color' => '#7f54b3',
    'background_color' => '#ffffff',
    'icons' => array(
        array('src' => '/icons/icon-192.png', 'sizes' => '192x192', 'type' => 'image/png', 'purpose' => 'any'),
        array('src' => '/icons/icon-512.png', 'sizes' => '512x512', 'type' => 'image/png', 'purpose' => 'any'),
        array('src' => '/icons/icon-maskable-512.png', 'sizes' => '512x512', 'type' => 'image/png', 'purpose' => 'maskable'),
    ),
);
file_put_contents('/var/www/wordpress/manifest.webmanifest', json_encode($manifest, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE) . "\n");
PHP
    php /tmp/wc-manifest.php "$SITE_TITLE"
    rm -f /tmp/wc-manifest.php

    cat > "$APP_DIR/sw.js" <<'SWEOF'
/* WooCommerce Proxmox Service Worker – Offline-Fallback, keine dynamischen Daten */
const CACHE = 'wc-proxmox-v1';
const PRECACHE = [
  '/offline.html',
  '/manifest.webmanifest',
  '/icons/icon-192.png',
  '/icons/icon-512.png',
  '/icons/icon-maskable-512.png',
  '/icons/apple-touch-icon-180.png'
];

self.addEventListener('install', function (event) {
  event.waitUntil(
    caches.open(CACHE)
      .then(function (cache) { return cache.addAll(PRECACHE); })
      .then(function () { return self.skipWaiting(); })
  );
});

self.addEventListener('activate', function (event) {
  event.waitUntil(
    caches.keys()
      .then(function (keys) {
        return Promise.all(keys.filter(function (k) { return k !== CACHE; }).map(function (k) { return caches.delete(k); }));
      })
      .then(function () { return self.clients.claim(); })
  );
});

self.addEventListener('fetch', function (event) {
  const req = event.request;
  if (req.method !== 'GET') { return; }
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) { return; }
  if (req.mode === 'navigate') {
    event.respondWith(fetch(req).catch(function () { return caches.match('/offline.html'); }));
    return;
  }
  if (PRECACHE.indexOf(url.pathname) !== -1) {
    event.respondWith(caches.match(req).then(function (hit) { return hit || fetch(req).catch(function () { return caches.match('/offline.html'); }); }));
  }
});
SWEOF

    cat > "$APP_DIR/offline.html" <<'OFFEOF'
<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#7f54b3">
<title>Offline – Shop nicht erreichbar</title>
<style>
*{box-sizing:border-box}
html,body{margin:0;padding:0;min-height:100%;overflow-x:clip;overscroll-behavior-x:none}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;background:#f6f4f9;color:#2b2434;display:flex;align-items:center;justify-content:center;min-height:100vh;padding:24px;padding-bottom:calc(24px + env(safe-area-inset-bottom))}
main{background:#fff;max-width:440px;width:100%;border-radius:16px;box-shadow:0 10px 30px rgba(43,36,52,.12);padding:32px 24px;text-align:center}
img{width:96px;height:96px;border-radius:20px;display:block;margin:0 auto 16px}
h1{font-size:1.35rem;margin:0 0 8px}
p{line-height:1.5;margin:0 0 20px;color:#5a5168}
button{appearance:none;border:0;border-radius:999px;background:#7f54b3;color:#fff;font-size:16px;font-weight:600;padding:12px 22px;min-height:44px;cursor:pointer}
button:focus-visible{outline:3px solid #2b2434;outline-offset:2px}
</style>
</head>
<body>
<main>
  <img src="/icons/icon-192.png" alt="" width="96" height="96">
  <h1>Du bist offline</h1>
  <p>Der Shop ist gerade nicht erreichbar. Sobald wieder eine Internetverbindung besteht, kannst du weiter einkaufen.</p>
  <button type="button" onclick="location.reload()">Erneut versuchen</button>
</main>
<script>window.addEventListener('online', function () { location.reload(); });</script>
</body>
</html>
OFFEOF

    cat > "$APP_DIR/wp-content/mu-plugins/woocommerce-proxmox.php" <<'MUPHP'
<?php
/**
 * Plugin Name: WooCommerce Proxmox (PWA & Mobile)
 * Description: Vom Proxmox-Installer verwaltete PWA- und Mobile-Erweiterung (Manifest, Service Worker, Safe-Area-CSS).
 * Version: 1.0.0
 * Author: HatchetMan111
 */
if (!defined('ABSPATH')) { exit; }

add_action('wp_head', 'wc_proxmox_head', 1);
function wc_proxmox_head() {
    $name = get_bloginfo('name');
    ?>
<link rel="manifest" href="/manifest.webmanifest">
<meta name="theme-color" content="#7f54b3">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="default">
<meta name="apple-mobile-web-app-title" content="<?php echo esc_attr($name); ?>">
<link rel="apple-touch-icon" href="/icons/apple-touch-icon-180.png">
<link rel="icon" type="image/png" href="/icons/icon-192.png">
<style id="wc-proxmox-mobile">
html, body { overflow-x: clip; overscroll-behavior-x: none; }
img { max-width: 100%; height: auto; }
@media (max-width: 768px) {
  input:not([type="checkbox"]):not([type="radio"]):not([type="hidden"]),
  select, textarea,
  .woocommerce form .form-row input.input-text,
  .woocommerce form .form-row textarea,
  .woocommerce form .form-row select {
    font-size: 16px !important;
  }
  .woocommerce a.button, .woocommerce button.button, .woocommerce input.button,
  .woocommerce #respond input#submit, button.menu-toggle, .site-header .menu-toggle,
  .woocommerce nav.woocommerce-pagination a, .woocommerce nav.woocommerce-pagination span,
  .wc-block-cart-item__remove-link, .wc-block-components-button {
    min-height: 40px;
  }
  .wc-block-cart-item__remove-link { min-width: 40px; }
  .woocommerce table.shop_table,
  .woocommerce table.woocommerce-checkout-review-order-table,
  .woocommerce-cart-form {
    display: block;
    max-width: 100%;
    overflow-x: auto;
    overscroll-behavior-x: contain;
    -webkit-overflow-scrolling: touch;
  }
  .woocommerce ul.products {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 14px;
  }
  .woocommerce ul.products::before,
  .woocommerce ul.products::after { display: none; }
  .woocommerce ul.products li.product {
    width: 100% !important;
    float: none !important;
    margin: 0 !important;
    clear: none !important;
  }
  .woocommerce ul.products li.product img { width: 100%; height: auto; }
}
</style>
<?php
}

add_action('init', 'wc_proxmox_homepage_sections');
function wc_proxmox_homepage_sections() {
    // Storefront-Homepage auf eine klare Produktsektion reduzieren (keine parallelen Neu/Beliebt/Angebote-Reihen)
    remove_action('homepage', 'storefront_product_categories', 20);
    remove_action('homepage', 'storefront_recent_products', 30);
    remove_action('homepage', 'storefront_featured_products', 40);
    remove_action('homepage', 'storefront_popular_products', 50);
    remove_action('homepage', 'storefront_on_sale_products', 60);
    remove_action('homepage', 'storefront_woocommerce_brands_homepage_section', 80);
}

add_action('wp_enqueue_scripts', 'wc_proxmox_cleanup_assets', 99);
function wc_proxmox_cleanup_assets() {
    // DSGVO-freundlich: keine externen Google-Fonts-Aufrufe des Storefront-Themes
    wp_dequeue_style('storefront-fonts');
    wp_dequeue_style('source-sans-pro');
}

add_action('init', 'wc_proxmox_disable_emoji');
function wc_proxmox_disable_emoji() {
    // Keine externen s.w.org-Emoji-Aufrufe
    remove_action('wp_head', 'print_emoji_detection_script', 7);
    remove_action('wp_print_styles', 'print_emoji_styles');
    remove_filter('the_content_feed', 'wp_staticize_emoji');
    remove_filter('comment_text_rss', 'wp_staticize_emoji');
    remove_filter('wp_mail', 'wp_staticize_emoji_for_email');
}

add_action('wp_enqueue_scripts', 'wc_proxmox_scripts', 20);
function wc_proxmox_scripts() {
    if (is_admin()) { return; }
    wp_register_script('wc-proxmox-pwa', false, array(), '1.0.0', true);
    wp_enqueue_script('wc-proxmox-pwa');
    $js = "(function(){try{var vp=document.querySelector('meta[name=viewport]');if(vp){vp.setAttribute('content','width=device-width, initial-scale=1, viewport-fit=cover');}}catch(e){}if('serviceWorker' in navigator){window.addEventListener('load',function(){navigator.serviceWorker.register('/sw.js',{scope:'/'}).catch(function(){});});}})();";
    wp_add_inline_script('wc-proxmox-pwa', $js);
}
MUPHP
}

setup_pwa_and_mobile

log "Rechte setzen ..."
chown -R www-data:www-data "$APP_DIR"
find "$APP_DIR" -type d -exec chmod 0755 {} +
find "$APP_DIR" -type f -exec chmod 0644 {} +
chmod 0755 "$APP_DIR/icons"
if [ -f "$APP_DIR/wp-config.php" ]; then
    chown root:www-data "$APP_DIR/wp-config.php"
    chmod 0640 "$APP_DIR/wp-config.php"
fi

log "Services neu starten ..."
systemctl restart "$PHP_FPM_SVC"
systemctl restart nginx
systemctl is-active --quiet mariadb || systemctl restart mariadb

log "Warte auf WooCommerce-Web-UI (${WC_BASE_URL%/}) ..."
HOST_HEADER=$(printf '%s' "$ROOT_URL" | sed -E 's#^https?://##; s#/.*$##')
HOME_OK=0
HOME_CODE=""
for _ in $(seq 1 45); do
    HOME_CODE=$(curl -sS -o /tmp/wc-home.html -w '%{http_code}' --max-time 10 -H "Host: ${HOST_HEADER}" "${WC_BASE_URL%/}/" || true)
    if [ "$HOME_CODE" = "200" ] && grep -qi 'woocommerce' /tmp/wc-home.html; then
        HOME_OK=1
        break
    fi
    sleep 2
done
if [ "$HOME_OK" != "1" ]; then
    echo "--- nginx error.log (letzte 20 Zeilen) ---" >&2
    tail -n 20 /var/log/nginx/error.log 2>/dev/null >&2 || true
    echo "--- PHP-FPM-Log (letzte 15 Zeilen) ---" >&2
    tail -n 15 /var/log/php*-fpm.log 2>/dev/null >&2 || true
    die "WooCommerce-Web-UI antwortet nicht wie erwartet (HTTP ${HOME_CODE:-000}) auf ${WC_BASE_URL%/}/"
fi
LOGIN_CODE=$(curl -sS -o /tmp/wc-login.html -w '%{http_code}' --max-time 10 -H "Host: ${HOST_HEADER}" "${WC_BASE_URL%/}/wp-login.php" || true)
if [ "$LOGIN_CODE" != "200" ] || ! grep -q 'user_login' /tmp/wc-login.html; then
    die "WordPress-Login antwortet nicht wie erwartet (HTTP ${LOGIN_CODE:-000}) auf ${WC_BASE_URL%/}/wp-login.php"
fi
rm -f /tmp/wc-home.html /tmp/wc-login.html
echo "    ✔ Web-UI und Login erreichbar (HTTP 200)"

COMING=$(wp_cli option get woocommerce_coming_soon 2>/dev/null || true)
[ "$COMING" = "no" ] || log "Hinweis: Option woocommerce_coming_soon steht auf '${COMING}'."

WP_VER=$(wp_cli core version 2>/dev/null || true)
WC_VER=$(wp_cli plugin get woocommerce --field=version 2>/dev/null || true)
if [ -n "$WP_VER" ]; then
    sed -i "s/^STORED_WP_VERSION='.*'/STORED_WP_VERSION='${WP_VER}'/" "$ENV_FILE"
fi
if [ -n "$WC_VER" ]; then
    sed -i "s/^STORED_WC_VERSION='.*'/STORED_WC_VERSION='${WC_VER}'/" "$ENV_FILE"
fi
echo "    ✔ WordPress ${WP_VER:-?} / WooCommerce ${WC_VER:-?}"
log "Setup abgeschlossen."
INNEREOF
}

run_inner_setup() {
    local ct_id="$1" mode="${2:-install}"
    header "⚙️  Installiere WooCommerce im Container $ct_id"
    local host_dns=""
    host_dns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
    write_inner_script
    pct push "$ct_id" "$TMP_DIR/setup-inner.sh" /root/setup-inner.sh

    local env_args=(
        WC_MODE="$mode"
        WC_PORT="$PORT"
        WC_BASE_URL="$BASE_URL"
        WC_ROOT_URL="$TARGET_ROOT_URL"
        WC_SITE_TITLE="$SITE_TITLE"
        WC_ADMIN_USER="$ADMIN_USER"
        WC_ADMIN_EMAIL="$ADMIN_EMAIL"
        WC_LOCALE="$LOCALE"
        WC_TIMEZONE="$TIMEZONE"
        WC_HOST_DNS="${host_dns:-1.1.1.1}"
    )
    if [[ "$mode" == "install" ]]; then
        env_args+=(WC_ADMIN_PASSWORD="$ADMIN_PASSWORD" WC_DB_PASSWORD="$DB_PASSWORD_GEN")
    fi
    if $DEMO_PRODUCTS; then
        env_args+=(WC_DEMO_PRODUCTS="1")
    else
        env_args+=(WC_DEMO_PRODUCTS="0")
    fi
    # pipefail, damit ein Inner-Crash nicht durch `tee` maskiert wird.
    pct exec "$ct_id" -- env "${env_args[@]}" bash -c 'set -o pipefail; bash /root/setup-inner.sh 2>&1 | tee /var/log/woocommerce-setup.log'
}

# ── Verifikation ───────────────────────────────────────────────────────────
check_http_marker() {
    # URL MARKER [HOST] – gibt "CODE" zurück, Body wird in $HTTP_BODY abgelegt
    local url="$1" marker="$2" host="${3:-}" resp=""
    HTTP_BODY=""
    local -a curl_args=(-sL --max-time 5 -w $'\n%{http_code}')
    if [[ -n "$host" ]]; then
        curl_args+=(-H "Host: ${host}")
    fi
    resp=$(curl "${curl_args[@]}" "$url" 2>/dev/null || true)
    HTTP_CODE="${resp##*$'\n'}"
    HTTP_BODY="${resp%$'\n'*}"
    [[ -n "$HTTP_CODE" ]] || HTTP_CODE="000"
    if [[ "$HTTP_CODE" == "200" ]] && grep -qiE -- "$marker" <<< "$HTTP_BODY"; then
        return 0
    fi
    return 1
}

verify_installation() {
    local ct_id="$1" svc php_svc tries=0 diag
    header "✅ Verifikation"

    php_svc=$(get_ct_env "$ct_id" STORED_PHP_SVC)
    if [[ -z "$php_svc" ]]; then
        php_svc=$(pct exec "$ct_id" -- sh -c 'for s in php8.3-fpm php8.4-fpm php*-fpm; do systemctl is-active --quiet "$s" 2>/dev/null && { echo "$s"; break; }; done' 2>/dev/null | head -1 || true)
    fi
    [[ -n "$php_svc" ]] || php_svc="php-fpm"
    for svc in nginx "$php_svc" mariadb; do
        tries=0
        while true; do
            if pct exec "$ct_id" -- systemctl is-active --quiet "$svc" 2>/dev/null; then
                ok "Service $svc läuft"
                break
            fi
            tries=$((tries + 1))
            if [[ $tries -ge 30 ]]; then
                diag=$(pct exec "$ct_id" -- sh -c '
                    echo "--- systemctl status (Auszug) ---"
                    systemctl status nginx mariadb php*-fpm --no-pager -l 2>&1 | tail -n 30
                    echo "--- journalctl (letzte 30 Zeilen) ---"
                    journalctl -u nginx -u mariadb -u "php*-fpm" --no-pager 2>/dev/null | tail -n 30
                    echo "--- nginx error.log (letzte 20 Zeilen) ---"
                    tail -n 20 /var/log/nginx/error.log 2>/dev/null || true
                    echo "--- Setup-Log (letzte 20 Zeilen) ---"
                    tail -n 20 /var/log/woocommerce-setup.log 2>/dev/null || true
                ' 2>/dev/null || true)
                die "Service $svc läuft nicht.\n${diag}\n  Service manuell prüfen: pct exec $ct_id -- systemctl status $svc --no-pager"
            fi
            sleep 1
        done
    done

    local ct_ip port_suffix site_url host_header
    ct_ip=$(get_ct_ip "$ct_id")
    if [[ -z "$ct_ip" ]]; then
        die "Container $ct_id hat keine IP – Netzwerk/Bridge prüfen: pct exec $ct_id -- ip a"
    fi
    port_suffix=""
    [[ "$PORT" != "80" ]] && port_suffix=":${PORT}"
    site_url=$(get_ct_env "$ct_id" STORED_ROOT_URL)
    [[ -n "$site_url" ]] || site_url="${BASE_URL}"
    host_header=$(url_host "$site_url")
    if [[ -z "$host_header" ]]; then
        host_header="$(url_host "$BASE_URL")"
    fi
    local home_url="http://${ct_ip}${port_suffix}/"
    local login_url="http://${ct_ip}${port_suffix}/wp-login.php"

    tries=0
    while true; do
        if check_http_marker "$home_url" 'woocommerce' "$host_header"; then
            ok "Shop-Startseite erreichbar: http://${ct_ip}${port_suffix}/ (HTTP 200)"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            diag=$(pct exec "$ct_id" -- sh -c '
                echo "--- Listener auf Port '"$PORT"' ---"
                ss -tlnp 2>/dev/null | grep -E "[:.]'"$PORT"'" || echo "  (KEIN Listener auf Port '"$PORT"')"
                echo "--- nginx -t ---"
                nginx -t 2>&1 || true
                echo "--- nginx error.log (letzte 20 Zeilen) ---"
                tail -n 20 /var/log/nginx/error.log 2>/dev/null || true
                echo "--- journalctl -u nginx -u php*-fpm (letzte 15 Zeilen) ---"
                journalctl -u nginx -u "php*-fpm" --no-pager 2>/dev/null | tail -n 15 || true
            ' 2>/dev/null || true)
            die "Shop-Startseite antwortet nicht mit WooCommerce-Marker (HTTP ${HTTP_CODE:-000}) auf ${home_url}.\n${diag}\n  Inneres Setup-Log: pct exec $ct_id -- tail -n 50 /var/log/woocommerce-setup.log"
        fi
        sleep 1
    done

    tries=0
    while true; do
        if check_http_marker "$login_url" 'user_login' "$host_header"; then
            ok "WordPress-Login erreichbar: ${login_url} (HTTP 200)"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            die "WordPress-Login antwortet nicht wie erwartet (HTTP ${HTTP_CODE:-000}) auf ${login_url}.\n  Inneres Setup-Log: pct exec $ct_id -- tail -n 50 /var/log/woocommerce-setup.log"
        fi
        sleep 1
    done
}

# ── Zusammenfassung ────────────────────────────────────────────────────────
print_summary() {
    local ct_id="$1" ct_ip shown_user shown_pass shown_title shown_url shown_port
    local wp_ver wc_ver base admin_url
    ct_ip=$(get_ct_ip "$ct_id")
    shown_port=$(get_ct_env "$ct_id" STORED_PORT)
    [[ -n "$shown_port" ]] || shown_port="$PORT"
    if [[ -z "$ct_ip" ]]; then
        ct_ip="<IP-ADRESSE>"
    fi
    base=$(url_with_port "$ct_ip" "$shown_port")
    shown_user=$(get_ct_env "$ct_id" STORED_ADMIN_USER);       [[ -n "$shown_user" ]] || shown_user="$ADMIN_USER"
    shown_pass=$(get_ct_env "$ct_id" STORED_ADMIN_PASSWORD);   [[ -n "$shown_pass" ]] || shown_pass="$ADMIN_PASSWORD"
    shown_title=$(get_ct_env "$ct_id" STORED_TITLE);           [[ -n "$shown_title" ]] || shown_title="$SITE_TITLE"
    shown_url=$(get_ct_env "$ct_id" STORED_ROOT_URL);          [[ -n "$shown_url" ]] || shown_url="$base"
    wp_ver=$(get_ct_env "$ct_id" STORED_WP_VERSION)
    wc_ver=$(get_ct_env "$ct_id" STORED_WC_VERSION)
    admin_url="${shown_url%/}/wp-admin/"

    header "🛒  WooCommerce ist bereit!"

    echo ""
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo -e "  ${GREEN}  🛍️  Shop:           ${shown_url}${NC}"
    echo -e "  ${GREEN}  🔐 Admin:          ${admin_url}${NC}"
    echo -e "  ${GREEN}  👤 Admin-Login:    Benutzer: ${shown_user} / Passwort: ${shown_pass}${NC}"
    echo -e "  ${GREEN}  📧 Admin-E-Mail:   ${ADMIN_EMAIL}${NC}"
    echo -e "  ${GREEN}  🏷️  Shop-Titel:     ${shown_title}${NC}"
    echo -e "  ${GREEN}  📦 Version:        WordPress ${wp_ver:-?} · WooCommerce ${wc_ver:-?}${NC}"
    echo -e "  ${GREEN}  🐚 Container:      CT ${ct_id} · pct enter ${ct_id}${NC}"
    if [[ -n "$CT_PASSWORD" ]]; then
        echo -e "  ${GREEN}  🔒 Root-PW CT:     ${CT_PASSWORD}${NC}"
    fi
    echo -e "  ${GREEN}  🔧 Installer:      v${INSTALLER_VERSION}${NC}"
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  ${CYAN}Erste Schritte:${NC}"
    echo "  1. ${shown_url} öffnen (Shop) und ${admin_url} (Admin) mit '${shown_user}' / '${shown_pass}' anmelden."
    echo "  2. Admin-Passwort unter Benutzer → Profil ändern."
    echo "  3. Unter WooCommerce → Einstellungen Zahlungsarten, Versand, Steuern und Shop-Adresse einrichten."
    echo "  4. Demo-Produkte unter Produkte löschen (falls --no-demo-products nicht genutzt wurde)."
    echo "  5. Für Produktion HTTPS/Reverse-Proxy (z. B. Caddy/nginx) und regelmäßige Backups einrichten."
    echo ""
    echo -e "  ${CYAN}Nützliche Befehle (exakt kopierbar):${NC}"
    echo "  Status:    ${ONE_LINER} --status"
    echo "  Update:    ${ONE_LINER} --update"
    echo "  Backup:    ${ONE_LINER} --backup"
    echo "  Logs:      ${ONE_LINER} --logs 100"
    echo "  Deinstall: ${ONE_LINER} --uninstall"
    echo "  Shell:     pct enter ${ct_id}"
    echo ""
    warn "WooCommerce speichert Bestellungen in MariaDB und Uploads unter /var/www/wordpress/wp-content –"
    warn "regelmäßig --backup oder Proxmox-Backup/Snapshot nutzen."
}

# ── Install ────────────────────────────────────────────────────────────────
do_install() {
    CURRENT_STAGE="Vorflug"
    header "🛒 Installiere WooCommerce (LXC)"
    info "Installer-Version: v${INSTALLER_VERSION}"

    if [[ $EUID -ne 0 ]]; then
        die "Bitte als root ausführen (auf dem Proxmox-Host)."
    fi
    if ! command -v pct >/dev/null 2>&1; then
        die "pct nicht gefunden – das Script muss auf einem Proxmox-VE-Host laufen."
    fi

    local existing
    existing=$(find_ct_id_by_hostname || true)
    if [[ -n "$existing" ]]; then
        if $FORCE_RECREATE; then
            if ! $ASSUME_YES; then
                local answer=""
                warn "Container $existing ($CT_HOSTNAME) wird mit ALLEN Daten gelöscht."
                if ! read -r -t 60 -p "Wirklich neu aufsetzen? (ja/NEIN): " answer; then
                    die "Keine Bestätigung erhalten – nichts gelöscht.\n  Erzwingen:  ${ONE_LINER} --force --yes"
                fi
                if [[ "$answer" != "ja" ]]; then
                    die "Abgebrochen – nichts gelöscht."
                fi
            fi
            warn "--force: stoppe und lösche Container $existing."
            pct stop "$existing" || true
            pct destroy "$existing" --purge
        else
            die "Container $existing ($CT_HOSTNAME) existiert bereits.\n  Update:  ${ONE_LINER} --update\n  Neu aufsetzen (löscht Daten!):  ${ONE_LINER} --force"
        fi
    fi
    if [[ -n "$CT_ID" ]]; then
        if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
            die "Die ID $CT_ID ist bereits vergeben.\n  Frei lassen (nächste freie ID) oder eine andere --id wählen."
        fi
    fi

    CURRENT_STAGE="Template"
    header "🧱 Container-Template"
    local arch template="" t_arch tmpl_storage
    arch=$(host_arch)
    if [[ -z "$arch" ]]; then
        die "Host-Architektur $(uname -m) wird nicht unterstützt (amd64/arm64 erwartet)."
    fi
    info "Host-Architektur: $(uname -m) → Template-Suffix '${arch}'"
    tmpl_storage=$(find_template_storage)
    template=$(pveam list "$tmpl_storage" 2>/dev/null | pick_template "$arch")
    if [[ -z "$template" ]]; then
        info "Kein Debian-13-Template (${arch}) auf '${tmpl_storage}' vorhanden – lade es herunter ..."
        pveam update
        template=$(pveam available --section system 2>/dev/null | pick_template "$arch")
        if [[ -z "$template" ]]; then
            die "Kein debian-13-standard-Template für ${arch} gefunden (pveam available leer?).\n  WooCommerce 11.x benötigt PHP >= 8.3 – Debian 13 liefert PHP 8.4."
        fi
        pveam download "$tmpl_storage" "$template"
    fi
    ok "Template: ${tmpl_storage}:${template}"
    t_arch="${template%.tar*}"
    t_arch="${t_arch##*_}"
    if [[ "$t_arch" != "$arch" ]]; then
        die "Template '${template}' passt nicht zur Host-Architektur ($(uname -m) → ${arch}).\n  Bitte ein ${arch}-Template bereitstellen: pveam available --section system | grep ${arch}"
    fi

    CURRENT_STAGE="Storage"
    header "💾 Storage"
    local need_mb=$(( CT_ROOTFS * 1024 ))
    if [[ -z "$CT_STORAGE" ]]; then
        CT_STORAGE=$(detect_storage "$need_mb" || true)
        if [[ -z "$CT_STORAGE" ]]; then
            die "Kein Storage hat genug freien Platz für ${CT_ROOTFS} GB (Thin-Pools zusätzlich mit 25 %/min. 5 GB Reserve).\n  Übersicht: pvesm status   – dann: ${ONE_LINER} --storage NAME  oder --disk verkleinern"
        fi
        info "Automatisch gewählt: ${CT_STORAGE} (Typ $(storage_type "$CT_STORAGE"), frei ~$(format_gb "$(storage_free_mb "$CT_STORAGE")"))"
    fi
    if ! pvesm status 2>/dev/null | awk -v s="$CT_STORAGE" '$1==s {f=1} END {exit f ? 0 : 1}'; then
        die "Storage '$CT_STORAGE' existiert nicht auf diesem Host.\n  Übersicht: pvesm status"
    fi
    local st_type st_free reserve_mb
    st_type=$(storage_type "$CT_STORAGE")
    st_free=$(storage_free_mb "$CT_STORAGE")
    if [[ "$st_free" -gt 0 && "$st_free" -lt "$need_mb" ]]; then
        die "Storage '${CT_STORAGE}' hat nur ~${st_free} MB frei, benötigt werden ${CT_ROOTFS} GB (${need_mb} MB).\n  Anderen Storage wählen (--storage NAME), Platz freiräumen oder --disk verkleinern.\n  Übersicht: pvesm status"
    fi
    if is_thin_type "$st_type"; then
        local st_total
        st_total=$(storage_total_mb "$CT_STORAGE")
        reserve_mb=$(LC_ALL=C awk -v t="$st_total" 'BEGIN { r = t * 0.25; if (r < 5120) r = 5120; printf "%.0f", r }')
        if [[ "$st_free" -gt 0 && $(( st_free - need_mb )) -lt $reserve_mb ]]; then
            warn "Thin-Pool '${CT_STORAGE}' hätte nach ${CT_ROOTFS} GB nur ~$(format_gb $(( st_free - need_mb ))) frei (Reserve ${reserve_mb} MB empfohlen)."
        fi
    fi
    if [[ "$st_type" == "dir" ]]; then
        warn "Storage '${CT_STORAGE}' ist ein dir-Storage (liegt auf dem Dateisystem des Hosts,"
        warn "meist der Host-Root-Platte). Kein Thin-Pool mit Reserve gefunden –"
        warn "bei Bedarf: ${ONE_LINER} --storage local-lvm"
    fi
    ok "Container-Disk: ${CT_STORAGE}, ${CT_ROOTFS} GB (frei: ~${st_free:-?} MB, Typ ${st_type:-?})"

    if [[ -z "$CT_ID" ]]; then
        CT_ID=$(find_free_id)
        info "Nächste freie CT-ID: $CT_ID"
    fi
    if [[ -z "$CT_PASSWORD" ]]; then
        CT_PASSWORD=$(openssl rand -base64 12 2>/dev/null || true)
        if [[ -z "$CT_PASSWORD" ]]; then
            CT_PASSWORD="woocommerce-$(date +%s)"
        fi
    fi
    if [[ -z "$ADMIN_PASSWORD" ]]; then
        ADMIN_PASSWORD=$(gen_admin_pass)
    fi
    DB_PASSWORD_GEN=$(gen_db_pass)

    CURRENT_STAGE="Container-Erstellung"
    header "🚀 Erzeuge Container $CT_ID ($CT_HOSTNAME)"
    local net0="name=eth0,bridge=${CT_BRIDGE},ip=${CT_IP}"
    if [[ -n "$CT_GATEWAY" ]]; then
        net0+=",gateway=${CT_GATEWAY}"
    fi
    net0+=",firewall=0"
    local ssh_keys_args=()
    if [[ -n "$CT_SSHKEY" ]]; then
        if [[ "$CT_SSHKEY" == http://* || "$CT_SSHKEY" == https://* ]]; then
            info "Lade SSH-Public-Key herunter ..."
            curl -fsSL --retry 3 -o "$TMP_DIR/sshkey.pub" "$CT_SSHKEY" || die "SSH-Key-URL nicht ladbar: $CT_SSHKEY"
        elif [[ -f "$CT_SSHKEY" ]]; then
            cp "$CT_SSHKEY" "$TMP_DIR/sshkey.pub"
        else
            die "SSH-Key-Datei nicht gefunden: $CT_SSHKEY"
        fi
        if [[ ! -s "$TMP_DIR/sshkey.pub" ]]; then
            die "SSH-Key-Datei ist leer: $CT_SSHKEY"
        fi
        SSH_KEY_FILE="$TMP_DIR/sshkey.pub"
        ok "SSH-Public-Key wird in den Container installiert (ssh-key-Login als root)"
        ssh_keys_args=(--ssh-public-keys "$SSH_KEY_FILE")
    fi
    pct create "$CT_ID" "${tmpl_storage}:vztmpl/${template}" \
        --hostname "$CT_HOSTNAME" \
        --cores "$CT_CORES" \
        --memory "$CT_MEMORY" \
        --swap "$CT_SWAP" \
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
        --net0 "$net0" \
        --unprivileged 1 \
        --features nesting=1,keyctl=1 \
        --onboot 1 \
        --start 1 \
        --password "$CT_PASSWORD" \
        "${ssh_keys_args[@]}"
    verify_ct_started "$CT_ID"

    CURRENT_STAGE="Netzwerk"
    wait_for_ct_network "$CT_ID"
    verify_ct_dns "$CT_ID"

    local ct_ip
    ct_ip=$(get_ct_ip "$CT_ID")
    [[ -n "$ct_ip" ]] || die "Container $CT_ID hat keine IP – Netzwerk/Bridge prüfen: pct exec $CT_ID -- ip a"
    BASE_URL=$(url_with_port "$ct_ip" "$PORT")
    if [[ -n "$ROOT_URL" ]]; then
        TARGET_ROOT_URL="$ROOT_URL"
    else
        TARGET_ROOT_URL="$BASE_URL"
    fi
    info "Ziel-URL: ${TARGET_ROOT_URL}"

    CURRENT_STAGE="App-Installation"
    run_inner_setup "$CT_ID" install
    CURRENT_STAGE="Verifikation"
    verify_installation "$CT_ID"
    print_summary "$CT_ID"
}

# ── Update ─────────────────────────────────────────────────────────────────
do_update() {
    CURRENT_STAGE="Update"
    header "🔄 Update WordPress / WooCommerce (Daten bleiben erhalten)"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        die "Kein Container mit Hostname '$CT_HOSTNAME' gefunden.\n  Erst installieren:  ${ONE_LINER}\n  Oder per ID:  ${ONE_LINER} --update --id <CT-ID>"
    fi
    CT_ID="$ct_id"

    ensure_ct_running "$ct_id"
    verify_ct_dns "$ct_id"

    if ! $PORT_GIVEN; then
        local stored_port
        stored_port=$(get_ct_env "$ct_id" STORED_PORT)
        if [[ "$stored_port" =~ ^[0-9]+$ ]]; then
            PORT="$stored_port"
        fi
    fi
    # Nicht explizit gesetzte Metadaten aus der bestehenden Installation übernehmen
    local stored_v
    if ! $TITLE_GIVEN; then stored_v=$(get_ct_env "$ct_id" STORED_TITLE); [[ -n "$stored_v" ]] && SITE_TITLE="$stored_v"; fi
    if ! $ADMIN_USER_GIVEN; then stored_v=$(get_ct_env "$ct_id" STORED_ADMIN_USER); [[ -n "$stored_v" ]] && ADMIN_USER="$stored_v"; fi
    if ! $ADMIN_EMAIL_GIVEN; then stored_v=$(get_ct_env "$ct_id" STORED_ADMIN_EMAIL); [[ -n "$stored_v" ]] && ADMIN_EMAIL="$stored_v"; fi
    if ! $LOCALE_GIVEN; then stored_v=$(get_ct_env "$ct_id" STORED_LOCALE); [[ -n "$stored_v" ]] && LOCALE="$stored_v"; fi
    if ! $TIMEZONE_GIVEN; then stored_v=$(get_ct_env "$ct_id" STORED_TIMEZONE); [[ -n "$stored_v" ]] && TIMEZONE="$stored_v"; fi
    if ! $DEMO_GIVEN; then stored_v=$(get_ct_env "$ct_id" STORED_DEMO); [[ "$stored_v" == "0" ]] && DEMO_PRODUCTS=false; fi

    local ct_ip
    ct_ip=$(get_ct_ip "$ct_id")
    [[ -n "$ct_ip" ]] || die "Container $ct_id hat keine IP – Netzwerk/Bridge prüfen: pct exec $ct_id -- ip a"
    BASE_URL=$(url_with_port "$ct_ip" "$PORT")
    if [[ -n "$ROOT_URL" ]]; then
        TARGET_ROOT_URL="$ROOT_URL"
    else
        local stored_root
        stored_root=$(get_ct_env "$ct_id" STORED_ROOT_URL)
        if [[ -n "$stored_root" ]] && ! [[ "$stored_root" =~ ^https?://[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(:[0-9]+)?$ ]]; then
            TARGET_ROOT_URL="$stored_root"
        else
            TARGET_ROOT_URL="$BASE_URL"
        fi
    fi

    run_inner_setup "$ct_id" update
    verify_installation "$ct_id"

    ok "Update abgeschlossen – Daten, Einstellungen und Zugangsdaten blieben erhalten."
    print_summary "$ct_id"
}

# ── Backup ─────────────────────────────────────────────────────────────────
do_backup() {
    CURRENT_STAGE="Backup"
    header "💾 WooCommerce-Backup ziehen"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        die "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
    fi
    CT_ID="$ct_id"
    ensure_ct_running "$ct_id"

    local stamp file
    stamp=$(date +%Y%m%d-%H%M%S)
    file="${BACKUP_FILE:-/root/woocommerce-backup-${stamp}.tar.gz}"
    case "$file" in
        /*) ;;
        *) file="$(pwd)/$file" ;;
    esac

    info "Sichere MariaDB-Datenbank, wp-content, wp-config und Konfiguration im Container ..."
    pct exec "$ct_id" -- bash -c '
        set -Eeuo pipefail
        TMP=$(mktemp -d)
        trap "rm -rf $TMP" EXIT
        mariadb-dump --single-transaction --quick --routines --triggers woocommerce > "$TMP/database.sql"
        tar -czf /root/woocommerce-backup.tar.gz -C "$TMP" database.sql \
            -C /var/www/wordpress wp-content wp-config.php \
            -C /etc/woocommerce install.env
    '
    pct pull "$ct_id" /root/woocommerce-backup.tar.gz "$file"
    pct exec "$ct_id" -- rm -f /root/woocommerce-backup.tar.gz

    if [[ -s "$file" ]]; then
        ok "Backup erstellt: ${file} ($(du -h "$file" | awk '{print $1}'))"
        info "Enthält: database.sql (MariaDB-Dump), wp-content/ (Uploads, Plugins, Themes, mu-plugins), wp-config.php, install.env"
        info "Rücksicherung (Kurzform): DB 'woocommerce' anlegen, database.sql einspielen, wp-content + wp-config.php nach /var/www/wordpress/ kopieren, Rechte www-data, Services neu starten."
    else
        die "Backup-Datei fehlt oder ist leer: $file"
    fi
}

# ── Logs ───────────────────────────────────────────────────────────────────
do_logs() {
    CURRENT_STAGE="Logs"
    header "📜 WooCommerce-Logs (letzte ${LOGS_LINES} Zeilen)"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
        return 0
    fi
    CT_ID="$ct_id"

    local state
    state=$(pct status "$ct_id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" != "running" ]]; then
        warn "Container $ct_id läuft nicht (${state:-unbekannt}) – Logs nicht abrufbar."
        info "Starten: pct start $ct_id"
        return 0
    fi

    pct exec "$ct_id" -- sh -c "
        echo '=== Setup-Log: /var/log/woocommerce-setup.log ==='
        tail -n ${LOGS_LINES} /var/log/woocommerce-setup.log 2>/dev/null || echo '(kein Setup-Log)'
        echo '=== journalctl: nginx / php-fpm / mariadb ==='
        journalctl -u nginx -u mariadb -u 'php*-fpm' --no-pager -n ${LOGS_LINES} 2>/dev/null || true
        echo '=== nginx error.log ==='
        tail -n ${LOGS_LINES} /var/log/nginx/error.log 2>/dev/null || true
        echo '=== nginx access.log ==='
        tail -n ${LOGS_LINES} /var/log/nginx/access.log 2>/dev/null || true
    " || true
}

# ── Uninstall ──────────────────────────────────────────────────────────────
do_uninstall() {
    CURRENT_STAGE="Uninstall"
    header "🗑️  Deinstalliere WooCommerce"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden – nichts zu tun."
        return 0
    fi
    CT_ID="$ct_id"

    warn "Container $ct_id ($CT_HOSTNAME) wird GESTOPPT und GELÖSCHT."
    warn "Dabei gehen alle Shop-Daten, Bestellungen, Uploads und die Konfiguration verloren!"
    if ! $ASSUME_YES; then
        local answer=""
        if ! read -r -t 60 -p "Wirklich löschen? (ja/NEIN): " answer; then
            die "Keine Bestätigung erhalten (nicht-interaktiv?) – nichts gelöscht.\n  Erzwingen:  ${ONE_LINER} --uninstall --yes"
        fi
        if [[ "$answer" != "ja" ]]; then
            die "Abgebrochen – nichts gelöscht."
        fi
    fi
    pct stop "$ct_id" || true
    pct destroy "$ct_id" --purge
    ok "Container $ct_id entfernt."
}

# ── Status ─────────────────────────────────────────────────────────────────
do_status() {
    CURRENT_STAGE="Status"
    header "📊 Status WooCommerce"
    info "Installer-Version: v${INSTALLER_VERSION}"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
        info "Installieren:  ${ONE_LINER}"
        return 0
    fi
    CT_ID="$ct_id"

    pct list 2>/dev/null | awk -v id="$ct_id" '$1==id {print "Container:  " $1 " (" $2 ") – " $NF}'

    local state
    state=$(pct status "$ct_id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" != "running" ]]; then
        warn "Container $ct_id ist nicht gestartet (${state:-unbekannt}) – Service/Version/Web-UI ohne Start nicht prüfbar."
        info "Starten:    pct start $ct_id"
        return 0
    fi

    local php_svc svc
    php_svc=$(get_ct_env "$ct_id" STORED_PHP_SVC)
    if [[ -z "$php_svc" ]]; then
        php_svc=$(pct exec "$ct_id" -- sh -c 'for s in php8.3-fpm php8.4-fpm; do systemctl is-active --quiet "$s" 2>/dev/null && { echo "$s"; break; }; done' 2>/dev/null | head -1 || true)
    fi
    [[ -n "$php_svc" ]] || php_svc="php-fpm"
    for svc in nginx "$php_svc" mariadb; do
        if pct exec "$ct_id" -- systemctl is-active --quiet "$svc" 2>/dev/null; then
            ok "Service:   $svc läuft"
        else
            err "Service:   $svc läuft NICHT"
        fi
    done

    local stored_port ip wp_ver wc_ver stored_url port_suffix host_header
    stored_port=$(get_ct_env "$ct_id" STORED_PORT)
    if $PORT_GIVEN; then :; elif [[ "$stored_port" =~ ^[0-9]+$ ]]; then PORT="$stored_port"; fi
    ip=$(get_ct_ip "$ct_id")
    wp_ver=$(get_ct_env "$ct_id" STORED_WP_VERSION)
    wc_ver=$(get_ct_env "$ct_id" STORED_WC_VERSION)
    stored_url=$(get_ct_env "$ct_id" STORED_ROOT_URL)
    [[ -n "$stored_url" ]] || stored_url=$(url_with_port "${ip:-<IP>}" "$PORT")
    plain_url=$(url_with_port "${ip:-<IP>}" "$PORT")
    host_header=$(url_host "$stored_url")
    echo ""
    info "Shop-URL:  ${stored_url}"
    info "Admin-URL: ${stored_url%/}/wp-admin/"
    info "Version:   WordPress ${wp_ver:-?} · WooCommerce ${wc_ver:-?}"
    if [[ -n "$ip" ]]; then
        if check_http_marker "${plain_url}/" 'woocommerce' "$host_header"; then
            ok "HTTP:      Shop-Startseite erreichbar (HTTP 200)"
        else
            warn "HTTP:      Shop-Startseite antwortet nicht wie erwartet (HTTP ${HTTP_CODE:-000})"
        fi
        if check_http_marker "${plain_url}/wp-login.php" 'user_login' "$host_header"; then
            ok "HTTP:      WordPress-Login erreichbar (HTTP 200)"
        else
            warn "HTTP:      WordPress-Login antwortet nicht wie erwartet (HTTP ${HTTP_CODE:-000})"
        fi
    fi
    local shown_user shown_pass shown_title
    shown_user=$(get_ct_env "$ct_id" STORED_ADMIN_USER)
    shown_pass=$(get_ct_env "$ct_id" STORED_ADMIN_PASSWORD)
    shown_title=$(get_ct_env "$ct_id" STORED_TITLE)
    info "Shop-Titel: ${shown_title:-?}"
    if [[ -n "$shown_user" || -n "$shown_pass" ]]; then
        info "Admin-Login: ${shown_user:-admin} / ${shown_pass:-<gespeichert>}"
    fi
    info "Logs:      ${ONE_LINER} --logs 100"
    info "Update:    ${ONE_LINER} --update"
    info "Backup:    ${ONE_LINER} --backup"
}

# ── Main ───────────────────────────────────────────────────────────────────
parse_args "$@"
TMP_DIR=$(mktemp -d)

if $UNINSTALL; then
    do_uninstall
elif $UPDATE; then
    do_update
elif $STATUS_CHECK; then
    do_status
elif $BACKUP_MODE; then
    do_backup
elif $SHOW_LOGS; then
    do_logs
else
    do_install
fi
