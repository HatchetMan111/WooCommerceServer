#!/usr/bin/env bash
# =============================================================================
#  🧪 WooCommerceServer – Mock-Harness
#  Testet install/woocommerce.sh end-to-end gegen eine gemockte Proxmox-Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#   - pct/pvesh/pveam/pvesm/qm/curl/openssl/uname/sleep als Mocks (Fakebin),
#     echte Binaries via /usr/bin:/bin, env -i gegen Profil-Funktionen
#   - Inner-Script wird statisch geprüft (bash -n + Schlüsselmarker)
#  Usage: bash harness/run.sh   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/woocommerce.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

FAKEBIN="$HERE/bin"
WORK=$(mktemp -d /tmp/woocommerce-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
    if [[ "$KEEP" == "1" ]]; then
        echo "(Behalten: $WORK)"
    else
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

PASS=0
FAIL=0
FAILED_CASES=()
OUT=""

ok_case()   { PASS=$((PASS + 1)); echo "  ✔ $1"; }
fail_case() { FAIL=$((FAIL + 1)); FAILED_CASES+=("$1"); echo "  ✘ $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }

new_state() {
    local name="$1"
    local st="$WORK/$name"
    rm -rf "$st"
    mkdir -p "$st"
    echo "x86_64" > "$st/uname_m"
    echo "$st"
}

run_installer() {
    local state="$1"; shift
    if [[ "${HARNESS_AS_ROOT:-1}" == "1" ]]; then
        unshare -rm env -i \
            PATH="$FAKEBIN:/usr/bin:/bin" \
            HOME=/root TERM=dumb \
            HARNESS_STATE="$state" \
            bash "$SCRIPT" "$@" 2>&1
    else
        env -i \
            PATH="$FAKEBIN:/usr/bin:/bin" \
            HOME=/root TERM=dumb \
            HARNESS_STATE="$state" \
            bash "$SCRIPT" "$@" 2>&1
    fi
}

assert_rc()     { [[ "$1" == "$2" ]] && ok_case "$3" || fail_case "$3" "Exit $1, erwartet $2"; }
assert_out()    { if printf '%s' "$OUT" | /bin/grep -qF -- "$1"; then ok_case "$2"; else fail_case "$2" "Nicht in Ausgabe: '$1' — $(printf '%s' "$OUT" | head -c 300)"; fi; }
assert_not_out(){ if printf '%s' "$OUT" | /bin/grep -qF -- "$1"; then fail_case "$2" "Darf nicht vorkommen: '$1'"; else ok_case "$2"; fi; }
assert_log()    {
    local st="$1" file="$2" pat="$3" label="$4"
    if [[ -f "$st/$file" ]] && /bin/grep -qF -- "$pat" "$st/$file"; then ok_case "$label"
    else fail_case "$label" "Erwartet in $file: '$pat' — $( [[ -f "$st/$file" ]] && head -c 400 "$st/$file" )"; fi
}
assert_no_log() {
    local st="$1" file="$2" pat="$3" label="$4"
    if [[ -f "$st/$file" ]] && /bin/grep -qF -- "$pat" "$st/$file"; then fail_case "$label" "Darf nicht in $file stehen: '$pat'"
    else ok_case "$label"; fi
}
assert_file()   { [[ -f "$1" ]] && ok_case "$2" || fail_case "$2" "Datei fehlt: $1"; }
assert_contains(){ if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then ok_case "$3"; else fail_case "$3" "${1} enthält nicht: $2"; fi; }
assert_not_contains(){ if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail_case "$3" "${1} darf nicht enthalten: $2"; else ok_case "$3"; fi; }

write_stored_env() { # <state> <port> <root> <user> <pass> <title> [demo]
    cat > "$1/install_env" <<ENV
STORED_PORT='$2'
STORED_TITLE='$6'
STORED_ADMIN_USER='$4'
STORED_ADMIN_EMAIL='$4@example.org'
STORED_ADMIN_PASSWORD='$5'
STORED_DB_PASSWORD='storeddbpass123'
STORED_LOCALE='de'
STORED_TIMEZONE='Europe/Vienna'
STORED_ROOT_URL='$3'
STORED_PHP_SVC='php8.4-fpm'
STORED_WP_VERSION='7.2'
STORED_WC_VERSION='11.4.1'
STORED_DEMO='${7:-1}'
ENV
}

echo "━━━ WooCommerce-Installer-Harness ━━━"

# ── 1) Struktur, Syntax, Embedded-Inner ────────────────────────────────────
echo "— Struktur & Syntax"
if bash -n "$SCRIPT" 2>/dev/null; then ok_case "bash -n install/woocommerce.sh"; else fail_case "bash -n install/woocommerce.sh" "Syntaxfehler"; fi
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -S warning "$SCRIPT" >/dev/null 2>&1; then ok_case "shellcheck -S warning sauber"; else fail_case "shellcheck" "$(shellcheck -S warning "$SCRIPT" 2>&1 | head -5)"; fi
else
    ok_case "shellcheck übersprungen (nicht installiert)"
fi

TMP_INNER="$WORK/inner-extract"
mkdir -p "$TMP_INNER"
awk '/<<.INNEREOF./{f=1;next} /^INNEREOF$/{f=0} f' "$SCRIPT" > "$TMP_INNER/setup-inner.sh"
if bash -n "$TMP_INNER/setup-inner.sh" 2>/dev/null; then ok_case "bash -n Inner-Setup-Script (extrahiert)"; else fail_case "bash -n Inner-Setup-Script" "Syntaxfehler"; fi
if /bin/grep -q "cat > \"\$TMP_DIR/setup-inner.sh\" <<'INNEREOF'" "$SCRIPT"; then ok_case "INNEREOF ist quoted (keine Host-Expansion)"; else fail_case "INNEREOF quoting" "Heredoc nicht quoted"; fi
if /bin/grep -qF 'raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_REF}/install/woocommerce.sh' "$SCRIPT"; then ok_case "ONE_LINER zeigt auf Repo-Raw-URL (WooCommerceServer)"; else fail_case "ONE_LINER" "Raw-URL stimmt nicht"; fi
if /bin/grep -qF 'REPO_OWNER="HatchetMan111"' "$SCRIPT" && /bin/grep -qF 'REPO_NAME="WooCommerceServer"' "$SCRIPT" && /bin/grep -qF 'wget --no-cache --no-cookies' "$SCRIPT"; then
    ok_case "Repo-Name + no-cache-One-Liner"
else
    fail_case "Repo-Name/One-Liner" "Repo oder wget-Flags falsch"
fi
if /bin/grep -qF 'mariadb-dump --single-transaction --quick --routines --triggers woocommerce' "$SCRIPT"; then ok_case "Backup nutzt mariadb-dump (konsistent)"; else fail_case "Backup mariadb-dump" "fehlt"; fi

INNER_MISSING=""
for pat in \
    "apt-get update" "apt-get install" "--no-install-recommends" "nginx" "mariadb-server" "mariadb-client" \
    "php-fpm" "php-cli" "php-mysql" "php-gd" "php-curl" "php-xml" "php-mbstring" "php-zip" "php-intl" \
    "fonts-dejavu-core" "version_compare(PHP_VERSION, \"8.3.0\"" \
    "wp-cli/builds/gh-pages/phar/wp-cli.phar" "wp_cli core download" "wp_cli config create" \
    "--dbname=woocommerce" "--dbuser=woo" "CREATE DATABASE IF NOT EXISTS woocommerce" \
    "CREATE USER IF NOT EXISTS 'woo'@'localhost'" "GRANT ALL PRIVILEGES ON woocommerce.*" \
    "FS_METHOD direct" "DISALLOW_FILE_EDIT" \
    "wp_cli core install" "wp_cli plugin install woocommerce --activate" "wp_cli theme install storefront --activate" \
    "woocommerce_coming_soon" "woocommerce_currency" "woocommerce_default_country" "woocommerce_allow_tracking" \
    "woocommerce_onboarding_profile" "ensure_wc_pages" "woocommerce_myaccount_page_id" \
    "WC_Product_Simple" "create_demo_products" "wp_cli core update" "wp_cli plugin update --all" \
    "location ^~ /icons/" "fastcgi_pass unix:__SOCK__" "listen __PORT__ default_server" \
    "location = /sw.js" "location = /manifest.webmanifest" "location = /xmlrpc.php" \
    "upload_max_filesize = 128M" "memory_limit = 512M" "client_max_body_size 128m" \
    "setup_pwa_and_mobile" "manifest.webmanifest" "wc-proxmox-v1" "offline.html" "woocommerce-proxmox.php" \
    "html, body { overflow-x: clip; overscroll-behavior-x: none; }" "font-size: 16px !important" \
    "icon-192.png" "icon-512.png" "icon-maskable-512.png" "apple-touch-icon-180.png" \
    "WP_VER=" "WC_VER=" "Setup abgeschlossen" ; do
    if ! /bin/grep -qF -- "$pat" "$TMP_INNER/setup-inner.sh"; then INNER_MISSING="$INNER_MISSING | $pat"; fi
done
if [[ -z "$INNER_MISSING" ]]; then ok_case "Inner-Script-Struktur (Pakete, WP-CLI, WooCommerce, PWA, Update, Checks)"; else fail_case "Inner-Script-Struktur" "fehlt:$INNER_MISSING"; fi

# PHP-Heredocs im Inner-Script auf Syntax prüfen (falls php verfügbar)
if command -v php >/dev/null 2>&1; then
    PHP_OK=1
    for marker in PHP MUPHP; do
        awk -v m="$marker" '$0 ~ "<<.\x27?"m"\x27?$" {f=1;next} $0==m {f=0} f' "$TMP_INNER/setup-inner.sh" > "$WORK/php-$marker.txt"
        # alle Blöcke einzeln prüfen
        awk -v m="$marker" -v out="$WORK/php-${marker}-" '
            $0 ~ "<<[\"\x27]?"m"[\"\x27]?$" {f=1; n++; next}
            $0==m {f=0; next}
            f { print > (out n ".php") }
        ' "$TMP_INNER/setup-inner.sh"
        for f in "$WORK"/php-${marker}-*.php; do
            [[ -f "$f" ]] || continue
            if ! php -l "$f" >/dev/null 2>&1; then PHP_OK=0; fail_case "PHP-Syntax ($marker: $(basename "$f"))" "$(php -l "$f" 2>&1 | head -2)"; fi
        done
    done
    if [[ "$PHP_OK" == "1" ]]; then ok_case "PHP-Heredocs (Produkte, Seiten, Icons, Manifest, mu-plugin) syntaktisch gültig"; fi
else
    ok_case "PHP-Syntaxprüfung übersprungen (php nicht installiert)"
fi

# ── 2) Help ────────────────────────────────────────────────────────────────
echo "— Help & Argumente"
ST=$(new_state help)
OUT=$(run_installer "$ST" --help 2>&1); RC=$?
assert_rc "$RC" 0 "--help exit 0"
assert_out "WooCommerce – Proxmox-Installer" "--help: Titel"
assert_out "--site-title TITEL" "--help: --site-title dokumentiert"
assert_out "--admin-password PW" "--help: --admin-password dokumentiert"
assert_out "--locale CODE" "--help: --locale dokumentiert"
assert_out "--timezone TZ" "--help: --timezone dokumentiert"
assert_out "--no-demo-products" "--help: --no-demo-products dokumentiert"
assert_out "--url URL" "--help: --url dokumentiert"
assert_out "--backup [DATEI]" "--help: --backup dokumentiert"
assert_out "--logs [N]" "--help: --logs dokumentiert"
assert_out "--non-interactive" "--help: --non-interactive dokumentiert"

# ── 3) Standard-Installation ───────────────────────────────────────────────
echo "— Install-Flow (Default)"
ST=$(new_state install_default)
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Install: exit 0"
assert_out "Nächste freie CT-ID: 150" "Install: freie ID via pvesh (150)"
assert_out "Template: local:debian-13-standard_13.6-1_amd64.tar.zst" "Install: Debian-13-Template gewählt"
assert_out "Automatisch gewählt: local-lvm" "Install: Thin-Pool mit Reserve gewählt"
assert_out "Container-Disk: local-lvm, 6 GB" "Install: Default-Disk 6 GB"
assert_log "$ST" "pct.log" "create 150 local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst" "Install: pct create mit Debian-13-Template"
assert_log "$ST" "pct.log" "--hostname woocommerce" "Install: hostname woocommerce"
assert_log "$ST" "pct.log" "--cores 2" "Install: 2 vCPU (Default)"
assert_log "$ST" "pct.log" "--memory 2048" "Install: 2048 MB RAM (Default)"
assert_log "$ST" "pct.log" "--swap 1024" "Install: 1024 MB Swap (Default)"
assert_log "$ST" "pct.log" "--rootfs local-lvm:6" "Install: 6 GB auf Thin-Pool local-lvm (auto)"
assert_log "$ST" "pct.log" "--unprivileged 1" "Install: unprivilegierter CT"
assert_log "$ST" "pct.log" "--features nesting=1,keyctl=1" "Install: features nesting+keyctl"
assert_log "$ST" "pct.log" "--onboot 1" "Install: onboot 1 (Reboot-sicher)"
assert_log "$ST" "pct.log" "--start 1" "Install: --start 1"
assert_log "$ST" "pct.log" "ip=dhcp,firewall=0" "Install: net0 DHCP + firewall=0"
assert_log "$ST" "pct.log" "push 150" "Install: setup-inner.sh per pct push"
assert_log "$ST" "pct.log" "/root/setup-inner.sh" "Install: Zielpfad setup-inner.sh"
assert_file "$ST/inner-run" "Install: Inner-Setup wurde ausgeführt"
assert_contains "$ST/inner-env.log" "WC_MODE=install" "Install: Inner bekommt MODE=install"
assert_contains "$ST/inner-env.log" "WC_PORT=80" "Install: Inner bekommt PORT=80"
assert_contains "$ST/inner-env.log" "WC_BASE_URL=http://10.0.0.77" "Install: Inner bekommt BASE_URL ohne :80"
assert_contains "$ST/inner-env.log" "WC_ROOT_URL=http://10.0.0.77" "Install: Inner bekommt ROOT_URL ohne --url"
assert_contains "$ST/inner-env.log" "WC_SITE_TITLE=Mein Shop" "Install: Inner bekommt Shop-Titel"
assert_contains "$ST/inner-env.log" "WC_ADMIN_USER=admin" "Install: Inner bekommt Admin-User"
assert_contains "$ST/inner-env.log" "WC_ADMIN_EMAIL=admin@example.com" "Install: Inner bekommt Admin-E-Mail"
assert_contains "$ST/inner-env.log" "WC_LOCALE=de_DE" "Install: Inner bekommt Locale de_DE"
assert_contains "$ST/inner-env.log" "WC_TIMEZONE=Europe/Berlin" "Install: Inner bekommt Zeitzone Europe/Berlin"
assert_contains "$ST/inner-env.log" "WC_ADMIN_PASSWORD=Woo-HarnessRootPas-9A!" "Install: Inner bekommt generiertes Admin-PW"
assert_contains "$ST/inner-env.log" "WC_DB_PASSWORD=deadbeefcafebabe1234567890abcdef" "Install: Inner bekommt DB-PW (hex)"
assert_contains "$ST/inner-env.log" "WC_DEMO_PRODUCTS=1" "Install: Demo-Produkte aktiv"
assert_out "Service nginx läuft" "Install: Verifikation nginx"
assert_out "Service php8.4-fpm läuft" "Install: Verifikation PHP-FPM"
assert_out "Service mariadb läuft" "Install: Verifikation MariaDB"
assert_out "Shop-Startseite erreichbar: http://10.0.0.77/ (HTTP 200)" "Install: Verifikation Shop-Startseite (Host)"
assert_out "WordPress-Login erreichbar: http://10.0.0.77/wp-login.php (HTTP 200)" "Install: Verifikation WordPress-Login (Host)"
assert_out "WooCommerce ist bereit" "Install: Summary-Header"
assert_out "http://10.0.0.77/wp-admin/" "Install: Summary Admin-URL"
assert_out "Benutzer: admin / Passwort: Woo-HarnessRootPas-9A!" "Install: Summary Login-Zugangsdaten"
assert_out "Shop-Titel:     Mein Shop" "Install: Summary Shop-Titel"
assert_out "WordPress 7.2 · WooCommerce 11.4.1" "Install: Summary Versionen"
assert_out "Root-PW CT:     HarnessRootPass1" "Install: Root-PW angezeigt"
assert_out "--status" "Install: Summary Status-Befehl"
assert_out "--update" "Install: Summary Update-Befehl"
assert_out "--backup" "Install: Summary Backup-Befehl"
assert_log "$ST" "curl.log" "http://10.0.0.77/" "Install: Host-HTTP-Check auf CT-IP"
assert_log "$ST" "curl.log" "http://10.0.0.77/wp-login.php" "Install: Host-HTTP-Check Login"

# ── 4) Optionen ────────────────────────────────────────────────────────────
echo "— Optionen"
ST=$(new_state options)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local            dir      active        10000000         9000000         1000000   90.00%
data-lvm         lvmthin  active       180000000        20000000       160000000   11.11%
PV
OUT=$(run_installer "$ST" --id 210 --port 8080 --hostname shop --cores 4 --memory 3072 --swap 512 \
    --disk 12 --storage data-lvm --ip 192.168.178.50/24 --gateway 192.168.178.1 \
    --site-title "Muster Shop" --admin-user chef --admin-password GeheimPass123 \
    --admin-email vorstand@muster.de --locale en_US --timezone Europe/Vienna \
    --url https://shop.example.de --no-demo-products 2>&1); RC=$?
assert_rc "$RC" 0 "Optionen: exit 0"
assert_log "$ST" "pct.log" "create 210" "Optionen: --id 210"
assert_log "$ST" "pct.log" "--rootfs data-lvm:12" "Optionen: --storage data-lvm + --disk 12"
assert_log "$ST" "pct.log" "--hostname shop" "Optionen: --hostname shop"
assert_log "$ST" "pct.log" "--cores 4" "Optionen: --cores 4"
assert_log "$ST" "pct.log" "--memory 3072" "Optionen: --memory 3072"
assert_log "$ST" "pct.log" "--swap 512" "Optionen: --swap 512"
assert_log "$ST" "pct.log" "ip=192.168.178.50/24,gateway=192.168.178.1,firewall=0" "Optionen: statische IP + Gateway"
assert_contains "$ST/inner-env.log" "WC_PORT=8080" "Optionen: Port 8080 an Inner"
assert_contains "$ST/inner-env.log" "WC_BASE_URL=http://192.168.178.50:8080" "Optionen: BASE_URL statische IP:Port"
assert_contains "$ST/inner-env.log" "WC_ROOT_URL=https://shop.example.de" "Optionen: ROOT_URL = --url"
assert_contains "$ST/inner-env.log" "WC_SITE_TITLE=Muster Shop" "Optionen: Shop-Titel mit Leerzeichen"
assert_contains "$ST/inner-env.log" "WC_ADMIN_USER=chef" "Optionen: Admin-User chef"
assert_contains "$ST/inner-env.log" "WC_ADMIN_EMAIL=vorstand@muster.de" "Optionen: Admin-E-Mail"
assert_contains "$ST/inner-env.log" "WC_ADMIN_PASSWORD=GeheimPass123" "Optionen: Admin-Passwort übernommen"
assert_contains "$ST/inner-env.log" "WC_LOCALE=en_US" "Optionen: Locale en_US"
assert_contains "$ST/inner-env.log" "WC_TIMEZONE=Europe/Vienna" "Optionen: Zeitzone Europe/Vienna"
assert_contains "$ST/inner-env.log" "WC_DEMO_PRODUCTS=0" "Optionen: --no-demo-products"
assert_out "https://shop.example.de/wp-admin/" "Optionen: Summary Admin-URL nutzt --url"
assert_out "Benutzer: chef / Passwort: GeheimPass123" "Optionen: Summary-Zugangsdaten"
assert_out "Shop-Titel:     Muster Shop" "Optionen: Summary Shop-Titel"

# Umgebungsvariablen + `bash -c`-$0-Fallback
ST=$(new_state envvars)
OUT=$(unshare -rm env -i PATH="$FAKEBIN:/usr/bin:/bin" HOME=/root TERM=dumb HARNESS_STATE="$ST" \
    WC_CT_ID=222 WC_PORT=8098 WC_SITE_TITLE="Env Shop" WC_ADMIN_PASSWORD=EnvPass123 \
    WC_ADMIN_USER=envadmin WC_LOCALE=en_US \
    bash -c "$(cat "$SCRIPT")" --non-interactive 2>&1); RC=$?
assert_rc "$RC" 0 "Env-Variablen + \$0-Fallback: exit 0"
assert_log "$ST" "pct.log" "create 222" "Env: WC_CT_ID=222"
assert_contains "$ST/inner-env.log" "WC_PORT=8098" "Env: WC_PORT=8098"
assert_contains "$ST/inner-env.log" "WC_ADMIN_PASSWORD=EnvPass123" "Env: WC_ADMIN_PASSWORD"
assert_contains "$ST/inner-env.log" "WC_SITE_TITLE=Env Shop" "Env: WC_SITE_TITLE"
assert_contains "$ST/inner-env.log" "WC_ADMIN_USER=envadmin" "Env: WC_ADMIN_USER"
assert_contains "$ST/inner-env.log" "WC_LOCALE=en_US" "Env: WC_LOCALE"
assert_out "http://10.0.0.77:8098" "Env: Summary-Port 8098"
assert_log "$ST" "curl.log" "http://10.0.0.77:8098/" "Env: HTTP-Check mit Port 8098"

# `bash -c "SCRIPT" -- --status`
ST=$(new_state bashc_status)
printf '150 running woocommerce\n' > "$ST/ct_list"
write_stored_env "$ST" 8090 "http://10.0.0.77:8090" admin StoredPass1 "Stored Shop"
OUT=$(unshare -rm env -i PATH="$FAKEBIN:/usr/bin:/bin" HOME=/root TERM=dumb HARNESS_STATE="$ST" \
    bash -c "$(cat "$SCRIPT")" -- --status 2>&1); RC=$?
assert_rc "$RC" 0 "bash -c -- --status: exit 0"
assert_out "Status WooCommerce" "bash -c -- --status: Status-Modus erkannt"
assert_out "Shop-Startseite erreichbar (HTTP 200)" "bash -c -- --status: HTTP ok"

# ── 5) Validierung / Fehlerpfade ───────────────────────────────────────────
echo "— Validierung"
ST=$(new_state badport);   OUT=$(run_installer "$ST" --port 99999 2>&1); assert_out "Ungültiger Port" "Fehler: Port 99999"
ST=$(new_state badmem);    OUT=$(run_installer "$ST" --memory abc 2>&1); assert_out "Ungültiger RAM-Wert" "Fehler: RAM abc"
ST=$(new_state badcores);  OUT=$(run_installer "$ST" --cores 0 2>&1); assert_out "Ungültige Core-Anzahl" "Fehler: cores 0"
ST=$(new_state baddisk);   OUT=$(run_installer "$ST" --disk 4 2>&1); assert_out "Ungültige Disk-Größe" "Fehler: Disk 4 GB"
ST=$(new_state badhost);   OUT=$(run_installer "$ST" --hostname 'Bad_Host' 2>&1); assert_out "Ungültiger Hostname" "Fehler: Hostname mit Großbuchstaben/_"
ST=$(new_state badid);     OUT=$(run_installer "$ST" --id 99 2>&1); assert_out "Ungültige CT-ID" "Fehler: CT-ID 99"
ST=$(new_state badip);     OUT=$(run_installer "$ST" --ip foo 2>&1); assert_out "Ungültige IP" "Fehler: IP foo"
ST=$(new_state badgw);     OUT=$(run_installer "$ST" --ip 192.168.1.5/24 --gateway nope 2>&1); assert_out "Ungültiges Gateway" "Fehler: Gateway nope"
ST=$(new_state gwonly);    OUT=$(run_installer "$ST" --gateway 192.168.1.1 2>&1); assert_out "--gateway geht nur zusammen" "Fehler: Gateway ohne statische IP"
ST=$(new_state badtitle);  OUT=$(run_installer "$ST" --site-title "O'Brien" 2>&1); assert_out "Ungültiger Shop-Titel" "Fehler: Titel mit Apostroph"
ST=$(new_state baduser);   OUT=$(run_installer "$ST" --admin-user 'bad user' 2>&1); assert_out "Ungültiger Admin-Benutzer" "Fehler: Admin-User mit Leerzeichen"
ST=$(new_state bademail);  OUT=$(run_installer "$ST" --admin-email 'kein-mail' 2>&1); assert_out "Ungültige Admin-E-Mail" "Fehler: Admin-E-Mail ungültig"
ST=$(new_state badpw);     OUT=$(run_installer "$ST" --admin-password 'bad pw!' 2>&1); assert_out "Ungültiges Admin-Passwort" "Fehler: Admin-Passwort mit Leerzeichen"
ST=$(new_state badloc);    OUT=$(run_installer "$ST" --locale german 2>&1); assert_out "Ungültige Locale" "Fehler: Locale german"
ST=$(new_state badtz);     OUT=$(run_installer "$ST" --timezone 'Europe/Berlin;rm' 2>&1); assert_out "Ungültige Zeitzone" "Fehler: Zeitzone mit Sonderzeichen"
ST=$(new_state badurl);    OUT=$(run_installer "$ST" --url 'ftp://foo' 2>&1); assert_out "Ungültige --url" "Fehler: --url mit ftp"
ST=$(new_state missingval); OUT=$(run_installer "$ST" --id 2>&1); assert_out "braucht einen Wert" "Fehler: --id ohne Wert"
ST=$(new_state unkopt);    OUT=$(run_installer "$ST" --gibtsnicht 2>&1); assert_out "Unbekannte Option: --gibtsnicht" "Fehler: unbekannte Option"
ST=$(new_state rootless);  OUT=$(HARNESS_AS_ROOT=0 run_installer "$ST" 2>&1); assert_out "Bitte als root ausführen" "Fehler: Root-Check (ohne unshare)"

# ── 6) Template-/Arch-Filter, Storage-Szenarien ────────────────────────────
echo "— Template & Storage"
ST=$(new_state tmpl_download)
: > "$ST/pveam_list"
printf 'system          debian-13-standard_13.6-1_arm64.tar.zst\nsystem          debian-13-standard_13.6-1_amd64.tar.zst\n' > "$ST/pveam_avail"
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Template-Download (nichts vorinstalliert): exit 0"
assert_log "$ST" "pveam.log" "download local debian-13-standard_13.6-1_amd64.tar.zst" "Template: Debian-13 amd64 geladen"
assert_log "$ST" "pct.log" "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst" "Template: pct create nutzt geladenes Template"

ST=$(new_state tmpl_only12)
: > "$ST/pveam_list"
printf 'system          debian-12-standard_12.12-1_amd64.tar.zst\n' > "$ST/pveam_avail"
OUT=$(run_installer "$ST" 2>&1)
assert_out "Kein debian-13-standard-Template für amd64" "Template: nur Debian 12 → klarer Abbruch (PHP >= 8.3 nötig)"
assert_no_log "$ST" "pct.log" "create " "Template: kein pct create ohne Debian 13"

ST=$(new_state tmpl_noarch)
: > "$ST/pveam_list"
echo 'system          debian-13-standard_13.6-1_arm64.tar.zst' > "$ST/pveam_avail"
OUT=$(run_installer "$ST" 2>&1)
assert_out "Kein debian-13-standard-Template für amd64" "Template: falsche Arch → klarer Abbruch"

ST=$(new_state arch_arm)
echo "aarch64" > "$ST/uname_m"
: > "$ST/pveam_list"
printf 'system          debian-13-standard_13.6-1_amd64.tar.zst\nsystem          debian-13-standard_13.6-1_arm64.tar.zst\n' > "$ST/pveam_avail"
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Template arm64-Host: exit 0"
assert_log "$ST" "pct.log" "debian-13-standard_13.6-1_arm64.tar.zst" "Template: arm64-Host wählt arm64"

ST=$(new_state storage_thin)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local            dir      active        10000000         9000000         1000000   90.00%
zfs-pool         zfspool  active        90000000        10000000        80000000   11.11%
big-lvm          lvmthin  active       180000000        20000000       160000000   11.11%
PV
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Storage thin: exit 0"
assert_log "$ST" "pct.log" "--rootfs big-lvm:6" "Storage: lvmthin schlägt zfspool+dir (Rang + Platz)"

ST=$(new_state storage_thin_bytes)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total            Used            Available        %
local            dir      active        100000000000     90000000000      10000000000   90.00%
local-lvm        lvmthin  active       190000000000     20000000000     170000000000   10.53%
PV
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Storage Bytes-Format (alte PVE): exit 0"
assert_out "Automatisch gewählt: local-lvm" "Storage: Bytes-Header korrekt erkannt"

ST=$(new_state storage_inactive)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local            dir      active        10000000         9000000         1000000   90.00%
backup-lvm       lvmthin  inactive     180000000                0       180000000    0.00%
local-lvm        lvmthin  active       180000000        20000000       160000000   11.11%
PV
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Storage inaktiv: exit 0"
assert_log "$ST" "pct.log" "--rootfs local-lvm:6" "Storage: inaktive Thin-Pool wird übersprungen"

ST=$(new_state storage_proxsmart)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local            dir      active        71126168        59723272         7744144   83.97%
local-lvm        lvmthin  active       165195776       140928516        24267259   85.31%
PV
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "Storage ProxSmartHome-Layout (Thin ohne Reserve): exit 0"
assert_out "Automatisch gewählt: local (Typ dir" "Storage Reserve: wählt local statt Thin-Pool"
assert_out "dir-Storage" "Storage Reserve: Warnung vor dir-Storage"
assert_log "$ST" "pct.log" "--rootfs local:6" "Storage Reserve: rootfs auf local:6"

ST=$(new_state storage_full)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local            dir      active        10000000         9000000         1000000   90.00%
local-lvm        lvmthin  active       165195776       162000000         3195776   98.07%
PV
OUT=$(run_installer "$ST" 2>&1); RC=$?
[[ "$RC" -ne 0 ]] && ok_case "Storage alles voll: Exit != 0" || fail_case "Storage alles voll: Exit != 0" "Exit war 0"
assert_out "Kein Storage hat genug freien Platz" "Storage alles voll: klare Meldung (Reserve-Regel)"
assert_no_log "$ST" "pct.log" "create " "Storage alles voll: kein pct create"

ST=$(new_state storage_explicit_full)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local-lvm        lvmthin  active       165195776       162000000         3195776   98.07%
PV
OUT=$(run_installer "$ST" --storage local-lvm 2>&1); RC=$?
[[ "$RC" -ne 0 ]] && ok_case "Storage explizit zu voll: Exit != 0" || fail_case "Storage explizit zu voll: Exit != 0" "Exit war 0"
assert_out "hat nur ~3121 MB frei" "Storage explizit zu voll: Meldung mit freiem Platz"
assert_out "--disk verkleinern" "Storage explizit zu voll: Handlungsoptionen"

ST=$(new_state storage_explicit_reserve_warn)
cat > "$ST/pvesm_status" <<'PV'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
big              lvmthin  active       104857600        83886080        20971520   80.00%
PV
OUT=$(run_installer "$ST" --storage big 2>&1); RC=$?
assert_rc "$RC" 0 "Storage explizit mit wenig Reserve: exit 0 (Warnung)"
assert_out "Reserve 25600 MB empfohlen" "Storage explizit: Reserve-Warnung"

ST=$(new_state storage_bad)
OUT=$(run_installer "$ST" --storage gibtsnicht 2>&1)
assert_out "Storage 'gibtsnicht' existiert nicht" "Storage: unbekannter Storage abgelehnt"

# ── 7) Existierender Container / --force / belegte ID ──────────────────────
echo "— Existierender CT & --force"
ST=$(new_state existing)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" 2>&1)
assert_out "existiert bereits" "Existierender CT: Abbruch"
assert_out "--update" "Existierender CT: Update-Hinweis"
assert_no_log "$ST" "pct.log" "create 150" "Existierender CT: kein zweites pct create"

ST=$(new_state force_no)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --force </dev/null 2>&1)
assert_out "Keine Bestätigung erhalten" "--force ohne --yes: Rückfrage erzwungen"
assert_no_log "$ST" "pct.log" "destroy 150" "--force ohne --yes: nichts gelöscht"

ST=$(new_state force_yes)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --force --yes 2>&1); RC=$?
assert_rc "$RC" 0 "--force --yes: exit 0"
assert_log "$ST" "pct.log" "stop 150" "--force --yes: CT gestoppt"
assert_log "$ST" "pct.log" "destroy 150 --purge" "--force --yes: CT gelöscht"
assert_log "$ST" "pct.log" "create 150" "--force --yes: neu erstellt"

ST=$(new_state id_used)
printf '150 stopped anderes\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --id 150 2>&1)
assert_out "Die ID 150 ist bereits vergeben" "Belegte --id (CT): klarer Abbruch"
assert_no_log "$ST" "pct.log" "create 150" "Belegte --id (CT): kein create"

ST=$(new_state id_used_vm)
printf '151\n' > "$ST/qm_used"
OUT=$(run_installer "$ST" --id 151 2>&1)
assert_out "Die ID 151 ist bereits vergeben" "Belegte --id (VM): klarer Abbruch"
assert_no_log "$ST" "pct.log" "create 151" "Belegte --id (VM): kein create"

ST=$(new_state sshkey)
printf 'ssh-ed25519 AAAATestKey test@local\n' > "$ST/key.pub"
OUT=$(run_installer "$ST" --sshkey "$ST/key.pub" 2>&1); RC=$?
assert_rc "$RC" 0 "--sshkey: exit 0"
assert_log "$ST" "pct.log" "--ssh-public-keys" "--sshkey: Key an pct create übergeben"

# ── 8) Update ──────────────────────────────────────────────────────────────
echo "— Update-Flow"
ST=$(new_state update)
printf '150 stopped woocommerce\n' > "$ST/ct_list"
write_stored_env "$ST" 8090 "http://10.0.0.77:8090" boss StoredPass1 "Stored Shop" 0
OUT=$(run_installer "$ST" --update --yes 2>&1); RC=$?
assert_rc "$RC" 0 "Update: exit 0"
assert_log "$ST" "pct.log" "start 150" "Update: gestoppten CT gestartet"
assert_file "$ST/inner-run" "Update: Inner-Setup erneut ausgeführt"
assert_contains "$ST/inner-mode" "update" "Update: Modus update an Inner"
assert_contains "$ST/inner-env.log" "WC_PORT=8090" "Update: Port aus install.env übernommen"
assert_contains "$ST/inner-env.log" "WC_ROOT_URL=http://10.0.0.77:8090" "Update: Root-URL (IP) beibehalten"
assert_contains "$ST/inner-env.log" "WC_SITE_TITLE=Stored Shop" "Update: gespeicherter Shop-Titel übernommen"
assert_contains "$ST/inner-env.log" "WC_ADMIN_USER=boss" "Update: gespeicherter Admin-User übernommen"
assert_contains "$ST/inner-env.log" "WC_ADMIN_EMAIL=boss@example.org" "Update: gespeicherte Admin-E-Mail übernommen"
assert_contains "$ST/inner-env.log" "WC_LOCALE=de" "Update: gespeicherte Locale übernommen"
assert_contains "$ST/inner-env.log" "WC_TIMEZONE=Europe/Vienna" "Update: gespeicherte Zeitzone übernommen"
assert_contains "$ST/inner-env.log" "WC_DEMO_PRODUCTS=0" "Update: gespeicherte Demo-Einstellung übernommen"
assert_not_contains "$ST/inner-env.log" "WC_ADMIN_PASSWORD=" "Update: kein Admin-Passwort an Inner (bleibt gespeichert)"
assert_not_contains "$ST/inner-env.log" "WC_DB_PASSWORD=" "Update: kein DB-Passwort an Inner (bleibt gespeichert)"
assert_out "Update abgeschlossen" "Update: Erfolgsmeldung"
assert_out "blieben erhalten" "Update: Daten bleiben erhalten"
assert_out "Benutzer: boss / Passwort: StoredPass1" "Update: Summary zeigt gespeichertes Passwort"
assert_out "Shop-Titel:     Stored Shop" "Update: Summary zeigt gespeicherten Titel"

ST=$(new_state update_dhcp_heal)
printf '150 running woocommerce\n' > "$ST/ct_list"
echo "10.0.0.88" > "$ST/ct_ip"
write_stored_env "$ST" 8090 "http://10.0.0.77:8090" admin StoredPass1 "Mein Shop"
OUT=$(run_installer "$ST" --update 2>&1); RC=$?
assert_rc "$RC" 0 "Update (DHCP-IP-Wechsel): exit 0"
assert_contains "$ST/inner-env.log" "WC_ROOT_URL=http://10.0.0.88:8090" "Update: Root-URL auf neue CT-IP geheilt"
assert_contains "$ST/inner-env.log" "WC_BASE_URL=http://10.0.0.88:8090" "Update: BASE_URL neue CT-IP"

ST=$(new_state update_custom_url)
printf '150 running woocommerce\n' > "$ST/ct_list"
write_stored_env "$ST" 8090 "https://shop.example.de" admin StoredPass1 "Mein Shop"
OUT=$(run_installer "$ST" --update 2>&1); RC=$?
assert_rc "$RC" 0 "Update (Custom-URL): exit 0"
assert_contains "$ST/inner-env.log" "WC_ROOT_URL=https://shop.example.de" "Update: Custom-URL bleibt erhalten"
assert_contains "$ST/inner-env.log" "WC_BASE_URL=http://10.0.0.77:8090" "Update: BASE_URL bleibt lokale CT-URL"
assert_out "https://shop.example.de/wp-admin/" "Update: Summary nutzt Custom-URL"

ST=$(new_state update_none)
OUT=$(run_installer "$ST" --update 2>&1)
assert_out "Kein Container mit Hostname 'woocommerce' gefunden" "Update ohne CT: klare Meldung"
assert_out "Erst installieren:" "Update ohne CT: Installations-Hinweis"

# ── 9) Status ──────────────────────────────────────────────────────────────
echo "— Status"
ST=$(new_state status_run)
printf '150 running woocommerce\n' > "$ST/ct_list"
write_stored_env "$ST" 8090 "http://10.0.0.77:8090" admin StoredPass1 "Test Shop"
OUT=$(run_installer "$ST" --status 2>&1); RC=$?
assert_rc "$RC" 0 "Status: exit 0"
assert_out "Status WooCommerce" "Status: Header"
assert_out "Service:   nginx läuft" "Status: nginx aktiv"
assert_out "Service:   php8.4-fpm läuft" "Status: PHP-FPM aktiv"
assert_out "Service:   mariadb läuft" "Status: MariaDB aktiv"
assert_out "Shop-URL:  http://10.0.0.77:8090" "Status: URL aus install.env"
assert_out "Admin-URL: http://10.0.0.77:8090/wp-admin/" "Status: Admin-URL"
assert_out "Version:   WordPress 7.2 · WooCommerce 11.4.1" "Status: Versionen aus install.env"
assert_out "Shop-Startseite erreichbar (HTTP 200)" "Status: HTTP-Shop grün"
assert_out "WordPress-Login erreichbar (HTTP 200)" "Status: HTTP-Login grün"
assert_out "Admin-Login: admin / StoredPass1" "Status: Admin-Login"
assert_out "Shop-Titel: Test Shop" "Status: Shop-Titel"

ST=$(new_state status_stopped)
printf '150 stopped woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --status 2>&1); RC=$?
assert_rc "$RC" 0 "Status (gestoppt): exit 0"
assert_out "ist nicht gestartet" "Status: gestoppter CT gemeldet"

ST=$(new_state status_none)
OUT=$(run_installer "$ST" --status 2>&1); RC=$?
assert_rc "$RC" 0 "Status (kein CT): exit 0"
assert_out "Kein Container mit Hostname 'woocommerce' gefunden" "Status: kein CT gemeldet"

ST=$(new_state status_fail)
printf '150 running woocommerce\n' > "$ST/ct_list"
echo "nginx" > "$ST/fail_service"
OUT=$(run_installer "$ST" --status 2>&1)
assert_out "Service:   nginx läuft NICHT" "Status: defekter Service gemeldet"

ST=$(new_state status_http_fail)
printf '150 running woocommerce\n' > "$ST/ct_list"
echo "500" > "$ST/host_code"
echo "<html>Fehler</html>" > "$ST/host_body"
OUT=$(run_installer "$ST" --status 2>&1)
assert_out "Shop-Startseite antwortet nicht wie erwartet (HTTP 500)" "Status: HTTP-Fehler gemeldet"

# ── 10) Backup / Logs / Uninstall ──────────────────────────────────────────
echo "— Backup, Logs, Uninstall"
ST=$(new_state backup)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --backup "$ST/backup.tar.gz" 2>&1); RC=$?
assert_rc "$RC" 0 "Backup: exit 0"
assert_file "$ST/backup-run" "Backup: mariadb-dump im CT ausgeführt"
assert_file "$ST/backup.tar.gz" "Backup: Datei auf Host angelegt"
assert_out "Backup erstellt:" "Backup: Erfolgsmeldung"
assert_out "database.sql" "Backup: Inhalt beschrieben"
assert_no_log "$ST" "pct.log" "destroy" "Backup: kein destroy"

