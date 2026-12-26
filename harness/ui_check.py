#!/usr/bin/env python3
"""UI-/PWA-Check für WooCommerce (Playwright/Chromium).

Prüft eine laufende WooCommerce-Instanz:
  - Mobile (320–430 px): kein horizontales Scrollen, Inputs >= 16 px, Touch-Ziele >= 40 px,
    html overflow-x: clip + overscroll-behavior-x: none (Frontend via mu-plugin)
  - Desktop (1024/1280/1440/1920 px) für Dashboard-/Shop-Seiten
  - Shop-Flow: Startseite -> Shop -> Produkt -> In den Warenkorb -> Warenkorb -> Kasse -> Login
  - PWA: Manifest, Icons (192/512/maskable), apple-touch-icon, sw.js, Offline-Seite
  - Auf localhost/HTTPS: Service Worker bereit + Offline-Reload zeigt Offline-Seite
  - Screenshots (optional) in $SHOTS_DIR

Usage:
  BASE_URL=http://10.120.1.177 ADMIN_USER=admin ADMIN_PASSWORD=... SHOTS_DIR=/tmp/wc-shots \
    python3 harness/ui_check.py
"""

from __future__ import annotations

import json
import os
import sys
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:8080").rstrip("/")
ADMIN_USER = os.environ.get("ADMIN_USER", "admin")
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "")
SHOTS = os.environ.get("SHOTS_DIR", "")
WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [1024, 1280, 1440, 1920]
HEIGHT = 844

CHECK_JS = r"""
() => {
  const iw = window.innerWidth;
  const de = document.documentElement;
  const body = document.body;
  const rootScrollOverflow = de.scrollWidth > iw + 1 || body.scrollWidth > iw + 1;
  const out = {
    iw,
    scrollWidth: de.scrollWidth,
    bodyScrollWidth: body.scrollWidth,
    scrollX: 0,
    htmlOverflowX: getComputedStyle(de).overflowX,
    htmlOverscrollX: getComputedStyle(de).overscrollBehaviorX,
    smallInputs: [],
    overflowing: [],
    smallTargets: [],
  };
  window.scrollTo(200, 0);
  out.scrollX = window.scrollX;

  const isHidden = (el) => {
    if (!el) return true;
    if (el.closest('.screen-reader-text, .a11y-speak-region, [aria-hidden="true"]')) return true;
    const r = el.getBoundingClientRect();
    if (r.width <= 2 || r.height <= 2) return true;
    const cs = getComputedStyle(el);
    return cs.visibility === "hidden" || cs.display === "none" || parseFloat(cs.opacity) === 0;
  };

  const isClipped = (el) => {
    let p = el.parentElement;
    while (p && p !== document.documentElement && p !== body) {
      const cs = getComputedStyle(p);
      if (cs.display === "none" || cs.visibility === "hidden" || parseFloat(cs.opacity) === 0) return true;
      if (["hidden", "clip"].includes(cs.overflowX)) {
        const pr = p.getBoundingClientRect();
        if (pr.left >= -0.5 && pr.right <= iw + 0.5) return true;
      }
      p = p.parentElement;
    }
    return false;
  };

  for (const el of document.querySelectorAll("input, select, textarea")) {
    if (isHidden(el)) continue;
    if (["checkbox", "radio", "hidden", "submit", "button"].includes((el.type || "").toLowerCase())) continue;
    const fs = parseFloat(getComputedStyle(el).fontSize);
    if (fs < 16) out.smallInputs.push({id: el.id, name: el.name, type: el.type, fontSize: fs});
  }

  const inScroller = (el) => {
    let p = el.parentElement;
    while (p && p !== body) {
      const cs = getComputedStyle(p);
      if (["auto", "scroll"].includes(cs.overflowX) && p.scrollWidth > p.clientWidth + 1) return true;
      p = p.parentElement;
    }
    return false;
  };

  for (const el of document.querySelectorAll("body *")) {
    if (isHidden(el) || isClipped(el)) continue;
    const r = el.getBoundingClientRect();
    const overRight = r.right > iw + 0.5;
    const overLeft = r.left < -0.5 && rootScrollOverflow;
    if (overRight || overLeft) {
      if (!inScroller(el)) {
        out.overflowing.push({
          tag: el.tagName,
          cls: (el.className || "").toString().slice(0, 60),
          text: (el.textContent || "").trim().slice(0, 40),
          left: Math.round(r.left),
          right: Math.round(r.right),
        });
      }
    }
  }

  for (const el of document.querySelectorAll("button, input[type=submit], a.button, .button, .menu-toggle")) {
    if (isHidden(el)) continue;
    if (el.closest('.show-password-input, .wc-block-components-quantity-selector, .quantity, .wp-tooltip__toggle')) continue;
    const r = el.getBoundingClientRect();
    if (r.width < 39.5 || r.height < 39.5) {
      out.smallTargets.push({
        tag: el.tagName,
        cls: (el.className || "").toString().slice(0, 40),
        text: (el.textContent || el.value || "").trim().slice(0, 25),
        w: Math.round(r.width),
        h: Math.round(r.height),
      });
    }
  }
  return out;
}
"""


