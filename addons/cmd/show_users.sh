#!/bin/bash

# show user in passwd file

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/config"
source "$SCRIPT_DIR/functions.sh"

show_usage() {
    echo "Usage: $0 <passwd_file>"
    exit 1
}

main() {
    # Check permissions
    check_permissions

    # Process arguments (exactly 1)
    [[ $# -ne 1 ]] && show_usage

    local passwd_file="$1"

    if [[ -f "$passwd_file" ]]; then
        awk -F':' '{ print $1 }' <"$passwd_file"
    fi

    exit 0
}

main "$@"
