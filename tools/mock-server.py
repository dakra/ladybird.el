#!/usr/bin/env python3
"""Mock of the zweipunkt server (plans/01-protocol.md).

Serves the wire protocol with synthetic frames: the gradient of
plans/05-tooling-and-integration.md section 2 with the seed counting the
animation ticks, shifted vertically by the wheel, with a white 24-pixel
square at every mouse press and the names of the pressed keys in a 5x7
font at the top left.

Usage: python3 -I tools/mock-server.py [OPTIONS]

  --stdio             serve stdin/stdout (default)
  --socket PATH       listen on a Unix socket; also --server-socket=PATH
  --server-default-socket
                      listen on the default socket of plans/01-protocol.md
                      section 1, making its directory outside
                      XDG_RUNTIME_DIR with mode 0700 but checking nothing
  --server-background  with a socket: run the server in a session of its own
                      with its standard streams on /dev/null and exit once it
                      listens, printing "zweipunkt logs to FILE" with --log; or
                      exit 1 with the reason on stderr, also when a server
                      accepts connections on the socket already
  --server-log FILE, --profile-path PATH
                      ignored, so that the mock takes zweipunkt's command line
  --tcp HOST:PORT     listen on a TCP port
  --views N           views that exist before the first client (default 0)
  --fps F             animation ticks per second (default 10; 0 = none)
  --log FILE          JSON lines: every received control message, plus
                      {"type":"_frame_sent",...}, {"type":"_connected"} when
                      a connection becomes the client and
                      {"type":"_disconnected"} when the client goes
  --server-control-cookies
                      list "control_cookies" in the welcome's features and
                      let control connections read and set cookies, which
                      only they set: a mock page has none of its own
  --no-pong           never answer a ping
  --exit-after S      exit after S seconds
  --exit-code N       exit status of --exit-after (default 0)
  --reject            answer every hello with a reject
  --zstd              use zstd when the client offers it
  --shm               use shared memory when the client offers it
  --platform NAME     platform named in the welcome: macos, linux or unknown
                      (default: this machine's)
  --hostname NAME     host name in the welcome (default: this machine's)
  --max-views N       hold at most N views (default 16), the welcome's
                      max_views; a create_view beyond them gets an error
  --no-max-views      leave max_views out of the welcome and hold one view
  --band-rows N       send a stream frame taller than N rows in bands of N
                      rows, one after the other's acknowledgement; while one
                      view's frame is in bands the others wait
  --band-pause S      wait S seconds before each band after the first
  --max-area PIXELS   refuse a create_view or set_viewport that would make
                      the views cover more pixels with an error
  --no-hints          leave "hints" out of the welcome's features and answer
                      hints with an error
  --no-eval           leave "eval" out of the welcome's features and ignore
                      eval and complete, as a server that does not know them
                      does
  --no-elements       leave "elements" and "click_load" out of the welcome's
                      features and ignore click, fill and wait_for; also
                      leave out "snapshot", "control_input",
                      "elements_in_frames", "fill_keys", "covered_by" and
                      "control_pointer" and ignore request_snapshot, press,
                      hover, drag, wheel and the request of a history
  --no-private        leave "private_views" out of the welcome's features
  --no-pointer        leave "control_pointer" out of the welcome's features,
                      answer drag and wheel with an error and ignore the
                      fields that a click and a hover have with it
  --no-downloads      leave "downloads" and the downloads out of the
                      welcome and refuse downloads with an error
  --no-history        leave "history" and "history_removal" out of the
                      welcome's features and ignore their messages
  --no-source         leave "source" out of the welcome's features and
                      ignore request_source
  --no-own-views      leave "control_own_views" out of the welcome's features
                      and the owner out of the views, and give every control
                      connection all views
  --no-shut-down      leave "shut_down" out of the welcome's features and
                      answer a shut_down with an error
  --no-control        leave "control", "load_result", "answer_state",
                      "console_messages", "console_load_errors",
                      "control_popups", "control_input",
                      "control_own_views", "shut_down",
                      "control_pickers", "control_downloads" and
                      "network_requests" out of the welcome's features,
                      reject control connections and ignore
                      request_console, request_network, press, hover and
                      the request of a history
  --selftest          run an in-process client against the server

A connection becomes the client with a valid hello (protocol section
8).  A connection that closes before its hello leaves the client alone,
as does one whose first message is no valid hello or whose framing is
broken, which gets a reject.  A client that is replaced gets the rest
of the record being written to it, "replaced" and the end of the
stream; a client whose framing is broken gets the same with a reject.
What such a connection still sends is dropped until it closes, for at
most 3 seconds.
A connection to the socket that says control_hello is a control
connection (protocol section 6.7), beside the client; its messages are
logged as {"type":"_control","message"}.  The mock has no dialog to show
or close there, and its wait_for_load knows no timeout.  mock://unreachable
cannot be loaded: wait_for_load is an error for it, and request_views has
its load_error.  Every other page has the status 200.  An answer about a
view that is open has the view's url, title, loading, a dialog that is
null, the status or load_error, and errors.  A page is loaded at once, so
the answer to a create_view has it loaded.  A private view (protocol
section 3) records no history, but has the cookie and the downloads of
the other views, which the server keeps apart.
The console messages of a view (protocol section 6.8) are those that
mock://console, mock://console-error and mock://console-load-error, a
page with a resource that is not there, made in it, which stay as long
as the view; none is dropped.
The network requests of a view (protocol section 6.10) are those of
mock://network, a page that asks for mock://data.json and gets it and
sends mock://save something that gets no answer, and the one of
mock://console-load-error; none is dropped.  A view with an owner has the
one for the document of mock://document too.
At most 8 connections wait for their hello; a ninth closes the oldest.
A second hello of the client is answered with an error.

Loading a mock:// URL makes the server emit a request or event:
mock://alert, confirm, prompt, beforeunload, select, file, files, color,
date, permission, permission-cancel, external, context, popup, crash,
hover, favicon, console, console-error, console-load-error, network,
document,
clipboard, background, error, close.
mock://close-later closes its view half a second after it loads.
mock://login asks for a user name and a password (protocol section 7), once
for all views, and takes ada and mock.  The page that a client without
"authentication" in its hello gets, and one that does not answer the
question, is titled "Mock: denied" in place of "Mock: logged in".

mock://popup opens a view at mock://popped, as a page that opens a
window does (protocol section 3.1): when the client's hello had "popups":
true and there is room (--max-views, --max-area), with view_created
naming the opener, the opener's size, a state and a frame; otherwise with
popup_blocked.  The window of a view that no client is shown is a hidden
view when there is room, which view_added tells a client of.
mock://popup-close opens one at mock://close-later, and mock://popups-N
opens N in a row, as N clicks would.

mock://cancel-NAME emits the request of mock://NAME and withdraws it
half a second later with request_cancelled; mock://disconnect drops the
client and keeps the views.

The views share a cookie: loading mock://cookie/set/VALUE sets it, and a
page at mock://cookie has the title "Mock: cookie=VALUE".  A hidden view
sends no frames and sends a full one when it is shown again.  Hiding or
closing a view whose frame is in bands drops the bands not sent
(logged as {"type":"_bands_dropped","view","bands","why"}).  One
shm_failed turns every view to stream frames, each sending a whole
frame next.  The server keeps running with no view.

Hints (protocol section 6.1): a page has 12 items, kinds link, button,
input and other in turn, with the texts "Link 1", "Button 2", "Field 3",
"Other 4", "Link 5"...; a link's URL is https://mock.invalid/link/N.  The labels are
drawn into the frames at the items' rectangles.  mock://hints-N has N
items (mock://hints-0 none), mock://hints-truncated 1000 items and
truncated true.  The first hints_narrow of a session makes
mock://hints-expire end it with hints_cancelled, mock://hints-confirm
open a confirm dialog and mock://hints-alert open an alert and end the
session 0.3 seconds later.  While a page has a dialog open, a hints_end
activates nothing and is answered with an error.  mock://hints-timeout
answers hints with hints_cancelled 3 seconds later instead of
hints_list.  Loading another page or the page closing its view ends a
session with hints_cancelled; a close_view ends it without one.  An
error that answers a hints message carries its id.  An activated item
is logged as {"type":"_hint_activated","view","id","index","kind",
"label"}, and an activated link loads its URL.

Eval (protocol section 6.2) runs no JavaScript.  The value of
"document.title" is the view's title and that of "location.href" its URL,
a source that is JSON has that value, and with args the value is the args.
"mock.throw" is an error, "mock.hang" is answered by the timeout,
"mock.disconnect" drops the client instead of an answer, and any other
source is a syntax error.  A load, a crash and the view closing end the
evals of the view that have no answer yet, each with an error.

Elements (protocol section 6.3): a selector that is empty or begins with
"[" is none.  "mock.missing" matches nothing and "mock.later" nothing for
0.3 seconds; "mock.checkbox" is no field to fill.  A click on "mock.link"
loads mock://next, and its done comes when that has loaded, whatever its
timeout.  A click on "mock.window" opens a window as mock://popup does,
and its done has "opened" or "popup_blocked" (protocol section 6.7).  Any
other selector finds an element at once.  A press needs a "key": one
character, or one of the names Return, Tab, Backspace, Escape, Delete,
Space, Left, Right, Up, Down, Home, End, PageUp, PageDown and F1 to F12;
it and a hover change nothing.  A history with a "request" is answered:
with an error when the view cannot go that way.

Snapshots (protocol section 6.9): every page has the outline that the
protocol shows, whose refs go on from those that the view gave before.  A
"ref" of it names an element at once, and its outline is its line with
those below it; after a load the refs name nothing.  With a "selector" the
outline is the whole one, once the selector finds an element.

A load, which takes 0.2 seconds, and a view being created send
load_finished after the state, unless the load was stopped.

Downloads (protocol section 6.4): loading mock://download/NAME downloads
NAME, 192 KiB that come in 3 steps of 0.1 seconds and can be paused;
mock://download-slow/NAME takes 50 steps of 0.2 seconds, and
mock://download-fail/NAME fails after one step with the error "mock
failure".  A download goes to the directory the hello names, where the
mock writes "mock download NAME" once it is completed; without one it is
reported in /mock/Downloads, where nothing is written, and a directory
that is not there is an error.  A name that is taken there, by a file or
by a download that is not over, gets a number.  The answers to a control
connection tell of the downloads of a view.  A download begins with its
load, so no message waits for one.

Browsing history (protocol section 6.5): a page that finishes loading,
other than about:blank, is recorded under its URL without the fragment,
with its title, and request_browsing_history lists the pages recorded,
the one recorded last first.  remove_browsing_history removes one.

Sound (protocol section 6): a page with the word sound in its URL plays
sound.
"""

import argparse
import base64
import functools
import heapq
import json
import math
import os
import re
import selectors
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ladybird_protocol as lp  # noqa: E402

SQUARE = 24
TEXT_SCALE = 2
TEXT_MARGIN = 8
TEXT_HEIGHT = 2 * TEXT_MARGIN + 7 * TEXT_SCALE
RAW_THRESHOLD = 16 * 1024
MAX_PENDING = 8
DOWNLOAD_KINDS = ("download", "download-slow", "download-fail")
DRAIN_TIMEOUT = 3
WHITE = b"\xff\xff\xff\xff"
BLACK = b"\x00\x00\x00\xff"

# 5x7 glyphs, one two-digit hex number per row, most significant bit left.
FONT = {
    "A": "0E11111F111111", "B": "1E11111E11111E", "C": "0E11101010110E",
    "D": "1E11111111111E", "E": "1F10101E10101F", "F": "1F10101E101010",
    "G": "0E11101711110F", "H": "1111111F111111", "I": "0E04040404040E",
    "J": "0702020202120C", "K": "11121418141211", "L": "1010101010101F",
    "M": "111B1515111111", "N": "11191513111111", "O": "0E11111111110E",
    "P": "1E11111E101010", "Q": "0E11111115120D", "R": "1E11111E141211",
    "S": "0F10100E01011E", "T": "1F040404040404", "U": "1111111111110E",
    "V": "11111111110A04", "W": "1111111515150A", "X": "11110A040A1111",
    "Y": "1111110A040404", "Z": "1F01020408101F",
    "0": "0E11131519110E", "1": "040C040404040E", "2": "0E11010204081F",
    "3": "1F02040201110E", "4": "02060A121F0202", "5": "1F101E0101110E",
    "6": "0608101E11110E", "7": "1F010204080808", "8": "0E11110E11110E",
    "9": "0E11110F01020C", " ": "00000000000000", "-": "0000001F000000",
    ".": "00000000000C0C", ":": "000C0C000C0C00", "/": "01010204081010",
}
BOX = "1F11111111111F"


def glyph_rows(char):
    code = FONT.get(char.upper(), BOX)
    return [int(code[i:i + 2], 16) for i in range(0, 14, 2)]


HINT_KINDS = ("link", "button", "input", "other")
HINT_TEXTS = {"link": "Link", "button": "Button", "input": "Field",
              "other": "Other"}
HINT_COLUMNS = 4


def hint_alphabet_ok(alphabet):
    """Whether ALPHABET is 2 to 36 distinct characters of a-z and 0-9."""
    return (isinstance(alphabet, str) and 2 <= len(alphabet) <= 36
            and len(set(alphabet)) == len(alphabet)
            and all(c in "abcdefghijklmnopqrstuvwxyz0123456789" for c in alphabet))


