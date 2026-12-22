#!/usr/bin/env python3
"""Drive Ladybird pages on a zweipunkt server from a shell or an agent.

  ladybird-control.py [--socket PATH] [--name NAME] [--all-views] [--private]
                      [--full] [MESSAGE...]
  ladybird-control.py --start-server
  ladybird-control.py --stop-server PATH
  ladybird-control.py --install-server

MESSAGE is a JSON object, a request of plans/01-protocol.md section 6.7;
without any, they are read from standard input, one in a line.  Each is sent
once the one before is answered, and its answer is printed as a line of JSON.
The "text" of a "snapshot" is printed as it is, before the line with the rest
of that answer.  An "error" ends the program with status 1.  When standard
input ends without a message, the pages are printed.

In an answer, a string that is longer than 2000 characters is cut to them and
a list that is longer than 100 items to those, and "cut" in the answer names
each and says how long it is.  "request_views" prints of each page its "view",
"url" and "title", whether it is "loading" and "visible", its "dialog", and
its "opener", "pickers", "downloads" and "load_error" when it has them, and
"private" for a private page.  A list of "request_network" has of each request
its "id", "method", "url", "initiator", "document", "status", "size", "error" and
"pending", those it has, and none is longer than 200 characters.  The answer to
a "load" has no "title", "status" or "load_error" while the page is "loading":
they come with "wait_for_load".  --full prints every answer whole.  A message
that is sent again for that does again what it does: where an "eval" changes
the page, let its script return less instead.

The server goes on showing its pages to Emacs meanwhile.  PATH is its Unix
socket, by default the default socket, where a server started with
--server-default-socket listens.

The tool lists and reaches the pages that were opened under its name, by it or
by a page of those, and no others: a page that the server's user opened is an
"unknown view", and so is one of another name.  The name is
ladybird-control.py, or NAME, with which two programs on one server keep their
pages apart.  --all-views is for the others: every page of the server is
listed, with its "owner" when a name opened it, and reached, and
"request_browsing_history" and "shut_down", which ends the server, are
answered.

--private makes the pages that "create_view" opens private, as "private":true
in it does: they have the cookies and storage of the server's private session,
and the permissions granted there, which all of its private pages share and
which go when the last of them has closed and their downloads are over, and
they add nothing to its history.  The pages that they open are private too.  A
site can so be tried as another user beside the pages of a run without it.

--start-server starts a server of its own, with no pages, logins or history,
and prints the path of its socket, which --socket takes.  The server runs on
after the command, in a directory that it alone uses, until --stop-server with
that path ends it and removes the directory.  What its pages download is in
"downloads" in that directory, and goes with it.  Its cookies can be read and
set, which those of a server that was started without --server-control-cookies
cannot.  The program is that of the
environment variable LADYBIRD, else the newest installed one, else zweipunkt in
PATH.

--install-server downloads the server for this machine from
https://github.com/dakra/zweipunkt/releases, 54 MB for macOS 14.4 or later on
arm64 and 75 MB for Linux with glibc 2.39 or later on x86_64, checks it against
the checksums of the release and prints the path of its program.  It is
installed where the Emacs package has it, in a directory named after its version
in ~/Library/Application Support/zweipunkt on macOS, and in zweipunkt in
XDG_DATA_HOME, by default ~/.local/share, on Linux.  When that version or a newer
one is there, nothing is downloaded.

An answer about a page that is open has its "url" and "title", whether it is
"loading", the "dialog" that is open in it or null, the "status" or
"load_error" of its load, and how many "errors" its console has had, which
"request_console" shows.  Once a dialog has been open for 300 ms, "eval",
"click", "fill", "press", "hover", "wait_for", "request_snapshot" and most
screenshots are an error; "dialog_closed" answers the dialog.

What a page asks beside a dialog holds nothing up and is in "pickers" of the
answers until it is answered: the files for a file input that was clicked, the
choice from the list of a select that a click opened, a colour, a date, a
permission, or whether a link may open another program.  Each has a "type" and
an "id", and a message of that type with "_closed" answers it.  A page has one
of the first four open at a time.

A link or a URL that is a file to download leaves the page as it is, and a
window that opened for one closes.  The answers about the page have the
download in "downloads", with its "status" and the "path" of the file: in
each answer until it is over, and in one more then.  With "completed" the file
is at "path".  A click, and each message that is answered as one, waits for
the downloads that begin while it waits, and so does "wait_for_load".  One
that takes longer than the message waits is an error that names it: it goes
on, so do not click again.  A server that was not started with --start-server
saves the file where its user has downloads saved.

Messages ("view" may be left out for the view of the answer before; a field
that a message does not take is an error, and nothing is sent):

  {"type":"request_views"}                    the pages, each with the
                                              "opener" whose page opened it
  {"type":"request_downloads"}                what the pages have downloaded
                                              and how far each is, also what
                                              an answer has told of
  {"type":"create_view","url":URL}            open a page, hidden from the user,
                                              800 by 600 at a "dpr" of 1 unless
                                              "width", "height" and "dpr" say
                                              otherwise
  {"type":"close_view","view":N}
  {"type":"load","url":URL}                   also "load_html" with "html",
                                              "reload" and "stop".  For a page
                                              with the "status" 401 load its
                                              URL once as
                                              https://USER:PASSWORD@HOST/PATH,
                                              then URLs without them
  {"type":"wait_for_load"}                    wait until the page has loaded:
                                              its HTTP "status", or an error
                                              when it could not be loaded or a
                                              dialog holds it up
  {"type":"request_snapshot"}                 the outline of the page: a line
                                              for each element with its role,
                                              its name, its "ref" and its
                                              state, and one for each text.
                                              "selector" or "ref" for one
                                              element: its line, and below it
                                              what is in it;
                                              "limit":N for another number of
                                              bytes than 16000, and "offset":N,
                                              the "next" of an answer, for
                                              what follows it
                                              "covered_by" in the answer names
                                              what lies over the whole page
  {"type":"request_snapshot","match":REGEXP}  the lines of the whole outline in
                                              which REGEXP finds something, each
                                              below the lines that it is in, and
                                              how many "matches" there are.
                                              "reject|decline" finds a text,
                                              "^(main|navigation|heading) " the
                                              elements of a role.  "limit" as
                                              above, with --full too, and no
                                              "offset"
  {"type":"wait_for","selector":CSS}          wait until an element shows
  {"type":"click","selector":CSS}             answered when the page that the
                                              click leads to has loaded, or
                                              a dialog holds it up; an error
                                              when that page cannot be loaded.
                                              Also waits for what the page
                                              asks the network for since the
                                              click, up to 3 s: "settled":false
                                              when it was not done by then.
                                              "opened" has the views of the
                                              pages that it opened in new tabs,
                                              "popup_blocked" why it could not.
                                              "button":"right" or "middle" for
                                              another button, "clicks":2 for a
                                              double click, "modifiers":N as for
                                              a "press", and "x" and "y" for a
                                              place in the element: a pixel of
                                              its "screenshot", from 0, 0 at the
                                              top left.  No menu opens for a
                                              right click that the page leaves
                                              alone
  {"type":"fill","selector":CSS,"text":TEXT}  put TEXT in a field in place of
                                              what it holds, or choose the
                                              option of a select that TEXT
                                              names.  An input for a date, a
                                              time, a colour or a range takes
                                              TEXT as its value, written as
                                              "2026-12-18", "09:30",
                                              "2026-12-18T09:30", "#ff0000" or
                                              "7".  A checkbox takes a "click".
                                              Answered as a click is.
                                              With "keys":true the text is
                                              typed key by key, for a field
                                              that a script of the page
                                              watches by its keys, as that of
                                              an editor or of a calendar that
                                              the page draws: a line break is
                                              Return
  {"type":"press","key":KEY}                  press a key: one character, or a
                                              name such as "Return", "Tab",
                                              "Escape", "Backspace", "Left" or
                                              "F5".  With "selector" in that
                                              element, else where the focus is;
                                              "modifiers":N for 1 shift, 2
                                              control, 4 alt, 8 super, added
                                              up.  Answered as a click is
  {"type":"hover","selector":CSS}             move the pointer over an element;
                                              "x" and "y" as for a click
  {"type":"drag","selector":CSS,"to":{"selector":CSS}}
                                              press the button on the element,
                                              move the pointer to that of "to",
                                              which is in the same document, and
                                              release it there.  Both take a
                                              "ref" too, and "x" and "y" as for
                                              a click; "modifiers":N are held
                                              meanwhile.  The two places have to
                                              be in view at the same time.
                                              Answered as a click is
  {"type":"wheel","selector":CSS,"dy":N}      turn the wheel over an element: 120
                                              is about a notch, more than 0
                                              scrolls down, and "dx" to the
                                              right; "x", "y" and "modifiers" as
                                              for a click.  Answered when the
                                              scrolling is over
  {"type":"history","delta":N}                -1 goes back, 1 forward; answered
                                              when that page has loaded
  {"type":"set_viewport","width":W,"height":H}
                                              resize a page that Emacs does not
                                              show; also "dpr"
  {"type":"set_media_features","color_scheme":"dark"}
                                              what the page is told that the user
                                              prefers: "color_scheme" "light" or
                                              "dark", "contrast" "more", "less" or
                                              "no-preference", "reduced_motion"
                                              "reduce" or "no-preference"; null
                                              goes back to the setting of the
                                              server.  It stays for the pages that
                                              the view loads later
  {"type":"request_cookies"}                  the cookies of all sites, also those
                                              that are kept from scripts.  With
                                              "path":FILE they go to that file,
                                              which only this user can read, and
                                              the answer has how many it "saved"
  {"type":"set_cookies","path":FILE}          set the cookies of such a file, or
                                              with "cookies" in place of "path"
                                              those of an array.  A cookie has a
                                              "name" and a "value", and can have a
                                              "domain", which is else that of the
                                              page, "host_only", "path", "secure",
                                              "http_only", "same_site" and
                                              "expires" in milliseconds since 1970:
                                              0 removes it.  "refused" in the
                                              answer names those that the server
                                              did not take
  {"type":"eval","source":JS}                 the value of a script; with "args"
                                              JS is a function they are passed
                                              to.  A promise is waited for.
                                              The scripts that it runs in
                                              a page share a scope: a const or
                                              let of one is there in the next
  {"type":"request_source"}                   the page's source as it was received
  {"type":"request_console"}                  what the page logged, which
                                              errors its scripts ran into and
                                              what it asked for and did not
                                              get, the latest 100; "since":N
                                              for those after the "next" of an
                                              answer before, which "total" then
                                              counts, "limit":N for another
                                              number
  {"type":"request_network"}                  what the page asked the network
                                              for and how each request ended,
                                              the latest 100; "since" and
                                              "limit" as for the console.  That
                                              for the page itself or for a frame
                                              has "document":true.
                                              "match":REGEXP for those with a URL
                                              in which it finds something,
                                              "initiator":REGEXP for those that
                                              such a one asked for, as
                                              "fetch|xmlhttprequest", and
                                              "failed":true for those with an
                                              "error" or a status of 400 or more;
                                              "total" then counts these
  {"type":"request_network","id":N}           request N of that list with its
                                              headers and bodies
  {"type":"request_selection"}                the selected text
  {"type":"screenshot","kind":KIND}           "visible", "full", or "element" with
                                              a "selector"; the PNG is saved as
                                              "path", an absolute one, or a file
                                              the server chooses
  {"type":"dialog_closed","id":N,"accepted":BOOL}
                                              answer the dialog that an answer
                                              shows; "text" for a prompt.
                                              Answered as a click is
  {"type":"file_picker_closed","id":N,"paths":[PATH]}
                                              give a file input the files at
                                              these paths, which the server
                                              reads; none choose nothing.
                                              Answered when the page has them
  {"type":"select_closed","id":N,"item":ID}   choose the item of a select with
                                              that "id", or none with null
  {"type":"color_picker_closed","id":N,"color":"#rrggbb"}
  {"type":"date_picker_closed","id":N,"value":TEXT}
  {"type":"permission_closed","id":N,"outcome":OUTCOME}
                                              "allow_once", "allow_always",
                                              "deny" or "dismiss"
  {"type":"external_url_closed","id":N,"open":BOOL}
                                              true opens the other program on
                                              the machine of the server
  {"type":"request_browsing_history","limit":N}

A REGEXP is a regular expression of Python, in which a letter is also the other
case of it.  In JSON its backslash is written twice, as in "\\\\bedit\\\\b": a "\\b"
is a backspace.  The tool searches the answer of the server for it: "match",
"initiator" and "failed" are not in the protocol.

A "selector" finds the first match that shows: in the document of the page,
then in its shadow trees, then in the documents of its frames, those of other
sites last.  It matches within one of them, so "iframe button" finds no button
of a frame.  In place of "selector" a message takes "ref" with the ref of a
snapshot, as "e12": it names that one element for as long as it is in the
page, whichever frame it is in.  After the page has gone to another, a ref is
an error and a new snapshot gives those of the new page.

The messages that wait take a "timeout" in milliseconds.  Without one, a
message with a "selector" or a "ref" waits for 5000, so that a selector that
finds nothing costs 5 seconds at most, and the others for 30000.  A click on a
link to a page that takes longer to load needs a "timeout".  After an error
that says that the click or the drag was made, the field was filled, the text
was typed, the key was pressed or the wheel was turned, "wait_for_load" waits
for the page: the same message again would do it twice.

  ladybird-control.py '{"type":"create_view","url":"https://example.org"}' \\
      '{"type":"wait_for_load"}' '{"type":"eval","source":"document.title"}'
  ladybird-control.py '{"type":"request_snapshot","view":3}' \\
      '{"type":"click","ref":"e2"}' '{"type":"request_snapshot"}'

On standard input a message needs no quoting for the shell:

  ladybird-control.py <<'EOF'
  {"type":"create_view","url":"https://example.org"}
  {"type":"wait_for_load"}
  {"type":"eval","source":"document.querySelector('h1').textContent"}
  EOF
"""

