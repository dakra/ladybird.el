---
name: ladybird-control
description: Work on a website in a real browser from the shell, with ladybird-control.py and the Ladybird server zweipunkt. It opens pages, reads them as an outline, clicks, fills in forms, presses keys, runs JavaScript, reads the console and takes screenshots. Use when a task needs a page as a browser shows it, such as testing or debugging a web app, checking what a user sees, or reading a site that needs JavaScript, and when asked to use Ladybird. Needs the program zweipunkt. Not for pages that need the user's own logins, and not for what a plain HTTP request reads.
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
python3 -I DIR/ladybird-control.py --start-server
```

It prints the path of the server's socket.  Every command of yours is a process of its
own, so write the path down and give it to each run of the tool as `--socket PATH`.  The
program is that of `LADYBIRD`, else an installed one, else `zweipunkt` in `PATH`.  "cannot
connect to the server" with "No such file or directory" or "Connection refused" means
that no server listens on the socket.

When the tool finds no program and names `--install-server`, ask the user whether to
install the server, and do so only after a yes: it downloads 54 to 75 MB from GitHub into
the user's data directory, which can take minutes.  It needs macOS 14.4 or later on
arm64, or Linux with glibc 2.39 or later on x86_64.

```sh
python3 -I DIR/ladybird-control.py --install-server
```

When the tool says that there is no release for the machine, or that the release does not
run there, ask the user for the path of a `zweipunkt` built from source and give it to the
tool in `LADYBIRD`.

When the task is done, copy out what the user is to keep and stop the server, which
removes the directory of its socket:

```sh
python3 -I DIR/ladybird-control.py --stop-server PATH
```

The tool lists and reaches the pages that it opened, and those that they opened.  On a
server that another agent uses too, give every run `--name` with a name of your own, so
that its pages and yours stay apart.  In the user's browser the pages of the user are
out of reach that way: `--all-views` is for the page that the user asks you to work on,
and for no other.

## Working on a page

- Send the messages of one step in one run, on standard input through a heredoc, where
  JavaScript needs no quoting.  A message without `view` is about the page of the answer
  before it in that run.  A run begins without one: its first message names the `view`,
  unless it opens a page.

  ```sh
  python3 -I DIR/ladybird-control.py --socket PATH <<'EOF'
  {"type":"create_view","url":"http://localhost:8000/","width":1280,"height":800}
  {"type":"wait_for_load"}
  {"type":"request_snapshot"}
  EOF
  ```

- A page is 800 by 600 unless `create_view` gives it a `width` and a `height`.  Many
  sites show their narrow layout at that size, with a menu in place of their links:
  open a page as wide as the user would see it.
- A run with `--private` opens private pages: their cookies and storage are apart from
  those of the pages opened without it, so a site can be tried as a second user, or
  logged out, beside a page that is logged in.  The private pages of a server share one
  session, which ends when the last of them has closed and their downloads are over.
- `request_snapshot` shows what is in the page, with a `ref` for each element.  Click,
  fill and press with those refs, and take a new snapshot when the page has changed.
  The outline of a long page ends before the page does: the answer then has `next`,
  the `offset` of a `request_snapshot` for the rest.  With a `selector` or a `ref` the
  outline is that of one element, and its first line is the element that was found, with
  its ref.  A `canvas` and a `video` are one line each: a `screenshot` shows what is in
  them.
- To find something in a long page, search its outline instead of reading it:
  `{"type":"request_snapshot","match":"sign in|log in"}` shows the lines in which the
  regular expression finds something, in either case, each below the lines that it is
  in.  `"match":"^(banner|main|navigation|dialog) "` shows how the page is divided: take
  the snapshot of the `ref` of the part that you need.  Write a backslash twice, as in
  `"\\bedit\\b"`: in JSON `"\b"` is a backspace, and the search finds nothing.
- When the answer to `request_snapshot` has `covered_by`, something lies over the page, as
  a cookie or consent message: it has the role, the name and the `ref` of that element,
  and what is behind it cannot be clicked.  Take a snapshot of that `ref` and click the
  button in it that declines or closes it.  A click that fails with `eN is covered by`
  and an element, or `what SELECTOR finds is covered by`, tells the same of one element:
  deal with the element that it names, or, when that is a control that the page has put
  over the one you meant, click that.
- The first word of a line of the outline is the role of the element, not its tag: the
  element of `main ref=e67` need not match the selector `main`.
- A click on what does not show, as on a link in a menu that is closed, is the error
  `nothing that matches SELECTOR shows`, or `eN does not show` for a ref.  Open the menu
  first, or read the `href` of the link with `eval` and `load` it.  What a page shows
  only under the pointer, as the button that deletes a row, is in the outline after a
  `hover` over the row.
- `click` takes `"button":"right"`, `"clicks":2` and `modifiers`; `drag` moves the pointer
  with the button pressed from one element to that of its `to`, as
  `{"type":"drag","ref":"e4","to":{"ref":"e9"}}`; `wheel` turns the wheel over an element.
  For a spot in a canvas, a map or a slider take a `screenshot` of the element, with
  `"kind":"element"`, and give the pixel that you see there as `x` and `y`.  A `drag` needs
  both places in view at the same time: `set_viewport` makes the page larger.  Look at
  the page after it, since a page may leave a drag without an effect and without an error.
- `set_media_features` shows the page in dark mode, as
  `{"type":"set_media_features","color_scheme":"dark"}`, or with `contrast` or
  `reduced_motion`, and stays for the pages that the view loads later.  A page that reads
  the setting only while it loads needs a `reload` after it.
- A page with the `status` 401 wants HTTP authentication.  `load` that page, not the front
  page, once as `https://USER:PASSWORD@HOST/PATH`.  After that the server is logged in: use
  URLs without them, since the `url` in the answers shows the password of one that has it.
