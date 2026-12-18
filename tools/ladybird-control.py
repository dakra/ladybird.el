#!/usr/bin/env python3
"""Drive the pages of a Ladybird Emacs server from a shell or an agent.

  ladybird-control.py [--socket PATH] [MESSAGE...]

MESSAGE is a JSON object, a request of plans/01-protocol.md section 6.7;
without any, they are read from standard input, one in a line.  Each is sent
once the one before is answered, and its answer is printed as a line of JSON.
The "text" of a "snapshot" is printed as it is, before the line with the rest
of that answer.  An "error" ends the program with status 1.

The server goes on showing its pages to Emacs meanwhile.  PATH is its Unix
socket, by default the default socket, where a server started with
--emacs-default-socket listens.

An answer about a page that is open has its "url" and "title", whether it is
"loading", the "dialog" that is open in it or null, the "status" or
"load_error" of its load, and how many "errors" its console has had, which
"request_console" shows.  Once a dialog has been open for 300 ms, "eval",
"click", "fill", "wait_for", "request_snapshot" and most screenshots are an
error; "dialog_closed" answers the dialog.

Messages ("view" may be left out for the view of the answer before):

  {"type":"request_views"}                    the open pages, each with the
                                              "opener" whose page opened it
  {"type":"create_view","url":URL}            open a page, hidden from the user;
                                              "width", "height" and "dpr" too
  {"type":"close_view","view":N}
  {"type":"load","url":URL}                   also "load_html" with "html",
                                              "reload" and "stop"
  {"type":"wait_for_load"}                    wait until the page has loaded:
                                              its HTTP "status", or an error
                                              when it could not be loaded or a
                                              dialog holds it up
  {"type":"request_snapshot"}                 the outline of the page: a line
                                              for each element with its role,
                                              its name, its "ref" and its
                                              state, and one for each text.
                                              "selector" or "ref" for one
                                              element with what is in it;
                                              "limit":N for another number of
                                              bytes than 16000, and "offset":N,
                                              the "next" of an answer, for
                                              what follows it
  {"type":"wait_for","selector":CSS}          wait until an element shows
  {"type":"click","selector":CSS}             answered when the page that the
                                              click leads to has loaded, or
                                              a dialog holds it up; an error
                                              when that page cannot be loaded.
                                              "opened" has the views of the
                                              pages that it opened in new tabs,
                                              "popup_blocked" why it could not
  {"type":"fill","selector":CSS,"text":TEXT}
  {"type":"press","key":KEY}                  press a key: one character, or a
                                              name such as "Return", "Tab",
                                              "Escape", "Backspace", "Left" or
                                              "F5".  With "selector" in that
                                              element, else where the focus is;
                                              "modifiers":N for 1 shift, 2
                                              control, 4 alt, 8 super, added
                                              up.  Answered as a click is
  {"type":"hover","selector":CSS}             move the pointer over an element
  {"type":"history","delta":N}                -1 goes back, 1 forward; answered
                                              when that page has loaded
  {"type":"set_viewport","width":W,"height":H}
                                              resize a page that Emacs does not
                                              show; also "dpr"
  {"type":"eval","source":JS}                 the value of a script; with "args"
                                              JS is a function they are passed to
  {"type":"request_source"}                   the page's HTML as it was received
  {"type":"request_console"}                  what the page logged, which
                                              errors its scripts ran into and
                                              what it asked for and did not
                                              get, the latest 100; "since":N
                                              for those after the "next" of an
                                              answer before, "limit":N for
                                              another number
  {"type":"request_selection"}                the selected text
  {"type":"screenshot","kind":KIND}           "visible", "full", or "element" with
                                              a "selector"; the PNG is saved as
                                              "path", an absolute one, or a file
                                              the server chooses
  {"type":"dialog_closed","id":N,"accepted":BOOL}
                                              answer the dialog that an answer
                                              shows; "text" for a prompt.
                                              Answered as a click is
  {"type":"request_browsing_history","limit":N}

In place of "selector" a message takes "ref" with the ref of a snapshot, as
"e12": it names that element for as long as it is in the page, also where no
selector reaches, as in a shadow root.  After the page has gone to another,
a ref is an error and a new snapshot gives those of the new page.

The messages that wait take a "timeout" in milliseconds, 30000 by default.

  ladybird-control.py '{"type":"create_view","url":"https://example.org"}' \\
      '{"type":"wait_for_load"}' '{"type":"eval","source":"document.title"}'
  ladybird-control.py '{"type":"request_snapshot","view":3}' \\
      '{"type":"click","ref":"e2"}' '{"type":"request_snapshot"}'
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ladybird_protocol as proto  # noqa: E402

WITHOUT_VIEW = {"request_views", "create_view", "request_browsing_history"}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                     usage=argparse.SUPPRESS)
    parser.add_argument("--socket", help=argparse.SUPPRESS)
    parser.add_argument("messages", nargs="*", help=argparse.SUPPRESS)
    args = parser.parse_args()
    try:
        connection = proto.ControlConnection(args.socket or proto.default_socket(), "ladybird-control.py")
    except OSError as error:
        sys.exit(f"ladybird-control.py: cannot connect to the server: {error}")
    view = None
    for text in args.messages or sys.stdin:
        if not text.strip():
            continue
        try:
            message = json.loads(text)
        except ValueError as error:
            sys.exit(f"ladybird-control.py: not JSON: {error}: {text.strip()}")
        if not isinstance(message, dict):
            sys.exit(f"ladybird-control.py: not an object: {text.strip()}")
        if message.get("type") not in WITHOUT_VIEW and view is not None:
            message.setdefault("view", view)
        try:
            answer = connection.ask(message)
        except (OSError, proto.Desync) as error:
            sys.exit(f"ladybird-control.py: {error}")
        del answer["request"]
        if answer["type"] == "snapshot" and (outline := answer.pop("text")):
            print(outline)
        print(json.dumps(answer, ensure_ascii=False), flush=True)
        if answer["type"] == "error":
            sys.exit(1)
        view = answer.get("view", view)


if __name__ == "__main__":
    main()
