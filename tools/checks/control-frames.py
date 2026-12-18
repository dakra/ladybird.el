"""Elements in frames and in shadow trees: what a selector and a ref find there (protocol sections 6.3 and 6.9).

Usage: control-frames.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import os
import re
import struct
import sys
import tempfile
import threading
import time
import urllib.parse
import zlib

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

# NB: The frames of the other site are those that another process hosts.  One of them has a frame of the page's site
#     in it, and one is below what the view shows.
PAGE = """<!DOCTYPE html><title>Frames</title>
<style>iframe { display: block; border: 0 } button { width: 120px; height: 30px; border: 0; border-radius: 0 }</style>
<h1>Top</h1>
<button id=top style="background: rgb(200, 0, 0)" onclick="log('top')">Top</button>
<button class=pick style="display: none">Hidden pick</button>
<iframe id=same title="Same" src="/inner?name=same" width=400 height=120></iframe>
<iframe id=other title="Other" src="http://localhost:PORT/inner?name=other&nest=1" width=400 height=230></iframe>
<iframe id=doc srcdoc="<button id=b-doc onclick=&quot;parent.postMessage('doc', '*')&quot;>Doc</button>" width=400 height=50></iframe>
<iframe id=gone title="Gone" src="/inner?name=gone" style="display: none"></iframe>
<iframe id=away title="Away" src="http://localhost:PORT/inner?name=away" style="display: none"></iframe>
<iframe id=veiled title="Veiled" src="http://localhost:PORT/inner?name=veiled" style="visibility: hidden" width=400 height=40></iframe>
<open-box></open-box>
<closed-box></closed-box>
<pre id=out></pre>
<div style="height: 2500px"></div>
<iframe id=far title="Far" src="http://localhost:PORT/inner?name=far" width=400 height=120></iframe>
<script>
window.clicks = [];
function log(what) { clicks.push(what); document.getElementById('out').textContent = clicks.join(' '); }
addEventListener('message', event => log(String(event.data)));
for (const mode of ['open', 'closed']) {
  customElements.define(mode + '-box', class extends HTMLElement {
    constructor() {
      super();
      const root = this.attachShadow({mode});
      root.innerHTML = '<button id=b-' + mode + ' class=dup style="width: 120px; height: 30px; border: 0; '
        + 'border-radius: 0; background: rgb(' + (mode == 'open' ? '200, 100, 0' : '100, 100, 0') + ')">Shadow ' + mode
        + '</button><input id=i-' + mode + ' aria-label="Field ' + mode + '">';
      root.querySelector('button').onclick = () => log(mode);
      root.querySelector('input').oninput = event => log(mode + '=' + event.target.value);
    }
  });
}
</script>
"""

INNER = """<!DOCTYPE html><title>Inner NAME</title>
<style>iframe { display: block; border: 0 } button { width: 120px; height: 30px; border: 0; border-radius: 0 }</style>
<button id=b-NAME class="dup pick" style="background: rgb(COLOUR)" onclick="tell('NAME')">Button NAME</button>
<input id=i-NAME aria-label="Field NAME" oninput="tell('NAME=' + this.value)">
<a id=l-NAME href="/inner?name=NAME2" onmouseenter="tell('over-NAME')">Link NAME</a>
<button id=a-NAME onclick="alert('Hello NAME'); tell('answered-NAME')">Alert NAME</button>
<button id=m-NAME onclick="setTimeout(() => document.body.insertAdjacentHTML('beforeend', '<b id=late-NAME>Late NAME</b>'), 300)">Later NAME</button>
<button id=s-NAME onclick="const end = Date.now() + 15000; while (Date.now() < end);">Spin NAME</button>
NESTED
<script>function tell(what) { top.postMessage(what, '*'); }</script>
"""
NESTED = '<iframe id=back title="Back" src="http://127.0.0.1:PORT/inner?name=back" width=380 height=110></iframe>'
# The colour of the button of each document, by which a picture of it is told from one of another.
COLOURS = {"top": (200, 0, 0), "open": (200, 100, 0), "closed": (100, 100, 0), "same": (0, 128, 0), "other": (0, 0, 200),
           "back": (128, 0, 128), "far": (0, 128, 128)}

# The outline of the page, with `e#` for each ref.
OUTLINE = """heading "Top" ref=e# level=1
button "Top" ref=e#
iframe "Same" ref=e#
  button "Button same" ref=e#
  textbox "Field same" ref=e# editable
  link "Link same" ref=e# url="http://127.0.0.1:PORT/inner?name=same2"
  button "Alert same" ref=e#
  button "Later same" ref=e#
  button "Spin same" ref=e#
