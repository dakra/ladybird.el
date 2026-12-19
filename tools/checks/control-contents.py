"""An element without a box of its own, as one with `display: contents`, shows as what is in it does (protocol section
6.3).

Usage: control-contents.py SOCKET, with no client connected to the server on SOCKET.
"""

import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

PAGE = """<!DOCTYPE html><title>Contents</title>
<style>body { margin: 0 } .c, x-search { display: contents } .b { width: 60px; height: 20px } .far { margin-top: 2000px }</style>
<main class=c><div class=c><div class=b>in two</div></div></main>
<p><span id=text class=c onclick="clicked('text')">only text</span></p>
<x-search id=shadow onclick="clicked('shadow')"></x-search>
<x-search id=slotted><div class=b>in a slot</div></x-search>
<div id=empty class=c></div>
<div id=seen class=c><div class=b style="opacity: 0">transparent</div></div>
<div id=space class=c> <span></span> </div>
<div id=portal onclick="clicked('portal')"><div class=b style="position: fixed; right: 0; top: 0">in a portal</div></div>
<span id=modal><dialog aria-label=Modal><div class=b>in a dialog</div></dialog></span>
<a id=floats href="javascript:clicked('floats')"><div class=b style="float: left">floats</div></a>
<div id=collapsed style="height: 0; overflow: hidden"><div class=b>collapsed</div></div>
<div id=none class=c><div style="display: none">none</div></div>
<div id=hidden class=c style="visibility: hidden">text<div class=b>hidden</div></div>
<div id=shown class=c style="visibility: hidden">text<div class=b style="visibility: visible">shown</div></div>
<div style="display: none"><div id=inside class=c>text<div class=b>inside</div></div></div>
<details><summary>More</summary><div id=closed class=c>text<div class=b>closed</div></div></details>
<div class=far></div>
<div id=far class=c onclick="clicked('far')"><div style="display: none">none</div><div class=b>far</div></div>
<div class=far></div>
<section><div class=far></div><a id=link class=c href="javascript:clicked('link')">far text</a><div class=far></div></section>
<div id=picture class=c><div style="width: 50px; height: 30px; background: red"></div><div style="width: 70px; height: 10px"></div></div>
<iframe width=200 height=100 srcdoc="<main id=framed style='display: contents' onclick='parent.clicked(`framed`)'>in a frame</main>"></iframe>
<script>
heard = [];
function clicked(name) { heard.push(name); }
document.getElementById("shadow").attachShadow({ mode: "closed" }).innerHTML = "<button>In the shadow</button>";
document.getElementById("slotted").attachShadow({ mode: "open" }).innerHTML =
    "<div id=in-slot style='display: contents' onclick='clicked(`in-slot`)'><slot></slot></div>";
</script>"""

control = proto.ControlConnection(path, "control-contents.py")
control.sock.settimeout(60)
view = control.ask({"type": "create_view", "url": "about:blank", "width": 400, "height": 300})["view"]


def ask(type, **fields):
    return control.ask({"type": type, "view": view, **fields})


def done(type, **fields):
    answer = ask(type, **fields)
    assert answer["type"] != "error", (type, fields, answer)
    return answer


done("load_html", html=PAGE)
done("wait_for_load")

# What shows is waited for, and has an outline.
for selector in ("main", "#text", "#shadow", "#slotted", "#shown", "#far", "#link", "#picture", "#framed", "#portal", "#floats", "#in-slot"):
    done("wait_for", selector=selector, timeout=2000)
main = done("request_snapshot", selector="main", timeout=2000)["text"]
assert main.startswith('main "in two" ref='), main
done("wait_for", ref=main.split("ref=")[1].split()[0], timeout=2000)
assert "In the shadow" in done("request_snapshot", selector="#shadow", timeout=2000)["text"]

# What does not show in it does not make it show.
for selector in ("#empty", "#space", "#none", "#hidden", "#inside", "#closed", "#collapsed", "#modal", "#seen"):
    answer = ask("wait_for", selector=selector, timeout=200)
    assert answer.get("message") == f"nothing that matches {selector} shows, after 200 ms", (selector, answer)

# It is clicked where something in it is, which is scrolled into view.
for name in ("text", "shadow", "far", "link", "framed", "portal", "floats", "in-slot"):
    done("click", selector=f"#{name}", timeout=2000)
    assert done("eval", source="heard.splice(0)")["value"] == [name], name
done("hover", selector="#far", timeout=2000)
assert done("eval", source="document.querySelector('#far:hover') != null")["value"] is True

# Its screenshot holds the boxes of what is in it.
file = done("screenshot", kind="element", selector="#picture", timeout=2000)["path"]
with open(file, "rb") as image:
    size = struct.unpack(">II", image.read(24)[16:])
os.remove(file)
assert size == (70, 40), size

done("eval", source="document.querySelector('dialog').showModal()")
assert "dialog \"Modal\"" in done("request_snapshot", selector="#modal", timeout=2000)["text"]

# The overflow of the body and of the document element is that of the viewport. A link that shows nothing but what is
# transparent is not covered by what lies over the page.
done("load_html", html="<style>html, body { margin: 0; overflow: hidden }</style><a href=/><span style='position: absolute;"
     " top: 50px; opacity: 0'>skip</span></a><div style='position: fixed; inset: 0'>app</div>")
done("wait_for_load")
done("wait_for", selector="body", timeout=2000)
done("wait_for", selector="html", timeout=2000)
assert "covered_by" not in done("request_snapshot")

control.ask({"type": "close_view", "view": view})
control.close()
print("control-contents: ok")