import argparse
import glob
import hashlib
import http.client
import io
import json
import os
import platform
import re
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import ladybird_protocol as proto  # noqa: E402

WITHOUT_VIEW = {"request_views", "request_downloads", "create_view", "request_browsing_history", "shut_down"}
# With a selector or a ref these wait for an element, which a wrong one never finds.
WAIT_FOR_AN_ELEMENT = {"click", "fill", "press", "hover", "drag", "wheel", "wait_for", "request_snapshot", "screenshot"}
ELEMENT_TIMEOUT = 5000
STRING_LIMIT = 2000
LIST_LIMIT = 100
REQUEST_STRING_LIMIT = 200
REQUEST_FIELDS = {"id", "method", "url", "initiator", "document", "status", "size", "error", "pending"}
# What the messages take beside "type", "view" and "request".  The server ignores what it does not know.
ELEMENT_FIELDS = {"selector", "ref", "timeout"}
PLACE_FIELDS = {"x", "y"}
FIELDS = {
    "request_views": set(),
    "request_downloads": set(),
    "create_view": {"url", "width", "height", "dpr", "private"},
    "close_view": set(),
    "load": {"url"},
    "load_html": {"html"},
    "reload": {"bypass_cache"},
    "stop": set(),
    "wait_for_load": {"timeout"},
    "request_snapshot": ELEMENT_FIELDS | {"limit", "offset", "match"},
    "wait_for": ELEMENT_FIELDS,
    "click": ELEMENT_FIELDS | PLACE_FIELDS | {"button", "clicks", "modifiers"},
    "fill": ELEMENT_FIELDS | {"text", "keys"},
    "press": ELEMENT_FIELDS | {"key", "modifiers"},
    "hover": ELEMENT_FIELDS | PLACE_FIELDS,
    "drag": ELEMENT_FIELDS | PLACE_FIELDS | {"to", "modifiers"},
    "wheel": ELEMENT_FIELDS | PLACE_FIELDS | {"dx", "dy", "modifiers"},
    "history": {"delta", "timeout"},
    "set_viewport": {"width", "height", "dpr"},
    "set_media_features": {"color_scheme", "contrast", "reduced_motion"},
    "request_cookies": {"path"},
    "set_cookies": {"cookies", "path"},
    "eval": {"source", "args", "print", "timeout"},
    "request_source": {"timeout"},
    "request_console": {"since", "limit"},
    "request_network": {"id", "since", "limit", "match", "initiator", "failed"},
    "request_selection": set(),
    "screenshot": ELEMENT_FIELDS | {"kind", "path"},
    "dialog_closed": {"id", "accepted", "text", "timeout"},
    "file_picker_closed": {"id", "paths", "timeout"},
    "select_closed": {"id", "item", "timeout"},
    "color_picker_closed": {"id", "color", "timeout"},
    "date_picker_closed": {"id", "value", "timeout"},
    "permission_closed": {"id", "outcome", "timeout"},
    "external_url_closed": {"id", "open", "timeout"},
    "request_browsing_history": {"limit"},
    "shut_down": set(),
}
# What needs a server with "control_pointer": these messages, and these fields of others.  One without it would do a
# plain click for a click with them.
POINTER_MESSAGES = {"drag", "wheel"}
POINTER_FIELDS = {"click": PLACE_FIELDS | {"button", "clicks", "modifiers"}, "hover": PLACE_FIELDS}
# What needs a server with "control_cookies".  The tool reads and writes the file of their "path".
COOKIE_MESSAGES = {"request_cookies", "set_cookies"}
COOKIE_FIELDS = {"name", "value", "domain", "host_only", "path", "secure", "http_only", "same_site", "expires",
                 "partition"}
