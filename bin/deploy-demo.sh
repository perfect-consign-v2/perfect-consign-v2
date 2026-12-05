#!/bin/bash
set -euo pipefail
# A failed exec returns instead of exiting, so the rollback below still runs.
shopt -s execfail

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

if [[ ! -d .git ]]; then
    echo "deploy-demo: ${root} is not a git checkout" >&2
    exit 1
fi

if [[ ! -f .env ]]; then
    echo "deploy-demo: .env is missing" >&2
    exit 1
fi

# The settings were renamed from STALL_ to PC2_ on 2026-12-03. A host whose
# .env still has the old names gets them renamed here, once, values untouched,
# before anything reads them. A file with both spellings is left for a person.
if grep -q '^STALL_' .env; then
    if grep -q '^PC2_' .env; then
        echo "deploy-demo: .env has both STALL_ and PC2_ settings; keep one spelling" >&2
        exit 1
    fi
    renamed_env=$(mktemp "${root}/.env.XXXXXX")
    chmod --reference=.env "$renamed_env"
    sed 's/^STALL_/PC2_/' .env > "$renamed_env"
    mv -f "$renamed_env" .env
    echo "deploy-demo: renamed the STALL_ settings in .env to PC2_"
fi

sha="${DEPLOY_SHA:-}"
if [[ ! "$sha" =~ ^[0-9a-f]{40}$ ]]; then
    echo "deploy-demo: DEPLOY_SHA must be the 40-character commit" >&2
    exit 1
fi

php_bin=/opt/plesk/php/8.5/bin/php
composer="${root}/composer.phar"
live=https://v2.perfectconsign.com/

# Rollback state. prev is the commit that was live before `git reset --hard`.
# Once rollback_armed is 1, any exit other than the success line at the end
# (a failed step, set -e, or a signal) resets the checkout to prev and makes
# prev live again before the script exits non-zero.
prev=""
rollback_armed=0
migrate_started=0
# The .env prefix deploy_migrate reads. One-time: a rollback to a tree from
# before 2026-12-03 sets it to STALL; remove it with the .env rename above.
env_prefix=PC2

