#!/bin/bash
# Control connections (protocol section 6.7): beside a client, then what ends what, then the tool on its own.
set -u
. "$(dirname "$0")/common.sh"

SOCKET="$WORK/c.sock"
mkdir "$WORK/downloads"
export XDG_DOWNLOAD_DIR="$WORK/downloads"
start_socket_server "$SOCKET"
"${CLIENT[@]}" --socket "$SOCKET" --timeout 15 --url "$(page eval.html)" --script "$CHECKS_DIR/control.txt" \
    || fail "control script"
python3 -I "$CHECKS_DIR/control-ends.py" "$SOCKET" "$(page eval.html)" || fail "control-ends"
python3 -I "$CHECKS_DIR/control-clicks.py" "$SOCKET" "file://$CHECKS_DIR/pages" || fail "control-clicks"
python3 -I "$CHECKS_DIR/control-loads.py" "$SOCKET" "file://$CHECKS_DIR/pages" || fail "control-loads"
python3 -I "$CHECKS_DIR/control-console.py" "$SOCKET" || fail "control-console"
python3 -I "$CHECKS_DIR/control-snapshot.py" "$SOCKET" || fail "control-snapshot"
python3 -I "$CHECKS_DIR/control-covers.py" "$SOCKET" || fail "control-covers"
python3 -I "$CHECKS_DIR/control-contents.py" "$SOCKET" || fail "control-contents"
python3 -I "$CHECKS_DIR/control-popups.py" "$SOCKET" || fail "control-popups"
python3 -I "$CHECKS_DIR/control-input.py" "$SOCKET" || fail "control-input"
python3 -I "$CHECKS_DIR/control-pointer.py" "$SOCKET" || fail "control-pointer"
python3 -I "$CHECKS_DIR/control-own.py" "$SOCKET" || fail "control-own"
python3 -I "$CHECKS_DIR/control-private.py" "$SOCKET" || fail "control-private"
python3 -I "$CHECKS_DIR/control-pickers.py" "$SOCKET" || fail "control-pickers"
python3 -I "$CHECKS_DIR/control-frames.py" "$SOCKET" || fail "control-frames"
python3 -I "$CHECKS_DIR/control-network.py" "$SOCKET" || fail "control-network"
python3 -I "$CHECKS_DIR/control-settles.py" "$SOCKET" || fail "control-settles"
python3 -I "$CHECKS_DIR/control-media-features.py" "$SOCKET" || fail "control-media-features"
start_socket_server "$WORK/cookies.sock" --server-control-cookies
python3 -I "$CHECKS_DIR/control-cookies.py" "$WORK/cookies.sock" "$SOCKET" || fail "control-cookies"

# A server with DevTools.
DEVTOOLS_PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
start_socket_server "$WORK/devtools.sock" --devtools="$DEVTOOLS_PORT"
python3 -I "$CHECKS_DIR/control-devtools.py" "$WORK/devtools.sock" "$DEVTOOLS_PORT" || fail "control-devtools"

# The tool, without a client.
CONTROL=(python3 -I "$TOOLS_DIR/ladybird-control.py" --socket "$SOCKET")
printf '%s\n' "{\"type\":\"create_view\",\"url\":\"$(page text.html)\",\"width\":300,\"height\":200}" \
    '{"type":"wait_for_load"}' '{"type":"eval","source":"document.title"}' '{"type":"close_view"}' \
    | "${CONTROL[@]}" >"$WORK/tool.out" || fail "the tool: $(cat "$WORK/tool.out")"
[ "$(tail -2 "$WORK/tool.out" | head -1 | grep -c '"value": "text"')" = 1 ] || fail "the tool: $(cat "$WORK/tool.out")"
"${CONTROL[@]}" '{"type":"load","view":99,"url":"about:blank"}' '{"type":"request_views"}' >"$WORK/tool.out" \
    && fail "the tool hides an error"
[ "$(cat "$WORK/tool.out")" = '{"type": "error", "view": 99, "message": "unknown view"}' ] \
    || fail "the tool: $(cat "$WORK/tool.out")"

# A server that the tool starts and stops: nothing of it is left.
OWN=$(LADYBIRD="$LADYBIRD" python3 -I "$TOOLS_DIR/ladybird-control.py" --start-server) || fail "--start-server"
stop_own() {
    python3 -I "$TOOLS_DIR/ladybird-control.py" --stop-server "$OWN" >/dev/null
}
python3 -I "$TOOLS_DIR/ladybird-control.py" --socket "$OWN" "{\"type\":\"create_view\",\"url\":\"$(page text.html)\"}" \
    '{"type":"wait_for_load"}' >"$WORK/tool.out" || { stop_own; fail "the tool's own server: $(cat "$WORK/tool.out")"; }
# What its pages download is in its directory.
python3 -I "$CHECKS_DIR/control-downloads.py" "$OWN" || { stop_own; fail "control-downloads"; }
OWN_SERVER=$(pgrep -f -- "--server-socket=$OWN")
OWN_PROCESSES="$OWN_SERVER $(pgrep -P "$OWN_SERVER" | tr '\n' ' ')"
[ "$(echo $OWN_PROCESSES | wc -w)" -ge 3 ] || { stop_own; fail "the processes of the tool's own server: $OWN_PROCESSES"; }
stop_own || fail "--stop-server"
[ ! -e "$(dirname "$OWN")" ] || fail "--stop-server left $(dirname "$OWN")"
for process in $OWN_PROCESSES; do
    kill -0 "$process" 2>/dev/null && fail "--stop-server left the process $process"
done

# A server that a control connection ends.
start_socket_server "$WORK/stop.sock" --server-log="$WORK/stop-server.log"
python3 -I "$CHECKS_DIR/control-stop.py" "$WORK/stop.sock" || fail "control-stop"

# Standard streams have no room for one.
python3 -I - "$TOOLS_DIR" "$LADYBIRD" "$WORK/stdio.log" <<'PY' || fail "control_hello on stdio"
import json, subprocess, sys
sys.path.insert(0, sys.argv[1])
import ladybird_protocol as proto
hello = proto.encode_control({"type": "control_hello", "protocol": 1})
out = subprocess.run([sys.argv[2], "--server-log=" + sys.argv[3]], input=hello,
                     stdout=subprocess.PIPE, timeout=30).stdout
records = proto.RecordReader().feed(out)
assert [json.loads(payload)["type"] for _, payload in records] == ["reject"], out
PY

echo "control: ok"