# The fields of a message that the server does not know: the tool searches the answer for what they ask for.
SEARCH_FIELDS = {"request_snapshot": {"match"}, "request_network": {"match", "initiator", "failed"}}
# How much of what a search finds is printed without a "limit", and the limit that has all there is to search: the
# bytes of an outline that the server sends at most, and the requests that it keeps.
SEARCH_LIMIT = {"request_snapshot": 16000, "request_network": 100}
WHOLE_LIMIT = {"request_snapshot": 16 << 20, "request_network": 1000}
VIEW_FIELDS = {"view", "url", "title", "loading", "visible", "dialog"}
VIEW_FIELDS_IF_SET = {"opener", "pickers", "downloads", "load_error", "private"}
# The release that --install-server installs, that of `ladybird--wanted-server-version' in lisp/ladybird-install.el.
SERVER_VERSION = "0.2.0"
SERVER_RELEASES = "https://github.com/dakra/zweipunkt/releases/download"


def check_fields(message, welcome):
    """End the program when MESSAGE has a field that it does not take, or one that the server with WELCOME ignores."""
    kind = message.get("type")
    if not isinstance(kind, str) or kind not in FIELDS:
        return
    takes = FIELDS[kind] | {"type", "request"} | (set() if kind in WITHOUT_VIEW else {"view"})
    if unknown := message.keys() - takes:
        sys.exit(f'ladybird-control.py: a "{kind}" takes no "{min(unknown)}"; it takes '
                 + (", ".join(f'"{field}"' for field in sorted(FIELDS[kind])) or "nothing"))
    to = message.get("to")
    if isinstance(to, dict) and (unknown := to.keys() - PLACE_FIELDS - {"selector", "ref"}):
        sys.exit(f'ladybird-control.py: the "to" of a "drag" takes no "{min(unknown)}"; '
                 'it takes "ref", "selector", "x", "y"')
    new = {kind} if kind in POINTER_MESSAGES else message.keys() & POINTER_FIELDS.get(kind, set())
    if new and "control_pointer" not in welcome.get("features", ()):
        what = f'"{kind}"' if kind in new else f'"{min(new)}" of a "{kind}"'
        sys.exit(f"ladybird-control.py: the server is too old for the {what}: {welcome.get('server')}")
    if kind in COOKIE_MESSAGES and "control_cookies" not in welcome.get("features", ()):
        sys.exit(f'ladybird-control.py: the server takes no "{kind}": it was started without --server-control-cookies, '
                 f"which --start-server gives a server that knows it: {welcome.get('server')}")


