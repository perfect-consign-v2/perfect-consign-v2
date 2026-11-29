---
title: Public origin, proxies, TLS, and page script policy
category: Platform notes
hesk: published 2026-11-29
as_of: 2026-11-28
---

# Public origin, proxies, TLS, and page script policy

## As of

2026-11-28 — A failed demo deploy puts the site back on the commit that was live before it and says so. The site never serves dotfiles, and deploy refuses to run when the GitHub deploy key could be read by others or served by the web server. 2026-11-27 — When deploy recreates the demo database, it reloads the mall and shop demo books and their owner sign-ins itself, so no one has to remember to run `seed-demo`. 2026-11-26 — A forward migration that must change a guard function calls `platform.replace_guarded_function(name, new body, reason)`. The event triggers stay on. 2026-11-25 — Migrations `090` through `111` are folded into `sql/000_platform.sql` and `sql/001_tenant.sql`, which are now the only installers. The demo database is rebuilt from them. `sql/PRODUCTION_BASELINE`, added on go-live day, ends folding: after it, every change is a forward file and no database is reinstalled. 2026-11-20 — Platform migrate includes `sql/107_admin_mfa.sql` and `sql/108_admin_mfa_switch.sql`. Tenant activity lists are indexed by `sql/108_audit_events_listed.sql`. Report sheets are `sql/109_report_sheets.sql`. `STALL_ADMIN_MFA_KEY` seals the platform-admin authenticator. A signed-in admin can turn that requirement on or off; off leaves the phone setup in place. Probe bans live in `sql/105_probe_ban.sql`. `/admin` is an empty 404. Platform admin is `STALL_ADMIN_PATH`. `robots.txt` disallows every path and does not name that prefix. 2026-11-19 — Demo CLI `php` is 8.5. phpenv with no version selected reports `php: command not found` and lists 8.3, 8.4, and 8.5. Deploy writes `~/.phpenv/version` as `8.5` when that version is installed, and the checkout `.php-version` is `8.5`. 2026-11-17 — Tenant installers include `097_catalog_active.sql` (a brand, color, category, size, condition, or department can be marked inactive) and `098_booth_active.sql` (a booth can be marked inactive). 2026-11-16 — `production` and `prod` hide exception text even when `APP_DEBUG=true`. Schema installers also include `093_backup_readonly.sql`, `094_wipe_keeps_reset_history.sql`, `095_vendor_portal.sql` (vendor portal and vendor inventory switches), and `096_vendor_weekly_mail.sql` (weekly vendor letter, off until Building turns it on). 2026-11-13 — DocumentRoot must be `public/`; repo-root `.htaccess` denies `.env`, `.github/`, `composer.phar` / `*.phar`, and app paths; `public/.htaccess` skips HTTPS redirect when `X-Forwarded-Proto` is already `https` only when the proxy (or `mod_remoteip`) strips client-spoofed headers — PHP still ignores forwarded proto unless `REMOTE_ADDR` is in `STALL_TRUSTED_PROXIES`; schema installers are `000_platform.sql`, `001_tenant.sql`, and later files listed in `SchemaCatalog::TENANT` including `092_item_buy_expired.sql` (a store purchase buys only an already-expired consigned piece; the typed amount stays the cost) and `091_item_duplicate_sqlstate.sql` (duplicate tag, barcode, and certificate refusals use SQLSTATE `P1001` / `P1002` / `P1003`; stamped bytes immutable; disposable demo may `STALL_ALLOW_PLATFORM_REINSTALL` then wipe+reprovision — deploy recovers `MigrationFileChanged`; seed-demo skips migrate until after wipe); nightly backups refuse a web-reachable `STALL_BACKUP_DIR`. Line coverage floor is 100%.

## In one sentence

Password-reset and magic links always use the configured public site origin; Secure cookies and HSTS only turn on when TLS is actually trusted; browsers only run same-origin scripts and styles shipped under `/assets/`.

## When it happens

