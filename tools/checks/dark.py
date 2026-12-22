"""The scheme of the client (protocol section 3) and force dark mode (section 6).

Usage: dark.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import json
import os
import socket
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

SCRIPT = """<script>
dark = () => matchMedia('(prefers-color-scheme: dark)').matches;
first = dark();
changes = [];
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', event => changes.push(event.matches));
if (parent != window) parent.postMessage(first, '*');
frame_first = null;
addEventListener('message', event => { frame_first = event.data; });
</script>"""
PAGES = {
    "/": "<!DOCTYPE html><title>Styled</title><style>html { background: #f0e0d0 }"
         "@media (prefers-color-scheme: dark) { html { background: #102030 } }</style>" + SCRIPT
         + "<iframe src='http://localhost:PORT/leaf' width=50 height=20></iframe>",
    "/leaf": "<!DOCTYPE html><title>Leaf</title>" + SCRIPT,
    "/white": "<!DOCTYPE html><title>White</title><style>html { background: #ffffff }</style>white" + SCRIPT,
}


class Handler(http.server.BaseHTTPRequestHandler):
    wbufsize = -1

    def log_message(self, *_args):
        pass

    def do_GET(self):
        page = PAGES.get(self.path)
        body = (page or "gone").replace("PORT", port).encode()
        self.send_response(200 if page else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
port = str(server.server_address[1])
site, other_site = f"http://127.0.0.1:{port}", f"http://localhost:{port}"


class Client:
    """A client that shows every view and keeps what it is told."""

    def __init__(self):
        self.reader = proto.RecordReader()
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.socket.settimeout(0.05)
        self.messages, self.backgrounds, self.corners, self.requests = [], {}, {}, 0
        self.send(type="hello", protocol=proto.PROTOCOL_VERSION)
        self.features = self.waits_for("welcome")["features"]

    def send(self, **message):
        self.socket.sendall(proto.encode_control(message))

    def hear(self):
        try:
            data = self.socket.recv(1 << 20)
        except TimeoutError:
            return
        assert data, "the server closed the connection"
        for kind, payload in self.reader.feed(data):
            if kind == proto.KIND_FRAME:
                header, pixels = proto.FrameHeader.parse(payload)
                if (header.damage_x, header.damage_y) == (0, 0):
                    self.corners[header.view] = bytes(pixels[2::-1]).hex()
                self.send(type="frame_ack", view=header.view, seq=header.seq)
                continue
            message = json.loads(payload)
            if message["type"] == "background_color":
                self.backgrounds.setdefault(message["view"], []).append(message["rgb"])
            self.messages.append(message)

    def waits_for(self, kind, **fields):
        """Return the first message of KIND with FIELDS and forget it."""
        deadline = time.monotonic() + 15
        while True:
            for message in self.messages:
                if message["type"] == kind and all(message.get(name) == value for name, value in fields.items()):
                    self.messages.remove(message)
                    return message
            assert time.monotonic() < deadline, (kind, fields, self.messages[-5:])
            self.hear()

    def ask(self, kind, answer, **fields):
        self.requests += 1
        self.send(type=kind, request=self.requests, **fields)
        return self.waits_for(answer, request=self.requests)

    def value(self, source, view):
        return self.ask("eval", "eval_result", view=view, source=source)["value"]

    def becomes(self, wanted, get, what=""):
        deadline = time.monotonic() + 10
        while (got := get()) != wanted:
            assert time.monotonic() < deadline, (what, got, wanted)
            self.hear()

    def is_drawn_dark(self, view):
        return max(bytes.fromhex(self.corners.get(view, "ffffff"))) < 0x40

    def background_becomes(self, color, view):
        self.becomes(color, lambda: self.backgrounds.get(view, [None])[-1], f"background of {view}")

    def open(self, url, **fields):
        view = self.ask("create_view", "view_created", url=url, width=300, height=200, dpr=1, **fields)["view"]
        self.waits_for("load_finished", view=view, url=url)
        return view

    def load(self, url, view):
        self.send(type="load", view=view, url=url)
        self.waits_for("load_finished", view=view, url=url)

    def toggle(self, scope, view):
        """Switch force dark mode and return what holds then for all sites and for the site of VIEW."""
        answer = self.ask("toggle_force_dark", "force_dark", view=view, scope=scope)
        return answer["all"], answer.get("site"), answer["host"]


client = Client()
assert {"color_scheme", "force_dark"} <= set(client.features), client.features

# Without a word of the client pages are light.  A scheme that is none changes nothing.
styled = client.open(site + "/")
assert client.value("dark()", styled) is False
client.background_becomes("#f0e0d0", styled)
client.send(type="set_color_scheme", color_scheme="blue")
assert client.waits_for("error")["message"] == "set_color_scheme needs color_scheme light or dark"
assert client.value("dark()", styled) is False

# Open pages and their frames follow, and hear of it once, as do pages and views that come later.
client.becomes(False, lambda: client.value("frame_first", styled), "the frame")
for _ in range(2):
    client.send(type="set_color_scheme", color_scheme="dark")
assert client.value("dark()", styled) is True
client.background_becomes("#102030", styled)
client.becomes([True], lambda: client.value("changes", styled), "changes")
client.load(other_site + "/", styled)
assert client.value("first", styled) is True
client.load(site + "/", styled)
assert client.value("first", styled) is True
client.becomes(True, lambda: client.value("frame_first", styled), "the frame")
white, private = client.open(site + "/white"), client.open(site + "/leaf", private=True)
assert client.value("first", white) is True and client.value("first", private) is True
settings = client.open("about:settings")
assert client.value("matchMedia('(prefers-color-scheme: dark)').matches", settings) is True
client.send(type="close_view", view=settings)
# A page that has no dark design stays as it is, and so does the margin around it.
client.background_becomes("#ffffff", white)

# A program's page follows too, and what the program sets goes first.
control = proto.ControlConnection(path, "dark.py", True)
control.sock.settimeout(30)
programs = control.ask({"type": "create_view", "url": site + "/leaf"})["view"]
control.ask({"type": "wait_for_load", "view": programs})


def programs_value(source):
    return control.ask({"type": "eval", "view": programs, "source": source})["value"]


assert programs_value("first") is True
control.ask({"type": "set_media_features", "view": programs, "color_scheme": "light"})
assert programs_value("dark()") is False
control.ask({"type": "set_media_features", "view": programs, "color_scheme": None})
assert programs_value("dark()") is True
for kind in ("set_color_scheme", "toggle_force_dark"):
    refused = control.ask({"type": kind, "view": programs, "color_scheme": "light", "scope": "all"})
    assert refused["message"] == f"not a message for a control connection: {kind}", refused

# The scheme stays when the client goes away, until the next one says another.
client.socket.close()
assert programs_value("dark()") is True
client = Client()
assert client.value("dark()", styled) is True
client.send(type="set_color_scheme", color_scheme="light")
assert client.value("dark()", styled) is False
assert programs_value("dark()") is False
client.background_becomes("#f0e0d0", styled)
control.ask({"type": "close_view", "view": programs})

# Force dark mode for all sites darkens an open page that has no dark design, and tells pages dark.
host, other_host = "127.0.0.1", "localhost"
client.becomes("ffffff", lambda: client.corners.get(white), "a page without a dark design")
assert client.toggle("all", white) == (True, None, host)
client.becomes(True, lambda: client.value("dark()", styled), "forced")
client.becomes(True, lambda: client.is_drawn_dark(white), "the picture of a page forced dark")
# A site takes the other, and gives up its own setting when that comes to the same.
assert client.toggle("site", white) == (True, False, host)
client.becomes("ffffff", lambda: client.corners.get(white), "a page not forced dark any more")
client.becomes(False, lambda: client.value("dark()", styled), "forced")
client.load(other_site + "/white", white)
assert client.value("first", white) is True
assert client.toggle("site", styled) == (True, None, host)
assert client.toggle("site", styled) == (True, False, host)
# With its own setting a site keeps that.
assert client.toggle("all", white) == (False, None, other_host)
assert client.toggle("site", styled) == (False, True, host)
# A private view has its own settings over these.
assert client.toggle("site", private) == (False, False, host)
assert client.value("dark()", styled) is True and client.value("dark()", private) is False
assert client.toggle("site", private) == (False, True, host)
assert client.toggle("site", styled) == (False, None, host)
client.becomes(False, lambda: client.value("dark()", private), "forced")

# What it needs.
assert client.ask("toggle_force_dark", "error", view=white)["message"] == "toggle_force_dark needs scope all or site"
assert client.ask("toggle_force_dark", "error", view=99, scope="all")["message"] == "unknown view"
client.send(type="load", view=white, url="about:blank")
client.waits_for("load_finished", view=white, url="about:blank")
assert client.ask("toggle_force_dark", "error", view=white, scope="site")["message"] == "the page has no site"

for view in (styled, white, private):
    client.send(type="close_view", view=view)
    client.waits_for("view_closed", view=view)
client.socket.close()
control.close()
print("dark: ok")
