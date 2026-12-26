# 🛒 WooCommerceServer – WooCommerce-Installer für Proxmox VE

Ein-Klick-Installer für **[WooCommerce](https://woocommerce.com/)** (WordPress + WooCommerce + Storefront-Theme) auf Proxmox VE – im Stil der Proxmox VE Community Scripts, eigenständig, **kein** offizielles Community-Script für WooCommerce vorhanden (`ct/wordpress.sh` installiert nur nacktes WordPress ohne WooCommerce).

Der Installer bringt einen vollständigen Shop in einen unprivilegierten LXC-Container – nginx, PHP 8.4, MariaDB, WordPress, WooCommerce, Admin-Konto, deutsche Seitentitel, Demo-Produkte mit Bildern, PWA-Bausteine und DSGVO-freundliche Frontend-Optimierungen (keine externen Google-Fonts-/Emoji-Aufrufe). Kein Docker, kein Node-Build, keine Cloud-Abhängigkeit.

![Vorschaubild der Web-UI von WooCommerceServer](docs/preview.png)

<details>
<summary>📱 Mobile Vorschau (390×844)</summary>

![Mobile Vorschau der Web-UI von WooCommerceServer](docs/preview-mobile.png)

</details>

## Der Einzeiler

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)"
```

Optionen hängen direkt hinter dem schließenden Anführungszeichen:

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)" -- --id 215 --site-title "Mein Shop" --admin-user admin --admin-password MeinPasswort1 --admin-email shop@example.de
```

**Was das Script tut:** prüft Host/Architektur, wählt Storage mit Reserve-Regel, lädt ein Debian-13-Template, legt einen unprivilegierten LXC an (2 vCPU, 2048 MB RAM, 6 GB Disk, `onboot=1`), installiert nginx + PHP 8.4 + MariaDB, richtet WordPress 7.2 + WooCommerce 11.4.1 + Storefront ein, konfiguriert EUR/DE, legt Admin-Konto, deutsche Seiten und Menü an, erzeugt Demo-Produkte (optional) und PWA-Bausteine, verifiziert Services + HTTP und zeigt URL/Zugangsdaten.

## Funktionen

| Bereich | Funktionen |
|---|---|
| **Shop** | WordPress + WooCommerce (aktuelles Release), Storefront-Theme, deutsche Seitentitel (Shop, Warenkorb, Kasse, Mein Konto), aufgeräumte Startseite („Bestseller“-Grid), eigenes Hauptmenü (Start, Shop, Mein Konto) |
| **Konfiguration** | Locale `de_DE`, Zeitzone `Europe/Berlin`, Währung EUR, Land DE, Coming-Soon-Modus aus, Onboarding übersprungen, Tracking aus, Permalinks `/%postname%/` |
| **Demo-Inhalte** | 4 Demo-Produkte mit generierten Produktbildern (abschaltbar mit `--no-demo-products`), WordPress-Beispielbeitrag/-seite werden entfernt |
| **Betrieb** | nginx (Port 80, `client_max_body_size 128m`), PHP-FPM (Upload 128 MB, `memory_limit 512M`, `max_execution_time 300`), MariaDB mit utf8mb4, WP-CLI, systemd-Enables (nginx, php8.4-fpm, mariadb) |
| **PWA & Mobile** | Web-App-Manifest, Icons 192/512/maskable + Apple-Touch-Icon 180, Service Worker mit Offline-Seite, Mobile-CSS (kein iOS-Auto-Zoom, 16-px-Inputs, 40-px-Touchziele, 2-spaltiges Produktgrid, Safe-Area) |
| **Datenschutz** | Keine Google-Fonts-Aufrufe (Storefront-Fonts entfernt), keine s-w.org-Emoji-Aufrufe, keine externen Requests im Frontend; Standard-Datenschutzerklärung als Draft |
| **Verwaltung** | `--update`, `--status`, `--backup`, `--logs`, `--uninstall`; Zugangsdaten/Konfiguration in `/etc/woocommerce/install.env` (root, 0600) |
| **Robustheit** | Storage-Auto-Wahl (Thin-Pools nur mit 25 %/min. 5 GB Reserve, sonst `dir`/`lvm`), Arch-Filter (amd64/arm64), Debian-13-Pflicht (PHP ≥ 8.3), ID-Kollision gegen `pct` und `qm`, DNS-Fallback, ERR-Trap mit Phase/CTID, Mock-Harness |

## Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Test/Kleinbetrieb (Default) | 2 | 2048 MB | 6 GB |
| Produktivshop mit Uploads/Plugins | 2–4 | 2048–4096 MB | 12–20 GB |

Default: **2 vCPU, 2048 MB RAM, 1024 MB Swap, 6 GB Disk** (Debian 13 + nginx/PHP + MariaDB + WordPress/WooCommerce ≈ 1,5 GB belegt, Rest für Uploads/Backups/Plugins). Port **80** (WordPress-Standard).

## Voraussetzungen

- Proxmox VE 8.x/9.x, Host-Architektur `amd64` oder `arm64`
- Debian-13-Template (`debian-13-standard_*`) – wird bei Bedarf per `pveam download` geladen (**Pflicht**, da WooCommerce 11.x PHP ≥ 8.3 benötigt und Debian 13 PHP 8.4 liefert)
- Internetzugang im Container (wordpress.org, downloads.wordpress.org, wp-cli)
- Root-Shell auf dem Proxmox-Host

## Optionen

| Option | Bedeutung | Default |
|---|---|---|
| `--id ID` | Container-ID | nächste freie ID (`pvesh get /cluster/nextid`, kollisionsgeprüft gegen `pct`/`qm`) |
| `--hostname NAME` | Container-Hostname | `woocommerce` |
| `--storage NAME` | Storage für rootfs | automatisch: Thin-Pool (`lvmthin`/`zfspool`/`btrfs`) nur mit 25 %/min. 5 GB Reserve, sonst `lvm`/`dir` |
| `--disk GB`, `--rootfs GB` | Disk-Größe | `6` (min. 6) |
| `--cores N` | vCPUs | `2` |
| `--memory MB` | RAM | `2048` |
| `--swap MB` | Swap | `1024` |
| `--bridge BR` | Netzwerk-Bridge | `vmbr0` |
| `--ip CIDR` | statische IP statt DHCP, z. B. `192.168.178.50/24` | DHCP |
| `--gateway GW` | Gateway (nur mit `--ip`) | – |
| `--password PW` | Root-Passwort des Containers | generiert |
| `--sshkey PFAD\|URL` | Public-Key-Datei oder URL für SSH-Key-Login als root | – |
| `--port PORT` | Web-Port im Container | `80` |
| `--site-title TITEL` | Shop-/Website-Titel | `Mein Shop` |
| `--admin-user NAME` | WordPress-Admin | `admin` |
| `--admin-password PW` | WordPress-Admin-Passwort (8–128 Zeichen) | generiert |
| `--admin-email MAIL` | WordPress-Admin-E-Mail | `admin@example.com` |
| `--locale CODE` | WordPress-Locale | `de_DE` |
| `--timezone TZ` | Zeitzone | `Europe/Berlin` |
| `--url URL` | öffentliche URL (Reverse-Proxy/HTTPS) | `http://<CT-IP>` |
| `--demo-products` / `--no-demo-products` | Demo-Produkte anlegen | an |
| `--force` | vorhandenen Container mit gleichem Hostname löschen und neu aufsetzen (löscht ALLE Daten!) | – |
| `--yes`, `-y`, `--non-interactive` | Rückfragen überspringen | – |
| `--update` | WordPress-Core, Plugins, Themes, Übersetzungen aktualisieren; Daten/Einstellungen/Zugangsdaten bleiben | – |
| `--status` | Status, URLs, Versionen, Zugangsdaten, HTTP-Checks | – |
| `--backup [DATEI]` | MariaDB-Dump + `wp-content` + `wp-config.php` + `install.env` als tar.gz | `/root/woocommerce-backup-<stamp>.tar.gz` |
| `--logs [N]` | letzte N Zeilen Setup-Log, journalctl, nginx-Logs | `80` |
| `--uninstall` | Container stoppen und löschen (fragt nach, außer `--yes`) | – |
| `--debug` | vollständiges `bash -x`-Trace | – |

**Env-Variablen:** `WC_CT_ID`, `WC_PORT`, `WC_SITE_TITLE`, `WC_ADMIN_USER`, `WC_ADMIN_PASSWORD`, `WC_ADMIN_EMAIL`, `WC_LOCALE`, `WC_TIMEZONE`, `WC_URL`, `WC_DISK`, `WC_CORES`, `WC_MEMORY`, `WC_STORAGE`.

