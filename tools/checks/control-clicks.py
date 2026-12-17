"""When a click and a dialog_closed of a control connection are answered (protocol sections 6.3 and 6.7).

Usage: control-clicks.py SOCKET PAGES, with no client connected to the server on SOCKET; PAGES is the URL of the
pages directory.
"""

import json
import os
import socket
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path, pages = sys.argv[1:]
control = proto.ControlConnection(path, "control-clicks.py")
control.sock.settimeout(15)


def check(answer, **fields):
    assert all(answer.get(key) == value for key, value in fields.items()), answer
    return answer


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def load(page):
    check(ask("load", url=f"{pages}/{page}"), type="done")
    check(ask("wait_for_load"), type="done")


def title():
    return check(ask("eval", source="document.title"), type="eval_result")["value"]


def the_view():
    return next(v for v in control.ask({"type": "request_views"})["views"] if v["view"] == view)


def held_up_click(selector, kind):
    """Click what SELECTOR finds, which opens a dialog of KIND, and return the dialog."""
    check(ask("click", selector=selector), type="done")
    dialog = the_view()["dialog"]
    assert dialog and dialog["kind"] == kind, dialog
    return dialog


class Client:
    """A client of the server, which shows the view: a page that nobody sees does not ask before it is left."""

    def __init__(self):
        self.reader = proto.RecordReader()
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.sock.settimeout(15)
        self.send({"type": "hello", "protocol": proto.PROTOCOL_VERSION})
        self.message("welcome")
        self.send({"type": "set_visibility", "view": view, "visible": True})

    def send(self, message):
        self.sock.sendall(proto.encode_control(message))

    def message(self, kind):
        """Return the next control message of type KIND."""
        while True:
            for record_kind, payload in self.reader.feed(self.sock.recv(1 << 16)):
                message = json.loads(payload) if record_kind == proto.KIND_CONTROL else {}
                if message.get("type") == kind:
                    return message


view = check(control.ask({"type": "create_view", "url": f"{pages}/text.html", "width": 400, "height": 300}),
             type="view_created")["view"]
check(ask("wait_for_load"), type="done")

# A click in a page that still loads waits for the page it leads to, and not for the one it is in.
silent = socket.create_server(("127.0.0.1", 0))
slow = f"leave.html?{silent.getsockname()[1]}"
check(ask("load", url=f"{pages}/{slow}"), type="done")
check(ask("wait_for", selector="#stay"), type="done")
check(ask("click", selector="#stay", timeout=2000), type="done")
assert the_view()["loading"] is True
assert title() == "Stayed"

# A page that the click leads to and that goes on loading: the error says that the click was made.
check(ask("eval", source=f"document.querySelector('#link').href = '{slow}'; 1"), type="eval_result")
check(ask("click", selector="#link", timeout=700),
      type="error", message="the click was made, but the page still loads after 700 ms")
assert title() == "Leave"
check(ask("click", selector="#link"), type="done")
assert title() == "text"
silent.close()

# A click whose script loads the page again, goes back in the history, or is the link itself.
load("leave.html")
check(ask("eval", source="window.mark = 1"), type="eval_result")
check(ask("click", selector="#reload"), type="done")
state = check(ask("eval", source="[typeof window.mark, document.readyState]"), type="eval_result")["value"]
assert state == ["undefined", "complete"], state
check(ask("click", selector="#script", timeout=2000), type="done")
assert title() == "Script"
check(ask("click", selector="#back"), type="done")
assert title() == "text"

# An alert that the click opens: the click is answered, and the answer to the dialog_closed comes when the script
# behind the alert has led to the next page.
load("leave.html")
dialog = held_up_click("#tell", "alert")
check(ask("dialog_closed", id=dialog["id"], accepted=True), type="done")
assert title() == "text"

# A client that answers the alert at once, as Emacs does: the click waits on.
load("leave.html")
client = Client()
control.send({"type": "click", "view": view, "request": 900, "selector": "#tell"})
client.send({"type": "dialog_closed", "view": view, "id": client.message("dialog")["id"], "accepted": True})
check(control.receive(), type="done", request=900)
assert title() == "text"

# A page that asks before it is left: the click is answered, a wait_for_load says what is in the way, and the
# answer to the dialog_closed comes when the page has stayed or the next one has loaded.
load("asks.html")
dialog = held_up_click("#link", "beforeunload")
check(ask("wait_for_load"), type="error", message="a dialog holds the page up")
check(ask("dialog_closed", id=dialog["id"], accepted=False), type="done")
assert title() == "Asks"
check(ask("wait_for_load"), type="done")
dialog = held_up_click("#link", "beforeunload")
check(ask("dialog_closed", id=dialog["id"], accepted=True), type="done")
assert title() == "text"

# The same for a load that the page asks about. The page has to have been used to ask.
load("asks.html")
check(ask("click", selector="#link"), type="done")
check(ask("dialog_closed", id=the_view()["dialog"]["id"], accepted=False), type="done")
check(ask("load", url=f"{pages}/text.html"), type="done")
check(ask("wait_for_load"), type="error", message="a dialog holds the page up")
check(ask("dialog_closed", id=the_view()["dialog"]["id"], accepted=True), type="done")
assert title() == "text"

client.sock.close()
check(ask("close_view"), type="done")
control.close()