# Platform and tenant migrate, the demo-store reload after a recreated database,
# and the owner and admin plants. It runs the PHP scripts of whatever tree is
# checked out: the deploy runs it for ${sha}, a rollback runs it again for ${prev}.
deploy_migrate() {
    allow_reinstall=0
    if grep -Eq "^${env_prefix}_ALLOW_PLATFORM_REINSTALL=(1|true|yes)$" "${root}/.env"; then
        if [[ -f "${root}/sql/PRODUCTION_BASELINE" ]]; then
            echo "deploy-demo: sql/PRODUCTION_BASELINE exists; remove PC2_ALLOW_PLATFORM_REINSTALL from .env (real stores are never wiped)" >&2
            exit 1
        fi
        allow_reinstall=1
    fi

    reinstalled=0
    mall_missing=0
    # An installer file edited in place or squashed away (platform or tenant)
    # means this database cannot be migrated forward, only rebuilt.
    rebuilt_schema='changed after it was applied|older schema; create a new database'
    if ! platform_err=$("$php_bin" "${root}/bin/migrate.php" platform 2>&1); then
        printf '%s\n' "$platform_err" >&2
        if [[ "$allow_reinstall" -eq 1 ]] && printf '%s' "$platform_err" | grep -Eq "$rebuilt_schema"; then
            echo "deploy-demo: installer bytes changed; recreating empty database"
            "$php_bin" "${root}/bin/reinstall-empty-database.php"
            "$php_bin" "${root}/bin/provision-platform.php"
            reinstalled=1
        else
            echo "deploy-demo: platform migrate failed" >&2
            if printf '%s' "$platform_err" | grep -q 'changed after it was applied'; then
                echo "deploy-demo: set PC2_ALLOW_PLATFORM_REINSTALL=true on this disposable host, then re-run deploy or seed-demo" >&2
            fi
            exit 1
        fi
    fi
    # platform-after is empty after the two-installer baseline (roles live in 000).
    "$php_bin" "${root}/bin/migrate.php" platform-after
    # Stamped sql/0*.sql files are immutable. MigrationFileChanged means wipe+reprovision
    # or a new forward file — never edit checksums in place.
    if ! tenant_err=$("$php_bin" "${root}/bin/migrate.php" tenant mall 2>&1); then
        printf '%s\n' "$tenant_err" >&2
        if printf '%s' "$tenant_err" | grep -q 'is not provisioned'; then
            echo "deploy-demo: mall is not provisioned; run seed-demo to load mall/shop books"
            mall_missing=1
        elif [[ "$allow_reinstall" -eq 1 ]] && printf '%s' "$tenant_err" | grep -Eq "$rebuilt_schema"; then
            echo "deploy-demo: tenant installer bytes changed; recreating empty database"
            "$php_bin" "${root}/bin/reinstall-empty-database.php"
            "$php_bin" "${root}/bin/provision-platform.php"
            "$php_bin" "${root}/bin/migrate.php" platform-after
            reinstalled=1
        else
            echo "deploy-demo: tenant migrate failed" >&2
            exit 1
        fi
    fi
    "$php_bin" "${root}/bin/migrate.php" tenant-all

    # The web, worker and backup logins take their passwords from .env on every
    # deploy. The installer creates those roles without a login, so a recreated
    # database or a renamed role cannot be signed in to until this runs.
    if [[ -f "${root}/bin/enable-app-logins.php" ]]; then
        "$php_bin" "${root}/bin/enable-app-logins.php"
    elif [[ -f "${root}/bin/enable-stall-app.php" ]]; then
        # One-time, remove with the .env rename above: a rollback to a tree from
        # before 2026-12-03 still has the script under its old name.
        "$php_bin" "${root}/bin/enable-stall-app.php"
    fi

    # A recreated or storeless database leaves the demo with no mall, no shop and
    # no owner sign-ins. On this disposable host (reinstall allowed), load both
    # demo stores and their owners now, the same way seed-demo does, so an
    # installer change on master never leaves the demo without its test logins.
    demo_seeded=0
    if [[ "$allow_reinstall" -eq 1 ]] && [[ "$reinstalled" -eq 1 || "$mall_missing" -eq 1 ]]; then
        if grep -Eq "^${env_prefix}_OWNER_PASSWORD=.+" "${root}/.env"; then
            echo "deploy-demo: the database has no demo stores; loading mall and shop books and their owner sign-ins"
            "$php_bin" "${root}/bin/seed-mall.php"
            demo_seeded=1
        else
            echo "deploy-demo: PC2_OWNER_PASSWORD is not set; set it, then run seed-demo to load mall/shop books" >&2
        fi
    fi

    # Demo convenience: plant or refresh mall owner from .env. set-owner.php is
    # idempotent when the password already matches (no credentials_version bump).
    if grep -Eq "^${env_prefix}_OWNER_PASSWORD=.+" "${root}/.env"; then
        if [[ "$demo_seeded" -eq 0 ]] && [[ "$reinstalled" -eq 1 || "$mall_missing" -eq 1 ]]; then
            echo "deploy-demo: skipping set-owner until seed-demo provisions mall"
        elif ! owner_err=$("$php_bin" "${root}/bin/set-owner.php" mall owner 2>&1); then
            printf '%s\n' "$owner_err" >&2
            if printf '%s' "$owner_err" | grep -qi 'not provisioned\|unknown\|no such'; then
                echo "deploy-demo: mall owner not planted; run seed-demo"
            else
                exit 1
            fi
        fi
    fi

    cutover_rebuild

    # Platform admin forgot-password and operator notices need a planted admin and
    # PC2_MAIL_TRANSPORT (and PC2_SMTP_* for smtp) in .env. set-platform-admin.php is idempotent
    # when the password already matches (no credentials_version bump).
    if grep -Eq "^${env_prefix}_PLATFORM_ADMIN_PASSWORD=.+" "${root}/.env"; then
        "$php_bin" "${root}/bin/set-platform-admin.php"
    fi
}

