# 01 — Wire protocol between the server zweipunkt and the Emacs client

Status: **v1**, the integration contract for every other work package. Change it only
by editing this file; every plan refers to it by message name. Where a plan's body
conflicts with this file, this file wins. §11 lists what changed from the draft so the
plans written against the draft can be read correctly.

Names: the Ladybird side is the **server**, the program `zweipunkt`, which a build
of its repository also runs as `ladybird --headless=server`; the Emacs side is the **client**
(Elisp package `ladybird` with native module `ladybird-module`).

## 1. Transport

One bidirectional byte stream per client. The server offers it as:

| Option | Stream | Use |
| --- | --- | --- |
| none of the options below | stdin/stdout of the server process | local `make-process`, or `ssh host zweipunkt` |
| `--server-socket=PATH` | Unix listener, mode 0600, unlinked on exit | detachable local session, `ssh -L` forwarding |
| `--server-default-socket` | the same on the default socket (below); not with `--server-socket` | detachable local session that clients find without configuration |
| `--server-socket-activation` | a listening Unix socket that systemd (`LISTEN_FDS`) or launchd made for the server; not with the other socket options | the same, with the server started on the first connection |
| `--server-tcp=HOST:PORT` | TCP listener, no authentication | only for trusted networks such as a tailnet; v2 |

A stdio server lives exactly as long as its client (or its ssh session). Detaching and
reattaching needs `--server-socket`, `--server-default-socket`,
`--server-socket-activation` or `--server-tcp`.
`--server-background`, with `--server-socket` or `--server-default-socket`, runs the server
in a session of its own; the command returns once the socket accepts connections, and
fails with the reason on stderr when the server cannot start.

The **default socket** of a user's local server is `$XDG_RUNTIME_DIR/zweipunkt.sock`
when `XDG_RUNTIME_DIR` is an absolute path, else
`$TMPDIR/zweipunkt-UID/zweipunkt.sock` with UID the real user id in decimal and
`/tmp` for a `TMPDIR` that is not an absolute path. An unset, empty or relative value
counts as unset. Trailing slashes of `XDG_RUNTIME_DIR` and `TMPDIR` are dropped.

Outside `XDG_RUNTIME_DIR` the directory `zweipunkt-UID` must be **private**: a
directory, not a symbolic link, owned by the user and granting its group and others no
permission, in a directory that is owned by root or the user and is either sticky or
writable by its owner only. The server creates it with mode 0700 when it is missing, and
refuses to start, naming the directory on stderr, when it or its parent fails. A client
never creates it, and ignores a socket there unless the directory is private.

A client asked for the local server connects to the default socket when a socket of its
user accepts connections on it, and otherwise starts a server over stdio. It may find
that out by connecting and closing again without a `hello`, which leaves the server's
current client in place (§8).

On macOS a Unix socket delivers at most 8 KiB per read to Emacs, while a pipe delivers
64 KiB, so locally prefer stdio (or shm, §4) over a Unix socket.

The stream carries **records**. Every record is:

```
u32 LE  length      bytes that follow this field: 1 for `kind` plus the payload;
                    at least 1, at most 64 MiB
u8      kind        1 = control (UTF-8 JSON object), 2 = frame (binary, §4)
bytes   payload
```

Control records are JSON objects with a `type` string and, where a view is involved,
`view` (integer id). Unknown `type` values are ignored by both sides. Unknown JSON keys
are ignored. Integers are JSON numbers; booleans are `true`/`false`; absent means null.

The server serves one client at a time. A second connection gets a `welcome`, and the
previous client gets `{"type":"replaced"}` and a close. A client that disconnects leaves
every view running; the next client sees them in its `welcome`. The server keeps
running with zero views; `welcome.views` is then `[]`. Beside the client, programs that
drive pages without showing them have control connections (§6.7).

All stderr/debug output of the server and its helpers goes to a log file, never to the
stream (`TerminalWebView::take_over_terminal()` shows how to redirect it).

A length-prefixed stream has no resynchronisation marker. A client that detects a
framing error (bad kind, zero or oversize length) must close and reconnect.

## 2. Handshake

Client sends first:

```json
{"type":"hello","protocol":1,"client":"ladybird 0.1",
 "viewport":{"width":1600,"height":1000,"dpr":2.0},
 "encodings":["zstd","raw"],
 "shm":true,
 "shm_ring":true,
 "audio":true,
 "popups":true,
 "authentication":true,
 "download_directory":null,
 "token":null}
```

`viewport` is in device pixels; `dpr` is the device pixel ratio the client renders
at. `encodings` lists what the client can decode, in preference order. `shm` says the
client can map POSIX shared memory of the server's machine (only true when the client
connected over stdio to a local process or over a Unix socket; the client decides from
how it connected. A Unix socket may be an `ssh -L` forward of a remote one, which the
client cannot see; `shm_failed`, §4.3, covers that case). `shm_ring` says that it can take
frames out of a ring there (§4.5). `audio` says that the sound of the server's machine
reaches the client's user: a server with `"audio"` in `welcome.features` then plays the
sound of the pages, also of those the client has hidden. It mutes them for a client that
does not send `audio`, and while no client is connected. The page of a view with an
owner (§6.7) is heard only while the client shows the view. The machine does not go to
sleep while a page is heard, nor its screen while such a client shows a view where a
video with sound plays. The microphone of the pages is a null device in any case.
`token` is reserved for TCP authentication (v2); the server ignores it in v1.

Server answers:

```json
{"type":"welcome","protocol":1,"server":"zweipunkt 0.1.0 (Ladybird 3056c211b1f, 2026-12-19)",
 "encoding":"zstd","shm":true,
 "log":"/run/user/1000/zweipunkt-12345.log",
 "host":{"hostname":"devbox","platform":"linux"},
 "features":["hints","eval","elements","downloads","history","source","control","click_load","load_result","answer_state","console_messages","console_load_errors","snapshot","control_popups","control_input","control_own_views","shut_down","control_pickers","control_downloads","elements_in_frames","network_requests","fill_keys","covered_by","private_views","control_pointer","network_documents","control_media_features","color_scheme","force_dark","content_blocking","authentication","shm_ring","audio","history_removal","mute","observe"],"max_views":16,
 "downloads":[],
 "views":[{"view":1,"url":"https://…","title":"…","loading":false,
           "can_go_back":true,"can_go_forward":false,"zoom":1.0,
           "width":1600,"height":1000,"dpr":2.0}]}
```

`encoding` is the one the server will use; `shm` is `true` when both sides agreed to
use shared memory (the segment itself is announced with `shm` messages, §4.3). `log` is
the server's log file on its machine. `features` names the optional parts of the
protocol the server implements (`"hints"`, §6.1; `"eval"`, §6.2; `"elements"`, §6.3; `"downloads"`, §6.4;
`"history"`, §6.5; `"source"`, §6.6;
`"control"`, §6.7; `"click_load"`, §6.3; `"load_result"` and `"answer_state"`, §6.7;
`"console_messages"` and `"console_load_errors"`, §6.8; `"snapshot"`, §6.9; `"control_popups"`, §3.1 and §6.7; `"control_input"`, §6.3 and §6.7; `"control_own_views"`, `"shut_down"`, `"control_pickers"` and `"control_downloads"`, §6.7; `"elements_in_frames"`, §6.3 and §6.9; `"network_requests"`, §6.10; `"fill_keys"`, §6.3; `"covered_by"`, §6.3 and §6.9; `"private_views"`, §3; `"control_pointer"`, §6.3; `"network_documents"`, §6.10; `"control_media_features"`, §6.7; `"control_cookies"`, §6.11; `"color_scheme"`, §3; `"force_dark"`, §6; `"content_blocking"`, §6; `"authentication"`, §7; `"shm_ring"`, §4.5; `"audio"`, §2; `"history_removal"`, §6.5; `"mute"`, §6; `"observe"`, §6.7); a server without any may leave it out. `download_directory` in `hello` and `downloads` in
`welcome` belong to §6.4. `max_views` is the number of views the server can have at a time (§3). `popups` in
`hello` says the client takes views that pages open (§3.1), and `authentication` that it asks its user for a user name and a password (§7); each is false when left out. If `views` is empty the client sends `create_view`. On a protocol mismatch the server sends `{"type":"reject","reason":"…"}`
and closes.

After `welcome` the server sends, for every view, a `state` and, for every view that
is visible (§3), as soon as the Compositor has presented one, a full frame (flag
`full`, §4), so a reconnecting client has something to show.

Keepalive: either side may send `{"type":"ping","id":n}`; the peer answers
`{"type":"pong","id":n}`. The client treats a missing pong within 10 s as a dropped
connection (rexel does the same).

## 3. Views

A view is one Ladybird `HeadlessWebView` (one page, with a WebContent process of its
own). A server has up to `welcome.max_views` views at a time (an integer; a server that
leaves it out has one). They share the server's cookies and storage, but for private views
(below). View ids are never reused within a server process: a view created after
`close_view` gets the next id.

With `"private_views"` (§2) a `create_view` with `"private": true` makes a **private
view**, whose page is in the server's private session, as one in a private window of the
Ladybird app: the cookies and storage of its sites are those of that session, and so are
the permissions granted in it, while what the server's profile blocks is blocked there
too; all private views of the server share the session, which is kept in memory. The
session ends when the last private view closes, or, when a download of a private view is
in progress or paused then, once that is over. The downloads of private views are then forgotten,
each with `download_removed` (§6.4), and the next private view begins a new session. The
page of a private view is not recorded in the history (§6.5), its paused downloads are not
kept for a later run (§6.4), and the views that it opens are private too (§3.1).
`view_created`, `view_added` (§6.7) and the views of `welcome` and of `views` (§6.7) have
`"private": true` for a private view and leave it out for others.

Every view has its own frame sequence, flow control (§4.2) and shared memory segment
(§4.3). Frames of several views share the connection; the bands of one frame (§4.4)
follow each other with no other view's frame between them. A view the client has hidden
with `set_visibility` sends no frames; when it becomes visible again its next frame is
a full one. A new view is visible. While no client is connected no view renders; a
view has the visibility its last client gave it when a client connects again, and
`welcome` does not say which, so a client sends `set_visibility` for every view after
`welcome`. The page of a view with an owner (§6.7) renders whoever is connected and
whatever `set_visibility` said. `welcome.views` is in the order of the view ids.

A view sends a frame when it is its turn: while one view's frame is in bands, or the
server has 64 MiB or more that the client has not read from the connection, the others
wait, the one that has waited longest going first. A client that stops acknowledging
one view's bands so stalls the frames of all; one that stops acknowledging a frame
that has no bands stalls that view alone. Hiding or closing a view, and a crash of its
WebContent, end its frame early: the bands still to come are not sent, another view's
frame can follow, and the view's next frame is a full one.

When the connection is busy the server keeps only the latest `state`, `load_finished`,
`cursor`, `link_hover`, `tooltip`, `favicon`, `background_color` and `ime` of a view, so a page
that changes them in a loop does not fill it.

All viewports of a server together have at most 256 000 000 device pixels. A
`set_viewport` or `create_view` that would exceed that gets a smaller size (the height
is reduced, as for the limit of one view); a `create_view` when nothing is left is
answered with `error`. `max_views` is at least 1. The ids the server puts on its
requests (dialogs, pickers, permissions) are unique across its views.

`set_color_scheme` tells the server whether the client looks light or dark, which is
what the value "System" in the server's settings (`about:settings`, Appearance) then
means: for websites, whose `prefers-color-scheme` it is, and for the browser's own
pages. It holds for all views, those of programs too (§6.7), and for those made later,
until the client sends another; it stays when the client goes away, and a server that no
client has told is light. A setting "Light" or "Dark" wins over it, and so do the
`color_scheme` of `set_media_features` for its view (§6.7) and force dark mode (§6).
Pages that are open change without a reload. A client sends it after `welcome`, before
it creates a view, so that no page loads with the other scheme first, and again when its
appearance changes.

A server keeps running without views: on a socket until it is stopped, on standard
input and output until the client disconnects.

| Client → server | Fields | Effect |
| --- | --- | --- |
| `create_view` | `url` (optional), `width`, `height`, `dpr`, `request` (optional integer), `private` (optional boolean, false when left out) | Server creates a view and answers with `view_created` followed by `state` and a frame, or with an `error` when it cannot (the server has `max_views` views already). Both answers echo `request`. A `width`, `height` or `dpr` that the message does not have is 800, 600 or 1 |
| `close_view` | `view` | Closes it; server answers `view_closed`. A `close_view` for a view that is closed already gets no answer, one for an id that never existed an `error` |
| `set_viewport` | `view`, `width`, `height`, `dpr` | Device pixels. Server resizes the view; the next frame has the new size and the `full` flag. The server clamps each dimension to 16000 and the area to 64 000 000 pixels (reducing the height); a `dpr` outside 0.25–8 is answered with `error` and changes nothing |
| `set_visibility` | `view`, `visible`, and with `"observe"` (§2) `observe` (optional boolean, false when left out) | Maps to `set_system_visibility_state`, except for a view with an owner (§6.7); a hidden view sends no frames. With `observe` the client only observes a view with an owner (§6.7); for another view it has no effect |
| `set_focus` | `view`, `focused` | Maps to `set_has_system_focus`, except for a view with an owner (§6.7) |
| `set_color_scheme`, with `"color_scheme"` (§2) | `color_scheme` (`"light"` or `"dark"`) | The appearance of the client, for all views (above). Not answered, but with an `error` when the value is another |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `view_created` | `view`, `url`, `title`, `width`, `height`, `dpr`, `request` or `opener` | Answer to `create_view` (with its `request`); `url` is `about:blank`, the `state` that follows a `create_view` has the requested URL with `loading` true; a control connection, which gets no `state`, is told both by the answer (§6.7). With `opener`, the id of another view, it announces a view a page of that view opened (§3.1). `owner` is there for a view that has an owner (§6.7), `private` for a private view |
| `popup_blocked` | `view`, `url` (null when unknown) | A page tried to open a window with user activation (also middle click and "open in new tab") and the server made no view for it (§3.1); the client may offer to `create_view` with that URL, private for a private view (§3). Ladybird drops popups without user activation silently |
| `view_closed` | `view`, `reason` (`"closed"`, `"crashed"`, `"client"`) | |
| `state` | `view`, `url`, `title`, `loading`, `can_go_back`, `can_go_forward`, `zoom`, `covered`, `audible`, `muted` | Whole state, sent whenever any of it changes. Sending the whole thing keeps the client stateless. `covered` is true while the client is not to show the page (§7), `audible` while the page plays sound that the client hears (§2) or would hear had it not muted the page, and until 3 s after, and `muted` while the client has the page muted (§6); each is left out otherwise |
| `load_finished` | `view`, `url` | A load of the page is over; the `state` sent before it has the page's URL and title and `loading` false, unless another load has started. Also sent for a load that was cancelled and for one that ended on an error page, but not after `stop`, nor for a load that another one replaced |
| `crashed` | `view`, `reason` | WebContent died; the view shows Ladybird's crash page and keeps working |

