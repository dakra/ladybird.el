#!/usr/bin/env python3
"""What tools/ladybird-control.py does with messages and answers, against the mock server.

  control-tool.py
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

work = tempfile.TemporaryDirectory()
socket_path, log_path = os.path.join(work.name, "mock.sock"), os.path.join(work.name, "mock.log")
server = subprocess.Popen([sys.executable, "-I", os.path.join(TOOLS, "mock-server.py"), "--socket", socket_path,
                           "--fps", "0", "--log", log_path])


def tool(*arguments, stdin=""):
    """Run the tool and return its status, the lines it printed as JSON and its standard error."""
    run = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), "--socket", socket_path,
                          *arguments], input=stdin, capture_output=True, text=True, timeout=60)
    return run.returncode, [json.loads(line) for line in run.stdout.splitlines()], run.stderr


def sent():
    """Return the messages that the server has had from control connections, without their hellos."""
    with open(log_path) as log:
        messages = [json.loads(line) for line in log]
    return [entry["message"] for entry in messages
            if entry["type"] == "_control" and entry["message"]["type"] != "control_hello"]


try:
    deadline = time.monotonic() + 10
    while True:
        try:
            with socket.socket(socket.AF_UNIX) as probe:
                probe.connect(socket_path)
            break
        except OSError:
            assert server.poll() is None and time.monotonic() < deadline, "the mock server does not listen"
            time.sleep(0.02)

    # Without a message the tool lists the pages and says where the messages are.
    status, answers, errors = tool()
    assert (status, answers) == (0, [{"type": "views", "views": []}]) and "--help" in errors, (status, answers, errors)

    # A message that needs a view and has none is not sent.
    before = len(sent())
    for message in ('{"type":"eval","source":"document.title"}', '{"source":"document.title"}'):
        status, answers, errors = tool(message)
        assert (status, answers) == (1, []) and message in errors and "request_views" in errors, (answers, errors)
    assert len(sent()) == before
    status, answers, errors = tool('{"type":"request_views"}', '{"type":"request_source"}')
    assert (status, len(answers)) == (1, 1) and "request_views" in errors, (status, answers, errors)

    # The view of an answer is that of the messages after it, also from standard input.
    status, answers, errors = tool(stdin='{"type":"create_view","url":"mock://one"}\n\n{"type":"wait_for_load"}\n')
    assert status == 0 and [answer["type"] for answer in answers] == ["view_created", "done"], (answers, errors)
    view = answers[0]["view"]
    assert sent()[-1] == {"type": "wait_for_load", "view": view, "request": 2}

    # The messages that wait for an element do so for 5 seconds, unless they say for how long.
    outline = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), "--socket", socket_path,
                              json.dumps({"type": "request_snapshot", "view": view})], capture_output=True, text=True)
    assert outline.stdout.startswith("banner ref=e1\n") and outline.stdout.count("\n{") == 1, outline.stdout
    waits = [{"type": "click", "selector": "a"}, {"type": "fill", "selector": "input", "text": "x"},
             {"type": "press", "key": "a", "selector": "input"}, {"type": "hover", "ref": "e1"},
             {"type": "wait_for", "selector": "a"}, {"type": "click", "selector": "a", "timeout": 100},
             {"type": "press", "key": "a"}, {"type": "wait_for_load"}, {"type": "eval", "source": "1"}]
    status, answers, errors = tool(*(json.dumps({**message, "view": view}) for message in waits[:4]), "--full",
                                   *(json.dumps({**message, "view": view}) for message in waits[4:]))
    assert status == 0 and len(answers) == len(waits), (answers, errors)
    assert [message.get("timeout") for message in sent()[-len(waits):]] == [5000] * 5 + [100, None, None, None]

    # Of a page the tool prints what an agent needs, and all of it with --full.
    opened = tool(json.dumps({"type": "click", "view": view, "selector": "mock.window"}))[1][0]["opened"][0]
    assert tool(json.dumps({"type": "wait_for_load", "view": opened}))[0] == 0
    status, answers, errors = tool('{"type":"request_views"}')
    assert answers == [{"type": "views", "views": [
        {"view": view, "url": "mock://one", "title": "Mock: mock://one", "loading": False, "visible": False,
         "dialog": None},
        {"view": opened, "url": "mock://popped", "title": "Mock: mock://popped", "loading": False, "visible": False,
         "opener": view, "dialog": None}]}], answers
    whole = tool("--full", '{"type":"request_views"}')[1][0]["views"][0]
    assert whole["width"] == 800 and whole["opener"] is None and "can_go_back" in whole, whole
    status, answers, errors = tool('{"type":"create_view","url":"mock://unreachable"}', '{"type":"request_views"}')
    failed = answers[1]["views"][-1]
    assert failed["load_error"] and "status" not in failed, failed
    assert tool(json.dumps({"type": "close_view", "view": failed["view"]}))[0] == 0

    # A long string and a long list are cut, and the answer says so.
    long = json.dumps({"type": "eval", "view": view, "source": "(...a) => a",
                       "args": ["a" * 2000, "b" * 2001, {"c": ["d" * 5000]}, list(range(101)), list(range(100))]})
    status, answers, errors = tool(long)
    assert status == 0 and answers[0]["value"] == [
        "a" * 2000, "b" * 2000, {"c": ["d" * 2000]}, list(range(100)), list(range(100))], answers
    assert answers[0]["cut"] == (
        "value[1] to 2000 of 2001 characters, value[2].c[0] to 2000 of 5000 characters, "
        "value[3] to 100 of 101 items; --full prints all"), answers
    whole = tool("--full", long)[1][0]
    assert whole["value"][1:4] == ["b" * 2001, {"c": ["d" * 5000]}, list(range(101))] and "cut" not in whole, whole
    many = tool(json.dumps({"type": "eval", "view": view, "source": "(...a) => a", "args": ["e" * 2001] * 7}))[1][0]
    assert many["cut"].endswith("value[4] to 2000 of 2001 characters and 2 more; --full prints all"), many["cut"]

    # An error ends the run, and what was open stays open.
    status, answers, errors = tool(json.dumps({"type": "eval", "view": view, "source": "mock.throw"}),
                                   '{"type":"close_view"}')
    assert status == 1 and [answer["type"] for answer in answers] == ["error"], answers
    for page in (opened, view):
        assert tool(json.dumps({"type": "close_view", "view": page}))[0] == 0
finally:
    server.terminate()
    server.wait()
    work.cleanup()

print("control-tool: ok")