iframe "Other" ref=e#
  button "Button other" ref=e#
  textbox "Field other" ref=e# editable
  link "Link other" ref=e# url="http://localhost:PORT/inner?name=other2"
  button "Alert other" ref=e#
  button "Later other" ref=e#
  button "Spin other" ref=e#
  iframe "Back" ref=e#
    button "Button back" ref=e#
    textbox "Field back" ref=e# editable
    link "Link back" ref=e# url="http://127.0.0.1:PORT/inner?name=back2"
    button "Alert back" ref=e#
    button "Later back" ref=e#
    button "Spin back" ref=e#
iframe ref=e#
  button "Doc" ref=e#
button "Shadow open" ref=e#
textbox "Field open" ref=e# editable
button "Shadow closed" ref=e#
textbox "Field closed" ref=e# editable
iframe "Far" ref=e#
  button "Button far" ref=e#
  textbox "Field far" ref=e# editable
  link "Link far" ref=e# url="http://localhost:PORT/inner?name=far2"
  button "Alert far" ref=e#
  button "Later far" ref=e#
  button "Spin far" ref=e#"""


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        route, _, query = self.path.partition("?")
        query = urllib.parse.parse_qs(query)
        port = str(self.server.server_address[1])
        if route == "/":
            body = PAGE
        else:
            name = query["name"][0]
            colour = ", ".join(map(str, COLOURS.get(name, (128, 128, 128))))
            body = INNER.replace("NESTED", NESTED if "nest" in query else "").replace("COLOUR", colour).replace("NAME", name)
        body = body.replace("PORT", port).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except OSError:
            pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
port = str(server.server_address[1])