You deploy PC2 behind HTTPS, a reverse proxy, or `php -S` for a local demo; or you debug a reset link that points at the wrong host.

## What the books / screens do

- Apache DocumentRoot is `public/`. Do not serve the repository root. If the vhost is wrong, repo-root `.htaccess` also denies `.github/` and `composer.phar` / `*.phar`.
- `public/.htaccess` refuses any path part that starts with a dot (`.env`, `.git`, `.htaccess`), except `/.well-known/` for certificate checks. After each deploy, the health check asks for `/.htaccess`, `/.git/HEAD`, and `/public/robots.txt`; any of them answering 2xx fails the deploy (the last one answering means the vhost serves the checkout root).
- `bin/deploy-demo.sh` notes the live commit before it resets the checkout. If any later step fails (composer, routes, migrate, the demo reload, the owner and admin plants, or the health check), or the run is killed, it resets back to that commit, reinstalls its packages and routes, migrates it again when the failed run had reached migrate, checks the site, and exits with an error that says `rolled back to …` or `ROLLBACK INCOMPLETE`.
- The GitHub deploy key is `~/.ssh/github_deploy`, or `DEPLOY_KEY` (an absolute plain path). Deploy and `seed-demo` refuse to run when the key is under `public/`, is tracked by git, belongs to another user, or is not mode 600 or 400, and when `public/.htaccess` lacks the dotfile rule.
- `STALL_PUBLIC_ORIGIN` is the canonical origin (`https://mall.example` or `http://127.0.0.1:8096`). Outbound links use that value, not a forged `Host` header.
- Host-derived origin is allowed only when `STALL_ALLOW_HOST_ORIGIN=true` and the env is not production-like (`local` / `development` / `dev`, or `APP_DEBUG=true` outside `production` / `prod`). Production-like env always needs `STALL_PUBLIC_ORIGIN`.
- `APP_ENV` of `production` or `prod` hides exception text and turns `display_errors` off, including when `APP_DEBUG=true`. `local` / `development` / `dev` still show error text. Fatal pages stay the generic line.
- `STALL_TRUSTED_PROXIES` lists proxy IPs or IPv4 CIDRs. Only those peers may supply `X-Forwarded-Proto` for Secure cookies and HSTS, and the rightmost untrusted hop of `X-Forwarded-For` for lockouts and audit. If the list is empty, forwarded proto and address are ignored; only the server’s own HTTPS signal and `REMOTE_ADDR` count. `bin/deploy-demo.sh` refuses an `https://` public origin when that list is empty and the live origin does not already set a Secure session cookie.
- Apache’s HTTPS rewrite also trusts `X-Forwarded-Proto: https` to avoid redirect loops behind a TLS terminator. That trust is ops wiring: `mod_remoteip` (or equivalent) must strip client-spoofed `X-Forwarded-Proto` before Apache sees it. PHP never trusts that header from an unlisted peer.
- On the demo host, `php` is 8.5. `bin/deploy-demo.sh` writes marker `pc2-php-8.5` at the top of `~/.bashrc` for `/opt/plesk/php/8.5/bin`. phpenv's shim still comes first; with no version selected, `php bin/migrate.php tenant-all` says `command not found` and lists 8.3, 8.4, and 8.5. Deploy writes `8.5` to `~/.phpenv/version` when that version is installed. The checkout `.php-version` is `8.5`. Until then, run `phpenv global 8.5` or call `/opt/plesk/php/8.5/bin/php`.
- Schema installers are `sql/000_platform.sql` (platform: probe bans and the daily ban summary, `probe_ban_lift` on the admin audit, the authenticator secret, recovery codes, `admin.mfa_cleared`, `admin.mfa_enabled`, and `admin.mfa_disabled`) and `sql/001_tenant.sql` (each store). Later forward files are listed in `SchemaCatalog`. Until `sql/PRODUCTION_BASELINE` exists, forward files may be folded back into those two; after it, never. A guard function (one an event trigger runs, or one behind an append-only, no-truncate, no-delete or transition trigger) changes only through `platform.replace_guarded_function(name, new body, reason)`, called from a forward migration as the migration role. The name carries its schema (`public.` in a store file). The new body must keep every refusal of the old one. Each change is one row in `platform.guarded_function_changes` with the old and new body hashes, the reason and the migration file; that row cannot be changed. CI refuses a numbered file that sets `event_triggers`, or a forward file that disables or drops an event trigger. A path with a dot is an empty 404, except a lowercase store file that ends in one `.csv` or `.json`. A scanner user-agent is banned immediately. Twenty probe hits within ten minutes ban that client address; every ban ends (fifteen minutes for probe hits; fifteen minutes, then an hour, then a day for a scanner). `/admin` is an empty 404. The real platform door is `STALL_ADMIN_PATH`. Deploy refuses a missing or illegal value. An untrusted `X-Forwarded-For` cannot pick the banned address. A store purchase buys only a consigned piece that has already expired; the typed amount stays the cost. Duplicate tag, barcode, and certificate number refusals keep the cashier sentence and use SQLSTATE `P1001`, `P1002`, and `P1003`. Stamped bytes are immutable. Deploy never forgets stamps or refreshes checksums. `MigrationFileChanged` means a new forward file or wipe + reprovision (`STALL_ALLOW_PLATFORM_REINSTALL` on disposable demos; that flag alone is the wipe gate). Deploy recovers when the flag is set, then loads the mall and shop demo books and both owner sign-ins itself, so the demo test logins are back as soon as that deploy finishes. `seed-demo` lands tip with migrate skipped, then wipe + seed, and is still the way to reload books by hand.
- When TLS is trusted, HSTS is sent as `max-age=86400` without `includeSubDomains`. Mutating POSTs still need a session CSRF token; Referer is not CSRF.
- Every page sends an enforcing Content-Security-Policy: scripts and styles must come from the same origin under `/assets/` (no inline script or style tags, no `style=` attributes, no `onclick=` handlers). Barcode sticker images may use `data:` URLs.
- Pages load a tiny `boot.css` before the theme so the browser does not flash oversized unstyled text while theme CSS is still arriving.
- Log and coverage directories are mode `0700`. Rotate `var/log/app.log` with logrotate (or equivalent), or clear it from Admin → App log (audited).

