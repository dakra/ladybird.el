#!/bin/bash
# Eval (protocol section 6.2): the script on stdio, then what ends the wait for an answer from outside.
set -u
. "$(dirname "$0")/common.sh"

"${CLIENT[@]}" --server "$SERVER" --timeout 15 --url "$(page eval.html)" --script "$CHECKS_DIR/eval.txt" \
    || fail "eval script"

PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$CHECKS_DIR/pages" >"$WORK/http.log" 2>&1 &
HTTP_PID=$!
SERVER_PIDS+=("$HTTP_PID")
for _ in $(seq 100); do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/eval.html" && break
    sleep 0.1
done
"${CLIENT[@]}" --server "$SERVER" --timeout 15 --url "http://127.0.0.1:$PORT/eval.html#$PORT" \
    --script "$CHECKS_DIR/eval-sites.txt" || fail "eval-sites script"

SOCKET="$WORK/e.sock"
start_socket_server "$SOCKET"
SERVER_PID="${SERVER_PIDS[${#SERVER_PIDS[@]} - 1]}"

"${CLIENT[@]}" --socket "$SOCKET" --url "$(page eval.html)" --script "$CHECKS_DIR/eval-left.txt" || fail "eval-left"
"${CLIENT[@]}" --socket "$SOCKET" --no-view --script "$CHECKS_DIR/eval-next.txt" \
    || fail "a client got answers meant for the one before it"

"${CLIENT[@]}" --socket "$SOCKET" --no-view --script "$CHECKS_DIR/eval-crash.txt" 2>"$WORK/crash.out" &
CRASHING=$!
for _ in $(seq 100); do
    grep -q "eval is waiting" "$WORK/crash.out" && break
    sleep 0.1
done
pkill -KILL -P "$SERVER_PID" ladybird-render
wait $CRASHING || { cat "$WORK/crash.out" >&2; fail "eval-crash"; }

echo "eval: ok"