### 3.1 Views opened by pages

A page opens a window with `window.open`, a link with a `target` or a middle click.
Ladybird lets it only after a user's action in the page, unless it was started with
`--allow-popups`. The server then makes a view for the window when the client's
`hello` had `"popups": true`, there are fewer than `max_views` views and the limit on
all viewports leaves room for one of the opener's size, and sends `view_created` with
`opener`, followed by `state` and a frame as for any new view. Otherwise the server
makes no view and sends `popup_blocked`. The page has its window all the same until that
message: one in the background, which nobody sees and so gets no passkey, no camera, no
microphone and no gamepad.

With `"control_popups"` (§2) that is so for the window of a view that the client is
shown. A view that no client is shown, because it is hidden (§3, §6.7) or because no
client is connected, opens a hidden view, whatever `popups` says, when the two limits
leave room for it. A client hears of that view with `view_added` (§6.7), which has
`opener`, and shows it with `set_visibility` if it wants to.

The view has the size and `dpr` of its opener until the client sends `set_viewport`,
and is private when the opener is (§3). Its `url` is `about:blank` until the page's URL is known. A client that does not want
it sends `close_view`. One action of the user lets the page open one window; a link
the user clicks with the middle button or with Ctrl opens one more.

A window whose first navigation turns out to be a download is closed again: the client
gets the first `download` of the download (§6.4), or the `error` that refuses or fails
it, with the new view's id, then `view_closed` with reason `"closed"`.

`opener` is the view the window was opened from, also when the new page cannot reach
that view's page (`noopener`, a middle click). Where the page can, the two hold
references to each other (`window.opener`, the value `window.open` returned), as in a
browser. When a page closes its window (`window.close()`), the server sends
`view_closed` with reason `"closed"`. Closing a view leaves the views it opened.

A view a page opened is a view like any other after that: `welcome.views` lists it
without `opener`, and the `popups` of a later `hello` decides only about windows opened
from then on.

## 4. Frames

### 4.1 Record layout

A frame record (kind 2) has this **44-byte header**, all little-endian, then a payload:

```
u32  seq            starts at 1 per view, increases per frame record; the client acks it
u32  view
u32  frame_width    device pixels of the whole presented frame
u32  frame_height
f64  dpr            device pixel ratio the frame was rendered at
u32  damage_x       rectangle of changed pixels within the frame
u32  damage_y
u32  damage_width
u32  damage_height
u8   encoding       0 = raw, 1 = zstd, 2 = shm, 3 = ring
u8   flags          bit 0 = full: the whole frame changed or its size changed; damage equals
                    the frame rectangle and the client must repaint everything
                    bit 1 = more: another record for the same presented frame follows
                    (banding, §4.4); the client may defer refresh until a record without it
u16  reserved       0
```

Pixels are **BGRA8888**, i.e. each pixel read as a little-endian `u32` is `0xAARRGGBB`,
which is exactly the Emacs canvas's ARGB32. Alpha is 0xFF for page content.

| encoding | payload |
| --- | --- |
| 0 raw | `damage_width * damage_height * 4` bytes: the damage rectangle, rows tightly packed |
| 1 zstd | one zstd frame, with its content size pledged in the frame header, that decompresses to the raw payload above |
| 2 shm | `u64 offset`: the whole frame lives in the current shared memory segment (§4.3) at `offset`, row stride `frame_width * 4`. The damage rectangle says what changed since the last acked frame |
| 3 ring | `u64 serial`: the view's ring (§4.5) has the picture `serial` or a newer one. The damage rectangle says what changed since the last record |

The server chooses raw over zstd for small damage rectangles (under 16 KiB) and when
the client did not offer zstd. Compression level is zstd 1 (fast).

### 4.2 Flow control

The server keeps **one frame in flight per view**. It sends a frame and waits for
`{"type":"frame_ack","view":v,"seq":n}` before sending the next. While waiting it
coalesces: it remembers the union of damage rectangles and, when the ack arrives, sends
the latest displayed frame with that union as damage.

The client acks **every** frame record it receives, including ones it could not decode,
ones for unknown views and ones it dropped as stale; otherwise the server stalls. It acks
after it has copied the pixels (or decided to drop them), not after Emacs redisplayed.
The server ignores acks whose `seq` is not the one in flight.

### 4.3 Shared memory

When `welcome.shm` is true the server announces each segment before the first frame
that uses it:

```json
{"type":"shm","view":1,"name":"/ladybird-12345-2","size":6400000}
```

`size` is the number of bytes the server uses; the mapped object may be larger (macOS
rounds it up to whole pages).

`name` is a POSIX `shm_open` name, at most 31 bytes including the slash (macOS limit).
A frame record with encoding 2 refers to the most recent `shm` message for its view.
Segments are never resized: a viewport change allocates a new segment (new generation
number in the name) and announces it; the server unlinks the previous segment after the
client acks the first frame in the new one. With shm the server writes the segment only
between an ack and the next frame record, so the client reads it only between receiving
a frame record and sending its ack. The client needs no reply to `shm`.

A client that cannot use an announced segment (the name does not open, or the object is
smaller than `size`; `fstat` reports a page-rounded size, so larger is normal: the socket was forwarded from another machine, or a sandbox
hides the segment) sends `{"type":"shm_failed","view":v}`. The server then stops using
shm for this connection, for every view, clears its one-in-flight state for that view
(the client still acks any shm frame record it received, with status irrelevant to the
server) and every view sends its next frame as a `full` frame with a stream encoding.
One `shm_failed` is enough for a connection.

The `shm` of a new view comes after its `view_created`. A view that was hidden has no
segment; it announces one before the frame it sends when it is shown. A reconnecting
client gets every segment announced again.

### 4.4 Large frames

A record holds at most 64 MiB. A raw frame larger than that (above about 4K at dpr 2)
is sent as horizontal bands: several frame records with consecutive `seq`, the same
`frame_*`/`dpr`, adjacent damage rectangles, and the `more` flag set on all but the
last. Each band is acked like any frame; the one-in-flight rule applies per band. Of the
bands of a `full` frame only the first carries the `full` flag. Zstd frames are banded
the same way, so no record decodes to more than 64 MiB.

### 4.5 Ring of pictures

With one frame in flight a page is drawn no faster than the client acknowledges, and a
client that is busy for a moment shows nothing new meanwhile. A server that lists
`"shm_ring"` in `welcome.features` gives a client that sent `"shm_ring":true` next to
`"shm":true` in its `hello` a segment that holds several pictures. The server writes each
presented frame into it without waiting for the client, and the client takes the newest
picture whenever it draws, on any thread. `shm` then has the member `ring`:

```json
{"type":"shm","view":1,"name":"/ladybird-12345-2","size":45678592,
 "ring":{"slots":3,"offset":16384,"slot_size":15220736,"stride":8192,"width":2016,"height":1858}}
```

Slot `n`, below `slots` (2 to 32), begins at byte `offset + n * slot_size` and holds a whole
frame of `width` by `height` pixels in rows that are `stride` bytes apart. `stride` is a
multiple of 256, `offset` and `slot_size` are multiples of 16384, so that a GPU can read
the slots where they are. The segment begins with two little-endian integers that both
sides read and write atomically, with sequential consistency:

| offset | | written by | |
| --- | --- | --- | --- |
| 0 | `u64 newest` | server | `serial << 8 \| slot` of the newest picture, 0 before the first. Serials begin at 1 and grow |
| 8 | `u32 busy` | client | bit `n` is set while the client reads slot `n` |

To take a picture the client loads `newest`, sets the slot's bit in `busy` and loads
`newest` again; when that has changed it clears the bit and starts over. It clears the bit
when it is done with the pixels. The server writes only into a slot that is neither the
newest nor busy, and then stores `newest`. While there is no such slot it keeps the latest
frame back and tries again soon. A client that holds one picture needs three slots.

The client maps the segment for reading and writing. A ring has one size: a frame of
another size comes with a new segment, and so does another client. Frame records with
encoding 3 follow §4.2: the server sends one when a picture was published after the last
record and that is acknowledged. They tell a client that has stopped looking at the ring
that the page draws again; a client without a drawing thread copies the damage rectangle
out of the newest picture when the record arrives. `shm_failed` (§4.3) ends rings as well.
A server that cannot make a ring for a view sends its frames in the other encodings.

## 5. Input

Coordinates are device pixels of the frame (the same space as the frame header). The
client converts from canvas coordinates.

Modifier bitmask, shared by mouse and key messages:

| bit | value | meaning | Ladybird |
| --- | --- | --- | --- |
| 0 | 1 | shift | `Mod_Shift` |
| 1 | 2 | ctrl | `Mod_Ctrl` |
| 2 | 4 | alt / option / meta | `Mod_Alt` |
| 3 | 8 | super / command | `Mod_Super` |
| 4 | 16 | keypad: the key is on the numeric keypad | `Mod_Keypad` |

Buttons: `"left"`, `"middle"`, `"right"`, `"back"`, `"forward"`.

```json
{"type":"mouse","view":1,"kind":"down","x":120,"y":340,"button":"left",
 "buttons":["left"],"modifiers":0,"clicks":1}
{"type":"mouse","view":1,"kind":"up","x":120,"y":340,"button":"left","buttons":[],
 "modifiers":0,"clicks":1}
{"type":"mouse","view":1,"kind":"move","x":121,"y":342,"buttons":[],"modifiers":0}
{"type":"mouse","view":1,"kind":"wheel","x":121,"y":342,"dx":0,"dy":80,"modifiers":0,
 "precise":true}
{"type":"mouse","view":1,"kind":"leave"}
```

`clicks` (1, 2 or 3) is sent on `down` and repeated on the matching `up`; the server
puts it in `MouseEvent::click_count`, as the Qt and terminal frontends do (Ladybird has
no separate double-click event). `buttons` is the set held after the event. Wheel
`dx`/`dy` are device pixels; positive `dy` scrolls the content down (the page moves up),
positive `dx` scrolls right. `precise` is true for touchpad pixel deltas
(`WheelDeltaPrecision::Precise`), absent or false for wheel notches. `kind:"leave"`
tells the page the pointer left the view (hover state clears).

```json
{"type":"key","view":1,"kind":"down","key":"Return","code_point":10,"modifiers":0,"repeat":false}
{"type":"key","view":1,"kind":"up","key":"Return","code_point":10,"modifiers":0}
{"type":"text","view":1,"text":"héllo"}
```

`key` is the **enumerator name** of Ladybird's `Web::UIEvents::KeyCode` without the
`Key_` prefix (`"A"`, `"Return"`, `"Escape"`, `"Left"`, `"F5"`, `"Backspace"`,
`"ExclamationPoint"`, `"Space"`…), not the UI name that `key_code_from_string` parses.
The server maps the string with a table generated from `ENUMERATE_KEY_CODES`; an unknown
name maps to `Key_Invalid`, and `Key_Invalid` with a non-zero `code_point` still types
that character. `code_point` is the Unicode scalar the key produces, 0 if none; the
special keys use what Ladybird's terminal frontend sends: Return 10, Tab 9, Backspace 8,
Escape 27, Delete 127. Emacs has no key-release events, so the client sends `up`
immediately after `down` for every key, except that a held modifier sends nothing on its
own.

`text` inserts a string as typed text through the input-method commit path, for
characters Emacs received that have no key code (non-ASCII, IME composition). `paste`
(§6) is the clipboard paste operation and fires paste events on the page.

The server answers input it has dispatched with nothing; the client does not wait.
Commands are not ordered after input events still on their way to the page: a
`request_selection` sent straight after a double click may answer with the old selection.

## 6. Navigation and page commands

| Client → server | Fields | Maps to |
| --- | --- | --- |
| `load` | `view`, `url` | `load()`; the server also accepts non-URL text and treats it as a search or hostname the way `load_from_user_input` does |
| `load_html` | `view`, `html` | `load_html()` |
| `reload` | `view`, `bypass_cache` | `reload()` |
| `stop` | `view` | `stop_loading()` |
| `history` | `view`, `delta`, and with `"control_input"` (§2) `request` and `timeout` (optional, as in §6.2) | `traverse_the_history_by_delta()`; −1 back, +1 forward. With a `request` it is answered: `done` when the step is made and the page that it leads to has loaded, as after a `click` (§6.3), and an `error` at once for a `delta` of 0 and for a step that the history does not have when the message comes |
| `zoom` | `view`, `op`: `"in"`, `"out"`, `"reset"` | |
| `toggle_force_dark`, with `"force_dark"` (§2) | `view`, `request`, `scope`: `"all"`, `"site"` | Switches force dark mode, and answers `force_dark` (below) |
| `toggle_content_blocking`, with `"content_blocking"` (§2) | `view`, `request`, `scope`: `"all"`, `"site"` | Switches content blocking, and answers `content_blocking` (below) |
| `set_muted`, with `"mute"` (§2) | `view`, `muted` | Mutes the page, or lets it be heard again. The view stays muted when its page goes to another URL and for the next client; `muted` of `state` (§3) says so. A message for the client alone, not for a control connection (§6.7) |
| `find` | `view`, `query`, `case_sensitive` | `find_in_page()`, which shows every match and darkens the page around them, and answers `find_result`; `query` empty ends the search, which leaves the current match selected and has no answer |
| `find_step` | `view`, `direction`: `"next"`, `"previous"` | Moves to another match, and answers `find_result`. After the end of a search it takes that search up again, from the selection or else from the match that the search ended at, until the next `find` with an empty `query`; the `query` of a result is empty once the search has ended. A page in another process than the one searched has no search to take up, and the `total` of the result is null |
| `edit` | `view`, `op`: `"select_all"`, `"cut"`, `"undo"`, `"redo"` | `cut` makes the server send `clipboard` with the cut text |
| `paste` | `view`, `text` | Paste `text` at the caret (Emacs owns the clipboard) |
| `request_selection` | `view`, `request` | Server answers `selection` `{view, request, text}`, or `error` when the page gives none within 30 s |
| `screenshot` | `view`, `request`, `kind`: `"visible"`, `"full"`, `"element"` (§6.3), `path` (optional, server-side) | Server saves a PNG on its machine and answers `screenshot_saved` `{view, request, path}`; `path` in the answer is authoritative (without `path`: `zweipunkt-<pid>-screenshot-<n>.png` in the directory of the default socket when the server listens there, else in `$XDG_RUNTIME_DIR`, and where there is neither or the file cannot be made there, `/tmp/zweipunkt-<pid>-screenshot-<n>-XXXXXX.png` with `XXXXXX` chosen at random; mode 0600, `<n>` counting the screenshots of the server). A hidden view without an owner (§6.7) renders while its screenshot is taken, so its page is told that it is visible for that long; no frame is sent. Waiting for a page ends in an `error` when a page of another process takes over, WebContent crashes or the view closes |
| `set_console` | `view`, `enabled` | Turns `console` messages on or off |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `cursor` | `view`, `cursor` | CSS cursor name (`"pointer"`, `"text"`, …) |
| `link_hover` | `view`, `url` (null when unhovered) | |
| `tooltip` | `view`, `text` (null when left) | |
| `favicon` | `view`, `png` (base64) | |
| `background_color` | `view`, `rgb` (`"#rrggbb"`) | For the canvas margin |
| `find_result` | `view`, `query`, `index`, `total` | `index` is the current match counted from 1, 0 without a match; `total` is null when unknown, as in the `find_result` that is sent when the view goes to another document. `query` lets the client drop stale results |
| `ime` | `view`, `enabled`, `activation`, `caret`: `{x,y,width,height}` or null | `enabled` is true while a mutable textarea, a mutable input of a type with a text field (text, search, tel, url, email, password, number), or an editable element or document has the focus; `activation` is true while the focused document has transient user activation (a key or button pressed in it or in a related frame, a hint chosen or a paste, in the last few seconds), so false for a focus moved by autofocus or a script alone. Sent after input events, paste, IME edits, a focus move, a change of whether the focused element takes text and a new active document, and not when it would repeat the last `ime` sent; to a new client and on `set_focus` true it is sent even then, with the `activation` of the last state. A focus that a key in one document moves into a cross-origin frame has no `activation` there. `caret` places the Emacs cursor / IME candidate window |
| `clipboard` | `view`, `text` | The page put text on the clipboard (cut, copy, `navigator.clipboard`); the client adds it to the kill ring |
| `console` | `view`, `level`, `text` | Page console output, when enabled. `text` has the arguments with spaces between them, a string as it is and another value as `print` (§6.2) gives it, cut at 8192 UTF-16 code units with ` ...` after them. Output from before `set_console` turned it on, which the page process kept, comes first; with `"console_messages"` (§6.8) it is what the server kept of the view and has sent to no client, and what comes while no client is connected goes to the next one after its `welcome` |
| `error` | `view`, `message`, `request` (when it answers a message that has one) | A command failed (bad URL, unknown view, unsupported in v1). With a `request` it is the answer to that message (§8), otherwise informational |
| `force_dark` | `view`, `request`, `all`, `site`, `host` | Answer to `toggle_force_dark`: what holds now. `all` is the setting for all sites, `site` that of the page's own site, left out when it has none, and `host` the site, empty for a page without one |
| `content_blocking` | `view`, `request`, `all`, `site`, `host`, `filters` | Answer to `toggle_content_blocking`: what holds now. `all` is whether the server blocks at all, `site` false when it does not for the site of the page and left out for a page without one, `host` the site, empty for a page without one, and `filters` whether any filters are loaded |

