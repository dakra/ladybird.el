#!/usr/bin/env python3
"""What tools/ladybird-control.py does with messages and answers, against the mock server.

  control-tool.py
"""

import contextlib
import glob
import hashlib
import importlib.util
import io
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest.mock

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

work = tempfile.TemporaryDirectory()
# NB: Where the tool makes the directories of its servers; short, for the socket paths in it.
servers = tempfile.mkdtemp(dir="/tmp")
# A home directory without an installed server.
home = os.path.join(work.name, "home")
os.mkdir(home)
socket_path, log_path = os.path.join(work.name, "mock.sock"), os.path.join(work.name, "mock.log")
server = subprocess.Popen([sys.executable, "-I", os.path.join(TOOLS, "mock-server.py"), "--socket", socket_path,
                           "--fps", "0", "--log", log_path])


def tool(*arguments, stdin=""):
    """Run the tool and return its status, the lines it printed as JSON and its standard error."""
    run = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), "--socket", socket_path,
                          *arguments], input=stdin, capture_output=True, text=True, timeout=60)
    return run.returncode, [json.loads(line) for line in run.stdout.splitlines()], run.stderr


def searching(message):
    """Run the tool with MESSAGE, which has a search, and return the lines of an outline that it printed, and the
    answer behind them."""
    run = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), "--socket", socket_path,
                          json.dumps(message)], capture_output=True, text=True, timeout=60)
    assert run.returncode == 0, run
    *lines, answer = run.stdout.splitlines()
    return lines, json.loads(answer)


def serving(program, *arguments, cwd=None):
    """Run the tool with ARGUMENTS and return its status and what it printed.
    PROGRAM is the server's for it, or the one directory in which it looks for it."""
    environment = {**{key: value for key, value in os.environ.items() if key not in ("LADYBIRD", "XDG_DATA_HOME")},
                   "TMPDIR": servers, "HOME": home}
    if os.path.isdir(program):
        environment["PATH"] = program
    else:
        environment["LADYBIRD"] = program
    run = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "ladybird-control.py"), *arguments],
                         env=environment, cwd=cwd, capture_output=True, text=True, timeout=60)
    return run.returncode, run.stdout.strip(), run.stderr


def release(directory, version, script):
    """Make the release VERSION of the server in DIRECTORY, whose program is SCRIPT, and return its archive.
    The program is a link, as in the releases for macOS."""
    name = f"zweipunkt-{version}-linux-x86_64"
    os.makedirs(os.path.join(directory, f"v{version}"), exist_ok=True)
    archive = os.path.join(directory, f"v{version}", f"{name}.tar.xz")
    with tarfile.open(archive, "w:xz") as tar:
        link = tarfile.TarInfo(f"{name}/bin/zweipunkt")
        link.type, link.linkname = tarfile.SYMTYPE, "../app/zweipunkt"
        tar.addfile(link)
        program = tarfile.TarInfo(f"{name}/app/zweipunkt")
        program.mode, program.size = 0o755, len(script)
        tar.addfile(program, io.BytesIO(script.encode()))
    with open(archive, "rb") as file, open(os.path.join(directory, f"v{version}", "SHA256SUMS"), "w") as sums:
        sums.write(f"{'0' * 64}  {name}-sources.tar\n{hashlib.sha256(file.read()).hexdigest()}  {name}.tar.xz\n")
    return archive


