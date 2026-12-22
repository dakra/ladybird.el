"""What the pages of a view are told that the user prefers, for a control connection (protocol section 6.7).

Usage: control-media-features.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import json
import os
import socket
import struct
import sys
import tempfile
import threading
import time
import zlib

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

# Each page tells what it is told, when its script runs first and with each change after that.
SCRIPT = """<script>
queries = {color_scheme: ['prefers-color-scheme', 'light', 'dark'],
           contrast: ['prefers-contrast', 'more', 'less', 'no-preference'],
           reduced_motion: ['prefers-reduced-motion', 'reduce', 'no-preference']};
told = () => Object.fromEntries(Object.entries(queries).map(([name, [feature, ...values]]) =>
  [name, values.filter(value => matchMedia(`(${feature}: ${value})`).matches).join()]));
first = told();
changes = [];
dark = matchMedia('(prefers-color-scheme: dark)');
for (const [name, query] of [['color_scheme', '(prefers-color-scheme: dark)'], ['contrast', '(prefers-contrast: more)'],
                             ['reduced_motion', '(prefers-reduced-motion: reduce)']])
  matchMedia(query).addEventListener('change', event => {
    changes.push([name, event.matches]);
    tell();
  });
tell = () => { if (parent != window) parent.postMessage([location.search, told()], '*'); };
frames_told = {};
frames_first = {};
addEventListener('message', event => {
  frames_told[event.data[0]] = event.data[1];
  frames_first[event.data[0]] ??= event.data[1];
});
tell();
</script>"""
STYLED = """<!DOCTYPE html><title>Styled</title><style>
html { background: #f0e0d0 } @media (prefers-color-scheme: dark) { html { background: #102030 } }</style>"""
FRAMES = """<iframe src="/leaf?same" width=50 height=20></iframe>
<iframe src="http://localhost:PORT/leaf?other" width=50 height=20></iframe>"""
PAGES = {
    "/": STYLED + SCRIPT + "<button id=open onclick=\"window.open('/leaf?window')\">open</button>" + FRAMES,
    "/leaf": "<!DOCTYPE html><title>Leaf</title>" + SCRIPT,
    "/schemes": "<!DOCTYPE html><title>Schemes</title><style>html { color-scheme: light dark }</style>" + SCRIPT,
    "/white": "<!DOCTYPE html><title>White</title>white" + SCRIPT,
}


class Handler(http.server.BaseHTTPRequestHandler):
    wbufsize = -1

    def log_message(self, *_args):
        pass

    def do_GET(self):
        page = PAGES.get(self.path.partition("?")[0])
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


class Server6(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6


# A site that no process has hosted before a frame of it comes.
server6 = Server6(("::1", 0), Handler)
server6.daemon_threads = True
threading.Thread(target=server6.serve_forever, daemon=True).start()
third_site = f"http://[::1]:{server6.server_address[1]}"
site, other_site = f"http://127.0.0.1:{port}", f"http://localhost:{port}"

control = proto.ControlConnection(path, "control-media-features.py", True)
control.sock.settimeout(60)
assert "control_media_features" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "url": site + "/", "width": 300, "height": 200})["view"]


def ask(message, of=None, **fields):
    return control.ask({"type": message, "view": view if of is None else of, **fields})


def done(message, of=None, **fields):
    answer = ask(message, of, **fields)
    assert answer["type"] == "done", answer
    return answer


def features(of=None, **fields):
    """Set FIELDS and return the three that are set then."""
    answer = done("set_media_features", of, **fields)
    return [answer[name] for name in ("color_scheme", "contrast", "reduced_motion")]


def value(source, of=None):
    answer = ask("eval", of, source=source)
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def becomes(wanted, get, what=""):
    deadline = time.monotonic() + 10
    while (got := get()) != wanted:
        assert time.monotonic() < deadline, (what, got, wanted)
        time.sleep(0.02)


def load(url):
    done("load", url=url)
    done("wait_for_load")


def corner(kind="full"):
    """Return the color of the first pixel of a screenshot."""
    with tempfile.TemporaryDirectory() as directory:
        saved = ask("screenshot", kind=kind, path=os.path.join(directory, "page.png"))
        assert saved["type"] == "screenshot_saved", saved
        with open(saved["path"], "rb") as file:
            data = file.read()
    position, pixels = 8, b""
    while position < len(data):
        length, tag = struct.unpack_from(">I4s", data, position)
        if tag == b"IDAT":
            pixels += data[position + 8:position + 8 + length]
        position += length + 12
    # NB: The first pixel is the same with every filter of its line.
    return zlib.decompress(pixels)[1:4].hex()


done("wait_for_load")
servers = value("first")
assert servers["color_scheme"] in ("light", "dark"), servers
other_scheme = "light" if servers["color_scheme"] == "dark" else "dark"

# What the message needs.  An error changes nothing.
for fields, error in (
        ({}, "set_media_features needs a color_scheme, a contrast or a reduced_motion"),
        ({"color_scheme": "no-preference"}, "color_scheme is light, dark or null"),
        ({"color_scheme": other_scheme, "contrast": "high"}, "contrast is more, less, no-preference or null"),
        ({"contrast": "more", "reduced_motion": True}, "reduced_motion is reduce, no-preference or null")):
    assert ask("set_media_features", **fields)["message"] == error, fields
assert ask("set_media_features", 99, color_scheme="dark")["message"] == "unknown view"
assert value("told()") == servers