In force dark mode the server tells every page that the user prefers dark, and darkens
the picture of those that have no dark design. `toggle_force_dark` changes the settings
that `about:settings` shows as "Force dark mode", so they are kept in the profile and
hold for every view; pages that are open follow without a reload. With the scope `"all"`
it switches the setting for all sites, and a site with a setting of its own keeps that.
With `"site"` it gives the site of the page the other of what holds for the page now, or
takes its own setting away when that comes to the same; for a page without a site, as
`about:blank` or a local file, it is an `error`. A private view (§3) has settings of its
own for sites, which are not kept, over those of the profile. It is a message for the
client alone, not for a control connection (§6.7).

Content blocking keeps pages from loading what the filters of the server match, and hides
the elements that they name. `toggle_content_blocking` changes the settings that
`about:settings` shows under "Content blocking", so they are kept in the profile and hold
for every view. With the scope `"all"` it switches blocking as a whole, and downloads the
filter lists that are chosen and not there yet; `filters` is false until one is loaded. A
server that was started with `--disable-content-blocker` answers an `error`. With `"site"`
it makes the site of the page an exception or ends that. While blocking is off as a whole
this changes nothing, and the answer says that `all` is false. For a page without a site,
as `about:blank` or a local file, it is an `error`, and so it is for a private view (§3),
whose site would stay in the profile. The server does not load pages again: what one has
loaded or left out stays so until its next load, while elements that the filters hide can
change before that. It is a message for the client alone, not for a control connection
(§6.7).

### 6.1 Hints