## Was das Script tut

1. **Vorflug:** prüft root/`pct`, existierenden Container (Hostname `woocommerce`), belegte CT-/VM-IDs, Host-Architektur; blockiert bei bestehendem Container ohne `--force`/`--update`.
2. **Template:** sucht ein `debian-13-standard`-Template passend zur Host-Arch (`amd64`/`arm64`) im Template-Storage; lädt es bei Bedarf über `pveam download`. Debian 12 wird bewusst nicht akzeptiert (PHP 8.2 < 8.3).
3. **Storage:** kalkuliert Reserve; Thin-Pools nur, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben, sonst `lvm`/`dir`; bricht vor `pct create` ab, wenn kein Storage passt. Bei `dir` (Host-Root) gibt es eine Warnung.
4. **Container:** `pct create` mit `--unprivileged 1`, `--features nesting=1,keyctl=1`, `--onboot 1`, `--start 1`, DHCP oder statischer IP, generiertem Root-Passwort, optionalem SSH-Key; `onboot` wird explizit gesetzt/verifiziert.
5. **Netzwerk/DNS:** wartet auf IPv4, prüft DNS (3×), bei Defekt Fallback-Nameserver + DHCP-Überschreibschutz.
6. **Basis im CT:** `apt-get` mit Lock-Retry; installiert nginx, MariaDB, PHP-FPM/CLI 8.4 mit gd/curl/xml/mbstring/zip/intl/bcmath, Schriftart DejaVu, Werkzeuge; prüft PHP ≥ 8.3.
7. **WP-CLI & WordPress:** lädt das offizielle WP-CLI-Phar; `wp core download --locale`, `wp-config.php` (DB `woocommerce`, User `woo`, utf8mb4, `FS_METHOD direct`, `DISALLOW_FILE_EDIT`, `WP_DEBUG false`), `wp core install`; entfernt WordPress-Beispielbeitrag/-seite.
8. **WooCommerce:** installiert Storefront-Theme + WooCommerce-Plugin (jeweils aktuellste Version von wordpress.org), aktiviert deutsche Sprachpakete, setzt EUR/DE/Coming-Soon aus/Tracking aus/Onboarding übersprungen, legt fehlende WooCommerce-Seiten an und lokalisiert die Seitentitel (Warenkorb, Kasse, Mein Konto). Erstellt Hauptmenü und statische Startseite mit Storefront-Homepage-Template („Bestseller“-Grid).
9. **Demo-Produkte:** optional 4 Beispielprodukte mit generierten 800×800-JPEG-Bildern (GD, DejaVu) inkl. Medienanlage.
10. **PWA/Mobile:** erzeugt Icons (192/512/maskable/180), Manifest, Service Worker, Offline-Seite; bindet ein MU-Plugin für PWA-Metas, SW-Registrierung, Viewport-fit, Mobile-CSS (16-px-Inputs, 40-px-Touchziele, 2-spaltiges Grid, Safe-Area) und entfernt Google Fonts/Emoji-Externals sowie redundante Storefront-Homepage-Sektionen.
11. **Rechte/Services:** `www-data`-Ownership, `wp-config.php` 640 `root:www-data`, `install.env` 600 root; PHP-FPM/nginx/MariaDB aktivieren und neu starten.
12. **Verifikation:** Services `nginx`, `php8.4-fpm`, `mariadb` aktiv; HTTP 200 auf Shop-Startseite (WooCommerce-Marker) und `/wp-login.php` (Login-Formular); Versionen aus WordPress/WooCommerce in `install.env`; Zusammenfassung mit Shop-URL, Admin-URL, Zugangsdaten, Root-Passwort und Folge-Befehlen.

## Nach dem Paste: Schritt für Schritt

