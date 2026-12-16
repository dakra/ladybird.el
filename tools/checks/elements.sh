#!/bin/bash
# Elements (protocol section 6.3): the script on stdio, a page of another process, then what ends the wait from outside.
set -u
. "$(dirname "$0")/common.sh"

"${CLIENT[@]}" --server "$SERVER" --timeout 15 --popups --url "$(page elements.html)" --script "$CHECKS_DIR/elements.txt" \
    || fail "elements script"

PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$CHECKS_DIR/pages" >"$WORK/http.log" 2>&1 &
HTTP_PID=$!
SERVER_PIDS+=("$HTTP_PID")
for _ in $(seq 100); do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/elements.html" && break
    sleep 0.1
done
"${CLIENT[@]}" --server "$SERVER" --timeout 15 --url "http://127.0.0.1:$PORT/elements.html#$PORT" \
    --script "$CHECKS_DIR/elements-sites.txt" || fail "elements-sites script"

SOCKET="$WORK/e.sock"
start_socket_server "$SOCKET"
SERVER_PID="${SERVER_PIDS[${#SERVER_PIDS[@]} - 1]}"

"${CLIENT[@]}" --socket "$SOCKET" --url "$(page elements.html)" --script "$CHECKS_DIR/elements-left.txt" \
    || fail "elements-left"
"${CLIENT[@]}" --socket "$SOCKET" --no-view --script "$CHECKS_DIR/elements-next.txt" \
    || fail "a client got answers meant for the one before it"

"${CLIENT[@]}" --socket "$SOCKET" --no-view --script "$CHECKS_DIR/elements-crash.txt" 2>"$WORK/crash.out" &
CRASHING=$!
for _ in $(seq 100); do
    grep -q "wait_for is waiting" "$WORK/crash.out" && break
    sleep 0.1
done
pkill -KILL -P "$SERVER_PID" ladybird-render
wait $CRASHING || { cat "$WORK/crash.out" >&2; fail "elements-crash"; }

echo "elements: ok"