Hints let the user activate an element of the page from the keyboard: the server puts a
short label on every element in the viewport that can be activated, the user types a
label, and the server activates that element. A server that implements them lists
`"hints"` in `welcome.features` (§2).

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `hints` | `view`, `id`, `alphabet` | Label the elements and answer `hints_list`. `id` is a non-negative integer below 2^53 chosen by the client; it names this hint session. `alphabet` is 2 to 36 distinct characters of `a`–`z` and `0`–`9`; labels are made of them. A view has one hint session; a new `hints` ends the one before it without a message |
| `hints_narrow` | `view`, `id`, `prefix` | Show only the labels that start with `prefix` (the empty string shows all). `prefix` is a string of characters of the session's alphabet, no longer than its longest label |
| `hints_end` | `view`, `id`, `activate` (an item's `index`, or null) | Remove the labels. With `activate` the server then moves the focus to the element and, unless it is a text field, clicks it (rules below) |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `hints_list` | `view`, `id`, `items`, `truncated` | `items` is an array of `{index, label, kind, text, url, x, y, width, height}` in document order. `kind` is `"link"`, `"button"`, `"input"` (what takes typed text: a mutable `textarea`, an element with `contenteditable`, a mutable `input` of a type with a text field; a read-only or disabled one is `"other"`) or `"other"`. `text` is the element's visible text or its accessible name, at most 200 characters. `url` is the absolute link target of a `"link"`, else null; it is also null for a target longer than 16 KiB. `x`, `y`, `width`, `height` are the element's rectangle relative to the viewport of the top-level document, also for an element in a frame, cut to what the viewport, its scroll containers and the frames around it show of it, in CSS pixels, which the page's zoom and the device pixel ratio scale to canvas pixels. `truncated` is true when elements were left out because there are more than 1000; they have no label |
| `hints_cancelled` | `view`, `id` | The hint session ended without `hints_end`: another document became active, WebContent crashed, the page closed its view (`hints_cancelled` comes before that `view_closed`), or the process of the top-level document did not answer in time. The labels are gone. It can arrive in place of `hints_list`. A `close_view` from the client ends the session with `view_closed` alone |

Rules:

- A candidate is an element that can be activated: `a[href]` (also an SVG `a` with
  `xlink:href`), `button`, `input` other
  than `type=hidden`, `select`, `textarea`, `summary`, `label`, an element with
  `contenteditable`, an `onclick` attribute, a `tabindex` of 0 or more, or a `role` of
  `button`, `link`, `tab`, `menuitem`, `checkbox`, `radio`, `switch` or `option`.
  Candidates come from the top-level document, from the document of every frame,
  whatever its origin, and from open and closed shadow roots. An `area` is not a
  candidate (Ladybird gives it no box), and an SVG document gets no labels.
- A candidate is listed when a click of the mouse could reach it: it is not disabled,
  neither it nor an ancestor has an opacity of 0, its box, or that around the boxes of
  what is in it when it has none (§6.3), is at least 3×3 CSS pixels,
  and at one of up to 34 points sampled over the part of it that the viewport, its
  scroll containers and every frame around it show, the page's hit test lands on it or on
  something inside it. That leaves out what is clipped, covered, moved out of view or
  made unhittable with `pointer-events`. When no point does, the parts that its scroll
  containers cut off are tried too, and its rectangle is then not cut to its scroll
  containers: what is inside an element can show where the element itself does not.
- Of two listed candidates for one thing, one is dropped: a `label` whose control is
  listed, and a candidate that is one only by `label`, `onclick`, `tabindex` or `role`
  and contains another listed candidate.
- A frame that another process hosts (a frame of another site) counts as visible when
  the hit test of the document around it, at the centre of the frame's visible part,
  lands on the frame. What covers only a part of such a frame is not noticed: an
  element under it is listed, and its label is covered with it.
- A label straddles the top left corner of the first piece of the element that shows,
  a few pixels up and left of it, inside what shows of its document.
- The documents of a page can live in several processes. Once the process of the
  top-level document has answered, the others have half a second; the frames of a
  process that takes longer are left out.
- No label is the prefix of another, so a label is complete once it is typed. The labels
  of N items are the first N of a list that starts as the characters of the alphabet:
  while it has fewer than N, the last of its shortest labels is taken out, and that label
  followed by each character of the alphabet is added at the end. With `asdf`, six items
  get `a`, `s`, `d`, `fa`, `fs` and `fd`.
- The larger an item's rectangle, the shorter its label: the labels go, in the order of
  that list, to the items by `width` × `height`, rounded to a whole number and a half to
  the even one, the largest first, and in document order where that is the same.
- The labels are part of the page's frames: the client draws nothing. They stay where
  they are in the document while the page scrolls, and elements that scroll into view
  get no label.
- `hints` with a bad `alphabet` or `id`, `hints_narrow` with a bad `prefix`, and
  `hints_narrow` or `hints_end` with an `id` that is not the view's hint session, are
  answered with `error` and change nothing. That `error` carries the `id` of the
  message it answers, and no other `error` has an `id`, so the client can end a session
  whose `hints` was refused. A `hints_narrow` or `hints_end` can cross a
  `hints_cancelled` or an empty `hints_list`; the client ignores an `error` with the
  `id` of a session it knows to be over. A `hints_end` whose `activate` is no item's index
  removes the labels and activates nothing.
- Before `hints_list` has been sent, a `hints_narrow` takes effect when the labels are
  drawn, and a `hints_end` ends the session and activates nothing.
- Activation is a mouse click at a point of the element, sent the way a click of the
  user is, so the page takes it for one. The press and the release are delivered only
  if the hit test still lands on the element when each is dispatched, in every
  document the click passes on its way into a frame. An element that moved is clicked
  where it is. One that went away or got covered since `hints_list` is not activated,
  and the server answers the `hints_end` with an `error` that carries its `id`.
- While the page shows a `dialog` (§6), nothing is activated, a text field neither, and
  the answer is such an `error`. While a script of the page waits for something else, as
  for a synchronous request, a text field is clicked like the other elements, and the
  click comes once the script is done. A click that the page has not taken after five
  seconds is not delivered any more, and the answer, which comes once the script is done,
  is such an `error`.
- A page with nothing to label gets `hints_list` with empty `items`; the hint session
  is over then and needs no `hints_end`.
- A disconnecting or replaced client ends the hint session; a reconnecting client is
  not told about it.
- The server finds the elements, makes the list and delivers the click outside the
  reach of the page's script, so a page cannot falsify the list or move the click to
  another element. The labels are elements in the page, inside a shadow root its
  script cannot open: a page can notice their host element and remove, hide or move
  it. The server checks the chosen label at activation and activates nothing when it
  is not where it was put (an `error` with the `id`). `text` and `url` are the
  page's content; the client treats them like any other strings from a page, and
  loads a `url` the user chose under the rules it has for a link the user clicked.

### 6.2 Eval

`eval` runs a script in the page and returns its value, and `complete` completes the end of
one. A server that implements them lists `"eval"` in `welcome.features` (§2).

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `eval` | `view`, `request`, `source`, `args` (optional array), `print` (optional, default false), `timeout` (optional, milliseconds) | Run `source` in the page and answer `eval_result`, or `error` with the `request` |
| `complete` | `view`, `request`, `source`, `timeout` (optional) | Answer `completions` for the name `source` ends with |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `eval_result` | `view`, `request`, `value` | `value` is the script's value as JSON, or with `print` a string |
| `completions` | `view`, `request`, `matches`, `prefix` | `matches` is an array of names in the order a console lists them, `prefix` the end of `source` that each of them replaces. Without any, `matches` is empty |

```json
{"type":"eval","view":1,"request":7,"source":"document.title"}
{"type":"eval_result","view":1,"request":7,"value":"Ladybird"}
{"type":"eval","view":1,"request":8,"source":"(sel) => document.querySelector(sel).href","args":["a.next"]}
```

Rules:

- `source` runs as a classic script of the active top-level document, with the globals of
  the page's own scripts. Its value is that of its last expression, as in a console:
  `document.title`, without a `return`. What it declares at the top level stays in the
  page, so a second `let` or `const` of a name is a syntax error.
- With `args`, `source` is an expression whose value is a function, which is called with
  the items of `args`. Nothing has to be quoted into `source` then. A key `__proto__` of
  an object in `args` sets its prototype, as in an object literal.
- A promise is awaited. `await` at the top level is a syntax error; an `async` function
  that is called can use it.
- `value` is what `JSON.stringify` makes of the value, and null where that is nothing
  (`undefined`, a function). A lone surrogate in a string becomes U+FFFD.
- With `print`, `value` is the text a console shows for the value, which says something of
  any value: `undefined`, `"a string"`, `<body>`, `Object {"a": 1, "b": Array [1, 2]}`. A
  string in it is cut at 1024 UTF-16 code units and the whole at about 8 KiB, and it shows
  only the outer levels and first items of an object.
  Making it runs none of the page's code.
- `error` answers a script that throws or whose promise is rejected, with the name and
  the message of the error it threw, or a string for another value; a syntax error; a
  value `JSON.stringify` throws for (a cycle, a BigInt), one whose JSON is longer than
  16 MiB or nested deeper than the server reads; a timeout; a crash of WebContent, another
  document becoming active and the view closing before the script is done; and a document
  that may run no scripts. A result is never cut.
- `timeout` is the time the answer may take, 30 000 unless given and brought within 1 to
  3 600 000. The server keeps it also when the page hangs. A script that takes longer is
  not stopped, its value is dropped.
- A script that waits in a dialog it opened (§7) is answered once the dialog is closed.
  A control connection is told of the dialog instead (§6.7).
- The page's error handlers and console hear of what a script throws.
- The script gives the page no user activation. Documents of frames of another origin are
  out of its reach, as they are for the page.
- `value` is the page's content, and the page can make it anything: it can replace the
  functions `source` calls. The client treats it like any other string from a page.
- `complete` completes a global, or a property of the object a chain of names and periods
  leads to. A `source` that ends in anything else, such as a string or a call, has no
  completions.

### 6.3 Elements

These act on an element that a CSS selector finds, once it is there, or that the `ref`
of a snapshot names (§6.9). A server that implements them lists `"elements"` in
`welcome.features` (§2).

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `wait_for` | `view`, `request`, `selector` or `ref`, `timeout` (optional, as in §6.2) | Wait until an element shows |
| `click` | as `wait_for`, and with `"control_pointer"` (§2) `x`, `y`, `button`, `clicks` and `modifiers` (optional, below) | Click it |
| `fill` | as `wait_for`, and `text`; `keys` (optional) | Put `text` in it in place of what it holds: a text field, or a `select`, of which only the option `text` names is then selected, or an `input` whose value a user picks, of which `text` is then the value. With `"keys":true` and `"fill_keys"` (§2) the text of a text field is typed with keys |
| `press` | `view`, `request`, `key`, `modifiers` (optional, as in §5), `selector` or `ref` (optional), `timeout` (optional) | With `"control_input"` (§2): press a key, in the element when the message names one and else where the focus is |
| `hover` | as `wait_for`, and with `"control_pointer"` `x` and `y` (optional, below) | With `"control_input"`: move the pointer over it |
| `drag` | as `wait_for`, `to`: `{selector or ref, x, y}`, and `x`, `y` and `modifiers` (optional, below) | With `"control_pointer"`: press the left button on it, move the pointer to the element of `to` and release the button there |
| `wheel` | as `wait_for`, `dx`, `dy`, and `x`, `y` and `modifiers` (optional, below) | With `"control_pointer"`: turn the wheel over it |
| `screenshot` | `view`, `request`, `kind` `"element"`, `selector` or `ref`, `path` (optional), `timeout` (optional) | Save a PNG of it and answer `screenshot_saved` (§6); `timeout` is the time to find it |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `done` | `view`, `request`, `settled` (only when false) | The `wait_for`, `click`, `fill`, `press`, `hover`, `drag` or `wheel` with this `request` is done. `"settled":false`: the page was not done with what the input began (below) |

```json
{"type":"fill","view":1,"request":9,"selector":"input[name=q]","text":"ladybird"}
{"type":"done","view":1,"request":9}
{"type":"click","view":1,"request":10,"selector":"button[type=submit]"}
{"type":"error","view":1,"request":10,"message":"nothing matches button[type=submit]"}
```

Rules:

- `selector` is looked up in the active top-level document, not in its frames or shadow
  roots. The element is the first match, in document order, that shows: it has a box that
  is not empty and is not hidden by `visibility`. An element without a box, as one with
  `display: contents`, or with an empty one, as one whose content is all positioned or
  floats, shows when something in it does that is not transparent. One whose empty box
  is hidden by `visibility` or has an `overflow` other than `visible` does not, but for
  the `html` and the `body`, whose `overflow` is that of the viewport. The boxes of what
  is in the element then stand for its own: a `click` and a `hover` go to a point of one
  of them, and a `screenshot` of the element holds them all.
- With `"elements_in_frames"` (§2) `selector` is looked up in the shadow trees of that
  document too, open and closed, and in the documents of its frames, whatever their
  origin, with their shadow trees and frames. It is matched in each document and in
  each shadow tree by itself: it matches nothing from a document into the document of
  a frame, nor from outside a shadow tree into it, so `iframe button` finds no button
  in a frame. The element is the first match that shows, where a document comes first,
  then its shadow trees, then the documents of its frames, each in the same way. A
  frame whose document another process hosts, as one of another site, comes after all
  the documents of the process of the top-level document, wherever it is in the page:
  a document of the top-level document's site in a frame of another site comes before
  the document of that frame. What is in a frame that does not show does not show. A
  process that hosts only documents of frames has half a second to answer each time
  the server looks: after that the server looks on without its documents, and, when
  it has not told which of its frames show, takes what is in them as not showing.
  One that has said that it has the element is waited for as the process of the
  top-level document is.
- With `"snapshot"` (§2) a message has `ref` in place of `selector`: the element is the
  one that the ref names, also one in a shadow root and, with `"elements_in_frames"`,
  one in the document of a frame, and the rules are those of an
  element that a selector found, so the server waits for one that does not show. A
  message with both or with neither, and a `ref` that is not one, is an `error` at
  once, and so is a ref whose element is not in a document that the view shows, as
  after the page or the frame of the element went to another: the `error` says to take
  a new snapshot. Such an element is not looked for in the next document. While a
  frame gives no answer (above), or a script of its process waits, the server cannot
  tell that, and looks on.
- The server looks until there is an element it can act on, or `timeout` is over; the
  `error` then says what was in the way: nothing matched, no match showed, the element was
  disabled, covered or read-only, it moved from under each click, a dialog (§7) or a
  script that waits held the page up, or a frame gave no answer and no other document
  had the element. It goes on in the next document when the page goes to one. A control
  connection is told of a dialog of the view sooner (§6.7).
- With `"covered_by"` (§2) the `error` of a `click` and a `hover` on a covered element names
  what lies over it, as `e7 is covered by dialog "Cookies" ref=e31, after 5000 ms`: with
  the role, the name and the `ref` of that element, written as in an outline (§6.9). The
  name is the accessible one, or else the text of an element without another in it, or a
  placeholder; one of more than 100 characters is cut and ends with `…`. What is named
  shows (above) and does not have the covered element in it. But for a modal `dialog`, an
  element without a box of its own is not named. It is, the first that there is:
  - the modal `dialog` that is open in the document, or in one around its frame;
  - the innermost dialog around what a click would hit in the middle of the element;
  - when what a click would hit is a backdrop, which fills three quarters of the width and
    of the height of the viewport and cannot be reached with the Tab key, what lies on
    it, in its middle, at its edges or at one of 25 points spread over it: a dialog, in
    the same outermost element or, on a backdrop without an element in it, anywhere; or
    else, when that outermost element has no element in it, the outermost element there
    that has one or is a frame;
  - the outermost element around what a click would hit.

  In place of an outermost element it is the frame in it that fills three quarters of its
  width and of its height, when what is hit is in that frame.

  Nothing is named where nothing lies over the element, as when the pointer goes through
  it to what it is in, and where what lies over the frame that the element is in is in a
  document that another process hosts.
- A `selector` that is none, an element `fill` cannot fill, a `select` without the option,
  a `text` that is no value of an `input` whose value a user picks, and a field that
  does not keep the focus `fill` gives it are an `error` at once. So are a crash of
  WebContent and the view closing.
- `click`, `fill`, `press` and `hover` scroll the element into view in its document
  when it is out of it. `click` and `hover` scroll each frame that it is in into view
  too. The `screenshot` of an element scrolls no document but those of the frames
  around the element, where a frame does not show it: the picture is of the place of
  its boxes in the frame.
- `click` is a press and a release of the left button at a point of the element, as those
  of a chosen hint (§6.1): the page takes them for the user's, and they are delivered only
  while the hit test lands on the element. When it lands elsewhere, because the element
  moved or got covered since the server found it, as in a page that puts in what it
  fetched, or the page has not taken all of the click after five seconds, the rest of
  the click is dropped and a press that the page has had is cancelled, so that nothing is
  clicked. The server then looks for the element again and clicks where it is then. So
  for one `click` the page can have the pointer come over the element, and a press that
  is cancelled, more than once. When `timeout` is over while such a click is on its way,
  the `error` says that the click was not over.
- The `done` of a `click` comes when the page has had the release and the tasks that it
  queued have run, and then when what the click began in the view has ended: a
  navigation, a reload or a step through the history, with the load of the page it leads
  to. So the message after a `click` on a link, on a button that submits a form and on
  one whose script sets `location`, reloads or goes back meets the next page. Not waited
  for are the load of the page that the click is in, a load in a frame or in a view that
  the click opens, and one that a script begins later, as from a timer. When `timeout`
  is over while the view loads, the `error` says that the click was made. A server that answers so lists `"click_load"` in `welcome.features` (§2); one
  that does not answers when the release reached the element, before the page has had it.
  A server that lists `"load_result"` answers a `click` that led to a page that could not
  be loaded with an `error` too, which says that the click was made (§6.7).
- A page can show the next one without a load: its script asks the network for it and
  then changes the document and the URL. So while the view shows the document that was
  clicked in, the `done` of a `click` waits for more. The page runs its tasks once more
  after the click, since a script can ask a task later. Then the requests of the view
  (§6.10) that began after the click was sent are waited for. When none of them is
  under way and no request of the view has ended in the last 100 ms, the page runs its
  tasks again, and what it has begun by then is waited for as well: another request,
  or a load, which is waited for as any other. The requests are waited for until 3 s
  after the page had the click at most, and until `timeout` is over: the `done` then
  has `"settled":false` and is no `error`, since a request need not end. Not waited
  for are a request that began before the click, and what the page does after that
  run of its tasks, as at a later frame or from a timer. Once the view shows another
  document, its load is waited for in place of all this. A `fill`, a `press`, a `history`
  with a `request`, an answer to what else a page asks (§6.7) and a `dialog_closed` that
  goes on with a wait that its dialog ended (§6.7) wait so too.
- A dialog (§7) that is open for 300 ms holds the page up, and with it what is left of
  the click: `done` comes then, and the `dialog_closed` of a control connection waits for
  the rest (§6.7). A dialog that is answered sooner, as an alert that the client shows
  without asking, leaves the click waiting. A click that misses its element after that
  `done` is told only by that `dialog_closed`.
- `fill` gives the field the focus and selects all of its text, which typing `text` then
  replaces: the page gets a `beforeinput` and an `input` of type `insertText`, but no key
  events, and `change` follows when the field loses the focus. An option is named by its
  label or else by its value, and a disabled one is not chosen; a choice that changes what
  is selected fires `input` and `change`. A field keeps what the page makes of the text,
  which can be something else. Both give the page user activation, as a click does.
- The `done` of a `fill` comes as that of a `click`: when the page has had the events and
  the tasks that they queued have run, and then when what they began in the view has
  ended, as the suggestions that a page fetches for the text, or the load that the
  choice of an option begins. What the page begins later is not waited for, as a
  request that it puts off with a timer until the typing is over. When `timeout` is
  over while the view loads, the `error` says that the field was filled.
- An `input` for a date, a month, a week, a time, a local date and time, a colour or a
  range has a value that a user picks. `fill` gives it the focus and the value that
  `text` is, written as a script reads the value: `2026-12-18`, `2026-12`, `2026-W51`,
  `09:30`, `2026-12-18T09:30`, `#ff0000`, `7`. The page gets an `input` and a `change`,
  and no key events; a date, a time or a number that the input has already fires
  none, and a colour fires them again. A colour can also be a name of CSS, as `red`;
  one with an alpha, as `transparent`, is no value. A range takes the value nearest
  to the number that its `min`, `max` and `step` allow. An empty `text` leaves an
  input for a date or a time without a value. A `text` that is no value of the input
  is an `error`; an input for a date or a time is then without a value, as if the
  user had emptied it. An input for a date or a time that is `readonly` is waited
  for, as a text field is. A text field that becomes such an input when it gets the
  focus is filled as one.
- With `"keys":true` a `fill` types the text of a text field with keys, for a field that
  a script of the page watches by its keys, as that of a date picker or an editor. The
  field gets the focus and all of its text is selected, and then each character of
  `text` is a key that goes down and up, as that of a `press` with the character: the
  page gets `keydown` and `keyup` for each, `keypress` for each up to U+FFFF, and
  `beforeinput` and `input` for one that the field takes, of which the first takes the
  place of what is selected. A line break is the key Return, which sends the form of a
  field of one line. No `text` is the key Backspace, which leaves the field empty. A
  `text` with another control character, as a tab, and a `keys` that is neither `true`
  nor `false` are an `error` at once. The keys go where the focus is: when a handler
  of the page moves it, or a line break sends a form, the keys that follow go to what
  has the focus then. The `done` comes as that of a `press`, after the last key. When
  `timeout` is over after the keys were sent, the `error` says that the text was
  typed, and the page still gets the keys that it has yet to handle. A `select` and
  an `input` whose value a user picks are filled as without `keys`. A server without
  `"fill_keys"` fills as without `keys`.
- `press` is a key that goes down and up. `key` is the name of a key as a `key` message
  has it (§5), such as `"Return"`, `"Tab"`, `"Escape"`, `"Left"` or `"F5"`, or one
  character, for the key that types it: `"a"`, `"A"`, `"/"`. Return, Tab, Backspace,
  Escape, Delete and Space get the code points that the client sends with them (§5);
  any other key with a name types nothing, and neither does a key with ctrl or super in
  `modifiers`. A `key` that is neither, the name `Invalid` and a control character that
  no key types are an `error` at once. With `selector` or `ref`
  the element gets the focus first, as for `fill`, and one that is disabled or does not
  keep the focus is an `error`. The page takes the events for the user's, as those of a
  `key` message: Return in a field sends its form, Tab moves the focus, and a handler
  of the page sees a trusted event.
- The `done` of a `press` comes as that of a `click`: when the page has handled both
  events and the tasks that they queued have run, and then when what they began in the
  view has ended, as the load of the page that a form leads to. A dialog ends the wait
  as it ends that of a `click`. When `timeout` is over after the key went down, the
  `error` says that the key was pressed.
- `hover` moves the pointer to the point of the element that a `click` would press, also
  of a disabled one, and leaves it there: the page gets the events of a pointer that
  moves there, and `:hover` matches the element until the pointer moves again, with a
  `hover`, a `click` or a `mouse` message. Its `done` comes when the handlers of the page
  have run, and waits for nothing that they begin.
- With `"control_pointer"` (§2) `x` and `y` name a place in the element of a `click`, a
  `hover`, a `drag` or a `wheel`, and in that of the `to` of a `drag`: a pixel of the
  picture that a `screenshot` of the element is, counted from 0, 0 at its top left. So a
  place that is seen in the picture is the one that is meant, at any `dpr` and zoom of
  the view. In a frame of another site that does not begin at a whole pixel, the pointer
  can be one pixel to the left of the place or above it. It goes to no other place. The
  place is scrolled into view when it is out of it, and while it is outside of the
  picture, or a click there would hit neither the element nor something in it, the
  server looks on; the `error` says how large the picture is, or what covers the place.
  One of the two without the other, and one that is not an integer from 0 on, are an
  `error` at once. Without them the server chooses a point of the element.
- With `"control_pointer"` a `click` takes `button`, which is `"left"` when it is left
  out, `"middle"` or `"right"`; `clicks`, 1 when it is left out, 2 or 3; and `modifiers`
  (§5), which are held during the click and give the page no key events. Any other value
  is an `error` at once. With `clicks` the page gets that many presses and releases, as
  of a user who clicks quickly, and a `dblclick` with the second. Each is delivered only
  while the hit test lands on the element. When a later one does not, as when the first
  closed what it was on, those that are left are dropped, nothing is clicked again, and
  the `error` says how many clicks were made, as does that of a `timeout`. When one
  opens a dialog (§7), those that are left are not made, and the answer is that of a
  `click` that opens a dialog.
- What the browser does with such a click by itself is as for a user, but for two things.
  When the page leaves a right click to the browser, or one with ctrl on macOS, no menu
  opens: the client is sent no `context_menu` (§7) for it. And a middle click where there
  is no link does not begin to scroll the page. A click that opens a link in a new tab,
  with the middle button or a modifier, has the view in `opened` (§6.7).
- `drag` looks for both elements, and presses the button once it can act on both. The
  one of `to` is looked for in the document of the first and in its shadow trees: a
  `ref` of another document is an `error` at once, and a selector that matches nothing
  there is looked for again, as any other. The two points have to be in view at the same
  time: when no scrolling does that, the `error` says so, and a larger viewport helps.
  The press is delivered only while the hit test lands on the first element, and else
  the server looks again, as for a `click`. Once the page has had the press there is no
  second try. The pointer goes in several steps straight to the point that the second
  element had before the press, and the page has handled each step before the next one
  comes. The last two are at that point, so that an element that took a `dragenter` gets
  a `dragover` too. Then the button is released, whatever is at that point by then,
  since many pages put what is dragged under the pointer or make room for it. In a frame
  of another site, something of the page around it that is over that point is an
  `error`, and the press is cancelled.
- A `drag` does what that of a user does: the page gets the pointer and mouse events,
  and from a `draggable` element, a link or an image on those of HTML drag and drop, an
  input for a range moves its thumb, and text is selected. `modifiers` (§5) are held
  from the press to the release. When `timeout` is over, or the page goes to another
  document, while the button is pressed, the press is cancelled, so that none stays
  pressed: the page gets a `pointercancel`, or the `dragend` of a drag and drop, and the
  `error` says that the drag was not over. A dialog (§7) that opens while the button is
  pressed does the same once it has held the page up for 300 ms (§6.7). One that the
  release opens is answered as one that a `click` opens.
- `wheel` is one turn of a mouse wheel over the element, with `dx` and `dy` as in §5, of
  which one can be left out; both 0 is an `error` at once. The page gets a `wheel` event,
  and when it does not cancel that, what is under the pointer scrolls, or with the
  modifier for it the zoom of the view changes.
- The `done` of a `drag` and of a `wheel` comes as that of a `click`: when the page has
  handled the release, or the `wheel` event and the scrolling that this began is over,
  and what it began in the view has ended. What this section and §6.7 say of a `click`
  and a dialog, a load, a window or a download holds for both. When `timeout` is over
  after that, the `error` says that the drag, or the turn of the wheel, was made.
- A server without `"control_pointer"` ignores the fields that it does not know (§1): it
  answers a `click` with `button` or `x` by a plain click in the element. So a client
  sends them only to a server that lists the name.
- Nothing is done to the page while one of its scripts waits: in a dialog (§7), of this
  page or of another in the same process, or for a synchronous `XMLHttpRequest`.
- A page in a hidden view is acted on too. That of a view without an owner (§6.7)
  renders only while its `screenshot` is taken (§6) and during a `drag` or a `wheel`.

### 6.4 Downloads

A server that saves what pages download lists `"downloads"` in `welcome.features` (§2)
and the downloads it has in `welcome.downloads`, one object as a `download` message has
its fields. A server without the feature refuses downloads with `error` "download
blocked: NAME".

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `download` | `id`, `view`, `url`, `name`, `path`, `status`, `received`, `total`, `resumable`, `error` | A download began or changed |
| `download_removed` | `id` | The server forgot a download |

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `pause_download` | `id` | Stop a download that is in progress and can go on later |
| `resume_download` | `id` | Go on with a paused download |
| `cancel_download` | `id` | Stop a download that is in progress or paused, and delete what it saved |
| `clear_downloads` | | Forget the downloads that are over |

```json
{"type":"download","id":3,"view":1,"url":"https://example.org/a.pdf","name":"a.pdf",
 "path":"/home/me/Downloads/a.pdf","status":"in_progress","received":65536,
 "total":1048576,"resumable":true,"error":null}
{"type":"pause_download","id":3}
```

Rules:

- A page's download is saved without asking, under the name the response suggests, in
  `hello.download_directory` or, when that is left out or null, in the Downloads folder
  of the server's user. A name that is taken there gets a number before its extension,
  `a (1).pdf`: a download replaces no file. `path` is the absolute path of the file on
  the server's machine and `name` its last component. `url` is cut to its first 4096
  bytes, which leaves out most of a `data:` URL.
- A window that a page opens and the server does not show (`popup_blocked`, §3.1)
  downloads nothing: its download is an `error` "download blocked: NAME" for the view
  that opened it.
- `download_directory` is an absolute path on the server's machine, or one that starts
  with `~/` for the home directory of the server's user. When it is no directory there,
  a download is an `error` "download failed: NAME: no directory PATH" for the view that
  started it, and nothing is saved. The directory of the last hello stays in use while
  no client is connected.
- `status` is `"in_progress"`, `"paused"`, `"completed"`, `"canceled"` or `"failed"`.
  The file is at `path` once the status is `"completed"`; until then its bytes are in a
  temporary file beside it. `received` is the number of bytes saved, `total` the number
  expected or null, `resumable` whether the server can ask for the rest later, which a
  pause needs, and `error` a text for a failed download, else null. `view` is the view
  whose page started the download, or null.
- A `download` comes when the download begins, when its status changes, and in between
  about every 100 ms while bytes come in, more often near the end of a download that
  came in parts. One may repeat the status of the one before. `id`s are not reused
  within a server process. `download_removed` follows `clear_downloads` once for every
  download that it forgot.
- `pause_download`, `resume_download` and `cancel_download` are answered with the
  `download` of the new status, or with an `error` without `view`: "TYPE needs an id"
  for a message without one, "no download N" for an `id` the server does not have,
  "download N cannot be paused", "download N is not paused" and "download N is over".
- Downloads outlive the client: the next one finds them in `welcome.downloads`. A server
  that keeps its profile also lists the paused downloads of an earlier run, which can be
  resumed, but not those of private views (§3), and the client of a server that stops
  gets no message for them.

### 6.5 Browsing history

A server that lists `"history"` in `welcome.features` (§2) records the pages its views
visit and lists them on request.

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `request_browsing_history` | `request`, `limit` | List the pages visited last, at most `limit`, from 1 to 2000 |
| `remove_browsing_history`, with `"history_removal"` (§2) | `request`, `url` | Remove the page at `url` from the history |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `browsing_history` | `request`, `entries` | The answer: an array of `{url, title}`, the page visited last first |
| `browsing_history_removed` | `request` | The page is not in the history any more, or was not in it |

```json
{"type":"request_browsing_history","request":7,"limit":1000}
{"type":"browsing_history","request":7,
 "entries":[{"url":"https://example.org/","title":"Example Domain"}]}
```

Rules:

- The history is that of the server's profile, in Ladybird's History database. A page is
  recorded as the Ladybird app records one that a link led to, also one that `load` or
  `create_view` loads: under its URL without the fragment and without a user name and a
  password, once it has finished loading or has a title or a favicon, whichever comes
  first, and its title again when that changes. A window that the server does not show
  (`popup_blocked`, §3.1) records nothing, and neither does a private view (§3). Only
  pages of `http`, `https` and `file` URLs are listed. Clearing the history in
  `about:settings` of a view clears the server's, and `about:history` lists it and
  removes single pages and those of a site, but does neither in a private view or in
  one with an owner (§6.7).
- A server run with `--disable-sql-database` records nothing and lists nothing. A
  server whose History database cannot be opened or is from a newer Ladybird keeps its
  history in memory until it exits.
- `title` is null for a page without one and is cut to its first 1024 bytes. A page
  whose URL is longer than 4096 bytes is left out, so `entries` may hold fewer than
  `limit` even when there are more.
- The answer is an `error` without `view` that carries the `request`:
  "request_browsing_history needs a request" without one and
  "request_browsing_history needs a limit from 1 to 2000" without such a `limit`.
- `remove_browsing_history` is a message for the client alone, not for a control
  connection (§6.7). Without a `url` that parses, its answer is the `error`
  "remove_browsing_history needs a url", without `view`.

### 6.6 Page source

A server that lists `"source"` in `welcome.features` (§2) answers with the source of a
page.

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `request_source` | `view`, `request`, `timeout` (optional, as in §6.2) | Answer `source` |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `source` | `view`, `request`, `text` | The source of the active top-level document |

`text` is the source as the parser got it, decoded, with its line ends as they were, and
without what scripts changed since. It is empty until the parser has taken in the whole
document. Documents of HTML, XML (such as SVG images) and text (such as plain text, JSON,
CSS and JavaScript) have one; that of a PDF is the markup of the viewer that shows it.
For other images, audio and video `text` is empty, and up to the release 0.2.0 of
zweipunkt also for documents of text. A source is never cut: one that is longer than
16 MiB of UTF-8, or whose message would not fit a record, is an `error`, as are a
timeout, a crash, another document becoming active and the view closing before the
answer.

### 6.7 Control connections

A program that drives pages without showing them, such as an agent, opens a **control
connection**: it leaves the client connected, gets no frames and no messages but the
answers to its own, and there can be several. A server on a socket takes them and lists
`"control"` in `welcome.features` (§2).

The first message is `control_hello`; a server that does not know it rejects it and
keeps its client (§8). Its `client` (optional) names the program for the log of the
server, and with `"control_own_views"` (§2) for the views that it makes; `views`
(optional) is `"own"` for a connection that is to have those views only (below). A
later `control_hello` on the connection is answered with `welcome` and changes neither.

```json
{"type":"control_hello","protocol":1,"client":"my-agent"}
{"type":"welcome","protocol":1,"server":"zweipunkt 0.1.0 (Ladybird 3056c211b1f, 2026-12-19)",
 "log":"/run/user/1000/zweipunkt-12345.log",
 "host":{"hostname":"devbox","platform":"linux"},
 "features":["hints","eval","elements","downloads","history","source","control","click_load","load_result","answer_state","console_messages","console_load_errors","snapshot","control_popups","control_input","control_own_views","shut_down","control_pickers","control_downloads","elements_in_frames","network_requests","fill_keys","covered_by","private_views","control_pointer","network_documents","control_media_features","color_scheme","force_dark","content_blocking","authentication","shm_ring","audio","history_removal","mute","observe"],"max_views":16}
{"type":"request_views","request":1}
{"type":"views","request":1,
 "views":[{"view":1,"url":"https://…","title":"…","loading":false,"can_go_back":true,
           "can_go_forward":false,"zoom":1.0,"width":1600,"height":1000,"dpr":2.0,
           "visible":true,"opener":null,"owner":null,"dialog":null}]}
```

Every message after that has a `request` and is answered once, on the connection it came
from; one without is an `error` without a `request`. These are the messages a control connection can send; any other is an `error`:

| Message | Answer |
| --- | --- |
| `request_views` `{request}` | `views` `{request, views}`: the views as `welcome` lists them, with `visible`, whether the client shows the view, with `"control_popups"` (§2) `opener`, the view whose page opened it (§3.1) or null, which may be closed by now, with `"control_own_views"` (§2) `owner` (below), `dialog`, the open `dialog` message of its page (§7) or null, with `"control_pickers"` (§2) `pickers` when its page asks anything else (below), with `"control_downloads"` (§2) `downloads` when there is one to tell of (below), how the load of its page ended (below): `status` or `load_error`, and `errors` (below) |
| `request_downloads` `{request}`, with `"control_downloads"` (§2) | `downloads` `{request, downloads}`: the downloads that the server has, each as a `download` message has its fields (§6.4); for a connection that has its own views only (below), those that a view of its name began |
| `create_view` (§3) | `view_created`, which has the URL that the view loads as `url`, and `loading` true when that began a load |
| `close_view`, `load`, `load_html`, `reload`, `stop` (§3, §6) | `done` `{view, request}` once the server has done it, for a `load` once the load has begun |
| `wait_for_load` `{view, request, timeout}` | `done` once the view loads nothing, at once when it does not; a navigation is a load from its start, also while the page is asked whether it may be left, and so are a reload and a step through the history. An `error` when a dialog (§7) holds the page up meanwhile (§6.3), and when the page could not be loaded (below); the `done` has the `status` of a page that has one. `timeout` is optional, as in §6.2 |
| `eval` (§6.2), `click`, `fill`, `press`, `hover`, `wait_for` (§6.3), `history` (§6), `screenshot`, `request_selection` (§6), `request_source` (§6.6), `request_console` (§6.8), `request_snapshot` (§6.9), `request_network` (§6.10), `request_browsing_history` (§6.5), and with `"control_pointer"` (§2) `drag` and `wheel` (§6.3) | as for the client, but for a dialog in the way (below) |
| `set_viewport` `{view, request, width, height, dpr}` (§3), with `"control_input"` (§2) | `done` with the `width`, `height` and `dpr` that the view took, which are within the limits of §3. An `error` for a view that the client is shown, whose size is the client's, for a `dpr` out of range, and when the other views take all the pixels that the server renders (§3) |
| `set_media_features` `{view, request, color_scheme, contrast, reduced_motion}`, with `"control_media_features"` (§2) | `done` with the three as they are now set, null for one that is not (below). An `error`, which changes nothing, for a view without an owner, for a value that is none of those below, and for a message with none of the three |
| `request_cookies` `{view, request}` and `set_cookies` `{view, request, cookies}`, with `"control_cookies"` (§2) | `cookies` and `done` (§6.11) |
| `dialog_closed` (§7), with `timeout` (optional, as in §6.2) | `done` once the page has gone on (below). An `error` at once when the page has no dialog with the `id`, and when `timeout` is not a number, which leaves the dialog open |
| `select_closed`, `file_picker_closed`, `color_picker_closed`, `date_picker_closed`, `permission_closed`, `external_url_closed` (§7), with `"control_pickers"` (§2) and with `timeout` (optional, as in §6.2) | `done` once the page has taken the answer and has loaded what that led to (below). An `error` at once, which leaves open what the page asks, when the page asks nothing of that kind with the `id`, when `timeout` is not a number, and for a `file_picker_closed` with a path that cannot be read |
| `shut_down` `{request}`, with `"shut_down"` (§2) | `done` `{request}`, after which the server ends (below). An `error` for a connection that has its own views only (below) |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `view_added` | as `view_created` (§3), without `request`; `opener` for a view that a page opened (§3.1) | A control connection made a view, or a view that the client is not shown opened one. Its `state` follows |

Rules:

- A view that a control connection makes is hidden, and `view_added` tells the client of
  it, which shows it with `set_visibility` if it wants to. All views are there for the
  client and for a control connection, whoever made them, unless the connection asked
  for its own (below): `load` in a view the client shows changes what its user sees, and
  `close_view` closes it, with `view_closed` for the client.
- With `"control_own_views"` (§2) a view that the `create_view` of a control connection
  made has an **owner**: the `client` of the `control_hello` of that connection, the
  empty string when that named none. A view that a page opened (§3.1) has the owner of
  the view whose page opened it. `request_views` gives the owner as `owner`, which is
  null for every other view. `view_added`, `view_created` and the views in `welcome` have
  `owner` too, and leave it out for a view without one; release 0.1.0 of zweipunkt gives
  it in the answer to `request_views` alone.
- The page of a view with an owner is not told that the view is hidden: its
  `document.visibilityState` is `visible` and it renders, whether a client shows the
  view or not and with no client too, so that its animation frames, its observers and
  its timers run as those of a page in a window do. For such a view `set_visibility`
  decides only whether the client is sent its frames, and `visible` in `views` says
  that. While no client shows the view, its page gets no passkey, and a grant for the
  camera or the microphone does not count for the view. The server decides capture
  for a process: such a page can capture while a page of its process may, which is
  one of a window that it opened, or of the one that opened it, in a view that a
  client shows.
- With `"observe"` (§2) the page of a view with an owner is not told that it lost the focus
  either: a `set_focus` with `focused` false changes nothing for such a view.
- With `"observe"` a client can show a view with an owner and leave its page to the program:
  it **observes** the view when it sends `"observe":true` in the `set_visibility` that shows
  it. It gets the frames and the sound of the page, and `visible` in `views` is true. For the
  following the view counts as one that no client shows: a `set_viewport` of a control
  connection is done, what the page asks beside a dialog is not sent to the client, a window
  that the page opens is a hidden view (§3.1), and the page gets no passkey, no camera and no
  microphone. The next `set_visibility` says anew whether the client observes the view; with
  one that says no, the client is sent what is open then. The server does not refuse the
  input of a client that observes: the client sends none.
- A `control_hello` with `"views":"own"` keeps its connection to the views whose owner
  is its `client`, the empty string for one without. `request_views` lists those. A
  message for another view is the
  `error` `unknown view` that one for a view that is not there gets, without the state
  of the view, and `request_browsing_history` and `shut_down` are an `error`. A connection that comes
  later under the same name has the same views. This keeps a program from pages that it
  did not open; it is no boundary, as whatever can connect can do so as the client or
  under any name.
- The client hears of what a control connection does only through the messages it gets
  anyway, such as `state`.
- With `"control_popups"` (§2) the `done` of a `click`, a `fill`, a `press`, a `history`
  and a `dialog_closed` tells of the windows that the page asked for (§3.1) between the
  click, the fill, the key, the step or the answer to the dialog, and the `done`:
  `opened` has the views that it opened, in their order,
  and `popup_blocked` says why the last window that got no view got none: the client
  takes no windows, the server has `max_views` views, or the viewports leave no room.
  Neither is there when the page asked for none, and an `error` has neither. A window
  that the page opens later by itself is in `request_views`, with its `opener`, and so
  is one of a message that ended with an `error`. Two messages that wait for one page
  at that time both tell of its windows.
- A view that a page opened counts toward `max_views` until it is closed. One whose
  first navigation is a download is closed again (§3.1), and its download is told with
  those of the page that opened it (below).
- A dialog (§7) is sent to the client as ever. The first answer counts: one from a
  control connection withdraws the dialog from the client with `request_cancelled`.
- With `"control_pickers"` (§2), what a page asks beside a dialog is for a control
  connection to see and to answer: a `select`, a `file_picker`, a `color_picker`, a
  `date_picker`, a `permission` and an `external_url` (§7). `pickers` of the view in
  `views`, and of an answer that tells how the view is (below), lists the messages of
  those that are open, oldest first, as the client gets them; it is left out when there
  is none. A page has one `select`, `file_picker`, `color_picker` or `date_picker` open
  at a time: a `click` that would open another while one is open opens nothing. The
  answer is the message that the client answers with (§7), and the first answer counts:
  one from a control connection withdraws the request from the client with
  `request_cancelled`. Its `done` comes when the page has run what the answer queued,
  as the `change` of an input that got its files, and has loaded the page that this led
  to, as a `click` waits (§6.3).

  ```json
  {"type":"click","view":1,"request":7,"selector":"input[type=file]"}
  {"type":"done","view":1,"request":7,"url":"https://…","title":"…","loading":false,"dialog":null,
   "pickers":[{"type":"file_picker","view":1,"id":12,"multiple":false,"accept":[".png"],"directory":null}],
   "status":200,"errors":0}
  {"type":"file_picker_closed","view":1,"request":8,"id":12,"paths":["/home/ada/logo.png"]}
  {"type":"done","view":1,"request":8,"url":"https://…","title":"…","loading":false,"dialog":null,"status":200,"errors":0}
  ```
- `set_media_features` sets what the page of a view with an owner is told that the user
  prefers, whether the client shows the view or not:

  | Field | Media feature | Values |
  | --- | --- | --- |
  | `color_scheme` | `prefers-color-scheme` | `"light"`, `"dark"` |
  | `contrast` | `prefers-contrast` | `"more"`, `"less"`, `"no-preference"` |
  | `reduced_motion` | `prefers-reduced-motion` | `"reduce"`, `"no-preference"` |

  null unsets one, so that the setting of the server holds, as it does in a new view. A
  field that is left out stays as it is. What is set holds for the view and all its
  frames until it is set again or the view is closed: also for the pages that it loads
  later, and when the setting of the server changes. A view that its page opens (§3.1)
  begins with what is set for its opener, but the script that opens it may not find that
  in its empty document at once.

  `color_scheme` also chooses among the schemes that a page lists in the CSS property
  `color-scheme`, and with that its default colours and form controls. It changes nothing
  for a page that the settings of the server force dark, which is told `dark`, nor for
  the browser's own pages, as `about:settings`.

  After the `done` the style sheets of the view and a `matchMedia` that is called go by
  the new values. The `change` event of a `matchMedia`, and `matches` of one that the
  page called before, follow with the next frame of the document. A `visible`
  `screenshot` of a view that the client shows is of the last frame that the server has,
  which can be from before the change; so can a frame that another process hosts be in
  any `screenshot`.
- The client is not asked what the page of a view with an owner asks beside a dialog
  while it does not show the view: that came of what a program did there, and the
  program answers it. When the client comes to show the view, it is sent what is open
  then. What the page of any other view asks, the client is asked at once.
- A document that takes the place of another in a view ends the `select`, the
  `file_picker`, the `color_picker` and the `date_picker` of that one (§7): the page
  can open one in the new document.
- With `"control_downloads"` (§2), a control connection is told of the downloads of a
  view (§6.4), which are saved where that section says. `downloads` of a view in
  `request_views`, and of an answer that tells how a view is (below), has the
  downloads whose `view` it is, and those of a window that its page opened and that
  closed for its download (§3.1), each as a `download` message has its fields: every
  one that is in progress or paused, and one that is over until an answer has told so.
  That answer is the first one after the download is over that tells a control
  connection how the view is, whichever connection that is; `request_views` does not
  count as one. `downloads` is left out when there is none. `request_downloads` lists
  the downloads whatever was told of them, and it alone has one without a `view`. A
  download that is refused or cannot be saved (§6.4) is an `error` for the client, and
  a control connection is told nothing of it.

  A `click`, a `fill`, a `press`, a `history`, a `dialog_closed`, an answer to what else a
  page asks (above) and a `wait_for_load`, when a control connection sent them, also
  wait for the downloads that began in the view since the click, the fill, the key, the
  step or the answer, or since the `wait_for_load` came, while those are in progress:
  nothing waits for a paused one. Their `done` so has in `downloads` how each ended, and with
  `"completed"` the file is at `path`. It has not when a dialog that holds the page up
  ended the wait (§6.3), which leaves the download in progress, and when another
  answer told first how the download ended. A dialog does not end a wait that is for
  a download alone. When the time of the message is over first, the `error` is "the
  click was made, but the download of NAME was not over after N ms", with what the
  message did in place of the click, and for a `wait_for_load` "the download of NAME
  was not over after N ms"; the download goes on, and the answers after that have it
  until it is over. A download that begins after the `done`, as that of a link with
  the `download` attribute can, is in an answer that is sent after it began.

  ```json
  {"type":"click","view":1,"request":9,"selector":"#export"}
  {"type":"done","view":1,"request":9,"url":"https://…","title":"…","loading":false,"dialog":null,
   "status":200,"errors":0,
   "downloads":[{"id":3,"view":1,"url":"https://…/report.csv","name":"report.csv","path":"/home/me/Downloads/report.csv",
                 "status":"completed","received":5120,"total":5120,"resumable":false,"error":null}]}
  ```
- When a control connection ends, what it waits for is dropped: a `click` whose element
  has not shown does not happen. Its views stay. The client coming and going changes
  nothing for it.
- The `done` of a `dialog_closed` waits for what the dialog held up. For a dialog that
  ended the wait of a `click` (§6.3) that is the rest of it: until the page has had the
  click, and then until what the click began has ended. For a `beforeunload` dialog it
  is the navigation, reload or step through the history that asked: until the view loads
  nothing, which is when the next page has loaded or the page has stayed. So the message after it
  meets the page that the script behind the dialog led to. Another dialog that holds the
  page up ends the wait with `done`, and its `dialog_closed` waits for the rest. An
  `error` says that the dialog was closed, and what did not happen: the click missed its
  element, or `timeout` was over. The `done` of any other dialog comes at once.
- Nothing waits when the client answers the dialog: the message after a `click` that was
  answered because of the dialog can then meet the page before its script has gone on.
- A page asks whether it may be left only in a view that the client shows.
- A `wait_for_load` waits for the load that a `load` began and for one that the script
  of an `eval` began before its answer. A load that a page begins later by itself, from a
  timer or after a fetch, may begin after the answer to the message that led to it, so
  `wait_for_load` behind that can find nothing to wait for; `wait_for` an element of the
  next page does.
- A page that could not be loaded is the browser's error page: what was asked for could
  not be fetched, as with no connection, an unknown host, a missing file or a
  certificate that is not trusted, or its server answered an error status without a
  body. A `wait_for_load` is then an `error` whose `message` ends with the reason, also
  later, for as long as the view shows that page, and so is a `click`, a `fill`, a
  `press`, a `history` or a `dialog_closed` that waited for the load. `request_views` has
  the reason as `load_error`. Any other page was made from a response, and its `status`
  is the HTTP status of that, 200 where the scheme has none, as for a file and for the
  page of a `load_html`: a page with the status 404 that the server gave a body is a page that
  loaded. A view that has loaded nothing has neither, and neither has the page that a
  `javascript:` URL made. Both are those of the page that the view shows: a load that
  makes no page, as a download, an answer with the status 204 or a load that was
  stopped, leaves them as they were. A server that tells all this lists `"load_result"`
  in `welcome.features` (§2).
- An answer with the `view` of a view that is open tells how that view is when the
  answer is sent, in place of the `state` that the client gets: `url`, `title` and
  `loading` as in `state` (§3), `dialog`, `pickers` and `downloads` as in `request_views`, `status` or
  `load_error` as there, and with `"console_messages"` `errors`, how many console
  messages of the level `error` the view has had (§6.8). An `error` has them too. The
  answer to a `close_view` and one about a view that is not there have none, and
  neither has an answer that would be too long for a record with them. After a `load`, `url` is the new one at once, while
  `status` and `load_error` are those of the page that the view shows until the next
  one is there: with `loading` true they can be of another page than `url`. `errors`
  only grows, so one that is higher than in the answer before tells that the page ran
  into an error meanwhile: one that a script threw while the page had a `click` is
  counted in the answer to the `click`, and one from a timer or a rejected promise in a
  later answer. A server that answers so lists `"answer_state"` in `welcome.features`
  (§2); the answers to the client are the same with it and without.

  ```json
  {"type":"click","view":1,"request":7,"selector":"#delete"}
  {"type":"done","view":1,"request":7,"url":"https://…","title":"…","loading":false,
   "dialog":{"type":"dialog","view":1,"id":12,"kind":"confirm","message":"Sure?","default":null,"origin":"https://…"},
   "status":200,"errors":0}
  {"type":"eval","view":1,"request":8,"source":"document.title"}
  {"type":"error","view":1,"request":8,"message":"a dialog holds the page up; dialog_closed answers it",
   "url":"https://…","title":"…","loading":false,"dialog":{…},"status":200,"errors":0}
  ```
- A dialog of the view that holds its page up (§6.3) is in the way of what needs a script
  of the page or a new picture of it: an `eval`, a `click`, a `fill`, a `press`, a
  `hover`, a `wait_for`, a `request_snapshot`, and a `screenshot` other than a `visible`
  one of a view that the client shows. With `"answer_state"` they are an `error` whose
  `message` names `dialog_closed`, in place of the wait: at once for one that comes while
  the dialog holds the page up, and for one that still waits when the dialog comes to hold
  the page up, 300 ms after it opened, then. So it is for the `eval` whose script opened
  the dialog: the script goes on when the dialog is answered, and its value is dropped. A
  `fill` or a `hover` whose handlers opened it goes on then too, where the `dialog_closed`
  waits for what the `fill` begins, and a `press` or a `fill` with keys that opened it
  when its element got the focus sends no key. A `click` that the page has had, a `press`
  whose key went down and a `fill` whose events the page has handled are answered `done`
  instead (§6.3), and a dialog that is answered within the 300 ms is in the way of
  nothing. `request_source`, `request_selection`, `request_console`, `request_network`,
  `set_media_features`, `request_cookies`, `set_cookies` and the messages of the first
  rows of the table are answered as ever. What the client sends waits for the dialog as §6.2 and §6.3 say, since its user
  answers it. A dialog of another view whose page is in the same process holds the page
  up as well (§6.3), and what it is in the way of waits as it does for the client.
- A `shut_down` ends the server as a signal to its process does: its views close, the
  stream of the client and of every control connection ends, and it listens no more. A
  socket that systemd or launchd made for the server (§1) is still there, and the next
  connection to it starts a server again. That is for everybody who uses the server, so
  a connection that has its own views only cannot do it. The client reads the end of
  its stream with no `replaced` before it. What the server has not written to a
  connection by then is not written, which can be the `done`: the end of the stream
  behind a `shut_down` tells the same. What a connection sends behind a `shut_down` may
  still be done and answered.
- A server has up to 16 control connections.
- The client can send `request_views` and `wait_for_load` too.

### 6.8 Console messages

A server that lists `"console_messages"` in `welcome.features` (§2) keeps what the
consoles of the pages of a view output, whether anyone asked or not, and answers with
it. That is for a control connection (§6.7), which gets no `console` messages (§6), and
the client can ask too.

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `request_console` | `view`, `request`, `since` (optional), `limit` (optional, 100) | Answer `console_messages` |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `console_messages` | `view`, `request`, `messages`, `next`, `total`, `dropped` | Console messages of the view, the oldest first |

```json
{"type":"request_console","view":1,"request":9,"since":41}
{"type":"console_messages","view":1,"request":9,"next":43,"total":2,"dropped":0,
 "messages":[{"level":"log","text":"saving Object {\"id\": 7}","time":1797538492713},
             {"level":"error","text":"TypeError: 'save' is not a function","time":1797538492716,
              "file":"https://…/app.js","line":120,"column":9}]}
```

A message has these fields:

| Field | Meaning |
| --- | --- |
| `level` | `"error"` for `console.error`, a `console.assert` that failed, an error that no script caught, also in the script of an `eval` (§6.2), a promise whose rejection none handled, and a resource that the page did not get (below); `"warn"`, `"info"`, `"debug"` and `"trace"` for the functions of `console` of these names; `"log"` for the other output of `console` |
| `text` | As in `console` (§6); for an error that was thrown its name and message, as in `ReferenceError: 'x' is not defined`, for `console.trace` its label, and for a resource that the page did not get the method and the URL of the request and how it ended, as in `GET https://…/app.js 404 (Not Found)` and `GET https://…/app.js failed: Unable to connect` |
| `time` | When the page output it, in milliseconds since 1970-01-01 00:00 UTC |
| `url` | The URL of the page that the view showed then, at most its first 2048 bytes. Left out when that is the `url` that the view has now, as its `state` (§3) and an answer to a control connection (§6.7) tell it |
| `file`, `line`, `column` | Where the script was: for an error that was thrown where it was made, and for `console.trace` where it was called. `file` is the URL of the script, at most its first 2048 bytes, and `(eval)` for the script of an `eval`. Left out for the other output of `console`, for a script without a name, as that of an `onclick` attribute, and for a syntax error, which has its line and column in `text` |

Rules:

- The messages are those of the page of the view and of its frames in the same
  process, from when the view was made. They stay when the view shows another page, so
  an error that a page ran into before it went on to the next is not lost. The
  `about:blank` of a view that has loaded nothing has no console.
- The server keeps the latest 1000 messages of a view, and fewer when their `text`,
  `url` and `file` come to more than 4 MiB.
- The messages of a view are numbered from 1 in the order they came. `since` is such a
  number: the answer is about the messages after it, about all without it. `next` is
  the number of the latest message of the view, 0 when it has had none; as the `since`
  of the next `request_console` it gives what came in between.
- `total` is how many messages after `since` the server has, and `dropped` how many
  it no longer has. `messages` has the latest `limit` of the `total`.
- `since` and `limit` are whole numbers, `limit` at least 1; anything else is an
  `error`.
- What `set_console` (§6) turns on and off is only whether the client gets `console`
  messages.
- A server that lists `"console_load_errors"` in `welcome.features` (§2) makes a
  message of a request of the page that failed: one that got an answer with a status
  of 400 or more, no answer, or an answer that broke off. That is for a script, a
  style sheet, an image and the like that an element asks for, and for what a script
  asks for, as with `fetch`. `text` has the method and the URL of the request, at most
  their first 2048 bytes, and how it ended: the status, with its reason in parentheses
  when the answer has one, or `failed:` and why. After a redirect the URL is the one
  that it led to. The client gets the message as a `console` message too. A message
  for what the load of a page waits for, as the script, the style sheet or the image
  of an element, comes before the load ends, so the `errors` of the answer to
  `wait_for_load` counts it.
- No message is made of a request that the page gave up, as with `abort()`; of one
  that did not go to the network: one that the server did not let the page make, as
  to a blocked port, one that a service worker or the memory cache of the page
  answered, as that cache can for a failed answer that it may keep, and one for a
  `file:` URL; and of the load of the page of the view or of a frame: how that of the
  view ended is its `status` or `load_error` (§6.7).

### 6.9 Snapshots

A server that lists `"snapshot"` in `welcome.features` (§2) answers with an outline of
a page as it is now: what its accessibility tree has, a line for each element and each
piece of text, and for each element a `ref` that the messages of §6.3 take in place of
a selector. That is how a control connection (§6.7) sees what is on a page and names
what it acts on; the client can ask too.

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `request_snapshot` | `view`, `request`, `selector` or `ref` (optional), `offset` (optional, 0), `limit` (optional, 16000), `timeout` (optional, as in §6.2) | Answer `snapshot` |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `snapshot` | `view`, `request`, `text`, `total`, `next` (optional), `covered_by` (optional) | The outline, or a part of it |

```json
{"type":"request_snapshot","view":1,"request":4}
{"type":"snapshot","view":1,"request":4,"total":495,"text":"banner ref=e1\n  link \"Home\" ref=e2 url=\"/\"\nmain ref=e3\n  …"}
{"type":"fill","view":1,"request":5,"ref":"e7","text":"Ada"}
{"type":"click","view":1,"request":6,"ref":"e12"}
```

`text` of that answer, as it reads:

```
banner ref=e1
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
    link "Register" ref=e14 url="https://accounts.example.org/new"
```

A line is an element or text, and what is in an element follows it, two spaces further
in. The line of an element has, with a space between them:

| Part | Meaning |
| --- | --- |
| role | The ARIA role of the element, as `link`, `button`, `textbox`, `heading` or `generic`; `iframe` for a frame. For an element without a role the name of its tag, or `element` when that is `text` or has more in it than the letters `a` to `z`, digits and `-`; for an `input` without a role its type, as `password` and `file` |
| name | In quotes, the accessible name of the element when it has one; else the text in it, when text is all that is in it; else, for an `input` and a `textarea`, its placeholder |
| `ref=` | The ref of the element: `e` and a number |
| `level=` | The level of a heading, or the `aria-level` of an item of a tree, a row or an item of a list |
| `url=` | In quotes, where a link leads: the whole URL, or without its origin when that is the page's, as `"/about"`, or only its fragment when it leads into the document of the page, as `"#top"` |
| `value=` | What a field holds, in quotes, which for a password is a `●` for each character; for another `input` without a role its `value` as a script reads it, as `"09:30"` for a time and `C:\fakepath\` with the name of the first file for files; for a slider, a spin button, a progress bar and a meter their number, without quotes |
| states | Of `checked`, `mixed`, `pressed`, `expanded`, `collapsed`, `selected`, `focused`, `disabled`, `editable`, `readonly`, `required` and `invalid` those that hold, in this order |

The line of text is `text` and the text in quotes. In quotes a `"` and a `\` have a `\`
before them, a run of whitespace and control characters is one space, with none at
either end, and a surrogate without its pair is U+FFFD. Whitespace and control
characters are U+0000 to U+0020, U+007F to U+00A0, U+2028 and U+2029. So what a page
names an element, writes as text or links to puts no line into the outline: a line ends
with U+000A, and nothing else in the outline ends one.

Rules:

- The outline is that of the active top-level document. With `selector` or `ref` it
  is that of the element that they find: the line of that element, and below it what
  is in it. The element has its line also where the outline of the page has none for
  it, and its `ref` names it as any other: the first word is `generic` for a `div`
  without a role, and `none` for an image with an empty `alt`. Of an element with
  `aria-hidden`, or in one with it, the outline is empty. The rules for finding the
  element are those of §6.3: the server looks until the element shows or `timeout` is
  over.
- Not in the outline is what the accessibility tree leaves out: what is not rendered,
  as with `display: none`, `visibility: hidden`, the `hidden` attribute, in a `details`
  that is closed and in a `dialog` that is not open; what has `aria-hidden`; an image
  with an empty `alt`; an `input` of the type `hidden`. What is rendered where no one
  sees it is in the outline: out of the viewport, clipped, or with an opacity of 0.
- The tree has no element without a role and without an ARIA attribute either, unless
  it has the focus: what is in it is listed in its place. Of these the outline lists,
  unless the rule above leaves them out: a `canvas`, a `video`, an `audio` and an
  `input`, as one for a time, a date or files; and an element of a tag that HTML does
  not have, or of one with a `-` in its name, that can have the focus, has an `onclick`
  attribute or has the cursor of the next rule. An `audio` without `controls` is not
  rendered.
- An element of the role `generic` without a name is not listed, as most `div` and
  `span`: what is in it is listed in its place. One that a user acts on is listed: it
  has a state, can have the focus, has an `onclick` attribute, or has the `cursor`
  keyword `pointer` of CSS and a box, where the element that it is in has another
  keyword: so a page tells of an element that only a script makes one to click. An
  element that only holds others, as a `paragraph`, a `row` or a `listitem`, is not
  listed when it has no name and nothing in it is listed.
- Text is listed where the line of the element it is in does not have it, as the name
  or the value. Pieces of text side by side in a line of the page are one line of the
  outline. A `row`, a cell and a header of a table have no name when an element in
  them is listed.
- What is in a shadow root is in the outline, in the place of its host's content. A
  frame is one line, without its document.
- With `"elements_in_frames"` (§2) the outline of the document of a frame follows the
  line of the frame, two spaces further in, as what is in an element does, whatever
  the origin of the document:

  ```
  iframe "Payment" ref=e20
    textbox "Card number" ref=e21 editable
  ```

  A link in it has its whole URL. A frame stays one line when its document has
  nothing to list, and when another process hosts the document and gives no outline,
  as while a script of it waits (§6.3), or none within half a second of being asked,
  as while a script keeps it busy, or `timeout` is over before it was asked. The
  outline is then what there is. Those processes are asked one after another. The refs
  of the elements in frames are of the view as the others are.
- Every line of an element has a ref. An element keeps its ref from one snapshot to the
  next while the view shows its document, and a view gives no ref a second time: the
  ref of an element that has left the document, and one from a document that the view
  no longer shows, name nothing (§6.3). The refs of two views are not told apart: a ref
  names an element of the view that the message names.
- `text` is cut: it begins `offset` bytes into the UTF-8 of the outline and has at most
  `limit` bytes of it, and never more than 16 MiB. It ends with a whole line, without
  the line end, unless one line alone is longer: that is cut between two characters,
  and a `limit` below the length of a character gives that character. `total` is how
  many bytes the outline has. `next` is there when the outline goes on after `text`: the `offset` of the rest.
  The outline is made anew for each message, so after a change of the page the rest
  may not join what came before.
- With `"covered_by"` (§2) the answer with the outline of a page, in each part of it, has
  `covered_by` when something lies over the page, as a consent message does: it names
  that as the `error` for a covered element does (§6.3), as `dialog "Cookies" ref=e31`,
  since nothing in the outline tells of it. That is when a modal `dialog` is open in the
  top-level document; or when each of nine points, spread over the viewport, is in an
  element of that document that is in the top layer or has the `position` `fixed` of
  CSS, and one of these lies over an element that can have the focus, is in none of them
  and could be seen without them. What lies over a part of the viewport is not told.
- `offset` and `limit` are whole numbers, `limit` at least 1; anything else is an
  `error`, as are a `selector` that is no string, and what is an `error` in §6.3.
- The outline is not made while a script waits (§6.3) in the process of the top-level
  document: the message waits for a dialog (§7) as a `wait_for` does (§6.3, §6.7).

### 6.10 Network requests

A server that lists `"network_requests"` in `welcome.features` (§2) keeps what the
pages of a view ask the network for, whether anyone asked or not, and answers with
it. That is for a control connection (§6.7), and the client can ask too.

| Client → server | Fields | Meaning |
| --- | --- | --- |
| `request_network` | `view`, `request`, `since` (optional), `limit` (optional, 100) | Answer `network_requests` with the requests of the view |
| `request_network` | `view`, `request`, `id` | Answer `network_requests` with that one request, its headers and its bodies |

| Server → client | Fields | Meaning |
| --- | --- | --- |
| `network_requests` | `view`, `request`, `requests`, `next`, `total`, `dropped` | Requests of the view, the oldest first |

```json
{"type":"request_network","view":1,"request":9,"since":12}
{"type":"network_requests","view":1,"request":9,"next":14,"total":2,"dropped":0,
 "requests":[{"id":13,"method":"GET","url":"https://…/app.js","initiator":"script","time":1797538492713,
              "status":200,"mime":"text/javascript","size":18234,"duration":41},
             {"id":14,"method":"POST","url":"https://…/api/save","initiator":"fetch","time":1797538492950,
              "size":0,"duration":3,"error":"Unable to connect"}]}
{"type":"request_network","view":1,"request":10,"id":13}
{"type":"network_requests","view":1,"request":10,"next":14,"total":1,"dropped":0,
 "requests":[{"id":13,"method":"GET","url":"https://…/app.js","initiator":"script","time":1797538492713,
              "status":200,"mime":"text/javascript","size":18234,"duration":41,"reason":"OK",
              "request_headers":[["Accept","*/*"]],
              "response_headers":[["Content-Type","text/javascript"]],"body":"…"}]}
```

A request has these fields:

| Field | Meaning |
| --- | --- |
| `id` | The number of the request in the view |
| `method`, `url` | What was asked for; of `url` at most its first 2048 bytes |
| `initiator` | What asked, as the page tells it: `script`, `css`, `img`, `fetch`, `xmlhttprequest` and the like. Left out when the page tells none, as for what the parser asks for ahead of the elements |
| `document` | `true` for the request of a document, of the page or of a frame, with `"network_documents"` (§2). Left out otherwise |
| `time` | When it began, in milliseconds since 1970-01-01 00:00 UTC |
| `page` | The URL of the page that the view showed then, which for the document of a page is the page before it, at most its first 2048 bytes. Left out when that is the `url` that the view has now |
| `status` | The status of the answer, once its headers have come |
| `mime` | The `Content-Type` of the answer without its parameters, when it has one |
| `cache` | `"local"` when the answer is from the cache of the server, `"validated"` when the server first asked whether what it has still holds. Left out otherwise |
| `pending` | `true` while the request has not ended. Then it has none of the three below |
| `size` | The bytes of the body of the answer as the page gets it, so after a `Content-Encoding` is undone |
| `duration` | The milliseconds from its begin to its end |
| `error` | Why it failed, when it got no answer or the answer broke off |

With `id` the request has these too, where the server keeps them (below):

| Field | Meaning |
| --- | --- |
| `reason` | The reason phrase of the answer, when it has one |
| `request_headers`, `response_headers` | Arrays of `[name, value]` in their order. `response_headers` is there once the headers of the answer have come |
| `request_body`, `body` | What was sent and what came, when it is UTF-8; `body` is as the page gets it. Left out when empty |
| `request_body_base64`, `body_base64` | The same in base64, in place of the two above, when it is not UTF-8 |
| `request_body_cut`, `body_cut` | `true` when the body is longer than what the server keeps of it |

Rules:

- The requests are those that the process of the top-level document makes for its
  documents: for the scripts, style sheets, images and the like of the page and of
  its frames in the same process, and for what their scripts ask for, as with
  `fetch`. The requests of a frame that another process hosts are not among them, nor
  is what the page answers from the cache that it has in memory.
- With `"network_documents"` (§2) the requests for the documents of a view that has an
  owner (§6.7) are listed too: for that of the page, and for those of its frames, also
  of the ones that another process hosts. One that the document around a frame asked for
  has the `initiator` `iframe` or the like. The others have none, as those of the page
  and those of a link or a form in a frame. The `Sec-Fetch-Dest` among the
  `request_headers` tells a page from a frame, where there is one: it is sent to
  `https:` URLs and to this machine. A view without an owner has none of these requests,
  and what is not asked of the network, as a `file:` or `data:` URL, is in no list. How
  the load of the page ended is the `status` or `load_error` of the view in any case
  (§6.7).
- A document that the page may not show, as a frame whose answer has an
  `X-Frame-Options` that forbids it, has a `status` and an `error`, and no body. The
  request of a document that became a download (§6.4) stays `pending`: the `downloads`
  of the answer to the click tell of it (§6.7). A click, a `fill` and the like do not
  wait for the request of a document as for one of a script (§6.3), but for the load of
  the page that it belongs to; that of a frame is not waited for.
- `request_headers` has no `Cookie`, which the server adds after the page has asked.
  `Set-Cookie` is among the `response_headers`, also with `HttpOnly`.
- Each step of a redirect is a request: the one that was redirected has the status
  of the redirect, and the next one the URL that it led to.
- A request that the page gives up, as with `abort()` or by going to another page,
  has no end: it stays `pending`.
- The requests stay when the view shows another page. The server keeps the latest
  1000 requests of a view.
- The server keeps the headers and bodies of the requests of a view that has an
  owner (§6.7): of the headers of a request and of those of its answer the first
  64 KiB each, where a header counts for 64 bytes beside its name and value, and of
  either body the first MiB. It keeps 32 MiB for a view: the headers and bodies of
  the oldest requests go to make room. A request of a view without an owner has
  neither. The `body` of a request that is `pending` is what has come of it.
- The requests of a view are numbered from 1 in the order they began. `since`,
  `limit`, `next`, `total` and `dropped` are as in §6.8, with requests for messages.
  With `id`, `requests` has the request of that number, `total` is 1 and `dropped`
  is 0; an `id` that the view has not had, and one that the server no longer keeps,
  is an `error`.
- A request that is listed while it is `pending` is not listed again when it ends:
  `id` gives how it ended.
- `id`, `since` and `limit` are whole numbers, `limit` at least 1, and `id` comes
  without the other two; anything else is an `error`.

### 6.11 Cookies

A server that was started with `--server-control-cookies` lists `"control_cookies"` in
`welcome.features` (§2) and lets control connections (§6.7) read and set cookies. For any
other server both messages are an `error`. Whatever can connect to a server with that
option can read the logins in its profile, so it is for a server whose profile is no
user's, as one that a program starts for itself.

| Control connection → server | Fields | Answer |
| --- | --- | --- |
| `request_cookies` | `view`, `request` | `cookies` `{view, request, cookies}`: all cookies of the session that the view is in, in no particular order |
| `set_cookies` | `view`, `request`, `cookies` | `done`, with `refused` when the server did not take all of them: the `{name, domain}` of each that it did not take |

```json
{"type":"request_cookies","view":1,"request":7}
{"type":"cookies","view":1,"request":7,"cookies":[
  {"name":"sid","value":"8f2c","domain":"example.org","host_only":true,"path":"/",
   "secure":true,"http_only":true,"same_site":"lax","expires":1798761600000}]}
{"type":"set_cookies","view":1,"request":8,"cookies":[
  {"name":"sid","value":"8f2c","domain":"example.org","host_only":true,"expires":0},
  {"name":"theme","value":"dark"}]}
{"type":"done","view":1,"request":8}
```

A cookie has these fields. `set_cookies` needs `name` and `value`, and takes the cookies
of an answer to `request_cookies` as they are:

| Field | Meaning | When `set_cookies` leaves it out |
| --- | --- | --- |
| `name`, `value` | Strings; one of them can be empty | an `error` |
| `domain` | The host that the cookie is for; `set_cookies` ignores a dot before it | that of the page of the view |
| `host_only` | `false` for a cookie that the subdomains of `domain` get too | `true` without a `domain`, else `false` |
| `path` | The path that the cookie is for, with what is below it; it begins with `/` | `/` |
| `secure` | Whether only secure connections get it | `false` |
| `http_only` | Whether it is kept from scripts | `false` |
| `same_site` | `"strict"`, `"lax"` or `"none"`; an answer leaves it out for a cookie that has none | none |
| `expires` | When it ends, in milliseconds since 1970-01-01 00:00 UTC; an answer leaves it out for a cookie that ends with the session | it ends with the session |
| `partition` | The site of the page around the frame, for a cookie that was set in a frame of another site; an answer leaves it out for any other cookie | none |

Rules:

- The session is that of the server, which all its views share, or for a private view the
  private one (§3). From the `done` on, the requests of all views of that session have the
  cookies that were set, and so has `document.cookie` of their pages.
- A cookie replaces the one with the same `name`, `domain`, `host_only`, `path` and
  `partition`. One whose `expires` is past only removes it.
- The server takes a cookie when it would take it from a `Set-Cookie` header of a secure
  page of its `domain`. So it refuses one with `same_site` `"none"` that is not `secure`,
  one whose name has a prefix, as `__Host-`, whose demands it does not meet, one whose
  name and value have more than 4096 bytes, one with a `;` in its name or value or a `=`
  in its name, and one whose `domain` is no host. The others of the message are set all
  the same. One whose `domain` is a public suffix, as `localhost`, is always `host_only`.
- An `error`, which sets no cookie: for a `cookies` that is no array of objects, for a
  field with a value of another kind than above, and for a cookie without a `domain` when
  the page of the view has no host. `request_cookies` is an `error` when the cookies do
  not fit a record.

## 7. Dialogs and pickers

Every request has an `id` the client echoes. The server leaves the page blocked until
the answer, as Ladybird's dialogs do. Device pixels for `x`, `y`.

| Server → client | Fields | Client → server |
| --- | --- | --- |
| `dialog` | `view`, `id`, `kind`: `"alert"`, `"confirm"`, `"prompt"`, `"beforeunload"`, `message`, `default`, `origin` (of the document that asks, which can be in a frame) | `dialog_closed` `{view, id, accepted, text}` |
| `dialog_update` | `view`, `id`, `default` | The default text of an open prompt changed; the client may ignore it |
| `select` | `view`, `id`, `x`, `y`, `min_width` (device px), `items`: `[{id,label,selected,disabled,group}]` or `{separator:true}` | `select_closed` `{view, id, item}` (item id or null) |
| `file_picker` | `view`, `id`, `multiple`, `accept`, `directory` (hint, may be null) | `file_picker_closed` `{view, id, paths}` with paths on the server's machine; `[]` cancels. Uploading a local file first is v2 |
| `color_picker` | `view`, `id`, `current` | `color_picker_closed` `{view, id, color}` or null |
| `date_picker` | `view`, `id`, `input_type`, `value`, `min`, `max` | `date_picker_closed` `{view, id, value}` or null |
| `permission` | `view`, `id`, `name` (`geolocation`, `microphone`, `notifications`), `origin`, `is_file` | `permission_closed` `{view, id, outcome}`: `"allow_once"`, `"allow_always"`, `"deny"`, `"dismiss"` |
| `permission_cancelled` | `view`, `id` | The page withdrew the request (navigated away); the client closes its prompt, and has none for a request that it was not sent |
| `request_cancelled` | `view`, `id` | The server withdrew an open `dialog`, `select`, `file_picker`, `color_picker`, `date_picker` or `authentication` (WebContent crashed, another document became active, a newer request of the same kind replaced it, the view closed), or a control connection answered what this table has, a `permission` and an `external_url` too (§6.7); the client closes its prompt and sends no answer, and has none for a request that it was not sent. A withdrawn request is not sent again to a reconnecting client. An alert that blocks a pending `load` stays open: withdrawal happens when the new document is active |
| `context_menu` | `view`, `x`, `y`, `kind`, `link_url`, `image_url`, `image_mime_type`, `media_url`, `media`: `{playing, muted, loop, controls}` or null, `selection`, `editable` | nothing; the client builds its own menu from these and sends ordinary commands. v2 adds `context_menu_action` for Ladybird-side actions such as inspect element |
| `external_url` | `view`, `id`, `url`, `application` | `external_url_closed` `{view, id, open}`; `open` false denies |
| `authentication`, with `"authentication"` (§2) | `view`, `id`, `origin`, `secure`, `cross_site` | `authentication_closed` `{view, id, username, password}`; without both strings the page gets the response that it has, which is the 401 (below) |

**HTTP authentication.** A server that answers with 401 and a challenge that Ladybird
can answer wants a user name and a password. The client is asked for them with
`authentication`, for a navigation of the view or of a frame in it and for what a page
requests with its cookies, but for an image only if it is of the origin of the view's page.

```json
{"type":"authentication","view":1,"id":31,"origin":"https://wiki.example.org","secure":true,"cross_site":false}
{"type":"authentication_closed","view":1,"id":31,"username":"ada","password":"…"}
```

- `origin` is that of the web server that asks, which the client shows to its user with
  the question. `secure` is false when others can read the connection to it, and
  `cross_site` is true for a frame or a request of another site than that of the view's
  page; the client says so. The text that comes with the challenge, the realm, is not in
  the message: a web server can write anything there.
- The server asks for one request of a view at a time. A user name and a password that
  the web server refuses lead to another `authentication` with a new `id`. Those that it
  takes hold as long as the session: until the server ends, or for private views as long
  as their cookies (§3). They are written to no file and to no log.
- While the question is about the page that the view is going to, `url` of its `state`
  is that page's and `covered` is true: the client hides the page that the view still
  has, or its user could take that for the one that asks, and passes it no input.
  `covered` ends when the next page is there, or when the view stays at the one it has.
- The server withdraws the question with `request_cancelled` when the navigation or the
  request ends. A question that is open when the client disconnects is sent to the next
  one, but for a view with an owner (§6.7): there it ends, and the page gets the 401.
- Nobody is asked, and the page gets the 401, when the client has no `authentication` in
  its `hello`, when none is connected, and for a view with an owner that the
  client does not show. A control connection neither sees the question nor answers it: a
  `load` of the URL of the page that asks with a user name and a password in it,
  `https://ada:…@wiki.example.org/notes`, logs its session in, and after that URLs
  without them do.

## 8. Errors and logging

`error` (§6) reports a failed command; the connection stays up. Framing errors (§1)
end the connection.

`create_view`, `request_selection`, `request_source`, `screenshot`, `eval`, `complete`,
`click`, `fill`, `drag`, `wheel`, `wait_for`, `wait_for_load`, `request_views`,
`request_browsing_history`, `remove_browsing_history`, `toggle_force_dark` and
`toggle_content_blocking` take a `request`, an integer the client chooses. Each that has one is answered once, with its result or with an
`error`, and the answer carries the `request`. The answers of a view that closes come
before its `view_closed`. A connection that ends takes the answers still to come with it:
the next client gets none of them.

Limits the server enforces: every string that comes from a page (title, URL, dialog and
console text, tooltip, selection, clipboard, select labels) is cut to 1 MiB of UTF-8 and
is always valid UTF-8 (a lone surrogate becomes U+FFFD); the page process has cut a title
to 4096 UTF-16 code units before; a favicon whose PNG is larger is
sent with `png` null. Wheel deltas beyond ±1e6 or not finite, a `code_point` that is not a
Unicode scalar value, and a history `delta` beyond ±10000 are answered with `error` and
not forwarded. A `create_view` with an unusable URL or `dpr` fails with `error` and
creates no view. `reject` reasons are "the first message must be hello", "unsupported
protocol version", "too many control connections" and "framing error".
A connection replaces the current client only once its `hello` is accepted; the old client
then receives `replaced` followed by end of stream. A connection that negotiated zstd
still receives raw frames when zstd cannot shrink the pixels.

## 9. Versioning

`protocol` is a single integer, bumped on any incompatible change. Additive changes
(new message types, new optional fields) do not bump it.

## 10. Reserved for v2

Multiple clients on one view,
uploads for the file picker, `context_menu_action`,
`request_history`/`history_list` (full session history with titles), video-codec frame
encodings (`encoding` 3+), per-view `set_user_agent`, devtools port forwarding, TCP listener
authentication via `hello.token`.

## 11. Changes from the draft

Made after the three component plans reviewed the draft. Plans 02, 03 and 04 were
written against the draft; read their bodies with these corrections.

1. Modifier bit 16 is `keypad` (`Mod_Keypad`), not altgr.
2. `clicks` on `down` and `up` sets `click_count`; there is no double-click event. Wheel
   has optional `precise`. The `leave` example is fixed.
3. Special-key code points fixed: Return **10** (not 13), Tab 9, Backspace 8, Escape 27,
   Delete 127. `Key_Invalid` with a code point still types.
4. `key` names are enumerator names; stated explicitly.
5. `text` vs `paste` defined; `edit cut` yields a `clipboard` message; new `clipboard`
   message for page-initiated clipboard writes.
6. `screenshot.path` optional, answer authoritative.
7. `select` gains separators and device-pixel `min_width`; `dialog` gains `origin`;
   `dialog_update` added; `file_picker` gains `directory`; `permission` outcomes are
   `allow_once`/`allow_always`/`deny`/`dismiss`, plus `permission_cancelled`;
   `context_menu` gains `image_mime_type` and `media`.
8. Popups: `popup_blocked` in v1; `view_created` is only the answer to `create_view` and
   carries `title`, `width`, `height`, `dpr`.
9. `welcome` gains `log`, per-view `width`/`height`/`dpr`; `welcome.shm` is a boolean,
   segments are announced by the new `shm` message (§4.3), never resized.
10. Frame header size stated (44 bytes); `seq` starts at 1 per view; zstd pledges the
    content size; `more` flag and banding for frames above 64 MiB (§4.4); clients ack
    every record; stale acks ignored; full frame after `welcome` only once available.
11. `find_result` carries `query`. `hello` gains reserved `token`. `set_console` listed.
12. Transport notes: stdio dies with its ssh session; macOS Unix sockets read in 8 KiB
    chunks; framing errors require a reconnect.
13. `shm_failed` (§4.3): fallback to stream encodings when the client cannot map the
    announced segment, e.g. over a forwarded Unix socket.
14. `length` counts the `kind` byte (§1); plans 02 and 03 had read it as the payload
    length.
15. From the server implementation: view ids are not reused; `view_created.url` is
    `about:blank`; `popup_blocked` needs user activation and may have a null `url`; only
    the first band of a full frame has `full`, zstd frames are banded too; commands are
    not ordered after input; `shm.size` is the used size, the mapping may be larger.
    The server re-sends open dialogs, pickers and permission requests to a reconnecting
    client. `external_url` never fires in headless Ladybird.
16. From the code reviews: `create_view.request`, echoed by `view_created` and `error`;
    `request_cancelled`; the server truncates over-long page strings, sends valid UTF-8
    only, answers out-of-range input numbers with `error`, refuses downloads with an
    `error`, and replaces a client only after the new connection's `hello`.
17. Hints (§6.1): `hints`, `hints_narrow`, `hints_end`, `hints_list`, `hints_cancelled`,
    `welcome.features`, and `id` in an `error` that answers a hints message.
18. Several views per server (§3): `welcome.max_views`, one frame flow and shared
    memory segment per view, turns for frames, the limit on all viewports together.
    Views opened by pages (§3.1): `hello.popups` and `view_created.opener`.
19. The default socket (§1): `--server-default-socket` listens on `zweipunkt.sock`
    in an absolute `XDG_RUNTIME_DIR`, else in the private directory `zweipunkt-UID`
    of an absolute `TMPDIR` or `/tmp`, which the server creates with mode 0700 and
    refuses when it or its parent is not private; a client asked for the local server
    tries it before stdio, outside `XDG_RUNTIME_DIR` only in a private directory.
20. Eval (§6.2): `eval`, `eval_result` and `"eval"` in `welcome.features`. `load_finished`
    (§3). Every message with a `request` is answered once, and an `error` that answers it
    carries the `request` (§8).
21. Elements (§6.3): `click`, `fill`, `wait_for`, `done`, `screenshot` of `kind`
    `"element"`, and `"elements"` in `welcome.features`. `eval` takes `print`; `complete`
    and `completions` (§6.2). `console.text` shows objects as `print` does.
22. Downloads (§6.4), browsing history (§6.5), page source (§6.6), control connections
    (§6.7) and console messages (§6.8).
