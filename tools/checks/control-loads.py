"""How a load ended, as wait_for_load, click and request_views tell it (protocol section 6.7).

Usage: control-loads.py SOCKET PAGES, with no client connected to the server on SOCKET; PAGES is the URL of the
pages directory.
"""

import http.server
import os
import socket
import sys
import threading

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path, pages = sys.argv[1:]
FAILED = "the page could not be loaded: "


class Handler(http.server.BaseHTTPRequestHandler):
    """/ is a page, /empty a 404 without a body and anything else a 404 with a page.  The pages link to LINK."""

    link = ""

    def log_message(self, *_):
        pass

    def do_GET(self):
        status = 200 if self.path == "/" else 404
        body = b"" if self.path == "/empty" else (
            f"<!DOCTYPE html><title>Status {status}</title><a id=link href='{self.link}'>link</a>".encode())
        self.send_response(status)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def unused_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
http_url = f"http://127.0.0.1:{server.server_address[1]}"
refused = f"http://127.0.0.1:{unused_port()}/"
Handler.link = refused

control = proto.ControlConnection(path, "control-loads.py")
control.sock.settimeout(30)
assert "load_result" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "width": 400, "height": 300})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def the_view():
    return next(v for v in control.ask({"type": "request_views"})["views"] if v["view"] == view)


def loaded(status, kind="load", **fields):
    """Load a page and expect it to have STATUS."""
    assert ask(kind, **fields)["type"] == "done"
    answer = ask("wait_for_load")
    assert answer["type"] == "done" and answer.get("status") == status, answer
    described = the_view()
    assert described.get("status") == status and "load_error" not in described, described


def failed(url, reason=None):
    """Load URL from a page that loaded and expect that it cannot be loaded, for REASON if that is given.
    Return the reason."""
    loaded(200, url=http_url + "/")
    assert ask("load", url=url)["type"] == "done"
    for _ in range(2):
        # The second one finds nothing loading, and the page that could not be loaded.
        answer = ask("wait_for_load")
        assert answer["type"] == "error" and answer["message"].startswith(FAILED), answer
    told = answer["message"][len(FAILED):]
    assert told and reason in (None, told), answer
    described = the_view()
    assert described["load_error"] == told and "status" not in described and described["url"] == url, described
    return told


# A view that has loaded nothing.
described = the_view()
assert "status" not in described and "load_error" not in described, described

loaded(200, url=http_url + "/")
loaded(404, url=http_url + "/missing")
failed(http_url + "/empty", "HTTP error: 404 Not Found")
loaded(200, url=pages + "/text.html")
reason = failed(refused)
failed("http://nowhere.invalid/")
failed(pages + "/no-such-page.html")
loaded(200, "load_html", html="<title>Made</title>")

# A click that leads to a page that cannot be loaded says that it was made.
loaded(200, url=http_url + "/")
answer = ask("click", selector="#link")
assert answer["type"] == "error", answer
assert answer["message"] == "the click was made, but " + FAILED + reason, answer

assert ask("close_view")["type"] == "done"
control.close()
server.shutdown()
