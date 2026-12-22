"""The network requests of a view, as request_network tells them (protocol section 6.10).

Usage: control-network.py SOCKET, with no client connected to the server on SOCKET.
"""

import base64
import gzip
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

MIB = 1 << 20
# NB: The server keeps the first MiB of a body.  This one has a character of two bytes across that place.
ACCENTS = "a" + "\u00e9" * 600000

PAGE = """<!DOCTYPE html><title>Network</title>
<link rel=stylesheet href="/style.css">
<script src="/app.js"></script>
<img src="/pixel.png" width=1 height=1>
<iframe src="/inner?name=same" width=100 height=50></iframe>
<iframe src="http://localhost:PORT/inner?name=other" width=100 height=50></iframe>
<script>
window.results = [];
const note = (name, value) => results.push(name + ":" + value);
async function run() {
  await fetch("/api/data").then(r => r.json()).then(j => note("data", j.ok));
  await fetch("/api/save", {method: "POST", headers: {"Content-Type": "application/json", "X-Token": "t1"},
                            body: JSON.stringify({id: 7})}).then(r => r.text()).then(t => note("save", t));
  await fetch("/redirect").then(r => r.text()).then(t => note("redirect", t));
  await fetch("/gzip").then(r => r.text()).then(t => note("gzip", t.length));
  await fetch("/big").then(r => r.arrayBuffer()).then(b => note("big", b.byteLength));
  await fetch("/accents").then(r => r.text()).then(t => note("accents", t.length));
  await fetch("/binary").then(r => r.arrayBuffer()).then(b => note("binary", b.byteLength));
  await fetch("/missing").then(r => note("missing", r.status));
  // NB: The cache of the server may take a moment to have the first answer.
  for (let tries = 0; tries < 100; ++tries) {
    await fetch("/etag").then(r => r.text());
    if (await fetch("/etag-asked").then(r => r.text()) === "yes")
      break;
    await new Promise(resolve => setTimeout(resolve, 50));
  }
  note("etag", 1);
  await fetch("http://127.0.0.1:CLOSED/closed").catch(e => note("closed", e.name));
  await new Promise(resolve => {
    const request = new XMLHttpRequest();
    request.open("GET", "/api/data?xhr");
    request.onload = () => { note("xhr", request.status); resolve(); };
    request.send();
  });
  fetch("/slow").catch(() => 0);
  note("end", 1);
}
run();
</script>
"""

# A page that asks for many small answers, then for more bytes than the server keeps.
SECOND = """<!DOCTYPE html><title>Second</title>
<script>
window.results = [];
async function run() {
  for (let batch = 0; batch < 101; ++batch)
    await Promise.all([...Array(10).keys()].map(n => fetch("/tiny?n=" + (batch * 10 + n)).then(r => r.text())));
  for (let n = 0; n < 40; ++n)
    await fetch("/mib?n=" + n).then(r => r.arrayBuffer());
  results.push("second:1");
}
run();
</script>
"""

PLAIN = """<!DOCTYPE html><title>Plain</title>
<script>
window.results = [];
fetch("/api/save", {method: "POST", body: "secret"}).then(r => r.text()).then(() => results.push("plain:1"));
</script>
"""


LOGIN = """<!DOCTYPE html><title>Login</title>
<form method=post action="/session"><input name=user value=me><button id=go>Go</button></form>"""