1. Das Script zeigt **Template**, **Storage-Wahl**, **CT-ID/Passwort** und startet die Installation (keine Rückfragen, Defaults aus Optionen/Env).
2. Im Container laufen Paketinstallation, WordPress-/WooCommerce-Einrichtung und PWA-Setup (typisch 4–8 Minuten, im Live-Test 5:50 min).
3. Am Ende erscheint die grüne Zusammenfassung mit **Shop-URL**, **Admin-URL**, **Admin-Benutzer/Passwort**, **Root-Passwort** und **Versionen**.
4. Shop öffnen, Admin-Login testen, Admin-Passwort ändern.
5. Unter **WooCommerce → Einstellungen** Zahlungsarten, Versand, Steuern und Shop-Adresse konfigurieren; SMTP-Plugin für E-Mails einrichten; Demo-Produkte löschen (falls nicht `--no-demo-products`).

## Update / Status / Backup / Logs / Uninstall

Alle Befehle nutzen denselben veröffentlichten One-Liner (CT wird über Hostname `woocommerce` gefunden, alternativ `CTID=<id>` voranstellen):

```bash
# Update (WordPress-Core, Plugins, Themes, Übersetzungen; Daten & Zugangsdaten bleiben)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)" -- --update

# Status (Services, URLs, Versionen, HTTP-Checks, Admin-Login)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)" -- --status

# Backup (MariaDB-Dump + wp-content + wp-config.php + install.env)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)" -- --backup

# Logs (letzte 100 Zeilen: Setup, journalctl, nginx)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)" -- --logs 100

# Deinstall (fragt nach; mit --yes ohne Rückfrage)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/WooCommerceServer/main/install/woocommerce.sh)" -- --uninstall
```

`--update` heilt außerdem eine geänderte DHCP-IP (Site-URL wird auf die neue CT-IP gesetzt), lässt eine per `--url` gesetzte Custom-URL aber unangetastet. Ein gestoppter Container wird vorher gestartet.

## PWA, Mobile & Offline

- **Implementiert:** `/manifest.webmanifest` (Name, Short_Name `Shop`, `start_url=/`, `scope=/`, `display=standalone`, Theme `#7f54b3`, Icons 192/512/maskable), Apple-Touch-Icon 180, `theme-color`, Apple-Metas, `viewport-fit=cover`, `/sw.js`, `/offline.html`, `<link rel="manifest">` im Frontend (MU-Plugin).
- **Service Worker:** cachiert ausschließlich die Offline-Shell (`offline.html`, Manifest, Icons) in `wc-proxmox-v1`; **keine** Auth-/Checkout-/API-Antworten, non-GET wird nie behandelt. Navigationen sind network-first; offline erscheint die Offline-Seite („Du bist offline“) statt einer weißen Seite. Der Shop ist damit **online-only** (kein Offline-Einkauf, keine Fake-Daten) – die App-Shell bleibt erreichbar.
- **PWA-Installierbarkeit/Offline braucht einen Secure Context:** `http://<CT-IP>` im LAN ist keiner → Manifest/Icons funktionieren, iOS-Web-Clip ist möglich, aber Chrome-Install-Prompt und Service Worker sind deaktiviert. Für vollständige PWA/Offline auf dem Handy einen HTTPS-Reverse-Proxy (Caddy/nginx, interne CA oder Tailscale) vor den Shop setzen oder lokal per SSH-Tunnel über `http://localhost:<port>` testen. Das README dokumentiert beide Betriebsarten.
- **Mobile-Fixes (MU-Plugin, update-sicher):** `html, body { overflow-x: clip; overscroll-behavior-x: none; }`, 16-px-Eingabefelder auf ≤768 px (kein iOS-Safari-Auto-Zoom), 40-px-Touchziele für Buttons/Entfernen-Buttons, 2-spaltiges Produktgrid, horizontale Tabellen-Scroller mit `overscroll-behavior-x: contain`, Safe-Area-Padding auf der Offline-Seite.
- **Externe Abhängigkeiten entfernt:** Storefronts Google-Fonts-Styles und WordPress-Emoji-CDN werden per MU-Plugin deaktiviert (DSGVO-freundlich, keine externen Frontend-Requests, kein Hänger in isolierten Netzen).

## Sicherheit & Produktion

