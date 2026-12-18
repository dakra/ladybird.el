"""What lies over an element that cannot be clicked, and over the whole page (protocol sections 6.3 and 6.9).

Usage: control-covers.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import os
import re
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

# A link in a corner and one in the middle, under what a test adds.
PAGE = """<!DOCTYPE html><title>Covers</title><style>
body { margin: 0 }
main a { position: absolute; left: 10px; top: 10px }
main a + a { left: 380px; top: 290px }
.over { position: fixed; inset: 0; background: #0008 }
.box { position: fixed; left: 200px; top: 200px; width: 400px; height: 200px; background: #fff }
iframe { width: 100%; height: 100%; border: 0 }
</style><main><a id=corner href=/1>corner</a><a id=middle href=/2>middle</a></main>"""
COOKIES = "<div class=box role=dialog aria-label=Cookies><p>We use cookies<button>Reject</button></div>"
LONG = "n" * 300
SMALL_FRAME = "<iframe title=Small srcdoc='<button>Play</button>' style='display: block; width: 300px; height: 150px; margin: 0 auto'></iframe>"
PAGES = {
    "plain": "",
    "modal": "<dialog aria-label=Modal><button>ok</button></dialog><script>document.querySelector('dialog').showModal()</script>",
    "no-backdrop": "<style>::backdrop { display: none }</style><dialog aria-label=Modal><button>ok</button></dialog>"
                   "<script>document.querySelector('dialog').showModal()</script>",
    # The backdrop has nothing in it: the dialog is in it, beside it in an element, or beside it in the body.
    "around": f"<div class=over>{COOKIES}</div>",
    "wrapped": f"<div id=sdk><div class=over></div>{COOKIES}</div>",
    "beside": f"<div class=over></div>{COOKIES}",
    "shadow": f"<x-consent></x-consent><script>document.querySelector('x-consent').attachShadow({{ mode: 'closed' }}).innerHTML ="
              f" `<style>{'.over { position: fixed; inset: 0 } .box { position: fixed; inset: 100px }'}</style><div class=over></div>{COOKIES}`</script>",
    # The page and what lies over it are in slots of one element.
    "slotted": f"<x-app><div slot=over class=over>{COOKIES}</div></x-app><script>const app = document.querySelector('x-app');"
               "app.attachShadow({ mode: 'open' }).innerHTML = '<slot></slot><slot name=over></slot>';"
               "app.append(document.querySelector('main'))</script>",
    "low-bar": "<div class=over></div><div role=dialog aria-label=Cookies style='position: fixed; left: 0; right: 0; bottom: 0;"
               " height: 50px'><button>Reject</button></div>",
    # What lies on the backdrop in its middle comes before what lies on it elsewhere.
    "under-header": "<div class=over></div><header style='position: fixed; left: 60px; right: 0; top: 0; height: 64px'><a href=/3>"
                    "Site</a></header><div class=box><button>Reject</button></div>",
    # No element says that it is a dialog.
    "plain-box": "<div id=sdk><div class=over></div><div class=box><button>Reject</button></div></div>",
    "plain-beside": "<div class=over></div><div class=box><button>Reject</button></div>",
    "text": "<div class=over>Loading\n ...</div>",
    "long-name": f"<div class=over role=dialog aria-label='{LONG}'></div>",
    "frame": "<div class=over><iframe title=Consent src=/consent></iframe></div>",
    "other-site": "<div class=over><iframe title='Consent \"1\"' src=http://localhost:PORT/consent></iframe></div>",
    # A frame in a dialog or in a box is not what is to be dealt with, and neither is one that lies elsewhere on the
    # backdrop.
    "frame-in-dialog": f"<div class=over><div class=box role=dialog aria-label=Checkout>{SMALL_FRAME}<button>Close</button></div></div>",
    "frame-in-box": f"<div class=over><div class=box>{SMALL_FRAME}<button>Close</button></div></div>",
    "frame-beside": "<div class=over></div><div class=box><button>Reject</button></div>"
                    f"<div style='position: fixed; right: 0; bottom: 0; width: 120px; height: 90px'>{SMALL_FRAME}</div>",
    "tabindex": f"<div class=over></div><div class=over tabindex=-1>{COOKIES}</div>",
    # What does not cover the page: a box in the middle, a bar, and an application that is fixed to the viewport, with
    # the page's dialog in it or not.
    "box": COOKIES,
    "bar": "<div style='position: fixed; left: 0; right: 0; top: 0; height: 60px; background: #ccc' role=region aria-label=Bar></div>",
    "card": "<div style='position: absolute; left: 550px; top: 20px; width: 200px; height: 200px'><span id=price>12</span>"
            "<a href=/item aria-label=Chair style='position: absolute; inset: 0'></a>"
            "<div style='position: absolute; right: 0; bottom: 0; width: 60px; height: 60px'><button>Save</button></div></div>",
    "through": "<div class=over style='pointer-events: none'></div>",
}
# The link before the application is there for a screen reader alone, and the frame beside it lies over a corner of it.
APP = "<!DOCTYPE html><title>App</title><style>.app, .over { position: fixed; inset: 0; background: #fff }</style>" \
      "<a href=#main style='position: absolute; width: 1px; height: 1px; clip: rect(1px, 1px, 1px, 1px)'>Skip</a>" \
      "<input type=file style='position: absolute; left: 300px; opacity: 0'>" \
      "<div class=app><a href=/1>link</a>OVER</div>" \
      "<iframe id=chat style='position: fixed; right: 0; bottom: 0; width: 60px; height: 40px; border: 0' srcdoc='<button>Chat</button>'></iframe>"
RESOURCES = {
    "/consent": "<!DOCTYPE html><title>Consent</title><button>Reject</button>",
    "/app": APP.replace("OVER", ""),
    "/app-dialog": APP.replace("OVER", "<div class=over role=alertdialog aria-label=Leave><button>Stay</button></div>"),
}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        page = PAGES.get(self.path[1:])
        body = RESOURCES.get(self.path, "") if page is None else PAGE + page.replace("PORT", str(port))
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body.encode())))
        self.end_headers()
        self.wfile.write(body.encode())


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()

control = proto.ControlConnection(path, "control-covers.py")
control.sock.settimeout(30)
assert "covered_by" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "width": 800, "height": 600})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def load(name):
    assert ask("load", url=f"http://127.0.0.1:{port}/{name}")["type"] == "done", name
    assert ask("wait_for_load")["type"] == "done", name


def snapshot(**fields):
    answer = ask("request_snapshot", **fields)
    assert answer["type"] == "snapshot", answer
    return answer


def covered(selector, kind="click", timeout=200):
    """Return what the error of a message about the element that SELECTOR finds says lies over it, "" for nothing."""
    answer = ask(kind, selector=selector, timeout=timeout)
    assert answer["type"] == "error", answer
    match = re.fullmatch(rf"what {selector} finds is covered(?: by (.*))?, after {timeout} ms", answer["message"])
    assert match, answer
    return match[1] or ""


def without_ref(text):
    return re.sub(r" ref=e\d+$", "", text)


# What covers the page is named as its line begins, in the outline and in the error for each element under it, before
# any outline has given it a ref and after.
for name, cover in (("modal", 'dialog "Modal"'), ("no-backdrop", 'dialog "Modal"'), ("around", 'dialog "Cookies"'),
                    ("wrapped", 'dialog "Cookies"'), ("beside", 'dialog "Cookies"'), ("shadow", 'dialog "Cookies"'),
                    ("slotted", 'dialog "Cookies"'), ("low-bar", 'dialog "Cookies"'), ("under-header", "generic"),
                    ("frame-in-dialog", 'dialog "Checkout"'), ("frame-in-box", "generic"), ("frame-beside", "generic"),
                    ("tabindex", 'dialog "Cookies"'), ("plain-box", "generic"), ("plain-beside", "generic"),
                    ("text", 'generic "Loading ..."'), ("long-name", f'dialog "{LONG[:100]}…"'),
                    ("frame", 'iframe "Consent"'), ("other-site", 'iframe "Consent \\"1\\""')):
    load(name)
    timeout = 200
    if name in ("frame", "other-site"):
        # NB: The page has loaded before its frame has, and each process that hosts a frame takes its time to answer.
        assert ask("wait_for", selector="button")["type"] == "done", name
        timeout = 1000
    first = covered("#corner", timeout=timeout)
    assert without_ref(first) == cover, (name, first)
    assert covered("#middle", timeout=timeout) == covered("#corner", "hover", timeout) == first, (name, first)
    whole = snapshot(limit=100000)
    assert whole["covered_by"] == first, (name, first, whole)
    if cover != "generic" and name not in ("text", "long-name"):
        assert re.search(rf"^ *{re.escape(first)}( |$)", whole["text"], re.M), (name, first, whole)
    # Its ref leads to what is in it, and only the outline of the page tells of it.
    # A frame of another process that gives no outline in time is one line.
    for _ in range(10):
        of_cover = snapshot(ref=first.split("ref=")[1])
        if name != "other-site" or 'button "' in of_cover["text"]:
            break
        time.sleep(0.2)
    assert "covered_by" not in of_cover, (name, of_cover)
    if name != "long-name":
        assert of_cover["text"].startswith(first), (name, of_cover)
    if name not in ("text", "long-name"):
        assert re.search('button "(ok|Close|Reject)"', of_cover["text"]), (name, of_cover)

# The button in the cover can be clicked, and without the cover nothing is told of it.
load("beside")
assert ask("eval", source="document.querySelector('button').onclick = () =>"
                          " document.querySelectorAll('.over, .box').forEach(e => e.remove()); 1")["type"] == "eval_result"
cover = snapshot()["covered_by"]
button = re.search(r'button "Reject" ref=(e\d+)', snapshot(ref=cover.split("ref=")[1])["text"])[1]
assert ask("click", ref=button)["type"] == "done"
assert "covered_by" not in snapshot()
assert ask("hover", selector="#middle")["type"] == "done"

# What lies over a part of the page covers what is under it alone.
load("box")
assert "covered_by" not in snapshot()
assert without_ref(covered("#middle")) == 'dialog "Cookies"'
assert ask("hover", selector="#corner")["type"] == "done"
load("bar")
assert "covered_by" not in snapshot()
assert without_ref(covered("#corner")) == 'region "Bar"'
# A link that lies over what is beside it in the page is no backdrop of the button that lies on the link.
load("card")
assert without_ref(covered("#price")) == 'link "Chair"'
for name in ("plain", "through", "app"):
    load(name)
    assert "covered_by" not in snapshot(), name
# What a frame shows does not cover the frame.
load("app")
assert ask("wait_for", selector="button")["type"] == "done"
assert "covered_by" not in snapshot()
assert covered("#chat") == ""
load("app-dialog")
assert without_ref(snapshot()["covered_by"]) == 'alertdialog "Leave"'

# A ref that an error gave is no other element's.
load("beside")
given = covered("#corner")
refs = re.findall(r" ref=(e\d+)", snapshot()["text"])
assert len(refs) == len(set(refs)) and refs.count(given.split("ref=")[1]) == 1, (given, refs)
# A click whose time is over before the page answers takes no more than a ref or two from those to come.
before = max(int(ref[1:]) for ref in refs)
for _ in range(2):
    assert ask("eval", source="setTimeout(() => { const end = Date.now() + 400; while (Date.now() < end); }, 0); 1")["type"] == "eval_result"
    assert ask("click", selector="#corner", timeout=100)["type"] == "error"
assert ask("eval", source="document.body.insertAdjacentHTML('beforeend', '<button class=new>New</button>'); 1")["type"] == "eval_result"
new = int(re.search(r"ref=e(\d+)", snapshot(selector=".new")["text"])[1])
assert before < new <= before + 3, (before, new)
# An element that the pointer goes through has nothing over it.
load("plain")
assert ask("eval", source="document.querySelector('#corner').style.pointerEvents = 'none'; 1")["type"] == "eval_result"
assert covered("#corner") == ""

assert ask("close_view")["type"] == "done"
