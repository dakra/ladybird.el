#!/bin/bash
# Content blocking as a client switches it (protocol section 6), on a profile of the check's own.
set -u
. "$(dirname "$0")/common.sh"

start_socket_server "$WORK/b.sock"
python3 -I "$CHECKS_DIR/blocking.py" "$WORK/b.sock" "$WORK" || fail "blocking"
start_socket_server "$WORK/d.sock" --profile disabled --disable-content-blocker
python3 -I "$CHECKS_DIR/blocking.py" "$WORK/d.sock" --disabled || fail "blocking --disabled"