HOME = """<!DOCTYPE html><title>Home</title><style>a, button { display: block }</style>
<a id=file href="/file">file</a>
<button id=frame onclick="document.body.append(Object.assign(document.createElement('iframe'), {src: '/slow'}))">f</button>
<iframe src="/leaf?same" width=50 height=20></iframe>
<iframe src="http://localhost:PORT/leaf?other" width=50 height=20></iframe>"""


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def answer(self, body, kind="text/html", status=200, headers=()):
        try:
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            for name, value in headers:
                self.send_header(name, value)
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/session":
            self.answer(b"", status=303, headers=[("Location", "/home"), ("Set-Cookie", "id=1; HttpOnly")])
            return
        self.answer(b"saved " + body, "text/plain", headers=[("X-Saved", "yes")])

    def do_GET(self):
        route, _, query = self.path.partition("?")
        if route == "/":
            self.answer(PAGE.replace("PORT", port).replace("CLOSED", closed).encode())
        elif route == "/second":
            self.answer(SECOND.encode())
        elif route == "/plain":
            self.answer(PLAIN.encode())
        elif route == "/inner":
            self.answer(f"<!DOCTYPE html><script>fetch('/api/data?{query}')</script>".encode())
        elif route == "/login":
            self.answer(LOGIN.encode(), headers=[("Content-Security-Policy", "img-src 'self'")])
        elif route == "/home":
            self.answer(HOME.replace("PORT", port).encode())
        elif route == "/leaf":
            self.answer(b"<!DOCTYPE html>leaf")
        elif route == "/refuses":
            self.answer(b"<!DOCTYPE html>secret", headers=[("X-Frame-Options", "DENY")])
        elif route == "/refusing":
            self.answer(b"<!DOCTYPE html><iframe src='/refuses'></iframe>")
        elif route == "/file":
            self.answer(b"x" * 100, "application/octet-stream", headers=[("Content-Disposition", "attachment")])
        elif route == "/style.css":
            self.answer(b"body { color: black }", "text/css")
        elif route == "/app.js":
            self.answer(b"window.app = 1;", "text/javascript")
        elif route == "/pixel.png":
            self.answer(b"\x89PNG\r\n\x1a\n" + bytes(range(256)), "image/png")
        elif route == "/api/data":
            self.answer(b'{"ok": true}', "application/json; charset=utf-8", headers=[("Cache-Control", "no-store")])
        elif route == "/redirect":
            self.answer(b"", status=302, headers=[("Location", "/api/data?redirected")])
        elif route == "/gzip":
            self.answer(gzip.compress(b"hello " * 100), "text/plain", headers=[("Content-Encoding", "gzip")])
        elif route == "/big":
            self.answer(b"0123456789abcdef" * (100 * 1024), "text/plain")
        elif route == "/accents":
            self.answer(ACCENTS.encode(), "text/plain; charset=utf-8")
        elif route == "/binary":
            self.answer(bytes(range(256)) * 4, "application/octet-stream")
        elif route == "/etag":
            fresh = self.headers.get("If-None-Match") == '"v1"'
            asked.extend([True] if fresh else [])
            self.answer(b"" if fresh else b"etag body", "text/plain", status=304 if fresh else 200,
                        headers=[("ETag", '"v1"'), ("Cache-Control", "no-cache")])
        elif route == "/etag-asked":
            self.answer(b"yes" if asked else b"no", "text/plain", headers=[("Cache-Control", "no-store")])
        elif route == "/tiny":
            self.answer(b"t", "text/plain", headers=[("Cache-Control", "no-store")])
        elif route == "/mib":
            self.answer(b"m" * MIB, "text/plain", headers=[("Cache-Control", "no-store")])
        elif route == "/slow":
            time.sleep(20)
            self.answer(b"late", "text/plain")
        else:
            self.answer(b"gone", "text/plain", status=404)


# Whether the server asked if what it has of /etag still holds.
asked = []

# A port that nothing listens on.
probe = socket.socket()
probe.bind(("127.0.0.1", 0))
closed = str(probe.getsockname()[1])
probe.close()

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
port = str(server.server_address[1])
site = f"http://127.0.0.1:{port}"

control = proto.ControlConnection(path, "control-network.py", True)
control.sock.settimeout(60)
assert {"network_requests", "network_documents"} <= set(control.welcome["features"]), control.welcome
view = control.ask({"type": "create_view", "url": site + "/", "width": 300, "height": 200})["view"]