# Becca's Bargains, moving from PC1 (plan claude/plan-2026-12-03-becca-cutover.md):
# when a copy of her PC1 store has been uploaded as var/cutover/beccas-bargains-*.tgz
# (outside public/, owner-only), the store is rebuilt from it after the database
# is recreated or when the copy is new. Otherwise it is left as it is, so what
# Becca enters while she tries the store stays between deploys.
cutover_rebuild() {
    local archive digest stamp folder entry
    [[ -f "${root}/bin/cutover-rebuild.php" ]] || return 0
    archive=$(ls -1 "${root}"/var/cutover/beccas-bargains-*.tgz 2>/dev/null | sort | tail -n1 || true)
    [[ -n "$archive" ]] || return 0
    chmod 600 "$archive"
    digest=$(sha256sum "$archive" | cut -c1-64)
    folder="${root}/var/cutover/beccas-bargains"
    stamp="${folder}/.rebuilt-${digest}"
    if [[ "$reinstalled" -eq 0 && -f "$stamp" ]]; then
        return 0
    fi
    # Only a snapshot folder of manifest.json and table files is unpacked.
    while IFS= read -r entry; do
        if [[ ! "$entry" =~ ^snapshot-[0-9]{8}T[0-9]{6}Z/((manifest\.json)|(tables/?)|(tables/[a-z0-9_]+\.[a-z0-9_]+\.ndjson))?$ ]]; then
            echo "deploy-demo: ${archive} holds an unexpected entry; not loaded" >&2
            return 1
        fi
    done < <(tar -tzf "$archive")
    install -d -m 700 "$folder"
    tar -xzf "$archive" -C "$folder" --no-same-owner --no-same-permissions
    find "$folder" -type d -exec chmod 700 {} + && find "$folder" -type f -exec chmod 600 {} +
    echo "deploy-demo: rebuilding Becca's store from $(basename "$archive")"
    if ! "$php_bin" "${root}/bin/cutover-rebuild.php"; then
        # The code still goes live; the next deploy tries the rebuild again.
        echo "deploy-demo: Becca's store could not be rebuilt (the reason is above)" >&2
        return 0
    fi
    rm -f "${folder}"/.rebuilt-*
    touch "$stamp"
}

