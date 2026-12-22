#!/bin/bash
# The user name and the password of HTTP authentication (protocol section 7), on a profile of the check's own.
set -u
. "$(dirname "$0")/common.sh"

password="geheim-süß-4711"
start_socket_server "$WORK/a.sock"
python3 -I "$CHECKS_DIR/authentication.py" "$WORK/a.sock" "$password" || fail "authentication"
# Nothing that the server writes has the password, also not as the header has it.
encoded="$(printf 'ada:%s' "$password" | base64)"
found="$(find "$WORK" -type f -exec grep -l -a -F -e "geheim" -e "$encoded" {} +)"
[ -z "$found" ] || fail "the password is in $found"