def hint_items(url, alphabet):
    """Return the hint items of the page at URL and whether they were cut."""
    name = url[len("mock://hints-"):] if url.startswith("mock://hints-") else ""
    count, truncated = 12, False
    if name == "truncated":
        count, truncated = 1000, True
    elif name.isdigit():
        count = int(name)
    items = []
    for index, label in enumerate(lp.hint_labels(count, alphabet)):
        kind = HINT_KINDS[index % len(HINT_KINDS)]
        items.append({
            "index": index, "label": label, "kind": kind,
            "text": f"{HINT_TEXTS[kind]} {index + 1}",
            "url": f"https://mock.invalid/link/{index + 1}" if kind == "link" else None,
            "x": 2 + (index % HINT_COLUMNS) * 96,
            "y": 2 + (index // HINT_COLUMNS) * 24,
            "width": 80, "height": 18})
    return items, truncated


class Gradient:
    """Rows of the synthetic frame of one size."""

    def __init__(self, fw, fh):
        self.fw, self.fh = fw, fh
        self.reds = bytes(x * 255 // max(fw - 1, 1) for x in range(fw))
        self.alpha = b"\xff" * fw
        low = bytes(x & 0xFF for x in range(fw))
        self.xor = [low.translate(bytes(i ^ y for i in range(256)))
                    for y in range(256)]
        self.seed = None
        self.add = None

    def row(self, y, seed):
        if seed != self.seed:
            self.seed = seed
            self.add = bytes((i + seed * 37) & 0xFF for i in range(256))
        row = bytearray(self.fw * 4)
        row[0::4] = self.xor[y & 0xFF].translate(self.add)
        row[1::4] = bytes([y * 255 // max(self.fh - 1, 1)]) * self.fw
        row[2::4] = self.reds
        row[3::4] = self.alpha
        return row


class View:
    def __init__(self, view_id, url, width, height, dpr):
        self.id = view_id
        self.url = url
        self.title = "Mock: " + url
        self.loading = False
        self.can_go_back = False
        self.can_go_forward = False
        self.zoom = 1.0
        self.dpr = dpr
        self.visible = True
        self.observed = False  # the client shows the view of a program and leaves the page to it
        self.opener = None  # the view whose page opened this one
        # The name of the control connection that made the view or its opener, None for the client.
        self.owner = None
        self.private = False
        self.media_features = dict.fromkeys(MEDIA_FEATURES)
        # The messages of what the page asks beside a dialog, and the ids of those that the client was sent.
        self.pickers = []
        # The id of the question for a user name and a password that is open, or None.
        self.login = None
        self.muted = False
        self.asked = set()
        self.seq = 0
        self.in_flight = None
        self.seed = 0
        self.scroll = 0
        self.squares = []
        self.text = ""
        self.find_query = ""
        self.find_index = 0
        self.find_total = 0
        self.shm = None
        self.old_shm = None
        self.shm_announced = False
        self.unannounced = None  # the damage of its pictures since the last frame record
        self.hints = None  # {"id", "items", "prefix"} of the hint session
        self.dialog = None  # the id of the dialog that is open
        # The requests of the evals that have no answer yet, each under an object of its own.
        self.evals = {}
        self.waits = {}  # those of the clicks, fills and wait_fors
        self.refs = None  # the refs of the page's outline, once a snapshot gave them
        self.next_ref = 1
        self.loads = 0
        self.console = []  # the messages, as console_messages has them
        self.network = []  # the requests, as network_requests has them with an id; "kept" is for an owner
        self.bands = []  # (x, y, w, h, flags) of the frame's bands not sent
        self.resize(width, height, dpr)

    def resize(self, width, height, dpr):
        self.width = max(1, min(int(width), lp.MAX_FRAME_DIMENSION))
        self.height = max(1, min(int(height), lp.MAX_FRAME_DIMENSION))
        self.dpr = float(dpr)
        self.gradient = Gradient(self.width, self.height)
        self.framebuffer = bytearray(self.width * self.height * 4)
        self.dirty = True
        self.damage_all()

    def damage_all(self):
        self.damage = (0, 0, self.width, self.height)

    def add_damage(self, x, y, w, h):
        x0, y0 = max(0, x), max(0, y)
        x1, y1 = min(self.width, x + w), min(self.height, y + h)
        if x1 <= x0 or y1 <= y0:
            return
        if self.damage:
            dx, dy, dw, dh = self.damage
            x0, y0 = min(x0, dx), min(y0, dy)
            x1, y1 = max(x1, dx + dw), max(y1, dy + dh)
        self.damage = (x0, y0, x1 - x0, y1 - y0)

    def fill(self, x, y, w, h, pixel):
        x0, y0 = max(0, x), max(0, y)
        x1, y1 = min(self.width, x + w), min(self.height, y + h)
        if x1 <= x0 or y1 <= y0:
            return
        row = pixel * (x1 - x0)
        for line in range(y0, y1):
            start = (line * self.width + x0) * 4
            self.framebuffer[start:start + len(row)] = row

    def text_rect(self):
        return (0, 0, self.width, min(self.height, TEXT_HEIGHT))

    def render(self):
        stride = self.width * 4
        for y in range(self.height):
            source = (y + self.scroll) % self.height
            self.framebuffer[y * stride:(y + 1) * stride] = \
                self.gradient.row(source, self.seed)
        for x, y in self.squares:
            self.fill(x - SQUARE // 2, y - SQUARE // 2, SQUARE, SQUARE, WHITE)
        if self.text:
            cell = 6 * TEXT_SCALE
            columns = max(1, (self.width - 2 * TEXT_MARGIN) // cell)
            self.draw_text(TEXT_MARGIN, TEXT_MARGIN, self.text[-columns:])
        if self.hints:
            prefix = self.hints["prefix"]
            for item in self.hints["items"]:
                x, y = int(item["x"] * self.dpr), int(item["y"] * self.dpr)
                if (item["label"].startswith(prefix)
                        and x < self.width and y < self.height):
                    self.draw_text(x + 2, y + 2, item["label"])
        self.dirty = False

    def draw_text(self, x, y, text):
        """Draw TEXT in black on white with its top left glyph at X, Y."""
        cell = 6 * TEXT_SCALE
        self.fill(x - 2, y - 2, len(text) * cell + 4, 7 * TEXT_SCALE + 4, WHITE)
        for column, char in enumerate(text):
            for line, bits in enumerate(glyph_rows(char)):
                for bit in range(5):
                    if bits & (0x10 >> bit):
                        self.fill(x + column * cell + bit * TEXT_SCALE,
                                  y + line * TEXT_SCALE,
                                  TEXT_SCALE, TEXT_SCALE, BLACK)

    def rect_bytes(self, x, y, w, h):
        if (x, y, w, h) == (0, 0, self.width, self.height):
            return bytes(self.framebuffer)
        stride = self.width * 4
        return b"".join(self.framebuffer[(y + row) * stride + x * 4:
                                         (y + row) * stride + (x + w) * 4]
                        for row in range(h))

    def state(self):
        return {"type": "state", "view": self.id, "url": self.url,
                "title": self.title, "loading": self.loading,
                "can_go_back": self.can_go_back,
                "can_go_forward": self.can_go_forward, "zoom": self.zoom,
                **({"covered": True} if self.login else {}),
                **({"audible": True} if "sound" in self.url else {}),
                **({"muted": True} if self.muted else {})}

    def describe(self):
        return {"view": self.id, "url": self.url, "title": self.title,
                "loading": self.loading, "can_go_back": self.can_go_back,
                "can_go_forward": self.can_go_forward, "zoom": self.zoom,
                "width": self.width, "height": self.height, "dpr": self.dpr, **self.privacy()}

    def privacy(self):
        """Return the private field of the messages that describe the view, which leave it out for one that is not."""
        return {"private": True} if self.private else {}


class Client:
    def __init__(self, read_fd, write_fd, sock=None):
        self.read_fd = read_fd
        self.write_fd = write_fd
        self.sock = sock
        self.reader = lp.RecordReader()
        self.out = bytearray()
        # Bytes of the record at the head of out that are still to be written.
        self.record_left = 0
        self.ready = False
        self.encoding = "raw"
        self.shm = False
        self.shm_ring = False
        self.audio = False
        self.viewport = (800, 600, 1.0)
        self.popups = False
        self.authentication = False
        self.writing = False
        # What the first control_hello of a control connection said: its name, and whether it has the views of that
        # name only.
        self.name = ""
        self.own_views = False


class ControlRequest:
    """The request of a message that the control connection CLIENT sent.

    It stands in for the request while the server handles the message, so
    that `tell' finds where the answer goes."""

    def __init__(self, client, request):
        self.client = client
        self.request = request


# The outline of every page, which protocol section 6.9 shows.
OUTLINE = """banner ref=e1
  link "Home" ref=e2 url="/"
main ref=e3
  heading "Sign in" ref=e4 level=1
  form ref=e5
    text "Name"
    textbox "Name" ref=e6 editable required
    textbox "Email" ref=e7 value="ada@example.org" editable
    checkbox "Remember me" ref=e8 checked
    combobox "Colour" ref=e9
      option "Red" ref=e10
      option "Green" ref=e11 selected
    button "Send" ref=e12
  paragraph ref=e13
    text "No account?"
    link "Register" ref=e14 url="https://accounts.example.org/new\""""


def whole_number(value, least=0):
    """Whether VALUE is a count as the server takes one: a whole number, however it is written, below 2**64."""
    return (type(value) is int or type(value) is float and value.is_integer()) and least <= value < 2 ** 64


def number(value):
    """Whether VALUE is a number of JSON."""
    return type(value) in (int, float)


def pointer_error(m):
    """Return what is wrong with what M says of the pointer (protocol section 6.3), or None."""
    kind, to = m["type"], m.get("to")
    if kind == "drag":
        if not isinstance(to, dict) or ("selector" in to) == ("ref" in to):
            return "drag needs a to, which is an object with a selector or a ref"
        if "ref" in to and not is_ref(to["ref"]):
            return "a ref is e and a number, as a snapshot gives it"
        if "selector" in to and not isinstance(to["selector"], str):
            return "the selector is not a string"
    for place in [m] + ([to] if kind == "drag" else []):
        if ("x" in place or "y" in place) and not (whole_number(place.get("x")) and whole_number(place.get("y"))):
            return "a place in an element needs an x and a y, which are whole numbers from 0 on"
    if kind == "click" and m.get("button", "left") not in ("left", "middle", "right"):
        return "the button of a click is left, middle or right"
    if kind == "click" and not (whole_number(m.get("clicks", 1), 1) and m.get("clicks", 1) <= 3):
        return "the clicks of a click are 1, 2 or 3"
    if kind == "wheel":
        deltas = [m[key] for key in ("dx", "dy") if key in m]
        if not all(number(delta) and abs(delta) <= MAXIMUM_WHEEL_DELTA for delta in deltas):
            return "the dx and dy of a wheel are numbers of at most 1000000"
        if not any(deltas):
            return "wheel needs a dx or a dy that is not 0"
    if kind != "hover" and not (whole_number(m.get("modifiers", 0)) and m.get("modifiers", 0) <= 31):
        return "the modifiers are a sum of 1, 2, 4, 8 and 16"
    return None


def is_ref(ref):
    return isinstance(ref, str) and re.fullmatch("e[0-9]+", ref) is not None and int(ref[1:]) < 2 ** 64


def outline_part(text, offset, limit):
    """Return TEXT, the part of it that a snapshot with OFFSET and LIMIT has, and where the rest begins.

    TEXT is the UTF-8 of an outline.  The part has at most LIMIT bytes and ends with a whole line, or between two
    characters when one line alone is longer; nothing follows the last part.
    """
    def in_a_character(at):
        return at < len(text) and text[at] & 0xC0 == 0x80
    begin = min(offset, len(text))
    while in_a_character(begin):
        begin += 1
    if len(text) - begin <= limit:
        return text, text[begin:], None
    end = text.rfind(b"\n", begin, begin + limit + 1)
    if end >= 0:
        return text, text[begin:end], end + 1
    end = begin + limit
    while end > begin and in_a_character(end):
        end -= 1
    if end == begin:
        end += 1
        while in_a_character(end):
            end += 1
    return text, text[begin:end], end


# What a control connection may send: what has an answer of its own, and what
# is answered with done.
CONTROL_REQUESTS = {"request_views", "request_downloads", "create_view", "eval", "click", "fill", "press", "hover",
                    "drag", "wheel", "wait_for", "wait_for_load", "history", "set_viewport",
                    "set_media_features", "request_cookies", "set_cookies", "screenshot",
                    "request_source", "request_selection", "request_console", "request_network",
                    "request_snapshot",
                    "request_browsing_history", "shut_down", "select_closed", "file_picker_closed",
                    "color_picker_closed", "date_picker_closed", "permission_closed", "external_url_closed"}
MAXIMUM_WHEEL_DELTA = 1000000
# The media features that a view with an owner can be given, and the values of each.
MEDIA_FEATURES = {"color_scheme": ("light", "dark"), "contrast": ("more", "less", "no-preference"),
                  "reduced_motion": ("reduce", "no-preference")}
# The keys that a press can name, beside any one character.
KEY_NAMES = {"Return", "Tab", "Backspace", "Escape", "Delete", "Space", "Left", "Right", "Up", "Down",
             "Home", "End", "PageUp", "PageDown", *(f"F{n}" for n in range(1, 13))}
CONTROL_COMMANDS = {"close_view", "dialog_closed", "load", "load_html", "reload", "stop"}


class Server:
    def __init__(self, args):
        self.args = args
        self.selector = selectors.DefaultSelector()
        self.views = {}
        # Whether pages are forced dark, and what holds for the sites with a setting of their own.
        self.force_dark = False
        self.force_dark_per_host = {}
        self.content_blocking = False
        self.sites_without_content_blocking = set()
        self.logged_in = False
        # The cookies of the server and, under True, those of its private session.
        self.cookies = {False: {}, True: {}}
        self.next_view = 1
        self.cookie = ""
        self.next_id = 1
        self.downloads = {}
        self.next_download = 1
        # The browsing history, (URL, title) pairs, the one recorded last first.
        self.history = []
        self.download_directory = None
        self.shm_generation = 0
        self.client = None
        self.controls = []
        # The ControlRequest of the command being handled until it is answered.
        self.command = None
        self.pending = []
        self.retiring = []
        self.listener = None
        self.timers = []
        self.timer_serial = 0
        self.running = True
        self.exit_code = 0
        self.log_file = open(args.log, "a", buffering=1) if args.log else None
        for index in range(args.views):
            self.add_view(f"mock://view/{index + 1}", 800, 600, 1.0)

    # Event loop

    def log(self, obj):
        if self.log_file:
            self.log_file.write(json.dumps(obj, ensure_ascii=False) + "\n")

    def after(self, delay, function):
        self.timer_serial += 1
        heapq.heappush(self.timers, (time.monotonic() + delay, self.timer_serial,
                                     function))

    def listen(self, sock):
        self.listener = sock
        sock.setblocking(False)
        self.selector.register(sock, selectors.EVENT_READ, "listener")

    def connect(self, client):
        """Take the connection CLIENT, which becomes the client with its hello."""
        os.set_blocking(client.read_fd, False)
        os.set_blocking(client.write_fd, False)
        self.selector.register(client.read_fd, selectors.EVENT_READ, client)
        if len(self.pending) >= MAX_PENDING:
            self.close(self.pending.pop(0))
        self.pending.append(client)

    def attach(self, client):
        """Make the pending connection CLIENT the client, replacing the one before."""
        self.pending.remove(client)
        self.drop_client({"type": "replaced"})
        self.client = client
        self.log({"type": "_connected"})

    def close(self, client):
        self.unregister(client)
        if client.sock:
            client.sock.close()

    def close_pending(self, client):
        self.pending.remove(client)
        self.close(client)
        self.check_stop()

    def reject(self, client, reason):
        self.pending.remove(client)
        self.retire(client, {"type": "reject", "reason": reason})

    def retire(self, client, message):
        """Send CLIENT the rest of the record being written and MESSAGE, then close.

        What it sends meanwhile is dropped; it is closed when it closes
        or after DRAIN_TIMEOUT seconds."""
        del client.out[client.record_left:]
        client.out += lp.encode_control(message)
        self.retiring.append(client)
        self.after(DRAIN_TIMEOUT, lambda: self.discard(client))
        self.flush(client)

    def discard(self, client):
        if client in self.retiring:
            self.retiring.remove(client)
            self.close(client)
            self.check_stop()

    def finish_writing(self, client):
        """End the stream of the retiring CLIENT, whose queue is written."""
        if not client.sock:
            self.discard(client)
            return
        try:
            client.sock.shutdown(socket.SHUT_WR)
        except OSError:
            self.discard(client)

    def check_stop(self):
        """Without a listener the server ends with its last connection."""
        if not (self.listener or self.client or self.pending or self.retiring):
            self.running = False

    def hello_refusal(self, m):
        """Return why the first message M of a connection is refused, or None."""
        if m.get("type") != "hello" and (
                m.get("type") != "control_hello" or not self.listener or self.args.no_control):
            return "the first message must be hello"
        if self.args.reject:
            return "rejected by --reject"
        if m.get("protocol") != lp.PROTOCOL_VERSION:
            return "unsupported protocol version"
        return None

    def unregister(self, client):
        for fd in {client.read_fd, client.write_fd}:
            try:
                self.selector.unregister(fd)
            except (KeyError, ValueError):
                pass

    def drop_client(self, message=None):
        """Drop the client; with MESSAGE, retire its connection with it."""
        client, self.client = self.client, None
        if not client:
            return
        if message:
            self.retire(client, message)
        else:
            self.close(client)
        for view in self.views.values():
            view.in_flight = None
            view.shm_announced = False
            # The next client has a ring of its own.
            if view.shm and view.shm.ring:
                self.release(view.old_shm)
                view.old_shm, view.shm = view.shm, None
            # A client that goes away ends its hint sessions.
            if view.hints:
                view.hints = None
                view.dirty = True
                view.damage_all()
            if view.login and view.owner is not None:
                self.decline_login(view)
        # The next client gets no answer to what this one asked.
        self.drop_requests()
        self.log({"type": "_disconnected"})

    def hang_up(self, message=None):
        """Drop the client; without a listener that ends the server."""
        self.drop_client(message)
        self.check_stop()

    def run(self):
        if self.args.exit_after is not None:
            self.after(self.args.exit_after, self.exit_now)
        if self.args.fps > 0:
            self.after(1 / self.args.fps, self.tick)
        try:
            while self.running:
                timeout = None
                if self.timers:
                    timeout = max(0, self.timers[0][0] - time.monotonic())
                for key, events in self.selector.select(timeout):
                    client = key.data
                    if client == "listener":
                        self.accept()
                    elif not self.connected(client):
                        continue
                    elif events & selectors.EVENT_WRITE:
                        self.flush(client)
                    elif events & selectors.EVENT_READ:
                        self.read(client)
                while self.timers and self.timers[0][0] <= time.monotonic():
                    heapq.heappop(self.timers)[2]()
        finally:
            self.cleanup()
        return self.exit_code

    def exit_now(self):
        self.exit_code = self.args.exit_code
        self.running = False

    def cleanup(self):
        for view in self.views.values():
            for segment in (view.shm, view.old_shm):
                self.release(segment)
        if self.listener:
            self.listener.close()
            if self.args.socket:
                try:
                    os.unlink(self.args.socket)
                except OSError:
                    pass
        if self.log_file:
            self.log_file.close()

    def accept(self):
        sock, _ = self.listener.accept()
        self.connect(Client(sock.fileno(), sock.fileno(), sock))

    def connected(self, client):
        return (client is self.client or client in self.pending
                or client in self.controls or client in self.retiring)

    # Control connections

    def drop_control(self, client):
        """Forget the control connection CLIENT and what it waits for."""
        self.controls.remove(client)
        self.drop_requests(client)

    def drop_requests(self, control=None):
        """Forget what the connection CONTROL waits for, without one what the client does."""
        for view in self.views.values():
            for requests in (view.evals, view.waits):
                for key, request in list(requests.items()):
                    if getattr(request, "client", None) is control:
                        del requests[key]

    def welcome(self):
        """Return what a welcome to the client and a control connection share."""
        names = [name for name, left_out in (("hints", self.args.no_hints),
                                             ("eval", self.args.no_eval),
                                             ("elements", self.args.no_elements),
                                             ("downloads", self.args.no_downloads),
                                             ("history", self.args.no_history),
                                             ("source", self.args.no_source),
                                             ("control", self.args.no_control or not self.listener),
                                             ("click_load", self.args.no_elements),
                                             ("load_result", self.args.no_control),
                                             ("answer_state", self.args.no_control),
                                             ("console_messages", self.args.no_control),
                                             ("console_load_errors", self.args.no_control),
                                             ("snapshot", self.args.no_elements),
                                             ("control_popups", self.args.no_control),
                                             ("control_input", self.args.no_control or self.args.no_elements),
                                             ("control_own_views", self.args.no_control or self.args.no_own_views),
                                             ("shut_down", self.args.no_control or self.args.no_shut_down),
                                             ("control_pickers", self.args.no_control),
                                             ("control_downloads", self.args.no_control or self.args.no_downloads),
                                             ("elements_in_frames", self.args.no_elements),
                                             ("network_requests", self.args.no_control),
                                             ("fill_keys", self.args.no_elements),
                                             ("covered_by", self.args.no_elements),
                                             ("private_views", self.args.no_private),
                                             ("control_pointer", self.args.no_elements or self.args.no_pointer),
                                             ("network_documents", self.args.no_control),
                                             ("control_media_features", self.args.no_control),
                                             ("control_cookies", self.args.no_control
                                              or not self.args.server_control_cookies),
                                             ("color_scheme", False),
                                             ("force_dark", False),
                                             ("content_blocking", False),
                                             ("authentication", False),
                                             ("shm_ring", not self.args.shm),
                                             ("audio", False),
                                             ("history_removal", self.args.no_history),
                                             ("mute", False),
                                             ("observe", self.args.no_control or self.args.no_own_views))
                 if not left_out]
        features = {"features": names} if names else {}
        if not self.args.no_max_views:
            features["max_views"] = self.args.max_views
        return {"type": "welcome", "protocol": lp.PROTOCOL_VERSION,
                "server": f"ladybird mock server ({os.getpid()})",
                "log": self.args.log,
                "host": {"hostname": self.args.hostname or socket.gethostname(),
                         "platform": self.args.platform},
                **features}

    def on_control_message(self, client, m):
        """Handle the message M of the control connection CLIENT."""
        self.log({"type": "_control", "message": m})
        kind = m.get("type")
        if kind == "control_hello":
            self.send(client, self.welcome())
            return
        if m.get("request") is None:
            self.send(client, {"type": "error", "message":
                               "a message of a control connection needs a request"})
            return
        request = ControlRequest(client, m["request"])
        m = {**m, "request": request}
        if kind in CONTROL_COMMANDS:
            self.command = request
            getattr(self, "on_" + kind)(client, m)
            if self.command:
                self.tell({"type": "done", "view": m.get("view"), "request": request})
        elif (kind in CONTROL_REQUESTS and not (kind == "shut_down" and self.args.no_shut_down)
              and not (kind in ("drag", "wheel") and self.args.no_pointer)):
            getattr(self, "on_" + kind)(client, m)
        else:
            self.tell({"type": "error", "request": request,
                       "message": f"not a message for a control connection: {kind}"})

    def on_shut_down(self, client, m):
        if client.own_views:
            self.tell({"type": "error", "request": m["request"],
                       "message": "shut_down is not for a connection that has its own views only"})
            return
        self.tell({"type": "done", "request": m["request"]})
        self.running = False

    def on_dialog_closed(self, _client, m):
        if self.command and self.view_of(m):
            self.tell({"type": "error", "view": m["view"],
                       "message": "the page has no dialog with this id"})
        elif not self.command and (view := self.views.get(m.get("view"))) and view.dialog == m.get("id"):
            view.dialog = None

    def on_picker_closed(self, _client, m):
        """Take the answer M to what a page asks beside a dialog.
        A control connection is answered, and its answer withdraws the request from the client."""
        request = m.get("request")
        from_control = isinstance(request, ControlRequest)
        view = self.view_of(m) if from_control else self.views.get(m.get("view"))
        if not view:
            return
        kind = m["type"][:-len("_closed")]
        asked = next((picker for picker in view.pickers
                      if (picker["type"], picker["id"]) == (kind, m.get("id"))), None)
        if asked:
            view.pickers.remove(asked)
        if not from_control:
            return
        if not asked:
            self.tell({"type": "error", "view": view.id, "request": request,
                       "message": f"the page has no {kind} with this id"})
            return
        self.tell({"type": "request_cancelled", "view": view.id, "id": asked["id"]})
        self.tell({"type": "done", "view": view.id, "request": request})

    on_select_closed = on_file_picker_closed = on_color_picker_closed = on_picker_closed
    on_date_picker_closed = on_permission_closed = on_external_url_closed = on_picker_closed

    def owner_of(self, view):
        """Return the owner of VIEW as the messages have it that leave it out for a view without one."""
        return {} if self.args.no_own_views or view.owner is None else {"owner": view.owner}

    def on_request_views(self, _client, m):
        if self.args.no_control:
            return
        if m.get("request") is None:
            self.tell({"type": "error", "message": "request_views needs a request"})
            return
        self.tell({"type": "views", "request": m["request"],
                   "views": [{**view.describe(), "visible": bool(self.client and view.visible),
                              "opener": view.opener, **({} if self.args.no_own_views else {"owner": view.owner}),
                              **self.state_for_control(view)}
                             for view in self.views.values() if self.reaches(m["request"], view)]})

    LOAD_ERROR = "Load failed: the mock cannot reach it"

    def load_result(self, view):
        if view.url == "mock://unreachable":
            return {"load_error": self.LOAD_ERROR}
        return {"status": 200}

    def state_for_control(self, view):
        """Return how VIEW is, as an answer to a control connection tells it."""
        downloads = [self.download_fields(download) for download in self.downloads.values()
                     if download["view"] == view.id and not download["told"]]
        return {"url": view.url, "title": view.title, "loading": view.loading, "dialog": None,
                **({"pickers": view.pickers} if view.pickers else {}),
                **({"downloads": downloads} if downloads else {}),
                **self.load_result(view),
                "errors": sum(message["level"] == "error" for message in view.console)}

    def on_request_downloads(self, _client, m):
        client = getattr(m.get("request"), "client", None)
        if self.args.no_control or self.args.no_downloads or not client:
            return
        self.tell({"type": "downloads", "request": m["request"],
                   "downloads": [self.download_fields(download) for download in self.downloads.values()
                                 if not client.own_views or download["owner"] == client.name]})

    def on_request_console(self, _client, m):
        view = None if self.args.no_control else self.view_of(m)
        if not view:
            return
        since, limit = m.get("since", 0), m.get("limit", 100)
        if m.get("request") is None or type(since) is not int or type(limit) is not int or since < 0 or limit < 1:
            self.tell({"type": "error", "view": view.id, **self.request_of(m), "message":
                       "request_console needs a request" if m.get("request") is None else
                       "request_console needs whole numbers for since and limit, and a limit of at least 1"})
            return
        wanted = view.console[since:]
        self.tell({"type": "console_messages", "view": view.id, "request": m["request"],
                   "messages": [{name: value for name, value in message.items()
                                 if (name, value) != ("url", view.url)} for message in wanted[-limit:]],
                   "next": len(view.console), "total": len(wanted), "dropped": 0})

    def on_request_network(self, _client, m):
        view = None if self.args.no_control else self.view_of(m)
        if not view:
            return
        number, since, limit = m.get("id"), m.get("since", 0), m.get("limit", 100)
        if (m.get("request") is None or any(type(each) is not int or each < 0 for each in (number or 0, since, limit))
                or limit < 1 or ("id" in m and (number is None or "since" in m or "limit" in m))):
            self.tell({"type": "error", "view": view.id, **self.request_of(m), "message":
                       "request_network needs a request" if m.get("request") is None else
                       "request_network needs a whole number for id, or whole numbers for since and limit, and a"
                       " limit of at least 1"})
            return
        if "id" in m and not 1 <= number <= len(view.network):
            self.tell({"type": "error", "view": view.id, "request": m["request"],
                       "message": f"the view has had no request {number}"})
            return
        wanted = view.network[number - 1:number] if "id" in m else view.network[since:]
        self.tell({"type": "network_requests", "view": view.id, "request": m["request"],
                   "requests": [{**{name: value for name, value in request.items()
                                    if name != "kept" and (name, value) != ("page", view.url)},
                                 **(request["kept"] if "id" in m and view.owner is not None else {})}
                                for request in wanted[-limit:]],
                   "next": len(view.network), "total": len(wanted), "dropped": 0})

    def note_request(self, view, method, url, initiator, kept, **fields):
        """Keep a request that VIEW's page made.  KEPT is what the server keeps of it for a view with an owner."""
        view.network.append({"id": len(view.network) + 1, "method": method, "url": url,
                             **({"initiator": initiator} if initiator else {}),
                             "time": int(time.time() * 1000), "page": view.url, **fields, "duration": 1,
                             "kept": {"request_headers": [["Accept", "*/*"]], **kept}})

    def on_wait_for_load(self, client, m):
        view = None if self.args.no_control else self.view_of(m)
        if view and view.loading:
            self.after(0.05, lambda: self.on_wait_for_load(client, m))
        elif view and view.url == "mock://unreachable":
            self.tell({"type": "error", "view": view.id, "request": m.get("request"),
                       "message": "the page could not be loaded: " + self.LOAD_ERROR})
        elif view:
            self.tell({"type": "done", "view": view.id, "request": m.get("request"), "status": 200})

    def framing_error(self, client):
        if client in self.pending:
            self.reject(client, "framing error")
        elif client in self.controls:
            self.drop_control(client)
            self.retire(client, {"type": "reject", "reason": "framing error"})
        else:
            self.hang_up({"type": "reject", "reason": "framing error"})

    def read(self, client):
        """Read from CLIENT, the client or a connection that has not said hello."""
        try:
            data = os.read(client.read_fd, 1 << 16)
        except BlockingIOError:
            return
        except OSError:
            data = b""
        if client in self.retiring:
            if not data:
                self.discard(client)
            return
        if not data:
            if client in self.pending:
                self.close_pending(client)
            elif client in self.controls:
                self.drop_control(client)
                self.close(client)
            else:
                self.hang_up()
            return
        try:
            records = client.reader.feed(data)
        except lp.Desync:
            self.framing_error(client)
            return
        for kind, payload in records:
            if kind != lp.KIND_CONTROL:
                continue
            try:
                message = json.loads(payload)
            except ValueError:
                continue
            if not isinstance(message, dict):
                continue
            if client in self.controls:
                self.on_control_message(client, message)
                continue
            if client in self.pending:
                refusal = self.hello_refusal(message)
                if refusal:
                    self.log(message)
                    self.reject(client, refusal)
                    return
                if message["type"] == "control_hello":
                    if len(self.controls) >= 16:
                        self.reject(client, "too many control connections")
                        return
                    self.pending.remove(client)
                    self.controls.append(client)
                    client.name = message.get("client") if isinstance(message.get("client"), str) else ""
                    client.own_views = message.get("views") == "own" and not self.args.no_own_views
                    self.on_control_message(client, message)
                    continue
                self.attach(client)
            elif client is not self.client:
                return
            self.log(message)
            handler = getattr(self, "on_" + str(message.get("type")), None)
            if handler:
                handler(client, message)
        # A framing error behind the records shows on the next feed.
        if client is self.client or client in self.pending or client in self.controls:
            try:
                client.reader.feed(b"")
            except lp.Desync:
                self.framing_error(client)

    def send(self, client, obj):
        client.out += lp.encode_control(obj)
        self.flush(client)

    def wrote(self, client, sent):
        """Remove the SENT bytes written from CLIENT's queue."""
        position, left = 0, client.record_left
        while position < sent:
            if not left:
                left = 4 + struct.unpack_from("<I", client.out, position)[0]
            step = min(left, sent - position)
            position += step
            left -= step
        client.record_left = left
        del client.out[:sent]

    def flush(self, client):
        try:
            while client.out:
                self.wrote(client, os.write(client.write_fd, client.out[:1 << 18]))
        except BlockingIOError:
            pass
        except OSError:
            del client.out[:]
            client.record_left = 0
            if client in self.retiring:
                self.discard(client)
                return
        if not self.connected(client):
            return
        want = bool(client.out)
        if want != client.writing:
            client.writing = want
            if client.read_fd == client.write_fd:
                self.selector.modify(client.read_fd, selectors.EVENT_READ
                                     | (selectors.EVENT_WRITE if want else 0),
                                     client)
            elif want:
                self.selector.register(client.write_fd, selectors.EVENT_WRITE,
                                       client)
            else:
                self.selector.unregister(client.write_fd)
        if not want and client in self.retiring:
            self.finish_writing(client)

    def tell(self, obj):
        """Send OBJ to the client, or an answer to the control connection that asked."""
        if self.command and obj["type"] == "error" and obj.get("request") is None:
            obj = {**obj, "request": self.command}
        request = obj.get("request")
        if isinstance(request, ControlRequest):
            if request is self.command:
                self.command = None
            if request.client in self.controls:
                view = self.views.get(obj.get("view"))
                state = self.state_for_control(view) if view and self.reaches(request, view) else {}
                self.send(request.client, {**obj, "request": request.request, **state})
                # A download that is over is told once.
                for download in state.get("downloads", ()):
                    if download["status"] not in ("in_progress", "paused"):
                        self.downloads[download["id"]]["told"] = True
        elif self.client and self.client.ready:
            self.send(self.client, obj)

    # Views and frames

    def add_view(self, url, width, height, dpr):
        view = View(self.next_view, url, width, height, dpr)
        self.next_view += 1
        self.views[view.id] = view
        return view

    def reaches(self, request, view):
        """Return whether VIEW is one for who sent REQUEST: a control connection can have its own only."""
        client = getattr(request, "client", None)
        return not (client and client.own_views) or view.owner == client.name

    def view_of(self, message):
        view = self.views.get(message.get("view"))
        if view and not self.reaches(message.get("request"), view):
            view = None
        if not view:
            self.tell({"type": "error", "view": message.get("view"),
                       **self.request_of(message), "message": "unknown view"})
        return view

    def request_of(self, message):
        """Return the field with which an answer names MESSAGE."""
        request = message.get("request")
        return {} if request is None else {"request": request}

    def release(self, segment):
        if segment:
            if segment.ring:
                segment.ring.close()
            segment.close()
            try:
                segment.unlink()
            except OSError:
                pass

    def segment(self, view):
        """Return VIEW's shared memory segment, announcing a new one."""
        size = view.width * view.height * 4
        layout = None
        if self.client.shm_ring:
            layout = lp.ring_layout(view.width, view.height)
            size = lp.Ring.size(layout)
        if view.shm and (view.shm.size < size
                         or layout != (view.shm.ring and view.shm.ring.layout)):
            self.release(view.old_shm)
            view.old_shm, view.shm = view.shm, None
        if not view.shm:
            from multiprocessing import shared_memory
            self.shm_generation += 1
            view.shm = shared_memory.SharedMemory(
                name=f"ladybird-{os.getpid()}-{self.shm_generation}",
                create=True, size=size)
            view.shm.ring = layout and lp.Ring(view.shm.buf, layout)
            view.shm_announced = False
        if not view.shm_announced:
            view.shm_announced = True
            # Left unflushed: it goes out in one write with its frame.
            self.client.out += lp.encode_control(
                {"type": "shm", "view": view.id,
                 "name": "/" + view.shm.name.lstrip("/"), "size": view.shm.size,
                 **({"ring": layout} if layout else {})})
        return view.shm

    def banding(self):
        """Return the view whose frame is in bands, or None."""
        return next((v for v in self.views.values() if v.bands), None)

    def drop_bands(self, view, why):
        """Drop the bands of VIEW's frame not sent; the others go on."""
        if view.bands:
            self.log({"type": "_bands_dropped", "view": view.id,
                      "bands": len(view.bands), "why": why})
            view.bands = []
            view.damage_all()
            for other in list(self.views.values()):
                self.pump(other)

    def send_band(self, view):
        """Send the next band of VIEW's frame once its last is acknowledged."""
        client = self.client
        if (not client or not client.ready or not view.bands
                or view.in_flight is not None or not view.visible
                or self.views.get(view.id) is not view):
            return
        x, y, w, h, flags = view.bands.pop(0)
        view.seq += 1
        if view.bands:
            flags |= lp.FLAG_MORE
        client.out += lp.encode_frame(view.seq, view.id, view.width, view.height,
                                      view.dpr, x, y, w, h, lp.ENCODING_RAW, flags,
                                      view.rect_bytes(x, y, w, h))
        view.in_flight = view.seq
        self.log({"type": "_frame_sent", "view": view.id, "seq": view.seq,
                  "frame_width": view.width, "frame_height": view.height,
                  "x": x, "y": y, "width": w, "height": h,
                  "full": bool(flags & lp.FLAG_FULL), "more": bool(view.bands),
                  "encoding": "raw", "seed": view.seed, "scroll": view.scroll})
        self.flush(client)
        if not view.bands:
            for other in list(self.views.values()):
                if other is not view:
                    self.pump(other)

    def pump(self, view):
        """Send VIEW's pending damage unless a frame is in flight.
        With --band-rows a frame taller than that goes in bands; while
        one view's frame is in bands the others wait."""
        client = self.client
        if client and client.ready and client.shm_ring and view.visible:
            self.pump_ring(view)
            return
        if (not client or not client.ready or view.in_flight is not None
                or view.damage is None or not view.visible or view.bands):
            return
        banding = self.banding()
        if banding is not None and banding is not view:
            return
        if view.dirty:
            view.render()
        x, y, w, h = view.damage
        rows = self.args.band_rows
        if rows and not client.shm and h > rows:
            view.damage = None
            full = (x, y, w, h) == (0, 0, view.width, view.height)
            view.bands = [(x, top, w, min(rows, y + h - top),
                           lp.FLAG_FULL if full and top == y else 0)
                          for top in range(y, y + h, rows)]
            self.send_band(view)
            return
        view.damage = None
        full = (x, y, w, h) == (0, 0, view.width, view.height)
        view.seq += 1
        if client.shm:
            segment = self.segment(view)
            segment.buf[:len(view.framebuffer)] = view.framebuffer
            encoding, payload = lp.ENCODING_SHM, struct.pack("<Q", 0)
        else:
            payload = view.rect_bytes(x, y, w, h)
            encoding = lp.ENCODING_RAW
            if client.encoding == "zstd" and len(payload) >= RAW_THRESHOLD:
                encoding, payload = lp.ENCODING_ZSTD, lp.zstd_compress(payload)
        client.out += lp.encode_frame(view.seq, view.id, view.width, view.height,
                                      view.dpr, x, y, w, h, encoding,
                                      lp.FLAG_FULL if full else 0, payload)
        view.in_flight = view.seq
        self.log({"type": "_frame_sent", "view": view.id, "seq": view.seq,
                  "frame_width": view.width, "frame_height": view.height,
                  "x": x, "y": y, "width": w, "height": h, "full": full,
                  "encoding": ("raw", "zstd", "shm")[encoding],
                  "seed": view.seed, "scroll": view.scroll})
        self.flush(client)

    def pump_ring(self, view):
        """Publish VIEW's pending damage in its ring, and send a record of what
        was published since the last one unless a frame is in flight."""
        if view.damage is not None:
            ring = view.shm and view.shm.ring
            if not ring or ring.layout != lp.ring_layout(view.width, view.height):
                # A segment lasts until the client has acknowledged a frame in it.
                if view.in_flight is not None:
                    return
                view.unannounced = None
                view.damage_all()
            if view.dirty:
                view.render()
            if self.segment(view).ring.publish(view.framebuffer) is None:
                self.after(0.002, lambda: self.pump(view))
            else:
                left, top, width, height = view.damage
                right, bottom = left + width, top + height
                if view.unannounced:
                    x, y, w, h = view.unannounced
                    left, top = min(left, x), min(top, y)
                    right, bottom = max(right, x + w), max(bottom, y + h)
                view.unannounced = (left, top, right - left, bottom - top)
                view.damage = None
        if view.unannounced is None or view.in_flight is not None:
            return
        x, y, w, h = view.unannounced
        view.unannounced = None
        full = (x, y, w, h) == (0, 0, view.width, view.height)
        view.seq += 1
        self.client.out += lp.encode_frame(
            view.seq, view.id, view.width, view.height, view.dpr, x, y, w, h,
            lp.ENCODING_RING, lp.FLAG_FULL if full else 0,
            struct.pack("<Q", view.shm.ring.serial()))
        view.in_flight = view.seq
        self.log({"type": "_frame_sent", "view": view.id, "seq": view.seq,
                  "frame_width": view.width, "frame_height": view.height,
                  "x": x, "y": y, "width": w, "height": h, "full": full,
                  "encoding": "ring", "seed": view.seed, "scroll": view.scroll})
        self.flush(self.client)

    def tick(self):
        for view in self.views.values():
            view.seed += 1
            view.dirty = True
            view.damage_all()
            self.pump(view)
        self.after(1 / self.args.fps, self.tick)

    def send_state(self, view):
        state = view.state()
        if not (self.client and self.client.audio):
            state.pop("audible", None)
        self.tell(state)

    def request_id(self):
        self.next_id += 1
        return self.next_id - 1

    def title_for(self, url):
        """Return the title of the page at URL; mock://cookie shows the cookie."""
        if url.startswith("mock://cookie/set/"):
            self.cookie = url[len("mock://cookie/set/"):]
        if url == "mock://login":
            return "Mock: logged in" if self.logged_in else "Mock: denied"
        if url == "mock://cookie":
            return "Mock: cookie=" + self.cookie
        return "Mock: " + url

    def max_views(self):
        return 1 if self.args.no_max_views else self.args.max_views

    def finish_load(self, view):
        self.send_state(view)
        self.tell({"type": "load_finished", "view": view.id, "url": view.url})
        url = view.url.partition("#")[0]
        if url != "about:blank" and not view.private:
            self.history = [(url, view.title or None)] + [
                entry for entry in self.history if entry[0] != url]

    def on_request_browsing_history(self, _client, m):
        if self.args.no_history:
            return
        request = self.request_of(m)
        limit = m.get("limit")
        if not request:
            self.tell({"type": "error", "message": "request_browsing_history needs a request"})
        elif getattr(m["request"], "client", None) and m["request"].client.own_views:
            self.tell({"type": "error", **request,
                       "message": "the browsing history is not for a connection that has its own views only"})
        elif not (type(limit) is int and 1 <= limit <= 2000):
            self.tell({"type": "error", **request,
                       "message": "request_browsing_history needs a limit from 1 to 2000"})
        else:
            self.tell({"type": "browsing_history", **request,
                       "entries": [{"url": url, "title": title}
                                   for url, title in self.history[:limit]]})

    def on_remove_browsing_history(self, _client, m):
        if self.args.no_history:
            return
        url = m.get("url")
        if not isinstance(url, str) or not urllib.parse.urlsplit(url).scheme:
            self.tell({"type": "error", **self.request_of(m), "message": "remove_browsing_history needs a url"})
            return
        self.history = [entry for entry in self.history if entry[0] != url.partition("#")[0]]
        self.tell({"type": "browsing_history_removed", **self.request_of(m)})

    def navigate(self, view, url):
        if url.startswith("mock://") and url[len("mock://"):].partition("/")[0] in DOWNLOAD_KINDS:
            # A download leaves the page where it is.
            self.emit(view, url[len("mock://"):])
            return
        self.cancel_hints(view)
        self.fail_evals(view, "the page went to another document")
        view.refs = None
        # NB: The question about another program is asked for the view.
        view.pickers = [picker for picker in view.pickers if picker["type"] == "external_url"]
        view.dialog = None
        view.loads += 1
        view.url = url
        view.title = self.title_for(url)
        view.loading = True
        view.can_go_back = True
        view.can_go_forward = False
        self.end_login(view)
        if url == "mock://login" and not self.logged_in and self.asks_for_login(view):
            self.ask_for_login(view)
            return
        self.load(view)

    def load(self, view):
        """Load the page at the URL of VIEW."""
        url, load = view.url, view.loads
        self.send_state(view)

        def loaded():
            if self.views.get(view.id) is view and view.loads == load:
                view.loading = False
                self.finish_load(view)
        self.after(0.2, loaded)
        if url.startswith("mock://"):
            self.emit(view, url[len("mock://"):])

    # The question for a user name and a password

    def asks_for_login(self, view):
        return bool(self.client and self.client.ready and self.client.authentication
                    and (view.owner is None or self.in_use(view)))

    def ask_for_login(self, view):
        view.login = self.request_id()
        self.send_state(view)
        self.send_login(view)

    def send_login(self, view):
        self.tell({"type": "authentication", "view": view.id, "id": view.login,
                   "origin": "http://mock.example", "secure": False, "cross_site": False})

    def end_login(self, view):
        """Withdraw the question that is open for VIEW."""
        if view.login:
            self.tell({"type": "request_cancelled", "view": view.id, "id": view.login})
            view.login = None

    def decline_login(self, view):
        """End the question that is open for VIEW, as nobody answers it."""
        self.end_login(view)
        self.load(view)

    def on_authentication_closed(self, _client, m):
        view = self.views.get(m.get("view"))
        if not view or not view.login or m.get("id") != view.login:
            return
        view.login = None
        given = m.get("username"), m.get("password")
        if all(isinstance(text, str) for text in given) and given != ("ada", "mock"):
            self.ask_for_login(view)
            return
        self.logged_in = given == ("ada", "mock")
        view.title = self.title_for(view.url)
        self.load(view)

    # Downloads

    def refuse_download(self, view, message):
        """Tell the client that a download of VIEW is refused; a control connection whose load it was is not told."""
        if self.client and self.client.ready:
            self.send(self.client, {"type": "error", "view": view.id, "message": message})

    def start_download(self, view, kind, name):
        if self.args.no_downloads:
            self.refuse_download(view, f"download blocked: {name}")
            return
        directory = self.download_directory
        if directory is not None:
            if directory == "~" or directory.startswith("~/"):
                directory = os.path.expanduser("~") + directory[1:]
            if not directory.startswith("/") or not os.path.isdir(directory):
                self.refuse_download(view, f"download failed: {name}: no directory {directory}")
                return
        base, extension = os.path.splitext(name)
        taken = {d["path"] for d in self.downloads.values()
                 if d["status"] in ("in_progress", "paused")}
        path, number = os.path.join(directory or "/mock/Downloads", name), 0
        while path in taken or (directory is not None and os.path.exists(path)):
            number += 1
            path = os.path.join(directory or "/mock/Downloads", f"{base} ({number}){extension}")
        steps, delay = (50, 0.2) if kind == "download-slow" else (3, 0.1)
        download = {"id": self.next_download, "view": view.id,
                    "url": f"mock://{kind}/{name}", "name": os.path.basename(path), "path": path,
                    "status": "in_progress", "received": 0, "total": steps * 65536,
                    "resumable": kind != "download-fail", "error": None,
                    # For control connections: who owned the view, and whether an answer told that it is over.
                    "owner": view.owner, "told": False}
        self.next_download += 1
        self.downloads[download["id"]] = download
        # A pause ends the run of steps, and a resume starts another.
        download["run"] = 0
        download["step"] = lambda: self.after(delay, functools.partial(
            self.step_download, download, kind, directory, download["run"]))
        self.tell(self.download_message(download))
        download["step"]()

    def step_download(self, download, kind, directory, run):
        if (self.downloads.get(download["id"]) is not download or download["status"] != "in_progress"
                or download["run"] != run):
            return
        if kind == "download-fail":
            download.update(status="failed", error="mock failure")
        else:
            download["received"] = min(download["received"] + 65536, download["total"])
            if download["received"] == download["total"]:
                download["status"] = "completed"
                if directory is not None:
                    with open(download["path"], "w") as f:
                        f.write(f"mock download {download['name']}\n")
        self.tell(self.download_message(download))
        if download["status"] == "in_progress":
            download["step"]()

    def download_of(self, m):
        download = self.downloads.get(m.get("id")) if isinstance(m.get("id"), int) else None
        if "id" not in m:
            self.tell({"type": "error", "message": f"{m['type']} needs an id"})
        elif download is None:
            self.tell({"type": "error", "message": f"no download {m.get('id')}"})
        return download

    def on_pause_download(self, _client, m):
        if self.args.no_downloads or (download := self.download_of(m)) is None:
            return
        if download["status"] != "in_progress" or not download["resumable"]:
            self.tell({"type": "error", "message": f"download {download['id']} cannot be paused"})
            return
        download["status"] = "paused"
        download["run"] += 1
        self.tell(self.download_message(download))

    def on_resume_download(self, _client, m):
        if self.args.no_downloads or (download := self.download_of(m)) is None:
            return
        if download["status"] != "paused":
            self.tell({"type": "error", "message": f"download {download['id']} is not paused"})
            return
        download["status"] = "in_progress"
        download["run"] += 1
        self.tell(self.download_message(download))
        download["step"]()

    def on_cancel_download(self, _client, m):
        if self.args.no_downloads or (download := self.download_of(m)) is None:
            return
        if download["status"] not in ("in_progress", "paused"):
            self.tell({"type": "error", "message": f"download {download['id']} is over"})
            return
        download["status"] = "canceled"
        self.tell(self.download_message(download))

    def on_clear_downloads(self, _client, _m):
        if self.args.no_downloads:
            return
        for id, download in list(self.downloads.items()):
            if download["status"] not in ("in_progress", "paused"):
                del self.downloads[id]
                self.tell({"type": "download_removed", "id": id})

    @staticmethod
    def download_fields(download):
        return {key: value for key, value in download.items() if key not in ("step", "run", "owner", "told")}

    @classmethod
    def download_message(cls, download):
        return {"type": "download", **cls.download_fields(download)}

    def ask(self, view, message):
        """Keep MESSAGE, which tells what the page of VIEW asks beside a dialog, and ask the client."""
        view.pickers.append(message)
        self.ask_client(view)

    def ask_client(self, view):
        """Send the client what the page of VIEW asks beside a dialog and the client was not sent.
        What the page of a view that a program made asks is sent once the client shows the view to use it."""
        if view.owner is not None and not (self.client and self.in_use(view)):
            return
        for picker in view.pickers:
            if picker["id"] not in view.asked:
                view.asked.add(picker["id"])
                self.tell(picker)

    def withdraw(self, view, kind, request):
        """Tell the client with a message of KIND that what the page of VIEW asked as REQUEST is over."""
        view.pickers = [picker for picker in view.pickers if picker["id"] != request]
        if view.dialog == request:
            view.dialog = None
        self.tell({"type": kind, "view": view.id, "id": request})

    def emit(self, view, name):
        v = view.id
        kind, _, file_name = name.partition("/")
        if kind in DOWNLOAD_KINDS:
            self.start_download(view, kind, file_name or "file.txt")
            return
        if name.startswith("cancel-"):
            # Open the request and withdraw it half a second later.
            request = self.next_id
            self.emit(view, name[len("cancel-"):])
            if self.next_id > request:
                self.after(0.5, lambda: self.withdraw(view, "request_cancelled", request))
            return
        if name == "disconnect":
            # Drop the client; the views stay.
            self.after(0.1, self.hang_up)
            return
        dialog = {"type": "dialog", "view": v, "message": "Mock " + name,
                  "default": "", "origin": "mock://" + name}
        if name in ("alert", "confirm", "beforeunload"):
            view.dialog = self.request_id()
            self.tell({**dialog, "id": view.dialog, "kind": name})
        elif name == "prompt":
            view.dialog = self.request_id()
            self.tell({**dialog, "id": view.dialog, "kind": name,
                       "default": "mock default"})
        elif name == "select":
            self.ask(view, {"type": "select", "view": v, "id": self.request_id(),
                            "x": 10, "y": 10, "min_width": 120, "items": [
                                {"id": 1, "label": "One", "selected": False,
                                 "disabled": False, "group": None},
                                {"id": 2, "label": "Two", "selected": True,
                                 "disabled": False, "group": None},
                                {"separator": True},
                                {"id": 3, "label": "Three", "selected": False,
                                 "disabled": True, "group": None},
                                {"id": 4, "label": "Four", "selected": False,
                                 "disabled": False, "group": "More"}]})
        elif name in ("file", "files"):
            self.ask(view, {"type": "file_picker", "view": v, "id": self.request_id(),
                            "multiple": name == "files", "accept": "*/*",
                            "directory": None})
        elif name == "color":
            self.ask(view, {"type": "color_picker", "view": v,
                            "id": self.request_id(), "current": "#ff0000"})
        elif name == "date":
            self.ask(view, {"type": "date_picker", "view": v, "id": self.request_id(),
                            "input_type": "date", "value": "2026-01-02",
                            "min": None, "max": None})
        elif name in ("permission", "permission-cancel"):
            request = self.request_id()
            self.ask(view, {"type": "permission", "view": v, "id": request,
                            "name": "geolocation", "origin": "mock://" + name,
                            "is_file": False})
            if name == "permission-cancel":
                self.after(0.5, lambda: self.withdraw(view, "permission_cancelled", request))
        elif name == "external":
            self.ask(view, {"type": "external_url", "view": v, "id": self.request_id(),
                            "url": "mailto:someone@example.com", "application": "Mail"})
        elif name == "context":
            self.context_menu(view, 10, 10)
        elif name == "popup":
            self.open_popup(view, "mock://popped")
        elif name == "popup-close":
            self.open_popup(view, "mock://close-later")
        elif name.startswith("popups-") and name[len("popups-"):].isdigit():
            for _ in range(int(name[len("popups-"):])):
                self.open_popup(view, "mock://popped")
        elif name == "close-later":
            def close_later():
                if self.views.get(v) is view:
                    self.close_by_page(view)
            self.after(0.5, close_later)
        elif name == "crash":
            self.fail_evals(view, "the page crashed")
            self.fail_waits(view, "the page crashed")
            self.tell({"type": "crashed", "view": v, "reason": "mock crash"})
        elif name == "hover":
            self.tell({"type": "cursor", "view": v, "cursor": "pointer"})
            self.tell({"type": "link_hover", "view": v, "url": "mock://hovered"})
            self.tell({"type": "tooltip", "view": v, "text": "mock tooltip"})
        elif name == "favicon":
            self.tell({"type": "favicon", "view": v, "png": self.favicon()})
        elif name in ("console", "console-error", "console-load-error"):
            message = {"console": {"level": "log", "text": "mock console"},
                       "console-error": {"level": "error", "text": "Error: mock error"},
                       "console-load-error": {"level": "error", "text": "GET mock://missing.js 404 (Not Found)"}}[name]
            self.tell({"type": "console", "view": v, **message})
            where = {"file": view.url, "line": 1, "column": 1} if name == "console-error" else {}
            view.console.append({**message, "time": int(time.time() * 1000), "url": view.url, **where})
            if name == "console-load-error":
                self.note_request(view, "GET", "mock://missing.js", "script",
                                  {"response_headers": [["Content-Type", "text/plain"]], "body": "gone"},
                                  status=404, mime="text/plain", size=4)
        elif name == "document" and view.owner is not None:
            self.note_request(view, "GET", view.url, None,
                              {"response_headers": [["Set-Cookie", "id=1; HttpOnly"]], "body": "<title>Document</title>"},
                              document=True, status=200, mime="text/html", size=23)
        elif name == "network":
            self.note_request(view, "GET", "mock://data.json", "fetch",
                              {"response_headers": [["Content-Type", "application/json"]], "body": '{"ok": true}'},
                              status=200, mime="application/json", size=12)
            self.note_request(view, "POST", "mock://save", "fetch", {"request_body": '{"id": 7}'},
                              size=0, error="Unable to connect")
        elif name == "clipboard":
            self.tell({"type": "clipboard", "view": v, "text": "mock clipboard"})
        elif name == "background":
            self.tell({"type": "background_color", "view": v, "rgb": "#102030"})
        elif name == "error":
            self.tell({"type": "error", "view": v, "message": "mock error"})
        elif name == "close":
            self.close_by_page(view)

    def close_by_page(self, view):
        """Close VIEW as a page does with window.close()."""
        self.cancel_hints(view)
        self.end_login(view)
        self.fail_evals(view, "the view is closed")
        self.fail_waits(view, "the view is closed")
        del self.views[view.id]
        self.drop_bands(view, "closed")
        for segment in (view.shm, view.old_shm):
            self.release(segment)
        self.tell({"type": "view_closed", "view": view.id, "reason": "closed"})

    def open_popup(self, opener, url):
        """Open a view at URL as a page of OPENER opens a window.

        Return what the done of a click that opened it says of that."""
        area = (opener.width * opener.height
                + sum(v.width * v.height for v in self.views.values()))
        # NB: A server without "control_popups" has no view for a window but one that a client is shown.
        shown = bool(self.client and self.client.ready and self.in_use(opener)) or self.args.no_control
        refusal = None
        if shown and not (self.client and self.client.ready and self.client.popups):
            refusal = "the client takes no windows that pages open"
        elif len(self.views) >= self.max_views():
            refusal = f"the server has {self.max_views()} views, which is as many as it can have"
        elif self.args.max_area and area > self.args.max_area:
            refusal = "the viewports of the views leave no room for a window of this size"
        if refusal:
            self.tell({"type": "popup_blocked", "view": opener.id, "url": url})
            return {"popup_blocked": refusal}
        view = self.add_view("about:blank", opener.width, opener.height, opener.dpr)
        view.title = ""
        view.opener = opener.id
        view.owner = opener.owner
        view.private = opener.private
        view.media_features = dict(opener.media_features)
        view.visible = shown
        self.tell({"type": "view_created" if shown else "view_added", "view": view.id, "opener": opener.id,
                   "url": view.url, "title": view.title, "width": view.width,
                   "height": view.height, "dpr": view.dpr, **self.owner_of(view), **view.privacy()})
        self.navigate(view, url)
        self.pump(view)
        return {"opened": [view.id]}

    def context_menu(self, view, x, y):
        self.tell({"type": "context_menu", "view": view.id, "x": x, "y": y,
                   "kind": "link", "link_url": "https://mock.invalid/linked", "image_url": None,
                   "image_mime_type": None, "media_url": None, "media": None,
                   "selection": "mock selection", "editable": True})

    def favicon(self):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "favicon.png")
            lp.write_png(path, 16, 16, lp.formula_rect(3, 16, 16))
            with open(path, "rb") as f:
                return base64.b64encode(f.read()).decode("ascii")

    # Messages

    def on_hello(self, client, m):
        if client.ready:
            self.send(client, {"type": "error", "message": "hello was already sent"})
            return
        viewport = m.get("viewport") or {}
        client.viewport = (viewport.get("width", 800), viewport.get("height", 600),
                           viewport.get("dpr", 1.0))
        if (self.args.zstd and "zstd" in (m.get("encodings") or [])
                and lp.zstd_available()):
            client.encoding = "zstd"
        client.shm = bool(self.args.shm and m.get("shm"))
        client.shm_ring = bool(client.shm and m.get("shm_ring"))
        client.audio = m.get("audio") is True
        client.popups = m.get("popups") is True
        client.authentication = m.get("authentication") is True
        client.ready = True
        directory = m.get("download_directory")
        self.download_directory = directory if isinstance(directory, str) else None
        downloads = {} if self.args.no_downloads else {
            "downloads": [self.download_fields(d) for d in self.downloads.values()]}
        self.send(client, {
            **self.welcome(), "encoding": client.encoding, "shm": client.shm, **downloads,
            "views": [{**view.describe(), **self.owner_of(view)} for view in self.views.values()]})
        for view in list(self.views.values()):
            self.send_state(view)
            if view.login and self.asks_for_login(view):
                self.send_login(view)
            elif view.login:
                self.decline_login(view)
            view.damage_all()
            self.pump(view)

    def on_ping(self, client, m):
        if not self.args.no_pong:
            self.send(client, {"type": "pong", "id": m.get("id")})

    def on_create_view(self, client, m):
        request = self.request_of(m)
        width, height, _ = client.viewport
        area = (int(m.get("width", width)) * int(m.get("height", height))
                + sum(v.width * v.height for v in self.views.values()))
        if self.args.max_area and area > self.args.max_area:
            self.tell({"type": "error", **request,
                       "message": f"the views would cover {area} pixels, "
                                  f"more than {self.args.max_area}"})
            return
        if len(self.views) >= self.max_views():
            one = self.max_views() == 1
            self.tell({"type": "error", **request,
                       "message": "only one view is supported" if one
                       else f"only {self.max_views()} views are supported"})
            return
        width, height, dpr = client.viewport
        url = m.get("url") or "about:blank"
        view = self.add_view(url, m.get("width", width), m.get("height", height),
                             m.get("dpr", dpr))
        view.title = self.title_for(url)
        view.private = m.get("private") is True
        if isinstance(m.get("request"), ControlRequest):
            view.visible = False
            view.owner = m["request"].client.name
            self.tell({"type": "view_added", **view.describe(), **self.owner_of(view)})
        self.tell({"type": "view_created", "view": view.id, **request,
                   "url": view.url, "title": view.title, "width": view.width,
                   "height": view.height, "dpr": view.dpr, **self.owner_of(view), **view.privacy()})
        self.finish_load(view)
        self.pump(view)
        if url.startswith("mock://"):
            self.emit(view, url[len("mock://"):])

    def on_close_view(self, _client, m):
        view = self.view_of(m)
        if view:
            view.hints = None
            self.end_login(view)
            self.fail_evals(view, "the view is closed")
            self.fail_waits(view, "the view is closed")
            del self.views[view.id]
            if view.bands:
                self.log({"type": "_bands_dropped", "view": view.id,
                          "bands": len(view.bands), "why": "closed"})
                view.bands = []
                for other in list(self.views.values()):
                    self.pump(other)
            for segment in (view.shm, view.old_shm):
                self.release(segment)
            self.tell({"type": "view_closed", "view": view.id, "reason": "client"})

    def on_set_viewport(self, _client, m):
        view = self.view_of(m)
        from_control = isinstance(m.get("request"), ControlRequest)
        if view and from_control and self.client and self.in_use(view):
            self.tell({"type": "error", "view": view.id, "request": m["request"],
                       "message": "the client shows the view and gives it its size"})
            return
        if view and self.args.max_area:
            area = (int(m.get("width", view.width)) * int(m.get("height", view.height))
                    + sum(v.width * v.height for v in self.views.values() if v is not view))
            if area > self.args.max_area:
                self.tell({"type": "error", "view": view.id, **self.request_of(m),
                           "message": f"the views would cover {area} pixels, "
                                      f"more than {self.args.max_area}"})
                return
        dpr = m.get("dpr", 1)
        if view and not (isinstance(dpr, (int, float)) and not isinstance(dpr, bool) and 0.25 <= dpr <= 8):
            self.tell({"type": "error", "view": view.id, **self.request_of(m),
                       "message": "dpr must be a number from 0.25 to 8"})
            return
        if view:
            view.resize(m.get("width", view.width), m.get("height", view.height),
                        m.get("dpr", view.dpr))
            self.pump(view)
            if from_control:
                self.tell({"type": "done", "view": view.id, "request": m["request"],
                           "width": view.width, "height": view.height, "dpr": view.dpr})

    def on_set_media_features(self, _client, m):
        view = self.view_of(m) if isinstance(m.get("request"), ControlRequest) else None
        if not view:
            return
        given = {name: m[name] for name in MEDIA_FEATURES if name in m}
        wrong = [name for name, value in given.items() if value is not None and value not in MEDIA_FEATURES[name]]
        if view.owner is None:
            error = "no control connection made the view, so its media features stay as they are"
        elif not given:
            error = "set_media_features needs a color_scheme, a contrast or a reduced_motion"
        elif wrong:
            error = f"{wrong[0]} is {', '.join(MEDIA_FEATURES[wrong[0]])} or null"
        else:
            view.media_features.update(given)
            self.tell({"type": "done", "view": view.id, "request": m["request"], **view.media_features})
            return
        self.tell({"type": "error", "view": view.id, "request": m["request"], "message": error})

    def on_request_cookies(self, _client, m):
        view = self.view_for_cookies(m)
        if view:
            self.tell({"type": "cookies", "view": view.id, "request": m["request"],
                       "cookies": list(self.cookies[view.private].values())})

    def on_set_cookies(self, _client, m):
        view = self.view_for_cookies(m)
        if not view:
            return
        cookies = m.get("cookies")
        if not (isinstance(cookies, list)
                and all(isinstance(cookie, dict) and isinstance(cookie.get(field), str)
                        for cookie in cookies for field in ("name", "value"))):
            self.tell({"type": "error", "view": view.id, "request": m["request"],
                       "message": "set_cookies needs cookies, each with a name and a value"})
            return
        refused = []
        for given in cookies:
            cookie = {"domain": view.url.partition("://")[2].partition("/")[0], "host_only": "domain" not in given,
                      "path": "/", "secure": False, "http_only": False, **given}
            key = tuple(cookie.get(field) for field in ("name", "domain", "host_only", "path", "partition"))
            if (len((cookie["name"] + cookie["value"]).encode()) not in range(1, 4097)
                    or cookie.get("same_site") == "none" and not cookie["secure"]):
                refused.append({"name": cookie["name"], "domain": cookie["domain"]})
            elif cookie.get("expires", math.inf) < time.time() * 1000:
                self.cookies[view.private].pop(key, None)
            else:
                self.cookies[view.private][key] = cookie
        self.tell({"type": "done", "view": view.id, "request": m["request"],
                   **({"refused": refused} if refused else {})})

    def view_for_cookies(self, m):
        """Return the view of the message M of a control connection, or None, after an error unless M is the client's."""
        if not isinstance(m.get("request"), ControlRequest):
            return None
        if self.args.server_control_cookies:
            return self.view_of(m)
        self.tell({"type": "error", "request": m["request"],
                   "message": "the server was started without --server-control-cookies"})
        return None

    @staticmethod
    def in_use(view):
        """Return whether the client shows VIEW and does more than observe it."""
        return view.visible and not view.observed

    def on_set_visibility(self, _client, m):
        view = self.view_of(m)
        if view:
            shown = bool(m.get("visible")) and not view.visible
            view.visible = bool(m.get("visible"))
            view.observed = view.owner is not None and m.get("observe") is True
            self.ask_client(view)
            if view.login and not self.asks_for_login(view):
                self.decline_login(view)
            if not view.visible:
                self.drop_bands(view, "hidden")
            # A view shown again starts with a full frame.
            if shown:
                view.dirty = True
                view.damage_all()
            self.pump(view)

    def on_frame_ack(self, _client, m):
        view = self.views.get(m.get("view"))
        if view and m.get("seq") == view.in_flight:
            view.in_flight = None
            self.release(view.old_shm)
            view.old_shm = None
            if view.bands:
                if self.args.band_pause:
                    self.after(self.args.band_pause, lambda: self.send_band(view))
                else:
                    self.send_band(view)
            else:
                self.pump(view)

    def on_shm_failed(self, client, m):
        # Every view of the connection goes over to stream frames, each
        # with a whole frame next.
        client.shm = client.shm_ring = False
        failed = self.views.get(m.get("view"))
        if failed:
            failed.in_flight = None
        for view in list(self.views.values()):
            view.dirty = True
            view.damage_all()
            self.pump(view)

    def on_mouse(self, _client, m):
        view = self.view_of(m)
        if not view:
            return
        kind = m.get("kind")
        if kind == "down":
            x, y = int(m.get("x", 0)), int(m.get("y", 0))
            view.squares = (view.squares + [(x, y)])[-32:]
            view.dirty = True
            view.add_damage(x - SQUARE // 2, y - SQUARE // 2, SQUARE, SQUARE)
            if m.get("button") == "right":
                self.context_menu(view, x, y)
        elif kind == "wheel":
            view.scroll = (view.scroll + int(m.get("dy", 0))) % view.height
            view.dirty = True
            view.damage_all()
        self.pump(view)

    def type_text(self, view, text):
        view.text += text
        view.dirty = True
        view.add_damage(*view.text_rect())
        self.pump(view)

    def on_key(self, _client, m):
        view = self.view_of(m)
        if view and m.get("kind") == "down":
            self.type_text(view, str(m.get("key")) + " ")

    def on_text(self, _client, m):
        view = self.view_of(m)
        if view:
            self.type_text(view, str(m.get("text")))

    def on_paste(self, _client, m):
        self.on_text(_client, m)

    def on_load(self, _client, m):
        view = self.view_of(m)
        if view:
            self.navigate(view, str(m.get("url")))

    def on_load_html(self, _client, m):
        view = self.view_of(m)
        if view:
            self.navigate(view, "about:srcdoc")

    def on_reload(self, _client, m):
        view = self.view_of(m)
        if view:
            self.navigate(view, view.url)

    def on_stop(self, _client, m):
        view = self.view_of(m)
        if view:
            view.loads += 1
            view.loading = False
            self.end_login(view)
            self.send_state(view)

    def on_history(self, _client, m):
        view = self.view_of(m)
        if not view:
            return
        delta, request = m.get("delta"), m.get("request")
        if not isinstance(delta, int) or isinstance(delta, bool):
            delta = 0
        back = delta < 0
        answers = request is not None and not (self.args.no_control or self.args.no_elements)
        if answers and (delta == 0 or abs(delta) > 10000
                        or not (view.can_go_back if back else view.can_go_forward)):
            self.tell({"type": "error", "view": view.id, "request": request, "message":
                       "history needs a delta that is not 0" if delta == 0 else
                       "history delta is out of range" if abs(delta) > 10000 else
                       f"the history has no page {abs(delta)} {'back' if back else 'forward'}"})
            return
        view.can_go_back = not back
        view.can_go_forward = back
        self.send_state(view)
        if answers:
            self.tell({"type": "done", "view": view.id, "request": request})

    def on_set_color_scheme(self, _client, m):
        if m.get("color_scheme") not in ("light", "dark"):
            self.tell({"type": "error", **self.request_of(m),
                       "message": "set_color_scheme needs color_scheme light or dark"})

    def on_toggle_force_dark(self, _client, m):
        view = self.view_of(m)
        if not view:
            return
        host = urllib.parse.urlsplit(view.url).hostname or ""
        host = f"[{host}]" if ":" in host else host
        own, scope = self.force_dark_per_host, m.get("scope")
        if scope == "all":
            self.force_dark = not self.force_dark
        elif scope == "site" and host:
            enabled = not own.pop(host, self.force_dark)
            if enabled != self.force_dark:
                own[host] = enabled
        else:
            self.tell({"type": "error", "view": view.id, **self.request_of(m), "message":
                       "the page has no site" if scope == "site" else "toggle_force_dark needs scope all or site"})
            return
        self.tell({"type": "force_dark", "view": view.id, **self.request_of(m), "all": self.force_dark,
                   **({"site": own[host]} if host in own else {}), "host": host})

    def on_toggle_content_blocking(self, _client, m):
        view = self.view_of(m)
        if not view:
            return
        host = urllib.parse.urlsplit(view.url).hostname or ""
        host = f"[{host}]" if ":" in host else host
        excepted, scope = self.sites_without_content_blocking, m.get("scope")
        refusal = ("toggle_content_blocking needs scope all or site" if scope not in ("all", "site")
                   else None if scope == "all"
                   else "the page has no site" if not host
                   else "a private page has no content blocking setting for its site" if view.private else None)
        if refusal:
            self.tell({"type": "error", "view": view.id, **self.request_of(m), "message": refusal})
            return
        if scope == "all":
            self.content_blocking = not self.content_blocking
        elif self.content_blocking:
            excepted ^= {host}
        self.tell({"type": "content_blocking", "view": view.id, **self.request_of(m), "all": self.content_blocking,
                   **({"site": host not in excepted} if host else {}), "host": host, "filters": True})

    def on_set_muted(self, _client, m):
        view = self.view_of(m)
        if view:
            view.muted = m.get("muted") is not False
            self.send_state(view)

    def on_zoom(self, _client, m):
        view = self.view_of(m)
        if view:
            op = m.get("op")
            view.zoom = (1.0 if op == "reset" else
                         round(view.zoom * (1.1 if op == "in" else 1 / 1.1), 3))
            self.send_state(view)

    def find_result(self, view):
        self.tell({"type": "find_result", "view": view.id,
                   "query": view.find_query, "index": view.find_index,
                   "total": view.find_total})

    def on_find(self, _client, m):
        view = self.view_of(m)
        if view:
            query, url = str(m.get("query") or ""), view.url
            view.find_query = query
            if not query:
                # The end of a search has no answer, and a step takes the search up again.
                return
            if not m.get("case_sensitive"):
                query, url = query.lower(), url.lower()
            view.find_total = url.count(query)
            view.find_index = 1 if view.find_total else 0
            self.find_result(view)

    def on_find_step(self, _client, m):
        view = self.view_of(m)
        if view:
            if view.find_total:
                step = -1 if m.get("direction") == "previous" else 1
                view.find_index = (view.find_index - 1 + step) % view.find_total + 1
            self.find_result(view)

    def on_edit(self, _client, m):
        view = self.view_of(m)
        if view and m.get("op") == "cut":
            self.tell({"type": "clipboard", "view": view.id, "text": "mock cut"})

    def on_request_selection(self, _client, m):
        view = self.view_of(m)
        if view:
            self.tell({"type": "selection", "view": view.id,
                       "request": m.get("request"), "text": "mock selection"})

    def on_screenshot(self, client, m):
        view = self.view_of(m)
        if view and m.get("kind") == "element":
            self.on_element(client, m)
        elif view:
            path = m.get("path") or os.path.join(
                tempfile.gettempdir(), f"ladybird-mock-{os.getpid()}-{view.id}.png")
            if view.dirty:
                view.render()
            try:
                lp.write_png(path, view.width, view.height, bytes(view.framebuffer))
            except OSError as e:
                self.tell({"type": "error", "view": view.id,
                           **self.request_of(m), "message": str(e)})
                return
            self.tell({"type": "screenshot_saved", "view": view.id,
                       "request": m.get("request"), "path": path})

    def on_set_console(self, _client, m):
        view = self.view_of(m)
        if view and m.get("enabled"):
            self.tell({"type": "console", "view": view.id, "level": "log",
                       "text": "console enabled"})

    # Eval

    def fail_evals(self, view, message):
        requests, view.evals = view.evals, {}
        for request in requests.values():
            self.tell({"type": "error", "view": view.id, "request": request,
                       "message": message})

    def on_eval(self, _client, m):
        view = None if self.args.no_eval else self.view_of(m)
        if not view:
            return
        request, source, args = m.get("request"), m.get("source"), m.get("args")

        def fail(message):
            self.tell({"type": "error", "view": view.id, **self.request_of(m),
                       "message": message})
        if request is None:
            fail("eval needs a request")
        elif not isinstance(source, str):
            fail("eval needs a source")
        elif not (args is None or isinstance(args, list)):
            fail("the args of an eval are an array")
        elif source == "mock.throw":
            fail("Error: mock error")
        elif source == "mock.disconnect":
            self.hang_up()
        elif source == "mock.hang":
            key = object()
            view.evals[key] = request

            def timeout():
                if view.evals.pop(key, None) is not None:
                    fail(f"the script gave no value within {milliseconds} ms")
            milliseconds = 30000 if m.get("timeout") is None else m["timeout"]
            self.after(milliseconds / 1000, timeout)
        else:
            try:
                value = (args if args is not None else
                         view.title if source == "document.title" else
                         view.url if source == "location.href" else
                         json.loads(source))
            except ValueError:
                fail("SyntaxError: the mock does not know this source")
                return
            if m.get("print") is True:
                value = json.dumps(value, ensure_ascii=False)
            self.tell({"type": "eval_result", "view": view.id,
                       "request": request, "value": value})

    COMPLETIONS = {"": ["console", "document", "location", "window"],
                   "document": ["URL", "body", "title"],
                   "window": ["document", "location"]}

    def on_request_source(self, _client, m):
        view = None if self.args.no_source else self.view_of(m)
        if not view:
            return
        if m.get("request") is None:
            self.tell({"type": "error", "view": view.id,
                       "message": "request_source needs a request"})
            return
        self.tell({"type": "source", "view": view.id, "request": m["request"],
                   "text": f"<!DOCTYPE html>\r\n<title>{view.title}</title>\r\n"})

    def on_complete(self, _client, m):
        view = None if self.args.no_eval else self.view_of(m)
        if not view:
            return
        source = m.get("source")
        if m.get("request") is None or not isinstance(source, str):
            self.tell({"type": "error", "view": view.id, **self.request_of(m),
                       "message": "complete needs a request and a source"})
            return
        name = re.search(r"[\w$]*$", source).group()
        chain = re.search(r"((?:[\w$]+\.)*)$", source[:len(source) - len(name)]).group(1)
        names = self.COMPLETIONS.get(chain[:-1], []) if chain or name else []
        if name[:1].islower():
            matches = [n for n in names if n.lower().startswith(name.lower())]
        else:
            matches = [n for n in names if n.startswith(name)]
        self.tell({"type": "completions", "view": view.id, "request": m["request"],
                   "matches": matches, "prefix": name})

    # Elements

    def fail_waits(self, view, message):
        requests, view.waits = view.waits, {}
        for request in requests.values():
            self.tell({"type": "error", "view": view.id, "request": request,
                       "message": message})

    def outline_of(self, view):
        """Return the lines of the outline of VIEW's page, which have its refs."""
        if view.refs is None:
            count = len(re.findall(r" ref=e", OUTLINE))
            view.refs = range(view.next_ref, view.next_ref + count)
            view.next_ref += count
        return re.sub(r"(?<= ref=e)\d+", lambda number: str(view.refs[int(number[0]) - 1]), OUTLINE).split("\n")

    def snapshot(self, view, m):
        lines = self.outline_of(view)
        if "ref" in m:
            # The line of the element, and those that are further in.
            first = next(index for index, line in enumerate(lines) if f" ref=e{int(m['ref'][1:])} " in line + " ")
            depth = len(lines[first]) - len(lines[first].lstrip())
            last = next((index for index in range(first + 1, len(lines))
                         if len(lines[index]) - len(lines[index].lstrip()) <= depth), len(lines))
            lines = [line[depth:] for line in lines[first:last]]
        text, part, following = outline_part("\n".join(lines).encode(), int(m.get("offset", 0)),
                                             int(m.get("limit", 16000)))
        self.tell({"type": "snapshot", "view": view.id, "request": m["request"], "text": part.decode(),
                   "total": len(text), **({} if following is None else {"next": following})})

    def on_element(self, client, m):
        kind = m.get("type")
        view = None if self.args.no_elements and kind != "screenshot" else self.view_of(m)
        if not view or (kind in ("press", "hover") and self.args.no_control):
            return
        wrong_pointer = None
        if kind in ("click", "hover", "drag", "wheel") and not self.args.no_pointer:
            wrong_pointer = pointer_error(m)
        request, selector, ref = m.get("request"), m.get("selector"), m.get("ref")
        is_snapshot = kind == "request_snapshot"
        needs_no_element = is_snapshot or kind == "press"
        key = m.get("key")

        def fail(message):
            self.tell({"type": "error", "view": view.id, **self.request_of(m),
                       "message": message})

        def found():
            if is_snapshot:
                self.snapshot(view, m)
            elif kind == "screenshot":
                self.on_screenshot(client, {**m, "kind": "full"})
            elif kind == "click" and selector == "mock.window":
                self.tell({"type": "done", "view": view.id, "request": request,
                           **self.open_popup(view, "mock://popped")})
            elif kind == "click" and selector == "mock.link":
                self.navigate(view, "mock://next")
                key = object()
                view.waits[key] = request

                def loaded():
                    if key not in view.waits:
                        return
                    if view.loading:
                        self.after(0.05, loaded)
                    else:
                        del view.waits[key]
                        self.tell({"type": "done", "view": view.id, "request": request})
                loaded()
            else:
                self.tell({"type": "done", "view": view.id, "request": request})
        if request is None:
            fail(f"{kind} needs a request")
        elif "ref" in m and "selector" in m:
            fail("a selector or a ref is needed, not both")
        elif "ref" in m and not is_ref(ref):
            fail("a ref is e and a number, as a snapshot gives it")
        elif needs_no_element and "selector" in m and not isinstance(selector, str):
            fail("the selector is not a string")
        elif "ref" not in m and not needs_no_element and not isinstance(selector, str):
            fail("a selector or a ref is needed")
        elif kind == "fill" and not isinstance(m.get("text"), str):
            fail("fill needs a text")
        elif kind == "fill" and not isinstance(m.get("keys", False), bool):
            fail("the keys of a fill is true or false")
        elif kind == "fill" and m.get("keys") and re.search("[\\x00-\\x09\\x0b-\\x1f\\x7f-\\x9f]", m["text"]):
            fail("the text of a fill with keys has a control character that is no line break")
        elif kind == "press" and not (isinstance(key, str) and key):
            fail("press needs a key")
        elif kind == "press" and len(key) != 1 and key not in KEY_NAMES:
            fail("the key of a press is the name of a key, such as Return, or one character")
        elif wrong_pointer:
            fail(wrong_pointer)
        elif is_snapshot and not (whole_number(m.get("offset", 0)) and whole_number(m.get("limit", 1), 1)):
            fail("request_snapshot needs whole numbers for offset and limit, and a limit of at least 1")
        elif "ref" in m:
            if view.refs is not None and int(ref[1:]) in view.refs:
                found()
            else:
                fail(f"e{int(ref[1:])} names no element of the page as it is now: "
                     "take a new snapshot for the refs of the page")
        elif selector is None:
            found()
        elif not selector or selector.startswith("["):
            fail(f"{selector} is not a selector")
        elif kind == "fill" and selector == "mock.checkbox":
            fail(f"what {selector} finds is neither a text field nor a select")
        elif selector in ("mock.missing", "mock.later"):
            key = object()
            view.waits[key] = request

            def end(message):
                if view.waits.pop(key, None) is not None:
                    if message:
                        fail(message)
                    else:
                        found()
            milliseconds = 30000 if m.get("timeout") is None else m["timeout"]
            self.after(milliseconds / 1000, lambda: end(
                f"nothing matches {selector}, after {milliseconds} ms"))
            if selector == "mock.later":
                self.after(0.3, lambda: end(None))
        else:
            found()

    on_click = on_fill = on_press = on_hover = on_drag = on_wheel = on_wait_for = on_request_snapshot = on_element

    # Hints

    def redraw_hints(self, view):
        view.dirty = True
        view.damage_all()
        self.pump(view)

    def cancel_hints(self, view):
        """End VIEW's hint session, if it has one, with hints_cancelled."""
        if view.hints:
            session, view.hints = view.hints, None
            self.tell({"type": "hints_cancelled", "view": view.id,
                       "id": session["id"]})
            self.redraw_hints(view)

    def hint_error(self, view, m, message):
        self.tell({"type": "error", "view": view.id, "id": m.get("id"),
                   "message": message})

    def hint_session(self, m):
        """Return the view of M if M names its hint session, else None."""
        view = self.view_of(m)
        if not view:
            return None
        if not view.hints or view.hints["id"] != m.get("id"):
            self.hint_error(view, m, "not the view's hint session")
            return None
        return view

    def on_hints(self, _client, m):
        view = self.view_of(m)
        if not view:
            return
        if self.args.no_hints:
            self.hint_error(view, m, "hints are not supported")
            return
        session = m.get("id")
        if (not isinstance(session, int) or isinstance(session, bool)
                or not 0 <= session < 2 ** 53):
            self.hint_error(view, m, f"bad hint id {session!r}")
            return
        alphabet = m.get("alphabet")
        if not hint_alphabet_ok(alphabet):
            self.hint_error(view, m, f"bad hint alphabet {alphabet!r}")
            return
        items, truncated = hint_items(view.url, alphabet)
        # A new session ends the one before it without a message.
        view.hints = None
        if view.url == "mock://hints-timeout":
            view.hints = {"id": session, "items": [], "prefix": "",
                          "alphabet": alphabet, "narrowed": False}
            pending = view.hints

            def timeout():
                if self.views.get(view.id) is view and view.hints is pending:
                    self.cancel_hints(view)
            self.after(3, timeout)
            return
        if items:
            view.hints = {"id": session, "items": items, "prefix": "",
                          "alphabet": alphabet, "narrowed": False}
        self.tell({"type": "hints_list", "view": view.id, "id": session,
                   "items": items, "truncated": truncated})
        self.redraw_hints(view)

    def on_hints_narrow(self, _client, m):
        view = self.hint_session(m)
        if not view:
            return
        session = view.hints
        prefix = m.get("prefix")
        longest = max((len(item["label"]) for item in session["items"]),
                      default=None)
        if (not isinstance(prefix, str)
                or any(c not in session["alphabet"] for c in prefix)
                or (longest is not None and len(prefix) > longest)):
            self.hint_error(view, m, f"bad hint prefix {prefix!r}")
            return
        session["prefix"] = prefix
        self.redraw_hints(view)
        if session["narrowed"]:
            return
        session["narrowed"] = True
        if view.url == "mock://hints-expire":
            self.cancel_hints(view)
        elif view.url == "mock://hints-confirm":
            self.emit(view, "confirm")
        elif view.url == "mock://hints-alert":
            self.emit(view, "alert")

            def later():
                if view.hints is session:
                    self.cancel_hints(view)
            self.after(0.3, later)

    def on_hints_end(self, _client, m):
        view = self.hint_session(m)
        if not view:
            return
        session, view.hints = view.hints, None
        self.redraw_hints(view)
        index = m.get("activate")
        item = next((item for item in session["items"]
                     if index is not None and item["index"] == index), None)
        if item and view.dialog is not None:
            self.hint_error(view, m, "a dialog holds the page up, so nothing was activated")
        elif item:
            self.log({"type": "_hint_activated", "view": view.id,
                      "id": session["id"], "index": index, "kind": item["kind"],
                      "label": item["label"]})
            if item["kind"] == "link":
                self.navigate(view, item["url"])


class SelftestClient:
    def __init__(self, sock):
        self.sock = sock
        self.reader = lp.RecordReader()
        self.queue = []
        # Whether load_finished is returned like any other record.
        self.loads = False
        sock.settimeout(5)

    def send(self, obj):
        self.sock.sendall(lp.encode_control(obj))

    def receive(self, timeout=5):
        """Return the next record: a dict, or (FrameHeader, body)."""
        self.sock.settimeout(timeout)
        while not self.queue:
            data = self.sock.recv(1 << 16)
            if not data:
                raise EOFError
            self.queue += self.reader.feed(data)
        kind, payload = self.queue.pop(0)
        if kind == lp.KIND_CONTROL:
            record = json.loads(payload)
            if record["type"] == "load_finished" and not self.loads:
                return self.receive(timeout)
            return record
        header, body = lp.FrameHeader.parse(payload)
        header.validate(len(body))
        return header, body

    def expect(self, message_type):
        record = self.receive()
        assert isinstance(record, dict) and record["type"] == message_type, record
        return record

    def frame(self):
        record = self.receive()
        assert isinstance(record, tuple), record
        return record

    def quiet(self):
        try:
            record = self.receive(0.2)
        except TimeoutError:
            return
        raise AssertionError(f"unexpected record {record}")

    def eof(self, timeout=2):
        """Read until the end of the stream, which comes within TIMEOUT."""
        try:
            while True:
                self.receive(timeout)
        except EOFError:
            pass

    def ack(self, header):
        self.send({"type": "frame_ack", "view": header.view, "seq": header.seq})

    def control(self, message_type, timeout=5):
        """Return the next control message of MESSAGE_TYPE.
        Frames on the way are acknowledged; another control message is an
        error."""
        while True:
            record = self.receive(timeout)
            if isinstance(record, tuple):
                self.ack(record[0])
                continue
            assert record["type"] == message_type, record
            return record

    def settle(self):
        """Acknowledge frames until the server is quiet; return the last."""
        last = None
        try:
            while True:
                record = self.receive(0.3)
                assert isinstance(record, tuple), record
                self.ack(record[0])
                last = record
        except TimeoutError:
            return last


def selftest():
    for fw, fh, seed in ((1, 1, 0), (37, 23, 5), (300, 260, 9)):
        gradient = Gradient(fw, fh)
        rows = b"".join(bytes(gradient.row(y, seed)) for y in range(fh))
        assert rows == lp.formula_rect(seed, fw, fh), (fw, fh, seed)

    def serve(*argv):
        ours, theirs = socket.socketpair()
        server = Server(parse_arguments(["--fps", "0", *argv]))
        server.connect(Client(theirs.fileno(), theirs.fileno(), theirs))
        thread = threading.Thread(target=server.run, daemon=True)
        thread.start()
        return SelftestClient(ours), thread

    hello = {"type": "hello", "protocol": 1, "client": "selftest",
             "viewport": {"width": 64, "height": 48, "dpr": 1.0},
             "encodings": ["zstd", "raw"], "shm": False, "token": None}

    client, thread = serve()
    client.send(hello)
    welcome = client.expect("welcome")
    assert welcome["views"] == [] and welcome["encoding"] == "raw"
    assert welcome["shm"] is False
    client.send({"type": "create_view", "url": "mock://one", "width": 64,
                 "height": 48, "dpr": 1.0})
    created = client.expect("view_created")
    view = created["view"]
    assert (created["width"], created["height"]) == (64, 48)
    state = client.expect("state")
    assert state["title"] == "Mock: mock://one" and state["loading"] is False
    header, body = client.frame()
    assert (header.seq, header.view, header.full) == (1, view, True)
    assert body == lp.formula_rect(0, 64, 48)
    store = bytearray(body)

    # One frame in flight: damage made before the ack is sent as one union.
    client.send({"type": "mouse", "view": view, "kind": "down", "x": 20, "y": 30,
                 "button": "left", "buttons": ["left"], "modifiers": 0,
                 "clicks": 1})
    client.send({"type": "mouse", "view": view, "kind": "down", "x": 50, "y": 20,
                 "button": "left", "buttons": ["left"], "modifiers": 0,
                 "clicks": 1})
    client.quiet()
    client.ack(header)
    header, body = client.frame()
    assert header.seq == 2 and not header.full
    rect = (header.damage_x, header.damage_y, header.damage_width,
            header.damage_height)
    assert rect == (8, 8, 54, 34), rect
    lp.compose(store, 64, 48, header, body)
    for x, y, white in ((20, 30, True), (50, 20, True), (31, 41, True),
                        (32, 42, False), (7, 17, False), (40, 40, False)):
        (pixel,) = struct.unpack_from("<I", store, (y * 64 + x) * 4)
        expected = 0xFFFFFFFF if white else lp.bgra_formula(x, y, 0, 64, 48)
        assert pixel == expected, (x, y, hex(pixel))
    client.ack(header)

    client.send({"type": "set_viewport", "view": view, "width": 80, "height": 40,
                 "dpr": 2.0})
    header, body = client.frame()
    assert (header.seq, header.full, header.frame_width, header.frame_height,
            header.dpr) == (3, True, 80, 40, 2.0)
    client.ack(header)

    client.send({"type": "key", "view": view, "kind": "down", "key": "A",
                 "code_point": 97, "modifiers": 0, "repeat": False})
    header, body = client.frame()
    assert (header.damage_x, header.damage_y, header.damage_width,
            header.damage_height) == (0, 0, 80, TEXT_HEIGHT)
    client.ack(header)

    client.send({"type": "ping", "id": 7})
    assert client.expect("pong")["id"] == 7
    client.send({"type": "load", "view": view, "url": "mock://confirm"})
    assert client.expect("state")["loading"] is True
    dialog = client.expect("dialog")
    assert dialog["kind"] == "confirm"
    assert client.expect("state")["loading"] is False
    client.send({"type": "find", "view": view, "query": "O", "case_sensitive": False})
    result = client.expect("find_result")
    assert (result["index"], result["total"]) == (1, 2), result
    client.send({"type": "find", "view": view, "query": "", "case_sensitive": False})
    client.send({"type": "find_step", "view": view, "direction": "next"})
    result = client.expect("find_result")
    assert (result["query"], result["index"], result["total"]) == ("", 2, 2), result
    client.send({"type": "request_selection", "view": view, "request": 3})
    assert client.expect("selection")["request"] == 3
    client.send({"type": "close_view", "view": view})
    assert client.expect("view_closed")["reason"] == "client"
    client.sock.close()
    thread.join(5)
    assert not thread.is_alive()

    notes = []
    if lp.zstd_available():
        client, thread = serve("--zstd", "--views", "1")
        client.send(hello)
        welcome = client.expect("welcome")
        assert welcome["encoding"] == "zstd" and len(welcome["views"]) == 1
        client.expect("state")
        header, body = client.frame()
        assert header.encoding == lp.ENCODING_ZSTD
        assert (lp.zstd_decompress(body, header.raw_size)
                == lp.formula_rect(0, 800, 600))
        client.sock.close()
        thread.join(5)
    else:
        notes.append("zstd unavailable, skipped")

    client, thread = serve("--shm", "--views", "1")
    client.send({**hello, "shm": True})
    assert client.expect("welcome")["shm"] is True
    client.expect("state")
    announced = client.expect("shm")
    header, body = client.frame()
    assert header.encoding == lp.ENCODING_SHM and body == struct.pack("<Q", 0)
    from multiprocessing import shared_memory
    segment = shared_memory.SharedMemory(name=announced["name"].lstrip("/"))
    assert segment.size == announced["size"]
    assert bytes(segment.buf[:800 * 600 * 4]) == lp.formula_rect(0, 800, 600)
    segment.close()
    client.send({"type": "shm_failed", "view": header.view})
    client.ack(header)
    header, body = client.frame()
    assert header.encoding == lp.ENCODING_RAW and header.full
    client.sock.close()
    thread.join(5)

    # A ring goes on while the client owes an acknowledgement.
    client, thread = serve("--shm", "--views", "1", "--fps", "50")
    client.send({**hello, "shm": True, "shm_ring": True})
    assert "shm_ring" in client.expect("welcome")["features"]
    client.expect("state")
    announced = client.expect("shm")
    header, body = client.frame()
    assert header.encoding == lp.ENCODING_RING and header.full
    assert struct.unpack("<Q", body)[0] == 1
    segment = shared_memory.SharedMemory(name=announced["name"].lstrip("/"))
    ring = lp.Ring(segment.buf, announced["ring"])
    held = ring.take()
    first = bytes(ring.buffer[ring.rows(held)[599]:][:3200])
    deadline = time.monotonic() + 5
    while ring.serial() < 6:
        assert time.monotonic() < deadline
        time.sleep(0.01)
    assert first == bytes(ring.buffer[ring.rows(held)[599]:][:3200])
    assert ring.newest[0] & 0xFF != held
    ring.release(held)
    client.ack(header)
    header, body = client.frame()
    assert header.encoding == lp.ENCODING_RING and struct.unpack("<Q", body)[0] >= 6
    # A frame of another size waits for the acknowledgement, and has nothing of the ring before.
    client.send({"type": "mouse", "view": header.view, "kind": "down", "x": 700, "y": 500,
                 "button": "left", "buttons": ["left"], "modifiers": 0,
                 "clicks": 1})
    client.send({"type": "set_viewport", "view": header.view, "width": 400, "height": 300, "dpr": 1})
    client.ack(header)
    announced = client.expect("shm")
    assert (announced["ring"]["width"], announced["ring"]["height"]) == (400, 300)
    header, body = client.frame()
    assert header.full and (header.damage_width, header.damage_height) == (400, 300)
    ring.close()
    segment.close()
    client.send({"type": "shm_failed", "view": header.view})
    header, body = client.frame()
    assert header.encoding == lp.ENCODING_RAW and header.full
    client.sock.close()
    thread.join(5)

    client, thread = serve("--max-views", "1", "--hostname", "elsewhere")
    client.send(hello)
    welcome = client.expect("welcome")
    assert welcome["host"]["hostname"] == "elsewhere"
    assert str(os.getpid()) in welcome["server"]
    client.send({"type": "create_view", "request": 7, "url": "mock://cancel-confirm",
                 "width": 64, "height": 48, "dpr": 1.0})
    created = client.expect("view_created")
    assert created["request"] == 7
    client.expect("state")
    header, _ = client.frame()
    client.ack(header)
    dialog = client.expect("dialog")
    client.send({"type": "create_view", "request": 8, "url": "mock://two"})
    refused = client.expect("error")
    assert refused == {"type": "error", "request": 8,
                       "message": "only one view is supported"}, refused
    client.send({"type": "create_view", "url": "mock://three"})
    assert "request" not in client.expect("error")
    cancelled = client.expect("request_cancelled")
    assert (cancelled["view"], cancelled["id"]) == (created["view"], dialog["id"])
    client.send({"type": "load", "view": created["view"], "url": "mock://disconnect"})
    assert client.expect("state")["loading"] is True
    try:
        while True:
            client.receive(2)
    except EOFError:
        pass
    client.sock.close()
    server_exit = thread.join(5)
    assert server_exit is None and not thread.is_alive()

    client, thread = serve("--reject")
    client.send(hello)
    assert client.expect("reject")["reason"] == "rejected by --reject"
    client.eof()
    client.sock.close()
    thread.join(5)
    assert not thread.is_alive()

    # Without a listener the server ends once a client with a framing
    # error has read what was queued for it and the reject.
    client, thread = serve("--views", "1")
    client.send(hello)
    time.sleep(0.3)
    client.sock.sendall(BAD_HEADER)
    time.sleep(0.3)
    assert [client.receive()["type"] for _ in range(2)] == ["welcome", "state"]
    assert client.frame()[0].full
    assert client.expect("reject")["reason"] == "framing error"
    client.eof()
    client.sock.close()
    thread.join(5)
    assert not thread.is_alive()

    selftest_hints(serve, hello)
    selftest_eval(serve, hello)
    selftest_elements(serve, hello)
    selftest_downloads(serve, hello)
    selftest_history(serve, hello)
    selftest_control_cookies()
    selftest_control(hello)
    selftest_views(serve, hello)
    selftest_popups(serve, hello)
    selftest_takeover(hello)
    print("ok" + "".join(f" ({note})" for note in notes))


class Listening:
    """A server on a Unix socket in a directory of its own, in a thread."""

    def __init__(self, *argv):
        self.directory = tempfile.mkdtemp()
        self.path = os.path.join(self.directory, "mock.sock")
        self.log = os.path.join(self.directory, "mock.log")
        self.server = Server(parse_arguments(["--fps", "0", "--log", self.log,
                                              *argv]))
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(self.path)
        listener.listen(16)
        self.server.listen(listener)
        self.thread = threading.Thread(target=self.server.run, daemon=True)
        self.thread.start()
        self.clients = []

    def connect(self):
        sock = socket.socket(socket.AF_UNIX)
        sock.connect(self.path)
        client = SelftestClient(sock)
        self.clients.append(client)
        return client

    def logged(self, message_type):
        with open(self.log) as f:
            return [m for m in map(json.loads, f) if m["type"] == message_type]

    def stop(self):
        # The end of a stream wakes the server up to stop.
        self.server.running = False
        for client in self.clients:
            client.sock.close()
        try:
            self.connect().sock.close()
        except OSError:
            pass
        self.thread.join(5)
        assert not self.thread.is_alive()
        for file in (self.path, self.log):
            os.unlink(file)
        os.rmdir(self.directory)


BAD_HEADER = struct.pack("<IB", 0, 1)


def selftest_takeover(hello):
    """A connection takes over the client with its hello, and only then."""
    mock = Listening()
    first = mock.connect()
    first.send(hello)
    first.expect("welcome")
    # A probe, a first message that is no hello, one of another protocol
    # and a framing error, also behind a record, leave the client alone.
    mock.connect().sock.close()
    frame = lp.encode_record(lp.KIND_FRAME, b"xx")
    for data, reason in ((lp.encode_control({"type": "ping", "id": 1}),
                          "the first message must be hello"),
                         (lp.encode_control({**hello, "protocol": 2}),
                          "unsupported protocol version"),
                         (BAD_HEADER, "framing error"),
                         (frame + BAD_HEADER, "framing error")):
        other = mock.connect()
        other.sock.sendall(data)
        assert other.expect("reject")["reason"] == reason, data
        other.eof()
    # The ninth connection waiting for its hello closes the first.
    waiting = [mock.connect() for _ in range(MAX_PENDING + 1)]
    waiting[0].eof()
    waiting[1].send({"type": "ping", "id": 2})
    assert waiting[1].expect("reject")["reason"] == "the first message must be hello"
    # The client's second hello is refused.
    first.send(hello)
    assert first.expect("error")["message"] == "hello was already sent"
    first.send({"type": "ping", "id": 3})
    assert first.expect("pong")["id"] == 3
    assert len(mock.logged("_connected")) == 1 and not mock.logged("_disconnected")
    # A hello takes over.
    second = mock.connect()
    second.send(hello)
    second.expect("welcome")
    first.expect("replaced")
    # What the replaced client still sends is not read.
    first.sock.sendall(BAD_HEADER)
    first.eof()
    time.sleep(0.2)
    second.send({"type": "ping", "id": 4})
    assert second.expect("pong")["id"] == 4
    # The client's framing error ends it with a reject.
    second.sock.sendall(BAD_HEADER)
    assert second.expect("reject")["reason"] == "framing error"
    second.eof()
    assert len(mock.logged("_connected")) == 2
    assert len(mock.logged("_disconnected")) == 2
    mock.stop()

    # A client that does not read is replaced without the server waiting
    # for it: it reads the record that was being written to it, replaced
    # and the end of the stream, not the pong queued behind the record,
    # while what it writes is dropped.
    mock = Listening("--views", "1")
    first = mock.connect()
    first.send(hello)
    first.send({"type": "ping", "id": 5})
    time.sleep(0.3)
    second = mock.connect()
    started = time.monotonic()
    second.send(hello)
    second.expect("welcome")
    assert time.monotonic() - started < 1
    records = []
    try:
        while True:
            record = first.receive(2)
            if isinstance(record, tuple):
                first.ack(record[0])
            records.append(record if isinstance(record, tuple) else record["type"])
    except EOFError:
        pass
    assert records[:2] == ["welcome", "state"] and records[-1] == "replaced", records
    assert len(records) == 4 and records[2][0].full, records
    # Hello and a framing error in one write: welcome, then a reject.
    third = mock.connect()
    third.sock.sendall(lp.encode_control(hello) + BAD_HEADER)
    records = []
    try:
        while True:
            record = third.receive(2)
            records.append(record if isinstance(record, tuple) else record["type"])
    except EOFError:
        pass
    assert records[0] == "welcome" and records[-1] == "reject", records
    second.control("state")
    second.control("replaced")
    second.eof()
    mock.stop()


def selftest_views(serve, hello):
    client, thread = serve("--max-views", "2")
    client.send(hello)
    welcome = client.expect("welcome")
    assert welcome["max_views"] == 2 and welcome["views"] == []

    def create(request, url):
        client.send({"type": "create_view", "request": request, "url": url,
                     "width": 64, "height": 48, "dpr": 1.0})

    def frame_of(view):
        header, _ = client.frame()
        assert header.view == view, (header.view, view)
        client.ack(header)
        return header

    create(1, "mock://a")
    a = client.expect("view_created")["view"]
    client.expect("state")
    assert frame_of(a).full
    create(2, "mock://b")
    b = client.expect("view_created")["view"]
    assert a != b
    client.expect("state")
    assert frame_of(b).full
    # The limit is the welcome's max_views.
    create(3, "mock://c")
    assert client.expect("error") == {"type": "error", "request": 3,
                                      "message": "only 2 views are supported"}
    # A hidden view sends nothing; a shown one goes on.
    client.send({"type": "set_visibility", "view": b, "visible": False})
    for view in (b, a):
        client.send({"type": "mouse", "view": view, "kind": "down", "x": 5, "y": 5,
                     "button": "left", "buttons": ["left"], "modifiers": 0,
                     "clicks": 1})
    assert not frame_of(a).full
    client.quiet()
    # Shown again, it starts with a full frame.
    client.send({"type": "set_visibility", "view": b, "visible": True})
    assert frame_of(b).full
    # The views share the cookie.
    client.send({"type": "load", "view": a, "url": "mock://cookie/set/abc"})
    client.expect("state")
    client.send({"type": "load", "view": b, "url": "mock://cookie"})
    state = client.expect("state")
    assert state["view"] == b and state["title"] == "Mock: cookie=abc", state
    client.expect("state")
    client.expect("state")
    # The server keeps running with no view.
    for view in (a, b):
        client.send({"type": "close_view", "view": view})
        assert client.expect("view_closed")["view"] == view
    client.send({"type": "ping", "id": 9})
    assert client.expect("pong")["id"] == 9
    create(4, "mock://d")
    assert client.expect("view_created")["view"] > b, "view ids are not reused"
    client.sock.close()
    thread.join(5)

    # A banded frame interrupted by hiding or closing its view: the rest
    # is dropped, another view's frame may come next, and the view shown
    # again starts with a full frame.
    client, thread = serve("--band-rows", "16")
    client.send(hello)
    client.expect("welcome")
    create(1, "mock://a")
    a = client.expect("view_created")["view"]
    client.expect("state")
    first, _ = client.frame()
    assert first.view == a and first.full and first.more and first.damage_height == 16
    create(2, "mock://b")
    b = client.expect("view_created")["view"]
    client.expect("state")
    client.send({"type": "set_visibility", "view": a, "visible": False})
    client.ack(first)
    header, _ = client.frame()
    assert header.view == b and header.full and header.more, "b goes once a's bands end"
    client.ack(header)
    header, _ = client.frame()
    assert header.view == b and not header.full and header.more
    client.ack(header)
    header, _ = client.frame()
    assert header.view == b and not header.more
    client.ack(header)
    client.send({"type": "set_visibility", "view": a, "visible": True})
    header, _ = client.frame()
    assert header.view == a and header.full and header.more
    client.send({"type": "close_view", "view": a})
    client.ack(header)
    assert client.expect("view_closed")["view"] == a
    client.send({"type": "mouse", "view": b, "kind": "down", "x": 5, "y": 5,
                 "button": "left", "buttons": ["left"], "modifiers": 0, "clicks": 1})
    header, _ = client.frame()
    assert header.view == b, "b is not held up by the bands of the closed view"
    client.sock.close()
    thread.join(5)

    # One shm_failed turns every view to stream frames, each whole.
    client, thread = serve("--shm")
    client.send({**hello, "shm": True})
    client.expect("welcome")
    create(1, "mock://a")
    a = client.expect("view_created")["view"]
    client.expect("state")
    client.expect("shm")
    first, _ = client.frame()
    create(2, "mock://b")
    b = client.expect("view_created")["view"]
    client.expect("state")
    client.expect("shm")
    second, _ = client.frame()
    assert first.encoding == second.encoding == lp.ENCODING_SHM
    client.send({"type": "shm_failed", "view": a})
    client.ack(second)
    seen = {}
    while len(seen) < 2:
        header, _ = client.frame()
        client.ack(header)
        seen.setdefault(header.view, header)
    for header in seen.values():
        assert header.encoding == lp.ENCODING_RAW and header.full, header
    client.sock.close()
    thread.join(5)

    # The area of all views is capped.
    client, thread = serve("--max-area", "5000")
    client.send(hello)
    client.expect("welcome")
    create(1, "mock://a")
    a = client.expect("view_created")["view"]
    client.expect("state")
    client.frame()
    create(2, "mock://b")
    assert "more than 5000" in client.expect("error")["message"]
    client.send({"type": "set_viewport", "view": a, "width": 100, "height": 100,
                 "dpr": 1.0})
    error = client.expect("error")
    assert error["view"] == a and "more than 5000" in error["message"]
    client.sock.close()
    thread.join(5)

    client, thread = serve("--no-max-views")
    client.send(hello)
    assert "max_views" not in client.expect("welcome")
    create(1, "mock://a")
    client.expect("view_created")
    client.expect("state")
    client.frame()
    create(2, "mock://b")
    assert client.expect("error")["message"] == "only one view is supported"
    client.sock.close()
    thread.join(5)


def selftest_popups(serve, hello):
    def collect(client, done):
        """Read records, acknowledging frames, until DONE(records) holds."""
        records = []
        while not done(records):
            record = client.receive()
            if isinstance(record, tuple):
                client.ack(record[0])
            records.append(record)
        return records

    def messages(records, message_type, **fields):
        return [r for r in records if isinstance(r, dict) and r["type"] == message_type
                and all(r.get(k) == v for k, v in fields.items())]

    def opened(client, opener, url):
        client.send({"type": "load", "view": opener, "url": url})
        records = collect(client, lambda rs: messages(rs, "view_created")
                          and any(isinstance(r, tuple)
                                  and r[0].view == messages(rs, "view_created")[0]["view"]
                                  for r in rs))
        return records, messages(records, "view_created")[0]

    # A client that did not say "popups" gets popup_blocked.
    client, thread = serve()
    client.send(hello)
    client.expect("welcome")
    client.send({"type": "create_view", "url": "mock://a", "width": 40,
                 "height": 30, "dpr": 2.0})
    a = client.expect("view_created")["view"]
    client.send({"type": "load", "view": a, "url": "mock://popup"})
    records = collect(client, lambda rs: messages(rs, "popup_blocked"))
    assert messages(records, "popup_blocked") == [
        {"type": "popup_blocked", "view": a, "url": "mock://popped"}]
    assert not messages(records, "view_created")
    client.sock.close()
    thread.join(5)

    # One that did gets a view with the opener's size, state and frame,
    # until the limit.
    client, thread = serve("--max-views", "3")
    client.send({**hello, "popups": True})
    client.expect("welcome")
    client.send({"type": "create_view", "url": "mock://a", "width": 40,
                 "height": 30, "dpr": 2.0})
    a = client.expect("view_created")["view"]
    records, created = opened(client, a, "mock://popup")
    popped = created["view"]
    assert created["opener"] == a and "request" not in created, created
    assert (created["width"], created["height"], created["dpr"]) == (40, 30, 2.0)
    assert messages(records, "state", view=popped)[0]["url"] == "mock://popped"
    frame = next(r for r in records if isinstance(r, tuple) and r[0].view == popped)
    assert frame[0].full and (frame[0].frame_width, frame[0].frame_height) == (40, 30)
    # A burst opens what fits; the rest is blocked.
    client.send({"type": "load", "view": a, "url": "mock://popups-3"})
    records = collect(client, lambda rs: len(messages(rs, "popup_blocked")) == 2)
    assert len(messages(records, "view_created", opener=a)) == 1
    # A page that closes its window.
    for view in (popped, messages(records, "view_created")[0]["view"]):
        client.send({"type": "close_view", "view": view})
        collect(client, lambda rs, view=view: messages(rs, "view_closed", view=view))
    records, created = opened(client, a, "mock://popup-close")
    records = collect(client, lambda rs: messages(rs, "view_closed"))
    assert messages(records, "view_closed") == [
        {"type": "view_closed", "view": created["view"], "reason": "closed"}]
    client.sock.close()
    thread.join(5)


def selftest_hints(serve, hello):
    for bad in ("a", "aa", "aB", "a-", "abcdefghijklmnopqrstuvwxyz0123456789x", 7):
        assert not hint_alphabet_ok(bad), bad

    client, thread = serve("--views", "1")
    client.send({**hello, "viewport": {"width": 400, "height": 200, "dpr": 1.0}})
    welcome = client.expect("welcome")
    assert welcome["features"] == ["hints", "eval", "elements", "downloads", "history",
                                   "source", "click_load", "load_result", "answer_state",
                                   "console_messages", "console_load_errors", "snapshot", "control_popups",
                                   "control_input", "control_own_views", "shut_down", "control_pickers",
                                   "control_downloads", "elements_in_frames", "network_requests", "fill_keys",
                                   "covered_by", "private_views", "control_pointer", "network_documents",
                                   "control_media_features", "color_scheme", "force_dark", "content_blocking",
                                   "authentication", "audio", "history_removal", "mute", "observe"]
    view = welcome["views"][0]["view"]
    client.expect("state")
    client.send({"type": "set_viewport", "view": view, "width": 400,
                 "height": 200, "dpr": 1.0})
    before = client.settle()

    def hints(session, alphabet="asdfghjkl"):
        client.send({"type": "hints", "view": view, "id": session,
                     "alphabet": alphabet})

    def refused(session):
        error = client.control("error")
        assert error["id"] == session, error
        return error["message"]

    # A bad alphabet or id is refused and changes nothing; the error has
    # the id of what it answers.
    hints(1, "aa")
    assert "alphabet" in refused(1)
    for bad in (-1, 2 ** 53, 1.5, "1", None, True):
        hints(bad)
        assert "bad hint id" in refused(bad)
    client.send({"type": "hints_narrow", "view": view, "id": 1, "prefix": ""})
    assert refused(1) == "not the view's hint session"

    hints(2)
    listed = client.control("hints_list")
    assert listed["id"] == 2 and listed["truncated"] is False
    items = listed["items"]
    assert len(items) == 12 and [i["index"] for i in items] == list(range(12))
    assert {i["kind"] for i in items} == set(HINT_KINDS)
    assert [i["label"] for i in items] == ["a", "s", "d", "f", "g", "h", "j", "k",
                                           "la", "ls", "ld", "lf"]
    assert items[0]["url"] == "https://mock.invalid/link/1" and items[1]["url"] is None
    # The labels are drawn into the frames.
    labelled = client.settle()
    assert labelled and labelled[1] != before[1]
    client.send({"type": "hints_narrow", "view": view, "id": 2, "prefix": "l"})
    narrowed = client.settle()
    assert narrowed and narrowed[1] != labelled[1]
    # Another id is refused; an index that is no item's activates nothing.
    client.send({"type": "hints_end", "view": view, "id": 3, "activate": 0})
    assert refused(3) == "not the view's hint session"
    client.send({"type": "hints_end", "view": view, "id": 2, "activate": 99})
    client.settle()
    client.send({"type": "hints_end", "view": view, "id": 2, "activate": None})
    assert refused(2) == "not the view's hint session"

    # A new session ends the one before it without a message; activating a
    # link loads it.
    hints(4)
    client.control("hints_list")
    hints(5)
    assert client.control("hints_list")["id"] == 5
    client.send({"type": "hints_end", "view": view, "id": 4, "activate": 0})
    assert refused(4) == "not the view's hint session"
    client.send({"type": "hints_end", "view": view, "id": 5, "activate": 4})
    state = client.control("state")
    assert state["url"] == "https://mock.invalid/link/5" and state["loading"] is True
    assert client.control("state")["loading"] is False

    # Loading another page ends the session.
    hints(6)
    client.control("hints_list")
    client.send({"type": "load", "view": view, "url": "mock://hints-0"})
    assert client.control("hints_cancelled") == {
        "type": "hints_cancelled", "view": view, "id": 6}
    client.control("state")
    client.control("state")
    # No items: the session is over at once.
    hints(7)
    listed = client.control("hints_list")
    assert listed["items"] == [] and listed["truncated"] is False
    client.send({"type": "hints_end", "view": view, "id": 7, "activate": None})
    assert refused(7) == "not the view's hint session"

    client.send({"type": "load", "view": view, "url": "mock://hints-truncated"})
    client.control("state")
    client.control("state")
    hints(8)
    listed = client.control("hints_list")
    assert len(listed["items"]) == 1000 and listed["truncated"] is True
    assert {len(i["label"]) for i in listed["items"]} == {3, 4}
    hints(9, "ab")
    listed = client.control("hints_list")
    assert {len(i["label"]) for i in listed["items"]} == {9, 10}

    client.send({"type": "load", "view": view, "url": "mock://hints-expire"})
    assert client.control("hints_cancelled")["id"] == 9
    client.control("state")
    client.control("state")
    hints(10)
    client.control("hints_list")
    # A prefix must be of the alphabet and no longer than the longest label.
    for bad in ("x", "aaa", 3, None):
        client.send({"type": "hints_narrow", "view": view, "id": 10, "prefix": bad})
        assert "bad hint prefix" in refused(10)
    client.send({"type": "hints_narrow", "view": view, "id": 10, "prefix": "a"})
    assert client.control("hints_cancelled") == {
        "type": "hints_cancelled", "view": view, "id": 10}
    # A narrowing that crosses it is refused with the old id.
    client.send({"type": "hints_narrow", "view": view, "id": 10, "prefix": ""})
    assert refused(10) == "not the view's hint session"
    client.send({"type": "load", "view": view, "url": "mock://hints-confirm"})
    client.control("state")
    client.control("state")
    hints(12)
    client.control("hints_list")
    client.send({"type": "hints_narrow", "view": view, "id": 12, "prefix": "s"})
    dialog = client.control("dialog")
    assert dialog["kind"] == "confirm"
    client.send({"type": "hints_narrow", "view": view, "id": 12, "prefix": ""})
    # Nothing is activated while the dialog is open.
    client.send({"type": "hints_end", "view": view, "id": 12, "activate": 0})
    assert "dialog" in refused(12)
    client.send({"type": "dialog_closed", "view": view, "id": dialog["id"], "accepted": True})
    hints(15)
    client.control("hints_list")
    client.send({"type": "load", "view": view, "url": "mock://hints-alert"})
    client.control("hints_cancelled")
    client.control("state")
    client.control("state")
    hints(13)
    client.control("hints_list")
    client.send({"type": "hints_narrow", "view": view, "id": 13, "prefix": "s"})
    assert client.control("dialog")["kind"] == "alert"
    assert client.control("hints_cancelled", 2)["id"] == 13
    # A page that does not answer in time: hints_cancelled, no hints_list.
    client.send({"type": "load", "view": view, "url": "mock://hints-timeout"})
    client.control("state")
    client.control("state")
    hints(11)
    assert client.control("hints_cancelled", 5) == {
        "type": "hints_cancelled", "view": view, "id": 11}
    # A close_view ends a session with view_closed alone.
    client.send({"type": "load", "view": view, "url": "mock://one"})
    client.control("state")
    client.control("state")
    hints(14)
    client.control("hints_list")
    client.send({"type": "close_view", "view": view})
    assert client.control("view_closed")["reason"] == "client"
    client.sock.close()
    thread.join(5)

    client, thread = serve("--no-hints", "--no-eval", "--no-elements", "--no-downloads", "--no-history",
                           "--no-source", "--no-control", "--views", "1")
    client.send(hello)
    welcome = client.expect("welcome")
    assert welcome["features"] == ["private_views", "color_scheme", "force_dark", "content_blocking",
                                   "authentication", "audio", "mute"], welcome
    assert "downloads" not in welcome
    view = welcome["views"][0]["view"]
    client.control("state")
    client.send({"type": "hints", "view": view, "id": 1, "alphabet": "ab"})
    error = client.control("error")
    assert error == {"type": "error", "view": view, "id": 1,
                     "message": "hints are not supported"}, error
    client.sock.close()
    thread.join(5)


def selftest_eval(serve, hello):
    client, thread = serve("--views", "1", "--max-views", "2")
    client.loads = True
    client.send({**hello, "authentication": True, "audio": True})
    view = client.expect("welcome")["views"][0]["view"]
    client.control("state")

    def ask(request, source, **fields):
        client.send({"type": "eval", "view": view, "request": request,
                     "source": source, **fields})

    def value(request, source, **fields):
        ask(request, source, **fields)
        answer = client.control("eval_result")
        assert answer["view"] == view and answer["request"] == request, answer
        return answer["value"]

    def refused(request):
        answer = client.control("error")
        assert answer["view"] == view and answer["request"] == request, answer
        return answer["message"]

    url = value(1, "location.href")
    assert url.startswith("mock://") and value(2, "document.title") == "Mock: " + url
    assert value(3, '{"a": [1, null, "b"]}') == {"a": [1, None, "b"]}
    assert value(4, "null") is None
    assert value(5, "(a, b) => a", args=["q", {"c": 1}]) == ["q", {"c": 1}]
    ask(6, "mock.throw")
    assert refused(6) == "Error: mock error"
    ask(7, "1 +")
    assert refused(7).startswith("SyntaxError")
    ask(8, "1", args={})
    assert "args" in refused(8)
    client.send({"type": "eval", "view": view, "source": "1"})
    assert "request" not in client.control("error")
    client.send({"type": "eval", "view": 99, "request": 9, "source": "1"})
    assert client.control("error") == {"type": "error", "view": 99, "request": 9,
                                       "message": "unknown view"}
    ask(10, "mock.hang", timeout=100)
    assert "100 ms" in refused(10)

    client.send({"type": "request_source", "view": view, "request": 17})
    assert client.control("source") == {
        "type": "source", "view": view, "request": 17,
        "text": f"<!DOCTYPE html>\r\n<title>Mock: {url}</title>\r\n"}
    client.send({"type": "request_source", "view": view})
    assert client.control("error")["message"] == "request_source needs a request"

    # A load that finishes, and one that is stopped.
    ask(11, "mock.hang", timeout=100)
    client.send({"type": "load", "view": view, "url": "mock://one"})
    assert "another document" in refused(11)
    assert client.control("state")["loading"] is True
    assert client.control("state")["loading"] is False
    assert client.control("load_finished") == {
        "type": "load_finished", "view": view, "url": "mock://one"}
    client.send({"type": "load", "view": view, "url": "mock://two"})
    client.control("state")
    client.send({"type": "stop", "view": view})
    assert client.control("state")["loading"] is False
    client.quiet()

    # A page that asks for a user name and a password covers the one before it.
    def asked():
        assert client.control("state")["covered"] is True
        question = client.control("authentication")
        assert (question["view"], question["origin"], question["secure"]) == (view, "http://mock.example", False)
        return question["id"]

    client.send({"type": "load", "view": view, "url": "mock://login"})
    first = asked()
    client.send({"type": "authentication_closed", "view": view, "id": first, "username": "ada", "password": "no"})
    second = asked()
    assert second != first
    client.send({"type": "stop", "view": view})
    assert client.control("request_cancelled")["id"] == second
    assert "covered" not in client.control("state")
    for fields, title in (({}, "Mock: denied"), ({"username": "ada", "password": "mock"}, "Mock: logged in")):
        client.send({"type": "load", "view": view, "url": "mock://login"})
        client.send({"type": "authentication_closed", "view": view, "id": asked(), **fields})
        state = client.control("state")
        assert state["title"] == title and "covered" not in state, state
        assert client.control("state")["loading"] is False
        client.control("load_finished")
    client.send({"type": "load", "view": view, "url": "mock://two"})
    client.control("state")
    client.send({"type": "stop", "view": view})
    client.control("state")
    client.quiet()

    # A muted page stays so when it goes to another one.
    for message, sound in (({"type": "load", "url": "mock://sound"}, {"audible": True}),
                           ({"type": "set_muted", "muted": True}, {"audible": True, "muted": True}),
                           ({"type": "load", "url": "mock://two"}, {"muted": True}),
                           ({"type": "set_muted", "muted": False}, {})):
        client.send({**message, "view": view})
        state = client.control("state")
        if message["type"] == "load":
            state = client.control("state")
            client.control("load_finished")
        assert {key: state[key] for key in ("audible", "muted") if key in state} == sound, state

    # The scheme of the client has an answer only when it is none.
    client.send({"type": "set_color_scheme", "color_scheme": "dark"})
    client.quiet()
    client.send({"type": "set_color_scheme", "color_scheme": "blue"})
    assert "light or dark" in client.control("error")["message"]

    # A site keeps a setting of its own as long as that differs from the one for all.
    def toggle(scope):
        client.send({"type": "toggle_force_dark", "view": view, "request": 18, "scope": scope})
        answer = client.expect("force_dark")
        assert (answer["view"], answer["request"], answer["host"]) == (view, 18, "two"), answer
        return answer["all"], answer.get("site")

    assert [toggle(scope) for scope in ("all", "site", "all", "site", "site")] == [
        (True, None), (True, False), (False, False), (False, True), (False, None)]
    client.send({"type": "toggle_force_dark", "view": view, "request": 19})
    assert "scope all or site" in client.control("error")["message"]

    # Blocking that is off for all sites has nothing to switch for one.
    def toggle_blocking(scope):
        client.send({"type": "toggle_content_blocking", "view": view, "request": 20, "scope": scope})
        answer = client.expect("content_blocking")
        assert (answer["view"], answer["request"], answer["host"]) == (view, 20, "two"), answer
        return answer["all"], answer["site"]

    assert [toggle_blocking(scope) for scope in ("site", "all", "site", "all", "all", "site")] == [
        (False, True), (True, True), (True, False), (False, False), (True, False), (True, True)]
    client.send({"type": "toggle_content_blocking", "view": view, "request": 21})
    assert "scope all or site" in client.control("error")["message"]
    for url, private, reason in (("about:blank", False, "no site"), ("mock://three", True, "private page")):
        client.send({"type": "create_view", "request": 22, "url": url, "private": private})
        other = client.control("view_created")["view"]
        client.control("state")
        client.control("load_finished")
        client.send({"type": "toggle_content_blocking", "view": other, "request": 23, "scope": "site"})
        assert reason in client.control("error")["message"]
        client.send({"type": "close_view", "view": other})
        client.control("view_closed")

    # The errors of a view that closes come before its view_closed.
    client.send({"type": "create_view", "request": 12, "url": "mock://three"})
    created = client.control("view_created")["view"]
    client.control("state")
    assert client.control("load_finished")["view"] == created
    ask(13, "mock.hang")
    ask(14, "mock.hang")
    client.send({"type": "close_view", "view": view})
    assert "closed" in refused(13) and "closed" in refused(14)
    client.control("view_closed")
    view = created
    client.send({"type": "screenshot", "view": view, "request": 15,
                 "path": "/nonexistent/a.png"})
    refused(15)
    ask(16, "mock.disconnect")
    client.eof()
    thread.join(5)


def next_of(client, message_type, **fields):
    """Return the next control message of MESSAGE_TYPE with FIELDS, skipping
    frames, which are acknowledged, and other messages."""
    while True:
        record = client.receive(5)
        if isinstance(record, tuple):
            client.ack(record[0])
        elif record["type"] == message_type and all(record.get(k) == v for k, v in fields.items()):
            return record


def selftest_downloads(serve, hello):
    client, thread = serve("--views", "1")
    with tempfile.TemporaryDirectory() as directory:
        client.send({**hello, "download_directory": directory})
        welcome = client.expect("welcome")
        assert welcome["downloads"] == [], welcome
        view = welcome["views"][0]["view"]
        client.control("state")

        def load(url):
            client.send({"type": "load", "view": view, "url": url})

        def download(**fields):
            return next_of(client, "download", **fields)

        load("mock://download/a.txt")
        # The page stays: no state comes first.
        first = client.control("download")
        assert first["name"] == "a.txt" and first["status"] == "in_progress", first
        assert first["received"] == 0 and first["view"] == view, first
        assert first["path"] == os.path.join(directory, "a.txt"), first
        download(id=first["id"], status="completed", received=3 * 65536)
        with open(first["path"]) as f:
            assert f.read() == "mock download a.txt\n"
        load("mock://download/a.txt")
        assert download(status="in_progress")["name"] == "a (1).txt"
        download(name="a (1).txt", status="completed")

        load("mock://download-slow/b.bin")
        slow = download(name="b.bin")["id"]
        client.send({"type": "pause_download", "id": slow})
        download(id=slow, status="paused")
        client.send({"type": "pause_download", "id": slow})
        assert next_of(client, "error")["message"] == f"download {slow} cannot be paused"
        client.send({"type": "resume_download", "id": slow})
        download(id=slow, status="in_progress")
        # Quick pauses and resumes leave one step every 0.2 seconds.
        for _ in range(2):
            client.send({"type": "pause_download", "id": slow})
            download(id=slow, status="paused")
            client.send({"type": "resume_download", "id": slow})
            download(id=slow, status="in_progress")
        steps, end = 0, time.monotonic() + 1
        while time.monotonic() < end:
            record = client.receive(5)
            if isinstance(record, tuple):
                client.ack(record[0])
            elif record["type"] == "download":
                steps += 1
        assert 3 <= steps <= 6, steps
        client.send({"type": "cancel_download", "id": slow})
        download(id=slow, status="canceled")
        client.send({"type": "cancel_download", "id": slow})
        assert next_of(client, "error")["message"] == f"download {slow} is over"
        client.send({"type": "resume_download", "id": 99})
        assert next_of(client, "error")["message"] == "no download 99"
        client.send({"type": "pause_download"})
        assert next_of(client, "error")["message"] == "pause_download needs an id"

        load("mock://download-fail/c.txt")
        failed = download(name="c.txt", status="failed")
        assert failed["error"] == "mock failure" and not failed["resumable"], failed

        client.send({"type": "clear_downloads"})
        removed = {next_of(client, "download_removed")["id"] for _ in range(4)}
        assert slow in removed and first["id"] in removed and failed["id"] in removed, removed
    client.sock.close()
    thread.join(5)

    client, thread = serve("--views", "1")
    client.send({**hello, "download_directory": "/nonexistent/mock"})
    view = client.expect("welcome")["views"][0]["view"]
    client.control("state")
    client.send({"type": "load", "view": view, "url": "mock://download/d.txt"})
    assert next_of(client, "error")["message"] == "download failed: d.txt: no directory /nonexistent/mock"
    client.sock.close()
    thread.join(5)

    client, thread = serve("--views", "1", "--no-downloads")
    client.send(hello)
    view = client.expect("welcome")["views"][0]["view"]
    client.control("state")
    client.send({"type": "load", "view": view, "url": "mock://download/e.txt"})
    assert next_of(client, "error")["message"] == "download blocked: e.txt"
    client.sock.close()
    thread.join(5)


def selftest_history(serve, hello):
    client, thread = serve("--views", "1")
    client.loads = True
    client.send(hello)
    view = client.expect("welcome")["views"][0]["view"]
    client.control("state")

    def history(**fields):
        client.send({"type": "request_browsing_history", **fields})
        return next_of(client, "browsing_history" if "request" in fields and "limit" in fields
                       and 1 <= fields["limit"] <= 2000 else "error")

    for url in ("mock://one#a", "mock://two", "mock://one"):
        client.send({"type": "load", "view": view, "url": url})
        next_of(client, "load_finished", url=url)
    assert history(request=1, limit=10)["entries"] == [
        {"url": "mock://one", "title": "Mock: mock://one"},
        {"url": "mock://two", "title": "Mock: mock://two"}]
    assert [entry["url"] for entry in history(request=2, limit=1)["entries"]] == ["mock://one"]
    error = history(request=3, limit=0)
    assert error == {"type": "error", "request": 3,
                     "message": "request_browsing_history needs a limit from 1 to 2000"}, error
    assert history(limit=1) == {"type": "error", "message": "request_browsing_history needs a request"}
    client.send({"type": "remove_browsing_history", "request": 4, "url": "mock://one#b"})
    assert next_of(client, "browsing_history_removed") == {"type": "browsing_history_removed", "request": 4}
    assert [entry["url"] for entry in history(request=5, limit=10)["entries"]] == ["mock://two"]
    client.send({"type": "remove_browsing_history", "request": 6, "url": "two"})
    assert next_of(client, "error") == {"type": "error", "request": 6,
                                        "message": "remove_browsing_history needs a url"}
    client.sock.close()
    thread.join(5)


def selftest_control_cookies():
    server = Listening("--server-control-cookies")
    control = lp.ControlConnection(server.path, "selftest")
    assert "control_cookies" in control.welcome["features"]
    ordinary, private = (control.ask({"type": "create_view", "url": "mock://page/a", "private": private})["view"]
                         for private in (False, True))

    def cookies(view):
        return control.ask({"type": "request_cookies", "view": view})["cookies"]

    def set_cookies(view, *given):
        return control.ask({"type": "set_cookies", "view": view, "cookies": list(given)})

    assert cookies(ordinary) == []
    answer = set_cookies(ordinary, {"name": "a", "value": "1"},
                         {"name": "b", "value": "2", "domain": "site", "same_site": "none"},
                         {"name": "c", "value": "x" * 4096}, {"name": "d", "value": "", "domain": "site"})
    assert answer["refused"] == [{"name": "b", "domain": "site"}, {"name": "c", "domain": "page"}], answer
    rest = {"path": "/", "secure": False, "http_only": False}
    assert cookies(ordinary) == [{"name": "a", "value": "1", "domain": "page", "host_only": True, **rest},
                                 {"name": "d", "value": "", "domain": "site", "host_only": False, **rest}]
    assert cookies(private) == [] and "refused" not in set_cookies(private, *cookies(ordinary))
    assert cookies(private) == cookies(ordinary)
    assert "refused" not in set_cookies(private, {"name": "a", "value": "", "expires": 0})
    assert [cookie["name"] for cookie in cookies(private)] == ["d"] and len(cookies(ordinary)) == 2
    for wrong in (None, {}, ["a=1"], [{"name": "a"}], [{"name": "a", "value": 1}]):
        assert control.ask({"type": "set_cookies", "view": private, "cookies": wrong})["type"] == "error", wrong
    control.close()
    server.stop()


def selftest_control(hello):
    server = Listening("--max-views", "3")
    client = server.connect()
    client.loads = True
    client.send(hello)
    client.expect("welcome")
    client.send({"type": "create_view", "url": "mock://one"})
    view = next_of(client, "view_created")["view"]
    next_of(client, "load_finished")

    control = lp.ControlConnection(server.path, "selftest")
    assert "control" in control.welcome["features"] and "views" not in control.welcome
    # Errors and answers go to who asked, one for each message, with the state of the view.
    assert control.ask({"type": "eval", "view": view, "source": "document.title"}) == {
        "type": "eval_result", "view": view, "request": 1, "value": "Mock: mock://one",
        "url": "mock://one", "title": "Mock: mock://one", "loading": False, "dialog": None, "status": 200,
        "errors": 0}
    for kind in ("close_view", "stop", "dialog_closed"):
        assert control.ask({"type": kind, "view": 99}) == {
            "type": "error", "view": 99, "request": control.next_request - 1, "message": "unknown view"}
    assert "no dialog" in control.ask({"type": "dialog_closed", "view": view, "id": 1})["message"]
    assert "not a message" in control.ask({"type": "mouse", "view": view})["message"]
    control.send({"type": "request_views"})
    assert "needs a request" in control.receive()["message"]
    # A view of its own is hidden, and the client hears of it.
    added = control.ask({"type": "create_view", "url": "mock://two", "width": 64, "height": 48})["view"]
    announced = next_of(client, "view_added")
    assert (announced["view"], announced["owner"]) == (added, "selftest"), announced
    assert "private" not in announced, announced
    assert next_of(client, "load_finished")["view"] == added
    # A private view says so.
    private = control.ask({"type": "create_view", "url": "mock://two", "width": 64, "height": 48, "private": True})
    assert private["private"] is True and next_of(client, "view_added")["private"] is True, private
    assert [v.get("private") for v in control.ask({"type": "request_views"})["views"]
            if v["view"] == private["view"]] == [True]
    assert control.ask({"type": "close_view", "view": private["view"]})["type"] == "done"
    # The console messages of a view are numbered, and an answer counts its errors.
    assert "console_messages" in control.welcome["features"]
    for url, errors in (("mock://console-load-error", 1), ("mock://console-error", 2), ("mock://console", 2)):
        assert control.ask({"type": "load", "view": added, "url": url})["errors"] == errors
    console = control.ask({"type": "request_console", "view": added})
    assert [(m["level"], m["text"], m.get("url"), m.get("line")) for m in console["messages"]] == [
        ("error", "GET mock://missing.js 404 (Not Found)", "mock://console-load-error", None),
        ("error", "Error: mock error", "mock://console-error", 1),
        ("log", "mock console", None, None)], console
    assert (console["next"], console["total"], console["dropped"], console["errors"]) == (3, 3, 0, 2), console
    console = control.ask({"type": "request_console", "view": added, "since": 1, "limit": 1})
    assert (len(console["messages"]), console["messages"][0]["level"], console["total"]) == (1, "log", 2), console
    assert "console_load_errors" in control.welcome["features"]
    assert control.ask({"type": "request_console", "view": added, "since": 3})["messages"] == []
    assert "whole numbers" in control.ask({"type": "request_console", "view": added, "limit": 0})["message"]
    assert control.ask({"type": "request_console", "view": view})["next"] == 0
    # The network requests of a view are numbered too, and one of a view with an owner has its headers and bodies.
    assert "network_requests" in control.welcome["features"]
    network = control.ask({"type": "request_network", "view": added})
    assert [(r["id"], r["method"], r["url"], r["status"], r["page"]) for r in network["requests"]] == [
        (1, "GET", "mock://missing.js", 404, "mock://console-load-error")], network
    assert (network["next"], network["total"], network["dropped"]) == (1, 1, 0), network
    assert control.ask({"type": "load", "view": added, "url": "mock://network"})["type"] == "done"
    network = control.ask({"type": "request_network", "view": added, "since": 1})
    assert network["requests"] == [
        {"id": 2, "method": "GET", "url": "mock://data.json", "initiator": "fetch", "time": network["requests"][0]["time"],
         "status": 200, "mime": "application/json", "size": 12, "duration": 1},
        {"id": 3, "method": "POST", "url": "mock://save", "initiator": "fetch", "time": network["requests"][1]["time"],
         "size": 0, "error": "Unable to connect", "duration": 1}], network
    assert (network["next"], network["total"]) == (3, 2), network
    assert len(control.ask({"type": "request_network", "view": added, "limit": 1})["requests"]) == 1
    one = control.ask({"type": "request_network", "view": added, "id": 2})
    assert one["total"] == 1 and one["requests"][0]["body"] == '{"ok": true}', one
    assert one["requests"][0]["request_headers"] == [["Accept", "*/*"]], one
    assert control.ask({"type": "request_network", "view": added, "id": 3})["requests"][0]["request_body"] == '{"id": 7}'
    assert control.ask({"type": "request_network", "view": added, "id": 4})["message"] == "the view has had no request 4"
    for fields in ({"id": 2, "limit": 1}, {"id": 2, "limit": "x"}, {"id": None}, {"id": "2"}, {"since": "x"}):
        assert "whole number" in control.ask({"type": "request_network", "view": added, **fields})["message"], fields
    assert "whole number" in control.ask({"type": "request_network", "view": added, "limit": 0})["message"]
    assert control.ask({"type": "load", "view": added, "url": "mock://document"})["type"] == "done"
    one = control.ask({"type": "request_network", "view": added, "id": 4})["requests"][0]
    assert one["document"] is True and "initiator" not in one and "page" not in one, one
    assert one["response_headers"] == [["Set-Cookie", "id=1; HttpOnly"]], one
    # NB: The view that the client made has no owner.
    assert control.ask({"type": "load", "view": view, "url": "mock://document"})["type"] == "done"
    assert control.ask({"type": "request_network", "view": view})["requests"] == []
    assert control.ask({"type": "load", "view": view, "url": "mock://network"})["type"] == "done"
    assert "request_headers" not in control.ask({"type": "request_network", "view": view, "id": 1})["requests"][0]
    assert control.ask({"type": "load", "view": view, "url": "mock://one"})["type"] == "done"
    assert control.ask({"type": "load", "view": added, "url": "mock://unreachable"})["type"] == "done"
    failed = control.ask({"type": "wait_for_load", "view": added})
    assert failed["type"] == "error" and failed["message"].startswith("the page could not be loaded: "), failed
    views = control.ask({"type": "request_views"})["views"]
    assert "status" not in views[1] and views[1]["load_error"] in failed["message"], views
    assert control.ask({"type": "load", "view": added, "url": "mock://three"})["type"] == "done"
    loaded = control.ask({"type": "wait_for_load", "view": added})
    assert (loaded["type"], loaded["status"]) == ("done", 200), loaded
    views = control.ask({"type": "request_views"})["views"]
    assert [(v["view"], v["visible"], v["url"], v.get("status")) for v in views] == [
        (view, True, "mock://one", 200), (added, False, "mock://three", 200)], views
    # The window of a hidden view is a hidden view, which the answer to the click names. That of a view that the
    # client shows is the client's, which takes none.
    opened = control.ask({"type": "click", "view": added, "selector": "mock.window"})
    assert opened["type"] == "done" and len(opened["opened"]) == 1 and "popup_blocked" not in opened, opened
    window = opened["opened"][0]
    told = next_of(client, "view_added")
    assert (told["view"], told["opener"], told["owner"]) == (window, added, "selftest"), told
    views = {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}
    assert (views[window]["opener"], views[window]["visible"], views[added]["opener"]) == (added, False, None), views
    refused = control.ask({"type": "click", "view": view, "selector": "mock.window"})
    assert refused["popup_blocked"] == "the client takes no windows that pages open" and "opened" not in refused
    assert next_of(client, "popup_blocked")["view"] == view
    assert control.ask({"type": "close_view", "view": window})["type"] == "done"
    # Keys and the pointer go to any view. The history is stepped through where it has a step, and a view takes a
    # size unless the client shows it.
    assert "control_input" in control.welcome["features"]
    for message in ({"type": "press", "key": "Return", "selector": "input"}, {"type": "press", "key": "a"},
                    {"type": "hover", "selector": "a"}):
        assert control.ask({**message, "view": added})["type"] == "done", message
    assert control.ask({"type": "press", "view": added})["message"] == "press needs a key"
    assert "name of a key" in control.ask({"type": "press", "view": added, "key": "NoSuchKey"})["message"]
    assert control.ask({"type": "hover", "view": added})["message"] == "a selector or a ref is needed"
    # The pointer has a place, and what it does there.
    assert "control_pointer" in control.welcome["features"]
    for message in ({"type": "click", "button": "right"}, {"type": "click", "clicks": 2, "modifiers": 3},
                    {"type": "click", "x": 0, "y": 8}, {"type": "hover", "x": 1.0, "y": 8},
                    {"type": "drag", "to": {"selector": "#b"}},
                    {"type": "drag", "x": 1, "y": 2, "to": {"ref": "e9", "x": 3, "y": 4}, "modifiers": 4},
                    {"type": "wheel", "dy": -240}, {"type": "wheel", "dx": 0.5, "dy": 0, "x": 1, "y": 2}):
        assert control.ask({**message, "view": added, "selector": "a"})["type"] == "done", message
    for message, reason in (({"type": "click", "x": 1}, "an x and a y"),
                            ({"type": "hover", "x": 1, "y": -1}, "an x and a y"),
                            ({"type": "wheel", "dy": 1, "x": 1.5, "y": 1}, "an x and a y"),
                            ({"type": "drag", "to": {"ref": "e9", "y": 4}}, "an x and a y"),
                            ({"type": "click", "button": "back"}, "left, middle or right"),
                            ({"type": "click", "clicks": 4}, "1, 2 or 3"),
                            ({"type": "click", "clicks": True}, "1, 2 or 3"),
                            ({"type": "click", "modifiers": 32}, "a sum of"), ({"type": "drag"}, "needs a to"),
                            ({"type": "drag", "to": {"ref": "e9", "selector": "a"}}, "needs a to"),
                            ({"type": "drag", "to": {"ref": "9"}}, "a ref is e"), ({"type": "wheel"}, "not 0"),
                            ({"type": "wheel", "dy": "1"}, "at most 1000000"),
                            ({"type": "wheel", "dy": 1000001}, "at most 1000000")):
        refused = control.ask({**message, "view": added, "selector": "a"})
        assert refused["type"] == "error" and reason in refused["message"], (message, refused)
    assert control.ask({"type": "history", "view": added, "delta": -1})["type"] == "done"
    assert control.ask({"type": "history", "view": added, "delta": -1})["message"] == "the history has no page 1 back"
    assert control.ask({"type": "history", "view": added})["message"] == "history needs a delta that is not 0"
    assert control.ask({"type": "history", "view": added, "delta": 10001})["message"] == "history delta is out of range"
    assert control.ask({"type": "history", "view": added, "delta": 1})["type"] == "done"
    sized = control.ask({"type": "set_viewport", "view": added, "width": 80, "height": 60})
    assert (sized["type"], sized["width"], sized["height"], sized["dpr"]) == ("done", 80, 60, 1.0), sized
    views = {v["view"]: v for v in control.ask({"type": "request_views"})["views"]}
    assert (views[added]["width"], views[added]["height"]) == (80, 60), views
    refused = control.ask({"type": "set_viewport", "view": view, "width": 80, "height": 60})
    assert refused["message"] == "the client shows the view and gives it its size", refused
    assert control.ask({"type": "set_viewport", "view": added, "dpr": 9})["message"] == (
        "dpr must be a number from 0.25 to 8")
    def media(of, **fields):
        answer = control.ask({"type": "set_media_features", "view": of, **fields})
        return answer.get("message") or [answer[name] for name in ("color_scheme", "contrast", "reduced_motion")]

    assert media(added, color_scheme="dark") == ["dark", None, None]
    assert media(added, contrast="less", reduced_motion="reduce") == ["dark", "less", "reduce"]
    assert media(added, color_scheme=None) == [None, "less", "reduce"]
    assert media(added) == "set_media_features needs a color_scheme, a contrast or a reduced_motion"
    assert media(added, color_scheme="light", contrast=1) == "contrast is more, less, no-preference or null"
    assert media(added, contrast=None) == [None, None, "reduce"]
    assert media(view, color_scheme="dark").startswith("no control connection made the view")
    assert "without --server-control-cookies" in control.ask({"type": "request_cookies", "view": added})["message"]
    both = control.ask({"type": "press", "view": added, "key": "a", "selector": "input", "ref": "e1"})
    assert both["message"] == "a selector or a ref is needed, not both", both
    # A view has the name of the connection that made it, and a connection that asks for its own has those only.
    assert "control_own_views" in control.welcome["features"]
    own, other = lp.ControlConnection(server.path, "selftest", True), lp.ControlConnection(server.path, "other", True)
    views = {v["view"]: v["owner"] for v in control.ask({"type": "request_views"})["views"]}
    assert views == {view: None, added: "selftest"}, views
    assert [v["view"] for v in own.ask({"type": "request_views"})["views"]] == [added]
    assert other.ask({"type": "request_views"})["views"] == []
    for kind in ("eval", "close_view", "wait_for_load"):
        for connection, unknown in ((own, view), (other, added)):
            assert connection.ask({"type": kind, "view": unknown, "source": "1"}) == {
                "type": "error", "view": unknown, "request": connection.next_request - 1, "message": "unknown view"}
    assert own.ask({"type": "eval", "view": added, "source": "document.title"})["type"] == "eval_result"
    assert "own views only" in own.ask({"type": "request_browsing_history", "limit": 1})["message"]
    assert "own views only" in own.ask({"type": "shut_down"})["message"]
    assert control.ask({"type": "request_browsing_history", "limit": 1})["type"] == "browsing_history"
    opened = own.ask({"type": "click", "view": added, "selector": "mock.window"})["opened"]
    views = {v["view"]: v["owner"] for v in own.ask({"type": "request_views"})["views"]}
    assert views == {added: "selftest", opened[0]: "selftest"}, views
    assert own.ask({"type": "close_view", "view": opened[0]})["type"] == "done"
    # What a page asks beside a dialog is listed, and the answer of a control connection takes it from the client.
    # The client is not asked for a view of a program that it does not show.
    assert "control_pickers" in control.welcome["features"]
    for of, shown in ((view, True), (added, False)):
        back = {v["view"]: v["url"] for v in control.ask({"type": "request_views"})["views"]}[of]
        assert control.ask({"type": "load", "view": of, "url": "mock://files"})["type"] == "done"
        asked = control.ask({"type": "wait_for_load", "view": of})["pickers"]
        assert len(asked) == 1 and asked[0]["type"] == "file_picker" and asked[0]["multiple"], asked
        described = [v for v in control.ask({"type": "request_views"})["views"] if v["view"] == of]
        assert described[0]["pickers"] == asked, described
        answer = {"type": "file_picker_closed", "view": of, "id": asked[0]["id"], "paths": []}
        for wrong in ({**answer, "id": asked[0]["id"] + 99}, {**answer, "type": "select_closed"}):
            refused = control.ask(wrong)
            kind = wrong["type"][:-len("_closed")]
            assert refused["message"] == f"the page has no {kind} with this id", refused
            assert refused["pickers"] == asked, refused
        if shown:
            assert next_of(client, "file_picker") == asked[0]
        taken = control.ask(answer)
        assert taken["type"] == "done" and "pickers" not in taken, taken
        # NB: Of the two, the client that was not asked gets the message that the request is over alone.
        while True:
            record = client.receive(5)
            if isinstance(record, tuple):
                client.ack(record[0])
            elif record["type"] in ("file_picker", "request_cancelled") and record["view"] == of:
                assert record == {"type": "request_cancelled", "view": of, "id": asked[0]["id"]}, record
                break
        assert "no file_picker" in control.ask(answer)["message"]
        assert control.ask({"type": "load", "view": of, "url": back})["type"] == "done"
        assert control.ask({"type": "wait_for_load", "view": of})["type"] == "done"
    # When the client comes to show the view of a program, it is asked what is open then.
    assert control.ask({"type": "load", "view": added, "url": "mock://external"})["type"] == "done"
    asked = control.ask({"type": "wait_for_load", "view": added})["pickers"]
    client.send({"type": "set_visibility", "view": added, "visible": True})
    assert next_of(client, "external_url") == asked[0]
    client.send({"type": "set_visibility", "view": added, "visible": False})
    # NB: The question about another program is asked for the view, and stays when its page goes to another.
    assert control.ask({"type": "load", "view": added, "url": back})["type"] == "done"
    assert control.ask({"type": "wait_for_load", "view": added})["pickers"] == asked
    taken = control.ask({"type": "external_url_closed", "view": added, "id": asked[0]["id"], "open": False})
    assert taken["type"] == "done" and "pickers" not in taken, taken
    assert next_of(client, "request_cancelled")["id"] == asked[0]["id"]
    # A client that only observes the view leaves its size, its windows and what it asks to the program.
    assert "observe" in control.welcome["features"]
    client.send({"type": "set_visibility", "view": added, "visible": True, "observe": True})
    assert control.ask({"type": "load", "view": added, "url": "mock://external"})["type"] == "done"
    asked = control.ask({"type": "wait_for_load", "view": added})["pickers"]
    sized = control.ask({"type": "set_viewport", "view": added, "width": 90, "height": 70})
    assert (sized["type"], sized["width"], sized["height"]) == ("done", 90, 70), sized
    while True:
        record = client.receive(5)
        if isinstance(record, tuple):
            client.ack(record[0])
            if (record[0].view, record[0].frame_width, record[0].frame_height) == (added, 90, 70):
                break
        else:
            assert record["type"] != "external_url", record
    assert {v["view"]: v["visible"] for v in control.ask({"type": "request_views"})["views"]}[added]
    client.send({"type": "set_visibility", "view": added, "visible": True})
    assert next_of(client, "external_url") == asked[0]
    refused = control.ask({"type": "set_viewport", "view": added, "width": 80, "height": 60})
    assert refused["message"] == "the client shows the view and gives it its size", refused
    client.send({"type": "set_visibility", "view": added, "visible": False})
    assert control.ask({"type": "external_url_closed", "view": added, "id": asked[0]["id"],
                        "open": False})["type"] == "done"
    assert next_of(client, "request_cancelled")["id"] == asked[0]["id"]
    assert control.ask({"type": "set_viewport", "view": added, "width": 80, "height": 60})["type"] == "done"
    # A permission ends with the page that asked for it.
    assert control.ask({"type": "load", "view": added, "url": "mock://permission"})["type"] == "done"
    assert control.ask({"type": "wait_for_load", "view": added})["pickers"][0]["type"] == "permission"
    assert control.ask({"type": "load", "view": added, "url": back})["type"] == "done"
    assert "pickers" not in control.ask({"type": "wait_for_load", "view": added})
    # The answers for a view tell of its downloads while they are not over, and once when they are.
    assert "control_downloads" in control.welcome["features"]
    assert own.ask({"type": "load", "view": added, "url": "mock://download/told.txt"})["type"] == "done"
    listed = own.ask({"type": "request_views"})["views"][0]["downloads"]
    assert [(d["name"], d["view"], d["status"]) for d in listed] == [("told.txt", added, "in_progress")], listed
    assert [d["status"] for d in own.ask({"type": "wait_for_load", "view": added})["downloads"]] == ["in_progress"]
    time.sleep(0.5)
    # The list of the views does not count as the answer that tells that it is over.
    assert [d["status"] for d in own.ask({"type": "request_views"})["views"][0]["downloads"]] == ["completed"]
    over = own.ask({"type": "eval", "view": added, "source": "1"})
    assert [(d["id"], d["status"], d["received"]) for d in over["downloads"]] == [
        (listed[0]["id"], "completed", 196608)], over
    assert "downloads" not in own.ask({"type": "eval", "view": added, "source": "1"})
    assert "downloads" not in own.ask({"type": "request_views"})["views"][0]
    # One that goes on is in every answer, and an error has it too.
    assert own.ask({"type": "load", "view": added, "url": "mock://download-slow/slow.bin"})["type"] == "done"
    late = own.ask({"type": "wait_for", "view": added, "selector": "mock.missing", "timeout": 100})
    assert late["type"] == "error" and [d["status"] for d in late["downloads"]] == ["in_progress"], late
    assert own.ask({"type": "load", "view": added, "url": "mock://download-fail/bad.txt"})["type"] == "done"
    time.sleep(0.3)
    failed = own.ask({"type": "eval", "view": added, "source": "1"})["downloads"]
    assert [(d["name"], d["status"], d["error"]) for d in failed] == [
        ("slow.bin", "in_progress", None), ("bad.txt", "failed", "mock failure")], failed
    assert [d["name"] for d in own.ask({"type": "eval", "view": added, "source": "1"})["downloads"]] == ["slow.bin"]
    # request_downloads lists them all, for a connection with its own views those of its name.
    assert [d["name"] for d in own.ask({"type": "request_downloads"})["downloads"]] == [
        "told.txt", "slow.bin", "bad.txt"]
    assert other.ask({"type": "request_downloads"})["downloads"] == []
    client.send({"type": "load", "view": view, "url": "mock://download/users.txt"})
    assert [d["name"] for d in control.ask({"type": "request_downloads"})["downloads"]] == [
        "told.txt", "slow.bin", "bad.txt", "users.txt"]
    assert "downloads" not in control.ask({"type": "request_downloads"})["downloads"][0]
    slow = next(d["id"] for d in late["downloads"])
    client.send({"type": "cancel_download", "id": slow})
    while next_of(client, "download")["id"] != slow:
        pass
    assert [d["status"] for d in own.ask({"type": "wait_for_load", "view": added})["downloads"]] == ["canceled"]
    # A connection is what its first control_hello said.
    other.send({"type": "control_hello", "protocol": lp.PROTOCOL_VERSION, "client": "selftest"})
    assert other.receive()["type"] == "welcome"
    assert other.ask({"type": "request_views"})["views"] == []
    own.close()
    other.close()
    # It outlives the client, and what it waits for does too.
    control.send({"type": "wait_for", "view": added, "request": 50, "selector": "mock.later"})
    client.sock.close()
    done = control.receive()
    assert (done["type"], done["view"], done["request"], done["url"]) == ("done", added, 50, "mock://three"), done
    # The next client finds the views, each with its owner if it has one.
    client = server.connect()
    client.send(hello)
    owners = [(v["view"], v.get("owner", "none")) for v in client.expect("welcome")["views"]]
    assert owners == [(view, "none"), (added, "selftest")], owners
    client.sock.close()
    assert control.ask({"type": "close_view", "view": view})["type"] == "done"
    # There is room for 16.
    others = [lp.ControlConnection(server.path, "selftest") for _ in range(15)]
    try:
        lp.ControlConnection(server.path, "selftest")
        raise AssertionError("a 17th control connection")
    except ConnectionError as error:
        assert "too many" in str(error), error
    for connection in others:
        connection.close()
    # shut_down ends the server.
    assert "shut_down" in control.welcome["features"]
    assert control.ask({"type": "shut_down"}) == {"type": "done", "request": control.next_request - 1}
    server.thread.join(5)
    assert not server.thread.is_alive()
    control.close()
    server.stop()

    # A download that is refused is an error for the client, and the load of a control connection is done.
    server = Listening("--no-downloads")
    client = server.connect()
    client.send(hello)
    client.expect("welcome")
    client.send({"type": "create_view", "url": "mock://one"})
    view = next_of(client, "view_created")["view"]
    control = lp.ControlConnection(server.path, "selftest")
    assert "control_downloads" not in control.welcome["features"]
    assert control.ask({"type": "load", "view": view, "url": "mock://download/refused.txt"})["type"] == "done"
    assert next_of(client, "error")["message"] == "download blocked: refused.txt"
    control.close()
    server.stop()


def selftest_elements(serve, hello):
    client, thread = serve("--views", "1")
    client.loads = True
    client.send(hello)
    view = client.expect("welcome")["views"][0]["view"]
    client.control("state")

    def ask(message_type, request, **fields):
        client.send({"type": message_type, "view": view, "request": request, **fields})

    def answer(kind):
        message = client.control(kind)
        assert message["view"] == view, message
        return message

    ask("eval", 1, source='"a"', print=True)
    assert answer("eval_result")["value"] == '"a"'
    ask("complete", 2, source="document.b")
    assert answer("completions") == {"type": "completions", "view": view, "request": 2,
                                     "matches": ["body"], "prefix": "b"}
    ask("complete", 3, source="nothing.x")
    assert answer("completions")["matches"] == []
    ask("click", 4, selector="a")
    assert answer("done")["request"] == 4
    ask("fill", 5, selector="#q", text="x")
    assert answer("done")["request"] == 5
    ask("wait_for", 6, selector="mock.later")
    assert answer("done")["request"] == 6
    ask("click", 13, selector="mock.link")
    assert client.control("state")["loading"] is True
    assert client.control("state")["loading"] is False
    client.control("load_finished")
    assert answer("done")["request"] == 13
    ask("eval", 14, source="location.href")
    assert answer("eval_result")["value"] == "mock://next"
    ask("click", 7, selector="mock.missing", timeout=100)
    assert answer("error") == {"type": "error", "view": view, "request": 7,
                               "message": "nothing matches mock.missing, after 100 ms"}
    ask("fill", 8, selector="#q")
    assert answer("error")["message"] == "fill needs a text"
    ask("fill", 9, selector="mock.checkbox", text="x")
    assert "neither" in answer("error")["message"]
    ask("fill", 15, selector="#q", text="x", keys="yes")
    assert answer("error")["message"] == "the keys of a fill is true or false"
    ask("fill", 16, selector="#q", text="x~\n", keys=True)
    assert answer("done")["request"] == 16
    ask("fill", 17, selector="#q", text="x\ty", keys=True)
    assert answer("error")["message"] == "the text of a fill with keys has a control character that is no line break"
    ask("wait_for", 10, selector="[")
    assert answer("error")["message"] == "[ is not a selector"
    ask("screenshot", 11, kind="element", selector="b")
    assert os.path.exists(answer("screenshot_saved")["path"])

    # The outline of a page, the refs of which name its elements until the next load.
    stale = "{} names no element of the page as it is now: take a new snapshot for the refs of the page"
    ask("click", 20, ref="e2")
    assert answer("error")["message"] == stale.format("e2")
    ask("request_snapshot", 21)
    assert answer("snapshot") == {"type": "snapshot", "view": view, "request": 21, "text": OUTLINE,
                                  "total": len(OUTLINE)}
    ask("request_snapshot", 22, ref="e09", offset=0.0, limit=1e3)
    assert answer("snapshot")["text"] == ('combobox "Colour" ref=e9\n  option "Red" ref=e10\n'
                                          '  option "Green" ref=e11 selected')
    ask("request_snapshot", 23, selector="form", limit=42)
    assert answer("snapshot") == {"type": "snapshot", "view": view, "request": 23, "total": len(OUTLINE),
                                  "text": 'banner ref=e1\n  link "Home" ref=e2 url="/"', "next": 43}
    ask("request_snapshot", 24, offset=43, limit=5)
    assert answer("snapshot") == {"type": "snapshot", "view": view, "request": 24, "total": len(OUTLINE),
                                  "text": "main ", "next": 48}
    ask("request_snapshot", 25, offset=len(OUTLINE) + 9)
    assert answer("snapshot") == {"type": "snapshot", "view": view, "request": 25, "total": len(OUTLINE), "text": ""}
    for number, kind, fields in ((26, "click", {"ref": "e2"}), (27, "fill", {"ref": "e6", "text": "x"}),
                                 (28, "wait_for", {"ref": "e14"})):
        ask(kind, number, **fields)
        assert answer("done")["request"] == number
    ask("screenshot", 29, kind="element", ref="e12")
    assert os.path.exists(answer("screenshot_saved")["path"])
    for number, fields, message in (
            (30, {"ref": "e015"}, stale.format("e15")),
            (43, {"ref": "e\u0661"}, "a ref is e and a number, as a snapshot gives it"),
            (44, {"offset": 2 ** 64}, "request_snapshot needs whole numbers for offset and limit, and a limit of at least 1"),
            (31, {"ref": "e2", "selector": "a"}, "a selector or a ref is needed, not both"),
            (32, {"ref": "2"}, "a ref is e and a number, as a snapshot gives it"),
            (33, {"selector": 7}, "the selector is not a string"),
            (34, {"selector": "["}, "[ is not a selector"),
            (35, {"limit": 0}, "request_snapshot needs whole numbers for offset and limit, and a limit of at least 1"),
            (36, {"offset": 1.5}, "request_snapshot needs whole numbers for offset and limit, and a limit of at least 1"),
            (37, {"selector": "mock.missing", "timeout": 100}, "nothing matches mock.missing, after 100 ms")):
        ask("request_snapshot", number, **fields)
        assert answer("error") == {"type": "error", "view": view, "request": number, "message": message}
    ask("click", 38)
    assert answer("error")["message"] == "a selector or a ref is needed"
    client.send({"type": "load", "view": view, "url": "mock://one"})
    assert client.control("state")["loading"] is True
    assert client.control("state")["loading"] is False
    client.control("load_finished")
    ask("fill", 39, ref="e6", text="x")
    assert answer("error")["message"] == stale.format("e6")
    ask("request_snapshot", 40, ref="e19")
    assert answer("error")["message"] == stale.format("e19")
    ask("request_snapshot", 41, limit=13)
    assert answer("snapshot")["text"] == "banner ref=e15"[:13]
    ask("request_snapshot", 42, ref="e19")
    assert answer("snapshot")["text"].startswith('form ref=e19\n  text "Name"\n  textbox "Name" ref=e20 editable')

    # A part of an outline ends with a whole line, or between two characters of a line that is longer.
    lines = "é one\nzwei 😀\ndrei".encode()
    assert outline_part(lines, 0, 100) == (lines, lines, None)
    assert outline_part(lines, 0, len(lines) - 1) == (lines, "é one\nzwei 😀".encode(), 17)
    assert outline_part(lines, 0, 6) == (lines, "é one".encode(), 7)
    assert outline_part(lines, 0, 5) == (lines, "é on".encode(), 5)
    assert outline_part(lines, 0, 1) == (lines, "é".encode(), 2)
    assert outline_part(lines, 1, 3) == (lines, " on".encode(), 5)
    assert outline_part(lines, 12, 3) == (lines, "😀".encode(), 16)
    assert outline_part(lines, 13, 4) == (lines, b"", 17)
    assert outline_part(lines, 17, 100) == (lines, b"drei", None)
    assert outline_part(lines, 99, 1) == (lines, b"", None)

    # A wait goes on in the next document, and ends with the view.
    ask("wait_for", 12, selector="mock.missing")
    client.send({"type": "load", "view": view, "url": "mock://one"})
    assert client.control("state")["loading"] is True
    assert client.control("state")["loading"] is False
    client.control("load_finished")
    client.send({"type": "close_view", "view": view})
    assert answer("error") == {"type": "error", "view": view, "request": 12,
                               "message": "the view is closed"}
    client.control("view_closed")
    client.send({"type": "create_view", "request": 13, "url": "mock://two"})
    view = client.control("view_created")["view"]
    ask("eval", 14, source="mock.disconnect")
    client.eof()
    thread.join(5)


def parse_arguments(argv):
    parser = argparse.ArgumentParser(description="Mock ladybird server")
    parser.add_argument("--stdio", action="store_true")
    parser.add_argument("--socket", "--server-socket", metavar="PATH")
    parser.add_argument("--tcp", metavar="HOST:PORT")
    parser.add_argument("--views", type=int, default=0)
    parser.add_argument("--fps", type=float, default=10)
    parser.add_argument("--log", metavar="FILE")
    parser.add_argument("--no-pong", action="store_true")
    parser.add_argument("--exit-after", type=float, metavar="SECONDS")
    parser.add_argument("--exit-code", type=int, default=0)
    parser.add_argument("--reject", action="store_true")
    parser.add_argument("--zstd", action="store_true")
    parser.add_argument("--shm", action="store_true")
    parser.add_argument("--max-views", type=int, default=16, metavar="N")
    parser.add_argument("--no-max-views", action="store_true")
    parser.add_argument("--band-rows", type=int, metavar="N")
    parser.add_argument("--band-pause", type=float, default=0, metavar="S")
    parser.add_argument("--max-area", type=int, metavar="PIXELS")
    parser.add_argument("--hostname", metavar="NAME")
    parser.add_argument("--no-hints", action="store_true")
    parser.add_argument("--no-eval", action="store_true")
    parser.add_argument("--no-elements", action="store_true")
    parser.add_argument("--no-private", action="store_true")
    parser.add_argument("--no-pointer", action="store_true")
    parser.add_argument("--no-downloads", action="store_true")
    parser.add_argument("--no-history", action="store_true")
    parser.add_argument("--no-source", action="store_true")
    parser.add_argument("--no-control", action="store_true")
    parser.add_argument("--no-own-views", action="store_true")
    parser.add_argument("--no-shut-down", action="store_true")
    parser.add_argument("--platform", default=(
        "macos" if sys.platform == "darwin" else
        "linux" if sys.platform.startswith("linux") else "unknown"))
    parser.add_argument("--selftest", action="store_true")
    parser.add_argument("--server-default-socket", action="store_true")
    parser.add_argument("--server-background", action="store_true")
    parser.add_argument("--server-control-cookies", action="store_true")
    parser.add_argument("--server-log", "--profile-path", metavar="PATH")
    return parser.parse_args(argv)


STARTER_FD = "LADYBIRD_MOCK_STARTER_FD"


def default_socket():
    """Return the default socket, making its directory outside XDG_RUNTIME_DIR."""
    runtime = os.environ.get("XDG_RUNTIME_DIR", "")
    if runtime.startswith("/"):
        return runtime.rstrip("/") + "/zweipunkt.sock"
    temporary = os.environ.get("TMPDIR", "")
    temporary = temporary.rstrip("/") if temporary.startswith("/") else "/tmp"
    directory = f"{temporary}/zweipunkt-{os.getuid()}"
    os.makedirs(directory, mode=0o700, exist_ok=True)
    return directory + "/zweipunkt.sock"


def accepts(path):
    """Return whether something accepts connections on the Unix socket PATH."""
    probe = socket.socket(socket.AF_UNIX)
    try:
        probe.connect(path)
        return True
    except OSError:
        return False
    finally:
        probe.close()


def start_background(args):
    """Start the server in a session of its own and return the exit status."""
    if not args.socket:
        print("--server-background needs a socket", file=sys.stderr)
        return 1
    if accepts(args.socket):
        print("Unable to start the server: Another server already "
              f"listens on {args.socket}", file=sys.stderr)
        return 1
    read_end, write_end = os.pipe()
    subprocess.Popen(
        [sys.executable, "-I", os.path.abspath(__file__), *sys.argv[1:]],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, start_new_session=True, pass_fds=(write_end,),
        env={**os.environ, STARTER_FD: str(write_end)})
    os.close(write_end)
    said = b""
    while chunk := os.read(read_end, 4096):
        said += chunk
    os.close(read_end)
    if said == b"ready":
        if args.log:
            print(f"zweipunkt logs to {args.log}", file=sys.stderr)
        return 0
    print(said.decode(errors="replace")
          or "The server ended before it accepted connections",
          file=sys.stderr)
    return 1


def tell_starter(starter, text):
    """Write TEXT to the starter's pipe STARTER and close it.

    A starter that is gone already is no reason to stop."""
    try:
        os.write(int(starter), text.encode())
    except BrokenPipeError:
        pass
    os.close(int(starter))


def main():
    args = parse_arguments(sys.argv[1:])
    if args.selftest:
        selftest()
        return 0
    if args.server_default_socket:
        args.socket = default_socket()
    starter = os.environ.pop(STARTER_FD, None)
    if args.server_background and starter is None:
        return start_background(args)
    server = Server(args)
    if args.socket:
        try:
            os.unlink(args.socket)
        except OSError:
            pass
        listener = socket.socket(socket.AF_UNIX)
        old = os.umask(0o177)
        try:
            listener.bind(args.socket)
        except OSError as error:
            if starter is not None:
                tell_starter(starter, f"Unable to start the server: {error}")
            raise
        finally:
            os.umask(old)
        listener.listen(4)
        server.listen(listener)
        if starter is not None:
            tell_starter(starter, "ready")
    elif args.tcp:
        host, _, port = args.tcp.rpartition(":")
        host = host.strip("[]")
        listener = socket.socket(socket.AF_INET6 if ":" in host else socket.AF_INET)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((host, int(port)))
        listener.listen(4)
        server.listen(listener)
    else:
        server.connect(Client(0, 1))
    try:
        return server.run()
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
