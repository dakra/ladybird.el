"""Whose a view is, and control connections that have their own views only (protocol section 6.7).

Usage: control-own.py SOCKET, with no client connected to the server on SOCKET.
"""

import json
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

OPENER = "<!DOCTYPE html><title>Opener</title><a id=blank target=_blank href='about:blank'>blank</a>"
# A page that counts its animation frames, what an observer tells it and the ticks of a timer.
PACE = """<!DOCTYPE html><div id=box style='height:50px'></div><script>
var frames = 0, seen = 0, ticks = 0;
function frame() { frames++; requestAnimationFrame(frame); }
requestAnimationFrame(frame);
new IntersectionObserver(entries => { seen += entries.length; }).observe(document.getElementById('box'));
setInterval(() => ticks++, 100);
</script>"""
PACED = "new Promise(done => setTimeout(done, 1000)).then(() => [document.visibilityState, frames, seen, ticks])"


def connection(name, own_views=False):
    made = proto.ControlConnection(path, name, own_views)
    made.sock.settimeout(30)
    return made


def views(of):
    return {view["view"]: view for view in of.ask({"type": "request_views"})["views"]}


everything = connection("own-all")
assert "control_own_views" in everything.welcome["features"], everything.welcome
before = set(views(everything))

# A view that the client makes has no owner.
client, told = socket.socket(socket.AF_UNIX), []
client.connect(path)
client.settimeout(30)
reader = proto.RecordReader()


def next_told(*types):
    """Return the next message of one of TYPES that the client gets."""
    while True:
        while told:
            message = told.pop(0)
            if message["type"] in types:
                return message
        told.extend(json.loads(payload) for kind, payload in reader.feed(client.recv(1 << 20))
                    if kind == proto.KIND_CONTROL)


client.sendall(proto.encode_control({"type": "hello", "protocol": proto.PROTOCOL_VERSION}))
client.sendall(proto.encode_control({"type": "create_view", "request": 1, "url": "about:blank",
                                     "width": 200, "height": 100}))
created = next_told("view_created")
users = created["view"]
assert "owner" not in created, created
client.sendall(proto.encode_control({"type": "set_visibility", "view": users, "visible": False}))

# One that a control connection makes has the name of that connection, also an empty one.
one, two, nameless = connection("own-one", True), connection("own-two", True), connection(None, True)
first = one.ask({"type": "create_view", "url": "about:blank", "width": 300, "height": 200})["view"]
second = two.ask({"type": "create_view", "url": "about:blank", "width": 300, "height": 200})["view"]
third = nameless.ask({"type": "create_view", "url": "about:blank", "width": 300, "height": 200})["view"]
fourth = everything.ask({"type": "create_view", "url": "about:blank", "width": 300, "height": 200})["view"]
owners = {view: description["owner"] for view, description in views(everything).items() if view not in before}
assert owners == {users: None, first: "own-one", second: "own-two", third: "", fourth: "own-all"}, owners
# The client is told whose each is.
for view in (first, second, third, fourth):
    added = next_told("view_added")
    assert (added["view"], added["owner"]) == (view, owners[view]), added

# The page of a view with an owner is in no background tab, which that of a view that the client has hidden is.
for view in (first, users):
    assert everything.ask({"type": "load_html", "view": view, "html": PACE})["type"] == "done"
    assert everything.ask({"type": "wait_for", "view": view, "selector": "#box"})["type"] == "done"
state, frames, seen, ticks = everything.ask({"type": "eval", "view": first, "source": PACED})["value"]
assert state == "visible" and frames >= 20 and seen >= 1 and ticks >= 6, (state, frames, seen, ticks)
assert views(everything)[first]["visible"] is False, views(everything)[first]
# A screenshot leaves the hidden page hidden.
shot = everything.ask({"type": "screenshot", "view": users, "kind": "visible"})
assert shot["type"] == "screenshot_saved", shot
os.remove(shot["path"])
assert everything.ask({"type": "eval", "view": users, "source": "document.visibilityState"})["value"] == "hidden"


def shown(view, visible):
    """Have the client show or hide VIEW, and wait until the server has it so."""
    client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": visible}))
    deadline = time.monotonic() + 10
    while views(everything)[view]["visible"] is not visible and time.monotonic() < deadline:
        time.sleep(0.05)
    assert views(everything)[view]["visible"] is visible, views(everything)[view]


