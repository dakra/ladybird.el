"""shut_down, which ends the server (protocol section 6.7).

Usage: control-stop.py SOCKET, with no client connected to the server on SOCKET.  The server is gone afterwards.
"""

import json
import os
import socket
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]


def connection(name, own_views=False):
    made = proto.ControlConnection(path, name, own_views)
    made.sock.settimeout(30)
    return made


def running(pid):
    """Return whether the process PID runs; one that has exited and waits for its parent does not."""
    state = subprocess.run(["ps", "-o", "state=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


def rest(sock):
    """Return the control messages that SOCK has until its stream ends."""
    reader, messages = proto.RecordReader(), []
    while data := sock.recv(1 << 20):
        messages += [json.loads(payload) for kind, payload in reader.feed(data) if kind == proto.KIND_CONTROL]
    return messages


everything = connection("stop-all")
assert "shut_down" in everything.welcome["features"], everything.welcome
assert everything.ask({"type": "create_view", "url": "about:blank", "width": 300, "height": 200})["type"] == "view_created"

# The process that listens, and the helpers that it started.
probe = socket.socket(socket.AF_UNIX)
probe.connect(path)
if sys.platform == "darwin":
    server = struct.unpack("i", probe.getsockopt(0, 2, 4))[0]  # SOL_LOCAL, LOCAL_PEERPID
else:
    server = struct.unpack("3i", probe.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[0]
probe.close()
helpers = [int(pid) for pid in subprocess.run(["pgrep", "-P", str(server)], capture_output=True, text=True).stdout.split()]
assert helpers, "the server has no helpers"

client = socket.socket(socket.AF_UNIX)
client.connect(path)
client.settimeout(30)
client.sendall(proto.encode_control({"type": "hello", "protocol": proto.PROTOCOL_VERSION}))

# A connection that has its own views only cannot end the server.
own = connection("stop-own", True)
refused = own.ask({"type": "shut_down"})
assert refused == {"type": "error", "request": 1,
                   "message": "shut_down is not for a connection that has its own views only"}, refused
assert everything.ask({"type": "request_views"})["type"] == "views"

# The connection that asks is answered, and then the stream of every connection ends.
answer = everything.ask({"type": "shut_down"})
assert answer == {"type": "done", "request": everything.next_request - 1}, answer
assert rest(everything.sock) == [] and rest(own.sock) == []
told = [message["type"] for message in rest(client)]
assert "welcome" in told and "replaced" not in told, told

# Nothing listens any more, and the processes are gone.
deadline = time.monotonic() + 30
while time.monotonic() < deadline and (os.path.exists(path) or any(map(running, [server, *helpers]))):
    time.sleep(0.1)
assert not os.path.exists(path), "the socket is still there"
left = [pid for pid in [server, *helpers] if running(pid)]
assert not left, f"processes of the server still run: {left}"

print("control-stop: ok")
