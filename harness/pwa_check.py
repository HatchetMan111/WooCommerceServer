#!/usr/bin/env python3
"""PWA-/Offline-Check für WooCommerce über einen Secure Context (localhost/HTTPS).

Prüft:
  - Service Worker wird registriert und aktiv (navigator.serviceWorker.ready)
  - Cache enthält offline.html (keine Auth-/API-Daten)
  - Offline-Reload zeigt die Offline-Seite (kein Browserfehler, keine weiße Seite)
  - Online-Reload liefert wieder den Shop

Für LAN-HTTP (http://<CT-IP>) ist kein Secure Context verfügbar → dafür lokalen
localhost-Proxy nutzen (Host-Header auf CT-IP gesetzt), z. B.:
  BASE_URL=http://localhost:18080 SHOTS_DIR=/tmp/wc-shots python3 harness/pwa_check.py
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://localhost:18080").rstrip("/")
SHOTS = os.environ.get("SHOTS_DIR", "")
HEIGHT = 844


def main() -> int:
    errors: list[str] = []
    report: list[str] = []

    with sync_playwright() as p:
        browser = p.chromium.launch()
        ctx = browser.new_context(
            viewport={"width": 390, "height": HEIGHT},
            is_mobile=True,
            has_touch=True,
            device_scale_factor=3,
        )
        page = ctx.new_page()
        console_errors: list[str] = []
        page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)
        page.on("pageerror", lambda e: console_errors.append(str(e)))

        page.goto(BASE + "/", wait_until="domcontentloaded", timeout=30000)
        page.wait_for_timeout(1200)

        secure = page.evaluate("window.isSecureContext")
        report.append(f"[{'OK  ' if secure else 'FAIL'}] Secure Context: {secure}")
        if not secure:
            errors.append("Kein Secure Context – Service Worker/Offline nicht testbar")

        try:
            ready = page.evaluate(
                """async () => {
                    const timeout = new Promise((resolve) => setTimeout(() => resolve(null), 15000));
                    const reg = await Promise.race([navigator.serviceWorker.ready, timeout]);
                    return !!(reg && reg.active);
                }"""
            )
        except Exception as exc:  # noqa: BLE001
            ready = False
            report.append(f"[INFO] SW-ready Exception: {exc}")

        if ready:
            report.append("[OK  ] Service Worker aktiv")
        else:
            errors.append("Service Worker nicht aktiv")

        try:
            info = page.evaluate(
                """async () => {
                    const keys = await caches.keys();
                    let hasOffline = false;
                    let entries = [];
                    for (const k of keys) {
                        const c = await caches.open(k);
                        const reqs = await c.keys();
                        entries = entries.concat(reqs.map((r) => new URL(r.url).pathname));
                        if (await c.match('/offline.html')) hasOffline = true;
                    }
                    return {keys, hasOffline, entries};
                }"""
            )
            if info["hasOffline"]:
                report.append(f"[OK  ] SW-Cache enthält offline.html (Caches: {', '.join(info['keys'])})")
            else:
                errors.append(f"SW-Cache enthält offline.html nicht ({info['entries']})")
        except Exception as exc:  # noqa: BLE001
            errors.append(f"SW-Cache-Prüfung: {exc}")

        # Offline-Reload
        try:
            ctx.set_offline(True)
            page.reload(wait_until="domcontentloaded", timeout=15000)
            page.wait_for_timeout(600)
            text = page.locator("body").inner_text()
            if "Du bist offline" in text:
                report.append("[OK  ] Offline-Reload zeigt Offline-Seite")
                if SHOTS:
                    Path(SHOTS).mkdir(parents=True, exist_ok=True)
                    page.screenshot(path=str(Path(SHOTS) / "offline-mobile-390.png"), full_page=False)
            else:
                errors.append(f"Offline-Reload zeigt keine Offline-Seite (Text: {text[:120]!r})")
        except Exception as exc:  # noqa: BLE001
            errors.append(f"Offline-Reload fehlgeschlagen: {exc}")
        finally:
            try:
                ctx.set_offline(False)
                # Chromium braucht kurz, bis der Netzwerk-Kontext wieder online ist –
                # sonst kann der Reload direkt nach set_offline(False) mit ERR_ABORTED enden.
                page.wait_for_timeout(1500)
            except Exception:
                pass

        # Wieder online
        try:
            try:
                page.reload(wait_until="domcontentloaded", timeout=20000)
            except Exception:
                page.wait_for_timeout(1000)
                page.reload(wait_until="domcontentloaded", timeout=20000)
            page.wait_for_timeout(800)
            title = page.title()
            if title and "Mein Shop" in title:
                report.append(f"[OK  ] Online-Reload: {title!r}")
            else:
                errors.append(f"Online-Reload: unerwarteter Titel {title!r}")
        except Exception as exc:  # noqa: BLE001
            errors.append(f"Online-Reload fehlgeschlagen: {exc}")

        if console_errors:
            report.append(f"[INFO] Console-/Page-Errors: {len(console_errors)}")
            for e in console_errors[:5]:
                report.append(f"       - {e}")

        ctx.close()
        browser.close()

    for line in report:
        print(line)
    if errors:
        print("❌ PWA-Check: Fehler")
        for e in errors:
            print("  -", e)
        return 1
    print("✅ PWA-Check: Service Worker, Cache und Offline-Fallback OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