- **Vorher** Backup/Snapshot des laufenden Proxmox-Setups bzw. der PVE-Konfiguration ziehen.
- Admin-Passwort nach dem ersten Login ändern (wird einmal in der Zusammenfassung angezeigt; `install.env` 600 root).
- **HTTPS-Reverse-Proxy** für Produktion (Admin-/Checkout-Zugangsdaten nie unverschlüsselt ins Internet); `--url https://shop.example.de` setzt WordPress auf die öffentliche URL; `wp-config.php` nicht öffentlich zugänglich (nginx blockt `/wp-config.php`, `/xmlrpc.php`, PHP in `uploads`, Dotfiles).
- WooCommerce bringt **keine** Zahlungsanbieter-Konfiguration mit: Stripe/PayPal/Mollie/Klarna als Plugin einrichten; PCI-Aufwand klein halten über Hosted Checkout.
- Regelmäßig `--backup` oder Proxmox-Backup/Snapshot nutzen (Datenbank + `wp-content`). WordPress-/Plugin-Updates über `--update` oder kontrolliert im Admin (Dateien sind `www-data`).
- Kein Mailversand eingerichtet: SMTP-Plugin (z. B. WP Mail SMTP/Brevo) konfigurieren, bevor Bestellmails gebraucht werden.
- Demo-Produkte nach dem Test löschen; Standard-Datenschutzerklärung/„Refund and Returns Policy“ sind Drafts und müssen rechtlich geprüft/ergänzt werden.
- WordPress-Admin selbst ist Upstream (nicht angepasst); die strengen Mobile-Checks gelten für Shop-Frontend/Checkout/Login, Admin wird auf Layout-Überläufe und Konsolenfehler geprüft.

## Stolpersteine & LXC-Hinweise

| Thema | Verhalten / Lösung |
|---|---|
| Debian-12-Template | wird abgelehnt: WooCommerce 11.x braucht PHP ≥ 8.3 (Debian 13 = PHP 8.4) |
| Storage voll / Thin-Pool fast voll | Reserve-Regel (25 %, min. 5 GB) wählt `lvm`/`dir` oder bricht vor `pct create` ab; bei `dir` (Host-Root) warnt das Script; `--storage`/`--disk` explizit setzen |
| Port 80 | WordPress-Standard; bereits belegt? `--port` ändern (Site-URL enthält dann den Port) |
| Statische IP / Reverse-Proxy | `--ip 192.168.x.y/24 --gateway …` und/oder `--url https://shop.example.de`; Custom-URL bleibt bei Updates erhalten |
| DHCP-IP-Wechsel | `--update` setzt `home`/`siteurl` auf die neue CT-IP (nur wenn keine Custom-URL gespeichert ist) |
| E-Mail | PHP `mail()` ohne MTA funktioniert nicht zuverlässig → SMTP-Plugin einrichten |
| HTTPS/PWA | Service Worker/Install-Prompt nur über HTTPS oder `localhost`; LAN-HTTP = eingeschränkt (Manifest/Icons ok) |
| Update „No themes updated“ | WordPress-Bundled-Themes melden höhere Version → wird im Update toleriert |
| DB-Meldung bei Erstaktivierung | Beim ersten `woocommerce`-Aktivieren erscheint einmalig `Table 'wp_woocommerce_attribute_taxonomies' doesn't exist` (WooCommerce legt die Tabellen erst im Aktivierungs-Hook an) – harmlos, Plugin wird aktiv und der Shop läuft |
| WP-CLI im `pct exec` | liegt unter `/usr/local/bin`; Host nutzt `wp` nur im Inner-Script mit vollem PATH, Server-Status liest `install.env` |
| Datenbank/Charset | utf8mb4/utf8mb4_unicode_ci; Zeitzone/Sprache in WP und PHP konfiguriert |
| Kein Docker | bewusst natives nginx/PHP/MariaDB im LXC – niedriger Overhead, einfache Backups |

## Entwicklung & Tests

```bash
# Mock-PVE-Harness (237 Cases: Struktur, Args, Storage/Template, Install/Update/Status/Backup/Uninstall, Fehlerpfade)
bash harness/run.sh

# Live-UI-Check (Playwright, Mobile 320–430 px + Desktop 1024–1920 px, PWA-Bausteine)
BASE_URL=http://<CT-IP> ADMIN_USER=admin ADMIN_PASSWORD=<pw> SHOTS_DIR=/tmp/wc-shots python3 harness/ui_check.py

# PWA/Offline-Check über Secure Context (localhost-Proxy mit Host-Header auf CT-IP)
BASE_URL=http://localhost:18080 SHOTS_DIR=/tmp/wc-shots python3 harness/pwa_check.py
```

