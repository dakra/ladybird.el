"""Keys, the pointer, the history and the size of a page for a control connection (protocol section 6.7).

Usage: control-input.py SOCKET, with no client connected to the server on SOCKET.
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
    "/": b"""<!DOCTYPE html><title>Input</title>
<style>#top ul { display: none } #top:hover ul { display: block } #far { margin-top: 3000px }</style>
<form action="/found"><input id=q name=q><input id=other name=other><input type=submit></form>
<ul><li id=top>Menu<ul><li><a id=deep href="/deep">Deep</a></li></ul></li></ul>
<button id=off disabled>off</button>
<button id=alert onkeydown="if (event.key == 'x') alert('key')">alert</button>
<button id=ask onkeydown="if (event.key == 'y' && confirm('go')) location = '/deep'">ask</button>
<button id=busy onkeydown="if (event.key == 'z') { const end = Date.now() + 800; while (Date.now() < end); }">busy</button>
<form action="/found"><input id=slow name=slow onkeydown="later()"><input type=submit></form>
<a id=tab target=_blank href="/deep">tab</a>
<div id=plain>plain</div>
<input id=watched value=old> <textarea id=lines>old</textarea> <select id=pick><option>One<option>Two</select>
<p id=asks onmouseover="alert('over')">asks</p>
<p id=held onmousedown="alert('held')">held by a dialog</p>
<p id=far>far</p>
<script>
keys = [];
for (const type of ["keydown", "keypress", "keyup"])
    document.addEventListener(type, event => keys.push([type, event.key, event.isTrusted, event.ctrlKey, event.target.id]));