control = proto.ControlConnection(path, "control-frames.py", True)
control.sock.settimeout(40)
assert "elements_in_frames" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "url": f"http://127.0.0.1:{port}/", "width": 600, "height": 700})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def done(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "done", (kind, fields, answer)
    return answer


def error(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "error", (kind, fields, answer)
    return answer["message"]


def told(*expected):
    """Wait until the page was told EXPECTED and nothing else since the last call: a frame of another process tells
    the page after its click is answered."""
    seen, deadline = ask("eval", source="clicks.splice(0)")["value"], time.monotonic() + 10
    while len(seen) < len(expected) and time.monotonic() < deadline:
        seen += ask("eval", source="clicks.splice(0)")["value"]
    assert seen == list(expected), (seen, expected)


def has_its_frames(text):
    """Whether each frame of the outline TEXT has its document below it.  A frame is one line when the process that
    hosts its document was slow to answer."""
    lines = text.split("\n") + [""]
    indent = [len(line) - len(line.lstrip()) for line in lines]
    return all(indent[place + 1] > indent[place] for place, line in enumerate(lines[:-1])
               if line.lstrip().startswith("iframe "))


def outline(**fields):
    """Return the outline of the page, or of what FIELDS names, with the documents of its frames."""
    for _ in range(20):
        answer = ask("request_snapshot", limit=100000, **fields)
        assert answer["type"] == "snapshot" and "next" not in answer, answer
        if has_its_frames(answer["text"]):
            break
    return answer["text"]


def ref_of(text, line):
    """Return the ref of the element whose line of the outline TEXT begins with LINE, without what it is below."""
    found = [re.search(r" ref=(e\d+)", each).group(1) for each in text.split("\n")
             if each.strip().startswith(line + " ref=")]
    assert len(found) == 1, (line, text)
    return found[0]


def png(file):
    """Return the width and the height of the PNG in FILE, which has eight bits for each of red, green, blue and
    alpha, and its rows of bytes."""
    with open(file, "rb") as source:
        data = source.read()
    width, height, depth, colour_type, _, _, interlaced = struct.unpack(">IIBBBBB", data[16:29])
    assert (depth, colour_type, interlaced) == (8, 6, 0), (depth, colour_type, interlaced)
    packed, at = b"", 8
    while at < len(data):
        length, kind = struct.unpack(">I4s", data[at:at + 8])
        if kind == b"IDAT":
            packed += data[at + 8:at + 8 + length]
        at += length + 12
    raw, stride = zlib.decompress(packed), width * 4
    rows, before = [], bytes(stride)
    for y in range(height):
        kind, row = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            left, up, corner = row[x - 4] if x >= 4 else 0, before[x], before[x - 4] if x >= 4 else 0
            nearest = min((left, up, corner), key=lambda value: abs(left + up - corner - value))
            row[x] = (row[x] + (0, left, up, (left + up) // 2, nearest)[kind]) & 255
        rows.append(row)
        before = row
    return width, height, rows


# The documents of the frames load after that of the page, and a selector finds what is in them once they have.
assert done("wait_for_load")["status"] == 200
for name in ("same", "other", "back", "far", "doc"):
    done("wait_for", selector=f"#b-{name}")

# The outline has the document of each frame below the line of the frame, whichever process hosts it, and what is in
# a shadow tree in the place of its host.  The frame that does not show is not in it.  Two outlines that are made at
# once give an element the same ref, and no two elements one.
second = proto.ControlConnection(path, "control-frames.py")
second.sock.settimeout(40)
for attempt in range(20):
    for connection in (control, second):
        connection.send({"type": "request_snapshot", "view": view, "request": 1000 + attempt, "limit": 100000})
    texts = []
    for connection in (control, second):
        while (answer := connection.receive()).get("request") != 1000 + attempt:
            pass
        assert answer["type"] == "snapshot" and "next" not in answer, answer
        texts.append(answer["text"])
    if all(has_its_frames(each) for each in texts):
        break
second.close()
text = texts[0]
assert texts[1] == text, texts
assert re.sub(r"ref=e\d+", "ref=e#", text) == OUTLINE.replace("PORT", port), text
refs = re.findall(r"ref=(e\d+)", text)
assert len(set(refs)) == len(refs), text
assert outline() == text
# It is cut as that of one document is.
for _ in range(20):
    pieces, offset = [], 0
    while offset is not None:
        piece = ask("request_snapshot", limit=300, offset=offset)
        pieces.append(piece["text"])
        offset = piece.get("next")
    if "\n".join(pieces) == text:
        break
assert len(pieces) > 4 and "\n".join(pieces) == text, pieces
# That of an element has the frames in it, and that of an element in a frame is found as any element is.
assert outline(selector="#other") == "\n".join(line for line in text.split("\n")
                                               if re.search("(Other|other|Back|back)\"", line)), outline(selector="#other")
assert outline(ref=ref_of(text, 'iframe "Back"')).startswith('iframe "Back" ref='), text
link = ref_of(text, 'link "Link back"')
assert outline(selector="#l-back") == f'link "Link back" ref={link} url="http://127.0.0.1:{port}/inner?name=back2"'

# A click finds its element by a selector in a frame of the page's process, in one of another process, in a frame of
# that one, in a document that the page wrote itself and in the shadow trees.  The last frame is scrolled into view.
for selector, name in (("#top", "top"), ("#b-same", "same"), ("#b-other", "other"), ("#b-back", "back"),
                       ("#b-doc", "doc"), ("#b-open", "open"), ("#b-closed", "closed"), ("#b-far", "far")):
    done("click", selector=selector)
    told(name)
assert ask("eval", source="scrollY > 1000")["value"] is True
# And by a ref.
for line, name in (('button "Button same"', "same"), ('button "Button other"', "other"), ('button "Button back"', "back"),
                   ('button "Shadow closed"', "closed"), ('button "Top"', "top")):
    done("click", ref=ref_of(text, line))
    told(name)

# A selector is looked up in the document, then in its shadow trees, then in the documents of its frames, and what it
# finds is the first match that shows.  It does not match from one of them into another.
done("click", selector=".dup")
told("open")
done("click", selector=".pick")
told("same")
# The documents of the process of the page come before those of another, wherever their frames are.
done("click", selector="#b-other, #b-back")
told("back")
assert error("click", selector="#same #b-same", timeout=300) == "nothing matches #same #b-same, after 300 ms"
assert error("click", selector="open-box #b-open", timeout=300) == "nothing matches open-box #b-open, after 300 ms"
# What is in a frame that does not show does not show, whichever process hosts its document.
for name in ("gone", "away", "veiled"):
    assert error("click", selector=f"#b-{name}", timeout=300) == f"nothing that matches #b-{name} shows, after 300 ms"
    assert error("fill", selector=f"#i-{name}", text="no", timeout=300) == f"nothing that matches #i-{name} shows, after 300 ms"
    assert error("wait_for", selector=f"#b-{name}", timeout=300) == f"nothing that matches #b-{name} shows, after 300 ms"
told()
assert error("click", selector="#b-", timeout=300) == "nothing matches #b-, after 300 ms"
assert error("click", selector="#b-[") == "#b-[ is not a selector"

# fill and press type where the element is.
for name in ("same", "other", "back", "open", "closed", "far"):
    done("fill", selector=f"#i-{name}", text=f"to {name}")
    told(f"{name}=to {name}")
field = ref_of(text, 'textbox "Field other"')
done("fill", ref=field, text="by ref")
told("other=by ref")
done("press", selector="#i-other", key="!")
told("other=by ref!")
done("press", selector="#i-back", key="?")
told("back=to back?")
done("press", ref=ref_of(text, 'textbox "Field same"'), key="x")
told("same=to samex")
assert error("fill", selector="#b-other", text="no") == "what #b-other finds is neither a text field nor a select"
assert f'textbox "Field other" ref={field} value="by ref!"' in outline(), outline()
# A fill with keys types in the frame too, key by key.
done("fill", selector="#i-other", text="ok", keys=True)
told("other=o", "other=ok")

# hover moves the pointer there, and scrolls the frame into view.
assert ask("eval", source="scrollTo(0, 0); scrollY")["value"] == 0
for name in ("far", "same", "other", "back"):
    done("hover", selector=f"#l-{name}")
    told(f"over-{name}")

# wait_for waits for what a frame gets later.
done("click", selector="#m-other")
assert error("wait_for", selector="#late-nowhere", timeout=200) == "nothing matches #late-nowhere, after 200 ms"
done("wait_for", selector="#late-other")
done("click", selector="#m-back")
done("wait_for", selector="#late-back")
assert '\n  text "Late other"\n' in outline(), outline()

# A screenshot is of the element alone.
directory = tempfile.mkdtemp()
for selector in ("#b-same", "#b-other", "#b-back", "#b-closed"):
    saved = control.ask({"type": "screenshot", "view": view, "kind": "element", "selector": selector,
                         "path": os.path.join(directory, "element.png")})
    assert saved["type"] == "screenshot_saved", (selector, saved)
    width, height, rows = png(saved["path"])
    assert (width, height) == (120, 30), (selector, width, height)
    for x, y in ((2, 2), (117, 27)):
        assert tuple(rows[y][x * 4:x * 4 + 3]) == COLOURS[selector[3:]], (selector, x, y, tuple(rows[y][x * 4:x * 4 + 4]))
    os.remove(saved["path"])
os.rmdir(directory)

# A dialog that a frame opens is one of the view, and what the click was for goes on when it is answered.
for name in ("other", "back"):
    clicked = done("click", selector=f"#a-{name}")
    assert clicked["dialog"]["message"] == f"Hello {name}", clicked
    assert "a dialog holds the page up" in error("click", selector="#top", timeout=300)
    assert done("dialog_closed", id=clicked["dialog"]["id"], accepted=True)["dialog"] is None
    told(f"answered-{name}")

# A frame whose process is busy does not hold up what the rest of the page has, and is one line of the outline.
spinner = proto.ControlConnection(path, "control-frames.py")
spinner.sock.settimeout(40)
spinner.send({"type": "click", "view": view, "request": 1, "selector": "#s-other", "timeout": 30000})
time.sleep(0.5)
started = time.monotonic()
done("click", selector="#top")
assert time.monotonic() - started < 2.5, time.monotonic() - started
told("top")
busy = ask("request_snapshot", limit=100000)["text"].split("\n")
place = [each.startswith('iframe "Other" ref=') for each in busy].index(True)
assert busy[place + 1].startswith("iframe ref=") and '  button "Button same"' in " ".join(busy), busy
silent = error("click", selector="#b-nowhere", timeout=2500)
assert silent == ("a frame of the page gave no answer, and the rest of the page does not have what #b-nowhere matches,"
                  " after 2500 ms"), silent
# Whether a frame in a document of the busy process shows is not known, so what is in it is left alone.
unknown = error("click", selector="#b-back", timeout=2500)
assert unknown == "nothing that matches #b-back shows, after 2500 ms", unknown
while (answer := spinner.receive()).get("request") != 1:
    pass
assert answer["type"] == "done", answer
spinner.close()

# The ref of an element names nothing once its frame shows another document, and the next outline has that one.
done("click", selector="#l-other")
told("over-other")
done("wait_for", selector="#b-other2")
stale = ref_of(text, 'button "Button other"')
assert error("click", ref=stale) == f"{stale} names no element of the page as it is now: take a new snapshot for the refs of the page"
after = outline()
assert 'iframe "Back"' not in after and ref_of(after, 'button "Top"') == ref_of(text, 'button "Top"'), after
assert ref_of(after, 'button "Button other2"') not in refs, after
# NB: The pointer rests where the link was, and the document that the frame shows now has a link there too.
told("over-other2")
done("click", ref=ref_of(after, 'button "Button other2"'))
told("other2")

# A frame that shows later has its elements found.
assert ask("eval", source="document.getElementById('away').style.display = 'block'; 1")["value"] == 1
done("fill", selector="#i-away", text="shown")
told("away=shown")
# And none of them shows once the frame is hidden again, whatever names the element.
shown = ref_of(outline(), 'button "Button away"')
assert ask("eval", source="document.getElementById('away').style.visibility = 'hidden'; 1")["value"] == 1
assert error("click", ref=shown, timeout=300) == f"{shown} does not show, after 300 ms"

# A script runs in the document of the page.
assert ask("eval", source="document.querySelector('#b-same') === null && frames.length")["value"] == 7

done("close_view")
control.close()
print("control-frames: ok")