def installing(control):
    """Run `install_server' of the module CONTROL and return the path that it printed, or its error."""
    with contextlib.redirect_stdout(io.StringIO()) as said, contextlib.redirect_stderr(io.StringIO()):
        try:
            control.install_server()
        except SystemExit as error:
            return f"error: {error}"
    return said.getvalue().strip()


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

    # A server that lets no control connection at its cookies gets no message about them.
    before = len(sent())
    for message in ({"type": "request_cookies"}, {"type": "set_cookies", "cookies": []}):
        status, answers, errors = tool(json.dumps({**message, "view": view}))
        assert (status, answers) == (1, []) and "without --server-control-cookies" in errors, (answers, errors)
    assert len(sent()) == before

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

    # With --private the pages that it opens are private, and the list of the pages says so.
    status, answers, errors = tool("--private", '{"type":"create_view","url":"mock://one"}', '{"type":"request_views"}')
    private = answers[0]["view"]
    assert status == 0 and sent()[-2]["private"] is True and answers[0]["private"] is True, (answers, errors)
    assert [v.get("private") for v in answers[1]["views"] if v["view"] in (view, private)] == [None, True], answers
    assert tool(json.dumps({"type": "close_view", "view": private}))[0] == 0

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

    # A search in an outline prints the lines that match, each once below those that it is in.
    snapshot = {"type": "request_snapshot", "view": view}
    whole, _ = searching(snapshot)
    found, answer = searching({**snapshot, "match": "ADA|^option"})
    assert found == ["main ref=e3", "  form ref=e5",
                     '    textbox "Email" ref=e7 value="ada@example.org" editable', '    combobox "Colour" ref=e9',
                     '      option "Red" ref=e10', '      option "Green" ref=e11 selected'], found
    assert answer["matches"] == 3 and "cut" not in answer and answer["total"] == len("\n".join(whole).encode()), answer
    assert sent()[-1] == {"type": "request_snapshot", "view": view, "limit": 16 << 20, "request": 1}, sent()[-1]
    assert searching({**snapshot, "match": "^(banner|main) "})[0] == ["banner ref=e1", "main ref=e3"]
    assert searching({**snapshot, "match": "."})[0] == whole
    found, answer = searching({**snapshot, "ref": "e9", "match": "red"})
    assert found == ['combobox "Colour" ref=e9', '  option "Red" ref=e10'] and answer["matches"] == 1, (found, answer)
    found, answer = searching({**snapshot, "match": "nowhere"})
    assert (found, answer["matches"]) == ([], 0) and "cut" not in answer, (found, answer)
    # The limit is that of the lines, the last of which ends without a line end.
    two = "\n".join(line for line in whole if line.startswith(("banner", "main")))
    for limit, shown in ((len(two), 2), (len(two) - 1, 1), (1, 0)):
        found, answer = searching({**snapshot, "match": "^(banner|main) ", "limit": limit})
        assert (len(found), answer["matches"]) == (shown, 2), (found, answer)
        assert answer.get("cut") == (None if shown == 2 else
                                     f"the lines to {shown} of 2 matches (a larger limit has more)"), answer

    # The answer to a load has nothing of the page before while the page loads.
    for page in ("mock://console-load-error", "mock://network"):
        load = json.dumps({"type": "load", "view": view, "url": page})
        status, answers, errors = tool(load, '{"type":"wait_for_load"}')
        assert status == 0 and answers[0]["url"] == page and answers[0]["loading"], (answers, errors)
        assert not {"title", "status", "load_error"} & answers[0].keys(), answers[0]
        assert answers[1]["title"] == f"Mock: {page}" and answers[1]["status"] == 200, answers[1]

    # The list of the requests has what an agent picks one by, and a search those that it asks for.
    network = {"type": "request_network", "view": view}
    _, answer = searching(network)
    listed = [{"id": 1, "method": "GET", "url": "mock://missing.js", "initiator": "script", "status": 404, "size": 4},
              {"id": 2, "method": "GET", "url": "mock://data.json", "initiator": "fetch", "status": 200, "size": 12},
              {"id": 3, "method": "POST", "url": "mock://save", "initiator": "fetch", "size": 0,
               "error": "Unable to connect"}]
    assert (answer["requests"], answer["total"], answer["next"]) == (listed, 3, 3), answer
    assert "mime" in tool("--full", json.dumps(network))[1][0]["requests"][0]
    assert "request_headers" in searching({**network, "id": 2})[1]["requests"][0]
    for search, ids in (({"match": "DATA|save"}, [2, 3]), ({"failed": True}, [1, 3]), ({"failed": False}, [1, 2, 3]),
                        ({"initiator": "^fetch$"}, [2, 3]), ({"initiator": "fetch", "failed": True}, [3]),
                        ({"match": "nowhere"}, []), ({"match": ".", "since": 1}, [2, 3])):
        _, answer = searching({**network, **search})
        assert ([request["id"] for request in answer["requests"]], answer["total"]) == (ids, len(ids)), (search, answer)
    assert sent()[-1] == {"type": "request_network", "view": view, "since": 1, "limit": 1000, "request": 1}, sent()[-1]
    _, answer = searching({**network, "match": ".", "limit": 2})
    assert ([request["id"] for request in answer["requests"]], answer["total"]) == ([2, 3], 3), answer

    # A search that the tool cannot make is not sent.
    before = len(sent())
    for message, complaint in (({**snapshot, "match": "("}, "match"), ({**snapshot, "match": 1}, "match"),
                               ({**snapshot, "match": "a", "offset": 0}, "offset"),
                               ({**snapshot, "match": "a", "limit": 0}, "limit"), ({**network, "failed": 1}, "failed"),
                               ({**network, "initiator": "a", "id": 1}, "id")):
        status, answers, errors = tool(json.dumps(message))
        assert (status, answers) == (1, []) and f'"{complaint}"' in errors and "Traceback" not in errors, errors
    assert len(sent()) == before

    # What the pointer does has its fields, and the tool waits 5 seconds for its element too.
    pointer = [{"type": "click", "selector": "a", "button": "right", "clicks": 2, "modifiers": 1, "x": 3, "y": 4},
               {"type": "drag", "selector": "a", "to": {"ref": "e9", "x": 1, "y": 2}, "modifiers": 4},
               {"type": "wheel", "selector": "a", "dy": -120}, {"type": "hover", "selector": "a", "x": 3, "y": 4}]
    status, answers, errors = tool(*(json.dumps({**message, "view": view}) for message in pointer))
    assert status == 0 and [answer["type"] for answer in answers] == ["done"] * 4, (answers, errors)
    assert [{key: value for key, value in message.items() if key not in ("view", "request")}
            for message in sent()[-4:]] == [{**message, "timeout": 5000} for message in pointer], sent()[-4:]

    assert tool(json.dumps({"type": "reload", "view": view, "bypass_cache": True}))[0] == 0

    # A field that a message does not take is not sent, nor is what is behind it.
    before = len(sent())
    for message, field in (({"type": "click", "selector": "a", "count": 2}, "count"),
                           ({"type": "wait_for", "selector": "a", "x": 1, "y": 1}, "x"),
                           ({"type": "drag", "selector": "a", "to": {"selector": "b", "button": "left"}}, "button"),
                           ({"type": "wait_for_load", "selector": "a"}, "selector"),
                           ({"type": "eval", "script": "1"}, "script")):
        status, answers, errors = tool(json.dumps({**message, "view": view}), '{"type":"request_source"}')
        assert (status, answers) == (1, []) and f'takes no "{field}"' in errors and "Traceback" not in errors, errors
    status, answers, errors = tool(json.dumps({"type": "request_views", "view": view}))
    assert (status, answers) == (1, []) and 'takes no "view"; it takes nothing' in errors, errors
    assert len(sent()) == before
    # What the tool does not know at all, the server answers.
    status, answers, errors = tool(json.dumps({"type": "zoom", "op": "in", "view": view}))
    assert status == 1 and "not a message for a control connection" in answers[0]["message"], (answers, errors)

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

    # A server without "control_pointer" would do a plain click, so it gets no click with more than that.
    old_path, old_log = os.path.join(work.name, "plain.sock"), os.path.join(work.name, "plain.log")
    old = subprocess.Popen([mock, "--socket", old_path, "--no-pointer", "--log", old_log])
    try:
        wait_for(old, old_path)
        for message, new in (({"type": "click", "button": "right"}, '"button" of a "click"'),
                             ({"type": "click", "x": 1, "y": 1}, '"x" of a "click"'),
                             ({"type": "hover", "x": 1, "y": 1}, '"x" of a "hover"'),
                             ({"type": "drag", "to": {"selector": "b"}}, '"drag"'), ({"type": "wheel", "dy": 1}, '"wheel"')):
            status, said, errors = serving(mock, "--socket", old_path, '{"type":"create_view","url":"mock://old"}',
                                           json.dumps({**message, "selector": "a"}))
            assert status == 1 and said.count("\n") == 0 and f"too old for the {new}: " in errors, (message, said, errors)
        status, said, errors = serving(mock, "--socket", old_path, '{"type":"create_view","url":"mock://old"}',
                                       '{"type":"click","selector":"a"}', '{"type":"press","key":"a","modifiers":1}')
        assert status == 0, (said, errors)
    finally:
        old.kill()
        old.wait()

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

    # A program that does not know --server-control-cookies is started without it.
    older = os.path.join(work.name, "older")
    with open(older, "w") as script:
        script.write(f'#!/bin/sh\ncase "$*" in --help) echo usage; exit;; *--server-control-cookies*) exit 1;; esac\n'
                     f'exec "{mock}" "$@"\n')
    os.chmod(older, 0o755)
    status, path, errors = serving(older, "--start-server")
    assert status == 0 and serving(older, "--stop-server", path)[0] == 0, (path, errors)

    # A server of one's own, with the mock for the program: it runs on after the command that started it.
    for program in (mock, work.name):
        status, path, errors = serving(program, "--start-server")
        assert status == 0 and os.path.basename(path) == "server.sock" and os.path.exists(path), (path, errors)
        socket_path, own = path, os.path.dirname(path)
        assert os.path.dirname(own) == servers and os.path.isdir(os.path.join(own, "downloads")), own
        status, answers, errors = tool('{"type":"create_view","url":"mock://own"}')
        assert status == 0 and answers[0]["url"] == "mock://own", (answers, errors)
        # Its cookies go to a file that only the user can read, also over one that others can, and come from there.
        saved = os.path.join(work.name, "cookies.json")
        with open(saved, "w") as file:
            file.write("[]")
        os.chmod(saved, 0o644)
        page = answers[0]["view"]
        status, answers, errors = tool(
            json.dumps({"type": "set_cookies", "view": page, "cookies": [{"name": "a", "value": "x" * 3000}]}),
            json.dumps({"type": "request_cookies", "path": saved}))
        assert status == 0 and "cookies" not in answers[1], (answers, errors)
        assert (answers[1]["path"], answers[1]["saved"]) == (saved, 1), answers
        assert os.stat(saved).st_mode & 0o777 == 0o600
        status, answers, errors = tool("--private", '{"type":"create_view","url":"mock://other"}',
                                       '{"type":"request_cookies"}', json.dumps({"type": "set_cookies", "path": saved}),
                                       '{"type":"request_cookies"}')
        assert (status, answers[1]["cookies"]) == (0, []) and "refused" not in answers[2], (answers, errors)
        assert answers[3]["cookies"][0]["domain"] == "own" and "cut" in answers[3], answers
        os.unlink(saved)
        for wrong, reason in (({"type": "set_cookies", "path": saved}, "no cookies in"),
                              ({"type": "set_cookies", "path": ""}, "the name of a file"),
                              ({"type": "set_cookies", "path": saved, "cookies": []}, "not both"),
                              ({"type": "set_cookies", "cookies": [{"name": "a", "value": "", "httpOnly": True}]},
                               'a cookie has no "httpOnly"'),
                              ({"type": "request_cookies", "path": os.path.join(saved, "a")}, "cannot save the cookies")):
            status, answers, errors = tool(json.dumps({**wrong, "view": page}))
            assert (status, answers) == (1, []) and reason in errors, (wrong, answers, errors)
        assert not os.path.exists(saved)
        listed = subprocess.run(["ps", "-ww", "-o", "pid=,args=", "-A"], capture_output=True, text=True).stdout
        assert own in listed, own
        # NB: The path is another spelling of the one that the server was started with.
        status, said, errors = serving(mock, "--stop-server", os.path.join(os.path.basename(own), "server.sock"),
                                       cwd=os.path.realpath(servers))
        assert status == 0 and said.startswith("stopped the server and removed "), (said, errors)
        listed = subprocess.run(["ps", "-ww", "-o", "pid=,args=", "-A"], capture_output=True, text=True).stdout
        assert not os.path.exists(own) and own not in listed, [line for line in listed.splitlines() if own in line]

    # Without a program the tool says what to do, and one that starts no server leaves no directory.
    empty = os.path.join(work.name, "empty")
    os.mkdir(empty)
    status, said, errors = serving(empty, "--start-server")
    assert status == 1 and not said and "LADYBIRD" in errors, (status, said, errors)

    # A release is installed when its checksum is right and its program runs, and nothing is left of one that is not.
    loaded = importlib.util.spec_from_file_location("ladybird_control", os.path.join(TOOLS, "ladybird-control.py"))
    control = importlib.util.module_from_spec(loaded)
    loaded.loader.exec_module(control)
    with open(os.path.join(os.path.dirname(TOOLS), "lisp", "ladybird-install.el")) as file:
        wanted = re.search(r'\(defconst ladybird--wanted-server-version "([^"]+)"', file.read())[1]
    assert control.SERVER_VERSION == wanted, f"Emacs installs {wanted}, and the tool {control.SERVER_VERSION}"

    # A list of requests has the beginning of a long URL, and the answer about one request has more of it.
    for message, printed in (({"type": "request_network"}, 200), ({"type": "request_network", "id": 1}, 1500)):
        requests = [{"id": 1, "url": "u" * 1500}, {"id": 2, "url": "u" * 200}]
        short = control.shortened({"type": "network_requests", "requests": requests}, message, False)
        assert [len(request["url"]) for request in short["requests"]] == [printed, 200], short
        assert short.get("cut") == (
            "requests[0].url to 200 of 1500 characters; --full prints all" if printed == 200 else None), short
    pending = {"id": 1, "method": "GET", "url": "u", "pending": True}
    listed = control.shortened({"type": "network_requests", "requests": [{**pending, "time": 1}]},
                               {"type": "request_network"}, False)
    assert listed["requests"] == [pending], listed

    # Without a limit a search prints as much as the server sends of either.
    for kind, limit in (("request_snapshot", 16000), ("request_network", 100)):
        assert control.search_of({"type": kind, "match": "a"})["limit"] == limit
    # The limit of the lines is one of bytes, and what is cut beside them is told too.
    assert control.found_lines("é\né", re.compile("é"), 4) == ("é", 2, 1)
    short = control.shortened({"type": "snapshot", "url": "u" * 2001, "cut": "the lines"}, {}, False)
    assert short["cut"] == "the lines; url to 2000 of 2001 characters; --full prints all", short
    # A pending request has not failed, and one without an initiator is none that a search for one finds.
    for search, request, expected in (({"failed": True}, {"status": 400}, True),
                                      ({"failed": True}, {"status": 399}, False),
                                      ({"failed": True}, {"pending": True}, False), ({"initiator": "img"}, {}, False)):
        search = control.search_of({"type": "request_network", **search})
        assert control.is_found({"url": "u", **request}, search) == expected, (search, request)
    # A page that has loaded by the answer to its load has told what it is.
    of_page = {"title": "t", "status": 200, "load_error": "e"}
    for loading, expected in ((True, {}), (False, of_page)):
        answer = {"type": "done", "loading": loading}
        assert control.shortened({**answer, **of_page}, {"type": "load"}, False) == {**answer, **expected}

    for system, machine, libc, expected in (("darwin", "arm64", "", "macos-arm64"), ("darwin", "x86_64", "", None),
                                            ("linux", "x86_64", "glibc", "linux-x86_64"),
                                            ("linux", "x86_64", "musl", None), ("linux", "aarch64", "glibc", None)):
        with (unittest.mock.patch.object(sys, "platform", system),
              unittest.mock.patch.object(control.platform, "machine", lambda: machine),
              unittest.mock.patch.object(control.platform, "libc_ver", lambda: (libc, ""))):
            assert control.server_platform() == expected, (system, machine, libc, control.server_platform())
    releases = os.path.join(work.name, "releases")
    control.SERVER_RELEASES, control.server_platform = f"file://{releases}", lambda: "linux-x86_64"
    outside = {key: os.environ.pop(key, None) for key in ("HOME", "XDG_DATA_HOME")}
    os.environ["HOME"] = home
    try:
        for system, data, expected in (("darwin", "/data", f"{home}/Library/Application Support/zweipunkt"),
                                       ("linux", "/data", "/data/zweipunkt"),
                                       ("linux", "data", f"{home}/.local/share/zweipunkt"),
                                       ("linux", "", f"{home}/.local/share/zweipunkt")):
            with (unittest.mock.patch.object(sys, "platform", system),
                  unittest.mock.patch.dict(os.environ, {"XDG_DATA_HOME": data})):
                assert control.servers_directory() == expected, (system, data, control.servers_directory())
        directory = control.servers_directory()
        assert directory.startswith(home) and directory.endswith("/zweipunkt"), directory
        assert "cannot install" in installing(control) and not os.path.exists(directory)
        release(releases, wanted, "#!/bin/sh\necho too old a system >&2\nexit 1\n")
        assert "does not run here: too old a system" in installing(control) and os.listdir(directory) == []
        archive = release(releases, wanted, "#!/bin/sh\nexit 0\n")
        with open(archive, "ab") as file:
            file.write(b"more")
        assert "checksum" in installing(control) and os.listdir(directory) == []
        with open(mock) as script:
            release(releases, wanted, script.read().replace("exec ", '[ "$1" = --version ] && exit 0\nexec '))
        program = os.path.join(directory, wanted, "bin", "zweipunkt")
        run, during = subprocess.run, []
        with unittest.mock.patch.object(subprocess, "run", side_effect=lambda *arguments, **options: (
                during.extend(os.listdir(directory)) or run(*arguments, **options))):
            assert installing(control) == program and os.listdir(directory) == [wanted]
        assert len(during) == 1 and during[0].startswith("new-"), during
        assert os.stat(directory).st_mode & 0o777 == 0o700
        # One that is installed while this one downloads is as good, and an older one stays.
        os.rename(os.path.join(directory, wanted), os.path.join(directory, "0.0.1"))
        fetch = control.fetch

        def slow_fetch(name):
            if name != "SHA256SUMS":
                shutil.copytree(os.path.join(directory, "0.0.1"), os.path.join(directory, wanted), symlinks=True)
            return fetch(name)

        control.fetch = slow_fetch
        assert installing(control) == program and sorted(os.listdir(directory)) == ["0.0.1", wanted]
        # But not one without a program.
        shutil.rmtree(os.path.join(directory, wanted))
        shutil.move(os.path.join(directory, "0.0.1", "bin"), os.path.join(work.name, "bin"))
        assert "cannot install" in installing(control)
        shutil.move(os.path.join(work.name, "bin"), os.path.join(directory, "0.0.1", "bin"))
        control.fetch = fetch
        shutil.rmtree(os.path.join(directory, wanted))
        assert installing(control) == program and sorted(os.listdir(directory)) == ["0.0.1", wanted]
        # What is installed is not downloaded again, and comes before the one in PATH, but after LADYBIRD.
        shutil.rmtree(releases)
        assert serving(empty, "--install-server") == (0, program, "")
        # What a killed installation left goes, and what a running one has stays, as do the profiles of the server.
        for name, minutes in (("new-old", 70), ("new-young", 50), ("Profiles", 70)):
            os.makedirs(os.path.join(directory, name, "bin"))
            os.utime(os.path.join(directory, name), (time.time() - 60 * minutes,) * 2)
        assert installing(control) == program
        assert sorted(os.listdir(directory)) == ["0.0.1", wanted, "Profiles", "new-young"], os.listdir(directory)
        for name in ("Profiles", "new-young"):
            shutil.rmtree(os.path.join(directory, name))
        with open(os.path.join(empty, "zweipunkt"), "w") as file:
            file.write("#!/bin/sh\nexit 1\n")
        os.chmod(file.name, 0o755)
        status, path, errors = serving(empty, "--start-server")
        assert status == 0 and serving(empty, "--stop-server", path)[0] == 0, (path, errors)
        assert "/usr/bin/false started no server" in serving("/usr/bin/false", "--start-server")[2]
        # The newest is the one with the highest number; what is no version or has no program does not count.
        for name in ("0.0.9", "999.9", "999.10", "Profiles", "new-1"):
            shutil.copytree(os.path.join(directory, wanted), os.path.join(directory, name))
        os.mkdir(os.path.join(directory, "1000"))
        assert control.newest_installed() == "999.10"
        assert installing(control) == control.installed_program("999.10")
        # A directory without a program is not replaced.
        shutil.rmtree(directory)
        os.makedirs(os.path.join(directory, wanted))
        assert "delete it" in installing(control)
        shutil.rmtree(directory)
        control.server_platform = lambda: None
        assert "no release" in installing(control) and not os.path.exists(directory)
    finally:
        for key, value in outside.items():
            os.environ.pop(key, None)
            if value is not None:
                os.environ[key] = value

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

    # The options for a server go alone, and an empty path is not the default socket.
    for arguments in (("--start-server", '{"type":"request_views"}'), ("--start-server", "--socket", path),
                      ("--start-server", "--name", "one"), ("--start-server", "--all-views"),
                      ("--start-server", "--stop-server", path), ("--stop-server", ""),
                      ("--install-server", "--start-server"), ("--install-server", '{"type":"request_views"}'),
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
