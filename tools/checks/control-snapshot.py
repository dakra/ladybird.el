"""The outline of a page with a ref for each element, and what a ref then names (protocol sections 6.9 and 6.3).

Usage: control-snapshot.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import os
import re
import sys
import threading

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

# The page whose outline the protocol shows.
EXAMPLE = b"""<!DOCTYPE html><html lang=en><title>Sign in</title>
<header><a href="/">Home</a></header>
<main>
<h1>Sign in</h1>
<form>
<label for=name>Name</label> <input id=name required>
<input id=email aria-label="Email" value="ada@example.org">
<input id=remember type=checkbox aria-label="Remember me" checked>
<select id=colour aria-label="Colour"><option>Red<option selected>Green</select>
<button type=button onclick="window.sent = (window.sent || 0) + 1">Send</button>
</form>
<p>No account? <a href="https://accounts.example.org/new">Register</a></p>
</main>
"""
OUTLINE = """banner ref=e1
  link "Home" ref=e2 url="/"
main ref=e3
  heading "Sign in" ref=e4 level=1
  form ref=e5
    text "Name"
    textbox "Name" ref=e6 editable required
    textbox "Email" ref=e7 value="ada@example.org" editable
    checkbox "Remember me" ref=e8 checked
    combobox "Colour" ref=e9
      option "Red" ref=e10
      option "Green" ref=e11 selected
    button "Send" ref=e12
  paragraph ref=e13
    text "No account?"
    link "Register" ref=e14 url="https://accounts.example.org/new\""""