ST=$(new_state logs)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --logs 50 2>&1); RC=$?
assert_rc "$RC" 0 "Logs: exit 0"
assert_out "WooCommerce-Logs (letzte 50 Zeilen)" "Logs: Header mit Zeilenzahl"
assert_out "(mock-journal)" "Logs: journalctl-Ausgabe"

ST=$(new_state uninstall_no)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --uninstall </dev/null 2>&1)
assert_out "Keine Bestätigung erhalten" "Uninstall ohne --yes: Rückfrage erzwungen"
assert_no_log "$ST" "pct.log" "destroy 150" "Uninstall ohne --yes: nichts gelöscht"

ST=$(new_state uninstall_yes)
printf '150 running woocommerce\n' > "$ST/ct_list"
OUT=$(run_installer "$ST" --uninstall --yes 2>&1); RC=$?
assert_rc "$RC" 0 "Uninstall --yes: exit 0"
assert_log "$ST" "pct.log" "stop 150" "Uninstall: CT gestoppt"
assert_log "$ST" "pct.log" "destroy 150 --purge" "Uninstall: CT gelöscht"
assert_out "Container 150 entfernt" "Uninstall: Erfolgsmeldung"

# ── 11) Fehler- und Fallback-Pfade ─────────────────────────────────────────
echo "— Fehler- & Fallback-Pfade"
ST=$(new_state dns_fail)
echo "1" > "$ST/dnsfail"
OUT=$(run_installer "$ST" 2>&1); RC=$?
assert_rc "$RC" 0 "DNS-Fallback: Install läuft weiter"
assert_out "DNS-Fallback aktiv" "DNS-Fallback: Meldung"
assert_file "$ST/dnsfix" "DNS-Fallback: Resolver-Hook/Datei geschrieben"

