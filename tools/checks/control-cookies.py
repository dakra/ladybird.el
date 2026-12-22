"""Reading and setting cookies on a control connection (protocol section 6.11).

Usage: control-cookies.py SOCKET OTHER, with a server on the socket SOCKET that was started with
--server-control-cookies and one on OTHER that was not, and no client connected to either.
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

path, other_path = sys.argv[1:]
LOGIN = ("sid=secret; HttpOnly; SameSite=Lax; Max-Age=3600", "pref=1; Path=/sub; SameSite=Strict", "seen=")
FRAMED = "framed=1; SameSite=None; Secure"
PAGE = "<!DOCTYPE html><title>Cookies</title><button onclick='opened = window.open(`about:blank`)'>open</button>"
# The cookies that the last request for each path sent.
last_sent = {}


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        last_sent[self.path] = self.headers.get("Cookie", "")
        # The cookies that the site is sent, or a page.
        echo = self.path.endswith("/cookie")
        page = PAGE + (f"<iframe src='http://127.0.0.1:{port}/framed'></iframe>" if self.path == "/frames" else "")
        body = (self.headers.get("Cookie", "") if echo else page).encode()
        self.send_response(200)
        for cookie in {"/login": LOGIN, "/framed": (FRAMED,)}.get(self.path, ()):
            self.send_header("Set-Cookie", cookie)
        self.send_header("Content-Type", "text/plain" if echo else "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()
site, other_site = f"http://127.0.0.1:{port}", f"http://localhost:{port}"

control = proto.ControlConnection(path, "cookies", True)
control.sock.settimeout(30)
assert "control_cookies" in control.welcome["features"], control.welcome


def done(message, view, **fields):
    answer = control.ask({"type": message, "view": view, **fields})
    assert answer["type"] == "done", answer
    return answer


def opened(url, private=False):
    view = control.ask({"type": "create_view", "url": url, "private": private})["view"]
    done("wait_for_load", view)
    return view


def value(view, source):
    answer = control.ask({"type": "eval", "view": view, "source": source})
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def sent(view, path="/cookie"):
    """Return the cookies that a request of the page of VIEW for PATH sends."""
    return sorted(value(view, f"fetch('{path}').then(answer => answer.text())").split("; "))


def cookies(view):
    answer = control.ask({"type": "request_cookies", "view": view})
    assert answer["type"] == "cookies", answer
    return sorted(answer["cookies"], key=lambda cookie: cookie["name"])


def set_cookies(view, *given):
    return done("set_cookies", view, cookies=list(given)).get("refused")


# What a site sets is read, also what it keeps from scripts.
page = opened(site + "/login")
had = cookies(page)
own = {"domain": "127.0.0.1", "host_only": True, "secure": False}
expires = had[2].pop("expires")
assert abs(expires / 1000 - time.time() - 3600) < 60, expires
assert had == [{"name": "pref", "value": "1", "path": "/sub", "http_only": False, "same_site": "strict", **own},
               {"name": "seen", "value": "", "path": "/", "http_only": False, **own},
               {"name": "sid", "value": "secret", "path": "/", "http_only": True, "same_site": "lax", **own}], had
had[2]["expires"] = expires

# The private session has cookies of its own, and takes those of the other as they are: the login is there then.
private = opened(site + "/", True)
assert cookies(private) == [] and sent(private) == [""]
assert set_cookies(private, *had) is None
assert cookies(private) == had, cookies(private)
assert sent(private) == ["seen=", "sid=secret"]
assert sent(private, "/sub/cookie") == ["pref=1", "seen=", "sid=secret"]
assert value(private, "document.cookie") == "seen="

# A time that is past removes a cookie, from this session only, and only the one with the same path.
assert set_cookies(private, {**had[2], "expires": 0}, {"name": "pref", "value": "", "expires": 1.5}) is None
assert cookies(private) == had[:2] and sent(private) == ["seen="] and cookies(page) == had

# A page that is open sees at once what is set for its host or for a parent domain of it.
below = opened(f"http://www.site.localhost:{port}/")
assert value(below, "document.cookie") == ""
assert set_cookies(below, {"name": "a", "value": "1"}, {"name": "b", "value": "2", "domain": "site.localhost"},
                   {"name": "c", "value": "3", "domain": "site.localhost", "host_only": True},
                   {"name": "d", "value": "4", "path": "/sub"}) is None
assert sorted(value(below, "document.cookie").split("; ")) == ["a=1", "b=2"] == sent(below)
assert set_cookies(below, {"name": "b", "value": "2", "domain": "site.localhost", "http_only": True}) is None
assert value(below, "document.cookie") == "a=1" and sent(below) == ["a=1", "b=2"]
assert [(cookie["domain"], cookie["host_only"]) for cookie in cookies(below) if cookie["name"] in "abc"] == [
    ("www.site.localhost", True), ("site.localhost", False), ("site.localhost", True)]

# So does a frame in a window that has no host of its own.
done("click", below, selector="button")
assert value(below, """new Promise(resolve => {
    frame = opened.document.createElement("iframe");
    frame.onload = () => resolve(frame.contentDocument.cookie);
    frame.src = location.origin + "/";
    opened.document.body.append(frame);
})""") == "a=1"
assert set_cookies(below, {"name": "a", "value": "5"}) is None
assert value(below, "frame.contentDocument.cookie") == "a=5" == value(below, "document.cookie")

# A cookie of a frame of another site has the site of the page.
frames = opened(other_site + "/frames")
framed = next(cookie for cookie in cookies(frames) if cookie["name"] == "framed")
assert (framed["partition"], framed["domain"], framed["same_site"]) == ("http://localhost", "127.0.0.1", "none"), framed
again = opened(other_site + "/frames", True)
assert set_cookies(again, {**framed, "value": "2"}) is None
assert [cookie["value"] for cookie in cookies(again) if cookie["name"] == "framed"] == ["2"], cookies(again)
done("reload", again)
done("wait_for_load", again)
assert "framed=2" in last_sent["/framed"].split("; "), last_sent

# What a Set-Cookie header could not set is refused, and the others are set.
before = cookies(page)
wrong = [{"name": "none", "value": "1", "same_site": "none"}, {"name": "__Host-a", "value": "1", "domain": "a.example"},
         {"name": "long", "value": "x" * 4093}, {"name": "", "value": ""}, {"name": "line", "value": "a\nb"},
         {"name": "host", "value": "1", "domain": "a.example/b"},
         {"name": "port", "value": "1", "domain": "a.example:80"},
         {"name": "path", "value": "1", "path": "sub"}, {"name": "header", "value": "1; Path=/"},
         {"name": "a=b", "value": "1"}]
right = [{"name": "__Host-b", "value": "1", "domain": "b.example", "host_only": True, "secure": True},
         {"name": "long", "value": "x" * 4092, "domain": ".B.example"},
         {"name": "dot", "value": "1", "domain": ".b.example", "host_only": True},
         {"name": "suffix", "value": "1", "domain": "co.uk"}, {"name": "v6", "value": "1", "domain": "[::1]"},
         {"name": "parameter", "value": "1", "domain": "b.example", "path": "/app;v=1"}]
refused = set_cookies(page, *wrong, *right)
assert refused == [{"name": cookie["name"], "domain": cookie.get("domain", "127.0.0.1")} for cookie in wrong], refused
new = [cookie for cookie in cookies(page) if cookie not in before]
assert [(cookie["name"], cookie["domain"], cookie["host_only"]) for cookie in new] == [
    ("__Host-b", "b.example", True), ("dot", "b.example", True), ("long", "b.example", False),
    ("parameter", "b.example", False), ("suffix", "co.uk", True), ("v6", "[::1]", False)], new
# All of them go back as they are.
had = cookies(page)
assert set_cookies(page, *({**cookie, "expires": 0} for cookie in had)) is None and cookies(page) == []
assert set_cookies(page, *had) is None and cookies(page) == had, cookies(page)

# After an error no cookie of the message is set.
before = cookies(page)
good = {"name": "good", "value": "1"}
for given in (None, {}, ["a=1"], [good, {"name": "a"}], [good, {**good, "value": 1}], [good, {**good, "expires": "0"}],
              [good, {**good, "same_site": "Lax"}], [good, {**good, "secure": 1}], [good, {**good, "domain": None}]):
    answer = control.ask({"type": "set_cookies", "view": page, "cookies": given})
    assert answer["type"] == "error" and "cookie" in answer["message"], (given, answer)
blank = opened("about:blank")
answer = control.ask({"type": "set_cookies", "view": blank, "cookies": [good]})
assert answer["type"] == "error" and "needs a domain" in answer["message"], answer
assert cookies(blank) == before

# The client has neither message.
client, reader = socket.socket(socket.AF_UNIX), proto.RecordReader()
client.settimeout(30)
client.connect(path)
for message in ({"type": "hello", "protocol": proto.PROTOCOL_VERSION},
                {"type": "request_cookies", "view": blank, "request": 1},
                {"type": "set_cookies", "view": page, "request": 2, "cookies": [good]},
                {"type": "eval", "view": page, "request": 3, "source": "1"}):
    client.sendall(proto.encode_control(message))
answers = []
while not any(answer.get("request") == 3 for answer in answers):
    data = client.recv(1 << 20)
    assert data, "the server closed the connection"
    answers += [json.loads(payload) for kind, payload in reader.feed(data) if kind == proto.KIND_CONTROL]
assert not [answer for answer in answers if answer["type"] == "cookies" or answer.get("request") in (1, 2)], answers
assert cookies(blank) == had
client.close()

# A dialog does not hold them up.
value(page, "setTimeout(() => alert('held'))")
deadline = time.monotonic() + 10
while not (dialog := control.ask({"type": "request_cookies", "view": page})["dialog"]):
    assert time.monotonic() < deadline, "no dialog"
    time.sleep(0.02)
assert set_cookies(page, good) is None and good["name"] in [cookie["name"] for cookie in cookies(page)]
done("dialog_closed", page, id=dialog["id"], accepted=True)
for view in (page, private, below, frames, again, blank):
    done("close_view", view)
control.close()

# A server that was started without the option has neither message.
control = proto.ControlConnection(other_path, "cookies", True)
control.sock.settimeout(30)
assert "control_cookies" not in control.welcome["features"], control.welcome
page = opened(site + "/login")
for message in ("request_cookies", "set_cookies"):
    answer = control.ask({"type": message, "view": page, "cookies": [good]})
    assert answer["type"] == "error" and "--server-control-cookies" in answer["message"], answer
assert "sid=secret" in sent(page) and "good=1" not in sent(page)
done("close_view", page)
print("control-cookies: ok")
