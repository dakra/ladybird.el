#!/bin/bash
# The scheme of the client (protocol section 3) and force dark mode (section 6), on a profile of the check's own.
set -u
. "$(dirname "$0")/common.sh"

start_socket_server "$WORK/d.sock"
python3 -I "$CHECKS_DIR/dark.py" "$WORK/d.sock" || fail "dark"
