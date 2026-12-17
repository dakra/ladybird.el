"""When a click and a dialog_closed of a control connection are answered, and what its answers tell of the view
(protocol sections 6.3 and 6.7).

Usage: control-clicks.py SOCKET PAGES, with no client connected to the server on SOCKET; PAGES is the URL of the
pages directory.
"""

import json
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path, pages = sys.argv[1:]
control = proto.ControlConnection(path, "control-clicks.py")
control.sock.settimeout(15)
IN_THE_WAY = "a dialog holds the page up; dialog_closed answers it"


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


# The answer to a create_view tells the load that it began.
view = check(control.ask({"type": "create_view", "url": f"{pages}/text.html", "width": 400, "height": 300}),
             type="view_created", url=f"{pages}/text.html", loading=True)["view"]
check(ask("wait_for_load"), type="done", title="text", loading=False, dialog=None, status=200)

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
check(ask("wait_for_load"), type="error", message=IN_THE_WAY)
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
check(ask("wait_for_load"), type="error", message=IN_THE_WAY)
check(ask("dialog_closed", id=the_view()["dialog"]["id"], accepted=True), type="done")
assert title() == "text"

# Every answer about a view tells how the view is, and one about no view does not.
load("leave.html")
check(ask("eval", source="1"), type="eval_result", url=f"{pages}/leave.html", title="Leave", loading=False,
      dialog=None, status=200)
assert "url" not in check(control.ask({"type": "eval", "view": 99, "source": "1"}), type="error")

# A click that opens a dialog has it in its answer, and what the dialog holds up behind it is an error at once, with
# the dialog.  The page still tells what needs no script.
started = time.monotonic()
dialog = check(ask("click", selector="#ask"), type="done")["dialog"]
assert (dialog["kind"], dialog["message"]) == ("confirm", "Leave?"), dialog
for message in ({"type": "fill", "selector": "input", "text": "x"}, {"type": "eval", "source": "1"},
                {"type": "wait_for", "selector": "#stay"}, {"type": "click", "selector": "#stay"},
                {"type": "screenshot", "kind": "full"}, {"type": "screenshot", "kind": "element", "selector": "#ask"}):
    answer = check(control.ask({**message, "view": view}), type="error", message=IN_THE_WAY)
    assert answer["dialog"]["id"] == dialog["id"], answer
for kind, answer in (("request_source", "source"), ("request_selection", "selection")):
    assert check(ask(kind), type=answer)["dialog"]["id"] == dialog["id"]
assert time.monotonic() - started < 2
check(ask("dialog_closed", id=dialog["id"], accepted=False), type="done", dialog=None, title="Kept")

# A script that opens a dialog is told of it too.
started = time.monotonic()
answer = check(ask("eval", source="confirm('Sure?')"), type="error", message=IN_THE_WAY)
assert answer["dialog"]["message"] == "Sure?" and time.monotonic() - started < 1, answer
check(ask("dialog_closed", id=answer["dialog"]["id"], accepted=True), type="done")

# What waits for the page when a dialog opens is told of it once the dialog holds the page up.
check(ask("eval", source="setTimeout(() => confirm('Later?'), 0); 1"), type="eval_result")
answer = check(ask("wait_for", selector="#none"), type="error", message=IN_THE_WAY)
assert answer["dialog"]["message"] == "Later?", answer
check(ask("dialog_closed", id=answer["dialog"]["id"], accepted=True), type="done")

# The client's answers are as ever, and what it asks for waits for the dialog.
client.send({"type": "eval", "view": view, "request": 1, "source": "document.title"})
answer = client.message("eval_result")
assert answer == {"type": "eval_result", "view": view, "request": 1, "value": "Kept"}, answer
client.send({"type": "click", "view": view, "request": 2, "selector": "#stay"})
answer = client.message("done")
assert answer == {"type": "done", "view": view, "request": 2}, answer
dialog = check(ask("click", selector="#ask"), type="done")["dialog"]
client.send({"type": "fill", "view": view, "request": 3, "selector": "input", "text": "x", "timeout": 600})
answer = client.message("error")
assert answer == {"type": "error", "view": view, "request": 3,
                  "message": "a dialog holds the page up, after 600 ms"}, answer
check(ask("dialog_closed", id=dialog["id"], accepted=False), type="done")

client.sock.close()
assert check(ask("close_view"), type="done").keys() == {"type", "view", "request"}
control.close()
