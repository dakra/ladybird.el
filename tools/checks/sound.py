"""The sound of pages (protocol sections 2, 3 and 6): what the client is told, muting, and what keeps the machine awake.

Usage: sound.py SOCKET PID, with no client connected to the server on SOCKET, whose process is PID. The page plays
pages/quiet.webm, a video with a tone at -57 dB.
"""

import functools
import http.server
import os
import re
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checkclient import Client, proto  # noqa: E402

path, pid = sys.argv[1:]
PAGES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "pages")


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=PAGES))
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}/"


def inhibitions():
    """Return what the server keeps the machine awake for, or None where the system does not say."""
    if sys.platform != "darwin":
        return None
    listed = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True, check=True).stdout
    return sorted(re.findall(rf'^ *pid {pid}\(.*named: "(.*)"', listed, re.MULTILINE))


SCREEN, SYSTEM = "Playing video on 127.0.0.1", "Playing audio on 127.0.0.1"


def keeps_awake(*reasons):
    """Wait until the server keeps the machine awake for REASONS and nothing else."""
    deadline = time.monotonic() + 10
    while (found := inhibitions()) not in (None, sorted(reasons)):
        assert time.monotonic() < deadline, (found, reasons)
        client.hear()


def sounds(view, **fields):
    """Wait until audible and muted are FIELDS, and absent without one, in the last state of VIEW."""
    deadline = time.monotonic() + 10
    while True:
        states = [message for message in client.messages if message["type"] == "state" and message["view"] == view]
        if states and {name: states[-1][name] for name in ("audible", "muted") if name in states[-1]} == fields:
            return
        assert time.monotonic() < deadline, (fields, states[-1:])
        client.hear()


client = Client(path, audio=True)
assert "mute" in client.features, client.features
view = client.open(site + "text.html")
sounds(view)
keeps_awake()

# A page plays sound once the user has clicked in it.
VIDEO = """document.body.innerHTML = '<button onclick="video.play()">Play</button><video id=video loop src=/quiet.webm>'; 0"""
PLAYS = "new Promise(done => { video.ontimeupdate = () => video.currentTime > 0.5 && done(true); })"
client.value(VIDEO, view)
client.ask("click", "done", view=view, selector="button")
sounds(view, audible=True)
keeps_awake(SCREEN, SYSTEM)

# The screen stays on for who sees the video, the machine awake for who hears it.
client.send(type="set_visibility", view=view, visible=False)
keeps_awake(SYSTEM)
client.send(type="set_muted", view=view, muted=True)
sounds(view, audible=True, muted=True)
keeps_awake()
client.send(type="set_visibility", view=view, visible=True)
keeps_awake(SCREEN)
client.send(type="set_muted", view=view, muted=False)
sounds(view, audible=True)
keeps_awake(SCREEN, SYSTEM)

# A client that does not hear the page is not told of its sound, and does not keep the machine awake.
client.socket.close()
client = Client(path)
assert client.views == [view]
sounds(view)
keeps_awake()
client.send(type="set_muted", view=view, muted=True)
sounds(view, muted=True)
client.socket.close()

# The view stays muted for the next client, for the next page and once nothing plays.
client = Client(path, audio=True)
sounds(view, audible=True, muted=True)
client.value("video.pause()", view)
sounds(view, muted=True)
client.send(type="load", view=view, url=site + "eval.html")
client.waits_for("load_finished", view=view, url=site + "eval.html")
sounds(view, muted=True)
keeps_awake()
client.send(type="set_muted", view=view, muted=False)
sounds(view)

client.send(type="set_muted", view=99, muted=True)
assert client.waits_for("error", view=99)["message"] == "unknown view"
control = proto.ControlConnection(path, "sound.py", True)
control.sock.settimeout(30)
for message in ({"type": "set_muted", "view": view, "muted": True}, {"type": "remove_browsing_history", "url": site}):
    refused = control.ask(message)
    assert refused["message"] == f"not a message for a control connection: {message['type']}", refused

# The page of a view that a program works on is heard, and keeps the machine awake, only while the client shows it.
owned = control.ask({"type": "create_view", "url": site + "text.html", "width": 300, "height": 200})["view"]
for message in ({"type": "wait_for_load"}, {"type": "eval", "source": VIDEO}, {"type": "click", "selector": "button"},
                {"type": "eval", "source": PLAYS}):
    answer = control.ask({**message, "view": owned})
    assert answer["type"] != "error", answer
sounds(owned)
keeps_awake()
client.send(type="set_visibility", view=owned, visible=True)
sounds(owned, audible=True)
keeps_awake(SCREEN, SYSTEM)
client.send(type="set_visibility", view=owned, visible=False)
sounds(owned)
keeps_awake()
control.close()
print("sound: ok" if inhibitions() is not None else "sound: ok, but this system does not say what keeps it awake")
