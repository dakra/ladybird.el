"""The pointer of a control connection: other buttons, several clicks, places, drags and the wheel (protocol section
6.3).

Usage: control-pointer.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import json
import os
import socket
import struct
import sys
import tempfile
import threading
import time
import zlib

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]
MAC = sys.platform == "darwin"
IN_THE_WAY = "a dialog holds the page up, so the drag was not over; dialog_closed answers it"

# Every page keeps the events that it gets, and tells their type, the id of their target and the fields asked for.
KEEP = """
<style>body { margin: 0 } * { box-sizing: border-box }</style>
<script>
kept = [];
function keep(...types) {
    for (const type of types)
        document.addEventListener(type, event => kept.push([type, event.target.id || event.target.nodeName, event]), true);
}
function taken(...fields) { return kept.splice(0).map(([type, id, event]) => [type, id, ...fields.map(field => event[field])]); }
</script>
"""
PAGES = {
    "/clicks": """<title>Clicks</title><button id=b style="width: 80px; height: 30px; border: 0; border-radius: 0">b</button>
<div id=map style="width: 200px; height: 100px; margin: 10.5px; border: 5px solid; transform: translateX(3px)"></div>
<a id=link href="/next">link</a> <button id=menu oncontextmenu="event.preventDefault()">menu</button>
<button id=once ondblclick="kept.push('never')" onclick="this.remove()">once</button>
<button id=alert onclick="alert('one')">alert</button>
<div style="position: relative; width: 200px; height: 40px"><div id=under style="height: 40px"></div>
<div id=cover role=note aria-label=Cover style="position: absolute; left: 100px; top: 0; width: 100px; height: 40px"></div></div>
<p id=words>some words here</p>
<div id=tall style="height: 3000px; width: 3000px"></div>
<script>keep("mousedown", "mouseup", "click", "dblclick", "auxclick", "contextmenu", "keydown")</script>""",
    "/drags": """<title>Drags</title>
<style>#list div, #card, #bin, #far { width: 120px; height: 30px } #scroller { width: 200px; height: 100px; overflow: auto }</style>
<div id=list><div id=one>one</div><div id=two>two</div><div id=three>three</div></div>
<div id=card draggable=true>card</div><div id=bin>bin</div>
<input id=slider type=range min=0 max=100 value=0 style="width: 200px; height: 20px; display: block; margin: 0">
<p id=text style="font: 20px monospace; margin: 0">abcdefghij</p>
<div id=asks>asks</div> <div id=leaves>leaves</div> <div id=held>held</div> <div id=busy>busy</div>
<iframe id=frame srcdoc="<button id=inner>inner</button>" height=50></iframe>
<div id=scroller><div id=near style="height: 40px">near</div><div style="height: 600px"></div><div id=last>last</div></div>
<div style="height: 2000px"></div><div id=far>far</div>
<script>
const list = document.getElementById("list"), bin = document.getElementById("bin");
let moved = null, pressed = null;
document.addEventListener("mousedown", event => pressed = event.target, true);
list.onpointerdown = event => moved = event.target;
document.addEventListener("pointermove", event => {
    const over = document.elementFromPoint(event.clientX, event.clientY);
    if (moved && over && over != moved && over.parentNode == list)
        over.after(moved);
});
document.addEventListener("pointerup", () => moved = null);
document.addEventListener("pointercancel", () => moved = null);
bin.ondragover = event => event.preventDefault();
bin.ondrop = event => { event.preventDefault(); bin.textContent = "got " + event.dataTransfer.getData("text"); };
document.getElementById("card").ondragstart = event => event.dataTransfer.setData("text", "the card");
document.getElementById("asks").onmousedown = () => alert("pressed");
document.getElementById("leaves").onmousemove = event => { if (event.buttons && pressed.id == "leaves") location = "/next"; };
document.getElementById("held").onmouseup = () => { document.title = confirm("drop?") ? "dropped" : "kept"; };
document.getElementById("busy").onmousemove = event => {
    if (event.buttons && pressed.id == "busy") { const end = Date.now() + 400; while (Date.now() < end); } };
