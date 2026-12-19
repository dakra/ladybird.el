#!/usr/bin/env python3
"""What tools/ladybird-control.py does with messages and answers, against the mock server.

  control-tool.py
"""

import glob
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

work = tempfile.TemporaryDirectory()
# NB: Where the tool makes the directories of its servers; short, for the socket paths in it.
servers = tempfile.mkdtemp(dir="/tmp")
socket_path, log_path = os.path.join(work.name, "mock.sock"), os.path.join(work.name, "mock.log")
server = subprocess.Popen([sys.executable, "-I", os.path.join(TOOLS, "mock-server.py"), "--socket", socket_path,
                           "--fps", "0", "--log", log_path])


def tool(*arguments, stdin=""):
    """Run the tool and return its status, the lines it printed as JSON and its standard error."""
    run = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), "--socket", socket_path,
                          *arguments], input=stdin, capture_output=True, text=True, timeout=60)
    return run.returncode, [json.loads(line) for line in run.stdout.splitlines()], run.stderr


def serving(program, *arguments, cwd=None):
    """Run the tool with ARGUMENTS and return its status and what it printed.
    PROGRAM is the server's for it, or the one directory in which it looks for it."""
    environment = {**{key: value for key, value in os.environ.items() if key != "LADYBIRD"}, "TMPDIR": servers}
    if os.path.isdir(program):
        environment["PATH"] = program
    else:
        environment["LADYBIRD"] = program
    run = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), *arguments],
                         env=environment, cwd=cwd, capture_output=True, text=True, timeout=60)
    return run.returncode, run.stdout.strip(), run.stderr


def sent():
    """Return the messages that the server has had from control connections, without their hellos."""
    with open(log_path) as log:
        messages = [json.loads(line) for line in log]
    return [entry["message"] for entry in messages
            if entry["type"] == "_control" and entry["message"]["type"] != "control_hello"]


def wait_for(process, path):
    """Wait until the mock server PROCESS accepts connections on the socket PATH."""
    deadline = time.monotonic() + 10
    while True:
        try:
            with socket.socket(socket.AF_UNIX) as probe:
                probe.connect(path)
            return
        except OSError:
            assert process.poll() is None and time.monotonic() < deadline, "the mock server does not listen"
            time.sleep(0.02)


