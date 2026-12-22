"""The user name and the password of HTTP authentication (protocol section 7).

Usage: authentication.py SOCKET PASSWORD, with no client connected to the server on SOCKET.  Every
directory of the site is a realm of its own, which takes the user ada with PASSWORD.  What the
pages download goes to the directory of SOCKET.
"""

import base64
import http.server
import json
import os
import socket
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path, password = sys.argv[1:]
PAGES = {
    "/open": "<!DOCTYPE html><title>Open</title>",
    "/frames": "<!DOCTYPE html><title>Frames</title><iframe src='http://localhost:PORT/framed/in'></iframe>",
    "/windows": "<!DOCTYPE html><title>Windows</title><a target=_blank href='/file/in'>file</a>"
                "<button onclick=\"opened = window.open('/window/in')\">open</button>",
    "/images": "<!DOCTYPE html><title>Images</title><img src='http://localhost:PORT/image/other'>",
}


class Handler(http.server.BaseHTTPRequestHandler):
    wbufsize = -1

    def log_message(self, *_args):
        pass

    def do_GET(self):
        given = self.headers.get("Authorization", "")
        wanted = "Basic " + base64.b64encode(f"ada:{password}".encode()).decode()
        status = 200 if self.path in PAGES or given == wanted else 401
        page = PAGES.get(self.path, f"<!DOCTYPE html><title>{'Secret' if status == 200 else 'Denied'}</title>")
        body = page.replace("PORT", port).encode()
        self.send_response(status)
        if status == 401:
            self.send_header("WWW-Authenticate", f'Basic realm="{self.path.split("/")[1]}", charset="UTF-8"')
        self.send_header("Content-Type", "text/html")
        if self.path.startswith("/file/"):
            self.send_header("Content-Disposition", 'attachment; filename="file.bin"')
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
port = str(server.server_address[1])
site, other_site = f"http://127.0.0.1:{port}", f"http://localhost:{port}"


class Client:
    def __init__(self, **hello):
        self.reader = proto.RecordReader()
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.socket.settimeout(0.05)
        self.messages, self.states, self.requests = [], {}, 0
        self.send(type="hello", protocol=proto.PROTOCOL_VERSION, download_directory=os.path.dirname(path), **hello)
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
                header, _ = proto.FrameHeader.parse(payload)
                self.send(type="frame_ack", view=header.view, seq=header.seq)
                continue
            message = json.loads(payload)
            if message["type"] == "state":
                self.states[message["view"]] = message
            else:
                self.messages.append(message)

    def waits_for(self, kind, **fields):
        """Return the first message of KIND with FIELDS and forget it."""
        deadline = time.monotonic() + 15
        while True:
            for message in self.messages:
                if message["type"] == kind and all(message.get(name) == value for name, value in fields.items()):
                    self.messages.remove(message)
                    return message
            assert time.monotonic() < deadline, (kind, fields, self.messages[-5:], self.states)
            self.hear()

    def ask(self, kind, answer, **fields):
        self.requests += 1
        self.send(type=kind, request=self.requests, **fields)
        return self.waits_for(answer, request=self.requests)

    def state_becomes(self, view, **wanted):
        deadline = time.monotonic() + 10
        while any(self.states.get(view, {}).get(name) != value for name, value in wanted.items()):
            assert time.monotonic() < deadline, (wanted, self.states.get(view))
            self.hear()

    def is_not_asked(self):
        """Wait for what the server may have on the way, and check that no question is in it."""
        self.ask("request_views", "views")
        assert not [message for message in self.messages if message["type"] == "authentication"], self.messages

    def open(self, url, **fields):
        return self.ask("create_view", "view_created", url=url, width=300, height=200, dpr=1, **fields)["view"]

    def load(self, view, url):
        self.send(type="load", view=view, url=url)

    def answers(self, question, **credentials):
        self.send(type="authentication_closed", view=question["view"], id=question["id"], **credentials)

    def signs_in(self, question):
        self.answers(question, username="ada", password=password)


# A client that does not say that it asks is not asked.
client = Client()
assert "authentication" in client.features, client.features
view = client.open(site + "/silent/in")
client.state_becomes(view, title="Denied", loading=False, covered=None)
client.is_not_asked()
client.socket.close()

# The page that the view has is covered while the one that it goes to asks.  A wrong password leads to another
# question, and the right one to the page and to all others of its directory.
client = Client(authentication=True, popups=True)
client.load(view, site + "/open")
client.state_becomes(view, title="Open", loading=False)
client.load(view, site + "/one/in")
question = client.waits_for("authentication", view=view)
assert {**question, "id": 0} == {"type": "authentication", "view": view, "id": 0, "origin": site, "secure": True,
                                 "cross_site": False}, question
client.state_becomes(view, url=site + "/one/in", covered=True)
client.answers(question, username="ada", password="wrong")
again = client.waits_for("authentication", view=view)
assert again["id"] != question["id"], (question, again)
# An answer to a question that is gone, and one of another kind, do nothing.
client.signs_in(question)
client.send(type="external_url_closed", view=view, id=again["id"], open=True)
client.state_becomes(view, covered=True)
client.signs_in(again)
client.state_becomes(view, title="Secret", loading=False, covered=None)
client.load(view, site + "/one/other")
client.state_becomes(view, url=site + "/one/other", title="Secret", loading=False, covered=None)
client.is_not_asked()

# Without a user name or a password the page is the one that came with the 401.
for given in ({}, {"username": None, "password": None}, {"username": "ada"}):
    client.load(view, site + "/two/in")
    client.answers(client.waits_for("authentication", view=view), **given)
    client.state_becomes(view, url=site + "/two/in", title="Denied", loading=False, covered=None)