def cookie_file_of(message):
    """Take the "path" of MESSAGE out of it when that is about cookies, and give a "set_cookies" those of the file.
    Return the path of the file for the cookies of the answer, or None."""
    kind = message.get("type")
    if kind not in COOKIE_MESSAGES:
        return None
    path = message.pop("path", None)
    if path is not None and (not isinstance(path, str) or not path):
        sys.exit(f'ladybird-control.py: the "path" of a "{kind}" is the name of a file')
    if kind == "request_cookies":
        return path
    if path is not None:
        if "cookies" in message:
            sys.exit('ladybird-control.py: a "set_cookies" takes "cookies" or a "path", not both')
        try:
            with open(path, encoding="utf-8") as file:
                message["cookies"] = json.load(file)
        except (OSError, ValueError) as error:
            sys.exit(f"ladybird-control.py: no cookies in {path}: {error}")
    cookies = message.get("cookies")
    for cookie in cookies if isinstance(cookies, list) else ():
        if isinstance(cookie, dict) and (unknown := cookie.keys() - COOKIE_FIELDS):
            sys.exit(f'ladybird-control.py: a cookie has no "{min(unknown)}"; it has '
                     + ", ".join(f'"{field}"' for field in sorted(COOKIE_FIELDS)))
    return None


def save_cookies(answer, path):
    """Write the cookies of ANSWER to the file PATH, which only this user can read, and leave their number in ANSWER."""
    cookies = answer.pop("cookies")
    path = os.path.abspath(path)
    try:
        descriptor, new = tempfile.mkstemp(dir=os.path.dirname(path))
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as file:
                json.dump(cookies, file)
            os.replace(new, path)
        except BaseException:
            os.unlink(new)
            raise
    except OSError as error:
        sys.exit(f"ladybird-control.py: cannot save the cookies: {error}")
    answer["path"], answer["saved"] = path, len(cookies)