- To log in once and test with that login again, also on a later server, save the cookies
  with `{"type":"request_cookies","path":"/tmp/login.json"}` and load them with
  `{"type":"set_cookies","path":"/tmp/login.json"}` before the `load` of the page.  A page
  that is still not logged in may keep its login in `localStorage`, which `eval` reads and
  sets.  Without `path` the cookies are printed: use that to look at the flags of a cookie,
  and delete a file with a login when the task is done.  Only the server of `--start-server`
  takes these messages; do not start one of your own on the user's profile for them.
- `fill` puts the text in a field without keys.  A field that a script of the page
  runs, as that of a date picker or an editor, may not take that: its value is gone in
  the next snapshot, or the page did not react.  Fill it again with `"keys":true`, which
  types the text key by key; a line break in the text is then Return, which sends a
  form.  Many pages put the request for suggestions off until the typing is over: when
  those for the text are not in the next snapshot, take it again.
- The page in a frame is listed under the line of its `iframe`, and its refs work as the
  others do.  An `iframe` line with nothing under it is an empty frame or one that
  gave no answer in time: take the snapshot again.  A selector finds an element in a frame or
  in a shadow tree by the element's own selector, as `#card`: it does not match from
  the page into them, so `iframe #card` finds nothing.  `eval` runs in the page, not in
  its frames.
- Every answer says how the page is: `url`, `title`, `loading`, `dialog`, `status` and
  `errors`.  The answer to a `load` comes before the page has loaded: its `title` and
  `status` are in the answer to the `wait_for_load` behind it.  A click is answered when
  the page that it leads to has loaded, so no `wait_for_load` follows it.
- `wait_for_load` ends when the page has loaded.  What its scripts fetch after that, as
  the rows of a table or a consent message, is not in a snapshot taken at once:
  `wait_for` it with a selector.
