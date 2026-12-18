"""What the answer to a click, a press and a step through the history waits for in a page that asks the network
and shows the answer without a load (protocol section 6.3).

Usage: control-settles.py SOCKET, with no client connected to the server on SOCKET.
"""

import http.server
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]

# A site that fetches the part of a page and shows it at the next frame, as a single-page app does.
PAGE = b"""<!DOCTYPE html><title>one</title>
<a id=two href="/two">two</a>
<a id=chain href="/chain">chain</a>
<a id=leave href="/leave">leave</a>
<a id=told href="/told">told</a>
<a id=later href="/later">later</a>
<a id=asked href="/asked">asked</a>
<a id=script href="javascript:void(0)" onclick="show('/script', true)">script</a>
<button id=hang>hang</button>
<button id=plain>plain</button>
<form id=search><input id=q></form>
<main id=main>part one</main>
<script>
const frame = () => new Promise(requestAnimationFrame);
const part = async route => (await fetch("/part" + route)).text();
async function show(route, push) {
    let text = await part(route);
    if (route == "/chain")
        text += " " + await part("/more");
    if (route == "/leave") {
        location = "/other";
        return;
    }
    await frame();
    if (route == "/told")
        alert("told");
    if (push)
        history.pushState({}, "", route);
    document.title = route.slice(1) || "one";
    main.textContent = text;
}
document.addEventListener("click", event => {
    const link = event.target.closest("a");
    if (!link || link.id == "script")
        return;
    event.preventDefault();
    const route = link.getAttribute("href");
    if (route == "/later") {
        // The second of two tasks, which is queued when the page has told of the click.
        const channel = new MessageChannel();
        channel.port1.onmessage = event => event.data ? show(route, true) : channel.port2.postMessage(1);
        channel.port2.postMessage(0);
    } else if (route != "/asked" || confirm("asked"))
        show(route, true);
});
addEventListener("popstate", () => show(location.pathname, false));
search.addEventListener("submit", event => {
    event.preventDefault();
    show("/found", true);
});
hang.onclick = () => { fetch("/hang"); };
plain.onclick = () => { main.textContent = "plain"; };
</script>
"""


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path.startswith("/part/"):
            time.sleep(0.3)
            body, kind = b"part " + self.path[6:].encode(), "text/plain"
        elif self.path == "/hang":
            time.sleep(8)
            body, kind = b"late", "text/plain"
        elif self.path == "/other":
            body, kind = b"<!DOCTYPE html><title>other</title>", "text/html"
        else:
            body, kind = PAGE, "text/html"
        try:
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"

control = proto.ControlConnection(path, "control-settles.py", True)
control.sock.settimeout(60)
view = control.ask({"type": "create_view", "url": site + "/", "width": 300, "height": 200})["view"]
assert control.ask({"type": "wait_for_load", "view": view})["type"] == "done"


def timed(type, **fields):
    """Return the answer to a message of TYPE with FIELDS, and the seconds it took."""
    start = time.monotonic()
    answer = control.ask({"type": type, "view": view, **fields})
    return answer, time.monotonic() - start


def shown():
    answer = control.ask({"type": "eval", "view": view, "source": "main.textContent"})
    assert answer["type"] == "eval_result", answer
    return answer["value"]


def settled(answer, route, title):
    """Check that ANSWER is of a page that had shown ROUTE with TITLE."""
    assert answer["type"] == "done" and "settled" not in answer, answer
    assert (answer["url"], answer["title"], answer["loading"]) == (site + route, title, False), answer


# A click that sets no request off is answered at once.
answer, took = timed("click", selector="#plain")
settled(answer, "/", "one")
assert shown() == "plain" and took < 1, took

# A click on a link that fetches the next page and shows it at the next frame is answered with that page.
answer, took = timed("click", selector="#two")
settled(answer, "/two", "two")
assert shown() == "part two" and took >= 0.3, took

# So is one whose answer makes the page ask for more.
answer, took = timed("click", selector="#chain")
settled(answer, "/chain", "chain")
assert shown() == "part chain part more" and took >= 0.6, took

# So is one whose script asks two tasks later.
answer, took = timed("click", selector="#later")
settled(answer, "/later", "later")
assert shown() == "part later", shown()
answer, took = timed("history", delta=-1)
settled(answer, "/chain", "chain")

# A step through the history that the page shows so too.
answer, took = timed("history", delta=-1)
settled(answer, "/two", "two")
assert shown() == "part two", shown()
answer, took = timed("history", delta=1)
settled(answer, "/chain", "chain")
assert shown() == "part chain part more", shown()

# A key that sends a form which the page handles so.
answer, took = timed("press", selector="#q", key="Return")
settled(answer, "/found", "found")
assert shown() == "part found", shown()

# A dialog that the page opens with what it got holds the click up, and its answer waits for the rest.
answer, took = timed("click", selector="#told")
assert answer["type"] == "done" and "settled" not in answer and answer["url"] == site + "/found", answer
assert answer["dialog"] is not None and answer["dialog"]["message"] == "told", answer
answer, took = timed("dialog_closed", id=answer["dialog"]["id"], accepted=True)
settled(answer, "/told", "told")
assert shown() == "part told", shown()

# So is one on a link that runs a script, which the view takes for a load of the document that it shows.
answer, took = timed("click", selector="#script")
settled(answer, "/script", "script")
assert shown() == "part script", shown()

# A dialog that the click opens before the page asks: the answer to the dialog waits for what the page then asks for.
answer, took = timed("click", selector="#asked")
assert answer["type"] == "done" and answer["dialog"]["message"] == "asked" and answer["url"] == site + "/script", answer
answer, took = timed("dialog_closed", id=answer["dialog"]["id"], accepted=True)
settled(answer, "/asked", "asked")
assert shown() == "part asked", shown()

# A request that does not end holds the answer up for three seconds, and the answer says so.
answer, took = timed("click", selector="#hang")
assert answer["type"] == "done" and answer["settled"] is False and 2.5 <= took < 5, (answer, took)
# The time that the message gives ends the wait sooner, and is no error.
answer, took = timed("click", selector="#hang", timeout=1000)
assert answer["type"] == "done" and answer["settled"] is False and 0.8 <= took < 2.5, (answer, took)
# A request from before the click is none of it.
answer, took = timed("click", selector="#plain")
settled(answer, "/asked", "asked")
assert shown() == "plain" and took < 1, took

# A load that the page begins with what it got is waited for.
answer, took = timed("click", selector="#leave")
settled(answer, "/other", "other")

control.ask({"type": "close_view", "view": view})
control.close()
print("control-settles: ok")
