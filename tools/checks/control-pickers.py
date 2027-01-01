"""What a page asks beside a dialog, and the answers of a control connection to it (protocol sections 6.7 and 7).

Usage: control-pickers.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import json
import os
import socket
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

PAGE = b"""<!DOCTYPE html><title>Pickers</title>
<input type=file id=one onchange="changed = [...this.files].map(file => [file.name, file.size])">
<input type=file id=many multiple accept=".txt,image/*">
<button id=styled onclick="document.getElementById('one').click()">Upload</button>
<form action="/sent" method=post enctype="multipart/form-data">
<input type=file id=sends name=file onchange="this.form.submit()"></form>
<select id=colour><option>Red<option selected>Green<option>Blue</select>
<input type=color id=tint value="#ff0000">
<input type=date id=day value="2026-01-02"> <input type=time id=hour> <input type=month id=month>
<input type=week id=week> <input type=datetime-local id=moment>
<input type=range id=level min=0 max=10 step=2 readonly>
<input type=month id=fixed readonly value="2026-01">
<input id=later placeholder="Day" onfocus="this.type = 'date'" onblur="if (!this.value) this.type = 'text'">
<button id=asks onclick="Notification.requestPermission().then(answer => permission = answer)">Ask</button>
<button id=shares onclick="(async () => navigator.mediaDevices.getDisplayMedia())().catch(error => share = error.name)">Share</button>
<script>
heard = [];
for (const type of ["input", "change", "keydown"])
    document.addEventListener(type, event => heard.push([type, event.target.id, event.target.value, event.isTrusted]));