try:
    wait_for(server, socket_path)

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
                              json.dumps({"type": "request_snapshot", "view": view}),
                              json.dumps({"type": "request_snapshot", "selector": "form"})],
                             capture_output=True, text=True)
    assert outline.stdout.startswith("banner ref=e1\n") and outline.stdout.count("\n{") == 2, outline.stdout
    assert [message.get("timeout") for message in sent()[-2:]] == [None, 5000]
    waits = [{"type": "click", "selector": "a"}, {"type": "fill", "selector": "input", "text": "x"},
             {"type": "press", "key": "a", "selector": "input"}, {"type": "hover", "ref": "e1"},
             {"type": "wait_for", "selector": "a"}, {"type": "screenshot", "kind": "element", "selector": "a"},
             {"type": "click", "selector": "a", "timeout": 100}, {"type": "press", "key": "a"},
             {"type": "wait_for_load"}, {"type": "eval", "source": "1"}, {"type": "screenshot", "kind": "visible"}]
    status, answers, errors = tool(*(json.dumps({**message, "view": view}) for message in waits[:4]), "--full",
                                   *(json.dumps({**message, "view": view}) for message in waits[4:]))
    assert status == 0 and len(answers) == len(waits), (answers, errors)
    assert [message.get("timeout") for message in sent()[-len(waits):]] == [5000] * 6 + [100, None, None, None, None]
    for path in {answer["path"] for answer in answers if answer["type"] == "screenshot_saved"}:
        os.unlink(path)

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

    # What a page asks beside a dialog is in the answers and in the list of the pages, and the tool sends the answer
    # to it for the view of the answer before.
    status, answers, errors = tool('{"type":"create_view","url":"mock://file"}', '{"type":"wait_for_load"}',
                                   '{"type":"request_views"}')
    asked = answers[1]["pickers"]
    assert status == 0 and [picker["type"] for picker in asked] == ["file_picker"], answers
    assert answers[2]["views"][-1]["pickers"] == asked and "pickers" not in answers[2]["views"][0], answers
    asks = answers[0]["view"]
    status, answers, errors = tool(json.dumps({"type": "wait_for_load", "view": asks}),
                                   json.dumps({"type": "file_picker_closed", "id": asked[0]["id"], "paths": []}),
                                   '{"type":"close_view"}')
    assert status == 0 and "pickers" in answers[0] and "pickers" not in answers[1], answers
    assert sent()[-2] == {"type": "file_picker_closed", "id": asked[0]["id"], "paths": [], "view": asks,
                          "request": sent()[-2]["request"]}, sent()[-2]

    # A download is in the answers and in the list of the pages, and request_downloads needs no view.
    status, answers, errors = tool('{"type":"create_view","url":"mock://one"}',
                                   '{"type":"load","url":"mock://download/tool.txt"}', '{"type":"request_views"}')
    assert status == 0 and [answer["type"] for answer in answers] == ["view_created", "done", "views"], (answers, errors)
    assert [(d["name"], d["status"]) for d in answers[2]["views"][-1]["downloads"]] == [("tool.txt", "in_progress")]
    time.sleep(0.5)
    status, answers, errors = tool(json.dumps({"type": "wait_for_load", "view": answers[0]["view"]}),
                                   '{"type":"request_downloads"}', '{"type":"close_view"}')
    assert status == 0 and [answer["type"] for answer in answers] == ["done", "downloads", "done"], (answers, errors)
    assert [(d["name"], d["status"]) for d in answers[0]["downloads"]] == [("tool.txt", "completed")], answers[0]
    assert answers[1]["downloads"][-1]["id"] == answers[0]["downloads"][0]["id"] and "view" not in sent()[-2], answers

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

    # The tool has the pages of its name, and with --all-views those of every name and the history of the server.
    mine = tool('{"type":"create_view","url":"mock://mine"}')[1][0]["view"]
    status, answers, errors = tool("--name", "other", '{"type":"create_view","url":"mock://other"}',
                                   '{"type":"request_views"}')
    other = answers[0]["view"]
    assert [page["view"] for page in answers[1]["views"]] == [other] and "owner" not in answers[1]["views"][0], answers
    assert [page["view"] for page in tool('{"type":"request_views"}')[1][0]["views"]] == [mine]
    before = len(sent())
    status, answers, errors = tool(json.dumps({"type": "eval", "view": other, "source": "document.title"}),
                                   '{"type":"request_views"}')
    assert status == 1 and answers == [{"type": "error", "view": other, "message": "unknown view"}], answers
    assert "the name ladybird-control.py" in errors and "--all-views" in errors and len(sent()) == before + 1, errors
    status, answers, errors = tool("--name", "other", '{"type":"request_browsing_history","limit":1}')
    assert status == 1 and "own views only" in answers[0]["message"] and "--all-views" in errors, (answers, errors)
    status, answers, errors = tool("--name", "third", '{"type":"request_views"}')
    assert (status, answers, errors) == (0, [{"type": "views", "views": []}], ""), (answers, errors)
    assert tool("--name", "")[0] == 2
    status, answers, errors = tool(json.dumps({"view": mine, "source": "document.title"}))
    assert status == 1 and answers[0]["type"] == "error" and "Traceback" not in errors, (answers, errors)
    status, answers, errors = tool("--all-views", '{"type":"request_views"}',
                                   json.dumps({"type": "eval", "view": other, "source": "document.title"}),
                                   '{"type":"request_browsing_history","limit":1}')
    assert status == 0 and [(page["view"], page["owner"]) for page in answers[0]["views"]] == [
        (mine, "ladybird-control.py"), (other, "other")], (answers, errors)
    assert answers[1]["value"] == "Mock: mock://other" and answers[2]["type"] == "browsing_history", answers
    assert "these are the open pages" in tool("--all-views")[2]
    assert "under the name other" in tool("--name", "other")[2]
    for page, name in ((mine, "ladybird-control.py"), (other, "other")):
        assert tool("--name", name, json.dumps({"type": "close_view", "view": page}))[0] == 0

    mock = os.path.join(work.name, "zweipunkt")
    with open(mock, "w") as script:
        script.write(f'#!/bin/sh\nexec "{sys.executable}" -I "{os.path.join(TOOLS, "mock-server.py")}" --fps 0 "$@"\n')
    os.chmod(mock, 0o755)

    # A server that keeps no connection to the pages of its name gets no message, unless all pages are asked for.
    old_path, old_log = os.path.join(work.name, "old.sock"), os.path.join(work.name, "old.log")
    old = subprocess.Popen([mock, "--socket", old_path, "--no-own-views", "--log", old_log])
    try:
        wait_for(old, old_path)
        status, said, errors = serving(mock, "--socket", old_path, '{"type":"create_view","url":"mock://old"}')
        assert status == 1 and not said and "--all-views" in errors, (status, said, errors)
        with open(old_log) as log:
            assert "create_view" not in log.read()
        status, said, errors = serving(mock, "--socket", old_path, "--all-views",
                                       '{"type":"create_view","url":"mock://old"}')
        assert status == 0 and json.loads(said)["url"] == "mock://old", (status, said, errors)
    finally:
        old.terminate()
        old.wait()

    # A server of one's own, with the mock for the program: it runs on after the command that started it.
    for program in (mock, work.name):
        status, path, errors = serving(program, "--start-server")
        assert status == 0 and os.path.basename(path) == "server.sock" and os.path.exists(path), (path, errors)
        socket_path, own = path, os.path.dirname(path)
        assert os.path.dirname(own) == servers and os.path.isdir(os.path.join(own, "downloads")), own
        status, answers, errors = tool('{"type":"create_view","url":"mock://own"}')
        assert status == 0 and answers[0]["url"] == "mock://own", (answers, errors)
        listed = subprocess.run(["ps", "-ww", "-o", "pid=,args=", "-A"], capture_output=True, text=True).stdout
        assert own in listed, own
        # NB: The path is another spelling of the one that the server was started with.
        status, said, errors = serving(mock, "--stop-server", os.path.join(os.path.basename(own), "server.sock"),
                                       cwd=os.path.realpath(servers))
        assert status == 0 and said.startswith("stopped the server and removed "), (said, errors)
        listed = subprocess.run(["ps", "-ww", "-o", "pid=,args=", "-A"], capture_output=True, text=True).stdout
        assert not os.path.exists(own) and own not in listed, [line for line in listed.splitlines() if own in line]

    # Without a program the tool says what to set, and one that starts no server leaves no directory.
    empty = os.path.join(work.name, "empty")
    os.mkdir(empty)
    status, said, errors = serving(empty, "--start-server")
    assert status == 1 and not said and "LADYBIRD" in errors, (status, said, errors)
    for program in ("/usr/bin/false", "/usr/bin/true", os.path.join(work.name, "none")):
        status, said, errors = serving(program, "--start-server")
        assert status == 1 and not said and "started no server" in errors, (status, said, errors)
    assert os.listdir(servers) == []

    # Only a directory that --start-server made is removed, and only the server on its socket is stopped.
    notes = os.path.join(servers, "ladybird-control-notes")
    os.mkdir(notes, 0o700)
    ended = subprocess.Popen(["/usr/bin/true"])
    ended.wait()
    linked, hard, open_to_all, lost, stale = (tempfile.mkdtemp(prefix="ladybird-control-", dir=servers)
                                              for _ in range(5))
    for directory, process in ((linked, server), (hard, ended), (open_to_all, ended), (lost, server), (stale, ended)):
        with open(os.path.join(directory, "pid"), "w") as mark:
            mark.write(f"{process.pid}\n")
    os.symlink(os.path.join(work.name, "mock.sock"), os.path.join(linked, "server.sock"))
    try:
        os.link(os.path.join(work.name, "mock.sock"), os.path.join(hard, "server.sock"))
    except OSError:
        pass  # The two directories are on file systems of their own.
    os.chmod(open_to_all, 0o755)
    os.symlink(stale, os.path.join(servers, "ladybird-control-link"))
    for other in (path, os.path.join(work.name, "mock.sock"), os.path.join(work.name, "server.sock"),
                  os.path.join(notes, "server.sock"), os.path.join(linked, "server.sock"),
                  os.path.join(hard, "server.sock"), os.path.join(open_to_all, "server.sock"),
                  os.path.join(stale, "other.sock"), os.path.join(servers, "ladybird-control-link", "server.sock")):
        status, said, errors = serving(mock, "--stop-server", other)
        assert status == 1 and not said and "--start-server" in errors, (other, status, said, errors)
    # One whose process is there without its socket is not taken for stopped.
    status, said, errors = serving(mock, "--stop-server", os.path.join(lost, "server.sock"))
    assert status == 1 and not said and f"the process {server.pid}" in errors, (status, said, errors)
    assert os.path.exists(os.path.join(work.name, "mock.sock")) and server.poll() is None
    assert len(os.listdir(servers)) == 7, os.listdir(servers)
    status, said, errors = serving(mock, "--stop-server", os.path.join(stale, "server.sock"))
    assert status == 0 and said == f"no server ran there; removed {stale}" and server.poll() is None, (said, errors)
    os.unlink(os.path.join(servers, "ladybird-control-link"))
    for directory in (linked, hard, open_to_all, lost):
        shutil.rmtree(directory)

    # A server that something else started on the socket of a stopped one is left alone.
    status, path, errors = serving(mock, "--start-server")
    assert status == 0, errors
    assert serving(mock, "--stop-server", path)[0] == 0
    os.mkdir(os.path.dirname(path), 0o700)
    with open(os.path.join(os.path.dirname(path), "pid"), "w") as mark:
        mark.write("1\n")
    other = subprocess.Popen([mock, "--socket", path])
    try:
        wait_for(other, path)
        status, said, errors = serving(mock, "--stop-server", path)
        assert status == 1 and not said and f"the process {other.pid} listens" in errors, (status, said, errors)
        assert other.poll() is None and os.path.exists(path)
    finally:
        other.terminate()
        other.wait()
    shutil.rmtree(os.path.dirname(path))

    # The two options go alone, and an empty path is not the default socket.
    for arguments in (("--start-server", '{"type":"request_views"}'), ("--start-server", "--socket", path),
                      ("--start-server", "--name", "one"), ("--start-server", "--all-views"),
                      ("--start-server", "--stop-server", path), ("--stop-server", ""),
                      ("--socket", "", '{"type":"request_views"}')):
        status, said, errors = serving(mock, *arguments)
        assert status == 2 and not said, (arguments, status, said, errors)
    assert os.listdir(servers) == [os.path.basename(notes)]

    # shut_down needs no view.  The server refuses it to the tool that has the pages of its name only, and ends when
    # the tool has all pages.
    socket_path = os.path.join(work.name, "mock.sock")
    status, answers, errors = tool('{"type":"shut_down"}')
    assert status == 1 and "own views only" in answers[0]["message"], (answers, errors)
    assert server.poll() is None
    status, answers, errors = tool("--all-views", '{"type":"shut_down"}')
    assert (status, answers) == (0, [{"type": "done"}]), (answers, errors)
    assert server.wait(10) == 0 and not os.path.exists(socket_path)
finally:
    server.terminate()
    server.wait()
    try:
        for left in glob.glob(os.path.join(servers, "ladybird-control-*", "server.sock")):
            serving(sys.executable, "--stop-server", left)
    finally:
        shutil.rmtree(servers)
        work.cleanup()

print("control-tool: ok")