def screenshot(page, name, width=390, height=HEIGHT, full_page=False):
    if not SHOTS:
        return
    Path(SHOTS).mkdir(parents=True, exist_ok=True)
    page.set_viewport_size({"width": width, "height": height})
    page.wait_for_timeout(250)
    page.screenshot(path=str(Path(SHOTS) / f"{name}-{width}.png"), full_page=full_page)


def goto(page, url):
    page.goto(url, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(750)


def check_page(page, name, widths, errors, report, strict_html=True):
    for width in widths:
        page.set_viewport_size({"width": width, "height": HEIGHT})
        page.wait_for_timeout(150)
        res = page.evaluate(CHECK_JS)
        mobile = width <= 768
        problems = []
        if res["scrollWidth"] > width + 1 or res["bodyScrollWidth"] > width + 1:
            problems.append(
                f"horizontal overflow: doc={res['scrollWidth']} body={res['bodyScrollWidth']} (vw={width})"
            )
        if res["scrollX"] != 0:
            problems.append(f"scrollX={res['scrollX']}")
        if strict_html:
            if res["htmlOverflowX"] != "clip":
                problems.append(f"html overflow-x={res['htmlOverflowX']}")
            if res["htmlOverscrollX"] != "none":
                problems.append(f"overscroll-behavior-x={res['htmlOverscrollX']}")
            if mobile and res["smallInputs"]:
                problems.append(f"inputs <16px: {res['smallInputs'][:4]}")
            if mobile and res["smallTargets"]:
                problems.append(f"touch targets <40px: {res['smallTargets'][:6]}")
        if res["overflowing"]:
            problems.append(f"overflowing: {res['overflowing'][:5]}")
        status = "OK  " if not problems else "FAIL"
        line = f"[{status}] {name} @ {width}px"
        if problems:
            line += " :: " + " | ".join(problems)
            errors.append(f"{name}@{width}: " + " | ".join(problems))
        report.append(line)


def login(page):
    goto(page, BASE + "/wp-login.php")
    page.fill("#user_login", ADMIN_USER)
    page.fill("#user_pass", ADMIN_PASSWORD)
    page.click("#wp-submit")
    page.wait_for_url("**/wp-admin/**", timeout=20000, wait_until="commit")
    page.wait_for_timeout(1800)


def discover_product_url(page):
    goto(page, BASE + "/shop/")
    links = page.locator("ul.products li.product a.woocommerce-LoopProduct-link, ul.products li.product a").all()
    for a in links:
        href = a.get_attribute("href")
        if href and "/product/" in href or (href and href.rstrip("/") != BASE + "/shop"):
            if href and "add-to-cart" not in href:
                return href
    return ""


def add_to_cart(page, product_url):
    if not product_url:
        return False
    goto(page, product_url)
    btn = page.locator(".single_add_to_cart_button:visible, button[name='add-to-cart']:visible, .add_to_cart_button:visible").first
    if btn.count() == 0:
        return False
    try:
        btn.click(timeout=8000)
        page.wait_for_timeout(1200)
        return True
    except Exception:
        return False


def check_pwa(page, context, errors, report):
    # Manifest + Icons per HTTP
    try:
        resp = page.request.get(BASE + "/manifest.webmanifest", timeout=15000)
        if resp.status != 200:
            errors.append(f"manifest.webmanifest: HTTP {resp.status}")
            return
        manifest = resp.json()
        for field in ("name", "short_name", "start_url", "display", "theme_color", "background_color"):
            if not manifest.get(field):
                errors.append(f"manifest: Feld {field} fehlt")
        if manifest.get("display") != "standalone":
            errors.append(f"manifest: display={manifest.get('display')!r} (erwartet standalone)")
        icons = manifest.get("icons") or []
        sizes = {i.get("sizes") for i in icons}
        if "192x192" not in sizes or "512x512" not in sizes:
            errors.append(f"manifest: Icons 192/512 fehlen ({sizes})")
        if not any(i.get("purpose") == "maskable" for i in icons):
            errors.append("manifest: maskable-Icon fehlt")
        for icon in icons:
            src = icon.get("src", "")
            if not src.startswith("/"):
                src = "/" + src
            r = page.request.get(BASE + src, timeout=15000)
            if r.status != 200:
                errors.append(f"Icon {src}: HTTP {r.status}")
                continue
            dims = page.evaluate(
                """(src) => new Promise((resolve) => { const im = new Image(); im.onload = () => resolve([im.naturalWidth, im.naturalHeight]); im.onerror = () => resolve([0,0]); im.src = src; })""",
                src,
            )
            want = [int(x) for x in icon.get("sizes", "0x0").split("x")]
            if dims != want:
                errors.append(f"Icon {src}: naturalSize={dims}, manifest={want}")
            report.append(f"[OK  ] PWA-Icon {src} {dims[0]}x{dims[1]}")
    except Exception as exc:  # noqa: BLE001
        errors.append(f"manifest check failed: {exc}")

    try:
        sw_resp = page.request.get(BASE + "/sw.js", timeout=15000)
        if sw_resp.status != 200:
            errors.append(f"sw.js: HTTP {sw_resp.status}")
        else:
            report.append("[OK  ] sw.js erreichbar (HTTP 200)")
        off_resp = page.request.get(BASE + "/offline.html", timeout=15000)
        if off_resp.status != 200 or "Du bist offline" not in off_resp.text():
            errors.append(f"offline.html: HTTP {off_resp.status} oder Inhalt fehlt")
        else:
            report.append("[OK  ] offline.html erreichbar (HTTP 200)")
    except Exception as exc:  # noqa: BLE001
        errors.append(f"sw/offline check failed: {exc}")

    # HTML-Metadaten
    goto(page, BASE + "/")
    meta = page.evaluate(
        """() => ({
            manifest: !!document.querySelector('link[rel="manifest"][href="/manifest.webmanifest"]'),
            appleIcon: (document.querySelector('link[rel="apple-touch-icon"]') || {}).href || "",
            appleCapable: !!document.querySelector('meta[name="apple-mobile-web-app-capable"]'),
            appleTitle: !!document.querySelector('meta[name="apple-mobile-web-app-title"]'),
            themeColor: !!document.querySelector('meta[name="theme-color"]'),
            viewport: (document.querySelector('meta[name="viewport"]') || {}).content || "",
            secure: window.isSecureContext,
            swSupported: 'serviceWorker' in navigator,
        })"""
    )
    for label, ok in (
        ("manifest-Link", meta["manifest"]),
        ("apple-touch-icon", meta["appleIcon"].endswith("/icons/apple-touch-icon-180.png")),
        ("apple-mobile-web-app-capable", meta["appleCapable"]),
        ("apple-mobile-web-app-title", meta["appleTitle"]),
        ("theme-color", meta["themeColor"]),
        ("viewport-fit=cover", "viewport-fit=cover" in meta["viewport"]),
    ):
        if ok:
            report.append(f"[OK  ] PWA-Meta {label}")
        else:
            errors.append(f"PWA-Meta fehlt: {label}")

    if not (meta["secure"] and meta["swSupported"]):
        report.append("[INFO] PWA: Kein Secure Context (LAN-HTTP) – Service Worker/Install-Prompt erst über HTTPS oder localhost")
        return

    # Service Worker bereit?
    try:
        ready = page.evaluate(
            """async () => {
                if (!('serviceWorker' in navigator)) return false;
                const timeout = new Promise((resolve) => setTimeout(() => resolve(null), 12000));
                const reg = await Promise.race([navigator.serviceWorker.ready, timeout]);
                return !!(reg && reg.active);
            }"""
        )
    except Exception as exc:  # noqa: BLE001
        ready = False
        report.append(f"[INFO] SW-ready Exception: {exc}")

    if not ready:
        errors.append("Service Worker nicht aktiv (navigator.serviceWorker.ready)")
        return
    report.append("[OK  ] Service Worker aktiv")

    try:
        cached = page.evaluate(
            """async () => {
                const keys = await caches.keys();
                for (const k of keys) {
                    const c = await caches.open(k);
                    if (await c.match('/offline.html')) return true;
                }
                return false;
            }"""
        )
        if cached:
            report.append("[OK  ] SW-Cache enthält offline.html")
        else:
            errors.append("SW-Cache enthält offline.html nicht")
    except Exception as exc:  # noqa: BLE001
        errors.append(f"SW-Cache-Prüfung: {exc}")

    # Offline-Test: Reload muss die Offline-Seite zeigen
    try:
        context.set_offline(True)
        page.reload(wait_until="domcontentloaded", timeout=15000)
        page.wait_for_timeout(500)
        text = page.locator("body").inner_text()
        if "Du bist offline" in text:
            report.append("[OK  ] Offline-Reload zeigt Offline-Seite")
            if SHOTS:
                screenshot(page, "offline", 390, HEIGHT, full_page=False)
        else:
            errors.append(f"Offline-Reload zeigt keine Offline-Seite (Text: {text[:100]!r})")
    except Exception as exc:  # noqa: BLE001
        errors.append(f"Offline-Reload fehlgeschlagen: {exc}")
    finally:
        try:
            context.set_offline(False)
        except Exception:
            pass
    try:
        goto(page, BASE + "/")
    except Exception:
        pass


def main() -> int:
    errors: list[str] = []
    report: list[str] = []
    console_errors: list[str] = []

    def attach(pg):
        pg.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)
        pg.on("pageerror", lambda e: console_errors.append(str(e)))

    with sync_playwright() as p:
        browser = p.chromium.launch()

        # ── Desktop ─────────────────────────────────────────────────────────
        ctx = browser.new_context(viewport={"width": 1440, "height": 900})
        page = ctx.new_page()
        attach(page)
        goto(page, BASE + "/")
        home_title = page.title()
        print(f"Desktop Startseite: {home_title!r} ({page.url})")
        if not home_title.strip():
            errors.append("Startseite: leerer Titel")
        screenshot(page, "preview", 1440, 900, full_page=False)
        screenshot(page, "home-desktop", 1440, 900, full_page=True)
        for width in (1024, 1280, 1440, 1920):
            check_page(page, "home-desktop", [width], errors, report, strict_html=True)

        product_url = discover_product_url(page)
        print(f"Produkt-URL: {product_url or '<keine>'}")

        goto(page, BASE + "/shop/")
        check_page(page, "shop-desktop", [1440], errors, report, strict_html=True)
        screenshot(page, "shop-desktop", 1440, 900, full_page=False)

        if product_url:
            goto(page, product_url)
            check_page(page, "product-desktop", [1440], errors, report, strict_html=True)
            screenshot(page, "product-desktop", 1440, 900, full_page=False)
            added = add_to_cart(page, product_url)
            print(f"In den Warenkorb gelegt: {added}")
        goto(page, BASE + "/cart/")
        check_page(page, "cart-desktop", [1440], errors, report, strict_html=True)
        screenshot(page, "cart-desktop", 1440, 900, full_page=False)
        goto(page, BASE + "/checkout/")
        check_page(page, "checkout-desktop", [1440], errors, report, strict_html=True)
        screenshot(page, "checkout-desktop", 1440, 900, full_page=False)
        goto(page, BASE + "/my-account/")
        check_page(page, "my-account-desktop", [1440], errors, report, strict_html=True)

        # PWA-Checks (vor Login, damit SW auf Frontend registriert wird)
        check_pwa(page, ctx, errors, report)

        # Admin-Login + Dashboard (Desktop)
        if ADMIN_PASSWORD:
            login(page)
            print(f"Desktop Login: OK -> {page.url} ({page.title()!r})")
            goto(page, BASE + "/wp-admin/")
            check_page(page, "admin-desktop", [1280, 1440], errors, report, strict_html=False)
            screenshot(page, "admin-desktop", 1440, 900, full_page=False)
            goto(page, BASE + "/wp-admin/edit.php?post_type=product")
            check_page(page, "admin-products-desktop", [1280, 1440], errors, report, strict_html=False)
            screenshot(page, "admin-products-desktop", 1440, 900, full_page=False)
        else:
            print("  (ADMIN_PASSWORD nicht gesetzt – Admin-Seiten werden nicht geprüft)")
        ctx.close()

        # ── Mobile ──────────────────────────────────────────────────────────
        mctx = browser.new_context(
            viewport={"width": 390, "height": HEIGHT},
            is_mobile=True,
            has_touch=True,
            device_scale_factor=3,
        )
        mpage = mctx.new_page()
        attach(mpage)

        goto(mpage, BASE + "/")
        screenshot(mpage, "preview-mobile", 390, HEIGHT, full_page=False)
        screenshot(mpage, "home-mobile", 390, HEIGHT, full_page=True)
        check_page(mpage, "home-mobile", WIDTHS, errors, report, strict_html=True)

        goto(mpage, BASE + "/shop/")
        screenshot(mpage, "shop-mobile", 390, HEIGHT, full_page=True)
        check_page(mpage, "shop-mobile", WIDTHS, errors, report, strict_html=True)

        if product_url:
            goto(mpage, product_url)
            screenshot(mpage, "product-mobile", 390, HEIGHT, full_page=True)
            check_page(mpage, "product-mobile", WIDTHS, errors, report, strict_html=True)
            add_to_cart(mpage, product_url)

        goto(mpage, BASE + "/cart/")
        screenshot(mpage, "cart-mobile", 390, HEIGHT, full_page=True)
        check_page(mpage, "cart-mobile", WIDTHS, errors, report, strict_html=True)

        goto(mpage, BASE + "/checkout/")
        screenshot(mpage, "checkout-mobile", 390, HEIGHT, full_page=True)
        check_page(mpage, "checkout-mobile", WIDTHS, errors, report, strict_html=True)

        goto(mpage, BASE + "/my-account/")
        screenshot(mpage, "my-account-mobile", 390, HEIGHT, full_page=True)
        check_page(mpage, "my-account-mobile", WIDTHS, errors, report, strict_html=True)

        goto(mpage, BASE + "/wp-login.php")
        screenshot(mpage, "login-mobile", 390, HEIGHT, full_page=True)
        check_page(mpage, "wp-login-mobile", WIDTHS, errors, report, strict_html=False)

        if ADMIN_PASSWORD:
            login(mpage)
            goto(mpage, BASE + "/my-account/")
            check_page(mpage, "my-account-loggedin-mobile", WIDTHS, errors, report, strict_html=True)
            goto(mpage, BASE + "/wp-admin/")
            screenshot(mpage, "admin-mobile", 390, HEIGHT, full_page=True)
            check_page(mpage, "admin-mobile", WIDTHS, errors, report, strict_html=False)
        mctx.close()
        browser.close()

    for line in report:
        print(line)
    if console_errors:
        print("Console-/Page-Errors:")
        for e in console_errors[:15]:
            print("  -", e)
        errors.append(f"{len(console_errors)} Console-/Page-Errors")

    print("─" * 60)
    if errors:
        print(f"❌ UI-Check: {len(errors)} Problem(e)")
        for e in errors:
            print("  -", e)
        return 1
    print(f"✅ UI-Check: 0 Probleme bei {', '.join(str(w) for w in WIDTHS)} px mobil + Desktop")
    return 0


if __name__ == "__main__":
    sys.exit(main())