</script>
"""
sent = []


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def answer(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.answer(PAGE)

    def do_POST(self):
        sent.append(self.rfile.read(int(self.headers["Content-Length"])))
        self.answer(b"<!DOCTYPE html><title>Sent</title>")


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"

files = tempfile.TemporaryDirectory()
first, second = os.path.join(files.name, "first.txt"), os.path.join(files.name, "second.txt")
for name, text in ((first, "one\n"), (second, "number two\n")):
    with open(name, "w") as file:
        file.write(text)

control = proto.ControlConnection(path, "control-pickers.py")
control.sock.settimeout(30)
assert "control_pickers" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "url": site + "/", "width": 600, "height": 400})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": fields.pop("of", view), **fields})


def done(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "done", answer
    return answer


def error(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "error", answer
    return answer


def value(source, of=None):
    answer = ask("eval", source=source, of=of or view)
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def listed(of=None):
    """Return what request_views lists as asked by the page of a view."""
    described = [one for one in control.ask({"type": "request_views"})["views"] if one["view"] == (of or view)]
    return described[0].get("pickers", [])


def opened(selector, kind, of=None):
    """Click what SELECTOR finds and return the one thing of KIND that the page then asks."""
    answer = done("click", selector=selector, of=of or view)
    assert [one["type"] for one in answer.get("pickers", [])] == [kind], answer
    assert listed(of) == answer["pickers"]
    assert answer["pickers"][0]["view"] == (of or view)
    return answer["pickers"][0]


done("wait_for_load")
assert listed() == [] and "pickers" not in done("wait_for", selector="#one")

# A click on a file input opens its picker, which the answer to the click tells of, and so does every answer after.
picker = opened("#one", "file_picker")
assert {name: picker[name] for name in ("multiple", "accept", "directory")} == {
    "multiple": False, "accept": [], "directory": None}, picker
assert done("wait_for", selector="#one")["pickers"] == [picker]

# An answer that names no such request, no time to wait or a file that cannot be read leaves the picker open.
for wrong, message in (({"id": picker["id"] + 1000, "paths": [first]}, "the page has no file_picker with this id"),
                       ({"id": picker["id"], "paths": [first], "timeout": "soon"}, None),
                       ({"id": picker["id"], "paths": [os.path.join(files.name, "missing")]}, "cannot read ")):
    answer = error("file_picker_closed", **wrong)
    assert message is None or answer["message"].startswith(message), answer
    assert answer["pickers"] == [picker], answer
assert error("select_closed", id=picker["id"], item=1)["message"] == "the page has no select with this id"
assert value("[document.getElementById('one').files.length, typeof changed]") == [0, "undefined"]

# The answer gives the input its files, and the page has them when the answer to that comes.
answer = done("file_picker_closed", id=picker["id"], paths=[first])
assert "pickers" not in answer and listed() == [], answer
assert value("changed") == [["first.txt", 4]]
assert error("file_picker_closed", id=picker["id"], paths=[first])["message"] == \
    "the page has no file_picker with this id"

# One for several files says so, and what it accepts.
picker = opened("#many", "file_picker")
assert picker["multiple"] is True and picker["accept"] == [".txt", "image/*"], picker
done("file_picker_closed", id=picker["id"], paths=[first, second])
assert value("[...document.getElementById('many').files].map(file => file.name)") == ["first.txt", "second.txt"]

# No paths choose nothing.
picker = opened("#many", "file_picker")
done("file_picker_closed", id=picker["id"], paths=[])
assert value("document.getElementById('many').files.length") == 2

# A picker that a script opens for an input that is elsewhere is the same.
picker = opened("#styled", "file_picker")
done("file_picker_closed", id=picker["id"], paths=[second])
assert value("changed") == [["second.txt", 11]]

# A select opens its list, and the answer chooses an item of it or none.
select = opened("#colour", "select")
assert [(item["id"], item["label"], item["selected"]) for item in select["items"]] == [
    (1, "Red", False), (2, "Green", True), (3, "Blue", False)], select
done("select_closed", id=select["id"], item=3)
assert value("document.getElementById('colour').value") == "Blue"
select = opened("#colour", "select")
done("select_closed", id=select["id"], item=None)
assert value("document.getElementById('colour').value") == "Blue" and listed() == []

# A colour input asks for a colour.
colour = opened("#tint", "color_picker")
assert colour["current"] == "#ff0000", colour
done("color_picker_closed", id=colour["id"], color="#00ff80")
assert value("document.getElementById('tint').value") == "#00ff80"

# One that the page takes back is over: the input is no colour input any more.
opened("#tint", "color_picker")
value("document.getElementById('tint').type = 'text'")
deadline = time.monotonic() + 5
while listed() and time.monotonic() < deadline:
    time.sleep(0.05)
assert listed() == []
value("document.getElementById('tint').type = 'color'")

# fill gives an input whose value a user picks that value, with the events of the choice and without a picker.
value("heard.splice(0)")
for selector, text, taken in (("#day", "2026-12-18", "2026-12-18"), ("#hour", "09:30", "09:30"),
                              ("#month", "2026-12", "2026-12"), ("#week", "2026-W51", "2026-W51"),
                              ("#moment", "2026-12-18T09:30:00", "2026-12-18T09:30"),
                              ("#later", "2026-12-19", "2026-12-19"), ("#tint", "red", "#ff0000"),
                              ("#level", "7", "8"), ("#level", "500", "10")):
    assert "pickers" not in done("fill", selector=selector, text=text)
    assert value("heard.splice(0)") == [["input", selector[1:], taken, True], ["change", selector[1:], taken, True]]
level = ask("request_snapshot", selector="#level")["text"].split("ref=")[1].split()[0]
done("fill", ref=level, text="4")
assert value("heard.splice(0)") == [["input", "level", "4", True], ["change", "level", "4", True]]
assert ask("request_snapshot", ref=level)["text"] == f"slider ref={level} value=4 focused"
assert ask("request_snapshot", selector="#day")["text"].split(" ", 2)[2] == 'value="2026-12-18"'
# The value that it has changes nothing, but for a colour, and no text leaves a date without one.
done("fill", selector="#day", text="2026-12-18")
done("fill", ref=level, text="4.4")
done("fill", selector="#tint", text="#ff0000")
done("fill", selector="#hour", text="")
assert value("heard.splice(0)") == [["input", "tint", "#ff0000", True], ["change", "tint", "#ff0000", True],
                                    ["input", "hour", "", True], ["change", "hour", "", True]]
# A text that is no value of the input is an error at once, and so is none for what a user clicks.
assert error("fill", selector="#day", text="18.12.2026")["message"] \
    == "what #day finds does not take the value 18.12.2026"
assert error("fill", ref=level, text="much")["message"] == f"{level} does not take the value much"
assert error("fill", selector="#tint", text="no colour")["message"] \
    == "what #tint finds does not take the value no colour"
assert error("fill", selector="#tint", text="transparent")["message"] \
    == "what #tint finds does not take the value transparent"
assert value("['day', 'tint', 'level'].map(id => document.getElementById(id).value)") == ["", "#ff0000", "4"]
assert error("fill", selector="#one", text="x")["message"] == "what #one finds is neither a text field nor a select"
assert error("fill", selector="#fixed", text="2026-12", timeout=300)["message"] \
    == "what #fixed finds is read-only, after 300 ms"

# A page asks for a permission, and the answer decides it.
permission = opened("#asks", "permission")
assert permission["name"] == "notifications" and permission["origin"] == site, permission
done("permission_closed", id=permission["id"], outcome="deny")
assert value("permission") == "denied" and listed() == []

# The system asks nobody for a screen to share with a page that no client shows. Ladybird 2026.52 has no
# getDisplayMedia(), which is a TypeError.
done("click", selector="#shares")
assert value("share") in ("NotAllowedError", "TypeError") and listed() == []

# The answer waits for the page that the files led to.
picker = opened("#sends", "file_picker")
answer = done("file_picker_closed", id=picker["id"], paths=[first])
assert (answer["url"], answer["title"], answer["loading"]) == (site + "/sent", "Sent", False), answer
assert len(sent) == 1 and b'filename="first.txt"' in sent[0] and b"one\n" in sent[0], sent
done("load", url=site + "/")
done("wait_for_load")

# A picker that nobody answers ends with its document, and the next document opens one.
left = opened("#one", "file_picker")
done("load", url=site + "/?next")
assert "pickers" not in done("wait_for_load")
picker = opened("#many", "file_picker")
assert picker["id"] != left["id"] and picker["multiple"] is True, picker
done("file_picker_closed", id=picker["id"], paths=[])

# The client is not asked what the page of a view with an owner asks while it does not show the view.
client = socket.socket(socket.AF_UNIX)
client.connect(path)
client.sendall(proto.encode_control({"type": "hello", "protocol": proto.PROTOCOL_VERSION}))
client.sendall(proto.encode_control({"type": "create_view", "request": 1, "url": site + "/",
                                     "width": 600, "height": 400}))
reader, got = proto.RecordReader(), []


def client_reads(until, seconds=30):
    """Read what the client is sent into GOT until the message UNTIL takes, or for SECONDS, and return that message."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        client.settimeout(max(0.01, end - time.monotonic()))
        try:
            data = client.recv(1 << 20)
        except socket.timeout:
            break
        assert data, "the server closed the stream of the client"
        for kind, payload in reader.feed(data):
            if kind != proto.KIND_CONTROL:
                continue
            message = json.loads(payload)
            got.append(message)
            if until(message):
                return message
    return None