keep("mousedown", "mousemove", "mouseup", "pointercancel", "dragstart", "dragenter", "dragover", "drop", "dragend");
</script>""",
    "/wheels": """<title>Wheels</title>
<div id=box style="width: 200px; height: 100px; overflow: auto"><div style="width: 900px; height: 2000px">box</div></div>
<div id=still style="height: 50px">still</div><button id=off disabled style="height: 30px">off</button>
<div id=tall style="height: 3000px">tall</div>
<script>
document.getElementById("still").addEventListener("wheel", event => event.preventDefault(), { passive: false });
ends = 0;
document.addEventListener("scrollend", () => ++ends, true);
keep("wheel");
</script>""",
    "/frames": """<title>Frames</title><div style="height: 900px"></div>
<iframe id=other src="http://localhost:PORT/inner" width=300 height=200 style="border: 7px solid"></iframe>
<div style="height: 900px"></div><script>got = []; onmessage = event => got.push(event.data);</script>""",
    "/inner": """<title>Inner</title><div style="height: 500px"></div><div id=a style="height: 30px; width: 100px">a</div>
<div id=z style="height: 30px; width: 100px">z</div><div style="height: 1500px"></div>
<script>
// Both elements at the edges of the view, for what the page puts over the lower one.
onmessage = () => { a.style = "position: fixed; top: 0; width: 100px; height: 30px";
    z.style = "position: fixed; bottom: 0; width: 100px; height: 30px"; };
for (const type of ["mousedown", "mouseup", "contextmenu", "dblclick", "wheel", "pointercancel"])
document.addEventListener(type, event => top.postMessage([type, event.target.id, event.offsetX, event.offsetY], "*"));
onscrollend = () => top.postMessage(["scrolled", scrollY], "*");</script>""",
    "/nested": """<title>Nested</title><div style="height: 900px"></div>
<iframe id=other src="http://localhost:PORT/around" width=300 height=200 style="border: 7px solid"></iframe>
<div style="height: 900px"></div><script>got = []; onmessage = event => got.push(event.data);</script>""",
    "/around": """<title>Around</title><iframe id=own src="http://127.0.0.1:PORT/inner" width=300 height=200