- A site that changes the page without a load, as a single-page app does, is waited for
  too: the answer to a click, a `fill` or a `press` comes when what the page asked the
  network for since the click has arrived and the page has had a moment for it, so `url`
  in the answer says where the click led.  An answer with `"settled":false` says that
  the page was not done after three seconds, or after the `timeout`, as one that is
  still asking: then, and for what a script does later, as after a timer, `wait_for` an
  element that it adds, as `{"type":"wait_for","selector":"#result"}`, or look again
  with another snapshot.
- `errors` counts the errors in the console of the view so far, with those of the pages
  that it showed before and the requests that failed.  When it is more than in the
  answer before, there is a new one, and `request_console` shows them.
- `request_network` lists what the page asked the network for: method, `url`, `status`,
  size, and `error` for a request that got no answer.  With the `id` of one, as
  `{"type":"request_network","id":14}`, it has the headers and bodies of that request,
  for a page that you opened.  The request for the page itself and those for its frames
  have `"document":true`: look there for the steps of a redirect after a login, for the
  cookies that an answer sets and for the headers of the page, as its
  `Content-Security-Policy`.  What a frame of another site asks for is not in the list,
  and no request shows the `Cookie` header that was sent.  A list is long on many sites,
  so ask for what you look for: `"match":"/api/"` for a regular expression that finds
  something in the URL, `"initiator":"fetch|xmlhttprequest"` for what scripts asked for,
  `"failed":true` for what ended with an error or a status of 400 or more.
- A click that opens a dialog is answered with it, in `dialog`.  Answer the dialog with
  `dialog_closed` before anything else: until then most messages are an error.
- A click on a file input, or on the button that stands for one, is answered with a
  `file_picker` in `pickers`.  Give it the files with their absolute paths, with the
  `id` of the picker:
  `{"type":"file_picker_closed","view":3,"id":12,"paths":["/tmp/logo.png"]}`.  A
  permission that the page asks for and the list of a select that was clicked are in
  `pickers` too; `--help` has their answers.  `fill` chooses the option of a select
  without opening its list, and gives an input for a date, a time, a colour or a range
  its value, written as the outline shows it: `2026-12-18`, `09:30`, `#ff0000`.  Answer
  a permission with `deny`, and whether a link may open another program with
  `"open":false`, unless the user asked for the other.
- A click that downloads a file is answered with the download in `downloads`: when its
  `status` is `completed`, the file is at its `path`, in `downloads` beside the socket
  of your server.  Copy the file before you stop the server.  A file that takes longer
  than the click waits is an error that names the download: do not click again, it
  goes on, and `{"type":"request_downloads"}` shows how far it is.  For a large file
  give the click a `timeout`.  A download that begins after the answer, as from a
  script, is in a later answer about the page, and so is the download of a window
  that opened for it and closed: `request_downloads` lists them all.
- A run ends at the first error, with status 1, and the messages behind it are not sent.
- Long strings and lists are cut, and the answer says so in `cut`.  `--full` prints all,
  in a run that only reads: send that to a file when it is long.  For more lines of a
  `match` give the message a larger `limit`.
- A screenshot is a file on the machine of the server, which the answer names.  Give
  it an absolute `path` where the file is to stay, as in your working directory, and
  read the file to see the page.  A file beside the socket goes when the server stops.
  Nothing waits for a transition or an animation, so a screenshot right after a click
  can show a state in between.  `eval` waits for a promise, and so for half a second:
  `{"type":"eval","source":"new Promise(done => setTimeout(done, 500))"}`.
- `eval` reaches what no message does, as the page in a frame of the same origin,
  through `contentDocument`.  The scripts that `eval` runs in a page share one scope: a
  `const` or a `let` of one is there in the next, and declaring it again is an error.
  Put a script that declares names in braces, as
  `{ const rows = document.querySelectorAll("tr"); rows.length }`.  What a script
  throws is an error of the run and counts in `errors`.
- Close the pages that you opened, with `close_view`.