def search_of(message):
    """Take the search in the answer to MESSAGE out of it and return that, or None when it has none.
    MESSAGE then asks for all there is to search."""
    kind = message.get("type")
    search = {field: message.pop(field) for field in SEARCH_FIELDS.get(kind, set()) & message.keys()}
    if not search:
        return None
    if other := {"offset", "id"} & message.keys():
        sys.exit(f'ladybird-control.py: "{min(search)}" does not go with "{min(other)}"')
    for field in search.keys() - {"failed"}:
        try:
            search[field] = re.compile(search[field], re.IGNORECASE)
        except (re.error, TypeError) as error:
            sys.exit(f'ladybird-control.py: "{field}" is not a regular expression: {error}')
    if type(search.setdefault("failed", False)) is not bool:
        sys.exit('ladybird-control.py: "failed" is true or false')
    search["limit"] = message.get("limit", SEARCH_LIMIT[kind])
    if type(search["limit"]) is not int or search["limit"] < 1:
        sys.exit('ladybird-control.py: "limit" is a whole number of at least 1')
    message["limit"] = WHOLE_LIMIT[kind]
    return search


def found_lines(outline, pattern, limit):
    """Return the lines of OUTLINE in which PATTERN finds something, each below the lines that it is in.
    They have at most LIMIT bytes.  The second value is how many lines match, the third how many of them are there."""
    lines, matches, shown = [], 0, 0
    # The line at hand and those that it is in, and how many of these LINES has.
    above, there = [], 0
    size = -1  # NB: No line end follows the last line.
    for line in outline.splitlines():
        content = line.lstrip(" ")
        depth = (len(line) - len(content)) // 2
        above[depth:] = [line]
        there = min(there, depth)
        if not pattern.search(content):
            continue
        matches += 1
        size += sum(len(new.encode()) + 1 for new in above[there:])
        if size <= limit:
            lines += above[there:]
            there = len(above)
            shown += 1
    return "\n".join(lines), matches, shown


def is_found(request, search):
    """Return whether the request REQUEST of a page is one that SEARCH asks for."""
    return ((not search["failed"] or "error" in request or request.get("status", 0) >= 400)
            and ("match" not in search or search["match"].search(request["url"]) is not None)
            and ("initiator" not in search or search["initiator"].search(request.get("initiator", "")) is not None))


def leave_found(answer, search):
    """Leave in ANSWER what SEARCH finds in it."""
    if answer["type"] == "snapshot":
        answer["text"], answer["matches"], shown = found_lines(answer["text"], search["match"], search["limit"])
        if shown < answer["matches"]:
            answer["cut"] = f"the lines to {shown} of {answer['matches']} matches (a larger limit has more)"
    elif answer["type"] == "network_requests":
        found = [request for request in answer["requests"] if is_found(request, search)]
        answer["requests"], answer["total"] = found[-search["limit"]:], len(found)


def cut(value, path, cuts, limit=STRING_LIMIT):
    """Return VALUE with its long strings and lists cut, and add what was cut to CUTS.
    A string is long with more than LIMIT characters."""
    if isinstance(value, str) and len(value) > limit:
        cuts.append(f"{path} to {limit} of {len(value)} characters")
        return value[:limit]
    if isinstance(value, list):
        if len(value) > LIST_LIMIT:
            cuts.append(f"{path} to {LIST_LIMIT} of {len(value)} items")
        return [cut(item, f"{path}[{index}]", cuts, limit) for index, item in enumerate(value[:LIST_LIMIT])]
    if isinstance(value, dict):
        return {key: cut(item, f"{path}.{key}" if path else key, cuts, limit) for key, item in value.items()}
    return value