def ask(connection=control, of=None, **fields):
    return connection.ask({"type": "request_network", "view": view if of is None else of, **fields})


def requests(connection=control, of=None, **fields):
    answer = ask(connection, of, **fields)
    assert answer["type"] == "network_requests", answer
    return answer


def one(number, connection=control, of=None):
    """Return request NUMBER with what the server keeps of its headers and bodies."""
    answer = requests(connection, of, id=number)
    assert len(answer["requests"]) == 1 and (answer["total"], answer["dropped"]) == (1, 0), answer
    assert answer["requests"][0]["id"] == number, answer
    return answer["requests"][0]


def message(**fields):
    answer = ask(**fields)
    assert answer["type"] == "error", answer
    return answer["message"]


def finished(wanted, connection=control, of=None):
    """Wait until the script of the page has noted WANTED."""
    for _ in range(600):
        answer = connection.ask({"type": "eval", "view": view if of is None else of,
                                 "source": "window.results ? results.join(' ') : ''"})
        if wanted in answer.get("value", "").split():
            return answer["value"]
        time.sleep(0.1)
    raise AssertionError(f"the page did not get to {wanted}: {answer}")


assert control.ask({"type": "wait_for_load", "view": view})["type"] == "done"
noted = finished("end:1")
assert noted.split() == ["data:true", 'save:saved', '{"id":7}', "redirect:{\"ok\":", "true}", "gzip:600", "big:1638400",
                         f"accents:{len(ACCENTS)}", "binary:1024", "missing:404", "etag:1", "closed:TypeError",
                         "xhr:200", "end:1"], noted

# The list: the requests of the page and of its frame in the same process, in the order they began.
for _ in range(100):
    if any(each["url"] == site + "/slow" for each in requests()["requests"]):
        break
    time.sleep(0.1)
before = int(time.time() * 1000)
answer = requests()
listed = answer["requests"]
assert [each["id"] for each in listed] == list(range(1, len(listed) + 1)), listed
assert (answer["next"], answer["total"], answer["dropped"]) == (len(listed), len(listed), 0), answer
assert listed[0]["url"] == site + "/" and listed[0]["page"] == "about:blank", listed[0]
assert all("page" not in each for each in listed[1:]), listed
assert all(before - 60000 < each["time"] <= before + 1000 for each in listed), listed


def found(route, method="GET", initiator=...):
    """Return the one request for ROUTE that the list has, of INITIATOR when one is given."""
    matches = [each for each in listed if each["url"] in (site + route, f"http://127.0.0.1:{closed}{route}")
               and each["method"] == method and initiator in (..., each.get("initiator"))]
    assert len(matches) == 1, (route, matches, listed)
    return matches[0]


def over(entry, **fields):
    """Check that ENTRY is a request that is over, with FIELDS and nothing else beside its id, time and duration."""
    rest = {name: value for name, value in entry.items() if name not in ("id", "time", "duration")}
    assert rest == fields and entry["duration"] >= 0, (entry, fields)


over(found("/style.css"), method="GET", url=site + "/style.css", initiator="css", status=200, mime="text/css", size=21)
over(found("/app.js"), method="GET", url=site + "/app.js", initiator="script", status=200, mime="text/javascript",
     size=15)
# NB: The parser asks for the image ahead of its element, which may ask again.
pixels = [each for each in listed if each["url"] == site + "/pixel.png"]
assert pixels and all((each["mime"], each["size"]) == ("image/png", 264) for each in pixels), listed
over(found("/api/data"), method="GET", url=site + "/api/data", initiator="fetch", status=200,
     mime="application/json", size=12)
over(found("/api/save", "POST"), method="POST", url=site + "/api/save", initiator="fetch", status=200,
     mime="text/plain", size=14)
over(found("/api/data?xhr"), method="GET", url=site + "/api/data?xhr", initiator="xmlhttprequest", status=200,
     mime="application/json", size=12)
