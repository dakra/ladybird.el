"""What a control connection is told of the downloads of its pages (protocol sections 6.4 and 6.7).

Usage: control-downloads.py SOCKET, with the server on SOCKET started by zweipunkt.py --start-server,
which gives it the directory downloads beside the socket, and no client connected.
"""

import http.server
import os
import sys
import threading
import time
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path = sys.argv[1]
directory = os.path.join(os.path.dirname(os.path.abspath(path)), "downloads")

PAGE = b"""<!DOCTYPE html><title>Downloads</title>
<a id=file href="/file.txt">file</a>
<a id=slow href="/slow.bin">slow</a>
<a id=popup href="/file.txt?name=popup.txt" target=_blank>popup</a>
<a id=named href="/plain.txt" download="named.txt">named</a>
<button id=framed onclick="fromFrame()">framed</button>
<button id=later onclick="setTimeout(() => location.href = '/file.txt?name=later.txt', 500)">later</button>
<script>
const made = document.createElement("a");
made.id = "made";
made.textContent = "made";
made.href = window.URL.createObjectURL(new Blob(["a,b\\n1,2\\n"], {type: "text/csv"}));
made.download = "made.csv";
document.body.append(made);
// Follow a link in a frame that is gone before the response comes.
function fromFrame()
{
    const frame = document.createElement("iframe");
    frame.srcdoc = "<a href='/plain.txt?hold=1' download=framed.txt>framed</a>";
    frame.onload = () => {
        frame.contentDocument.querySelector("a").click();
        setTimeout(() => frame.remove(), 100);
    };
    document.body.append(frame);
}
</script>
"""
FILE = b"hello download\n"
# NB: The slow file takes 4 seconds, of which the message that is to give up on it waits one.
SLOW = bytes(range(256)) * 4096
CHUNK = 64 * 1024
DELAY = 0.25


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        route, _, query = self.path.partition("?")
        query = urllib.parse.parse_qs(query)
        body, kind, name = PAGE, "text/html; charset=utf-8", None
        if route == "/file.txt":
            body, kind, name = FILE, "text/plain", query.get("name", ["file.txt"])[0]
        elif route == "/plain.txt":
            body, kind = b"plain\n", "text/plain"
        elif route == "/slow.bin":
            body, kind, name = SLOW, "application/octet-stream", query.get("name", ["slow.bin"])[0]
        # NB: A message that is sent right after the one that asked for this comes before the download begins.
        if "hold" in query:
            time.sleep(0.5)
        self.send_response(200)
        self.send_header("Content-Type", kind)
        if name:
            self.send_header("Content-Disposition", f'attachment; filename="{name}"')
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            for start in range(0, len(body), CHUNK):
                self.wfile.write(body[start:start + CHUNK])
                if route == "/slow.bin":
                    time.sleep(DELAY)
        except OSError:
            pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"

control = proto.ControlConnection(path, "control-downloads.py", True)
control.sock.settimeout(40)
assert "control_downloads" in control.welcome["features"], control.welcome
view = control.ask({"type": "create_view", "url": site + "/", "width": 600, "height": 400})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": fields.pop("of", view), **fields})


def done(kind, **fields):
    answer = ask(kind, **fields)
    assert answer["type"] == "done", answer
    return answer


def told(answer):
    return [(download["name"], download["status"]) for download in answer.get("downloads", [])]


def listed():
    return next(entry for entry in control.ask({"type": "request_views"})["views"] if entry["view"] == view)


def saved(name):
    with open(os.path.join(directory, name), "rb") as file:
        return file.read()


def over(name, answer=None):
    """Return the answer that tells that the download NAME is completed: ANSWER, or one to a later message."""
    deadline = time.monotonic() + 30
    while True:
        if answer and told(answer):
            assert [told_name for told_name, _ in told(answer)] == [name], answer
            if told(answer)[0][1] != "in_progress":
                assert told(answer) == [(name, "completed")], answer
                return answer
        assert time.monotonic() < deadline, f"no answer told that {name} is over"
        time.sleep(0.05)
        answer = ask("eval", source="1")


assert "downloads" not in done("wait_for_load")

# The answer to a click on a link to a file has the download, which is over, and the page stays.
answer = done("click", selector="#file")
download, = answer["downloads"]
assert download == {
    "id": download["id"], "view": view, "url": site + "/file.txt", "name": "file.txt",
    "path": os.path.join(directory, "file.txt"), "status": "completed", "received": len(FILE), "total": len(FILE),
    "resumable": download["resumable"], "error": None}, download
assert (answer["url"], answer["title"], answer["loading"]) == (site + "/", "Downloads", False), answer
assert saved("file.txt") == FILE
# It is told once.
assert "downloads" not in ask("eval", source="1") and "downloads" not in listed()
assert told(done("click", selector="#file")) == [("file (1).txt", "completed")]