Der Harness nutzt `unshare -rm` (Root-Mapping), gemockte `pct`/`pvesm`/`pveam`/`pvesh`/`qm`/`curl`/`openssl`/`uname`/`sleep` und prüft u. a. `pvesm`-KiB- und Byte-Formate, inaktive Storages, Arch-Filter, VM-ID-Kollisionen, `--force`, Update-Erhalt, Fehlerkette mit Phase/CTID.

**Live-Test-Nachweis** (26.12.2026, über den **veröffentlichten** GitHub-One-Liner auf ProxSmartHome):

- **Umgebung:** ProxSmartHome (`10.120.1.11`), Proxmox VE 9.1.1; getesteter Installer-Stand: Commit `891ac9a`, `install/woocommerce.sh` SHA-256 `528f80cc…` (lokal, per curl und per `wget` auf dem Host identisch).
- **Frischinstallation** mit `-- --force --yes`: **Exit 0**, 15:30:23–15:36:13 (5:50 min), 705 Log-Zeilen; Template `local:debian-13-standard_13.6-1_amd64.tar.zst`, Storage `local` (dir, 6 GB), CT 100 `woocommerce`, `10.120.1.132:80`, unprivileged, `onboot: 1`.
- **Versionen im Container:** Debian 13 (trixie), PHP 8.4.29, MariaDB 11.8.9, WordPress 7.2, WooCommerce 11.4.1, Storefront 4.6.2, 4 Demo-Produkte mit Bildern, MU-Plugin `woocommerce-proxmox` 1.0.0.
- **Update** mit `-- --update`: **Exit 0**, 15:49:05–15:53:46; „WordPress is up to date at version 7.2“, Daten/Einstellungen/Zugangsdaten erhalten, Services aktiv, HTTP 200.
- **Reboot** (`pct reboot 100`): HTTP 200 auf `/` nach 6 s; nginx/php8.4-fpm/mariadb `active,active,active`; gleiche IP `10.120.1.132`; `onboot: 1`; `/`, `/shop/`, `/wp-login.php`, `/manifest.webmanifest`, `/sw.js`, `/offline.html` jeweils HTTP 200.
- **UI-Check** (`harness/ui_check.py`, Playwright): **78 OK, 0 Probleme** – Mobile 320/360/375/390/414/430 px + Desktop 1024/1280/1440/1920 px, Shop-Flow Startseite → Shop → Produkt → Warenkorb → Kasse → Login, Admin-Überläufe, PWA-Bausteine. Die Vorschaubilder `docs/preview.png` (1440×900) und `docs/preview-mobile.png` (390×844) stammen aus diesem frischen Lauf (anonym, ohne Admin-Leiste).
- **PWA-/Offline-Check** (`harness/pwa_check.py` über `localhost`-Proxy): Secure Context `True`, Service Worker aktiv, Cache `wc-proxmox-v1` enthält `offline.html`, Offline-Reload zeigt „Du bist offline“, Online-Reload liefert wieder den Shop (`Mein Shop – Selbstgehosteter WooCommerce-Shop`). Einzige Konsolenmeldungen sind CORS-Artefakte des localhost-Proxys für Storefront-Fonts; direkt über die CT-IP sind die Fonts same-origin.
- **Backup** mit `-- --backup /root/wc-fresh-backup.tar.gz`: **Exit 0**, 36 MB, enthält `database.sql`, `wp-content/`, `wp-config.php`, `install.env`.
- **Status/Logs** über den veröffentlichten One-Liner: Services aktiv, HTTP-Checks 200, Versionen und Admin-Login werden angezeigt; `--logs 20` liefert nginx-Access-Log.
- **Mock-Harness:** `bash harness/run.sh` → **237 passed, 0 failed** (inkl. `bash -n` und `shellcheck -S warning`).
- Die Zugangsdaten des Testcontainers stehen bewusst nicht im README; sie liegen im CT unter `/etc/woocommerce/install.env` (root, 0600) und werden von `--status` angezeigt.

## Lizenz

MIT (Installer). WordPress, WooCommerce und Storefront stehen unter GPL-Lizenzen der jeweiligen Projekte. Marken- und Produktnamen gehören ihren Inhabern; dieses Projekt ist kein offizielles WooCommerce-/WordPress-/Proxmox-Produkt.