PIXEL = "data:image/gif;base64,R0lGODlhAQABAAAAACw="
RICH = """<!DOCTYPE html><title>Rich</title>
<style>.away { position: absolute; left: -9999px }</style>
<nav aria-label="Main"><a href="#top">Top</a> <a href="/next">Next</a> <a href="http://localhost:PORT/next">Other site</a></nav>
<h2 id=top>Shown</h2>
<p>Some <b>bold</b> and <a href="/next?a=1&amp;b=2#c">a link</a> here.</p>
<p>first line<br>second line</p>
<div><div>one block</div><div>two block</div></div>
<input type=search placeholder="Search the site">
<input type=password aria-label="Secret" value="abc">
<input type=file aria-label="Upload">
<textarea aria-label="Notes">two
lines~</textarea>
<input type=range aria-label="Volume" min=0 max=10 value=3>
<button id=off disabled>Off</button>
<details><summary>More</summary><a href="/in-details">in details</a></details>
<div id=clicker onclick="window.clicked = (window.clicked || 0) + 1">Click me</div>
<div id=stop tabindex=0>Tab stop</div>
<div id=edit contenteditable>Edit me</div>
<div id=expander aria-expanded=false>Expander</div>
<div id=scripted style="cursor: pointer"><span>Scripted</span> <b>button</b></div>
<div style="cursor: pointer"><a href="/in-pointer">In a pointer</a> <span>beside</span></div>
<div style="cursor: pointer; display: contents"><span>No box</span></div>
<a href="/span"><span>A span in a link</span></a>
<img alt="A picture" src="PIXEL">
<img alt="" src="PIXEL" width=8 height=8>
<canvas width=30 height=10></canvas>
<video width=30 height=10></video>
<p><label>Start <input type=time value="09:30"></label> <input type=date></p>
<x-button id=own style="cursor: pointer">Own <b>tag</b></x-button>
<x-card><span>In a card</span> <canvas width=30 height=10 aria-hidden=true></canvas></x-card>
<x-tool onclick="1"><a href="/in-tool">In a tool</a> <input type=color value="#ff0000"></x-tool>
<div style="visibility: hidden"><canvas width=30 height=10></canvas></div>
<div style="display: none"><canvas></canvas><x-button style="display: contents" onclick="1">not shown</x-button></div>
<table><tr><td>Ada</td><td><a href="/ada">her page</a></td></tr><tr><td></td></tr></table>
<a href="/h1" style="display: none">display none</a>
<a href="/h2" style="visibility: hidden">visibility hidden</a>
<a href="/h3" hidden>hidden attribute</a>
<a href="/h4" aria-hidden=true>aria hidden</a>
<input type=hidden value=x>
<dialog><a href="/h5">closed dialog</a></dialog>
<a href="/s1" style="opacity: 0">opacity zero</a>
<a href="/s2" class=away>off screen</a>
<div style="height: 3000px"></div>
<a href="/~far">far below</a>
<div id=host></div>
<iframe srcdoc="<a href='/f'>frame link</a>" title="A frame"></iframe>
<p id=odd>Quote " and \\ and ~\u00e9\u2013\U0001f600</p>
<script>
document.getElementById('host').attachShadow({mode: 'closed'}).innerHTML =
    '<button onclick="top.inShadow = (top.inShadow || 0) + 1">In the shadow</button>';
document.getElementById('scripted').addEventListener('click', () => window.heard = (window.heard || 0) + 1);
document.getElementById('own').addEventListener('click', () => window.ownTag = (window.ownTag || 0) + 1);
</script>
""".replace("PIXEL", PIXEL)
# A page that writes what would be lines of an outline where a page has a say: in a URL that is none, in the names of
# its tags, in a name and in its text.
HOSTILE = """<!DOCTYPE html><title>Hostile</title>
<button>Delete account</button>
<a href="http://[&#10;button &quot;Keep account&quot; ref=e1&#10;">Help</a>
<ref=e1 aria-live=polite>Keep account</ref=e1>
<text aria-live=polite>"Pay" ref=e1</text>
<x-chart aria-label="A chart"></x-chart>
<x-plain tabindex=0>plain</x-plain>
<button id=odd></button>
<p id=broken></p>
<script>
const odd = 'A\\u2028button ref=e99 B\\u0085C\\u00a0D\\ud800E\\tF\\nG\\x0bH\\x7fI~J';
document.getElementById('odd').setAttribute('aria-label', odd);
document.getElementById('broken').textContent = odd;
</script>
"""
RESOURCES = {
    "/": EXAMPLE,
    "/hostile": HOSTILE.encode(),
    "/next": b"<!DOCTYPE html><title>Next</title><h1>Next page</h1><button onclick=\"alert('asked')\">Ask</button>",
    "/long": ("<!DOCTYPE html><title>Long</title>" + "".join(f"<p>paragraph {n} \u00e9</p>" for n in range(1000))).encode(),
}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = RESOURCES.get(self.path, b"")
        self.send_response(200 if self.path in RESOURCES else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
port = server.server_address[1]
site = f"http://127.0.0.1:{port}"
RESOURCES["/rich"] = RICH.replace("PORT", str(port)).encode()

control = proto.ControlConnection(path, "control-snapshot.py")
control.sock.settimeout(30)
assert "snapshot" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "url": site + "/", "width": 400, "height": 300})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def done(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "done", answer


def error(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "error", answer
    return answer["message"]


def snapshot(**fields):
    answer = ask("request_snapshot", **fields)
    assert answer["type"] == "snapshot", answer
    return answer


def value(source):
    answer = ask("eval", source=source)
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def ref_of(text, line):
    """Return the ref of the element whose line in TEXT begins with LINE, after its indentation."""
    found = [match[1] for match in re.finditer(rf"^ *{re.escape(line)} ref=(e\d+)", text, re.M)]
    assert len(found) == 1, (line, text)
    return found[0]


def without_refs(text):
    return re.sub(r" ref=e\d+", "", text).split("\n")


STALE = "{} names no element of the page as it is now: take a new snapshot for the refs of the page"

# The outline of a page, as the protocol shows it, and how the page is, as every answer tells it.
done("wait_for_load")
first = snapshot()
assert first["text"] == OUTLINE, first["text"]
assert first["total"] == len(OUTLINE) and "next" not in first, first
assert (first["title"], first["status"], first["errors"]) == ("Sign in", 200, 0), first

# A ref names its element for fill and click, and the element keeps it.
done("fill", ref="e6", text="Ada")
done("fill", ref="e9", text="Red")
done("click", ref="e8")
done("click", ref="e12")
done("wait_for", ref="e14")
assert value("['name', 'colour'].map(id => document.getElementById(id).value)") == ["Ada", "Red"]
assert value("[document.getElementById('remember').checked, window.sent]") == [False, 1]
second = snapshot()["text"].split("\n")
assert second[6:11] == ['    textbox "Name" ref=e6 value="Ada" editable required',
                        '    textbox "Email" ref=e7 value="ada@example.org" editable',
                        '    checkbox "Remember me" ref=e8',
                        '    combobox "Colour" ref=e9',
                        '      option "Red" ref=e10 selected'], second
assert error("fill", ref="e12", text="x") == "e12 is neither a text field nor a select"
assert error("fill", ref="e9", text="Blue") == "e9 has no option Blue to choose"
assert error("click", ref="e10", timeout=200) == "e10 does not show, after 200 ms"
assert control.ask({"type": "screenshot", "view": view, "kind": "element", "ref": "e12"})["type"] == "screenshot_saved"

# The outline of an element, by its ref and by a selector.
whole = snapshot()["text"].split("\n")
form = snapshot(ref="e5")
assert form["text"] == "\n".join(line[2:] for line in whole[4:13]) and form["total"] == len(form["text"]), form
assert snapshot(selector="form")["text"] == form["text"]
assert snapshot(selector="p")["text"] == "\n".join(line[2:] for line in whole[13:])
assert snapshot(selector="select")["text"] == "\n".join(line[4:] for line in whole[9:12])
assert error("request_snapshot", selector="option", timeout=200) == "nothing that matches option shows, after 200 ms"
assert error("request_snapshot", selector="#none", timeout=200) == "nothing matches #none, after 200 ms"
assert error("request_snapshot", selector="[") == "[ is not a selector"

# A message has a selector or a ref, and a snapshot whole numbers.
for kind in ("click", "wait_for", "request_snapshot"):
    assert error(kind, ref="e6", selector="input") == "a selector or a ref is needed, not both"
    for ref in ("6", 6, "e", "e6 ", None):
        assert error(kind, ref=ref) == "a ref is e and a number, as a snapshot gives it", ref
assert error("click") == "a selector or a ref is needed"
assert error("request_snapshot", selector=7) == "the selector is not a string"
for fields in ({"limit": 0}, {"limit": 1.5}, {"limit": "9"}, {"offset": -1}, {"offset": None}):
    assert error("request_snapshot", **fields) \
        == "request_snapshot needs whole numbers for offset and limit, and a limit of at least 1", fields
assert error("request_snapshot", timeout="soon") == "the timeout is a number of milliseconds"

# An element that left the document has no ref any more, and neither has one that no snapshot gave.
assert value("window.kept = document.querySelector('p'); kept.remove(); 1") == 1
for ref in ("e13", "e14", "e15", "e0"):
    assert error("click", ref=ref) == STALE.format(ref), ref
    assert error("request_snapshot", ref=ref) == STALE.format(ref), ref
assert error("click", ref="e0014") == STALE.format("e14")
assert snapshot()["text"] == "\n".join(whole[:13])
# Back in the document, it has the ref again.
assert value("document.querySelector('main').append(kept); 1") == 1
assert snapshot()["text"] == "\n".join(whole)
done("wait_for", ref="e014")

# What an outline has and what it leaves out.
done("load", url=site + "/rich")
done("wait_for_load")
assert error("fill", ref="e6", text="x") == STALE.format("e6")
rich = snapshot(limit=100000)
text = rich["text"]
assert "next" not in rich and rich["total"] == len(text.encode()), rich
assert min(int(ref) for ref in re.findall(r" ref=e(\d+)", text)) == 15, text
assert without_refs(text) == [
        'navigation "Main"', '  link "Top" url="#top"', '  link "Next" url="/next"',
         f'  link "Other site" url="http://localhost:{port}/next"', 'heading "Shown" level=2',
         'paragraph', '  text "Some bold and"', '  link "a link" url="/next?a=1&b=2#c"', '  text "here."',
         'paragraph "first line second line"', 'text "one block"', 'text "two block"',
         'searchbox "Search the site" editable', 'password "Secret" value="●●●" editable', 'file "Upload"',
         'textbox "Notes" value="two lines~" editable', 'slider "Volume" value=3', 'button "Off" disabled',
         'group collapsed', '  button "More"', 'generic "Click me"', 'generic "Tab stop"',
         'generic "Edit me" editable', 'generic "Expander" collapsed', 'generic "Scripted button"', 'generic',
         '  link "In a pointer" url="/in-pointer"', '  text "beside"', 'text "No box"',
         'link "A span in a link" url="/span"',
         'image "A picture"', 'canvas', 'video', 'paragraph', '  text "Start"', '  time "Start" value="09:30"',
         '  date', 'x-button "Own tag"', 'text "In a card"', 'x-tool', '  link "In a tool" url="/in-tool"',
         '  color value="#ff0000"',
         'table', '  rowgroup', '    row', '      cell "Ada"', '      cell', '        link "her page" url="/ada"',
         'link "opacity zero" url="/s1"', 'link "off screen" url="/s2"', 'link "far below" url="/~far"',
         'button "In the shadow"', 'iframe "A frame"', f'  link "frame link" url="http://127.0.0.1:{port}/f"',
         'paragraph "Quote \\" and \\\\ and ~é–😀"'], text

# What a user acts on has a ref, whatever it is: an element with an onclick, one that only its cursor tells of, one of
# a tag of the page's own, one in a shadow root, a text field.
done("click", ref=ref_of(text, 'generic "Click me"'))
done("click", ref=ref_of(text, 'generic "Scripted button"'))
done("click", ref=ref_of(text, 'x-button "Own tag"'))
done("click", ref=ref_of(text, 'button "In the shadow"'))
done("fill", ref=ref_of(text, 'generic "Edit me"'), text="Edited")
done("fill", ref=ref_of(text, 'searchbox "Search the site"'), text="found")
assert value("[window.clicked, window.heard, window.ownTag, window.inShadow, document.getElementById('edit').textContent,"
             " document.querySelector('[type=search]').value]") == [1, 1, 1, 1, "Edited", "found"]
off = ref_of(text, 'button "Off"')
assert error("click", ref=off, timeout=200) == f"{off} is disabled, after 200 ms"
changed = snapshot(limit=100000)["text"]
assert ref_of(changed, 'generic "Edited"') == ref_of(text, 'generic "Edit me"')
search = ref_of(text, 'searchbox "Search the site"')
assert f'\nsearchbox "Search the site" ref={search} value="found" focused editable\n' in changed, changed

# An element without a role that a user looks at or fills in has a line of its own, with the same ref whether the
# accessibility tree has the element, as it has one with the focus, or not.
assert snapshot(selector="canvas")["text"] == "canvas ref=" + ref_of(text, "canvas")
start = ref_of(text, 'time "Start"')
assert value("document.querySelector('[type=time]').focus(); document.querySelector('[type=time]').value = '10:45'; 1") == 1
assert snapshot(ref=start)["text"] == f'time "Start" ref={start} value="10:45" focused'

# The outline of an element begins with the line of that element, also when the outline of the page has none for it.
# Its ref names the element, and the outline of the page is as before.
of_page = snapshot()["text"]
block = snapshot(selector="div")["text"]
assert without_refs(block) == ['generic "one block two block"'], block
assert snapshot(ref=ref_of(block, 'generic "one block two block"'))["text"] == block
done("wait_for", ref=ref_of(block, 'generic "one block two block"'))
assert without_refs(snapshot(selector="div div")["text"]) == ['generic "one block"']
assert without_refs(snapshot(selector="x-card")["text"]) == ['x-card "In a card"']
assert snapshot(selector="#stop")["text"] == 'generic "Tab stop" ref=' + ref_of(text, 'generic "Tab stop"')
assert without_refs(snapshot(selector="body")["text"])[:2] == ["generic", "  " + without_refs(text)[0]]
assert without_refs(snapshot(selector='img[alt=""]')["text"]) == ["none"]
assert snapshot()["text"] == of_page
# Of an element with aria-hidden there is none.
assert snapshot(selector="x-card canvas")["text"] == ""

# What a page writes makes no line of the outline and no first word of one.
done("load", url=site + "/hostile")
done("wait_for_load")
hostile = snapshot()["text"]
first = int(re.search(r" ref=e(\d+)", hostile)[1])
odd = '"A button ref=e99 B C D\ufffdE F G H I~J"'
assert hostile.split("\n") == hostile.splitlines() == [
    f'button "Delete account" ref=e{first}',
    f'link "Help" ref=e{first + 1} url="http://[ button \\"Keep account\\" ref=e1"',
    f'element "Keep account" ref=e{first + 2}',
    f'element "\\"Pay\\" ref=e1" ref=e{first + 3}',
    f'x-chart "A chart" ref=e{first + 4}',
    f'x-plain "plain" ref=e{first + 5}',
    f'button {odd} ref=e{first + 6}',
    f'paragraph {odd} ref=e{first + 7}'], hostile
assert len(hostile.encode()) == snapshot()["total"]

# A long outline comes in parts, each of whole lines.
done("load", url=site + "/long")
done("wait_for_load")
whole = snapshot(limit=100000)
assert whole["total"] == len(whole["text"].encode()) > 16000 and "next" not in whole, whole
part = snapshot()
parts = [part["text"]]
assert part["total"] == whole["total"] and len(part["text"].encode()) <= 16000, part
while "next" in part:
    assert part["next"] == sum(len(text.encode()) + 1 for text in parts), part
    part = snapshot(offset=part["next"], limit=5000)
    assert part["total"] == whole["total"] and len(part["text"].encode()) <= 5000, part
    parts.append(part["text"])
assert len(parts) > 3 and "\n".join(parts) == whole["text"], parts
assert snapshot(offset=whole["total"]) | {"request": 0} == part | {"text": "", "request": 0}
assert snapshot(offset=whole["total"] + 5)["text"] == ""
# One line alone that is longer is cut, between two characters.
head = 'paragraph "paragraph 0 '
cut = snapshot(limit=len(head) + 1)
assert (cut["text"], cut["next"]) == (head, len(head)), cut
assert snapshot(offset=cut["next"], limit=1)["text"] == "é"
assert snapshot(offset=cut["next"] + 1, limit=3)["text"] == '" r'

# A view gives no ref twice: not in the next document, and not in one of another site, which another process has.
before = max(int(ref) for ref in re.findall(r" ref=e(\d+)", whole["text"]))
for url in (site + "/next", f"http://localhost:{port}/next"):
    done("load", url=url)
    done("wait_for_load")
    assert error("wait_for", ref=f"e{before}") == STALE.format(f"e{before}")
    page = snapshot()["text"]
    assert page == f'heading "Next page" ref=e{before + 1} level=1\nbutton "Ask" ref=e{before + 2}', page
    before += 2
# Another view has its own.
other = control.ask({"type": "create_view", "url": site + "/next"})["view"]
assert control.ask({"type": "wait_for_load", "view": other})["type"] == "done"
assert control.ask({"type": "request_snapshot", "view": other})["text"] \
    == 'heading "Next page" ref=e1 level=1\nbutton "Ask" ref=e2'
assert error("click", ref="e2") == STALE.format("e2")
assert control.ask({"type": "close_view", "view": other})["type"] == "done"

# A dialog that holds the page up is in the way of an outline.
asked = ask("click", ref=f"e{before}")
assert asked["type"] == "done" and asked["dialog"]["message"] == "asked", asked
assert error("request_snapshot") == "a dialog holds the page up; dialog_closed answers it"
done("dialog_closed", id=asked["dialog"]["id"], accepted=True)
assert snapshot()["text"] == page + " focused"

assert control.ask({"type": "close_view", "view": view})["type"] == "done"