# Every value, for a script that asks right after the answer.
for name, values in (("color_scheme", ("light", "dark")), ("contrast", ("more", "less", "no-preference")),
                     ("reduced_motion", ("reduce", "no-preference"))):
    for each in values:
        assert done("set_media_features", **{name: each})[name] == each
        assert value("told()") == {**servers, name: each}, (name, each)
    assert done("set_media_features", **{name: None})[name] is None
    assert value("told()") == servers, name

# A field that is left out stays, and the page and its frames hear of each change once.
assert features(color_scheme="light", contrast="no-preference", reduced_motion="no-preference") == [
    "light", "no-preference", "no-preference"]
becomes(False, lambda: value("dark.matches"))
assert corner() == "f0e0d0"
value("changes.length = 0")
assert features(color_scheme="dark") == ["dark", "no-preference", "no-preference"]
assert corner() == "102030"
assert features(contrast="more", reduced_motion="reduce") == ["dark", "more", "reduce"]
wanted = {"color_scheme": "dark", "contrast": "more", "reduced_motion": "reduce"}
becomes([["color_scheme", True], ["contrast", True], ["reduced_motion", True]], lambda: value("changes"))
assert value("dark.matches") is True
becomes({"?same": wanted, "?other": wanted}, lambda: value("frames_told"))

# A frame that comes later is told so from the start, in a process of its own too, and the page hears of no change.
value("changes.length = 0; 1")
for late in (third_site + "/leaf?new", other_site + "/leaf?late"):
    value(f"document.body.append(Object.assign(document.createElement('iframe'), {{src: '{late}'}})); 1")
becomes([wanted] * 2, lambda: value("[frames_first['?new'], frames_first['?late']]"))
time.sleep(0.3)
assert value("changes") == [], value("changes")
assert corner() == "102030"

# A window that the page opens begins with what is set for its opener.
window, = done("click", selector="#open")["opened"]
done("wait_for_load", window)
assert value("first", window) == wanted
assert features(window, color_scheme="light") == ["light", "more", "reduce"]
assert value("told()")["color_scheme"] == "dark"
done("close_view", window)

# What is set stays for the pages that come later, from the same process or another.
for url in (site + "/leaf", other_site + "/leaf", site + "/"):
    load(url)
    assert value("first") == wanted, url
done("history", delta=-1)
assert value("first") == wanted

# A page without a media query goes by the schemes that it lists.
load(site + "/schemes")
dark = corner()
features(color_scheme="light")
light = corner()
assert light == "ffffff" and int(dark[:2], 16) < 0x40, (light, dark)

# A new view has the settings of the server, and null leads back to them.
new = control.ask({"type": "create_view", "url": site + "/leaf"})["view"]
done("wait_for_load", new)
assert value("first", new) == servers
done("close_view", new)
assert features(color_scheme=None, contrast=None, reduced_motion=None) == [None] * 3
assert value("told()") == servers

# A dialog is not in the way.
ask("eval", source="setTimeout(() => alert('up'), 0); 1")
becomes("alert", lambda: (control.ask({"type": "request_views"})["views"][0]["dialog"] or {}).get("kind"))
answer = done("set_media_features", color_scheme="dark")
done("dialog_closed", id=answer["dialog"]["id"], accepted=True)
assert value("told()")["color_scheme"] == "dark"

# A client that shows the view hears of the background that the page has, and its own view is left alone.
load(site + "/white")
features(color_scheme=None)
reader = proto.RecordReader()
client = socket.socket(socket.AF_UNIX)
client.connect(path)
client.settimeout(0.2)
backgrounds = []


def client_send(**message):
    client.sendall(proto.encode_control(message))


def hears(color):
    """Read what the client is sent until the background of the view is COLOR."""
    deadline = time.monotonic() + 10
    while backgrounds[-1:] != [color]:
        assert time.monotonic() < deadline, (backgrounds, color)
        hear(0.1)


def hear(seconds):
    """Read what the client is sent for SECONDS, and answer its frames."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            data = client.recv(1 << 20)
        except TimeoutError:
            continue
        for kind, payload in reader.feed(data):
            if kind == proto.KIND_FRAME:
                header, _ = proto.FrameHeader.parse(payload)
                client_send(type="frame_ack", view=header.view, seq=header.seq)
                continue
            message = json.loads(payload)
            if message["type"] == "background_color" and message["view"] == view:
                backgrounds.append(message["rgb"])
            elif message["type"] == "view_created":
                clients_own.append(message["view"])


clients_own = []
client_send(type="hello", protocol=proto.PROTOCOL_VERSION)
client_send(type="set_visibility", view=view, visible=True)
client_send(type="create_view", request=1, url=site + "/leaf", width=200, height=100, dpr=1)
hears("#ffffff")
features(color_scheme="dark")
hear(0.7)
assert backgrounds[-1] == "#ffffff", backgrounds
done("load", url=site + "/")
hears("#102030")
features(color_scheme="light")
hears("#f0e0d0")
becomes(1, lambda: hear(0.1) or len(clients_own))
everything = proto.ControlConnection(path, "control-media-features-all")
everything.sock.settimeout(30)
refused = everything.ask({"type": "set_media_features", "view": clients_own[0], "color_scheme": "dark"})
assert refused["message"] == "no control connection made the view, so its media features stay as they are", refused
everything.ask({"type": "close_view", "view": clients_own[0]})
everything.close()
client.close()

done("close_view")
control.close()
print("control-media-features: ok")