// What a key queues can take its time.
function later() {
    const channel = new MessageChannel();
    channel.port1.onmessage = () => { const end = Date.now() + 150; while (Date.now() < end); };
    channel.port2.postMessage(0);
}
over = [];
document.addEventListener("mouseover", event => over.push([event.target.id, event.isTrusted]));
// A field that a script reads when a key goes up, and writes back when the focus leaves it.
const watched = document.getElementById("watched");
let read = "";
watched.addEventListener("keyup", () => read = watched.value);
watched.addEventListener("blur", () => watched.value = read);
inputs = [];
document.addEventListener("input", event => inputs.push(event.inputType));
</script>
""",
    "/deep": b"<!DOCTYPE html><title>Deep</title>",
}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        found = self.path.startswith("/found?")
        body = b"<!DOCTYPE html><title>Found</title>" if found else RESOURCES.get(self.path, b"")
        self.send_response(200 if found or self.path in RESOURCES else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"

control = proto.ControlConnection(path, "control-input.py")
control.sock.settimeout(30)
assert "control_input" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "url": site + "/", "width": 400, "height": 300})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def done(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "done", answer
    return answer


def error(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "error", answer
    return answer["message"]


def value(source):
    answer = ask("eval", source=source)
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def keys():
    return value("keys.splice(0)")


done("wait_for_load")

# A key goes down and up in the element that the message names, as trusted events, and types its character.
done("press", key="a", selector="#q")
assert keys() == [["keydown", "a", True, False, "q"], ["keypress", "a", True, False, "q"],
                  ["keyup", "a", True, False, "q"]]
done("press", key="A", selector="#q")
done("press", key="/", selector="#q")
assert value("document.getElementById('q').value") == "aA/"
keys()

# A key with a name does what the browser does with it. Without an element it goes where the focus is.
done("press", key="Backspace")
assert value("document.getElementById('q').value") == "aA"
done("press", key="Tab")
assert value("document.activeElement.id") == "other"
done("press", key="Tab", modifiers=1)
assert value("document.activeElement.id") == "q"
assert [key[1] for key in keys() if key[0] == "keydown"] == ["Backspace", "Tab", "Tab"]
done("press", key="Escape", selector="#other")
assert keys()[0] == ["keydown", "Escape", True, False, "other"]

# With a modifier the key types nothing.
done("press", key="a", modifiers=2, selector="#q")
assert keys()[0] == ["keydown", "a", True, True, "q"]
assert value("document.getElementById('q').value") == "aA"
snapshot = ask("request_snapshot", selector="#other")
ref = snapshot["text"].split("ref=")[1].split()[0]
done("press", key="b", ref=ref)
assert value("document.getElementById('other').value") == "b"

# A fill with keys types its text: each character is a key that goes down and up. A field that reads itself when a
# key goes up keeps only such a text.
assert "fill_keys" in control.welcome["features"], control.welcome
done("fill", selector="#watched", text="12/18")
done("press", key="Tab", selector="#q")
assert value("document.getElementById('watched').value") == ""
keys()
value("inputs.splice(0)")
done("fill", selector="#watched", text="1/B", keys=True)
assert keys() == [[kind, key, True, False, "watched"] for key in "1/B" for kind in ("keydown", "keypress", "keyup")]
assert value("inputs.splice(0)") == ["insertText"] * 3
done("press", key="Tab", selector="#q")
assert value("document.getElementById('watched').value") == "1/B"
# The first key takes the place of what the field held. A line break is Return, and no text is Backspace.
done("fill", selector="#lines", text="one\ntw\u00f6", keys=True)
assert value("document.getElementById('lines').value") == "one\ntw\u00f6"
done("fill", selector="#lines", text="", keys=True)
assert value("document.getElementById('lines').value") == ""
assert [key[1] for key in keys() if key[0] == "keydown"] == [
    "Tab", "o", "n", "e", "Enter", "t", "w", "\u00f6", "Backspace"]
# What takes no typed text is filled as without keys.
done("fill", selector="#pick", text="Two", keys=True)
assert value("document.getElementById('pick').value") == "Two" and keys() == []
for text in ("a\rb", "a\tb", "a\bb"):
    assert error("fill", selector="#q", text=text, keys=True) == (
        "the text of a fill with keys has a control character that is no line break")
assert error("fill", selector="#q", text="a", keys=1) == "the keys of a fill is true or false"
assert value("document.getElementById('q').value") == "aA" and keys() == []

# What a press needs, and what is in its way.
assert error("press") == "press needs a key"
assert error("press", key="NoSuchKey") == "the key of a press is the name of a key, such as Return, or one character"
assert error("press", key="") == "press needs a key"
assert error("press", key="a", selector="#q", ref=ref) == "a selector or a ref is needed, not both"
assert error("press", key="a", selector="#none", timeout=300) == "nothing matches #none, after 300 ms"
assert error("press", key="a", selector="#off", timeout=300) == "what #off finds is disabled, after 300 ms"
assert error("press", key="a", selector="#plain") == "what #plain finds does not keep the focus"
for key in ("Invalid", "\r"):
    assert error("press", key=key) == "the key of a press is the name of a key, such as Return, or one character"
assert error("press", key="z", selector="#busy", timeout=200) == (
    "the key was pressed, but the page was not done with it after 200 ms")
done("wait_for", selector="#busy")

# A key that opens a dialog is answered with the dialog, and no key goes to a page that a dialog holds up.
held = done("press", key="x", selector="#alert")
assert held["dialog"]["message"] == "key", held
assert error("press", key="a") == "a dialog holds the page up; dialog_closed answers it"
closed = done("dialog_closed", id=held["dialog"]["id"], accepted=True)
assert closed["dialog"] is None, closed
# The answer to the dialog waits for what the key goes on to do.
held = done("press", key="y", selector="#ask")
left = done("dialog_closed", id=held["dialog"]["id"], accepted=True)
assert (left["url"], left["title"], left["loading"]) == (site + "/deep", "Deep", False), left
done("history", delta=-1)

# The button goes up while the dialog that its press opened holds the page up. The press is over then: the pointer
# that moves on drags nothing and selects nothing.
held = done("click", selector="#held")
assert held["dialog"]["message"] == "held", held
done("dialog_closed", id=held["dialog"]["id"], accepted=True)
done("hover", selector="#plain")
assert value("getSelection().toString()") == ""

# A key in a link that opens a new tab names the page that it opened.
opened = done("press", key="Return", selector="#tab")["opened"]
assert control.ask({"type": "close_view", "view": opened[0]})["type"] == "done"

# Enter in a field of a form sends the form, and the answer waits for the page that this leads to, also when the
# tasks that the key queued take their time.
slow = done("press", key="Return", selector="#slow")
assert (slow["url"], slow["title"], slow["loading"]) == (site + "/found?slow=", "Found", False), slow
done("history", delta=-1)
done("fill", selector="#other", text="b")
done("fill", selector="#q", text="aA")
found = done("press", key="Return", selector="#q")
assert (found["url"], found["title"], found["loading"]) == (site + "/found?q=aA&other=b", "Found", False), found

# A step through the history is answered when the page that it leads to is there.
back = done("history", delta=-1)
assert (back["url"], back["title"], back["loading"]) == (site + "/", "Input", False), back
forward = done("history", delta=1)
assert (forward["url"], forward["title"]) == (site + "/found?q=aA&other=b", "Found"), forward
assert error("history", delta=1) == "the history has no page 1 forward"
assert error("history", delta=-3) == "the history has no page 3 back"
assert error("history", delta=1000000) == "history delta is out of range"
assert error("history") == "history needs a delta that is not 0"
back = done("history", delta=-1)
assert back["url"] == site + "/", back

# The pointer over an element opens what shows when the pointer is over it, and stays there.
assert error("click", selector="#deep", timeout=300) == "nothing that matches #deep shows, after 300 ms"
done("hover", selector="#top")
assert ["top", True] in value("over.splice(0)")
assert value("getComputedStyle(document.querySelector('#top ul')).display") == "block"
deep = done("click", selector="#deep")
assert (deep["url"], deep["title"]) == (site + "/deep", "Deep"), deep
done("history", delta=-1)

# An element that is disabled or outside the viewport can have the pointer over it.
done("hover", selector="#off")
assert ["off", True] in value("over.splice(0)")
done("hover", selector="#far")
assert ["far", True] in value("over.splice(0)") and value("scrollY") > 0
assert error("hover") == "a selector or a ref is needed"
# A handler of the pointer that opens a dialog is told as a dialog in the way.
assert error("hover", selector="#asks") == "a dialog holds the page up; dialog_closed answers it"
asked = control.ask({"type": "request_views"})["views"]
done("dialog_closed", id=[v for v in asked if v["view"] == view][0]["dialog"]["id"], accepted=True)
# The pointer rests there: the page would ask again when it is laid out anew and the element comes back under it.
assert value("document.getElementById('asks').onmouseover = null") is None
assert error("hover", selector="#deep", timeout=300) == "nothing that matches #deep shows, after 300 ms"

# A view that no client is shown takes a new size.
sized = done("set_viewport", width=500, height=700)
assert (sized["width"], sized["height"], sized["dpr"]) == (500, 700, 1), sized
assert value("[innerWidth, innerHeight]") == [500, 700]
listed = {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}[view]
assert (listed["width"], listed["height"]) == (500, 700), listed
assert value("matchMedia('(max-width: 450px)').matches") is False
# The answer has the size that the view took, which is within what the server renders.
assert done("set_viewport", width=0, dpr=2)["width"] == 1
assert value("[innerWidth, innerHeight, devicePixelRatio]") == [0, 350, 2]
assert error("set_viewport", dpr=100) == "dpr must be a number from 0.25 to 8"
done("set_viewport", width=400, height=700, dpr=1)
assert value("matchMedia('(max-width: 450px)').matches") is True

# The size of a view that a client shows is the client's.
reader = proto.RecordReader()
client = socket.socket(socket.AF_UNIX)
client.connect(path)
client.settimeout(30)
client.sendall(proto.encode_control({"type": "hello", "protocol": proto.PROTOCOL_VERSION}))
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": True}))
deadline = time.monotonic() + 10
while not {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}[view]["visible"]:
    assert time.monotonic() < deadline
    time.sleep(0.02)
assert error("set_viewport", width=300, height=200) == "the client shows the view and gives it its size"
assert value("[innerWidth, innerHeight]") == [400, 700]
# Keys and the pointer reach it all the same.
done("press", key="c", selector="#q")
assert value("document.getElementById('q').value").endswith("c")

# One that the client only observes keeps the size that the control connection gives it, and the focus.
assert "observe" in control.welcome["features"], control.welcome
assert value("document.hasFocus()") is True
client.sendall(proto.encode_control({"type": "set_focus", "view": view, "focused": False}))
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": True, "observe": True}))
deadline = time.monotonic() + 10
while (sized := control.ask({"type": "set_viewport", "view": view, "width": 300, "height": 200}))["type"] != "done":
    assert time.monotonic() < deadline, sized
    time.sleep(0.02)
assert value("[innerWidth, innerHeight, document.hasFocus()]") == [300, 200, True]
assert {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}[view]["visible"] is True
client.close()

assert control.ask({"type": "close_view", "view": view})["type"] == "done"
print("control-input: ok")
