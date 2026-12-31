"""Content blocking as toggle_content_blocking switches it (protocol section 6).

Usage: blocking.py SOCKET CONFIG_DIRECTORY, with no client connected to the server on SOCKET, whose profile is new and
kept under CONFIG_DIRECTORY, or blocking.py SOCKET --disabled for a server with --disable-content-blocker.
"""

import http.server
import json
import os
import pathlib
import socket
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path, config = sys.argv[1:]

PAGE = "<!DOCTYPE html><title>Ads</title><script>ad = false</script><script src=/ad.js></script><p id=banner>Buy</p>"
list_requests = []


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        body, kind = {"/": (PAGE, "text/html"), "/ad.js": ("ad = true", "text/javascript"),
                      "/list": ("/ad.js\n###banner\n", "text/plain")}.get(self.path, (None, "text/plain"))
        if self.path == "/list":
            list_requests.append(self.path)
            # The first download fails, so the list is chosen but not there.
            body = body if len(list_requests) > 1 else None
        self.send_response(200 if body else 500)
        self.send_header("Content-Type", kind)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body or "")))
        self.end_headers()
        self.wfile.write((body or "").encode())


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
port = server.server_address[1]
site, other_site = f"http://127.0.0.1:{port}/", f"http://localhost:{port}/"


class Client:
    def __init__(self):
        self.reader, self.messages, self.requests = proto.RecordReader(), [], 0
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.socket.settimeout(0.05)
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
                header, _pixels = proto.FrameHeader.parse(payload)
                self.send(type="frame_ack", view=header.view, seq=header.seq)
            else:
                self.messages.append(json.loads(payload))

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

    def open(self, url, **fields):
        view = self.ask("create_view", "view_created", url=url, width=300, height=200, dpr=1, **fields)["view"]
        self.waits_for("load_finished", view=view, url=url)
        return view

    def shows_ads(self, url, view):
        """Load URL and return whether its script ran and whether its banner shows."""
        self.messages = [message for message in self.messages if message["type"] != "load_finished"]
        self.send(type="load", view=view, url=url)
        self.waits_for("load_finished", view=view, url=url)
        return self.value("[ad, banner.checkVisibility()]", view)

    def toggle(self, scope, view):
        answer = self.ask("toggle_content_blocking", "content_blocking", view=view, scope=scope)
        return answer["all"], answer.get("site"), answer["host"], answer["filters"]

    def refusal(self, **fields):
        return self.ask("toggle_content_blocking", "error", **fields)["message"]


client = Client()
assert "content_blocking" in client.features, client.features
page = client.open(site)
if config == "--disabled":
    assert "--disable-content-blocker" in client.refusal(view=page, scope="all")
    assert client.toggle("site", page) == (False, True, "127.0.0.1", False)
    print("blocking --disabled: ok")
    sys.exit()

# It is off in a new profile, which leaves nothing to switch for a site.
host, other_host = "127.0.0.1", "localhost"
assert client.toggle("site", page) == (False, True, host, False)
assert client.shows_ads(site, page) == [True, True]

# A list that is chosen and not there is downloaded when blocking is switched on.
settings = client.open("about:settings")
client.value(f"ladybird.sendMessage('addCustomContentBlockerSubscription', '{site}list'); 0", settings)
deadline = time.monotonic() + 10
while not list_requests:
    assert time.monotonic() < deadline, "the list was not asked for"
    client.hear()
assert client.toggle("all", settings) == (True, None, "", False)
while not client.toggle("all", page)[3]:
    assert time.monotonic() < deadline, ("the list did not load", list_requests)
    time.sleep(0.1)
if not client.toggle("all", page)[0]:
    client.toggle("all", page)
assert client.shows_ads(site, page) == [False, False]

# An exception is for its site alone, and stays when blocking goes off and on.
assert client.toggle("site", page) == (True, False, host, True)
assert client.shows_ads(site, page) == [True, True]
assert client.shows_ads(other_site, page) == [False, False]
assert client.toggle("all", page) == (False, True, other_host, True)
assert client.shows_ads(other_site, page) == [True, True]
assert client.shows_ads(site, page) == [True, True]
assert client.toggle("site", page) == (False, False, host, True)
assert client.toggle("all", page) == (True, False, host, True)
assert client.shows_ads(site, page) == [True, True]
assert client.toggle("site", page) == (True, True, host, True)
assert client.shows_ads(site, page) == [False, False]

# A private page is blocked as the others are, and its site does not get into the profile.
private = client.open(other_site, private=True)
assert client.value("ad", private) is False
assert client.refusal(view=private, scope="site") == "a private page has no content blocking setting for its site"
assert client.toggle("site", page) == (True, False, host, True)
disabled = [json.loads(file.read_text())["contentBlockers"]["disabledSites"]
            for file in pathlib.Path(config).rglob("Settings.json")]
assert disabled == [[host]], disabled

# What it needs.
assert client.refusal(view=page) == "toggle_content_blocking needs scope all or site"
assert client.refusal(view=99, scope="all") == "unknown view"
assert client.refusal(view=settings, scope="site") == "the page has no site"
control = proto.ControlConnection(path, "blocking.py", True)
control.sock.settimeout(30)
refused = control.ask({"type": "toggle_content_blocking", "view": page, "scope": "all"})
assert refused["message"] == "not a message for a control connection: toggle_content_blocking", refused
control.close()
print("blocking: ok")