## What is refused

- Spoofed `X-Forwarded-Proto: https` from a peer not on the trusted list (no Secure cookie, no HSTS).
- Empty public origin in production-like env.
- Coverage dumps when `APP_ENV` is not `test` or `coverage`. (`composer test:coverage` sets `APP_ENV=coverage`, clears dumps once, then runs unit/integration and http as separate PHPUnit processes so ProbeServer HTTP dumps are collected.) The report refuses under 100% line coverage.
- Inline page script or author CSS (the browser CSP blocks it; the app test suite also refuses it in templates).
- Editing an already-stamped migration file and papering over it with a checksum refresh.
- A deploy whose key is readable by others or sits under `public/`, or whose `public/.htaccess` does not deny dotfiles.
- Leaving a failed deploy half-installed: it is rolled back to the commit that was live.

## How to check

Set `STALL_PUBLIC_ORIGIN`, request a password reset, and confirm the mailed link host matches that origin even if `Host` is forged. Behind a proxy, list the proxy in `STALL_TRUSTED_PROXIES` and confirm Secure cookies and the client address used for lockouts; without the list, a forged forwarded-proto header must not set Secure. Local `php -S` without HTTPS correctly keeps Secure off. View response headers for `Content-Security-Policy` with `script-src 'self'` and without `unsafe-inline`.

## Source

`README.md` — Load / Application. `docs/http-edge.md`. `bin/deploy-demo.sh`, `bin/deploy-guard.sh`, `public/.htaccess`. `.cursor/rules/hostile-bootstrap.mdc`. `src/Shared/Http/TlsSignal.php`, `RequestOrigin.php`, `RequestFactory.php`, `public/index.php`.

## Related

- Email sign-in finds the mall
- Platform admin portal