def shortened(answer, message, all_views):
    """Return ANSWER, the one to MESSAGE, as it is printed without --full.  With ALL_VIEWS a view has its owner."""
    if answer["type"] == "views":
        if_set = VIEW_FIELDS_IF_SET | ({"owner"} if all_views else set())
        answer["views"] = [{key: value for key, value in view.items()
                            if key in VIEW_FIELDS or key in if_set and value is not None}
                           for view in answer["views"]]
    if answer["type"] == "done" and message["type"] == "load" and answer.get("loading"):
        # These are of the page before.
        answer = {key: value for key, value in answer.items() if key not in ("title", "status", "load_error")}
    cuts = []
    if answer["type"] == "network_requests" and "id" not in message:
        answer["requests"] = cut([{key: value for key, value in request.items() if key in REQUEST_FIELDS}
                                  for request in answer["requests"]], "requests", cuts, REQUEST_STRING_LIMIT)
    answer = cut(answer, "", cuts)
    if cuts:
        more = f" and {len(cuts) - 5} more" if len(cuts) > 5 else ""
        before = f"{answer['cut']}; " if "cut" in answer else ""
        answer["cut"] = f"{before}{', '.join(cuts[:5])}{more}; --full prints all"
    return answer


def ask(connection, message, args):
    """Send MESSAGE, print its answer as ARGS has it and return it.  An error ends the program."""
    search = search_of(message)
    cookie_file = cookie_file_of(message)
    try:
        answer = connection.ask(message)
    except (OSError, proto.Desync) as error:
        sys.exit(f"ladybird-control.py: {error}")
    del answer["request"]
    if search:
        leave_found(answer, search)
    if cookie_file and answer["type"] == "cookies":
        save_cookies(answer, cookie_file)
    if answer["type"] == "snapshot" and (outline := answer.pop("text")):
        print(outline)
    printed = answer if args.full else shortened(answer, message, args.all_views)
    print(json.dumps(printed, ensure_ascii=False), flush=True)
    if answer["type"] == "error":
        if answer.get("message") == "unknown view" and not args.all_views:
            sys.exit(f"ladybird-control.py: the page is closed, or it was not opened under the name {args.name}: "
                     "--name has the pages of another name, --all-views every page of the server")
        if message.get("type") == "request_browsing_history" and not args.all_views:
            sys.exit("ladybird-control.py: --all-views has the history of the server")
        sys.exit(1)
    return answer


SERVER_DIRECTORY = "ladybird-control-"
SERVER_SOCKET = "server.sock"
# The file that --start-server leaves in the directory of a server, with the id of its process.
SERVER_MARK = "pid"