over(found("/missing"), method="GET", url=site + "/missing", initiator="fetch", status=404, mime="text/plain", size=4)
# Each step of a redirect is a request.
over(found("/redirect"), method="GET", url=site + "/redirect", initiator="fetch", status=302, mime="text/html", size=0)
assert found("/api/data?redirected")["id"] > found("/redirect")["id"], listed
# The size is that of the body as the page gets it.
assert found("/gzip")["size"] == 600 and found("/big")["size"] == 1638400, listed
# One that got no answer says why, and one that has not ended is pending.
over(found("/closed"), method="GET", url=f"http://127.0.0.1:{closed}/closed", initiator="fetch", size=0,
     error="Unable to connect")
slow = found("/slow")
assert slow == {"id": slow["id"], "method": "GET", "url": site + "/slow", "initiator": "fetch", "time": slow["time"],
                "pending": True}, slow
# An answer that the server asked about and still had is told as the page gets it.
again = [each for each in listed if each["url"] == site + "/etag"]
assert len(again) >= 2 and "cache" not in again[0], again
over(again[-1], method="GET", url=site + "/etag", initiator="fetch", status=200, mime="text/plain", cache="validated",
     size=9)
assert one(again[-1]["id"])["body"] == "etag body"
# The frame of the same site is in the process of the page, that of the other site is not: only its document is
# among the requests.
assert found("/api/data?name=same")["status"] == 200, listed
assert [each["url"] for each in listed if "name=other" in each["url"]] == [f"http://localhost:{port}/inner?name=other"]
assert sorted(each["url"] for each in listed if "document" in each) == sorted(
    (site + "/", site + "/inner?name=same", f"http://localhost:{port}/inner?name=other")), listed

# since and limit, as for the console.
assert requests(since=answer["next"])["requests"] == [] and requests(since=answer["next"])["total"] == 0
some = requests(since=3, limit=2)
assert [each["id"] for each in some["requests"]] == [len(listed) - 1, len(listed)], some
assert (some["next"], some["total"], some["dropped"]) == (len(listed), len(listed) - 3, 0), some