style="border: 0; display: block"></iframe>
<script>onmessage = event => document.getElementById("own").contentWindow.postMessage(event.data, "*");</script>""",
    "/next": "<title>Next</title>",
}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = PAGES.get(self.path, "").replace("PORT", str(self.server.server_address[1]))
        body = ("<!DOCTYPE html>" + KEEP + body).encode()
        self.send_response(200 if self.path in PAGES else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"


class Client:
    """A client of the server, which keeps the messages that it gets and is sent no frames that it asked for."""

    def __init__(self):
        self.reader = proto.RecordReader()
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.sock.settimeout(15)
        self.kept = []
        self.send({"type": "hello", "protocol": 1, "client": "control-pointer.py", "encodings": ["raw"], "shm": False,
                   "popups": True})
        self.expect("welcome")

    def send(self, message):
        self.sock.sendall(proto.encode_control(message))

    def expect(self, kind):
        """Return the messages up to the one of KIND, that one last."""
        messages = []
        while not messages or messages[-1]["type"] != kind:
            if not self.kept:
                for record_kind, payload in self.reader.feed(self.sock.recv(1 << 20)):
                    if record_kind == proto.KIND_CONTROL:
                        self.kept.append(json.loads(payload))
                    else:
                        header, _ = proto.FrameHeader.parse(payload)
                        self.send({"type": "frame_ack", "view": header.view, "seq": header.seq})
                continue
            messages.append(self.kept.pop(0))
        return messages


control = proto.ControlConnection(path, "control-pointer.py")
control.sock.settimeout(40)
assert "control_pointer" in control.welcome["features"], control.welcome


class Page:
    """A page of the site in a view of its own."""

    def __init__(self, name, width=400, height=300, dpr=1):
        self.view = control.ask({"type": "create_view", "url": site + name, "width": width, "height": height,
                                 "dpr": dpr})["view"]
        self.done("wait_for_load")

    def ask(self, name, **fields):
        return control.ask({"type": name, "view": self.view, **fields})

    def done(self, kind, **fields):
        answer = self.ask(kind, **{"timeout": 5000, **fields})
        assert answer["type"] == "done", (kind, fields, answer)
        return answer

    def error(self, kind, **fields):
        answer = self.ask(kind, **{"timeout": 400, **fields})
        assert answer["type"] == "error", (kind, fields, answer)
        return answer["message"]

    def value(self, source):
        answer = self.ask("eval", source=source)
        assert answer["type"] == "eval_result", (source, answer)
        return answer["value"]

    def taken(self, *fields):
        return self.value(f"taken({', '.join(map(repr, fields))})")

    def close(self):
        control.ask({"type": "close_view", "view": self.view})


def pixels(file):
    """Return the width and the height of the picture in FILE, and its rows, each with four bytes for a pixel."""
    with open(file, "rb") as png:
        data = png.read()
    at, packed, size, channels = 8, b"", None, None
    while at < len(data):
        length, kind = struct.unpack(">I4s", data[at:at + 8])
        if kind == b"IHDR":
            *size, _, colour = struct.unpack(">IIBB", data[at + 8:at + 18])
            channels = {2: 3, 6: 4}[colour]
        elif kind == b"IDAT":
            packed += data[at + 8:at + 8 + length]
        at += 12 + length
    raw, rows, stride = zlib.decompress(packed), [], size[0] * channels
    above = bytearray(stride)
    for y in range(size[1]):
        begin = y * (stride + 1)
        kind, row = raw[begin], bytearray(raw[begin + 1:begin + 1 + stride])
        for x in range(stride):
            left = row[x - channels] if x >= channels else 0
            up, corner = above[x], above[x - channels] if x >= channels else 0
            near = min((left, up, corner), key=lambda c: abs(left + up - corner - c))
            row[x] = (row[x] + (0, left, up, (left + up) // 2, near)[kind]) & 255
        rows.append(row)
        above = row
    return size[0], size[1], rows, channels


def clicks():
    page = Page("/clicks")
    # A right click is one of that button, and so is a middle click, which does not begin to scroll.
    page.done("click", selector="#b", button="right")
    got = page.taken("button", "buttons", "isTrusted")
    assert [event[0] for event in got] == ["mousedown", "contextmenu", "mouseup", "auxclick"], got
    assert all(event[1] == "b" and event[2] == 2 and event[4] is True for event in got), got
    assert [event[3] for event in got if event[0] in ("mousedown", "mouseup")] == [2, 0], got
    for _ in range(2):
        page.done("click", selector="#tall", button="middle", x=20, y=20)
        got = page.taken("button")
        assert got == [["mousedown", "tall", 1], ["mouseup", "tall", 1], ["auxclick", "tall", 1]], got
    page.done("hover", selector="#tall", x=20, y=200)
    before = page.value("scrollY")
    time.sleep(0.3)
    assert page.value("scrollY") == before, "a middle click scrolls the page"

    # Several clicks count up, as of a user who clicks quickly.
    page.done("click", selector="#b", clicks=2)
    got = page.taken("detail")
    assert got == [["mousedown", "b", 1], ["mouseup", "b", 1], ["click", "b", 1], ["mousedown", "b", 2],
                   ["mouseup", "b", 2], ["click", "b", 2], ["dblclick", "b", 2]], got
    page.done("click", selector="#words", clicks=2, x=5, y=8)
    assert page.value("getSelection().toString().trim()") == "some"
    page.done("click", selector="#words", clicks=3)
    assert page.value("getSelection().toString().trim()") == "some words here"
    page.taken()

    # Modifiers are held during the click, and no key goes down for them.
    page.done("click", selector="#b", modifiers=1 | 4)
    got = page.taken("shiftKey", "altKey", "ctrlKey", "metaKey")
    assert got == [[kind, "b", True, True, False, False] for kind in ("mousedown", "mouseup", "click")], got

    # What the first click removes is not clicked again.
    assert page.error("click", selector="#once", clicks=3) == (
        "what #once finds moved or was covered after 1 of 3 clicks, so the rest were not made")
    assert "never" not in page.value("kept.map(String)")
    page.taken()

    # A dialog that the first click opens is there before the second one.
    page.done("click", selector="#alert", clicks=2)
    dialog = page.ask("wait_for", selector="#b", timeout=100)["dialog"] or {}
    assert dialog.get("message") == "one", dialog
    page.done("dialog_closed", id=dialog["id"], accepted=True)
    assert [event[0] for event in page.taken()] == ["mousedown", "mouseup", "click"]
    assert page.ask("wait_for", selector="#b")["dialog"] is None

    # Time that is over tells of the clicks that were made.
    page.value("""document.getElementById('b').addEventListener('click', event => {
        if (event.detail == 2) { const end = Date.now() + 800; while (Date.now() < end); } }); 0""")
    assert page.error("click", selector="#b", clicks=3) == (
        "1 of 3 clicks were made, but the next was not over within 400 ms")
    page.taken()

    # The middle button and a modifier open a link in a tab, whose view the answer has.
    for how in ({"button": "middle"}, {"modifiers": 8 if MAC else 2}):
        opened = page.done("click", selector="#link", **how).get("opened")
        assert opened and len(opened) == 1, (how, opened)
        control.ask({"type": "wait_for_load", "view": opened[0]})
        assert control.ask({"type": "close_view", "view": opened[0]})["type"] == "done"
        assert page.value("location.pathname") == "/clicks"

    # What the message says wrongly is an error at once.
    for fields, reason in (({"x": 1}, "an x and a y"), ({"x": -1, "y": 1}, "an x and a y"),
                           ({"clicks": 0}, "1, 2 or 3"),
                           ({"button": "back"}, "left, middle or right"), ({"modifiers": 64}, "a sum of")):
        began = time.monotonic()
        assert reason in page.error("click", selector="#b", timeout=5000, **fields), fields
        assert time.monotonic() - began < 2, fields
    page.close()


def places():
    for dpr in (1, 2, 1.5):
        page = Page("/clicks", round(400 * dpr), round(300 * dpr), dpr)
        # The place is that pixel of the picture: the mark that the page puts where it is clicked is there.
        page.value("""document.getElementById('map').addEventListener('mousedown', event => {
            const mark = document.createElement('i'), box = event.currentTarget.getBoundingClientRect();
            mark.style = `position: absolute; pointer-events: none; width: 6px; height: 6px; background: rgb(255, 0, 0);
                margin: -5px; left: ${event.clientX - box.x - 3}px; top: ${event.clientY - box.y - 3}px`;
            event.currentTarget.style.position = 'relative'; event.currentTarget.replaceChildren(mark); }); 0""")
        with tempfile.TemporaryDirectory() as directory:
            for x, y in ((round(30 * dpr), round(40 * dpr)), (round(150 * dpr), round(71 * dpr))):
                page.done("click", selector="#map", x=x, y=y)
                file = page.ask("screenshot", kind="element", selector="#map", path=f"{directory}/map.png")["path"]
                width, height, rows, channels = pixels(file)
                red = [(column, line) for line in range(height) for column in range(width)
                       if tuple(rows[line][column * channels:column * channels + 3]) == (255, 0, 0)]
                assert red, (dpr, x, y, width, height)
                middle = [sum(place[axis] for place in red) / len(red) for axis in (0, 1)]
                assert abs(middle[0] - x) <= 1.5 and abs(middle[1] - y) <= 1.5, (dpr, (x, y), middle)
        # A place that is not in the picture is an error, which has the size of that.
        assert page.error("click", selector="#map", x=width, y=0) == (
            f"what #map finds has no place {width}, 0: its picture is {width} pixels wide and {height} high, "
            "after 400 ms")
        page.close()

    page = Page("/clicks")
    page.done("click", selector="#b", x=0, y=0)
    page.done("click", selector="#b", x=79, y=29)
    got = page.taken("clientX", "clientY")
    assert [event[2:] for event in got if event[0] == "click"] == [[0, 0], [79, 29]], got
    # A place out of view is scrolled into view, in both directions, and the pointer goes to it for a hover too.
    page.done("click", selector="#tall", x=2500, y=2700)
    got = page.taken("offsetX", "offsetY")
    assert got[-1] == ["click", "tall", 2500, 2700], got
    assert page.value("scrollX > 1000 && scrollY > 1000")
    page.value("document.addEventListener('mousemove', "
               "event => at = [event.target.id, event.offsetX, event.offsetY]); 0")
    page.done("hover", selector="#tall", x=100, y=50)
    assert page.value("at") == ["tall", 100, 50]
    # A place that something covers says what does, and the element is clicked beside that.
    page.done("click", selector="#under", x=99, y=5)
    assert page.taken()[-1] == ["click", "under"]
    message = page.error("click", selector="#under", x=100, y=5)
    assert message.startswith('what #under finds is covered at 100, 5 by note "Cover" ref=e'), message
    assert page.taken() == []
    page.close()


def menus():
    # Nobody who looks at the page gets a menu for a click that they did not make, and their own click has one.
    page, client = Page("/clicks"), Client()
    client.send({"type": "set_visibility", "view": page.view, "visible": True})
    page.done("click", selector="#b", button="right")
    page.done("click", selector="#menu", button="right")
    page.done("click", selector="#link", button="right")
    if MAC:
        page.done("click", selector="#b", modifiers=2)
    page.done("drag", selector="#words", x=5, y=8, to={"selector": "#words", "x": 60, "y": 8}, modifiers=2)
    # NB: The menu of a text comes once its words were looked up.
    time.sleep(0.5)
    client.send({"type": "request_selection", "view": page.view, "request": 1})
    before = client.expect("selection")
    assert "context_menu" not in [message["type"] for message in before], before
    for kind in ("down", "up"):
        client.send({"type": "mouse", "view": page.view, "kind": kind, "x": 20, "y": 10, "button": "right",
                     "buttons": ["right"] if kind == "down" else [], "modifiers": 0, "clicks": 1})
    assert client.expect("context_menu")[-1]["view"] == page.view
    client.sock.close()
    page.close()


def drags():
    page = Page("/drags", height=450)
    # A list whose script moves an item with the pointer.
    page.done("drag", selector="#one", to={"selector": "#three"})
    assert page.value("[...document.querySelectorAll('#list div')].map(item => item.id)") == ["two", "three", "one"]
    got = page.taken("buttons", "isTrusted")
    kinds = [event[0] for event in got]
    assert kinds.count("mousedown") == kinds.count("mouseup") == 1 and kinds.count("mousemove") >= 9, got
    pressed = got[kinds.index("mousedown"):kinds.index("mouseup")]
    assert all(event[2] == 1 and event[3] is True for event in pressed) and got[-1][2] == 0, got

    # HTML drag and drop, with a dragover on what gets the drop, and its modifiers.
    page.done("drag", selector="#card", to={"selector": "#bin"}, modifiers=1)
    got = page.taken("shiftKey")
    kinds = [event[0] for event in got]
    assert page.value("document.getElementById('bin').textContent") == "got the card", got
    for kind, target in (("dragstart", "card"), ("dragenter", "bin"), ("dragover", "bin"), ("drop", "bin"),
                         ("dragend", "card")):
        assert [kind, target, True] in got, (kind, got)
    assert kinds.index("dragstart") < kinds.index("drop") < kinds.index("dragend"), got

    # Places: a slider follows the pointer, and a text is selected from one to the other.
    page.done("drag", selector="#slider", x=8, y=10, to={"selector": "#slider", "x": 150, "y": 10})
    assert 65 <= int(page.value("document.getElementById('slider').value")) <= 85
    width = page.value("""(() => {
        const range = document.createRange(), text = document.getElementById('text').firstChild;
        range.setStart(text, 0); range.setEnd(text, 1); return range.getBoundingClientRect().width; })()""")
    page.done("drag", selector="#text", x=round(2 * width), y=10,
              to={"selector": "#text", "x": round(5 * width), "y": 10})
    assert page.value("getSelection().toString()") == "cde", page.value("getSelection().toString()")

    # What is out of view is scrolled there, in what scrolls it, as long as both are in view together.
    page.value("getSelection().empty(); scrollTo(0, 2000); 0")
    page.taken()
    page.done("drag", selector="#two", to={"selector": "#bin"})
    got = page.taken()
    assert ["mousedown", "two"] in got and got[-1] == ["mouseup", "bin"], got
    page.done("drag", selector="#two", to={"selector": "#last"})
    got = page.taken()
    assert ["mousedown", "two"] in got and got[-1] == ["mouseup", "last"], got
    message = page.error("drag", selector="#two", to={"selector": "#far"})
    assert "what #two finds and what #far finds are not in view at the same time" in message, message
    message = page.error("drag", selector="#near", to={"selector": "#last"})
    assert "not in view at the same time" in message, message
    assert "mousedown" not in [event[0] for event in page.taken()]

    # The second element is looked for in the document of the first.
    for to, reason in (({"selector": "#nowhere"}, "nothing in the document of what #two finds matches #nowhere"),
                       ({"selector": "#inner"}, "nothing in the document of what #two finds matches #inner"),
                       ({"selector": "a["}, "a[ is not a selector"),
                       ({"selector": "#bin", "x": 500, "y": 1}, "what #bin finds has no place 500, 1: its picture is "
                        "120 pixels wide and 30 high")):
        message = page.error("drag", selector="#two", to=to)
        assert message.startswith(reason), (to, message)
    outline = page.ask("request_snapshot")["text"]
    ref = next(line.split("ref=")[1].split()[0] for line in outline.splitlines() if 'iframe' in line)
    page.done("drag", selector="#two", to={"ref": ref})
    ref = page.ask("request_snapshot", selector="#inner")["text"].split("ref=")[1].split()[0]
    began = time.monotonic()
    message = page.error("drag", selector="#two", to={"ref": ref}, timeout=5000)
    assert message == f"{ref} names no element in the document of what #two finds", message
    assert time.monotonic() - began < 2
    page.taken()

    # A dialog before the release ends the drag, and one that the release opens is answered as after a click.
    assert page.error("drag", selector="#asks", to={"selector": "#bin"}, timeout=5000) == IN_THE_WAY
    dialog = page.ask("wait_for", selector="#bin", timeout=100)["dialog"]
    page.done("dialog_closed", id=dialog["id"], accepted=True)
    page.value("new Promise(done => setTimeout(done, 100))")
    got = page.taken()
    assert "mouseup" not in [event[0] for event in got] and "pointercancel" in [event[0] for event in got], got
    dialog = page.done("drag", selector="#two", to={"selector": "#held"})["dialog"]
    assert dialog and dialog["message"] == "drop?", dialog
    page.done("dialog_closed", id=dialog["id"], accepted=True)
    assert page.value("document.title") == "dropped"
    page.taken()

    # Time that is over cancels the press, and the page has no button pressed after that.
    assert "the drag was not over within 700 ms" in page.error("drag", selector="#busy", timeout=700,
                                                               to={"selector": "#busy", "x": 20, "y": 5})
    page.value("new Promise(done => setTimeout(done, 600))")
    assert "pointercancel" in [event[0] for event in page.taken()]
    # A move of the drag that the page had yet to handle does not leave the button pressed.
    for more in range(16):
        assert "the drag was not over" in page.error("drag", selector="#two", to={"selector": "#held"},
                                                     timeout=60 + 5 * more)
        page.value("new Promise(done => setTimeout(done, 60))")
        got = page.taken("buttons")
        assert not got or (got[-1][0], got[-1][2]) != ("mousemove", 1), got
    page.done("click", selector="#two")
    got = [event for event in page.taken("buttons") if event[0] != "mousemove"]
    assert got == [["mousedown", "two", 1], ["mouseup", "two", 0]], got
    page.done("drag", selector="#card", to={"selector": "#bin"})

    # So does another document.
    message = page.error("drag", selector="#leaves", x=2, y=5, to={"selector": "#leaves", "x": 300, "y": 5},
                         timeout=5000)
    assert message == "the page went to another document, so the drag was not over", message
    page.done("wait_for_load")
    assert page.value("document.title") == "Next"
    page.close()


def wheels():
    page = Page("/wheels")
    # The answer comes when the scrolling is over.
    page.done("wheel", selector="#box", dy=240)
    first = page.value("document.getElementById('box').scrollTop")
    assert first > 100, first
    time.sleep(0.5)
    assert page.value("[document.getElementById('box').scrollTop, scrollY]") == [first, 0]
    got = page.taken("deltaX", "isTrusted")
    assert got == [["wheel", "DIV", 0, True]] or got == [["wheel", "box", 0, True]], got
    page.done("wheel", selector="#box", dx=120, x=50, y=50)
    assert page.value("document.getElementById('box').scrollLeft") > 50
    page.done("wheel", selector="#box", dy=-1000)
    assert page.value("document.getElementById('box').scrollTop") == 0
    # The page scrolls over what does not scroll, a disabled button too, and not when it cancels the wheel.
    page.done("wheel", selector="#still", dy=240)
    assert page.value("scrollY") == 0
    page.done("wheel", selector="#off", dy=100)
    assert page.value("scrollY") > 50
    page.value("scrollTo(0, 0); 0")
    page.done("wheel", selector="#tall", dy=600)
    position = page.value("scrollY")
    time.sleep(0.5)
    assert position > 300 and page.value("scrollY") == position, position
    # With the modifier for it the view is zoomed, unless the page cancels that.
    # NB: The server keeps the zoom for the site, so the last turn undoes it for the pages after this one.
    zooms = []
    for selector, dy in (("#still", -120), ("#tall", -120), ("#tall", 120)):
        page.done("wheel", selector=selector, dy=dy, modifiers=8 if MAC else 2)
        zooms.append(next(view["zoom"] for view in control.ask({"type": "request_views"})["views"]
                          if view["view"] == page.view))
    assert zooms[0] == zooms[2] == 1 and zooms[1] > 1, zooms
    # A dialog that the scrolling opens is answered as one that a click opens.
    for _ in range(5):
        page.value("""scrollTo(0, 0); new Promise(done => setTimeout(() => {
            addEventListener('scroll', () => alert('scrolled'), { once: true }); done(0); }, 100))""")
        began = time.monotonic()
        dialog = page.done("wheel", selector="#tall", dy=400)["dialog"]
        assert dialog and dialog["message"] == "scrolled" and time.monotonic() - began < 2, dialog
        page.done("dialog_closed", id=dialog["id"], accepted=True)
        position = page.value("scrollY")
        time.sleep(0.3)
        assert position > 200 and page.value("scrollY") == position, (position, page.value("scrollY"))
    for fields, reason in (({}, "not 0"), ({"dy": 0}, "not 0"), ({"dy": "1"}, "at most 1000000")):
        assert reason in page.error("wheel", selector="#box", **fields)
    page.close()


def shown():
    # A page that a client shows scrolls and is dragged on as one that nobody sees.
    page, client = Page("/wheels"), Client()
    client.send({"type": "set_visibility", "view": page.view, "visible": True})
    for selector, position in (("#box", "document.getElementById('box').scrollTop"), ("#tall", "scrollY")):
        page.done("wheel", selector=selector, dy=240)
        first = page.value(position)
        assert first > 100, (selector, first)
        time.sleep(0.5)
        assert page.value(position) == first, (selector, first)
    page.close()
    page = Page("/drags", height=450)
    client.send({"type": "set_visibility", "view": page.view, "visible": True})
    page.done("drag", selector="#one", to={"selector": "#three"})
    assert page.value("[...document.querySelectorAll('#list div')].map(item => item.id)") == ["two", "three", "one"]
    page.done("drag", selector="#card", to={"selector": "#bin"})
    assert page.value("document.getElementById('bin').textContent") == "got the card"
    client.sock.close()
    page.close()


def frames():
    # A frame of the page's own site in one of another is a document that the page's process hosts too.
    for name in ("/frames", "/nested"):
        in_frames(name)


def in_frames(name):
    page = Page(name)
    # A frame that another process hosts, and that is out of view: the place is in what it shows after scrolling.
    page.done("click", selector="#a", x=70, y=20, button="right")
    page.done("click", selector="#a", x=3, y=4, clicks=2)
    got = page.value("got.splice(0)")
    assert ["contextmenu", "a", 70, 20] in got and ["dblclick", "a", 3, 4] in got, got
    page.done("drag", selector="#a", x=70, y=20, to={"selector": "#z", "x": 9, "y": 8})
    got = [event for event in page.value("got.splice(0)") if event[0] in ("mousedown", "mouseup")]
    # NB: The engine gives a page no mouseup in a frame of its own site in one of another (ladybird-o8t).
    assert got == [["mousedown", "a", 70, 20], ["mouseup", "z", 9, 8]][:1 if name == "/nested" else 2], (name, got)
    page.done("wheel", selector="#a", dy=240)
    got = page.value("got.splice(0)")
    assert "wheel" in [event[0] for event in got], got
    # What the page has over the end of a drag in the frame gets no release, and the frame keeps no button pressed.
    page.done("hover", selector="#a")
    page.value("""got = []; onmouseup = () => got.push(["mouseup of the page"]);
        buttons = null; onmousemove = event => buttons = event.buttons;
        document.body.insertAdjacentHTML("beforeend", `<div style="position: fixed; left: 0; right: 0; height: 40px;
            top: ${document.getElementById("other").getBoundingClientRect().bottom - 40}px"></div>`); 0""")
    page.value("document.getElementById('other').contentWindow.postMessage('low', '*'); 0")
    time.sleep(0.2)
    assert page.error("drag", selector="#a", to={"selector": "#z"}, timeout=5000) == (
        "the release did not reach the frame where the drag ends, as when something covers it, so the drag was not "
        "over")
    time.sleep(0.2)
    got = [event[0] for event in page.value("got.splice(0)") if event[0] != "scrolled"]
    assert got == ["mousedown", "pointercancel"], (name, got)
    assert page.value("buttons") == 0, name
    page.close()


CHECKS = {check.__name__: check for check in (clicks, places, menus, drags, wheels, shown, frames)}
for name in sys.argv[2:] or CHECKS:
    began = time.monotonic()
    CHECKS[name]()
    print(f"control-pointer {name}: ok, {time.monotonic() - began:.1f} s", flush=True)
