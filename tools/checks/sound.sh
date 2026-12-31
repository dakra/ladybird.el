#!/bin/bash
# The sound of pages (protocol sections 2, 3 and 6), and what keeps the machine awake while it plays.
set -u
. "$(dirname "$0")/common.sh"

start_socket_server "$WORK/s.sock"
python3 -I "$CHECKS_DIR/sound.py" "$WORK/s.sock" "$(server_pid "$WORK/s.sock")" || fail "sound"
