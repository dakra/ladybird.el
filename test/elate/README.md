# ladybird end-to-end scenarios (elate)

[`elate`](https://github.com/dakra/elate) scenarios that drive ladybird in a sandboxed
Emacs against `tools/mock-server.py`: the commands, their prompts and the keys a user
types, with the mock server's log as the oracle for what arrived.

```sh
test/elate/run.sh                                   # every scenario, every variant
test/elate/run.sh test/elate/matrix/ui.json         # one scenario
test/elate/run.sh -v unix,tcp test/elate/matrix/reconnect.json
uvx elate run --keep-going --variant tcp test/elate/matrix/connect.json
```

`run.sh` runs each scenario once per variant and exits non-zero when a group failed.
It needs `uvx` (or `ELATE` naming the elate command, 0.16 or later) and `python3`;
`LADYBIRD_ELATE_PYTHON` names the Python that runs the mock server.  The sessions load the
native module from the checkout and fall back to `test/ladybird-fake-module.el`.

| Scenario | Variants | Covers |
|---|---|---|
| `connect` | stdio, unix, tcp | opening a page, the `C-c` navigation commands, zoom, a second buffer, closing from command mode |
| `input` | stdio, unix | page mode: typed and function keys, the editing and motion keys per platform, a prefix argument, text, paste, selection, `C-c C-q` (also `ESC x` on the terminal); command mode and its scroll commands |
| `size` | stdio, tcp | viewport after window and frame changes, visibility, focus |
| `ui` | stdio, unix | dialogs, pickers, permissions, withdrawn requests, a prompt that waits for the minibuffer, page events, find |
| `reconnect` | unix, tcp | a lost connection, another server process, a second client, server exit |
| `limit` | stdio | a server whose welcome names no `max_views` holds one page: a second page (`c` in command mode) loads in the first |
| `pages` | unix | several pages on one server: a second buffer and view, the shared cookie, a hidden page without frames and a full frame when shown again, `C-c C-s`, a page opened in the background, the limit, killing one page, connecting again to the pages the server kept |
| `server` | (default socket) | the local server on a default socket of the session's own, the mock server being `ladybird-program`: `M-x ladybird` without a server asking to start one, `y` starting it in the background and the page opening there, a second page without a question, `C-c C-d` asking and `n` keeping the pages, `y` leaving them on the server, `M-x ladybird-connect` bringing them back, `C-u C-c C-d` and `C-c C-s`, `ladybird-start-server` with a server running; with none, `n` giving a server over standard input and output with its note once, detaching from it refused, and `ladybird-start-server` taking the next page while those pages stay; `M-x ladybird-stop-server` asking with the number of pages, `n` keeping the server, `y` ending it with the buffer of its page while the pages over standard input and output stay, and its message with no server |
| `attach` | unix | `M-x ladybird-attach` after a detach: connecting without giving the pages buffers, the page picked getting one and the others told they are hidden, `C-c C-a` with the entry for all of them, nothing left to attach |
| `popups` | stdio, unix | pages that pages open: a page in the background, told it is hidden, with a message; `C-c C-s` naming its opener; a page that closes its window, the window going back to the opener; one that closes itself at once; a burst stopped by the limit with `popup_blocked`, taking no window; a kept page brought back with its state |
| `hints` | stdio | following links by their labels (`C-c C-o`, `o` in command mode): narrowing, refusal, `DEL`, buttons, links, `C-u`, fields, `C-g`, `<escape>`, `ESC x` on the terminal, wheel and mouse movement, a session the server ends, before or after its labels, a page's question and an alert that waits for a key during the hints, no labels |
| `mouse` | (graphical frame) | clicks, wheel and movement at canvas positions |

A variant is how the mock server is reached: started by the connection on standard
input and output, or started first and listening on a Unix socket or a TCP port.  The
`server` scenario has none: its mock server is started by the package, in the background
on the default socket, and stopped by the scenario.  Every session has an
`XDG_RUNTIME_DIR` of its own, so the default socket is the session's and a server on
this machine's own is never found.

`lib/ladybird-setup.el` has the helpers, also for a session started by hand:

```sh
uvx elate start --name lady --ui gui --eval-file "$PWD/test/elate/lib/ladybird-setup.el"
uvx elate -s lady eval "(ladybird-elate-start 'stdio)"
```

# ladybird live scenarios

`test/elate/live/scenarios` drives the package against a real Ladybird server, with
pages that the test serves itself.  `test/elate/run-live.sh` (or `make live`) runs
them:

```sh
test/elate/run-live.sh                                   # every scenario, every variant
test/elate/run-live.sh -v stdio test/elate/live/scenarios/live-dialogs.json
LADYBIRD_LIVE_SSH_HOST=devbox LADYBIRD_LIVE_REMOTE_PROGRAM=/opt/zweipunkt/bin/zweipunkt \
    test/elate/run-live.sh -v ssh,forward
```

It prints one line per scenario and variant, `PASS` or `FAIL` with the steps that
failed, and exits non-zero when one failed or none ran.  Every scenario runs in a graphical elate
session, because the page has the size of its window in pixels and the mouse acts on
positions of the canvas.  The sessions need no screenshot, but on macOS a graphical Emacs
does not start while the screen is locked, so the screen has to stay unlocked.  The
sessions that elate gave up on count as crashes, after which AppKit asks at every start
whether to reopen Emacs's windows and the sessions hang on that question; an Emacs
started with `-ApplePersistenceIgnoreState YES` (and that option added to
`command-line-ns-option-alist`) skips it, see `elate run --emacs`.
Each session, and an Emacs it starts, has an `XDG_RUNTIME_DIR` of its own named after
the run, so a server on this machine's own default socket is never found.  The servers
it starts, here and on the remote machine, have a profile of their own,
`/tmp/ladybird-live-ID-profile` (`--profile-path`), so the pages they visit stay out of
the user's history.  Afterwards the runner stops the sessions, servers and ssh processes of its run and
removes their sockets and temporary files, here and on the remote machine.  A server a
scenario starts in the background on the default socket logs to a file in that
directory (`--server-log`), so its command line names the run and it is found and stopped
by that.

A variant says where the server is:

| Variant | Server | Frames |
|---|---|---|
| `stdio` | local, started by the connection | shared memory |
| `socket` | local, listening on a Unix socket (`--server-socket`) | shared memory |
| `ssh` | on another machine, started by `ssh HOST PROGRAM` | in the stream |
| `forward` | on another machine, on a Unix socket that `ssh -L` forwards | in the stream, after the fallback from shared memory |

The local variants are skipped when the local server is missing, the remote ones when
the variables below are unset or the server is not there.

The matrix has been run with a macOS server on this machine and a Linux server in a
virtual machine, at a device pixel ratio of 1.  Checked by hand: a ratio of 2 on a Retina
display, a server across the internet as `/ssh:HOST:/PATH`, socket activation by systemd,
and Emacs on Linux with X11 and with Wayland.  Not tested: TCP, and sound on Linux.

| Variable | Meaning | Default |
|---|---|---|
| `LADYBIRD_LIVE_PROGRAM` | the local server | the build in `/Users/daniel/src/ladybird` |
| `LADYBIRD_LIVE_SSH_HOST` | ssh destination of the remote machine; it must take no password | unset: `ssh` and `forward` are skipped |
| `LADYBIRD_LIVE_REMOTE_PROGRAM` | the server on that machine | unset |
| `LADYBIRD_LIVE_REMOTE_PYTHON` | Python 3 on that machine | `python3` |
| `LADYBIRD_LIVE_PYTHON` | Python 3 here | the first of the usual places |
| `LADYBIRD_LIVE_HOME` | home directory for ssh, whose configuration the sandbox hides | `$HOME` |
| `LADYBIRD_LIVE_LOGS` | where the output of each run goes | a directory under `$TMPDIR` |
| `ELATE` | the elate command | `uvx elate` |

## Pages

The pages are in `live/pages`.  `live/serve.py` serves them over HTTP on the machine
the server runs on, so every server loads `http://127.0.0.1:PORT/PAGE`: for the remote
variants the pages and `serve.py` are copied to a temporary directory there and run
with that machine's Python.  Besides the files it has a page that is slow to arrive, a
download and an icon.

A page reports what it knows in its title as `key=value;key=value` (`live.js`), which
arrives in the buffer's state; the steps read it with `ladybird-live-field`.  What is
drawn is checked on the canvas itself: the pages have blocks of one colour at known
places, and `ladybird-live-color` reads a pixel through the module's test accessor
(`make live` builds that module).

## Scenarios

| Scenario | Covers |
|---|---|
| `live-connect` | first frame's pixels, sizes, buffer name, header line, icon, shared memory or not |
| `live-navigation` | link click, `C-c C-l` with the pages visited as completions and `M-n` for the page's URL, back and forward, a page removed from the history with `C-c C-d`, reload with and without the cache, zoom with `C-x C-+` and its repeat keys, stop |
| `live-scroll` | the page's own scrolling on the cursor keys, `SPC`, the page keys and the Emacs motion keys; the scroll commands of command mode; `C-M-v` from another window; wheel; position and pixels |
| `live-keyboard` | page mode: letters, shift, text without a key, function keys, the Emacs editing keys, paste, cut, a paste chosen from the kill ring, the motion keys in a textarea, `C-c C-q`; command mode round trip; a field focused by a click, `TAB`, a script after a click and autofocus leaves command mode, with `activation` as expected |
| `live-mouse` | click, double click, drag selection and `M-w`, hover and the URL at point, context menu |
| `live-dialogs` | alert, confirm, prompt, beforeunload, select, file, colour, date, a granted permission |
| `live-permission` | a stray key, dismissal and refusal of a permission; geolocation |
| `live-crash` | a prompt withdrawn by a crash, the crash message, the page coming back |
| `live-login` | a user name and a password for HTTP authentication: typed, refused, declined and from `auth-source` |
| `live-dark` | pages that follow a dark and a light theme of Emacs, `D` and `C-u D` for force dark mode |
| `live-blocking` | `B` and `C-u B` for content blocking, with a filter that hides a block of the page |
| `live-sound` | `m`, and what the header line and the list of pages say of a page that plays a tone and one that is muted (`stdio`, `socket`) |
| `live-find` | counting, stepping, case, the selection left by `C-g` |
| `live-hints` | the list and its labels in the frames, cancelling, a button, a text field from command mode with user activation, a checkbox that takes the focus from it and brings command mode back, a link |
| `live-viewport` | split, frame resize, a growing minibuffer, visibility, focus |
| `live-pages` | two pages on one server painting their own canvases, a cookie set in one and read in the other, `C-c C-s`, a hidden animated page sending no frames and a full frame when shown again, `ladybird-new-page-display` (`selected-window`, `other-window`, `background`), killing a page while it animates, `ladybird-reopen` bringing it back, a private page that does not see the cookie and whose URL enters no history, the limit (the server started with `--server-max-views=3`), and the pages coming back with `ladybird-connect` (`socket`, `forward`) |
| `live-popups` | pages that pages open (the server started with `--server-max-views=3`): a link with `target=_blank` opening a page in the background that sees itself hidden, `C-c C-s`, the page closing its window, `window.open` with `window.opener` reaching the opener, a page closing itself at once, the limit giving `popup_blocked`, a hinted click opening a page |
| `live-events` | console, a popup blocked on a server that holds one page, a download saved in `ladybird-download-directory` and listed by `ladybird-downloads` (visited with `RET` from a server on this machine), clipboard, screenshot |
| `live-lisp` | `ladybird-fill`, `ladybird-click` (a click of the user) and `ladybird-wait-for` from Lisp, one that times out, `ladybird-edit-field` for a text area, an editable element in a frame and a password, a login from `auth-sources`, a link read by its text, the headings of the page in `imenu`, a screenshot of an element; `ladybird-screenshot` showing one, `ladybird-view-source`; the REPL: values, `TAB` completion, an error, console output above the prompt |
| `live-socket` | a kept page found again, a page that `tools/zweipunkt.py` opens and closes attached meanwhile, a second client, a server restart (`socket`, `forward`) |
| `live-observe` | a page that `tools/zweipunkt.py` opens, attached with `C-c C-a`: scaled to the window, in the size and with the focus that the agent gave it, also after a split; `C-c C-v` for keys to reach it, `C-u C-c C-v` for the window's size, and the agent's size back; the page left open when its buffer is killed (`socket`, `forward`) |
| `live-session` | a server on the default socket, in the session's `XDG_RUNTIME_DIR` or the same directory on the remote machine (`socket`, `forward`): a batch Emacs that opens two pages and quits, starting the server in the background itself (`socket`) or using one that `ssh HOST zweipunkt ... --server-background` started (`forward`); this Emacs finding the server and `M-x ladybird-attach` bringing the pages back with their history and without loading them again; `C-c C-d` asking and keeping the pages; `M-x ladybird-attach` and `C-c C-a` bringing them back one at a time; killing a buffer closing its page; `ladybird-stop-server` ending the server with its page and its processes (`socket`), or finding none on this machine's default socket (`forward`); the server, found by its `--server-log`, stopped afterwards |

Every scenario ends with a check that each frame was acknowledged and none dropped.

`live/lib/ladybird-live.el` has the helpers, also for a session started by hand:

```sh
uvx elate start --name live --ui gui --eval-file "$PWD/test/elate/live/lib/ladybird-live.el"
uvx elate -s live eval '(ladybird-live-start "stdio" "form.html")'
```
