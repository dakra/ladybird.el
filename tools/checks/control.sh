#!/bin/bash
# Control connections (protocol section 6.7): beside a client, then what ends what, then the tool on its own.
set -u
. "$(dirname "$0")/common.sh"

SOCKET="$WORK/c.sock"
start_socket_server "$SOCKET"
"${CLIENT[@]}" --socket "$SOCKET" --timeout 15 --url "$(page eval.html)" --script "$CHECKS_DIR/control.txt" \
    || fail "control script"
python3 -I "$CHECKS_DIR/control-ends.py" "$SOCKET" "$(page eval.html)" || fail "control-ends"
python3 -I "$CHECKS_DIR/control-clicks.py" "$SOCKET" "file://$CHECKS_DIR/pages" || fail "control-clicks"
python3 -I "$CHECKS_DIR/control-loads.py" "$SOCKET" "file://$CHECKS_DIR/pages" || fail "control-loads"
python3 -I "$CHECKS_DIR/control-console.py" "$SOCKET" || fail "control-console"
python3 -I "$CHECKS_DIR/control-snapshot.py" "$SOCKET" || fail "control-snapshot"
python3 -I "$CHECKS_DIR/control-popups.py" "$SOCKET" || fail "control-popups"
python3 -I "$CHECKS_DIR/control-input.py" "$SOCKET" || fail "control-input"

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

# Standard streams have no room for one.
python3 -I - "$TOOLS_DIR" "$LADYBIRD" "$WORK/stdio.log" <<'PY' || fail "control_hello on stdio"
import json, subprocess, sys
sys.path.insert(0, sys.argv[1])
import ladybird_protocol as proto
hello = proto.encode_control({"type": "control_hello", "protocol": 1})
out = subprocess.run([sys.argv[2], "--headless=emacs", "--emacs-log=" + sys.argv[3]], input=hello,
                     stdout=subprocess.PIPE, timeout=30).stdout
records = proto.RecordReader().feed(out)
assert [json.loads(payload)["type"] for _, payload in records] == ["reject"], out
PY

echo "control: ok"
