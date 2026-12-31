#!/bin/bash
# Browsing history (protocol section 6.5) on the check's new profile, then on another server of that profile, then on
# a server without a profile database, then removing pages from it.
set -u
. "$(dirname "$0")/common.sh"

LONG="$(printf 'a%.0s' $(seq 4100))"
for script in history history-second history-off; do
    sed "s|\$pages|file://$CHECKS_DIR/pages|g; s|\$long|$LONG|g" "$CHECKS_DIR/$script.txt" >"$WORK/$script.txt"
done

SOCKET="$WORK/h.sock"
start_socket_server "$SOCKET"
"${CLIENT[@]}" --socket "$SOCKET" --timeout 15 --url "$(page text.html)" --script "$WORK/history.txt" \
    || fail "history script"
SERVER_PID="${SERVER_PIDS[${#SERVER_PIDS[@]} - 1]}"
kill "$SERVER_PID"
wait "$SERVER_PID" 2>/dev/null
rm -f "$SOCKET"

start_socket_server "$SOCKET"
"${CLIENT[@]}" --socket "$SOCKET" --url about:settings --timeout 15 --script "$WORK/history-second.txt" \
    || fail "history-second script"
find "$XDG_DATA_HOME" -name History.db | grep -q . || fail "no History.db in $XDG_DATA_HOME"

"${CLIENT[@]}" --server "$SERVER --disable-sql-database" --timeout 15 --url "$(page text.html)" \
    --script "$WORK/history-off.txt" || fail "history-off script"

start_socket_server "$WORK/p.sock" --profile page
python3 -I "$CHECKS_DIR/history-page.py" "$WORK/p.sock" || fail "history-page"

echo "history: ok"