# One that takes longer than the message waits is an error that names it. The answers have it while it goes on,
# and a wait_for_load that comes then does not wait for it.
late = ask("click", selector="#slow", timeout=1000)
assert (late["type"], late["message"]) == (
    "error", "the click was made, but the download of slow.bin was not over after 1000 ms"), late
assert told(late) == [("slow.bin", "in_progress")] and late["downloads"][0]["total"] == len(SLOW), late
assert told(ask("eval", source="1")) == [("slow.bin", "in_progress")]
assert told(listed()) == [("slow.bin", "in_progress")]
assert told(done("wait_for_load")) == [("slow.bin", "in_progress")]
answer = over("slow.bin")
assert answer["downloads"][0]["received"] == len(SLOW) and saved("slow.bin") == SLOW, answer
assert "downloads" not in ask("eval", source="1")

# A URL that is a file leaves the page as it is. A wait_for_load waits for a download that begins while it waits,
# and gives up on it as a click does.
done("load", url=site + "/file.txt?name=loaded.txt&hold=1")
answer = done("wait_for_load")
assert told(answer) == [("loaded.txt", "completed")] and (answer["url"], answer["title"]) == (site + "/", "Downloads")
done("load", url=site + "/slow.bin?name=held.bin&hold=1")
late = ask("wait_for_load", timeout=1500)
assert (late["type"], late["message"]) == ("error", "the download of held.bin was not over after 1500 ms"), late
assert told(late) == [("held.bin", "in_progress")], late
over("held.bin")

# A window that opens for a download closes, and the download is told with the page that opened it.
answer = done("click", selector="#popup")
opened = answer["opened"]
answer = over("popup.txt", answer)
assert [answer["downloads"][0]["view"]] == opened != [view], answer
assert all(entry["view"] == view for entry in control.ask({"type": "request_views"})["views"])
assert saved("popup.txt") == FILE and "downloads" not in ask("eval", source="1")

# A download that begins after the answer to its click is in a later answer: one of a link with the download
# attribute and one of a link to a blob that a script made.
for selector, name, content in (("#named", "named.txt", b"plain\n"), ("#made", "made.csv", b"a,b\n1,2\n")):
    over(name, done("click", selector=selector))
    assert saved(name) == content

# So is one of a timer. The list of the views has it, and that does not count as telling.
if not told(done("click", selector="#later")):
    deadline = time.monotonic() + 30
    while told(listed()) != [("later.txt", "completed")]:
        assert time.monotonic() < deadline, listed()
        time.sleep(0.05)
    assert told(listed()) == [("later.txt", "completed")]
    assert told(ask("eval", source="1")) == [("later.txt", "completed")]
assert "downloads" not in ask("eval", source="1") and "downloads" not in listed()
assert saved("later.txt") == FILE

# One of a frame that is gone when it begins is told with the page.  There are two views, so that this is not a guess.
second = control.ask({"type": "create_view", "url": "about:blank"})["view"]
answer = over("framed.txt", done("click", selector="#framed"))
assert answer["downloads"][0]["view"] == view and saved("framed.txt") == b"plain\n", answer
done("close_view", of=second)

# A view that is made for a file has no page.
other = control.ask({"type": "create_view", "url": site + "/file.txt?name=created.txt&hold=1"})["view"]
answer = done("wait_for_load", of=other)
assert told(answer) == [("created.txt", "completed")] and answer["downloads"][0]["view"] == other, answer
assert answer["url"] == "about:blank" and "downloads" not in ask("eval", source="1"), answer
done("close_view", of=other)

# request_downloads lists them whatever was told, for a connection with its own views those of its name, also
# those of a view that is closed.
names = ["file.txt", "file (1).txt", "slow.bin", "loaded.txt", "held.bin", "popup.txt", "named.txt", "made.csv",
         "later.txt", "framed.txt", "created.txt"]
answer = control.ask({"type": "request_downloads"})
assert answer["type"] == "downloads" and [download["name"] for download in answer["downloads"]] == names, answer
assert all(download["status"] == "completed" and download["path"] == os.path.join(directory, download["name"])
           for download in answer["downloads"]), answer
assert sorted(os.listdir(directory)) == sorted(names), os.listdir(directory)
stranger = proto.ControlConnection(path, "another name", True)
assert stranger.ask({"type": "request_downloads"})["downloads"] == []
everybody = proto.ControlConnection(path, "another name")
assert [download["name"] for download in everybody.ask({"type": "request_downloads"})["downloads"]] == names
stranger.close()
everybody.close()

done("close_view")
control.close()
server.shutdown()
print("control-downloads: ok")