def listener(path):
    """Return the id of the process that listens on the socket PATH, or None when none does."""
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(5)
        try:
            connection.connect(path)
        except (FileNotFoundError, ConnectionRefusedError):
            return None
        if sys.platform == "darwin":
            process = struct.unpack("i", connection.getsockopt(0, 2, 4))[0]  # SOL_LOCAL, LOCAL_PEERPID
        else:
            process = struct.unpack("3i", connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[0]
    if process <= 0:
        raise OSError("the system does not say which process listens there")
    return process


def alive(process):
    """Return whether the process with the id PROCESS is there."""
    try:
        os.kill(process, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def left_after(seconds, processes):
    """Wait for PROCESSES to end, for SECONDS at most, and return those that have not."""
    deadline = time.monotonic() + seconds
    while (processes := [process for process in processes if alive(process)]) and time.monotonic() < deadline:
        time.sleep(0.05)
    return processes


def signal_all(processes, signal_number):
    """Send the signal to those of PROCESSES that are there."""
    for process in processes:
        try:
            os.kill(process, signal_number)
        except OSError:
            pass


def end(server):
    """End the process SERVER and those that it started, and return the ones that are left."""
    try:
        started = subprocess.run(["pgrep", "-P", str(server)], capture_output=True, text=True).stdout.split()
    except OSError:
        started = []
    # A server that is told to end ends the processes that it started.
    signal_all([server], signal.SIGTERM)
    if left := left_after(10, [server, *map(int, started)]):
        signal_all(left, signal.SIGKILL)
        left = left_after(5, left)
    return left


def server_platform():
    """Return the name that releases of the server have for this machine, or None without a release for it."""
    if sys.platform == "linux" and platform.libc_ver()[0] != "glibc":
        return None
    return {("darwin", "arm64"): "macos-arm64",
            ("linux", "x86_64"): "linux-x86_64"}.get((sys.platform, platform.machine()))


def servers_directory():
    """Return the directory that has a directory for each installed version of the server."""
    if sys.platform == "darwin":
        data = os.path.expanduser("~/Library/Application Support")
    else:
        data = os.environ.get("XDG_DATA_HOME", "")
        if not data.startswith("/"):
            data = os.path.expanduser("~/.local/share")
    return os.path.join(data, "zweipunkt")


def installed_program(version):
    """Return the path of the program of the installed server VERSION."""
    return os.path.join(servers_directory(), version, "bin", "zweipunkt")


def version_key(version):
    """Return what VERSION is compared by."""
    return [int(number) for number in version.split(".")]


def newest_installed():
    """Return the newest installed version of the server, or None."""
    try:
        names = os.listdir(servers_directory())
    except OSError:
        return None
    return max((name for name in names
                if re.fullmatch(r"[0-9]+(\.[0-9]+)*", name) and os.access(installed_program(name), os.X_OK)),
               key=version_key, default=None)


def fetch(name):
    """Return the contents of the file NAME of the release of SERVER_VERSION."""
    with urllib.request.urlopen(f"{SERVER_RELEASES}/v{SERVER_VERSION}/{name}", timeout=30) as answer:
        return answer.read()


def delete_killed_installations():
    """Delete what installations left that were killed while they unpacked.
    One that runs needs its directory for seconds, so those older than an hour are deleted."""
    for directory in glob.glob(os.path.join(glob.escape(servers_directory()), "new-*")):
        try:
            age = time.time() - os.path.getmtime(directory)
        except OSError:
            continue
        if age > 3600:
            shutil.rmtree(directory, ignore_errors=True)


def install_server():
    """Install the server of SERVER_VERSION unless it or a newer one is, and print the path of its program."""
    delete_killed_installations()
    installed = newest_installed()
    if installed and version_key(installed) >= version_key(SERVER_VERSION):
        print(installed_program(installed))
        return
    if not server_platform():
        sys.exit("ladybird-control.py: there is no release of zweipunkt for this machine; "
                 "it has to be built from source, https://github.com/dakra/zweipunkt")
    directory = os.path.join(servers_directory(), SERVER_VERSION)
    if os.path.lexists(directory):
        sys.exit(f"ladybird-control.py: {directory} has no program; delete it and try again")
    name = f"zweipunkt-{SERVER_VERSION}-{server_platform()}"
    print(f"ladybird-control.py: downloading {name}", file=sys.stderr)
    try:
        sums, archive = fetch("SHA256SUMS").decode(errors="replace"), fetch(f"{name}.tar.xz")
        if not re.search(rf"^{hashlib.sha256(archive).hexdigest()} [ *]{re.escape(name)}\.tar\.xz$", sums, re.M):
            sys.exit(f"ladybird-control.py: the checksum of {name}.tar.xz is not that of the release")
        # The server keeps its profiles there too.
        os.makedirs(servers_directory(), mode=0o700, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="new-", dir=servers_directory()) as new:
            with tarfile.open(fileobj=io.BytesIO(archive), mode="r:xz") as tar:
                # NB: Python 3.11 has filters since 3.11.4, whose `data_filter' refuses the link bin/zweipunkt.
                tar.extraction_filter = getattr(tarfile, "tar_filter", None)
                tar.extractall(new)
            ran = subprocess.run([os.path.join(new, name, "bin", "zweipunkt"), "--version"],
                                 stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace",
                                 timeout=60)
            if ran.returncode:
                sys.exit(f"ladybird-control.py: {name} does not run here: "
                         f"{ran.stderr.strip() or f'status {ran.returncode}'}")
            try:
                os.rename(os.path.join(new, name), directory)
            except OSError:
                # Emacs or another run of the tool may have installed it meanwhile.
                if not os.access(installed_program(SERVER_VERSION), os.X_OK):
                    raise
    except (OSError, http.client.HTTPException, tarfile.TarError, subprocess.TimeoutExpired) as error:
        sys.exit(f"ladybird-control.py: cannot install {name}: {error}")
    print(installed_program(SERVER_VERSION))


def cookie_option(program):
    """Return the option that gives a server of PROGRAM its cookie messages, in a list, which an older one lacks."""
    usage = subprocess.run([program, "--help"], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           errors="replace", timeout=30)
    option = "--server-control-cookies"
    return [option] if option in usage.stdout + usage.stderr else []


def start_server():
    """Start a server in a directory of its own and print the path of its socket."""
    installed = newest_installed()
    program = (os.environ.get("LADYBIRD") or installed and installed_program(installed)
               or shutil.which("zweipunkt"))
    if not program:
        sys.exit("ladybird-control.py: no server to start: "
                 + ("--install-server installs zweipunkt, and LADYBIRD names a program that is elsewhere"
                    if server_platform() else "there is no release of zweipunkt for this machine; set LADYBIRD to a "
                    "program built from source, or have it in PATH"))
    directory = tempfile.mkdtemp(prefix=SERVER_DIRECTORY)
    path = os.path.join(directory, SERVER_SOCKET)
    server = None
    try:
        os.mkdir(f"{directory}/downloads")
        # The program returns once its server, in a session of its own, accepts connections.
        started = subprocess.run(
            [program, f"--server-socket={path}", "--server-background",
             f"--server-log={directory}/server.log", "--profile-path", f"{directory}/profile",
             *cookie_option(program)],
            env={**os.environ, "XDG_DATA_HOME": f"{directory}/data", "XDG_DOWNLOAD_DIR": f"{directory}/downloads"},
            stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=90)
        failure = (started.stderr.strip() or f"status {started.returncode}") if started.returncode else None
    except (OSError, subprocess.TimeoutExpired) as error:
        failure = str(error)
    try:
        server = listener(path)
        if not failure and not server:
            failure = "it ended without one"
        if not failure:
            with open(os.path.join(directory, SERVER_MARK), "w") as mark:
                mark.write(f"{server}\n")
    except OSError as error:
        failure = failure or str(error)
    if failure:
        if server:
            end(server)
        shutil.rmtree(directory, ignore_errors=True)
        sys.exit(f"ladybird-control.py: {program} started no server: {failure}")
    print(path)


def stop_server(path):
    """End the server that --start-server started on the socket PATH and remove its directory."""
    path = os.path.abspath(path)
    directory = os.path.dirname(path)
    mark = os.path.join(directory, SERVER_MARK)
    try:
        made, marked = os.lstat(directory), os.lstat(mark)
        socket_there = os.lstat(path) if os.path.lexists(path) else None
        # NB: What is ended and removed is what --start-server made: no link, and nothing of another name or user.
        taken = (os.path.basename(path) == SERVER_SOCKET and os.path.basename(directory).startswith(SERVER_DIRECTORY)
                 and stat.S_ISDIR(made.st_mode) and made.st_uid == os.getuid() and not made.st_mode & 0o077
                 and stat.S_ISREG(marked.st_mode)
                 and (not socket_there or stat.S_ISSOCK(socket_there.st_mode) and socket_there.st_nlink == 1))
    except OSError:
        taken = False
    if not taken:
        sys.exit(f"ladybird-control.py: {path} is not the socket of a server that --start-server started "
                 "and that is not stopped yet")
    try:
        server = listener(path)
        with open(mark) as file:
            started = file.read().strip()
    except OSError as error:
        sys.exit(f"ladybird-control.py: cannot tell which process listens on {path}: {error}")
    if server and str(server) != started:
        sys.exit(f"ladybird-control.py: the process {server} listens on {path}, "
                 f"and not {started}, which --start-server started")
    # NB: A server whose socket was removed, or that takes no connection, is not found through the socket.
    if not server and started.isdecimal() and alive(int(started)):
        sys.exit(f"ladybird-control.py: nothing listens on {path}, but the process {started}, which did, is there; "
                 f"once it has ended, this removes {directory}")
    if server and (left := end(server)):
        sys.exit(f"ladybird-control.py: these processes of the server did not end: {left}")
    shutil.rmtree(directory)
    print(f"stopped the server and removed {directory}" if server else f"no server ran there; removed {directory}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                     usage=argparse.SUPPRESS)
    parser.add_argument("--socket", help=argparse.SUPPRESS)
    parser.add_argument("--name", help=argparse.SUPPRESS)
    parser.add_argument("--all-views", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--private", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--full", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--start-server", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--stop-server", metavar="PATH", help=argparse.SUPPRESS)
    parser.add_argument("--install-server", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("messages", nargs="*", help=argparse.SUPPRESS)
    args = parser.parse_intermixed_args()
    # NB: An empty path, as of a variable that was to have one, is not the default socket.
    if args.socket == "" or args.stop_server == "":
        parser.error("the path of the socket is empty")
    servers = [args.start_server, args.stop_server, args.install_server]
    if any(servers):
        if (args.messages or args.socket or args.name is not None or args.all_views or args.private or args.full
                or len([option for option in servers if option]) > 1):
            parser.error("--start-server, --stop-server and --install-server go alone")
        if args.install_server:
            return install_server()
        # NB: `listener' knows how these two systems tell which process listens on a socket.
        if sys.platform not in ("darwin", "linux"):
            parser.error("--start-server and --stop-server are for macOS and Linux")
        return start_server() if args.start_server else stop_server(args.stop_server)
    if args.name == "":
        parser.error("--name needs a name")
    if args.name is None:
        args.name = "ladybird-control.py"
    try:
        connection = proto.ControlConnection(args.socket or proto.default_socket(), args.name, not args.all_views)
    except OSError as error:
        sys.exit(f"ladybird-control.py: cannot connect to the server: {error}")
    if not args.all_views and "control_own_views" not in connection.welcome.get("features", ()):
        sys.exit("ladybird-control.py: the server cannot keep the tool to the pages of its name; "
                 "--all-views works on every page of the server")
    view = None
    asked = False
    for text in args.messages or sys.stdin:
        if not text.strip():
            continue
        try:
            message = json.loads(text)
        except ValueError as error:
            sys.exit(f"ladybird-control.py: not JSON: {error}: {text.strip()}")
        if not isinstance(message, dict):
            sys.exit(f"ladybird-control.py: not an object: {text.strip()}")
        kind = message.get("type")
        check_fields(message, connection.welcome)
        if kind not in WITHOUT_VIEW:
            if view is not None:
                message.setdefault("view", view)
            if "view" not in message:
                sys.exit(f'ladybird-control.py: no "view" in {text.strip()}, and no answer before it had one; '
                         '{"type":"request_views"} lists the pages')
        if kind in WAIT_FOR_AN_ELEMENT and ("selector" in message or "ref" in message):
            message.setdefault("timeout", ELEMENT_TIMEOUT)
        if kind == "create_view" and args.private:
            message.setdefault("private", True)
        view = ask(connection, message, args).get("view", view)
        asked = True
    if not asked:
        ask(connection, {"type": "request_views"}, args)
        which = "open pages" if args.all_views else f"pages that were opened under the name {args.name}"
        print(f"ladybird-control.py: no message, so these are the {which}; --help lists the messages",
              file=sys.stderr)


if __name__ == "__main__":
    main()
