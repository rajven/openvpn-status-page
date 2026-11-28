#!/bin/bash

# auth-user-pass verification for OpenVPN:
#   server.conf:  script-security 2
#                 auth-user-pass-verify /etc/openvpn/server/cmd/verify_client.sh via-file
#
# OpenVPN calls this script with the path of a temp file as $1
# (username on line 1, password on line 2, removed after the run).
# Exit 0 = credentials accepted, exit 1 = auth failed (fail closed).
#
# Passwd file format (one entry per line, username:secret):
#   username:$6$...    SHA-512-crypt  (written by passwd_client.sh)
#   username:$5$...    SHA-256-crypt
#   username:$1$...    MD5-crypt
#   username:$apr1$... Apache MD5 (htpasswd/openssl)
#   username:$2y$...   bcrypt (requires htpasswd from apache2-utils)
#   username:secret    plaintext (compat; new entries are always hashed)
#
# Users NOT present in the passwd file are rejected by default. If the
# per-server flag allow_unknown is set to 1 in cmd/config (keyed by the
# config basename, same array style as passwords), unknown users are
# accepted without a password check; users that ARE listed must still
# present a valid password. A missing or unreadable passwd file remains
# a hard error regardless of this flag.
#

set -o nounset
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/config"
source "$SCRIPT_DIR/functions.sh"

# Passwd file lookup. OpenVPN exports the `config` env var = the pathname
# given to --config (via systemd it is absolute: /etc/openvpn/server/server1.conf),
# while cmd/config keys the array by the config file BASENAME - so normalize
# before the lookup, otherwise the key never matches and every auth fails.
# PASSWD_FILE env overrides both (for per-server wrapper scripts).
PASSWD_FILE="${PASSWD_FILE:-}"
# Basename of the server's config; also the key for the per-server
# allow_unknown flag checked in main() (empty when only PASSWD_FILE
# was exported, e.g. by a wrapper).
config_key="${config:-}"
config_key="${config_key##*/}"
if [[ -z "$PASSWD_FILE" ]]; then
    if [[ -n "$config_key" ]]; then
        PASSWD_FILE="${passwords[$config_key]:-}"
    fi
    if [[ -z "$PASSWD_FILE" ]]; then
        log "Error: no passwd file configured for config '${config:-}' (add passwords[\"$config_key\"] to cmd/config or export PASSWD_FILE)"
        exit 1
    fi
fi

fail() {
    # $1 is a username already validated by validate_username: charset is
    # [A-Za-z0-9._-], so logging it cannot inject newlines into the syslog
    log "Auth '$1' failed"
    exit 1
}

main() {
    [[ $# -ne 1 ]] && { echo "Usage: $0 <username_password_file>" >&2; exit 1; }

    local upfile="$1"
    [[ -f "$upfile" ]] || { echo "Auth file not found: $upfile" >&2; exit 1; }

    local username password
    username="$(sed -n '1p' "$upfile")"
    password="$(sed -n '2p' "$upfile")"
    # Tolerate a stray CR from Windows-supplied credentials
    username="${username%$'\r'}"
    password="${password%$'\r'}"

    # Fail closed on malformed credentials
    [[ -z "$username" || -z "$password" ]] && fail "-"
    validate_username "$username"
    [[ "$password" == *:* || "$password" =~ [[:cntrl:]] ]] && fail "-"

    [[ -f "$PASSWD_FILE" ]] || { log "Error: Passwd file not found: $PASSWD_FILE"; exit 1; }
    [[ -r "$PASSWD_FILE" ]] || { log "Error: Passwd file not readable: $PASSWD_FILE"; exit 1; }

    if ! command -v openssl >/dev/null 2>&1; then
        log "Error: openssl not found, hash verification unavailable"
        exit 1
    fi

    local line entry_user secret rest computed
    local found=0

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" != *:* ]] && continue

        entry_user="${line%%:*}"
        secret="${line#*:}"
        [[ "$entry_user" == "$username" ]] || continue
        found=1

        case "$secret" in
            '$6$'*|'$5$'*|'$1$'*)
                local algo="${secret:1:1}"
                rest="${secret#"\$${algo}\$"}"
                # openssl prints the full $algo$salt$hash string
                computed="$(printf '%s\n' "$password" \
                    | openssl passwd -"$algo" -salt "${rest%%\$*}" -stdin 2>/dev/null || true)"
                [[ "$computed" == "$secret" ]] && exit 0
                fail "$username"
                ;;
            '$apr1$'*)
                rest="${secret#'$apr1$'}"
                computed="$(printf '%s\n' "$password" \
                    | openssl passwd -apr1 -salt "${rest%%\$*}" -stdin 2>/dev/null || true)"
                [[ "$computed" == "$secret" ]] && exit 0
                fail "$username"
                ;;
            '$2'*)
                if command -v htpasswd >/dev/null 2>&1; then
                    htpasswd -vb "$PASSWD_FILE" "$username" "$password" >/dev/null 2>&1 && exit 0
                else
                    log "Error: bcrypt entry requires htpasswd (apache2-utils), not installed"
                fi
                fail "$username"
                ;;
            *)
                # Plaintext entry: exact comparison only
                [[ "$password" == "$secret" ]] && exit 0
                fail "$username"
                ;;
        esac
    done < "$PASSWD_FILE"

    if [[ $found -eq 1 ]]; then
        fail "$username"
    fi

    # User is not in the passwd file: reject, unless the per-server flag
    # allow_unknown is set for this config (see header). Without a config
    # basename (pure PASSWD_FILE wrapper) there is no key to look up and
    # the flag is not applied - fail closed.
    if [[ -n "$config_key" && "${allow_unknown[$config_key]:-0}" == "1" ]]; then
        log "Auth for unknown user '$username' allowed by allow_unknown ($config_key)"
        exit 0
    fi
    log "Auth for unknown user failed"
    exit 1
}

main "$@"