# What the client shows and hides is the view, not the page of a view with an owner.
changes = "document.addEventListener('visibilitychange', () => { window.changes = (window.changes || 0) + 1; })"
everything.ask({"type": "eval", "view": first, "source": changes})
shown(first, True)
shown(first, False)
assert everything.ask({"type": "eval", "view": first, "source": "[document.visibilityState, window.changes]"})[
    "value"] == ["visible", None]

# A connection that asked for its own views has those of its name, and so has a later one of that name.
assert list(views(one)) == [first] and views(one)[first]["owner"] == "own-one", views(one)
assert list(views(two)) == [second] and list(views(nameless)) == [third]
again = connection("own-one", True)
assert list(views(again)) == [first]
again.close()

# A connection is what its first control_hello said.
for hello in ({"client": "own-one"}, {"client": "own-one", "views": "own"}, {}):
    two.send({"type": "control_hello", "protocol": proto.PROTOCOL_VERSION, **hello})
    assert two.receive()["type"] == "welcome"
    assert list(views(two)) == [second], (hello, views(two))

# The other views are not there for it, and no answer tells of them.
for other in (users, second, third, fourth):
    for message in ({"type": "eval", "source": "document.title"}, {"type": "load", "url": "about:blank"},
                    {"type": "request_source"}, {"type": "wait_for_load"}, {"type": "dialog_closed", "id": 1},
                    {"type": "screenshot", "kind": "visible"}, {"type": "close_view"}):
        answer = one.ask({**message, "view": other})
        assert answer == {"type": "error", "view": other, "request": answer["request"],
                          "message": "unknown view"}, answer
assert set(owners) <= set(views(everything))
history = one.ask({"type": "request_browsing_history", "limit": 5})
assert history["type"] == "error" and "its own views only" in history["message"], history
assert everything.ask({"type": "request_browsing_history", "limit": 5})["type"] == "browsing_history"

# In its own views it does what any connection does, and a page that one of them opens is its own too.
assert one.ask({"type": "load_html", "view": first, "html": OPENER})["type"] == "done"
assert one.ask({"type": "wait_for", "view": first, "selector": "#blank"})["type"] == "done"
assert one.ask({"type": "eval", "view": first, "source": "document.title"})["value"] == "Opener"
opened = one.ask({"type": "click", "view": first, "selector": "#blank"})["opened"]
assert views(one)[opened[0]]["owner"] == "own-one" and views(one)[opened[0]]["opener"] == first, views(one)
assert one.ask({"type": "wait_for_load", "view": opened[0]})["type"] == "done"
assert one.ask({"type": "eval", "view": opened[0], "source": "document.visibilityState"})["value"] == "visible"
assert opened[0] not in views(two)
assert two.ask({"type": "eval", "view": opened[0], "source": "1"})["message"] == "unknown view"

# A connection that did not ask has all views, and a page that a view without an owner opens has none.
assert everything.ask({"type": "eval", "view": first, "source": "document.title"})["value"] == "Opener"
assert everything.ask({"type": "load_html", "view": users, "html": OPENER})["type"] == "done"
assert everything.ask({"type": "wait_for", "view": users, "selector": "#blank"})["type"] == "done"
unowned = everything.ask({"type": "click", "view": users, "selector": "#blank"})["opened"]
assert views(everything)[unowned[0]]["owner"] is None and unowned[0] not in views(one), views(everything)
for connection_of, view in ((one, opened[0]), (one, first), (two, second), (nameless, third), (everything, fourth),
                            (everything, unowned[0]), (everything, users)):
    assert connection_of.ask({"type": "close_view", "view": view})["type"] == "done"
assert set(views(everything)) == before

# With no client the page of a view with an owner goes on.
last = one.ask({"type": "create_view", "width": 300, "height": 200})["view"]
assert one.ask({"type": "load_html", "view": last, "html": PACE})["type"] == "done"
assert one.ask({"type": "wait_for", "view": last, "selector": "#box"})["type"] == "done"
shown(last, True)
client.close()
deadline = time.monotonic() + 10
while views(one)[last]["visible"] and time.monotonic() < deadline:
    time.sleep(0.05)
assert views(one)[last]["visible"] is False, views(one)[last]
start = one.ask({"type": "eval", "view": last, "source": "frames"})["value"]
state, frames, seen, ticks = one.ask({"type": "eval", "view": last, "source": PACED})["value"]
assert state == "visible" and frames - start >= 20, (state, start, frames)
assert one.ask({"type": "close_view", "view": last})["type"] == "done"
print("control-own: ok")
