"""The console messages and the network requests of a view to which a DevTools client attaches and which it leaves.

They are what request_console and request_network tell (protocol sections 6.8 and 6.10).

Usage: control-devtools.py SOCKET PORT, with no client connected to the server on SOCKET, whose DevTools are on PORT.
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

path, devtools_port = sys.argv[1], int(sys.argv[2])


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b"<!DOCTYPE html><title>Watched</title>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class DevTools:
    """A DevTools client, which the server takes once the one before it is gone."""

    def __init__(self):
        self.buffer = b""
        self.resources = []
        deadline = time.monotonic() + 10
        while True:
            self.sock = socket.socket()
            self.sock.settimeout(30)
            try:
                self.sock.connect(("127.0.0.1", devtools_port))
                self.receive()
                return
            except OSError:
                self.sock.close()
                assert time.monotonic() < deadline, "the DevTools server takes no client"
                time.sleep(0.05)

    def send(self, **packet):
        data = json.dumps(packet).encode()
        self.sock.sendall(b"%d:%s" % (len(data), data))

    def receive(self):
        while True:
            length, colon, rest = self.buffer.partition(b":")
            if colon and len(rest) >= int(length):
                packet, self.buffer = json.loads(rest[:int(length)]), rest[int(length):]
                if packet.get("type") == "resources-available-array":
                    self.resources += [resource for _, resources in packet["array"] for resource in resources]
                return packet
            if not (chunk := self.sock.recv(1 << 16)):
                raise ConnectionError("the DevTools server closed the connection")
            self.buffer += chunk

    def wait_for(self, wanted):
        while not wanted(packet := self.receive()):
            pass
        return packet

    def wait_for_resource(self, wanted):
        while not any(wanted(resource) for resource in self.resources):
            self.receive()

    def attach(self, url):
        """Watch the console and the network requests of the tab that shows URL."""
        self.send(to="root", type="listTabs")
        tab = next(tab for tab in self.wait_for(lambda packet: "tabs" in packet)["tabs"] if tab["url"] == url)["actor"]
        self.send(to=tab, type="getWatcher")
        watcher = self.wait_for(lambda packet: packet.get("from") == tab and "actor" in packet)["actor"]
        self.send(to=watcher, type="watchTargets", targetType="frame")
        self.wait_for(lambda packet: packet.get("type") == "target-available-form")
        self.send(to=watcher, type="watchResources", resourceTypes=["console-message", "network-event"])


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f"http://127.0.0.1:{server.server_address[1]}"
other_site = f"http://localhost:{server.server_address[1]}"

control = proto.ControlConnection(path, "control-devtools.py")
control.sock.settimeout(30)
view = control.ask({"type": "create_view", "width": 400, "height": 300})["view"]


def ask(kind, **fields):
    return control.ask({"type": kind, "view": view, **fields})


def load(url):
    assert ask("load", url=url)["type"] == "done"
    assert ask("wait_for_load")["type"] == "done"


def check(name, at):
    """Let the page of the site AT log an error and fetch something, both called NAME, and find each once."""
    message = ask("request_console")["next"]
    request = ask("request_network")["next"]
    assert ask("eval", source=f"console.error('{name}', {{a: 1}});"
                              f"fetch('/{name}').then(response => response.text()).then(() => 1)")["value"] == 1
    console, network = ask("request_console", since=message), ask("request_network", since=request)
    assert [(m["level"], m["text"]) for m in console["messages"]] == [("error", name + ' Object {"a": 1}')], (name, console)
    assert [(r["url"], r.get("status")) for r in network["requests"]] == [(f"{at}/{name}", 200)], (name, network)
    return console["errors"]


load(site + "/")
assert check("alone", site) == 1

# While a DevTools client takes both, with objects that it can look into.
devtools = DevTools()
devtools.attach(site + "/")
assert check("attached", site) == 2
devtools.wait_for_resource(lambda resource: resource.get("url") == site + "/attached")
devtools.wait_for_resource(lambda resource: resource.get("arguments", [None])[0] == "attached"
                           and "actor" in resource["arguments"][1])

# After it left, which it has when the server takes the next one.
devtools.sock.close()
DevTools().sock.close()
assert check("left", site) == 3

# In another process, too.
load(other_site + "/")
assert check("moved", other_site) == 4

assert ask("close_view")["type"] == "done"
control.close()
server.shutdown()
