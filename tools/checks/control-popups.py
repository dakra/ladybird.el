"""The windows that pages open for a control connection (protocol sections 3.1 and 6.7).

Usage: control-popups.py SOCKET, with no client connected to the server on SOCKET.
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

RESOURCES = {
    "/": b"""<!DOCTYPE html><title>Opener</title>
<a id=blank target=_blank href="/child?blank">blank</a>
<button id=open onclick="opened = window.open('/child?open')">open</button>
<button id=ask onclick="if (confirm('open?')) asked = window.open('/child?asked')">ask</button>
<button id=both onclick="window.open('/child?asked'); alert('opened')">both</button>
<button id=later onclick="document.title = 'Later'" hidden>later</button>
<button id=slow onclick="window.open('/child?slow')">slow</button>
<button id=bare onclick="bare = window.open(); state = bare.document.visibilityState">bare</button>
""",
    "/child?blank": b"<!DOCTYPE html><title>Blank</title>",
    "/child?open": b"<!DOCTYPE html><title>Open</title><a id=on target=_blank href='/child?blank'>on</a>",
    "/child?asked": b"<!DOCTYPE html><title>Asked</title>",
    "/child?slow": b"<!DOCTYPE html><title>Slow</title>",
}
slow = threading.Event()


class Handler(http.server.BaseHTTPRequestHandler):
    # A refused window closes once its URL is known, so an answer goes out in one piece.
    wbufsize = -1

    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == "/child?slow":
            slow.wait(30)
        body = RESOURCES.get(self.path, b"")
        self.send_response(200 if self.path in RESOURCES else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"

control = proto.ControlConnection(path, "control-popups.py")
control.sock.settimeout(30)
assert "control_popups" in control.welcome["features"], control.welcome
maximum = control.welcome["max_views"]
before = {v["view"] for v in control.ask({"type": "request_views"})["views"]}
view = control.ask({"type": "create_view", "url": site + "/", "width": 400, "height": 300})["view"]


def ask(kind, of=None, **fields):
    return control.ask({"type": kind, "view": view if of is None else of, **fields})


def done(kind, of=None, **fields):
    answer = ask(kind, of, **fields)
    assert answer["type"] == "done", answer
    return answer


def views():
    return {v["view"]: v for v in control.ask({"type": "request_views"})["views"] if v["view"] not in before}


def title(of):
    done("wait_for_load", of)
    answer = ask("eval", of, source="document.title")
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def close(*ids):
    for one in ids:
        assert control.ask({"type": "close_view", "view": one})["type"] == "done"


class Client:
    """A client of the server, which says whether it takes the windows that pages open."""

    def __init__(self, popups):
        self.reader = proto.RecordReader()
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.sock.settimeout(30)
        self.messages = []
        self.send({"type": "hello", "protocol": proto.PROTOCOL_VERSION, "popups": popups})
        self.welcome = self.next("welcome")

    def send(self, message):
        self.sock.sendall(proto.encode_control(message))

    def next(self, *kinds):
        """Return the next control message of one of the types KINDS."""
        while True:
            while self.messages:
                if (message := self.messages.pop(0))["type"] in kinds:
                    return message
            self.messages = [json.loads(payload) for record, payload in self.reader.feed(self.sock.recv(1 << 20))
                             if record == proto.KIND_CONTROL]

    def show(self, shown, observe=False):
        """Show or hide the view of the check, or only OBSERVE it, and return once the server has done so."""
        self.send({"type": "set_visibility", "view": view, "visible": shown, "observe": observe})
        self.send({"type": "ping", "id": 1})
        self.next("pong")
        assert views()[view]["visible"] is shown

    def close(self):
        self.sock.close()
        while views()[view]["visible"]:
            time.sleep(0.02)


# Without a client, a window is a hidden view, which the answer to the click names and request_views lists with the
# view that opened it.
done("wait_for_load")
assert views()[view]["opener"] is None and "opened" not in done("wait_for", selector="#blank")
blank = done("click", selector="#blank")["opened"]
assert len(blank) == 1 and blank[0] != view, blank
assert title(blank[0]) == "Blank"
listed = views()[blank[0]]
assert (listed["opener"], listed["visible"], listed["url"]) == (view, False, site + "/child?blank"), listed
assert (listed["width"], listed["height"], listed["dpr"]) == (400, 300, 1), listed

# So is one that a script opens, which the page can reach, and one that a window opens.
opened = done("click", selector="#open")["opened"]
assert len(opened) == 1 and opened[0] not in (view, blank[0]), opened
assert title(opened[0]) == "Open"
assert ask("eval", opened[0], source="opener.document.title")["value"] == "Opener"
assert ask("eval", source="opened.document.title")["value"] == "Open"
on = done("click", opened[0], selector="#on")["opened"]
assert title(on[0]) == "Blank" and views()[on[0]]["opener"] == opened[0], views()

# A view keeps its opener when that is closed, and the page of the opener sees a window close.
close(opened[0])
assert views()[on[0]]["opener"] == opened[0], views()
assert ask("eval", source="opened.closed")["value"] is True
close(on[0], blank[0])

# A window that waits for a dialog is named by the answer to the dialog_closed, and one that opened before the
# dialog by the answer to the click.
asked = done("click", selector="#ask")
assert "opened" not in asked and asked["dialog"]["message"] == "open?", asked
closed = done("dialog_closed", id=asked["dialog"]["id"], accepted=True)
assert len(closed["opened"]) == 1 and title(closed["opened"][0]) == "Asked", closed
both = done("click", selector="#both")
assert len(both["opened"]) == 1 and both["dialog"]["message"] == "opened", both
assert "opened" not in done("dialog_closed", id=both["dialog"]["id"], accepted=True)
close(closed["opened"][0], both["opened"][0])

# A click that waits for its element while a window opens does not tell of that window.
control.send({"type": "click", "view": view, "request": 9000, "selector": "#later"})
meanwhile = done("click", selector="#blank")["opened"]
assert ask("eval", source="document.getElementById('later').hidden = false")["value"] is False
while (late := control.receive()).get("request") != 9000:
    pass
assert late["type"] == "done" and late["title"] == "Later" and "opened" not in late, late
close(*meanwhile)

# A window for which the server has no view left is told in the answer.
fillers = []
while len(control.ask({"type": "request_views"})["views"]) < maximum:
    fillers.append(control.ask({"type": "create_view", "width": 50, "height": 50})["view"])
# The page has the window that it asked for until that is closed: one in the background, as nobody sees it.
assert "popup_blocked" in done("click", selector="#bare")
assert ask("eval", source="state")["value"] == "hidden"
while not ask("eval", source="bare.closed")["value"]:
    time.sleep(0.02)
refused = done("click", selector="#blank")
assert "opened" not in refused, refused
assert refused["popup_blocked"] == f"the server has {maximum} views, which is as many as it can have", refused
assert len(views()) == len(fillers) + 1, views()
close(*fillers)
# One that gets a view is in the foreground to the page, as the page itself is.
bare = done("click", selector="#bare")["opened"]
assert ask("eval", source="state")["value"] == "visible"
close(*bare)
# A window for which the viewports of the views leave no room is told in the answer too.
big = control.ask({"type": "create_view", "url": site + "/", "width": 8000, "height": 8000})["view"]
fillers = [control.ask({"type": "create_view", "width": 8000, "height": 8000})["view"] for _ in range(3)]
done("wait_for_load", big)
refused = done("click", big, selector="#blank")
assert "opened" not in refused, refused
assert refused["popup_blocked"] == "the viewports of the views leave no room for a window of this size", refused
close(big, *fillers)
assert list(views()) == [view], views()

# A client hears of the window of a view that it is not shown as of a view that a control connection made, whether
# or not it takes windows. One that comes later finds the window among the views, without its opener. All of them name
# the owner.
for popups in (True, False):
    earlier = done("click", selector="#blank")["opened"]
    client = Client(popups)
    found = [v for v in client.welcome["views"] if v["view"] == earlier[0]]
    assert len(found) == 1 and "opener" not in found[0] and found[0]["owner"] == "control-popups.py", client.welcome
    close(earlier[0])
    hidden = done("click", selector="#blank")["opened"]
    added = client.next("view_added", "view_created", "popup_blocked")
    assert (added["type"], added["view"], added["opener"]) == ("view_added", hidden[0], view), added
    assert added["owner"] == "control-popups.py", added
    assert views()[hidden[0]]["visible"] is False
    assert client.next("state")["view"] == hidden[0]
    close(hidden[0])

    # So is the window of a view that the client only observes.
    client.show(True, observe=True)
    hidden = done("click", selector="#blank")["opened"]
    added = client.next("view_added", "view_created", "popup_blocked")
    assert (added["type"], added["view"], added["opener"]) == ("view_added", hidden[0], view), added
    assert views()[hidden[0]]["visible"] is False
    close(hidden[0])

    # The window of a view that the client is shown is the client's: a view that it is shown, or none.
    client.show(True)
    shown = done("click", selector="#blank")
    told = client.next("view_added", "view_created", "popup_blocked")
    if popups:
        assert (told["type"], told["view"], told["opener"]) == ("view_created", shown["opened"][0], view), told
        assert told["owner"] == "control-popups.py", told
        assert views()[shown["opened"][0]]["visible"] is True and "popup_blocked" not in shown
        close(shown["opened"][0])
    else:
        assert (told["type"], told["view"], told["url"]) == ("popup_blocked", view, site + "/child?blank"), told
        assert shown["popup_blocked"] == "the client takes no windows that pages open" and "opened" not in shown
        # A window goes on loading when one that opened after it is reported.
        done("click", selector="#slow")
        done("click", selector="#blank")
        assert client.next("popup_blocked")["url"] == site + "/child?blank"
        time.sleep(0.3)
        slow.set()
        assert (told := client.next("popup_blocked"))["url"] == site + "/child?slow", told
    client.show(False)
    client.close()

assert list(views()) == [view], views()
close(view)
