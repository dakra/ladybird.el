---
name: ladybird-control
description: Work on a website in a real browser from the shell, with ladybird-control.py and a Ladybird server. It opens pages, reads them as an outline, clicks, fills in forms, presses keys, runs JavaScript, reads the console and takes screenshots. Use when a task needs a page as a browser shows it, such as testing or debugging a web app, checking what a user sees, or reading a site that needs JavaScript, and when asked to use Ladybird. Needs a Ladybird program. Not for pages that need the user's own logins, and not for what a plain HTTP request reads.
---

# Pages in Ladybird, from the shell

`ladybird-control.py`, in the directory of this skill, sends messages to a Ladybird server
and prints the answers, each a line of JSON.  Run it as
`python3 -I DIR/ladybird-control.py`, with the directory of this skill for `DIR`; it needs
Python 3.11.

Read its `--help` first.  It lists every message and is the reference; this skill only
says how to work with them.

## A server of your own

Do not use the default socket unless the user tells you to: the server there is the
user's browser, with their logins, pages and history.  Start a server for the task:

```sh
W=$(mktemp -d)
XDG_DATA_HOME=$W/data nohup "${LADYBIRD:-ladybird}" --headless=emacs --emacs-socket=$W/c.sock \
    --emacs-log=$W/server.log --profile-path $W/profile >$W/out.log 2>&1 &
echo $! >$W/pid
for i in $(seq 100); do [ -S $W/c.sock ] || ! kill -0 $(cat $W/pid) 2>/dev/null || sleep 0.1; done
[ -S $W/c.sock ] && echo $W || { cat $W/out.log; kill $(cat $W/pid) 2>/dev/null; rm -rf $W; }
```

It prints the directory of the server, or why none started.  Every command of yours is
a process of its own, so write the directory down and give each run of the tool
`--socket DIRECTORY/c.sock`.  When `LADYBIRD` is not set and no `ladybird` is in `PATH`,
ask the user where the program is; on macOS it is
`Ladybird.app/Contents/MacOS/ladybird`.  "cannot connect to the server" with "No such
file or directory" or "Connection refused" means that no server listens on the socket.

When the task is done, copy out what the user is to keep, stop the server and remove
what it wrote:

```sh
kill $(cat DIRECTORY/pid); rm -rf DIRECTORY
```

## Working on a page

- Send the messages of one step in one run, on standard input through a heredoc, where
  JavaScript needs no quoting.  A message without `view` is about the page of the answer
  before it in that run.  A run begins without one: its first message names the `view`,
  unless it opens a page.

  ```sh
  python3 -I DIR/ladybird-control.py --socket DIRECTORY/c.sock <<'EOF'
  {"type":"create_view","url":"http://localhost:8000/"}
  {"type":"wait_for_load"}
  {"type":"request_snapshot"}
  EOF
  ```

- `request_snapshot` shows what is in the page, with a `ref` for each element.  Click,
  fill and press with those refs, and take a new snapshot when the page has changed.
  The outline of a long page ends before the page does: the answer then has `next`, the
  `offset` of a `request_snapshot` for the rest.
- Every answer says how the page is: `url`, `title`, `loading`, `dialog`, `status` and
  `errors`.  A click is answered when the page that it leads to has loaded, so no
  `wait_for_load` follows it.
- What a script does later, after a timer or a request, is in no answer yet.  `wait_for`
  an element that it adds, as `{"type":"wait_for","selector":"#result"}`, or look again
  with another snapshot.
- `errors` counts the errors in the console of the view so far, with those of the pages
  that it showed before and the requests that failed.  When it is more than in the
  answer before, there is a new one, and `request_console` shows them.
- A click that opens a dialog is answered with it, in `dialog`.  Answer the dialog with
  `dialog_closed` before anything else: until then most messages are an error.
- A run ends at the first error, with status 1, and the messages behind it are not sent.
- Long strings and lists are cut, and the answer says so in `cut`.  `--full` prints all,
  in a run that only reads: send that to a file when it is long.
- A screenshot is a file on the machine of the server, which the answer names.  Give
  it an absolute `path` in the directory of your server, and read the file to see the
  page.
- `eval` reaches what no message does: the page in a frame of the same origin, through
  `contentDocument`, and the files of a file input, which take those of a `DataTransfer`.
- Close the pages that you opened, with `close_view`.