# Health check. It reports and returns non-zero instead of exiting, so the
# rollback can run it as well.
deploy_probe() {
    local headers code origin proxies path

    # Sign-in is only at `/`. Old /{slug}/login bookmarks redirect (303) there.
    if ! headers=$(curl -sS -D - -o /dev/null "$live"); then
        echo "deploy-demo: ${live} did not answer" >&2
        return 1
    fi
    code=$(printf '%s' "$headers" | awk 'BEGIN{c=""} /^HTTP\//{c=$2} END{print c}')
    if [[ "$code" != "200" ]]; then
        echo "deploy-demo: ${live} returned ${code}" >&2
        return 1
    fi

    # HTTPS public origin requires Secure cookies: native HTTPS (Plesk sets HTTPS) or a
    # trusted proxy peer. Empty PC2_TRUSTED_PROXIES is valid when the live origin
    # already marks the session cookie Secure.
    if ! origin=$(grep -E "^${env_prefix}_PUBLIC_ORIGIN=" "${root}/.env" | head -n1 | cut -d= -f2- | tr -d '\r' | sed 's/^"//;s/"$//'); then
        echo "deploy-demo: PC2_PUBLIC_ORIGIN is missing from .env" >&2
        return 1
    fi
    if [[ "${origin}" == https://* ]]; then
        proxies=$(grep -E "^${env_prefix}_TRUSTED_PROXIES=" "${root}/.env" | head -n1 | cut -d= -f2- | tr -d '\r' | sed 's/^"//;s/"$//' || true)
        if [[ -z "${proxies}" ]] && ! printf '%s' "$headers" | grep -qiE '^[Ss]et-[Cc]ookie:.*[;[:space:]][Ss]ecure([;[:space:]]|$)'; then
            echo "deploy-demo: PC2_PUBLIC_ORIGIN is https but PC2_TRUSTED_PROXIES is empty and ${live} did not set a Secure cookie; Secure cookies need a trusted proxy or process HTTPS" >&2
            return 1
        fi
    fi

    # DocumentRoot must be public/, and public/ must not serve dotfiles.
    # public/.htaccess refuses any path segment that starts with a dot, so a 2xx
    # for /.htaccess or /.git/HEAD means that rule is not in force. With
    # DocumentRoot = public/, /public/robots.txt is not a file and the app
    # answers 404; a 2xx means the vhost serves the checkout root (.env, .git, .ssh).
    for path in .htaccess .git/HEAD public/robots.txt; do
        if ! code=$(curl -sS -o /dev/null -w '%{http_code}' "${live}${path}"); then
            echo "deploy-demo: ${live}${path} did not answer" >&2
            return 1
        fi
        if [[ "$code" == 2* ]]; then
            echo "deploy-demo: ${live}${path} returned ${code}; DocumentRoot must be ${root}/public and dotfiles must be denied" >&2
            return 1
        fi
    done
}

# Put prev back and make it live again: its tree, its vendor/ and route
# manifest, and (when the failed deploy reached migrate) its migrate, demo
# reload and plants. Always exits non-zero: the deploy of sha failed either way.
deploy_rollback() {
    local status=$1 failed=0 step
    rollback_armed=0
    trap - EXIT
    # Finish the rollback even if the SSH session that started it goes away.
    trap '' HUP INT TERM PIPE
    set +e
    if [[ "$status" -eq 0 ]]; then
        status=1
    fi

    echo "deploy-demo: deploy of ${sha} failed (exit ${status}); rolling back to ${prev}" >&2
    git reset --hard "$prev" || failed=1
    git clean -fd -- sql/ || failed=1
    if [[ "$(git rev-parse HEAD 2>/dev/null)" != "$prev" ]]; then
        echo "deploy-demo: rollback could not reset HEAD to ${prev}" >&2
        failed=1
    fi

    # One-time, remove with the .env rename above: a tree from before
    # 2026-12-03 reads the settings under their old names, so put them back.
    if git grep -q "STALL_DB_HOST" HEAD -- src/Shared/Http/EnvScope.php 2>/dev/null && grep -q '^PC2_' .env; then
        restored_env=$(mktemp "${root}/.env.XXXXXX")
        chmod --reference=.env "$restored_env"
        sed 's/^PC2_/STALL_/' .env > "$restored_env" && mv -f "$restored_env" .env || failed=1
        env_prefix=STALL
        echo "deploy-demo: renamed the PC2_ settings in .env back to STALL_ for ${prev}" >&2
    fi

    export PATH="${php_bin%/*}:${PATH:-}"
    if [[ -x "$php_bin" ]] && [[ -f "$composer" ]]; then
        "$php_bin" "$composer" --working-dir="$root" install --no-dev --no-interaction --prefer-dist || failed=1
        "$php_bin" "$composer" --working-dir="$root" build:routes || failed=1
    else
        echo "deploy-demo: rollback cannot run composer (${php_bin} or ${composer} is missing)" >&2
        failed=1
    fi

    # The failed deploy may have applied forward files, recreated the database
    # or reloaded the demo stores. Migrate again from prev's tree so its stamps,
    # installers and plants are checked (and, on a disposable host whose
    # installer bytes changed, rebuilt) the same way a deploy of prev would.
    # Before migrate started the database is untouched, so this is skipped.
    if [[ "$migrate_started" -eq 1 ]]; then
        ( set -e; deploy_migrate )
        step=$?
        if [[ "$step" -ne 0 ]]; then
            echo "deploy-demo: rollback migrate for ${prev} failed (exit ${step})" >&2
            failed=1
        fi
    fi

    deploy_probe || failed=1

    if [[ "$failed" -ne 0 ]]; then
        echo "deploy-demo: ROLLBACK INCOMPLETE: ${sha} failed and ${prev} did not come back cleanly; HEAD is $(git rev-parse HEAD 2>/dev/null); fix the host by hand before the next deploy" >&2
    else
        echo "deploy-demo: rolled back to ${prev}; ${sha} is NOT live" >&2
    fi
    exit "$status"
}

deploy_on_exit() {
    local status=$?
    if [[ "$rollback_armed" -eq 1 ]]; then
        deploy_rollback "$status"
    fi
}
trap deploy_on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

if [[ "${DEPLOY_REEXEC:-}" != "1" ]]; then
    # shellcheck source=bin/deploy-guard.sh
    source "${root}/bin/deploy-guard.sh"
    deploy_guard deploy-demo "$root"

    prev=$(git rev-parse --verify HEAD)
    if [[ ! "$prev" =~ ^[0-9a-f]{40}$ ]]; then
        echo "deploy-demo: HEAD ${prev} is not a 40-character commit; refusing to reset without a rollback target" >&2
        exit 1
    fi

    git fetch origin master
    tip=$(git rev-parse origin/master)
    if [[ "$tip" != "$sha" ]]; then
        echo "deploy-demo: origin/master is ${tip}; skipping ${sha}"
        exit 0
    fi

    echo "deploy-demo: ${prev} is live; deploying ${sha}"
    export DEPLOY_PREV_SHA="$prev"
    rollback_armed=1
    git reset --hard "$sha"
    # Only scrub untracked SQL. A whole-tree git clean -fd deletes host-only files
    # the checkout is not meant to own (composer.phar, Plesk dirs, …). Tenant
    # migrate also uses SchemaCatalog::TENANT (allowlist), so a leftover 0xx under
    # sql/ is belt-and-suspenders here, not the sole guard.
    git clean -fd -- sql/

    # Bash keeps the pre-reset inode open. Without re-exec, later steps (including
    # the health check) still run from the script that started this process — so a
    # tip that fixed /mall/login → / still failed with the old probe after reset.
    # DEPLOY_PREV_SHA carries the rollback target across the exec.
    export DEPLOY_REEXEC=1
    export DEPLOY_SHA="$sha"
    exec bash "${root}/bin/deploy-demo.sh"
    echo "deploy-demo: could not re-exec ${root}/bin/deploy-demo.sh" >&2
    exit 1
fi

# Second pass: this is the tip's script. The first pass already fetched, reset
# and cleaned; take the rollback target it handed over.
prev="${DEPLOY_PREV_SHA:-}"
if [[ -z "$prev" ]]; then
    # A first pass from before rollback existed does not export DEPLOY_PREV_SHA.
    # Its `git reset --hard "$sha"` is then the newest HEAD reflog entry, and the
    # entry before it is the commit that was live.
    if [[ "$(git reflog -1 --format=%gs HEAD)" == "reset: moving to ${sha}" ]]; then
        prev=$(git rev-parse --verify --quiet 'HEAD@{1}' || true)
    fi
fi
if [[ ! "$prev" =~ ^[0-9a-f]{40}$ ]] || ! git cat-file -e "${prev}^{commit}" 2>/dev/null; then
    echo "deploy-demo: DEPLOY_PREV_SHA must be the 40-character commit that was live before the reset; ${sha} is checked out but not installed, and there is no rollback target" >&2
    exit 1
fi
rollback_armed=1

# The tip's own guard: a tip that drops the dotfile rule from public/.htaccess
# is rolled back.
# shellcheck source=bin/deploy-guard.sh
source "${root}/bin/deploy-guard.sh"
deploy_guard deploy-demo "$root"

if [[ "$(git rev-parse HEAD)" != "$sha" ]]; then
    echo "deploy-demo: HEAD is $(git rev-parse HEAD); expected ${sha}" >&2
    exit 1
fi

if [[ ! -f .env ]]; then
    echo "deploy-demo: .env is missing after reset" >&2
    exit 1
fi

admin_path=$(grep -E '^PC2_ADMIN_PATH=' "${root}/.env" | head -n1 | cut -d= -f2- | tr -d '\r' | sed 's/^"//;s/"$//')
admin_segment="${admin_path#/}"
if [[ ! "$admin_path" =~ ^/[a-z0-9][a-z0-9-]{15,62}$ ]] || [[ "$admin_segment" == "admin" ]]; then
    echo "deploy-demo: PC2_ADMIN_PATH is missing or not a private admin path" >&2
    exit 1
fi

app_env=$(grep -E '^APP_ENV=' "${root}/.env" | head -n1 | cut -d= -f2- | tr -d '\r' | sed 's/^"//;s/"$//' | tr '[:upper:]' '[:lower:]' | xargs)
case "$app_env" in
    production|prod|local|development|dev|test|testing|coverage) ;;
    *)
        echo "deploy-demo: APP_ENV in .env must be one of: production, prod, local, development, dev, test, testing, coverage" >&2
        exit 1
        ;;
