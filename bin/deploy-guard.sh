# shellcheck shell=bash
# Sourced by bin/deploy-demo.sh and bin/seed-demo.sh before either one runs git
# with the GitHub deploy key. Not meant to be run on its own.
#
# deploy_guard <label> <root> refuses (exit 1) unless:
#   - the deploy key (DEPLOY_KEY, default ${HOME}/.ssh/github_deploy) is an
#     absolute plain path to a regular file owned by this user, mode 600 or 400,
#     outside the web document root (<root>/public), and not tracked by git;
#   - <root>/public/.htaccess carries the rule that denies dotfiles.
# On success it sets deploy_key and exports GIT_TERMINAL_PROMPT and
# GIT_SSH_COMMAND. The live layout (checkout at ~, key at ~/.ssh/github_deploy,
# DocumentRoot ~/public) passes: ~/.ssh is inside the checkout but not inside
# public/, and git does not track it.

# The exact line deploy_guard requires in public/.htaccess.
deploy_guard_dotfile_rule='RewriteRule (?:^|/)\. - [F,L]'

deploy_guard() {
    local label=$1 root=$2
    local root_real docroot key_input key_dir key_real stat_out mode owner rel

    if ! root_real=$(readlink -e -- "$root"); then
        echo "${label}: ${root} does not resolve" >&2
        exit 1
    fi
    if ! docroot=$(readlink -e -- "${root_real}/public") || [[ ! -d "$docroot" ]]; then
        echo "${label}: ${root_real}/public (the web document root) is missing" >&2
        exit 1
    fi

    key_input="${DEPLOY_KEY:-${HOME}/.ssh/github_deploy}"
    if [[ ! "$key_input" =~ ^/[A-Za-z0-9._/@+-]+$ ]] \
        || [[ "${key_input}/" == */../* ]] || [[ "${key_input}/" == */./* ]] \
        || [[ "$key_input" == *//* ]]; then
        echo "${label}: DEPLOY_KEY must be an absolute path of letters, digits and ._/@+- with no . or .. segments" >&2
        exit 1
    fi
    if [[ ! -e "$key_input" ]]; then
        echo "${label}: ${key_input} is missing" >&2
        exit 1
    fi
    if ! key_real=$(readlink -e -- "$key_input") || [[ ! -f "$key_real" ]]; then
        echo "${label}: ${key_input} is not a regular file" >&2
        exit 1
    fi
    if ! key_dir=$(readlink -e -- "$(dirname -- "$key_input")"); then
        echo "${label}: the directory of ${key_input} does not resolve" >&2
        exit 1
    fi

    # Apache serves anything under DocumentRoot, and follows symlinks there.
    # Neither the key nor a link to it may live under public/.
    if [[ "$key_real" == "$docroot"/* ]] || [[ "${key_dir}/" == "$docroot"/* ]]; then
        echo "${label}: the deploy key ${key_input} is inside the web document root ${docroot}; move it out (for example to ~/.ssh)" >&2
        exit 1
    fi

    if ! stat_out=$(stat -c '%a %u' -- "$key_real"); then
        echo "${label}: cannot read the mode of ${key_real}" >&2
        exit 1
    fi
    mode=${stat_out% *}
    owner=${stat_out#* }
    if [[ "$mode" != "600" && "$mode" != "400" ]]; then
        echo "${label}: ${key_real} is mode ${mode}; the deploy key must be 600 or 400 (chmod 600 ${key_real})" >&2
        exit 1
    fi
    if [[ "$owner" != "$(id -u)" ]]; then
        echo "${label}: ${key_real} is owned by uid ${owner}, not this user" >&2
        exit 1
    fi

    # A key the checkout tracks would be rewritten by git reset and is already in history.
    if [[ "$key_real" == "$root_real"/* ]]; then
        rel=${key_real#"$root_real"/}
        if git -C "$root_real" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1; then
            echo "${label}: the deploy key ${rel} is tracked by git; remove it from the repository and rotate it" >&2
            exit 1
        fi
    fi

    # public/ is the DocumentRoot. Without this rule a dotfile copied there
    # (.env, .git, .user.ini) would be served.
    if [[ ! -f "${docroot}/.htaccess" ]] \
        || ! tr -d '\r' < "${docroot}/.htaccess" | grep -Fqx -- "$deploy_guard_dotfile_rule"; then
        echo "${label}: ${docroot}/.htaccess does not deny dotfiles (missing: ${deploy_guard_dotfile_rule})" >&2
        exit 1
    fi

    deploy_key=$key_real
    export GIT_TERMINAL_PROMPT=0
    GIT_SSH_COMMAND="ssh -i $(printf '%q' "$deploy_key") -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes"
    export GIT_SSH_COMMAND
}