# What a page requests asks too, one question after the other, and covers nothing.
client.load(view, site + "/open")
client.state_becomes(view, title="Open", loading=False, covered=None)
client.ask("eval", "eval_result", view=view, source="got = {}; for (const name of ['three', 'four']) "
           "fetch(`/${name}/in`).then(response => { got[name] = response.status; }); 0")
first = client.waits_for("authentication", view=view)
assert first["origin"] == site and first["cross_site"] is False
client.is_not_asked()
client.answers(first)
client.signs_in(client.waits_for("authentication", view=view))
deadline = time.monotonic() + 10
while len(got := client.ask("eval", "eval_result", view=view, source="got")["value"]) < 2:
    assert time.monotonic() < deadline, got
assert sorted(got.values()) == [200, 401], got
assert "covered" not in client.states[view]

# A frame of another site says so, and an image of another origin does not ask.
client.load(view, site + "/frames")
question = client.waits_for("authentication", view=view)
assert question["origin"] == other_site and question["cross_site"] is True, question
client.signs_in(question)
client.state_becomes(view, title="Frames", loading=False, covered=None)
client.load(view, site + "/images")
client.state_becomes(view, title="Images", loading=False)
client.is_not_asked()

# A window that a page opens asks too.  One whose page turns out to be a download closes with the answer, whichever
# that is, and one that its opener closes takes its question along.
client.load(view, site + "/windows")
client.state_becomes(view, title="Windows", loading=False)
for answer in (client.answers, client.signs_in):
    client.ask("click", "done", view=view, selector="a")
    window = client.waits_for("view_created", opener=view)["view"]
    answer(client.waits_for("authentication", view=window))
    client.waits_for("view_closed", view=window)
client.ask("click", "done", view=view, selector="button")
window = client.waits_for("view_created", opener=view)["view"]
question = client.waits_for("authentication", view=window)
client.ask("eval", "eval_result", view=view, source="opened.close()")
client.waits_for("request_cancelled", view=window, id=question["id"])
client.waits_for("view_closed", view=window)

# A navigation to elsewhere withdraws the question.
client.load(view, site + "/five/in")
question = client.waits_for("authentication", view=view)
client.load(view, site + "/open")
client.waits_for("request_cancelled", view=view, id=question["id"])
client.state_becomes(view, url=site + "/open", title="Open", loading=False, covered=None)

# A question outlasts the client.  The next one is asked, or the page gets the 401 if that one does not ask.
client.load(view, site + "/five/in")
question = client.waits_for("authentication", view=view)
client.socket.close()
client = Client(authentication=True, popups=True)
assert client.waits_for("authentication", view=view) == question
client.state_becomes(view, covered=True)
client.socket.close()
client = Client()
client.state_becomes(view, url=site + "/five/in", title="Denied", loading=False, covered=None)
client.is_not_asked()
client.socket.close()

# A private view has a session of its own.
client = Client(authentication=True, popups=True)
private = client.open(site + "/one/in", private=True)
client.signs_in(client.waits_for("authentication", view=private))
client.state_becomes(private, title="Secret", loading=False)

# A program's page asks nobody while the client does not show it.  The URL can have what the program knows, and the
# session keeps that.
control = proto.ControlConnection(path, "authentication.py", True)
control.sock.settimeout(30)


def loads(url):
    control.ask({"type": "load", "view": programs, "url": url})
    answer = control.ask({"type": "wait_for_load", "view": programs})
    assert "pickers" not in answer, answer
    return answer["status"]


programs = control.ask({"type": "create_view", "url": site + "/open"})["view"]
assert loads(site + "/six/in") == 401
assert loads(f"http://ada:wrong@127.0.0.1:{port}/six/in") == 401
assert loads(f"http://ada:{password}@127.0.0.1:{port}/six/in") == 200
assert loads(site + "/six/other") == 200
visited = client.ask("request_browsing_history", "browsing_history", limit=2)["entries"]
assert visited == [{"url": f"{site}/six/{name}", "title": "Secret"} for name in ("other", "in")], visited
client.is_not_asked()
refused = control.ask({"type": "authentication_closed", "view": programs, "id": 1})
assert refused["message"] == "not a message for a control connection: authentication_closed", refused

# The client that shows it is asked, until it hides it again.
client.send(type="set_visibility", view=programs, visible=True)
control.ask({"type": "load", "view": programs, "url": site + "/seven/in"})
question = client.waits_for("authentication", view=programs)
client.send(type="set_visibility", view=programs, visible=False)
client.waits_for("request_cancelled", view=programs, id=question["id"])
assert control.ask({"type": "wait_for_load", "view": programs})["status"] == 401

# It ends with the client too, as the program cannot answer it.
client.send(type="set_visibility", view=programs, visible=True)
control.ask({"type": "load", "view": programs, "url": site + "/nine/in"})
client.waits_for("authentication", view=programs)
client.socket.close()
assert control.ask({"type": "wait_for_load", "view": programs}).get("status") == 401
client = Client(authentication=True, popups=True)
client.is_not_asked()

control.ask({"type": "close_view", "view": programs})
control.close()
# A view can be closed while it asks.
client.load(view, site + "/eight/in")
question = client.waits_for("authentication", view=view)
client.send(type="close_view", view=view)
client.waits_for("request_cancelled", view=view, id=question["id"])
client.waits_for("view_closed", view=view)
client.send(type="close_view", view=private)
client.waits_for("view_closed", view=private)
client.socket.close()
print("authentication: ok")