users = client_reads(lambda message: message["type"] == "view_created")["view"]
client.sendall(proto.encode_control({"type": "set_visibility", "view": users, "visible": True}))
picker = opened("#one", "file_picker")
done("wait_for", selector="#one")
assert client_reads(lambda message: message["type"] == "file_picker", 1) is None
assert not [message for message in got if message["type"] in ("file_picker", "select")], got

# Nor is it while it only observes the view.
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": True, "observe": True}))
assert client_reads(lambda message: message["type"] == "file_picker", 1) is None

# When the client comes to show the view for its user, it is asked what is open then, once.
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": True}))
assert client_reads(lambda message: message["type"] == "file_picker") == picker
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": False}))
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": True}))
client.sendall(proto.encode_control({"type": "ping", "id": 1}))
client_reads(lambda message: message["type"] == "pong")
done("file_picker_closed", id=picker["id"], paths=[])
assert client_reads(lambda message: message["type"] == "request_cancelled")["id"] == picker["id"]
assert [message["type"] for message in got].count("file_picker") == 1, got
client.sendall(proto.encode_control({"type": "set_visibility", "view": view, "visible": False}))

# It is asked what the page of a view that it shows asks, and the first answer counts: that of a control connection
# withdraws the request from the client.
done("wait_for_load", of=users)
picker = opened("#one", "file_picker", users)
assert client_reads(lambda message: message["type"] == "file_picker") == picker
done("file_picker_closed", of=users, id=picker["id"], paths=[first])
assert client_reads(lambda message: message["type"] == "request_cancelled") == {
    "type": "request_cancelled", "view": users, "id": picker["id"]}
assert value("changed", users) == [["first.txt", 4]]

# After the answer of the client, a control connection has nothing to answer.
picker = opened("#many", "file_picker", users)
client_reads(lambda message: message["type"] == "file_picker")
client.sendall(proto.encode_control({"type": "file_picker_closed", "view": users, "id": picker["id"],
                                     "paths": [second]}))
done("wait_for", of=users, selector="#many")
assert listed(users) == []
assert error("file_picker_closed", of=users, id=picker["id"], paths=[])["message"] == \
    "the page has no file_picker with this id"
assert value("[...document.getElementById('many').files].map(file => file.name)", users) == ["second.txt"]

client.close()
done("close_view")
control.close()
print("control-pickers: ok")