ST=$(new_state svc_fail)
echo "mariadb" > "$ST/fail_service"
OUT=$(run_installer "$ST" 2>&1); RC=$?
[[ "$RC" -ne 0 ]] && ok_case "Service-Fehler: Exit != 0" || fail_case "Service-Fehler: Exit != 0" "Exit war 0"
assert_out "Service mariadb läuft nicht" "Service-Fehler: klare Meldung"
assert_out "Service manuell prüfen" "Service-Fehler: Diagnose-Hinweis"
assert_out "systemctl status" "Service-Fehler: systemctl-Hinweis"

ST=$(new_state http_fail)
echo "500" > "$ST/host_code"
echo "<html>kaputt</html>" > "$ST/host_body"
OUT=$(run_installer "$ST" 2>&1); RC=$?
[[ "$RC" -ne 0 ]] && ok_case "HTTP-Fehler Host-Check: Exit != 0" || fail_case "HTTP-Fehler Host-Check: Exit != 0" "Exit war 0"
assert_out "Shop-Startseite antwortet nicht mit WooCommerce-Marker (HTTP 500)" "HTTP-Fehler: klare Meldung"

ST=$(new_state login_fail)
echo "<html>kaputt</html>" > "$ST/login_body"
OUT=$(run_installer "$ST" 2>&1); RC=$?
[[ "$RC" -ne 0 ]] && ok_case "Login-Fehler Host-Check: Exit != 0" || fail_case "Login-Fehler Host-Check: Exit != 0" "Exit war 0"
assert_out "WordPress-Login antwortet nicht wie erwartet (HTTP 200)" "Login-Fehler: klare Meldung"

ST=$(new_state create_fail)
touch "$ST/create_fail"
OUT=$(run_installer "$ST" 2>&1); RC=$?
[[ "$RC" -ne 0 ]] && ok_case "pct-create-Fehler: Exit != 0" || fail_case "pct-create-Fehler: Exit != 0" "Exit war 0"
assert_out "Installationsfehler – Exit-Code" "Fehlerkette: Exit-Code"
assert_out "Phase     : Container-Erstellung" "Fehlerkette: Phase"
assert_out "CTID      : 150" "Fehlerkette: CTID"
assert_out "Vollständiges Log:" "Fehlerkette: Logdatei-Hinweis"

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [[ $FAIL -eq 0 ]]; then
    echo "✅ Harness: ${PASS} passed, 0 failed"
    exit 0
else
    echo "❌ Harness: ${PASS} passed, ${FAIL} failed"
    printf '  - %s\n' "${FAILED_CASES[@]}"
    exit 1
fi