esac

if [[ ! -x "$php_bin" ]]; then
    echo "deploy-demo: ${php_bin} is missing" >&2
    exit 1
fi
# SSH does not put Plesk PHP on PATH. Debian bash reads ~/.bashrc for ssh
# sessions, including non-interactive ones, until the interactive-only return.
# Keep this marker at the top so a shell without phpenv finds 8.5.
# phpenv init runs later and puts its shim first. With no version selected,
# `php` is "command not found" even though 8.5 is installed. Pin that shim.
php_dir=$(dirname -- "$php_bin")
bashrc="${HOME}/.bashrc"
marker='# pc2-php-8.5'
if [[ ! -f "$bashrc" ]] || ! grep -F -q "$marker" "$bashrc"; then
    pin=$(mktemp)
    {
        printf '%s\n' "$marker"
        printf 'export PATH="%s:${PATH:-}"\n' "$php_dir"
        if [[ -f "$bashrc" ]]; then
            cat "$bashrc"
        fi
    } > "$pin"
    mv "$pin" "$bashrc"
fi
phpenv_root="${PHPENV_ROOT:-${HOME}/.phpenv}"
if [[ -d "${phpenv_root}/versions/8.5" ]]; then
    printf '%s\n' '8.5' > "${phpenv_root}/version"
