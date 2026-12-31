# ladybird.el

[![CI](https://github.com/dakra/ladybird.el/actions/workflows/ci.yml/badge.svg)](https://github.com/dakra/ladybird.el/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/dakra/ladybird.el)](https://github.com/dakra/ladybird.el/releases)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](LICENSE)

**ladybird.el** is a web browser in Emacs, powered by [Ladybird](https://ladybird.org).

Every page is a buffer, with JavaScript, video and sound, and you can drive it all from the keyboard.

![A JavaScript file in one Emacs window and the page it draws, with crawling ladybirds, in the other](assets/page-beside-code.webp)

## Features

- **Keyboard first**: `o` puts a label on every link, button and field. `C-s` searches, `M-g i` jumps to a heading.
- **Emacs keys in text fields**: `C-a`, `C-k`, `M-d` and friends do what you expect. `C-c '` edits the field in a real buffer.
- **Pages outlive Emacs**: quit, start again, and `M-x ladybird-connect` brings them back as you left them.
- **Browse from another machine**: run the browser on a server and see its pages here, over ssh.
- **Part of your Emacs**: Org links and capture, bookmarks, `auth-source` logins, Embark, Dired for downloads.
- **Follows your theme**: with a dark theme, sites show their dark design. `D` darkens the ones that have none.
- **Scriptable**: run JavaScript from Lisp, click and fill in forms, hook into page loads, or open a REPL on the page.
- **For coding agents too**: Claude Code, Codex and others can use the same browser from the shell.

| | |
|:--:|:--:|
| ![Pressing o labels every link on a Wikipedia page, typing a label follows the link, and C-s searches the next page](assets/link-hints.webp) | ![A page shows how long it has been open; Emacs quits, a new Emacs connects, and the page is still there with its clock further on](assets/reconnect.webp) |
| Follow a link with `o`, search with `C-s` | Quit Emacs, come back, and the page kept running |

## Quick start

You need **Emacs 32** with dynamic modules, on macOS 15 or later (Apple silicon) or Linux with glibc 2.39 or later (x86_64).
Emacs 32 isn't released yet, so build it from `master`, or use [dmacs](https://github.com/dakra/emacs-dmacs), a fork that draws on the GPU and keeps videos smooth while Emacs is busy. On macOS you can install it with Homebrew:

```sh
brew install dakra/tap/emacs-dmacs
```

Then install the package:

```emacs-lisp
(use-package ladybird
  :vc (:url "https://github.com/dakra/ladybird.el" :lisp-dir "lisp" :rev :newest)
  :bind ("C-c w" . ladybird))
```

Press `C-c w` and enter a URL. The first time, it offers to download the native module and the browser. No compiler needed.

On other systems you can [build both yourself](https://dakra.github.io/ladybird.el/#building-from-source).

## Keys

A page starts in **command mode**, where single keys are commands:

| Key | |
|:--|:--|
| `o` / `O` | follow a link by its label / in a new buffer |
| `l` | pick a link by its text |
| `g` | go to a URL, with your history as completion |
| `b` / `f` | back / forward |
| `n` / `p`, `SPC` / `DEL` | scroll by lines, by pages |
| `C-s` | search in the page |
| `s` | switch to another page |
| `u` | reopen the page you closed last |
| `q` / `Q` | bury / close the page |

Once a text field has the focus you're in **page mode**, and what you type goes to the page. `C-x`, `M-x`, `C-h` and so on still belong to Emacs. `i` and `C-c C-e` switch by hand.

See [all keys](https://dakra.github.io/ladybird.el/#keys).

## A fuller example

```emacs-lisp
(use-package ladybird
  :vc (:url "https://github.com/dakra/ladybird.el" :lisp-dir "lisp" :rev :newest)
  :bind (("C-c w" . ladybird)
         :map ladybird-mode-map
         ("C-;" . ladybird-follow-hint))
  :custom
  ;; Start the browser without asking
  (ladybird-autostart-server t)
  (ladybird-new-page-display 'other-window)
  ;; Open links from other packages here, too
  (browse-url-browser-function #'ladybird-browse-url))

;; `org-store-link' and `org-capture' in a page
(use-package ladybird-org
  :after org)
```

With this template, `org-capture` takes the text you selected on the page and a link to it:

```emacs-lisp
(setq org-capture-templates
      '(("w" "Web page" entry (file "notes.org")
         "* %a\n#+begin_quote\n%i\n#+end_quote\n%?")))
```

![A paragraph selected on a Wikipedia page, and below it an Org capture buffer with the page's link and the paragraph as a quote](assets/org-capture.webp)

## Scripting

`ladybird-eval-sync` runs JavaScript in the page and returns the value as Lisp:

```emacs-lisp
(ladybird-eval-sync "[...document.links].map(a => a.href)")
```

Log in somewhere:

```emacs-lisp
(ladybird-fill "#user" "me")
(ladybird-fill "#password" (auth-source-pick-first-password :host "example.com"))
(ladybird-click "button[type=submit]")
(ladybird-wait-for "#account")
```

Or remove a banner whenever a site loads:

```emacs-lisp
(add-hook 'ladybird-load-finished-functions
          (lambda (url)
            (when (string-prefix-p "https://news.example/" url)
              (ladybird-eval "document.querySelector('#banner')?.remove()"))))
```

`M-x ladybird-repl` gives you a JavaScript REPL on the page. More in [Pages from Lisp](https://dakra.github.io/ladybird.el/#lisp).

## Coding agents

```sh
uvx zweipunkt install
```

This installs the browser and a skill that teaches your agent to use it: open pages, read them, click, fill in forms, look at the console and the network, and take screenshots. The skill tells the agent to start a browser of its own, without your logins. See [Agents and shell scripts](https://dakra.github.io/ladybird.el/#agents).

## How it works

`zweipunkt` is [a fork of Ladybird](https://github.com/dakra/zweipunkt) without a window. It renders the pages and sends the pixels that changed; a native module written in Zig paints them into an Emacs canvas image. Because the browser is a process of its own, it can outlive Emacs or run on another machine.

Ladybird is still in alpha, so expect some sites to break.

## Documentation

- [Installation](https://dakra.github.io/ladybird.el/#installation)
- [Keys](https://dakra.github.io/ladybird.el/#keys)
- [Pages and buffers](https://dakra.github.io/ladybird.el/#pages)
- [Keeping pages when Emacs quits](https://dakra.github.io/ladybird.el/#sessions)
- [Other machines](https://dakra.github.io/ladybird.el/#remote)
- [Org and bookmarks](https://dakra.github.io/ladybird.el/#org)
- [Pages from Lisp](https://dakra.github.io/ladybird.el/#lisp)
- [Agents and shell scripts](https://dakra.github.io/ladybird.el/#agents)
- [Options](https://dakra.github.io/ladybird.el/#options)
- [Development](https://dakra.github.io/ladybird.el/#development)

## License

[GPL-3.0-or-later](LICENSE)