# One request, with its headers and bodies.
save = one(found("/api/save", "POST")["id"])
assert save["reason"] == "OK" and save["request_body"] == '{"id":7}' and save["body"] == 'saved {"id":7}', save
assert ["Content-Type", "application/json"] in save["request_headers"] and ["X-Token", "t1"] in save["request_headers"]
assert ["X-Saved", "yes"] in save["response_headers"], save
assert {name: save[name] for name in found("/api/save", "POST")} == found("/api/save", "POST"), save
assert one(found("/gzip")["id"])["body"] == "hello " * 100
binary = one(found("/binary")["id"])
assert "body" not in binary and base64.b64decode(binary["body_base64"]) == bytes(range(256)) * 4, binary
big = one(found("/big")["id"])
assert big["body"] == ("0123456789abcdef" * (100 * 1024))[:MIB] and big["body_cut"] is True and big["size"] == 1638400
# A body that is cut within a character is still text.
accents = one(found("/accents")["id"])
assert accents["body"] == ACCENTS[:1 + (MIB - 1) // 2] and accents["body_cut"] is True, len(accents.get("body", ""))
assert "body_cut" not in save and "request_body_cut" not in save, save
redirect = one(found("/redirect")["id"])
assert ["Location", "/api/data?redirected"] in redirect["response_headers"] and redirect["reason"] == "Found"
assert "body" not in redirect and "body_base64" not in redirect, redirect
refused = one(found("/closed")["id"])
assert "response_headers" not in refused and "status" not in refused and refused["request_headers"], refused
waiting = one(slow["id"])
assert waiting["pending"] is True and waiting["request_headers"] and "response_headers" not in waiting, waiting

# What is no request, and what the message needs.
assert message(id=0) == "the view has had no request 0"
assert message(id=len(listed) + 1) == f"the view has had no request {len(listed) + 1}"
needs = "request_network needs a whole number for id, or whole numbers for since and limit, and a limit of at least 1"
for fields in ({"id": 1, "limit": 2}, {"id": 1, "since": 0}, {"id": "1"}, {"limit": 0}, {"since": "x"}, {"since": -1}):
    assert message(**fields) == needs, fields
assert ask(of=99)["message"] == "unknown view"

# The requests stay when the view shows another page, and tell which page they were of.
first_count = len(listed)
assert control.ask({"type": "load", "view": view, "url": site + "/plain"})["type"] == "done"
finished("plain:1")
both = requests()["requests"]
assert len(both) == first_count + 2 and all(each["page"] == site + "/" for each in both[1:first_count + 1]), both
assert both[first_count]["url"] == site + "/plain" and both[first_count]["document"] is True, both[first_count]
assert both[-1]["url"] == site + "/api/save" and "page" not in both[-1], both[-1]
assert one(1)["page"] == "about:blank" and one(1)["body"].startswith("<!DOCTYPE html><title>Network"), one(1)
first_count += 2
assert control.ask({"type": "load", "view": view, "url": site + "/second"})["type"] == "done"
finished("second:1")

# The server keeps the latest 1000 requests of a view.
answer = requests(limit=1000)
count = answer["next"]
assert count >= first_count + 1010 + 40 and len(answer["requests"]) == 1000, (count, len(answer["requests"]))
assert (answer["total"], answer["dropped"]) == (1000, count - 1000), answer
assert answer["requests"][0]["id"] == count - 999 and "page" not in answer["requests"][-1], answer["requests"][0]
assert message(id=1) == "request 1 is no longer kept"
assert requests(since=count - 5)["total"] == 5 and requests(since=count - 5)["dropped"] == 0

# It keeps 32 MiB for a view: the headers and bodies of the oldest requests make room for those of the latest.
mibs = [each for each in answer["requests"] if "/mib?n=" in each["url"]]
assert len(mibs) == 40 and all(each["size"] == MIB and each["status"] == 200 for each in mibs), mibs
oldest, latest = one(mibs[0]["id"]), one(mibs[-1]["id"])
assert latest["body"] == "m" * MIB and "body_cut" not in latest and latest["request_headers"], latest.keys()
assert not {"body", "request_headers", "response_headers"} & set(oldest), oldest.keys()
kept = [each["id"] for each in mibs if "body" in one(each["id"])]
assert kept == [each["id"] for each in mibs[-len(kept):]] and 29 <= len(kept) <= 31, kept

# A view that no control connection made: its requests are listed, without their headers and bodies.
client = socket.socket(socket.AF_UNIX)
client.connect(path)
client.settimeout(30)
client.sendall(proto.encode_control({"type": "hello", "protocol": proto.PROTOCOL_VERSION}))
client.sendall(proto.encode_control({"type": "create_view", "request": 1, "url": site + "/plain",
                                     "width": 200, "height": 100}))
reader, users = proto.RecordReader(), None
while users is None:
    for kind, payload in reader.feed(client.recv(1 << 20)):
        if kind == proto.KIND_CONTROL and json.loads(payload)["type"] == "view_created":
            users = json.loads(payload)["view"]
client.sendall(proto.encode_control({"type": "set_visibility", "view": users, "visible": False}))
everything = proto.ControlConnection(path, "control-network-all")
everything.sock.settimeout(30)
assert ask(of=users)["message"] == "unknown view"
finished("plain:1", everything, users)
plain = requests(everything, users)["requests"]
assert len(plain) == 1 and plain[0]["method"] == "POST" and plain[0]["status"] == 200, plain
assert one(1, everything, users) == {**plain[0], "reason": "OK"}, one(1, everything, users)
everything.ask({"type": "close_view", "view": users})
everything.close()
client.close()

control.ask({"type": "close_view", "view": view})

# The requests for documents: a login that leads on, from its form to the page and the frames of that.
view = control.ask({"type": "create_view", "url": site + "/login", "width": 300, "height": 200})["view"]


def act(**fields):
    answer = control.ask({"view": view, **fields})
    assert answer["type"] == "done", answer
    return answer


def documents(count, since=0):
    """Return the requests after SINCE once there are COUNT and all are over."""
    for _ in range(100):
        got = requests(since=since)["requests"]
        if len(got) >= count and not any("pending" in each for each in got):
            break
        time.sleep(0.05)
    assert len(got) == count and all(each["document"] is True for each in got), got
    return got


act(type="wait_for_load")
over(documents(1)[0], method="GET", url=site + "/login", document=True, page="about:blank", status=200, mime="text/html",
     size=len(LOGIN))
assert ["Content-Security-Policy", "img-src 'self'"] in one(1)["response_headers"] and one(1)["body"] == LOGIN, one(1)
act(type="click", selector="#go")
steps = documents(5)
over(steps[1], method="POST", url=site + "/session", document=True, page=site + "/login", status=303, mime="text/html",
     size=0)
session = one(2)
assert session["request_body"] == "user=me" and ["Set-Cookie", "id=1; HttpOnly"] in session["response_headers"], session
assert ["Location", "/home"] in session["response_headers"] and "body" not in session, session
home = HOME.replace("PORT", port)
over(steps[2], method="GET", url=site + "/home", document=True, page=site + "/login", status=200, mime="text/html",
     size=len(home))
leaves = {each["url"]: each for each in steps[3:]}
for url in (site + "/leaf?same", f"http://localhost:{port}/leaf?other"):
    over(leaves[url], method="GET", url=url, initiator="iframe", document=True, status=200, mime="text/html", size=19)
    assert one(leaves[url]["id"])["body"] == "<!DOCTYPE html>leaf", leaves[url]
# A click does not wait for the document of a frame as for what a script asks for.
began = time.monotonic()
assert "settled" not in act(type="click", selector="#frame") and time.monotonic() - began < 2
frame = requests(since=5)["requests"]
assert [(each["url"], each["initiator"], each["pending"]) for each in frame] == [(site + "/slow", "iframe", True)], frame
# What became a download has no end.
assert act(type="click", selector="#file")["downloads"], "no download"
file = requests(since=6)["requests"]
assert [(each["url"], each["status"], each["pending"]) for each in file] == [(site + "/file", 200, True)], file
# A page of another site comes from another process, which goes on with the request.  One that is not there has a
# request that failed, and what is not asked of the network has none.
act(type="load", url=f"http://localhost:{port}/leaf")
over(documents(1, 7)[0], method="GET", url=f"http://localhost:{port}/leaf", document=True, page=site + "/home", status=200,
     mime="text/html", size=19)
control.ask({"type": "load", "view": view, "url": f"http://127.0.0.1:{closed}/closed"})
refused = documents(1, 8)[0]
assert refused["error"] == "Unable to connect" and "status" not in refused, refused
act(type="load", url="data:text/html,here")
assert requests()["next"] == 9, requests(since=9)
# One that is given up has no end, and does not keep the next one from its own.
act(type="load", url=site + "/slow")
for _ in range(100):
    if requests()["next"] == 10:
        break
    time.sleep(0.05)
act(type="load", url=site + "/leaf")
act(type="wait_for_load")
last = requests(since=9)["requests"]
assert [(each["url"], each.get("pending")) for each in last] == [(site + "/slow", True), (site + "/leaf", None)], last

# A frame that may not show its document has a request that failed.
act(type="load", url=site + "/refusing")
act(type="wait_for_load")
denied = one(documents(2, 11)[1]["id"])
assert denied["url"] == site + "/refuses" and denied["status"] == 200 and denied["error"] and "body" not in denied, denied
assert ["X-Frame-Options", "DENY"] in denied["response_headers"], denied

control.ask({"type": "close_view", "view": view})
control.close()
print("control-network: ok")