fi
# Host-only binary. Reinstall when missing (e.g. after a mistaken whole-tree clean).
# Verify the installer sha384 against Composer's published signature before executing.
if [[ ! -f "$composer" ]]; then
    echo "deploy-demo: installing composer.phar"
    setup="${root}/composer-setup.php"
    expected="${root}/composer-setup.sig"
    "$php_bin" -r "copy('https://getcomposer.org/installer', '${setup}');"
    "$php_bin" -r "copy('https://composer.github.io/installer.sig', '${expected}');"
    actual="$("$php_bin" -r "echo hash_file('sha384', '${setup}');")"
    want="$(tr -d '[:space:]' < "$expected")"
    if [[ "$actual" != "$want" ]]; then
        rm -f "$setup" "$expected"
        echo "deploy-demo: composer installer sha384 mismatch (refusing to run)" >&2
        exit 1
    fi
    "$php_bin" "$setup" --install-dir="$root" --filename=composer.phar
    rm -f "$setup" "$expected"
fi
if [[ ! -f "$composer" ]]; then
    echo "deploy-demo: ${composer} is missing" >&2
    exit 1
fi

# Plesk PHP is not on PATH as `php`. Composer scripts that shell out to bare
# `php` (and @php when the finder misses) need this directory first.
export PATH="$(dirname -- "$php_bin"):${PATH:-}"

"$php_bin" "$composer" --working-dir="$root" install --no-dev --no-interaction --prefer-dist
# Production APP_ENV reads var/cache/feature-controllers.php; rebuild after every
# reset so new controllers are registered and removed ones drop out.
# build:routes uses @php so it reuses this interpreter even without PATH.
"$php_bin" "$composer" --working-dir="$root" build:routes

"$php_bin" "${root}/bin/ensure-admin-mfa-key.php"

# seed-demo owns wipe + provision + seed-mall; it sets this so deploy can land
# tip + composer + routes without racing MigrationFileChanged on old stamps.
if [[ "${DEPLOY_SKIP_MIGRATE:-}" == "1" ]]; then
    echo "deploy-demo: skipping migrate (DEPLOY_SKIP_MIGRATE=1)"
else
    migrate_started=1
    deploy_migrate
fi

deploy_probe

rollback_armed=0
echo "deploy-demo: ${sha} is live at ${live}"
