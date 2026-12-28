"""Private views (protocol section 3): a session of their own, also for the windows that their pages open, which
ends with them, and no history.

Usage: control-private.py SOCKET, with no client connected to the server on SOCKET, which saves downloads.
"""

import http.server
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]
PAGE = (
    "<!DOCTYPE html><title>Private</title><a id=window target=_blank href='/opened'>window</a>"
    "<a id=slow download href='/slow.bin' onclick='setTimeout(work, 300)'>slow</a>"
    "<script>function work() { const end = Date.now() + 1500; while (Date.now() < end); }</script>"
)
# The second half of the download comes once this is set.
release = threading.Event()
# The response to the download of a link comes once this is set.
respond = threading.Event()
asked = threading.Event()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/private.bin":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="private.bin"')
            self.send_header("Content-Length", "2048")
            self.end_headers()
            self.wfile.write(b"a" * 1024)
            self.wfile.flush()
            release.wait(30)
            self.wfile.write(b"b" * 1024)
            return
        if self.path == "/slow.bin":
            asked.set()
            respond.wait(30)
        # The cookies that the site is sent, or a page.
        cookies = self.path == "/cookie"
        body = (self.headers.get("Cookie", "") if cookies else PAGE).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain" if cookies else "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"

control = proto.ControlConnection(path, "private")
control.sock.settimeout(30)
assert "private_views" in control.welcome["features"], control.welcome


def views():
    return {view["view"]: view for view in control.ask({"type": "request_views"})["views"]}


def opened(url, private):
    created = control.ask({"type": "create_view", "url": url, **({"private": True} if private else {})})
    assert created["type"] == "view_created" and created.get("private") is (True if private else None), created
    assert control.ask({"type": "wait_for_load", "view": created["view"]})["type"] == "done"
    return created["view"]


def downloads():
    return {download["name"]: download for download in control.ask({"type": "request_downloads"})["downloads"]}


def until(condition, what):
    deadline = time.monotonic() + 15
    while not condition():
        assert time.monotonic() < deadline, what()
        time.sleep(0.05)


def cookies(view):
    """Return the cookies of the page of VIEW as its script has them and as the site is sent them."""
    source = "fetch('/cookie').then(response => response.text()).then(sent => [document.cookie, sent])"
    return control.ask({"type": "eval", "view": view, "source": source})["value"]


normal = opened(f"{site}/normal", False)
private = opened(f"{site}/private", True)
assert "private" not in views()[normal] and views()[private]["private"] is True, views()

# Each has cookies of its own.
control.ask({"type": "eval", "view": normal, "source": "document.cookie = 'who=normal'"})
control.ask({"type": "eval", "view": private, "source": "document.cookie = 'who=private'"})
assert cookies(normal) == ["who=normal", "who=normal"], cookies(normal)
assert cookies(private) == ["who=private", "who=private"], cookies(private)

# A window that the private page opens is private, with the cookies of that page.
window = control.ask({"type": "click", "view": private, "selector": "#window"})["opened"][0]
assert views()[window]["private"] is True and views()[window]["opener"] == private, views()[window]
assert control.ask({"type": "wait_for_load", "view": window})["type"] == "done"
assert cookies(window) == ["who=private", "who=private"], cookies(window)

# The history has the page that is not private, and none of the others.
history = control.ask({"type": "request_browsing_history", "limit": 2000})["entries"]
urls = [entry["url"] for entry in history]
assert f"{site}/normal" in urls, urls
assert not [url for url in urls if url in (f"{site}/private", f"{site}/opened")], urls

# The private session ends with its last view once the downloads of its pages are over, and the next private view
# has a new one.
assert control.ask({"type": "load", "view": private, "url": f"{site}/private.bin"})["type"] == "done"
until(lambda: downloads().get("private.bin", {}).get("status") == "in_progress", downloads)
saved = downloads()["private.bin"]["path"]
for view in (window, private):
    assert control.ask({"type": "close_view", "view": view})["type"] == "done"
# NB: The processes of the pages end after their views, and the session is to outlast them too.
time.sleep(2)
later = opened(f"{site}/later", True)
assert cookies(later) == ["who=private", "who=private"], cookies(later)
assert control.ask({"type": "close_view", "view": later})["type"] == "done"
time.sleep(2)
assert downloads()["private.bin"]["status"] == "in_progress", downloads()
release.set()
# NB: The session forgets its downloads as it ends.
until(lambda: "private.bin" not in downloads(), downloads)
assert os.path.getsize(saved) == 2048, saved
again = opened(f"{site}/again", True)
assert cookies(again) == ["", ""], cookies(again)
assert cookies(normal) == ["who=normal", "who=normal"], cookies(normal)

# A download that waits for its response when the session ends does not begin after it.
assert control.ask({"type": "click", "view": again, "selector": "#slow"})["type"] == "done"
assert asked.wait(10)
# NB: The process of the page is at work and outlasts its view, so the response comes before the process is gone.
time.sleep(0.5)
assert control.ask({"type": "close_view", "view": again})["type"] == "done"
respond.set()
time.sleep(2)
assert "slow.bin" not in downloads(), downloads()
assert control.ask({"type": "close_view", "view": normal})["type"] == "done"
print("control-private: ok")
