"""What happens to the requests of control connections when a connection, the client or a view goes away.

Usage: control-ends.py SOCKET URL, with no client connected to the server on SOCKET.
"""

import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402

path, url = sys.argv[1:]


def control():
    connection = proto.ControlConnection(path, "control-ends.py")
    connection.sock.settimeout(15)
    return connection


def check(answer, **fields):
    assert all(answer.get(key) == value for key, value in fields.items()), answer
    return answer


def add_button(connection, name):
    check(connection.ask({"type": "eval", "view": view, "source": f"""
        {{ let b = document.createElement("button"); b.id = "{name}"; b.textContent = "{name}"
           b.onclick = () => {{ document.title = "clicked {name}" }}; document.body.prepend(b) }} 1"""}),
          type="eval_result")


one, two = control(), control()
assert "control" in one.welcome["features"] and "views" not in one.welcome, one.welcome
view = check(one.ask({"type": "create_view", "url": url, "width": 400, "height": 300}), type="view_created")["view"]
check(one.ask({"type": "wait_for_load", "view": view}), type="done")

# The same request on two connections: each has its own answer.
for connection, value in ((one, 1000), (two, 100)):
    connection.send({"type": "eval", "view": view, "request": 77,
                     "source": f"new Promise(r => setTimeout(() => r({value}), {value}))"})
check(two.receive(), request=77, value=100)
check(one.receive(), request=77, value=1000)

# A message without a request cannot be told apart from the others.
one.send({"type": "reload", "view": view})
error = check(one.receive(), type="error")
assert "request" not in error, error

# A client that comes and goes leaves what a control connection waits for.
one.send({"type": "wait_for", "view": view, "request": 78, "selector": "#later", "timeout": 10000})
client = socket.socket(socket.AF_UNIX)
client.connect(path)
client.sendall(proto.encode_control({"type": "hello", "protocol": 1}))
assert client.recv(1 << 16)
client.close()
time.sleep(0.5)
add_button(two, "later")
check(one.receive(), type="done", request=78)

# A click whose connection is gone does not come later.
one.send({"type": "click", "view": view, "request": 79, "selector": "#late", "timeout": 10000})
time.sleep(0.3)
one.close()
time.sleep(0.3)
add_button(two, "late")
time.sleep(0.5)
title = check(two.ask({"type": "eval", "view": view, "source": "document.title"}), type="eval_result")["value"]
assert title == "Eval", title
check(two.ask({"type": "click", "view": view, "selector": "#late"}), type="done")
check(two.ask({"type": "eval", "view": view, "source": "document.title"}), value="clicked late")

# A page that goes on loading: its image comes from a server that never answers.
silent = socket.create_server(("127.0.0.1", 0))
check(two.ask({"type": "load_html", "view": view,
               "html": f"<img src='http://127.0.0.1:{silent.getsockname()[1]}/'>"}), type="done")
check(two.ask({"type": "wait_for_load", "view": view, "timeout": 300}),
      type="error", message="the page still loads, after 300 ms")
two.send({"type": "wait_for_load", "view": view, "request": 82})
time.sleep(0.2)
three = control()
check(three.ask({"type": "stop", "view": view}), type="done")
check(two.receive(), type="done", request=82)
three.close()
silent.close()

# A view that closes answers what waits for it.
three = control()
three.send({"type": "wait_for", "view": view, "request": 80, "selector": "#never"})
three.send({"type": "eval", "view": view, "request": 81, "source": "new Promise(() => {})"})
time.sleep(0.3)
check(two.ask({"type": "close_view", "view": view}), type="done")
assert sorted((m["request"], m["message"]) for m in (three.receive(), three.receive())) == [
    (80, "the view is closed"), (81, "the view is closed")]

# There is room for 16, and for another once one is gone.
many = [control() for _ in range(14)]
try:
    control()
    raise AssertionError("a 17th control connection")
except ConnectionError as error:
    assert "too many" in str(error), error
many.pop().close()
time.sleep(0.2)
many.append(control())

# A framing error ends the connection that made it.
many[0].sock.sendall(b"\0" * 8)
check(many[0].receive(), type="reject", reason="framing error")
check(many[1].ask({"type": "request_views"}), views=[])
