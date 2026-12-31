"""Removing pages from the browsing history (protocol section 6.5), with remove_browsing_history and in about:history.

Usage: history-page.py SOCKET, with no client connected to the server on SOCKET, whose profile is new.
"""

import http.server
import json
import os
import sys
import threading

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checkclient import Client, proto  # noqa: E402


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        body = f"<!DOCTYPE html><title>Page {self.path[1:]}</title>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
threading.Thread(target=server.serve_forever, daemon=True).start()
port = server.server_address[1]
site, other_site = f"http://127.0.0.1:{port}/", f"http://localhost:{port}/"

client = Client(sys.argv[1])
assert "history_removal" in client.features, client.features
view = client.open(site + "0")
for url in [site + str(number) for number in range(1, 5)] + [other_site + "a", other_site + "b"]:
    client.send(type="load", view=view, url=url)
    client.waits_for("load_finished", view=view, url=url)


def visited():
    entries = client.ask("request_browsing_history", "browsing_history", limit=10)["entries"]
    return [entry["url"].replace(site, "").replace(other_site, "") for entry in entries]


assert visited() == ["b", "a", "4", "3", "2", "1", "0"], visited()

# The fragment is no part of a page of the history, and removing one that is not there changes nothing.
for url in (site + "2#part", site + "2", "about:blank"):
    client.ask("remove_browsing_history", "browsing_history_removed", url=url)
assert visited() == ["b", "a", "4", "3", "1", "0"], visited()
for fields in ({}, {"url": 7}, {"url": "2"}):
    refused = client.ask("remove_browsing_history", "error", **fields)
    assert refused["message"] == "remove_browsing_history needs a url" and "view" not in refused, refused

# What about:history asks, as its own script does, and gets. The page gets the answer to its own request, too.
ASK = """(name, data) => new Promise(done => {
    document.addEventListener("WebUIMessage", event => {
        if (event.detail.data.requestId === data.requestId) done(event.detail.data);
    });
    ladybird.sendMessage(name, data);
    if (name !== "loadHistoryEntries") done(null);
})"""


def listed(view, **query):
    answer = client.value(f"({ASK})('loadHistoryEntries', {json.dumps({'requestId': 7000, **query})})", view)
    assert answer["query"] == query.get("query", ""), answer
    return [entry["title"].removeprefix("Page ") for entry in answer["entries"]], answer["hasMore"]


def removes(view, name, url):
    client.value(f"({ASK})({name!r}, {json.dumps({'url': url})})", view)


page = client.open("about:history")
SHOWN = """new Promise(done => {
    const look = () => document.body.innerText.includes("Page a") ? done(true) : setTimeout(look, 50);
    look();
})"""
assert client.value(SHOWN, page) is True
assert listed(page) == (["b", "a", "4", "3", "1", "0"], False)
assert listed(page, offset=1, limit=2) == (["a", "4"], True)
assert listed(page, offset=4, limit=2) == (["1", "0"], False)
assert listed(page, query="Page 3") == (["3"], False)

# A page of a private view lists nothing and removes nothing, and neither does one that a program works on.
control = proto.ControlConnection(sys.argv[1], "history-page.py", True)
control.sock.settimeout(30)
owned = control.ask({"type": "create_view", "url": "about:history", "width": 300, "height": 200})["view"]
control.ask({"type": "wait_for_load", "view": owned})
for closed in (client.open("about:history", private=True), owned):
    assert listed(closed) == ([], False)
    removes(closed, "removeHistoryEntry", site + "3")
    removes(closed, "forgetHistorySite", site)
    assert listed(closed) == ([], False)
    assert visited() == ["b", "a", "4", "3", "1", "0"], visited()
control.close()

removes(page, "removeHistoryEntry", site + "3")
assert listed(page) == (["b", "a", "4", "1", "0"], False)
removes(page, "forgetHistorySite", site)
assert listed(page) == (["b", "a"], False)
assert visited() == ["b", "a"], visited()
print("history-page: ok")
