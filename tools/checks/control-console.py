"""The console messages of a view, as request_console tells them and answers count them (protocol section 6.8).

Among them are the resources that a page asked for and did not get.

Usage: control-console.py SOCKET, with no client connected to the server on SOCKET.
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

PAGE = b"""<!DOCTYPE html><title>Console</title>
<script src="/thrower.js"></script>
<script>
console.log('logged', {a: 1});
console.warn('warned');
console.error('an error', 42);
console.info('informed');
console.debug('debugged');
console.assert(false, 'asserted');
function tracer() { console.trace('traced'); }
tracer();
Promise.reject(new TypeError('rejected'));
</script>
<button id=throw onclick="nope()">throw</button>
<a id=next href="/next">next</a>
"""
# A page that does not get what it asks for.  REFUSED is a port that nothing listens on.  The elements after the
# first script are those that the parser asks for ahead, and a cache may keep the answer for /cached-missing.js.
BROKEN = b"""<!DOCTYPE html><title>Broken</title>
<link rel=stylesheet href="/missing.css">
<script src="/missing.js"></script>
<script src="http://127.0.0.1:REFUSED/refused.js"></script>
<img src="/missing.png">
<script src="/cached-missing.js"></script>
<img src="/moved.png">
<script src="/cut.js"></script>
<script>fetch('/missing.json').then(response => console.info('fetch status', response.status));</script>
"""
RESOURCES = {
    "/": ("text/html", PAGE),
    "/framed": ("text/html", b"<!DOCTYPE html><title>Framed</title><iframe src='/missing-frame'></iframe>"
                             b"<img src='/missing-beside-a-frame.png'>"),
    "/cut.js": ("text/javascript", b"console.log('cut');"),
    "/slower": ("text/plain", b"late"),
    "/thrower.js": ("text/javascript", b"function inner() {\n  throw new RangeError('from a file');\n}\ninner();\n"),
    "/next": ("text/html", b"<!DOCTYPE html><title>Next</title><script>console.log('next page')</script>"),
}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path in ("/slow", "/slower"):
            time.sleep(0.5 if self.path == "/slow" else 1)
        kind, body = RESOURCES.get(self.path, ("text/plain", b""))
        if self.path == "/trouble":
            self.send_response(500, "Mock Trouble")
        elif self.path == "/moved.png":
            self.send_response(302)
            self.send_header("Location", "/missing-target.png")
        else:
            self.send_response(200 if self.path in RESOURCES else 404)
        if self.path == "/cached-missing.js":
            self.send_header("Cache-Control", "max-age=600")
        self.send_header("Content-Type", kind)
        # The answer for /cut.js ends before its body does.
        self.send_header("Content-Length", str(len(body) + 100 * (self.path == "/cut.js")))
        try:
            self.end_headers()
            self.wfile.write(body)
        except OSError:
            # The page gave the request up.
            pass

    do_POST = do_GET


class Client:
    """The client, which acknowledges no frame."""

    def __init__(self):
        self.reader = proto.RecordReader()
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(30)
        self.sock.connect(path)
        self.send({"type": "hello", "protocol": proto.PROTOCOL_VERSION, "client": "control-console.py",
                   "viewport": {"width": 400, "height": 300, "dpr": 1.0}, "encodings": ["raw"], "shm": False})
        self.messages = []
        assert self.next("welcome")

    def send(self, message):
        self.sock.sendall(proto.encode_control(message))

    def next(self, kind):
        """Return the next message of the type KIND."""
        while True:
            while self.messages:
                if (message := self.messages.pop(0))["type"] == kind:
                    return message
            self.messages = [json.loads(payload) for record, payload in self.reader.feed(self.sock.recv(1 << 20))
                             if record == proto.KIND_CONTROL]


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
port = server.server_address[1]
site = f"http://127.0.0.1:{port}"
with socket.socket() as unused:
    unused.bind(("127.0.0.1", 0))
    refused = f"http://127.0.0.1:{unused.getsockname()[1]}"
    RESOURCES["/broken"] = ("text/html", BROKEN.replace(b"REFUSED", refused.rpartition(":")[2].encode()))

control = proto.ControlConnection(path, "control-console.py")
control.sock.settimeout(30)
assert "console_messages" in control.welcome["features"], control.welcome
began = int(time.time() * 1000)
created = control.ask({"type": "create_view", "width": 400, "height": 300})
view = created["view"]
assert created["errors"] == 0, created


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def console(**fields):
    answer = ask("request_console", **fields)
    assert answer["type"] == "console_messages", answer
    return answer


def console_with(count, **fields):
    """Return the console once the view has had COUNT messages."""
    deadline = time.monotonic() + 10
    while (answer := console(**fields))["next"] < count and time.monotonic() < deadline:
        time.sleep(0.05)
    assert answer["next"] == count, answer
    return answer


answer = console()
assert (answer["messages"], answer["next"], answer["total"], answer["dropped"]) == ([], 0, 0, 0), answer
assert ask("load", url=site + "/")["type"] == "done"
assert ask("wait_for_load")["type"] == "done"

# What the page output while it loaded, with the place of what was thrown and traced.  The rejection is reported
# after the scripts have run.
answer = console_with(9)
messages = answer["messages"]
assert [(m["level"], m["text"]) for m in messages[:8]] == [
    ("error", "RangeError: from a file"), ("log", 'logged Object {"a": 1}'), ("warn", "warned"),
    ("error", "an error 42"), ("info", "informed"), ("debug", "debugged"), ("error", "Assertion failed: asserted"),
    ("trace", "traced")], messages
assert (messages[8]["level"], messages[8]["text"]) == ("error", "TypeError: rejected"), messages
assert all("url" not in m and began <= m["time"] <= time.time() * 1000 + 1 for m in messages), messages
assert (messages[0]["file"], messages[0]["line"]) == (site + "/thrower.js", 2) and messages[0]["column"] > 0, messages
assert (messages[7]["file"], messages[7]["line"]) == (site + "/", 10), messages
assert (messages[8]["file"], messages[8]["line"]) == (site + "/", 12), messages
assert all("file" not in m and "line" not in m and "column" not in m for m in messages[1:7]), messages
assert (answer["total"], answer["dropped"], answer["errors"]) == (9, 0, 4), answer

# An error that a click led to is counted in the answer to the click, and is all that came since.
clicked = ask("click", selector="#throw")
assert (clicked["type"], clicked["errors"]) == ("done", 5), clicked
answer = console(since=answer["next"])
# The script of an event handler attribute has no file.
assert [(m["level"], m["text"], m.get("file"), m.get("line")) for m in answer["messages"]] == [
    ("error", "ReferenceError: 'nope' is not defined", None, None)], answer
assert (answer["next"], answer["total"], answer["dropped"]) == (10, 1, 0), answer
# So is what the script of an eval throws, whose place is in that script.
assert ask("eval", source="1")["errors"] == 5
thrown = ask("eval", source="1;\nthrow new Error('from an eval')")
assert (thrown["type"], thrown["errors"]) == ("error", 6), thrown

# The latest of them, and none after the last.
answer = console(limit=2)
assert [(m["text"], m.get("file"), m.get("line")) for m in answer["messages"]] == [
    ("ReferenceError: 'nope' is not defined", None, None), ("Error: from an eval", "(eval)", 2)], answer
assert (answer["next"], answer["total"]) == (11, 11), answer
answer = console(since=9, limit=1)
assert [m["text"] for m in answer["messages"]] == ["Error: from an eval"] and answer["total"] == 2, answer
for since in (11, 500, 2 ** 64 - 1):
    answer = console(since=since)
    assert (answer["messages"], answer["next"], answer["total"], answer["dropped"]) == ([], 11, 0, 0), answer
assert len(console(limit=2 ** 64 - 1)["messages"]) == 11

# They stay when the view shows another page, also one of another site in another process, and have the URL of theirs.
assert ask("click", selector="#next")["type"] == "done"
console_with(12)
assert ask("load", url=f"http://localhost:{port}/next")["type"] == "done"
assert ask("wait_for_load")["type"] == "done"
answer = console_with(13)
assert [(m["text"], m.get("url")) for m in answer["messages"][-3:]] == [
    ("Error: from an eval", site + "/"), ("next page", site + "/next"), ("next page", None)], answer
assert answer["errors"] == 6, answer

# The server keeps the latest 1000 of a view.
assert ask("eval", source="for (let i = 0; i < 1100; ++i) console.log('message', i); 1")["value"] == 1
answer = console_with(1113)
assert (answer["total"], answer["dropped"], len(answer["messages"])) == (1000, 113, 100), answer
assert answer["messages"][-1]["text"] == "message 1099" and answer["messages"][0]["text"] == "message 1000", answer
answer = console(since=13, limit=1000)
assert (answer["total"], answer["dropped"], len(answer["messages"])) == (1000, 100, 1000), answer
assert answer["messages"][0]["text"] == "message 100", answer
answer = console(since=1111, limit=5)
assert [m["text"] for m in answer["messages"]] == ["message 1098", "message 1099"] and answer["dropped"] == 0, answer

# And fewer when they are long: at most 4 MiB.
assert ask("eval", source="for (let i = 0; i < 600; ++i) console.log('x'.repeat(8000) + i); 1")["value"] == 1
answer = console_with(1713)
long = console(limit=1000)["messages"]
assert 400 < len(long) == answer["total"] < 600 and answer["dropped"] == 1713 - len(long), answer
assert all(m["text"].startswith("xxx") for m in long) and long[-1]["text"].endswith("x599"), long[-1]
assert sum(len(m["text"]) for m in long) <= 4 << 20

# What is no number of a message.
for fields in ({"limit": 0}, {"limit": "all"}, {"since": -1}, {"since": 1.5}, {"since": None}, {"since": 2 ** 64}):
    answer = ask("request_console", **fields)
    assert answer["type"] == "error" and "whole numbers" in answer["message"], answer
assert control.ask({"type": "request_console", "view": 99})["message"] == "unknown view"

# The messages of another view are its own.
other = control.ask({"type": "create_view", "width": 400, "height": 300})["view"]
answer = control.ask({"type": "request_console", "view": other})
assert (answer["messages"], answer["next"], answer["errors"]) == ([], 0, 0), answer
views = {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}
assert (views[view]["errors"], views[other]["errors"]) == (6, 0), views

# What a page asked for and did not get is an error, with the request and how it ended: once for each, also when
# the parser asked ahead of the element, and with the URL that a redirect led to.  Those of its elements are counted
# when the load has ended.
assert "console_load_errors" in control.welcome["features"], control.welcome
missing = [f"GET {site}/missing.css 404 (Not Found)", f"GET {site}/missing.js 404 (Not Found)",
           f"GET {refused}/refused.js failed: Unable to connect", f"GET {site}/missing.png 404 (Not Found)",
           f"GET {site}/cached-missing.js 404 (Not Found)", f"GET {site}/missing-target.png 404 (Not Found)",
           f"GET {site}/cut.js failed: Connection was closed before entire response was received"]
assert ask("load", url=site + "/broken")["type"] == "done"
loaded = ask("wait_for_load")
assert (loaded["type"], loaded["status"]) == ("done", 200) and loaded["errors"] in (13, 14), loaded
answer = console_with(1722, limit=9)
assert sorted((m["level"], m["text"]) for m in answer["messages"]) == sorted(
    [("error", text) for text in missing + [f"GET {site}/missing.json 404 (Not Found)"]]
    + [("info", "fetch status 404")]), answer
assert all("url" not in m and "file" not in m for m in answer["messages"]) and answer["errors"] == 14, answer
# The method and the reason are those of the request and of its answer.
assert ask("eval", source="fetch('/trouble', {method: 'POST'}).then(response => response.status)")["value"] == 500
assert console_with(1723, limit=1)["messages"][0]["text"] == f"POST {site}/trouble 500 (Mock Trouble)"
# A request that the page gave up while the server had it is none, also when its answer would have come by now.
assert ask("eval", source="const gone = new AbortController(); fetch('/slow', {signal: gone.signal}).catch(() => 0);"
                          " fetch('/next').then(() => gone.abort());"
                          " fetch('/slower').then(() => fetch('/after')).then(response => response.status)"
           )["value"] == 404
assert [m["text"] for m in console_with(1724, since=1723)["messages"]] == [f"GET {site}/after 404 (Not Found)"]
# Neither is the page of the view, whose answer says how its load ended, nor that of a frame.
assert ask("load", url=site + "/gone")["type"] in ("done", "error")
loaded = ask("wait_for_load")
assert (loaded["type"], loaded.get("load_error"), loaded["errors"]) == (
    "error", "HTTP error: 404 Not Found", 16), loaded
assert ask("load", url=site + "/framed")["type"] == "done"
assert (loaded := ask("wait_for_load"))["errors"] == 17, loaded
assert [m["text"] for m in console_with(1725, since=1724)["messages"]] == [
    f"GET {site}/missing-beside-a-frame.png 404 (Not Found)"]
views = {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}
assert (views[view]["errors"], views[other]["errors"]) == (17, 0), views
assert control.ask({"type": "load_html", "view": other, "html": "<title>Other</title>"})["type"] == "done"
assert control.ask({"type": "wait_for_load", "view": other})["type"] == "done"


def log(text):
    assert control.ask({"type": "eval", "view": other, "source": f"console.log('{text}'); 1"})["value"] == 1


def shown():
    return next(v for v in control.ask({"type": "request_views"})["views"] if v["view"] == other)["visible"]


# A client gets them once it turns its console on, and those that come while no client is there when the next one
# has connected, each once.
log("before a client")
client = Client()
client.send({"type": "set_visibility", "view": other, "visible": True})
client.send({"type": "set_console", "view": other, "enabled": True})
assert client.next("console")["text"] == "before a client"
log("with a client")
assert client.next("console")["text"] == "with a client"
assert control.ask({"type": "eval", "view": other,
                    "source": f"new Image().src = '{site}/missing-later.png'; 1"})["value"] == 1
told = client.next("console")
assert (told["level"], told["text"]) == ("error", f"GET {site}/missing-later.png 404 (Not Found)"), told
assert shown()
client.sock.close()
while shown():
    time.sleep(0.05)
log("without a client")
client = Client()
told = client.next("console")
assert (told["view"], told["level"], told["text"]) == (other, "log", "without a client"), told
client.send({"type": "set_console", "view": other, "enabled": False})
client.sock.close()
assert control.ask({"type": "request_console", "view": other})["next"] == 4

assert control.ask({"type": "close_view", "view": other})["type"] == "done"
assert ask("close_view")["type"] == "done"
control.close()
server.shutdown()
