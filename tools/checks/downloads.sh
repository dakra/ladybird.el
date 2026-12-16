#!/bin/bash
# Downloads (protocol section 6.4) on a socket server without a profile database, from an HTTP server whose slow
# download can be paused and resumed; then the next clients.
set -u
. "$(dirname "$0")/common.sh"

PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I "$CHECKS_DIR/download-server.py" "$PORT" "$CHECKS_DIR/pages" >"$WORK/http.log" 2>&1 &
SERVER_PIDS+=($!)
for _ in $(seq 100); do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/downloads.html" && break
    sleep 0.1
done
HTTP="http://127.0.0.1:$PORT"
# NB: The server reports the paths it makes without the doubled slashes a TMPDIR with a slash at its end leaves.
DL="$(printf '%s' "$WORK/dl" | tr -s /)"
MISSING="$(printf '%s' "$WORK/missing" | tr -s /)"
mkdir "$DL"
for script in downloads downloads-second downloads-third; do
    sed "s|\$http|$HTTP|g; s|\$dl|$DL|g; s|\$missing|$MISSING|g" "$CHECKS_DIR/$script.txt" >"$WORK/$script.txt"
done

SOCKET="$WORK/d.sock"
start_socket_server "$SOCKET" --disable-sql-database

"${CLIENT[@]}" --socket "$SOCKET" --popups --timeout 15 --download-directory "$DL" --url "$HTTP/downloads.html" \
    --script "$WORK/downloads.txt" || fail "downloads script"

printf 'hello download\n' | cmp -s - "$DL/file.txt" || fail "file.txt differs"
printf 'hello download\n' | cmp -s - "$DL/file (1).txt" || fail "file (1).txt differs"
printf 'hello download\n' | cmp -s - "$DL/popup.txt" || fail "popup.txt differs"
python3 -I "$CHECKS_DIR/download-server.py" --slow-data | cmp -s - "$DL/slow.bin" || fail "slow.bin differs"
[ "$(ls -A "$DL" | sort | tr '\n' '|')" = "file (1).txt|file.txt|popup.txt|slow.bin|" ] \
    || fail "the download directory holds $(ls -A "$DL" | tr '\n' '|')"

"${CLIENT[@]}" --socket "$SOCKET" --timeout 15 --download-directory "$MISSING" --url "$HTTP/downloads.html" \
    --script "$WORK/downloads-second.txt" || fail "downloads-second script"
[ ! -e "$MISSING" ] || fail "$MISSING was made"
"${CLIENT[@]}" --socket "$SOCKET" --no-view --timeout 15 --script "$WORK/downloads-third.txt" \
    || fail "downloads-third script"

echo "downloads: ok"
