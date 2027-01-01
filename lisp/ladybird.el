;;; ladybird.el --- Ladybird browser in a canvas image -*- lexical-binding: t; -*-

;; Copyright (c) 2026 Daniel Kraus <daniel@kraus.my>

;; Author: Daniel Kraus <daniel@kraus.my>
;; URL: https://github.com/dakra/ladybird.el
;; Version: 0.4.0
;; Package-Requires: ((emacs "32.0.50"))
;; Keywords: comm, hypermedia
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is NOT part of GNU Emacs.

;;; Commentary:

;; Show web pages rendered by a Ladybird server in an Emacs canvas image.
;;
;; `ladybird' opens a page in a new buffer.  The server runs locally
;; (`ladybird-program') or on another machine (`ladybird-hosts'); it renders
;; the page and sends the changed pixels, and the native module
;; `ladybird-module' paints them into the buffer's canvas.
;;
;; A page buffer starts in `ladybird-command-mode', where single keys
;; are commands: n and p scroll, g opens a URL, b and f go back and
;; forward, o activates a link, button or field by the label the page
;; puts on it.  i, or a text field of the page getting the focus, sends
;; the keys to the page, the Emacs editing and motion keys translated
;; to what does the same in a browser, while C-x, C-h, M-x and the like
;; keep their Emacs meaning; C-c C-e returns to command mode.  The
;; package's commands are also under C-c: C-c C-l opens a URL, C-c C-o
;; follows a label, C-c C-b and C-c C-f go back and forward.  The mouse
;; and the wheel always go to the page.
;;
;; `ladybird-eval' and `ladybird-eval-sync' run JavaScript in a page, and
;; hooks such as `ladybird-load-finished-functions' say what a page does.
;; `ladybird-pages' lists the pages, for a sidebar for example.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'comint)
(require 'format-spec)
(require 'face-remap)
(require 'pulse)
(require 'thingatpt)
(require 'url-parse)
(require 'url-util)
(require 'ladybird-conn)
(require 'ladybird-install)
(require 'ladybird-keys)
(require 'ladybird-module-load)

(declare-function ladybird-module-attach-canvas "ext:ladybird-module"
                  (session view canvas))
(declare-function ladybird-module-register-view "ext:ladybird-module"
                  (session view))
(declare-function ladybird-module-forget-view "ext:ladybird-module"
                  (session view))
(declare-function ladybird-module-repaint "ext:ladybird-module" (session view))

(declare-function browse-url-interactive-arg "browse-url" (prompt))
(declare-function ladybird-date-read "ladybird-date" (type value min max))
(declare-function tab-line-event-start "tab-line" (event))
(declare-function tab-line-track-tap "tab-line" (event &optional function))
(declare-function auth-source-search "auth-source" (&rest spec))
(declare-function auth-info-password "auth-source" (auth-info))
(declare-function bookmark-prop-get "bookmark" (bookmark-name-or-record prop))

(defvar tooltip-mode)
(defvar tab-line-close-tab-function)
(defvar tab-line-new-button-functions)
(defvar tab-line-tab-name-truncated-max)
(defvar tab-line-tabs-function)


;;; Options

(defcustom ladybird-home-url "about:blank"
  "URL `ladybird' opens when it is given none."
  :type 'string
  :group 'ladybird)

(defcustom ladybird-default-host nil
  "Host new pages open on.
nil is the local server; a string is a label of `ladybird-hosts';
`ask' prompts unless the local server is the only host."
  :type '(choice (const :tag "Local server" nil)
                 (const :tag "Ask" ask)
                 (string :tag "Host label"))
  :group 'ladybird)

(defcustom ladybird-autostart-server 'ask
  "Whether to start a server on the default socket when none runs there.
It applies when `ladybird', `ladybird-browse-url' or
`ladybird-connect' picks the local server, nothing usable accepts
connections on the default socket, see `ladybird-default-socket', no
connection to the local server is open and `ladybird-program' is
found.  t runs `ladybird-start-server', whose server outlives Emacs;
`ask' asks first, and is nil in batch Emacs; nil, or the answer no,
runs `ladybird-program' over its standard input and output instead,
and its pages end with Emacs.  Without the native module nothing is
asked or started.  Hosts of `ladybird-hosts' are used as they are.

Without any program to run, these commands ask whether to install the
server as `ladybird-install' does, also with t; with nil they do not."
  :type '(choice (const :tag "Ask first" ask)
                 (const :tag "Always" t)
                 (const :tag "Never" nil))
  :group 'ladybird)

(defvar ladybird--unscaled-canvas
  (and (featurep 'ns) (not (fboundp 'gpu-canvas-set-source)))
  "Non-nil if this Emacs draws a canvas unscaled, unless it is patched.")

(defcustom ladybird-device-pixel-ratio (if ladybird--unscaled-canvas 1.0 nil)
  "Device pixels the server renders per Emacs pixel.
With nil this is the frame's scale factor (`frame-scale-factor'): the
page is rendered at the display's resolution and the canvas is shown
scaled down by that factor.  A number sets the ratio; with 1.0 the
canvas is shown unscaled.

On macOS GNU Emacs draws a canvas unscaled, which shows only a part of
a page rendered at a higher ratio, so the default there is 1.0.  In
dmacs, which scales it, and on other systems the default is nil."
  :type '(choice (const :tag "The frame's scale factor" nil)
                 (number :tag "Ratio"))
  :group 'ladybird)

(defcustom ladybird-resize-delay 0.05
  "Seconds to wait after a window change before resizing the page."
  :type 'number
  :group 'ladybird)

(defcustom ladybird-hover-interval 0.016
  "Minimum seconds between two mouse movements sent to the page."
  :type 'number
  :group 'ladybird)

(defcustom ladybird-track-hover t
  "Whether the page sees the mouse moving with no button held.
This sets the variables `track-mouse' and
`mouse-fine-grained-tracking' while a page
buffer's window is selected."
  :type 'boolean
  :group 'ladybird)

(defcustom ladybird-show-link-hover t
  "Whether the echo area shows the URL of the link under the mouse."
  :type 'boolean
  :group 'ladybird)

(defcustom ladybird-header-line t
  "Whether page buffers show the icon, title and URL in a header line."
  :type 'boolean
  :group 'ladybird)

(defcustom ladybird-buffer-name-format "*ladybird: %t*"
  "Format of page buffer names.
%t is the page's title, %u its URL and %h the label of its host."
  :type 'string
  :group 'ladybird)

(defcustom ladybird-alert-style 'echo
  "How a page's alert is shown.
`echo' shows it in the echo area and lets the page continue at once;
`prompt' waits for a key."
  :type '(choice (const echo) (const prompt))
  :group 'ladybird)

(defcustom ladybird-scroll-step nil
  "Pixels the line scroll commands move, or nil for three text lines."
  :type '(choice (const :tag "Three lines" nil) integer)
  :group 'ladybird)

(defcustom ladybird-console-max-lines 10000
  "Lines the console buffer keeps; older output is deleted."
  :type 'integer
  :group 'ladybird)

(defcustom ladybird-console-buffer "*ladybird-console*"
  "Name of the buffer that collects the pages' console output."
  :type 'string
  :group 'ladybird)

(defcustom ladybird-new-page-display 'selected-window
  "Where a page that a command opens in a new buffer appears.
`selected-window' shows it in the selected window, `other-window' in
another window, and `background' nowhere: the buffer is made and its
page loads.  The buffer goes through `display-buffer', so a rule of
`display-buffer-alist' that matches it comes first.

A page that a page opens appears nowhere unless such a rule shows it:
it goes through `display-buffer' with the category `ladybird-popup',
which the condition `(category . ladybird-popup)' matches."
  :type '(choice (const :tag "In the selected window" selected-window)
                 (const :tag "In another window" other-window)
                 (const :tag "Not shown" background))
  :group 'ladybird)

(defcustom ladybird-keep-view-on-kill nil
  "Whether killing a page buffer leaves its page open on the server.
A page left open stays hidden without a buffer while the connection
lasts, also when it is dialled again.  `ladybird-switch-to-page' and
`ladybird-attach' give it a buffer again, and, unless a program opened
it, so do `ladybird-connect' and the next new connection to a server
that outlives its clients."
  :type 'boolean
  :group 'ladybird)

(defcustom ladybird-hint-alphabet "fjdkslaghrueivmcn"
  "Characters the labels of `ladybird-follow-hint' are made of.
These are 2 to 36 different characters, each a lower case letter from
a to z or a digit, those easiest to type first.  With more elements
than characters the last ones begin the longer labels, so leave out
those that are hard to type."
  :type 'string
  :group 'ladybird)


;;; State

(defvar-local ladybird--conn nil "The buffer's connection.")
(defvar-local ladybird--host nil "The buffer's host, a (LABEL ENDPOINT...) list.")
(defvar-local ladybird--view nil "Id of the buffer's view on the server.")
(defvar-local ladybird--creating nil
  "Non-nil while the buffer awaits the answer to its `create_view'.")
(defvar-local ladybird--url-at-create nil "URL the buffer's view opens with.")
(defvar-local ladybird--canvas nil "The buffer's canvas image spec.")
(defvar-local ladybird--canvas-size nil
  "Size of the buffer's canvas, (WIDTH . HEIGHT) in device pixels.")
(defvar-local ladybird--dpr 1.0
  "Device pixels per Emacs pixel of the buffer's canvas.")
(defvar-local ladybird--page-dpr 1.0
  "The device pixel ratio that the page is rendered at.
`ladybird--dpr' is larger while the canvas is scaled down to fit.")
(defvar-local ladybird--requested-size nil
  "The (WIDTH HEIGHT DPR) last taken from the windows of the buffer.
The server was asked for it, unless `ladybird--program-page' is non-nil.")
(defvar-local ladybird--visible 'unknown
  "Visibility last sent to the server, or `unknown'.")
(defvar-local ladybird--focused 'unknown
  "Focus last sent to the server, or `unknown'.")
(defvar-local ladybird--state nil "The view's last `state' message.")
(defvar-local ladybird--field-focused nil
  "Whether a text field of the page has the focus, as `ime' last said.
nil when none has it, `user' when the page had user activation when
the field got the focus or since, `page' when not.")
(defvar-local ladybird--command-mode-was nil
  "The value `ladybird-command-mode' had before it was last called.")
(defvar-local ladybird--field-page-mode nil
  "How `ladybird-command-mode' relates to the focused text field.
t while the mode is off for the focused field, by the field or by hand;
`hand' when it was switched on by hand while a field had the focus; nil
otherwise.")
(defvar-local ladybird--field-hint nil
  "How to undo what choosing a text field with a hint did to the mode.
A cons of the hint session's id and the `ladybird--field-page-mode' of
before if the choice turned `ladybird-command-mode' off, until `ime'
tells of another state of the fields or the mode changes again; nil
otherwise.")
(defvar-local ladybird--favicon nil "The page's icon as an image, or nil.")
(defvar-local ladybird--cursor 'arrow "Pointer shape over the canvas.")
(defvar-local ladybird--hover-url nil
  "URL of the link under the mouse, as the page reported it, or nil.")
(defvar-local ladybird--tooltip nil "Text of the page's tooltip, or nil.")
(defvar-local ladybird--buttons nil "Names of the mouse buttons held on the page.")
(defvar-local ladybird--clicks 1 "Click count of the last button press.")
(defvar-local ladybird--inside nil
  "Non-nil while the page has seen the mouse and no `leave' since.")
(defvar-local ladybird--last-xy '(0 . 0)
  "The last mouse position on the canvas, in device pixels.")
(defvar-local ladybird--last-move 0.0 "Time the last mouse movement was sent.")
(defvar-local ladybird--move-timer nil "Timer that sends a held-back movement.")
(defvar-local ladybird--pending-move nil "The mouse movement event held back.")
(defvar-local ladybird--bg-cookie nil "Face remapping of the page's background.")
(defvar-local ladybird--blocked-popup nil "URL of the last popup the page tried.")
(defvar-local ladybird--page-id nil "The `:id' of the page in `ladybird-pages'.")
(defvar-local ladybird--opener nil "Id of the view whose page opened this one.")
(defvar-local ladybird--owner nil
  "Name of the program that opened the page, or nil.
It is empty for a program that gave none.")
(defvar-local ladybird--program-page nil
  "How the buffer shows a page that belongs to a program.
`observe' sends the page no input and no focus, `use' does.  With both the
page keeps its size and is scaled down to fit the windows, and it stays
open when the buffer is killed.  nil is for any other page, which has the
size of its windows.")
(defvar-local ladybird--program-size nil
  "The (WIDTH HEIGHT DPR) the program's page had before it got that of its windows.")
(defvar-local ladybird--private nil
  "Non-nil for a page in its server's private session.")
(defvar-local ladybird--console nil
  "Non-nil while `ladybird-toggle-console' has the page's console output on.")
(defvar-local ladybird--repl nil "The REPL buffer of the page buffer.")
(defvar-local ladybird--repl-page nil "The page buffer of the REPL buffer.")
(defvar-local ladybird--find-string nil
  "The string searched for in the page, or nil without a search.")
(defvar-local ladybird--find-ended nil
  "The string of the search that `ladybird-find-next' takes up again, or nil.")
(defvar-local ladybird--find-result nil
  "The (INDEX . TOTAL) of the last search result, or nil.
INDEX counts from 1 and is 0 without a match; TOTAL can be nil.")
(defvar-local ladybird--dropped-frames 0
  "Number of frames of this view the module could not use.")
(defvar-local ladybird--frame-count 0
  "Number of frames of this view the module painted or kept.")
(defvar-local ladybird--full-frame-count 0
  "Number of those frames that repainted the whole view.")

(defvar ladybird--canvas-serial 0 "Counter that makes canvas ids unique.")
(defvar ladybird--page-serial 0 "Counter that makes the ids of pages unique.")
(defvar ladybird--update-timer nil "Timer that syncs views with their windows.")
(defvar ladybird--saved-tracking nil
  "The mouse tracking settings to restore.
A list of the values the variables `track-mouse' and
`mouse-fine-grained-tracking' had before ladybird set them, while it
has them set for a selected page window or a drag; else nil.")
(defvar ladybird--dragging nil
  "Non-nil while a mouse button pressed on a page is held.")
(defvar ladybird--last-buffer nil "The page buffer used last.")
(defvar ladybird-url-history nil "History of URLs read by ladybird commands.")
(defvar ladybird-find-history nil "History of strings searched for in pages.")
(defvar ladybird-eval-history nil "History of JavaScript read by `ladybird-eval'.")
(defvar ladybird-selector-history nil "History of CSS selectors read in the minibuffer.")
(defvar ladybird--find-buffer nil "The page buffer `ladybird-find' searches.")
(defvar ladybird--find-timer nil "Timer that sends the search string typed.")
(defvar ladybird--find-overlay nil
  "Overlay that shows the match count in the minibuffer.")

(cl-defstruct (ladybird--hint (:constructor ladybird--make-hint) (:copier nil))
  "A hint session: the page labels what can be activated, the user types a label."
  conn view buffer id alphabet
  new-buffer                     ; non-nil: a chosen link opens in a new buffer
  (waiting t)                    ; non-nil until the labels are taken up
  items                          ; the items of `hints_list'
  truncated                      ; non-nil when the page has more than it labelled
  (prefix ""))                   ; what has been typed of a label

(defvar ladybird--hint nil
  "The hint session of `ladybird-follow-hint' in progress, or nil.")
(defvar ladybird--hint-shown nil "The hint prompt last shown in the echo area.")

(defvar ladybird-command-mode)


;;; Module

(defun ladybird--ensure-module ()
  "Load the native module unless its functions are defined.
A module that is missing is installed first as
`ladybird-module-auto-install' says.  Signal a `user-error' when there
is none afterwards."
  (unless (or (ladybird--module-available-p)
              (ladybird-load-module t))
    (user-error "The ladybird-module is not loaded")))


;;; Buffers and views

(defun ladybird--buffers (&optional conn)
  "Return the live page buffers, or only those of CONN."
  (seq-filter (lambda (buffer)
                (and (eq (buffer-local-value 'major-mode buffer) 'ladybird-mode)
                     (or (null conn)
                         (eq (buffer-local-value 'ladybird--conn buffer) conn))))
              (buffer-list)))

(defun ladybird--view-buffer (conn msg)
  "Return the live buffer of the view MSG names on CONN, or nil."
  (let ((buffer (gethash (alist-get 'view msg) (ladybird--conn-views conn))))
    (and (buffer-live-p buffer) buffer)))

(defmacro ladybird--with-view (conn msg &rest body)
  "Run BODY in the buffer of the view MSG names on CONN, if it is live."
  (declare (indent 2) (debug t))
  `(when-let* ((buffer (ladybird--view-buffer ,conn ,msg)))
     (with-current-buffer buffer ,@body)))

(defmacro ladybird--with-history-unless (private &rest body)
  "Run BODY; what it reads in the minibuffer enters no history if PRIVATE."
  (declare (indent 1) (debug t))
  `(let ((history-add-new-input (and history-add-new-input (not ,private))))
     ,@body))

(defvar ladybird--unrecorded nil
  "Arguments that are to leave the variable `command-history'.
Each element is a list (ARGS PREFIX OLDER): the arguments, the prefix
argument of their command, and the history without its call.")

(defun ladybird--call-again (command prefix)
  "Call COMMAND interactively with the prefix argument PREFIX."
  (let ((current-prefix-arg prefix))
    (call-interactively command)))

(defun ladybird--unrecord ()
  "Take the arguments in `ladybird--unrecorded' out of the command history.
What replaces the call that has them reads them again."
  (remove-hook 'post-command-hook #'ladybird--unrecord)
  (pcase-dolist (`(,args ,prefix ,older)
                 (prog1 ladybird--unrecorded (setq ladybird--unrecorded nil)))
    (cl-loop for calls on command-history
             until (eq calls older)
             ;; A list is recorded quoted, and nil at the end can be left out.
             when (cl-loop for arg in args
                           for rest = (cdar calls) then (cdr rest)
                           always (or (eq (car rest) arg)
                                      (eq (car-safe (cdr-safe (car rest))) arg)))
             return (setcar calls `(ladybird--call-again ',(caar calls) ',prefix)))))

(defmacro ladybird--read-args (private &rest body)
  "Return the list of arguments that BODY reads, for an interactive form.
If PRIVATE, which is evaluated first, what BODY reads enters no history,
and neither do the arguments: `call-interactively' puts them into the
variable `command-history' before the command runs, and they leave it
when the command is over."
  (declare (indent 1) (debug t))
  (let ((unrecorded (make-symbol "private")))
    `(let* ((,unrecorded ,private)
            (args (ladybird--with-history-unless ,unrecorded ,@body)))
       (when ,unrecorded
         (push (list args current-prefix-arg command-history) ladybird--unrecorded)
         (add-hook 'post-command-hook #'ladybird--unrecord))
       args)))

(defun ladybird--send-view (type &rest fields)
  "Send a message of TYPE about the current buffer's view.
FIELDS are the other fields, an alist.  Return non-nil if it was sent.
A page that is not shown, see `ladybird--show-canvas', or that is observed
gets no input."
  (and ladybird--view
       (not (and (or (ladybird--covered-p) (ladybird--observing-p))
                 (member type '("key" "text" "paste" "edit" "mouse"))))
       (ladybird--send ladybird--conn `((type . ,type) (view . ,ladybird--view)
                                    ,@fields))))

(defun ladybird--observing-p ()
  "Return non-nil while the current page is a program's that is only observed."
  (eq ladybird--program-page 'observe))

(defun ladybird--observing-note ()
  "Return the message that the current page is only observed."
  (substitute-command-keys
   "You only observe this page; \\[ladybird-toggle-observe] lets you use it"))

(defun ladybird--check-input ()
  "Signal a `user-error' while the current page is only observed."
  (when (ladybird--observing-p)
    (user-error "%s" (ladybird--observing-note))))

(defun ladybird--url ()
  "Return the URL of the current buffer's page."
  (or (alist-get 'url ladybird--state) ladybird--url-at-create))

(defun ladybird--feature-p (conn name)
  "Return non-nil if CONN's server lists the feature NAME in its welcome."
  (seq-contains-p (alist-get 'features (ladybird--conn-server-info conn)) name))

(defun ladybird--run-function (function hook buffer &rest args)
  "Call FUNCTION of HOOK with ARGS in BUFFER and report an error it signals.
Return non-nil once BUFFER is dead, which ends `run-hook-wrapped'."
  (if (not (buffer-live-p buffer))
      t
    (with-current-buffer buffer
      (condition-case err
          (apply function args)
        (error (message "%s: %S" hook err))))
    nil))

(defun ladybird--run-functions (hook &rest args)
  "Call the functions of HOOK with ARGS in the current page buffer.
An error one signals is reported and the others still run; once one
kills the buffer, the rest are not called."
  (apply #'run-hook-wrapped hook #'ladybird--run-function hook (current-buffer)
         args))

(defun ladybird--clean (text)
  "Return TEXT, a string from a page, fit to show in Emacs.
Line breaks and tabs become spaces, other control characters and the
characters that override the direction of bidirectional text go: a
page could make the text that follows read backwards with them."
  (let ((text (replace-regexp-in-string "[\n\t\r]" " " (or text "") t t)))
    (replace-regexp-in-string
     "[\0-\37\177\x80-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]"
     "" text t t)))

(defun ladybird--clean-title (title)
  "Return TITLE, that of a page or nil, fit to show on a line."
  (string-trim (replace-regexp-in-string " +" " " (ladybird--clean title))))

(defun ladybird--buffer-name ()
  "Return the current buffer's name as `ladybird-buffer-name-format' says."
  (let ((title (ladybird--clean (alist-get 'title ladybird--state)))
        (url (ladybird--clean (or (ladybird--url) ""))))
    (format-spec ladybird-buffer-name-format
                 `((?t . ,(if (or (null title) (string-empty-p title)) url title))
                   (?u . ,url)
                   (?h . ,(or (car ladybird--host) "local"))))))

(defun ladybird--rename ()
  "Rename the current buffer after its page."
  (let ((name (ladybird--buffer-name)))
    (unless (or (equal name (buffer-name))
                (string-match-p (concat "\\`" (regexp-quote name) "<[0-9]+>\\'")
                                (buffer-name)))
      (rename-buffer name t))))

(defun ladybird--covered-p ()
  "Return non-nil while the server wants the current page not to be shown.
That is while the page that comes next asks for a password: the user
could take the one that is there for the one that asks."
  (eq (alist-get 'covered ladybird--state) t))

(defun ladybird--show-canvas ()
  "Show the canvas in the current buffer, or an empty area of its size.
The area is for a page that is not to be shown, see `ladybird--covered-p'."
  (when ladybird--canvas
    (let ((inhibit-read-only t))
      (with-silent-modifications
        (put-text-property
         1 2 'display
         (if (ladybird--covered-p)
             (pcase-let ((`(,width . ,height) ladybird--canvas-size))
               `(space :width (,(round width ladybird--dpr))
                       :height (,(round height ladybird--dpr))
                       :ascent 100))
           ladybird--canvas))))))

(defun ladybird--insert-canvas ()
  "Fill the current buffer with the character that shows the canvas."
  (let ((inhibit-read-only t))
    (with-silent-modifications
      (erase-buffer)
      (insert (propertize " " 'pointer ladybird--cursor 'rear-nonsticky t) "\n")
      (ladybird--show-canvas)
      (unless (or (display-graphic-p) noninteractive)
        (insert "ladybird needs a graphical frame\n"))
      (goto-char (point-min)))))

(defun ladybird--make-view-buffer (conn view url &optional host private)
  "Return a new page buffer for VIEW on CONN, opening with URL.
VIEW is nil for a view not yet created.  HOST is the (LABEL
ENDPOINT...) list CONN was dialled with.  PRIVATE non-nil makes it a
private page."
  (let ((buffer (generate-new-buffer " *ladybird*")))
    (with-current-buffer buffer
      (ladybird-mode)
      (setq ladybird--conn conn
            ladybird--view view
            ladybird--url-at-create url
            ladybird--private private
            ladybird--host (or host
                             (and conn (cons (ladybird--conn-host conn)
                                             (ladybird--conn-endpoints conn)))))
      (when (and conn view)
        (puthash view buffer (ladybird--conn-views conn))
        (ladybird-module-register-view (ladybird--conn-decoder conn) view))
      (ladybird--insert-canvas)
      (ladybird--rename)
      (ladybird--pages-changed))
    buffer))

(defun ladybird--make-canvas (width height dpr)
  "Return a canvas image spec of WIDTH x HEIGHT device pixels.
It is shown scaled down by DPR, the device pixels per Emacs pixel."
  (append (list 'image :type 'canvas
                :id (intern (format "ladybird-%s-%d" ladybird--view
                                    (cl-incf ladybird--canvas-serial)))
                :data-width width :data-height height)
          (unless (= dpr 1)
            (list :scale (/ 1.0 dpr)))
          (list :ascent 100 :margin 0)))

(defun ladybird--replace-canvas (width height dpr)
  "Show the current view in a new canvas of WIDTH x HEIGHT device pixels.
DPR is the device pixel ratio the frames are rendered at.  The module
paints the view's last frame into the new canvas."
  (let* ((ratio (ladybird--canvas-ratio width height dpr))
         (canvas (ladybird--make-canvas width height ratio))
         (decoder (ladybird--conn-decoder ladybird--conn)))
    (ladybird-module-attach-canvas decoder ladybird--view canvas)
    (setq ladybird--canvas canvas
          ladybird--canvas-size (cons width height)
          ladybird--dpr ratio
          ladybird--page-dpr (float dpr))
    (ladybird--show-canvas)
    (ladybird-module-repaint decoder ladybird--view)))

(defun ladybird--canvas-ratio (width height dpr)
  "Return the device pixels per Emacs pixel of a canvas of WIDTH x HEIGHT.
That is DPR, which the page is rendered at, or more where a program's page
is larger than the windows of the current buffer and Emacs can scale it
down.  A nil `ladybird-device-pixel-ratio' says that it can."
  (pcase-let ((`(,window-width ,window-height ,window-dpr)
               (and ladybird--program-page
                    (not (and ladybird--unscaled-canvas
                              ladybird-device-pixel-ratio))
                    ladybird--requested-size)))
    (if window-width
        (max (float dpr)
             (/ (* width window-dpr) window-width)
             (/ (* height window-dpr) window-height))
      (float dpr))))

(defun ladybird--fit-canvas ()
  "Scale the canvas of a program's page to the windows of the current buffer."
  (pcase-let ((`(,width . ,height) ladybird--canvas-size))
    (when (and width
               (/= ladybird--dpr
                   (ladybird--canvas-ratio width height ladybird--page-dpr)))
      (ladybird--replace-canvas width height ladybird--page-dpr))))

(defun ladybird--on-frame (conn event)
  "Handle the frame EVENT the module returned on CONN.
A frame the module kept without painting it has another size than the
canvas, or there is no canvas yet, or Emacs rejected the canvas: the
view gets a canvas of the frame's size.  It also gets a new one for a
frame that is rendered at another device pixel ratio."
  (pcase-let ((`(frame ,view ,_seq ,width ,height ,dpr ,_ ,_ ,_ ,_ ,full ,status)
               event))
    (let ((buffer (and view (gethash view (ladybird--conn-views conn)))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (if (memq status '(stored size-mismatch canvas-error painted))
              (progn (cl-incf ladybird--frame-count)
                     (when full
                       (cl-incf ladybird--full-frame-count)))
            (cl-incf ladybird--dropped-frames))
          (when (or (memq status '(stored size-mismatch canvas-error))
                    (and (eq status 'painted) (/= dpr ladybird--page-dpr)))
            (ladybird--replace-canvas width height dpr)))))))

(defun ladybird--dpr (window)
  "Return the device pixel ratio to render at for WINDOW."
  (float (or ladybird-device-pixel-ratio
             (frame-scale-factor (window-frame window)))))

(defun ladybird--desired-size (&optional buffer)
  "Return the (WIDTH HEIGHT DPR) BUFFER's view should have, or nil.
The size is in device pixels and fits every window showing BUFFER, by
default the current buffer; it is nil when no window shows it."
  (when-let* ((windows (get-buffer-window-list (or buffer (current-buffer))
                                               nil t)))
    (let ((dpr (ladybird--dpr (car windows))))
      (list (max 1 (round (* dpr (apply #'min (mapcar
                                               (lambda (w) (window-body-width w t))
                                               windows)))))
            (max 1 (round (* dpr (apply #'min (mapcar
                                               (lambda (w) (window-body-height w t))
                                               windows)))))
            dpr))))

(defun ladybird--hello-viewport ()
  "Return the (WIDTH HEIGHT DPR) of the selected window for a hello."
  (let ((dpr (ladybird--dpr (selected-window))))
    (list (max 1 (round (* dpr (window-body-width nil t))))
          (max 1 (round (* dpr (window-body-height nil t))))
          dpr)))

(defun ladybird--mini-window-excess (frame)
  "Return the pixels FRAME's mini-window is taller than one line."
  (let ((window (minibuffer-window frame)))
    (if (and (window-live-p window) (eq (window-frame window) frame))
        (max 0 (- (window-pixel-height window) (frame-char-height frame)))
      0)))

(defun ladybird--mini-window-took-p (size)
  "Return non-nil if SIZE is the requested size less what a mini-window took.
SIZE is the (WIDTH HEIGHT DPR) the current buffer's windows have now.
A mini-window that grows for a long prompt or message takes its lines
from the other windows of its frame and gives them back when it
shrinks: a height that is smaller than the one requested by no more
than the mini-window has grown, at the same width, is such a loan."
  (when-let* ((requested ladybird--requested-size)
              (windows (get-buffer-window-list nil nil t)))
    (let ((lost (- (nth 1 requested) (nth 1 size)))
          (excess (apply #'max (mapcar (lambda (window)
                                         (ladybird--mini-window-excess
                                          (window-frame window)))
                                       windows))))
      (and (> excess 0)
           (> lost 0)
           (<= lost (ceiling (* excess (nth 2 size))))
           (= (nth 0 size) (nth 0 requested))
           (= (nth 2 size) (nth 2 requested))))))

(defun ladybird--sync-viewport (buffer)
  "Tell the server the size and visibility of BUFFER's view if they changed.
The page keeps its size while a grown mini-window borrows lines from
its windows.  The page of a program keeps it always, and its canvas is
scaled."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and ladybird--view (ladybird--ready-p ladybird--conn))
        (let ((size (ladybird--desired-size))
              (visible (and (get-buffer-window buffer 'visible) t)))
          (when (and size
                     (not (equal size ladybird--requested-size))
                     (not (ladybird--mini-window-took-p size)))
            (setq ladybird--requested-size size)
            (if ladybird--program-page
                (ladybird--fit-canvas)
              (ladybird--send-size size)))
          (unless (eq visible ladybird--visible)
            (setq ladybird--visible visible)
            (apply #'ladybird--send-view "set_visibility"
                   `(visible . ,(ladybird--bool visible))
                   (and (ladybird--observing-p) '((observe . t))))))))))

(defun ladybird--send-size (size)
  "Ask the server for SIZE, a list (WIDTH HEIGHT DPR), for the current page."
  (ladybird--send-view "set_viewport"
                       `(width . ,(nth 0 size))
                       `(height . ,(nth 1 size))
                       `(dpr . ,(nth 2 size))))

(defun ladybird--sync-focus (buffer)
  "Tell the server whether BUFFER's view has the focus if that changed.
A page that is observed keeps the focus it has."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and ladybird--view (ladybird--ready-p ladybird--conn)
                 (not (ladybird--observing-p)))
        (let ((focused (and (eq (window-buffer (selected-window)) buffer)
                            (frame-focus-state)
                            t)))
          (unless (eq focused ladybird--focused)
            (setq ladybird--focused focused)
            (ladybird--send-view "set_focus"
                               `(focused . ,(ladybird--bool focused)))))))))

(defun ladybird--sync-tracking (&optional after-command)
  "Report mouse movement to a selected page window and during a drag.
The variable `track-mouse' is `dragging' while a button pressed on a
page is held and t while a page buffer's window is selected with
`ladybird-track-hover' set; what it and `mouse-fine-grained-tracking'
were before is saved once, when neither held, and put back when
neither holds any more.

A command or a recursive edit can have the variable bound: its value is
neither saved nor put back inside a recursive edit or, unless
AFTER-COMMAND is non-nil, while a command runs.  `post-command-hook'
calls this with AFTER-COMMAND and so catches up.  While a drag in
another window has set the variable, nothing is put back either."
  (let* ((top (and (= (recursion-depth) 0)
                   (or after-command (null this-command))))
         (hover (and ladybird-track-hover
                     (eq (buffer-local-value 'major-mode
                                             (window-buffer (selected-window)))
                         'ladybird-mode)))
         (active (or hover ladybird--dragging)))
    (cond
     ((and active (or top ladybird--saved-tracking))
      (unless ladybird--saved-tracking
        (setq ladybird--saved-tracking
              (list track-mouse mouse-fine-grained-tracking)))
      (let ((wanted (if ladybird--dragging 'dragging t)))
        (unless (eq track-mouse wanted)
          (setq track-mouse wanted)))
      (when hover
        (setq mouse-fine-grained-tracking t)))
     ((and (not active) top ladybird--saved-tracking
           ;; Any other value is that of a drag elsewhere, which puts
           ;; back what it found when it ends.
           (memq track-mouse '(nil t dragging)))
      (setq track-mouse (nth 0 ladybird--saved-tracking)
            mouse-fine-grained-tracking (nth 1 ladybird--saved-tracking)
            ladybird--saved-tracking nil)))
    (unless (or ladybird--saved-tracking ladybird--dragging (ladybird--buffers))
      (remove-hook 'post-command-hook #'ladybird--after-command)
      (remove-hook 'window-buffer-change-functions #'ladybird--window-buffer-changed)
      (remove-hook 'delete-frame-functions #'ladybird--schedule-update))))

(defun ladybird--after-command ()
  "Bring mouse tracking in line once a command has ended."
  (ladybird--sync-tracking t))

(defun ladybird--update ()
  "Bring every view in line with the windows showing it."
  (setq ladybird--update-timer nil)
  (dolist (buffer (ladybird--buffers))
    (ladybird--sync-viewport buffer)
    (ladybird--sync-focus buffer))
  (ladybird--sync-tracking))

(defun ladybird--schedule-update (&rest _)
  "Run `ladybird--update' once the windows have been quiet for a moment.
Window change hooks run during redisplay, where nothing may be sent."
  (when (timerp ladybird--update-timer)
    (cancel-timer ladybird--update-timer))
  (setq ladybird--update-timer
        (run-at-time ladybird-resize-delay nil #'ladybird--update)))

(defalias 'ladybird--window-size-changed #'ladybird--schedule-update)
(defalias 'ladybird--window-buffer-changed #'ladybird--schedule-update)
(defalias 'ladybird--selection-changed #'ladybird--schedule-update)

(defvar ladybird--special-events nil
  "The `special-event-map' bindings ladybird replaced, an alist.")

(defun ladybird--frame-visibility-changed (event)
  "Follow a frame iconified or made visible, then run what EVENT ran before."
  (interactive "e")
  (when (ladybird--buffers)
    (ladybird--schedule-update))
  (when-let* ((previous (cdr (assq (car-safe event) ladybird--special-events)))
              ((commandp previous)))
    (funcall-interactively previous event)))

(defun ladybird--follow-frame-visibility ()
  "Make the special events of frame visibility schedule an update.
A window system sends `iconify-frame' and `make-frame-visible'."
  (dolist (type '(iconify-frame make-frame-visible))
    (unless (assq type ladybird--special-events)
      (push (cons type (lookup-key special-event-map (vector type)))
            ladybird--special-events)
      (define-key special-event-map (vector type)
                  #'ladybird--frame-visibility-changed))))

(defun ladybird--focus-changed ()
  "Follow a change of the frames' focus."
  (unless (frame-focus-state)
    (dolist (buffer (ladybird--buffers))
      (with-current-buffer buffer
        (ladybird--leave))))
  (when (ladybird--buffers)
    (ladybird--schedule-update)))

(defun ladybird--create-view ()
  "Ask the server for a view for the current buffer.
The view opens the buffer's URL at the size of its windows, in the
server's private session for a private page.  The request carries an id
that the server's answer names."
  (unless (or ladybird--view ladybird--creating)
    (let* ((size (or (ladybird--desired-size) (ladybird--hello-viewport)))
           (conn ladybird--conn)
           (buffer (current-buffer))
           (entry (list buffer)))
      ;; A connection that the request finds lost is dialled again for
      ;; the buffers that wait, so this one does before it asks.
      (setf (ladybird--conn-creating conn)
            (append (ladybird--conn-creating conn) (list entry)))
      (unwind-protect
          (setcdr entry (ladybird--request
                         conn "create_view"
                         `((url . ,(or (ladybird--url) ladybird-home-url))
                           (width . ,(nth 0 size))
                           (height . ,(nth 1 size))
                           (dpr . ,(nth 2 size))
                           ,@(and ladybird--private '((private . t))))
                         (lambda (msg)
                           (ladybird--create-answered conn buffer msg))))
        (unless (cdr entry)
          (setf (ladybird--conn-creating conn)
                (delq entry (ladybird--conn-creating conn)))))
      ;; The request is pending only if it was sent.
      (when (gethash (cdr entry) (ladybird--conn-pending conn))
        (setq ladybird--creating t
              ladybird--requested-size size)))))

(defun ladybird--create-answered (conn buffer msg)
  "Handle MSG, the server's answer to the `create_view' of BUFFER on CONN.
It is a `view_created', or an `error' when the server opens no view."
  (setf (ladybird--conn-creating conn)
        (seq-remove (lambda (entry) (eq (car entry) buffer))
                    (ladybird--conn-creating conn)))
  (if (equal (alist-get 'type msg) "view_created")
      (ladybird--view-created conn buffer msg)
    (ladybird--create-failed conn buffer (alist-get 'message msg))))

(defun ladybird--pop-creating (conn)
  "Return the buffer that has waited longest for a view on CONN.
Its request is no longer pending.  This matches an answer of a server
that does not name the request."
  (pcase-let ((`(,buffer . ,request) (pop (ladybird--conn-creating conn))))
    (when request
      (remhash request (ladybird--conn-pending conn)))
    buffer))

(defun ladybird--close-view (conn view)
  "Ask CONN's server to close VIEW, now or once CONN is back.
VIEW stays in CONN's `closing' until the server says it is closed."
  (cl-pushnew view (ladybird--conn-closing conn))
  (when (ladybird--ready-p conn)
    (ladybird--send conn `((type . "close_view") (view . ,view)))))

(defun ladybird--view-created (conn buffer msg)
  "Give BUFFER the view the `view_created' message MSG announces on CONN.
A view whose buffer was killed meanwhile is closed."
  (let ((view (alist-get 'view msg)))
    (if (not (buffer-live-p buffer))
        (ladybird--close-view conn view)
      (with-current-buffer buffer
        (setq ladybird--creating nil
              ladybird--view view)
        (puthash view buffer (ladybird--conn-views conn))
        (ladybird-module-register-view (ladybird--conn-decoder conn) view)
        (when ladybird--canvas
          (ladybird-module-attach-canvas (ladybird--conn-decoder conn) view
                                         ladybird--canvas))
        (ladybird--apply-state (append msg ladybird--state))
        (ladybird--sync-viewport buffer)
        (ladybird--sync-focus buffer)))))

(defun ladybird--max-views (conn)
  "Return the number of views CONN's server can hold at a time.
It is the welcome's `max_views'; a server that does not send it holds one."
  (let ((max (alist-get 'max_views (ladybird--conn-server-info conn))))
    (if (and (integerp max) (> max 0)) max 1)))

(defun ladybird--view-count (conn)
  "Return the number of views CONN's server holds or is making for it.
These are the views of CONN's buffers, those without a buffer here and
those asked for and not yet made."
  (+ (hash-table-count (ladybird--conn-views conn))
     (length (ladybird--conn-kept conn))
     (length (ladybird--conn-creating conn))))

(defun ladybird--page-buffer (conn)
  "Return a buffer of CONN that shows a page: the one used last, or any.
It is nil if CONN has none but those of programs."
  (let ((buffers (seq-filter (lambda (buffer)
                               (and (buffer-local-value 'ladybird--view buffer)
                                    (not (buffer-local-value 'ladybird--program-page
                                                             buffer))))
                             (ladybird--buffers conn))))
    (if (memq ladybird--last-buffer buffers)
        ladybird--last-buffer
      (car buffers))))

(defun ladybird--load-in-page (conn buffer url)
  "Load URL in BUFFER, the page of CONN's server, which holds only one."
  (with-current-buffer buffer
    (ladybird--send-view "load" `(url . ,url)))
  (message "ladybird: %s holds one page; %s loaded in %s"
           (ladybird--conn-name conn) url (buffer-name buffer)))

(defun ladybird--full-message (conn)
  "Return the message that CONN's server holds all the pages it can."
  (let ((max (ladybird--max-views conn))
        (kept (length (ladybird--conn-kept conn))))
    (format "ladybird: %s has %d page%s open, the most it holds%s; close one first"
            (ladybird--conn-name conn) max (if (= max 1) "" "s")
            (if (> kept 0)
                (format ", %d of them without a buffer here, which C-u M-x ladybird-attach shows"
                        kept)
              ""))))

(defun ladybird--keep-view (conn view state)
  "Add VIEW, a page with STATE that is new and gets no buffer, to CONN's `kept'."
  (push `(,view (page-id . ,(cl-incf ladybird--page-serial)) ,@state)
        (ladybird--conn-kept conn)))

(defun ladybird--keep-state (entry state)
  "Give ENTRY of a connection's `kept' the STATE of its view.
The entry keeps the id, the opener, the owner, the privacy and the icon
of the page when STATE has none."
  (dolist (field '(page-id opener owner private icon))
    (when-let* (((not (assq field state)))
                (known (assq field (cdr entry))))
      (push known state)))
  (setcdr entry state))

(defun ladybird--programs-note (conn)
  "Return a note on the pages of CONN's server that programs opened, or nil.
It counts those without a buffer here."
  (let ((count (seq-count (lambda (entry) (alist-get 'owner (cdr entry)))
                          (ladybird--conn-kept conn))))
    (when (> count 0)
      (format "; C-u M-x ladybird-attach offers %d page%s that programs opened"
              count (if (= count 1) "" "s")))))

(defun ladybird--restore-kept (conn &optional view)
  "Give the views of CONN's server without a buffer here a buffer.
These are the views of CONN's `kept': those of buffers killed with
`ladybird-keep-view-on-kill' or detached alone, those `ladybird-attach'
gave no buffer, those of control connections and those that their pages
opened.  With VIEW only that view.  A buffer gets the view's last state;
its frame comes when a window shows it.  A page that a program opened is
observed.  Return the new buffers."
  (let (buffers)
    (dolist (entry (reverse (ladybird--conn-kept conn)))
      (when (or (null view) (eql view (car entry)))
        (setf (ladybird--conn-kept conn) (delq entry (ladybird--conn-kept conn)))
        (let ((buffer (ladybird--make-view-buffer
                       conn (car entry) (alist-get 'url (cdr entry)) nil
                       (alist-get 'private (cdr entry)))))
          (with-current-buffer buffer
            (setq ladybird--page-id (alist-get 'page-id (cdr entry))
                  ladybird--opener (alist-get 'opener (cdr entry))
                  ladybird--owner (alist-get 'owner (cdr entry))
                  ladybird--favicon (alist-get 'icon (cdr entry))
                  ladybird--program-page (and ladybird--owner 'observe))
            (when (cdr entry)
              (ladybird--apply-state (cdr entry))))
          (push buffer buffers))))
    (when buffers
      (ladybird--schedule-update)
      (when view
        (with-current-buffer (car buffers)
          (when (ladybird--observing-p)
            (message "%s" (ladybird--observing-note))))))
    (nreverse buffers)))

(defun ladybird--create-failed (conn buffer reason)
  "Give up on BUFFER, for which CONN's server opened no view.
REASON is the server's message.  On a server that holds one page and
has it, as private as BUFFER, the URL is loaded in that page, shown
where BUFFER was."
  (let* ((page (and (= (ladybird--max-views conn) 1)
                    (ladybird--page-buffer conn)))
         (url (and (buffer-live-p buffer)
                   (buffer-local-value 'ladybird--url-at-create buffer)))
         (page (and page (buffer-live-p buffer)
                    (eq (not (buffer-local-value 'ladybird--private buffer))
                        (not (buffer-local-value 'ladybird--private page)))
                    page)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (setq ladybird--creating nil))
      (when page
        (dolist (window (get-buffer-window-list buffer nil t))
          (set-window-buffer window page))
        (when (eq ladybird--last-buffer buffer)
          (setq ladybird--last-buffer page)))
      (kill-buffer buffer))
    (if (and page url)
        (ladybird--load-in-page conn page url)
      (message "ladybird: %s opened no page: %s" (ladybird--conn-name conn)
               (or reason "no reason given")))))

(defun ladybird--forget-view (&optional killing)
  "Take the current buffer off its view without closing the view.
The module drops the view's frame, canvas and shared memory.  A hint
session of the buffer ends.  Unless KILLING, a focused text field of the
view is reported gone to `ladybird-field-focus-functions'."
  (when (and ladybird--hint (eq (ladybird--hint-buffer ladybird--hint)
                                (current-buffer)))
    (ladybird--hint-stop))
  (when (and ladybird--conn ladybird--view)
    (remhash ladybird--view (ladybird--conn-views ladybird--conn))
    (when-let* ((decoder (ladybird--conn-decoder ladybird--conn)))
      (ignore-errors (ladybird-module-forget-view decoder ladybird--view))))
  (setq ladybird--view nil
        ladybird--opener nil
        ladybird--owner nil
        ladybird--program-page nil
        ladybird--program-size nil
        ladybird--creating nil
        ladybird--requested-size nil
        ladybird--visible 'unknown
        ladybird--focused 'unknown
        ladybird--hover-url nil
        ladybird--tooltip nil)
  (if killing
      (setq ladybird--field-focused nil)
    (ladybird--set-field-focus nil nil)))

(defun ladybird--adopt (buffer conn)
  "Make BUFFER a page buffer of the ready CONN and give it a view.
If BUFFER was killed meanwhile, CONN closes unless something else uses it."
  (if (not (buffer-live-p buffer))
      (ladybird--linger conn)
    (with-current-buffer buffer
      (unless (eq ladybird--conn conn)
        (ladybird--forget-view))
      (when (buffer-live-p buffer)
        (setq ladybird--conn conn)
        (ladybird--create-view)
        (force-mode-line-update)))))

(defun ladybird--apply-state (state)
  "Take the alist STATE as the state of the current buffer's page."
  (let ((covered (ladybird--covered-p)))
    (setq ladybird--state state)
    (unless (eq covered (ladybird--covered-p))
      (ladybird--show-canvas)))
  (ladybird--rename)
  (ladybird--pages-changed))

(defun ladybird--send-color-scheme (conn)
  "Tell the server on CONN whether the selected frame is light or dark."
  (when (and (ladybird--ready-p conn) (ladybird--feature-p conn "color_scheme"))
    (ladybird--send
     conn `((type . "set_color_scheme")
            (color_scheme . ,(if (eq (frame-parameter nil 'background-mode) 'dark)
                                 "dark"
                               "light"))))))

(defun ladybird--send-color-schemes ()
  "Tell every server whether the selected frame is light or dark."
  (mapc #'ladybird--send-color-scheme ladybird--conns))

(defun ladybird--theme-changed (_theme-or-frame)
  "Tell the servers of the theme once the command that changes it is done.
A command can disable one theme before it enables another.  A new frame
counts too: the one of a daemon without others has no theme's colours."
  (run-at-time 0 nil #'ladybird--send-color-schemes))

(defun ladybird--on-welcome (conn msg)
  "Line the page buffers of CONN up with the views in the welcome MSG.
A listed view keeps its buffer, stays without one when it had none
before, or gets a new one.  When every function waiting for CONN is
`ladybird--attach-offer', a view new to CONN gets no buffer either, and
one that a program opened never does.  A view without a buffer is hidden
and loses the focus.  A buffer whose view is gone asks for a new view
with its URL, but that of a program's page is killed.  The views of
another server process than the one CONN had before are all new, whatever
their ids.  Views whose buffers were killed while the connection was down
are closed, and a connection left without a page buffer by that lingers,
see `ladybird--linger', unless `ladybird-attach' waits for it."
  (let* ((changed (ladybird--conn-server-changed conn))
         (unfinished (ladybird--conn-closing conn))
         (closing (and (not changed) unfinished))
         (views (seq-remove (lambda (view) (memq (alist-get 'view view) closing))
                            (alist-get 'views msg)))
         (listed (mapcar (lambda (view) (alist-get 'view view)) views))
         (kept (and (not changed)
                    (seq-filter (lambda (entry) (memq (car entry) listed))
                                (ladybird--conn-kept conn))))
         (hide (and (ladybird--conn-on-ready conn)
                    (seq-every-p (lambda (function)
                                   (eq function #'ladybird--attach-offer))
                                 (ladybird--conn-on-ready conn))))
         (new 0)
         (programs nil)
         (gone nil))
    (setf (ladybird--conn-creating conn) nil
          (ladybird--conn-closing conn) nil
          (ladybird--conn-kept conn) kept)
    (when changed
      (setf (ladybird--conn-stored-logins conn) nil))
    (ladybird--send-color-scheme conn)
    (seq-doseq (view (alist-get 'views msg))
      (when (memq (alist-get 'view view) closing)
        (ladybird--close-view conn (alist-get 'view view))))
    ;; A function of `ladybird-field-focus-functions' may kill buffers.
    (dolist (buffer (ladybird--buffers conn))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (setq ladybird--creating nil
                ladybird--requested-size nil
                ladybird--visible 'unknown
                ladybird--focused 'unknown
                ladybird--buttons nil
                ladybird--inside nil)
          (unless (and ladybird--view (not changed) (memq ladybird--view listed))
            (let ((program-page ladybird--program-page))
              (ladybird--forget-view)
              (cond
               (program-page (push buffer gone))
               ((buffer-live-p buffer) (ladybird--create-view))))))))
    (dolist (view views)
      (let* ((id (alist-get 'view view))
             (entry (assq id (ladybird--conn-kept conn))))
        (cond
         ((buffer-live-p (gethash id (ladybird--conn-views conn))))
         (entry (ladybird--keep-state entry view))
         (hide (ladybird--keep-view conn id view))
         ((alist-get 'owner view)
          (setq programs t)
          (ladybird--keep-view conn id view))
         (t
          (cl-incf new)
          (with-current-buffer (ladybird--make-view-buffer
                                conn id (alist-get 'url view) nil
                                (alist-get 'private view))
            (ladybird--apply-state view))))))
    (dolist (entry (ladybird--conn-kept conn))
      (ladybird--send conn `((type . "set_visibility") (view . ,(car entry))
                             (visible . :false)))
      (ladybird--send conn `((type . "set_focus") (view . ,(car entry))
                             (focused . :false))))
    (when (or (> new 0) programs)
      (message "ladybird: %s%s%s"
               (if (> new 0)
                   (format "%d page%s found on " new (if (= new 1) "" "s"))
                 "connected to ")
               (ladybird--conn-name conn)
               (or (ladybird--programs-note conn) "")))
    (ladybird--welcome-downloads conn msg)
    (ladybird--downloads-changed)
    (ladybird--check-server-version conn msg)
    (dolist (buffer gone)
      (when (buffer-live-p buffer)
        (message "ladybird: %s is closed" (buffer-name buffer))
        (ladybird--kill-closed buffer "closed")))
    ;; From a timer, so that what waits for the connection shows its
    ;; page first and every view is told its visibility once.
    (ladybird--schedule-update)
    ;; A connection redialled only to close views has nothing left to do;
    ;; one that `ladybird-attach' waits for ends when the attach does.
    (when (and unfinished (not hide) (null (ladybird--buffers conn)))
      (ladybird--linger conn))))

(defun ladybird--linger (conn)
  "Close CONN in a moment unless it is in use again by then.
What was just written to it gets time to leave; the `view_closed' of the
last view that is to be closed ends the wait."
  (ladybird--linger-stop conn)
  (setf (ladybird--conn-lingering conn)
        (run-at-time 1 nil #'ladybird--linger-end conn)))

(defun ladybird--linger-stop (conn)
  "Keep CONN open.  Return non-nil if `ladybird--linger' was to close it."
  (when (timerp (ladybird--conn-lingering conn))
    (cancel-timer (ladybird--conn-lingering conn))
    (setf (ladybird--conn-lingering conn) nil)
    t))

(defun ladybird--linger-end (conn)
  "Close CONN, which was left unused, if it still is."
  (ladybird--linger-stop conn)
  (when (and (memq conn ladybird--conns)
             (null (ladybird--buffers conn))
             (null (ladybird--conn-on-ready conn))
             (not (ladybird--closes-later-p conn)))
    (ladybird--disconnect conn)))

(defun ladybird--closes-later-p (conn)
  "Return non-nil if CONN is dialled again and then closes views.
A server whose pages end with the connection has none left to close."
  (and (ladybird--conn-closing conn)
       (memq (ladybird--conn-state conn) '(redialing dialing hello))
       (ladybird--endpoint-keeps-pages-p (ladybird--conn-endpoint conn))))

(defun ladybird--on-conn-change (conn)
  "Show CONN's new state in its page buffers.
A hint session on CONN ends when CONN is no longer ready."
  (when (and ladybird--hint (eq (ladybird--hint-conn ladybird--hint) conn)
             (not (ladybird--ready-p conn)))
    (ladybird--hint-stop))
  (ladybird--pages-changed)
  (ladybird--downloads-changed))

(setq ladybird--frame-function #'ladybird--on-frame
      ladybird--welcome-function #'ladybird--on-welcome
      ladybird--change-function #'ladybird--on-conn-change
      ladybird--viewport-function #'ladybird--hello-viewport)

(ladybird--defhandler "view_created" (conn msg)
  "Give the buffer that has waited longest the view the server created.
This handles a `view_created' that does not name its request.  One
that names an `opener' was made by a page and answers no request."
  (if (alist-get 'opener msg)
      (ladybird--page-opened conn msg)
    (ladybird--view-created conn (ladybird--pop-creating conn) msg)))

(defun ladybird--page-opened (conn msg)
  "Make a buffer for the view that a page on CONN opened.
MSG is the `view_created' or `view_added' that announces it.  The buffer
goes through `display-buffer' with the category `ladybird-popup' and
appears in no window unless a rule of `display-buffer-alist' shows it; no
window is selected.  The server learns at once whether it is shown, so a
page in the background does not render.  The page of a program is shown as
the one that opened it is, else it is observed."
  (let* ((opener (ladybird--view-buffer conn `((view . ,(alist-get 'opener msg)))))
         (buffer (ladybird--make-view-buffer conn (alist-get 'view msg)
                                             (alist-get 'url msg) nil
                                             (alist-get 'private msg))))
    (with-current-buffer buffer
      (setq ladybird--opener (alist-get 'opener msg)
            ladybird--owner (alist-get 'owner msg)
            ladybird--program-page
            (and ladybird--owner
                 (if opener
                     (buffer-local-value 'ladybird--program-page opener)
                   'observe)))
      (ladybird--apply-state msg))
    (let (shown)
      (unwind-protect
          (setq shown (display-buffer buffer '(display-buffer-no-window
                                               (allow-no-window . t)
                                               (category . ladybird-popup))))
        (ladybird--sync-viewport buffer)
        (ladybird--sync-focus buffer))
      ;; The view starts at about:blank when it does not know its URL yet.
      (message "ladybird: %s opened %s%s"
               (if opener (buffer-name opener) "a page")
               (if (member (alist-get 'url msg) '(nil "" "about:blank"))
                   "a page"
                 (buffer-name buffer))
               (if shown
                   ""
                 (substitute-command-keys
                  " in the background; \\<ladybird-mode-map>\\[ladybird-switch-to-page] \
switches to it"))))))

(ladybird--defhandler "view_added" (conn msg)
  "Keep the view that CONN's server made and shows no client.
A control connection made it, or a page that no window showed opened it.
One that a page with a buffer here opened gets a buffer as any page that
a page opens.  Another gets none until `ladybird-attach' or
`ladybird-switch-to-page' picks it."
  (if (ladybird--view-buffer conn `((view . ,(alist-get 'opener msg))))
      (ladybird--page-opened conn msg)
    (ladybird--keep-view conn (alist-get 'view msg) msg)
    (ladybird--pages-changed t)))

(ladybird--defhandler "state" (conn msg)
  "Record the state of a view on CONN.
For a view without a buffer here it is kept for the buffer it gets
later, with the opener of the view."
  (if-let* ((kept (assq (alist-get 'view msg) (ladybird--conn-kept conn))))
      (progn
        (ladybird--keep-state kept msg)
        (ladybird--pages-changed t))
    (ladybird--with-view conn msg
      (let ((url (alist-get 'url ladybird--state))
            (title (alist-get 'title ladybird--state)))
        (ladybird--apply-state msg)
        (unless (equal url (alist-get 'url msg))
          (ladybird--run-functions 'ladybird-url-changed-functions
                                   (alist-get 'url msg)))
        (unless (or (not (buffer-live-p buffer))
                    (equal title (alist-get 'title msg)))
          (ladybird--run-functions 'ladybird-title-changed-functions
                                   (alist-get 'title msg)))))))

(ladybird--defhandler "load_finished" (conn msg)
  "Run `ladybird-load-finished-functions' for the page of a view on CONN."
  (setf (alist-get (alist-get 'view msg) (ladybird--conn-stored-logins conn) nil t)
        nil)
  (ladybird--with-view conn msg
    (ladybird--run-functions 'ladybird-load-finished-functions
                             (alist-get 'url msg))))

(defun ladybird--kill-closed (buffer reason)
  "Kill BUFFER, whose page is closed for REASON, and which has no view now.
Each window that showed it is quit with `quit-restore-window': a window
made for the page is deleted, any other shows the buffer it showed
before.  The selected window stays selected if it is still live."
  (with-current-buffer buffer
    (ladybird--run-functions 'ladybird-view-closed-functions reason))
  (when (buffer-live-p buffer)
    ;; The page closes when it likes: the selection stays where the
    ;; user has it, unless that window goes.
    (save-selected-window
      (dolist (window (get-buffer-window-list buffer nil t))
        (quit-restore-window window)))
    (kill-buffer buffer)))

(ladybird--defhandler "view_closed" (conn msg)
  "Kill the buffer of a view the server closed on CONN.
A page closed before it had a URL goes without a message.  A view
without a buffer here is forgotten."
  (setf (ladybird--conn-kept conn)
        (assq-delete-all (alist-get 'view msg) (ladybird--conn-kept conn))
        (ladybird--conn-closing conn)
        (delete (alist-get 'view msg) (ladybird--conn-closing conn)))
  (ladybird--pages-changed)
  (ladybird--with-view conn msg
    (pcase (alist-get 'reason msg)
      ("client")
      ;; Such as a window whose first navigation was a download, which
      ;; the server reports itself.
      ("closed" (unless (member (ladybird--url) '(nil "" "about:blank"))
                  (message "ladybird: %s was closed by its page" (buffer-name))))
      (reason (message "ladybird: %s closed (%s)" (buffer-name) reason)))
    (ladybird--forget-view t)
    (ladybird--kill-closed buffer (alist-get 'reason msg)))
  (when (and (ladybird--conn-lingering conn)
             (not (ladybird--conn-closing conn))
             (not (ladybird--conn-creating conn)))
    (ladybird--linger-end conn)))

(ladybird--defhandler "crashed" (conn msg)
  "Report that the page of a view on CONN crashed."
  (ladybird--with-view conn msg
    (message "ladybird: the page in %s crashed: %s" (buffer-name)
             (alist-get 'reason msg))))

(ladybird--defhandler "background_color" (conn msg)
  "Give the buffer of a view on CONN the page's background colour."
  (ladybird--with-view conn msg
    (when ladybird--bg-cookie
      (face-remap-remove-relative ladybird--bg-cookie))
    (setq ladybird--bg-cookie
          (and-let* ((rgb (alist-get 'rgb msg)))
            (face-remap-add-relative 'default :background rgb)))))

(defun ladybird--kill ()
  "Close the view of the page buffer being killed.
Its hint session ends.  An error is reported and does not keep the
buffer from being killed."
  (condition-case err
      (progn
        (when (and ladybird--hint (eq (ladybird--hint-buffer ladybird--hint)
                                      (current-buffer)))
          (ladybird--hint-stop t))
        ;; Its shared memory would stay for as long as the image is cached.
        (when (and ladybird--canvas (fboundp 'gpu-canvas-set-source))
          (gpu-canvas-set-source ladybird--canvas nil))
        (ladybird--kill-view))
    (error (message "ladybird: closing %s: %S" (buffer-name) err))))

(defvar ladybird--closed-pages nil
  "The pages closed here, conses of URL and host, the last one first.")

(defun ladybird--remember-closed ()
  "Keep the page of the current buffer for `ladybird-reopen'.
A private page is not kept."
  (let ((url (ladybird--url)))
    (unless (or ladybird--private (member url '(nil "" "about:blank")))
      (setq ladybird--closed-pages
            (take 20 (cons (cons url ladybird--host) ladybird--closed-pages))))))

(defun ladybird--kill-view ()
  "Close the view of the current buffer and, with its last buffer, the connection.
With `ladybird-keep-view-on-kill' the view stays open on the server,
hidden and without focus.  The page of a program stays open too, in the
size that the program gave it and with its focus.  A view that cannot be
closed now because the connection is being dialled again is closed when
it is back."
  (let ((conn ladybird--conn)
        (view ladybird--view))
    (ladybird--drop-pending-move)
    (when (and conn view)
      (cond
       ((or ladybird-keep-view-on-kill ladybird--program-page)
        (push (cons view `((page-id . ,ladybird--page-id)
                           (opener . ,ladybird--opener) (owner . ,ladybird--owner)
                           (private . ,ladybird--private) (icon . ,ladybird--favicon)
                           ,@ladybird--state))
              (ladybird--conn-kept conn))
        (when (ladybird--ready-p conn)
          (when ladybird--program-size
            (ladybird--send-size ladybird--program-size))
          (ladybird--send-view "set_visibility" '(visible . :false))
          (unless ladybird--owner
            (ladybird--send-view "set_focus" '(focused . :false)))))
       ((memq (ladybird--conn-state conn) '(ready redialing dialing hello))
        (ladybird--remember-closed)
        (ladybird--close-view conn view)))
      (ladybird--forget-view t))
    (when (eq ladybird--last-buffer (current-buffer))
      (setq ladybird--last-buffer nil))
    (ladybird--pages-changed)
    (ladybird--schedule-update)
    (when (and conn
               (memq conn ladybird--conns)
               (not (remq (current-buffer) (ladybird--buffers conn)))
               (not (ladybird--conn-on-ready conn)))
      (cond
       ((ladybird--closes-later-p conn))
       ((not (and (ladybird--ready-p conn) (ladybird--conn-socket-p conn)))
        (ladybird--disconnect conn))
       (t
        (message "ladybird: no page is open here on %s; its server keeps running%s"
                 (ladybird--conn-name conn)
                 (if (ladybird--conn-kept conn)
                     (format " with %d page%s, which C-u M-x ladybird-attach shows"
                             (length (ladybird--conn-kept conn))
                             (if (cdr (ladybird--conn-kept conn)) "s" ""))
                   " until it is stopped where it runs"))
        (if (or (ladybird--conn-closing conn) (ladybird--conn-creating conn))
            (ladybird--linger conn)
          (ladybird--disconnect conn)))))))


;;; Header and mode line

(defun ladybird--conn-tag ()
  "Return a header line tag for the state of the buffer's connection."
  (pcase (and ladybird--conn (ladybird--conn-state ladybird--conn))
    ('ready (and (not ladybird--view) " [opening]"))
    ('replaced " [taken over]")
    ('redialing
     (format " [reconnecting in %ds]"
             (max 0 (round (- (or (ladybird--conn-retry-at ladybird--conn)
                                  (float-time))
                              (float-time))))))
    ((or 'dialing 'hello) " [connecting]")
    (_ " [disconnected]")))

(defun ladybird--sound (state)
  "Return the word for the sound of the page with STATE, an alist, or nil."
  (cond ((alist-get 'muted state) "muted")
        ((alist-get 'audible state) "playing")))

(defun ladybird--url-origin (url)
  "Return the start of URL that names its scheme and host."
  (cond ((string-match "\\`[[:alpha:]][[:alnum:]+.-]*://[^/?#]*" url)
         (match-string 0 url))
        ((string-match "\\`[[:alpha:]][[:alnum:]+.-]*:" url)
         (match-string 0 url))
        (t url)))

(defun ladybird--program-name (owner)
  "Return OWNER, the name a program gave for itself, fit to show, or nil.
OWNER is nil for a page that no program opened."
  (when owner
    (let ((name (string-trim (ladybird--clean owner))))
      (if (string-empty-p name)
          "a program"
        (truncate-string-to-width name 30 nil nil t)))))

(defun ladybird--header-line ()
  "Return the header line of a page buffer.
The URL comes first and always shows at least its scheme and host.  The
name of the program that opened the page stands before the tags when
there is room for it, and the page's title in the room that is left."
  (let* ((url (ladybird--clean (or (ladybird--url) "")))
         (title (ladybird--clean-title (alist-get 'title ladybird--state)))
         (icon (if ladybird--favicon
                   (concat " " (propertize " " 'display ladybird--favicon) " ")
                 " "))
         (sound (ladybird--sound ladybird--state))
         (tags (concat (and sound (format " [%s]" sound))
                       (and (alist-get 'loading ladybird--state) " [loading]")
                       (ladybird--conn-tag)))
         ;; The icon is about two columns wide.
         (room (max 0 (- (window-width) (string-width icon) (string-width tags)
                         (if ladybird--favicon 2 0))))
         (url-width (string-width url))
         ;; The origin and the mark that more follows.
         (least (min url-width room
                     (max 20 (1+ (string-width (ladybird--url-origin url))))))
         (program (ladybird--program-name ladybird--owner))
         (program (and program (<= (+ (string-width program) 3) (- room least))
                       (propertize (format " [%s]" program) 'help-echo
                                   "The program that opened this page and may act on it")))
         (room (- room (string-width (or program ""))))
         (title-room (- room least 3))
         (title (and (not (string-empty-p title)) (> title-room 3)
                     (truncate-string-to-width title title-room nil nil t)))
         (url-room (max least (- room (if title (+ 3 (string-width title)) 0)))))
    (string-replace
     "%" "%%"
     (concat icon
             (truncate-string-to-width url url-room nil nil t)
             (and title (concat " — " (propertize title 'face 'bold)))
             program
             tags))))

(defun ladybird--mode-line-process ()
  "Return the mode line tags of a page buffer.
The first says where keys go and switches that when clicked."
  (concat
   (propertize (if ladybird-command-mode ":Command" ":Page")
               'mouse-face 'mode-line-highlight
               'help-echo (if ladybird-command-mode
                              "Keys are commands; mouse-1: send them to the page"
                            "Keys go to the page; mouse-1: command mode")
               'local-map (make-mode-line-mouse-map
                           'mouse-1 #'ladybird-mode-line-toggle))
   (and (ladybird--observing-p)
        (propertize ":Observing" 'help-echo
                    "The page gets no input: a program works on it"))
   (and ladybird--private ":Private")
   (and (alist-get 'loading ladybird--state) ":Loading")))

(defun ladybird-mode-line-toggle (event)
  "Switch `ladybird-command-mode' in the window of the mode line EVENT clicked."
  (declare (completion ignore))
  (interactive "e")
  (with-selected-window (posn-window (event-start event))
    (ladybird-command-mode 'toggle)))


;;; File links

(defconst ladybird--line-fragment-regexp
  (concat "\\`L?\\([0-9]+\\)\\(?:C\\([0-9]+\\)\\)?"
          "\\(?:-L?\\([0-9]+\\)\\(?:C[0-9]+\\)?\\)?\\'")
  "Match a line fragment of a file link: line, column, end line (groups 1-3).")

(defun ladybird--file-link (url)
  "Return (FILE LINE COLUMN END-LINE) if URL is a link to a file here.
It is when the current buffer's page is on the local server and URL is
a `file:' URL or an http URL of localhost whose path is the absolute
name of FILE, an existing file that is not a directory.  A fragment
`#L23', `#L23C5' or `#L23-L42' gives LINE, COLUMN and END-LINE as
numbers; the ones it does not give are nil.  Return nil otherwise."
  (when (and (stringp url) (null (car ladybird--host)))
    (let* ((parsed (url-generic-parse-url url))
           (type (downcase (or (url-type parsed) "")))
           (host (downcase (or (url-host parsed) "")))
           (file (and (if (equal type "file")
                          (member host '("" "localhost"))
                        (and (member type '("http" "https"))
                             (member host '("localhost" "127.0.0.1" "[::1]"))))
                      (decode-coding-string
                       (url-unhex-string (car (url-path-and-query parsed)))
                       'utf-8)))
           (fragment (url-target parsed))
           (number (lambda (group)
                     (and (match-string group fragment)
                          (string-to-number (match-string group fragment))))))
      (when (and file (file-name-absolute-p file) (file-regular-p file))
        (if (and fragment (string-match ladybird--line-fragment-regexp fragment))
            (list file (funcall number 1) (funcall number 2) (funcall number 3))
          (list file nil nil nil))))))

(defun ladybird--open-file-link (link)
  "Show the file of LINK, a list from `ladybird--file-link', in another window.
Point goes to its line and column, a line range becomes the region, and
the line or the range pulses."
  (pcase-let ((`(,file ,line ,column ,end-line) link))
    (find-file-other-window file)
    (when line
      (deactivate-mark)
      (goto-char (point-min))
      (forward-line (1- (if end-line (min line end-line) line)))
      (let ((start (point))
            (end (save-excursion
                   (forward-line (if end-line (1+ (abs (- end-line line))) 1))
                   (point))))
        (when end-line
          (push-mark end t t))
        (when column
          (move-to-column (max 0 (1- column))))
        (pulse-momentary-highlight-region start end)))))


;;; Mouse

(defun ladybird--event-buffer (posn)
  "Return the page buffer of the window POSN is in, or nil."
  (let ((window (posn-window posn)))
    (and (windowp window)
         (eq (buffer-local-value 'major-mode (window-buffer window))
             'ladybird-mode)
         (window-buffer window))))

(defun ladybird--mouse-posn-xy (posn &optional clamp)
  "Return POSN as (X . Y) in device pixels of the current buffer's canvas.
Return nil for a position off the canvas, unless CLAMP is non-nil: then
it is moved to the nearest canvas pixel, and a position in another
window gives the last position on the canvas."
  (when ladybird--canvas-size
    (let* ((window (posn-window posn))
           (here (and (windowp window)
                      (eq (window-buffer window) (current-buffer))))
           (xy (cond ((and here (posn-image posn) (not (posn-area posn)))
                      (posn-object-x-y posn))
                     ((and clamp here (not (posn-area posn)))
                      (posn-x-y posn)))))
      (cond
       (xy (setq ladybird--last-xy
                 (cons (max 0 (min (1- (car ladybird--canvas-size))
                                   (round (* (car xy) ladybird--dpr))))
                       (max 0 (min (1- (cdr ladybird--canvas-size))
                                   (round (* (cdr xy) ladybird--dpr)))))))
       (clamp ladybird--last-xy)))))

(defun ladybird--drop-pending-move ()
  "Forget the mouse movement held back in the current buffer."
  (when (timerp ladybird--move-timer)
    (cancel-timer ladybird--move-timer))
  (setq ladybird--move-timer nil
        ladybird--pending-move nil))

(defun ladybird--send-mouse (kind xy &rest fields)
  "Send a mouse message of KIND at XY, device pixels (X . Y).
FIELDS are further fields, an alist.  XY is nil for a `leave'."
  (setq ladybird--inside
        (and (apply #'ladybird--send-view "mouse" `(kind . ,kind)
                    (append (and xy `((x . ,(car xy)) (y . ,(cdr xy))))
                            fields))
             (not (equal kind "leave")))))

(defun ladybird--leave ()
  "Tell the page that the mouse left it and holds no button."
  (setq ladybird--buttons nil)
  (when ladybird--inside
    (ladybird--send-mouse "leave" nil)))

(defvar ladybird--drag-map
  (let ((map (make-sparse-keymap)))
    (define-key map [mouse-movement] #'ladybird-mouse-move)
    map)
  "Keymap active while a mouse button is held on a page.")

(defun ladybird--begin-drag-tracking ()
  "Report mouse movement until the next command that is not one."
  (setq ladybird--dragging t)
  (ladybird--sync-tracking t)
  (set-transient-map ladybird--drag-map
                     (lambda () (eq this-command 'ladybird-mouse-move))
                     (lambda ()
                       (setq ladybird--dragging nil)
                       (ladybird--sync-tracking t))))

(defun ladybird-mouse-down (event)
  "Send the button press EVENT to the page.
A press of the left button without modifiers on a link to a file here,
as `ladybird--file-link' finds it, shows the file in another window
instead; the page gets neither the press nor its release."
  (interactive "e")
  (when-let* ((posn (event-start event))
              (buffer (ladybird--event-buffer posn)))
    (select-window (posn-window posn))
    (with-current-buffer buffer
      (ladybird--check-input)
      (when-let* ((button (ladybird-keys-button event))
                  (xy (ladybird--mouse-posn-xy posn)))
        (if-let* ((link (and (equal button "left")
                             (zerop (ladybird-keys-modifiers
                                     (event-modifiers event)))
                             (ladybird--file-link ladybird--hover-url))))
            (ladybird--open-file-link link)
          (ladybird--drop-pending-move)
          (setq ladybird--last-buffer buffer
                ladybird--clicks (max 1 (min 3 (event-click-count event))))
          (cl-pushnew button ladybird--buttons :test #'equal)
          (ladybird--send-mouse
           "down" xy
           `(button . ,button)
           `(buttons . ,(vconcat ladybird--buttons))
           `(modifiers . ,(ladybird-keys-modifiers (event-modifiers event)))
           `(clicks . ,ladybird--clicks))
          (ladybird--begin-drag-tracking))))))

(defun ladybird-mouse-up (event)
  "Send the button release EVENT to the page that saw the press.
A release away from the last position sent is preceded by a movement
to it."
  (interactive "e")
  (when-let* ((button (ladybird-keys-button event))
              (buffer (or (seq-find (lambda (buffer)
                                      (member button
                                              (buffer-local-value
                                               'ladybird--buttons buffer)))
                                    (ladybird--buffers))
                          (ladybird--event-buffer (event-start event)))))
    (with-current-buffer buffer
      (when (member button ladybird--buttons)
        (ladybird--drop-pending-move)
        (let* ((sent ladybird--last-xy)
               (xy (ladybird--mouse-posn-xy (event-end event) t))
               (modifiers (ladybird-keys-modifiers (event-modifiers event))))
          ;; The page extends a selection or a drag on movements only.
          (unless (equal xy sent)
            (ladybird--send-mouse "move" xy
                                `(buttons . ,(vconcat ladybird--buttons))
                                `(modifiers . ,modifiers)))
          (setq ladybird--buttons (remove button ladybird--buttons))
          (ladybird--send-mouse "up" xy
                              `(button . ,button)
                              `(buttons . ,(vconcat ladybird--buttons))
                              `(modifiers . ,modifiers)
                              `(clicks . ,ladybird--clicks)))))))

(defun ladybird--send-move (event)
  "Send the mouse movement EVENT to the page of the current buffer.
A movement off the canvas with no button held is sent as a `leave'."
  (setq ladybird--last-move (float-time)
        ladybird--pending-move nil)
  (let ((xy (ladybird--mouse-posn-xy (event-start event) ladybird--buttons)))
    (cond
     (xy (ladybird--send-mouse
          "move" xy
          `(buttons . ,(vconcat ladybird--buttons))
          `(modifiers . ,(ladybird-keys-modifiers (event-modifiers event)))))
     (ladybird--inside (ladybird--send-mouse "leave" nil)))))

(defun ladybird--flush-move (buffer)
  "Send the mouse movement held back in BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq ladybird--move-timer nil)
      (when ladybird--pending-move
        (ladybird--send-move ladybird--pending-move)))))

(defun ladybird-mouse-move (event)
  "Send the mouse movement EVENT to the page.
Movements closer together than `ladybird-hover-interval' are held back;
the last one is always sent."
  (interactive "e")
  (let ((buffer (or (seq-find (lambda (buffer)
                                (buffer-local-value 'ladybird--buttons buffer))
                              (ladybird--buffers))
                    (ladybird--event-buffer (event-start event)))))
    (dolist (other (ladybird--buffers))
      (unless (eq other buffer)
        (with-current-buffer other
          (when (and ladybird--inside (not ladybird--buttons))
            (ladybird--send-mouse "leave" nil)))))
    (when buffer
      (with-current-buffer buffer
        (ladybird--show-hover)
        (let ((wait (- (+ ladybird--last-move ladybird-hover-interval)
                       (float-time))))
          (if (<= wait 0)
              (ladybird--send-move event)
            (setq ladybird--pending-move event)
            (unless (timerp ladybird--move-timer)
              (setq ladybird--move-timer
                    (run-at-time wait nil #'ladybird--flush-move buffer)))))))))

(defun ladybird--canvas-center ()
  "Return the middle of the current buffer's canvas, (X . Y)."
  (if ladybird--canvas-size
      (cons (/ (car ladybird--canvas-size) 2) (/ (cdr ladybird--canvas-size) 2))
    (cons 0 0)))

(defun ladybird--send-wheel (xy dx dy modifiers &optional precise)
  "Scroll the page at XY by DX and DY Emacs pixels.
Positive DY scrolls the content down, positive DX to the right.
MODIFIERS is the modifier bitmask; PRECISE marks pixel deltas of a
touchpad."
  (ladybird--check-input)
  (let ((inside ladybird--inside))
    (ladybird--send-mouse "wheel" xy
                        `(dx . ,(round (* dx ladybird--dpr)))
                        `(dy . ,(round (* dy ladybird--dpr)))
                        `(modifiers . ,modifiers)
                        `(precise . ,(ladybird--bool precise)))
    (setq ladybird--inside inside)))

(defun ladybird-wheel (event)
  "Send the wheel EVENT to the page."
  (interactive "e")
  (when-let* ((posn (event-start event))
              (buffer (ladybird--event-buffer posn)))
    (with-current-buffer buffer
      (let ((delta (ladybird-keys-wheel-delta
                    event (with-selected-window (posn-window posn)
                            (default-line-height)))))
        (ladybird--send-wheel (or (ladybird--mouse-posn-xy posn)
                                (ladybird--canvas-center))
                            (car delta) (cdr delta)
                            (ladybird-keys-modifiers (event-modifiers event))
                            (consp (nth 4 event)))))))

(defun ladybird--scroll (dx dy)
  "Scroll the page by DX and DY Emacs pixels at the canvas's middle."
  (ladybird--send-wheel (ladybird--canvas-center) dx dy 0))

(defun ladybird--scroll-step ()
  "Return the pixels a line scroll command moves."
  (or ladybird-scroll-step (* 3 (frame-char-height))))

(defun ladybird--scroll-page (arg)
  "Return the pixels a page scroll command with the raw prefix ARG moves.
The page of a program can be lower than its window."
  (let* ((height (window-body-height nil t))
         (height (if (and ladybird--program-page ladybird--canvas-size)
                     (min height (round (cdr ladybird--canvas-size) ladybird--dpr))
                   height))
         (page (max 1 (- height (frame-char-height)))))
    (cond ((null arg) page)
          ((eq arg '-) (- page))
          (t (* (prefix-numeric-value arg) (frame-char-height))))))

(defun ladybird-scroll-down-line (&optional n)
  "Scroll the page's content down by N steps of `ladybird-scroll-step'."
  (interactive "p")
  (ladybird--scroll 0 (* (or n 1) (ladybird--scroll-step))))

(defun ladybird-scroll-up-line (&optional n)
  "Scroll the page's content up by N steps of `ladybird-scroll-step'."
  (interactive "p")
  (ladybird--scroll 0 (- (* (or n 1) (ladybird--scroll-step)))))

(defun ladybird-scroll-right (&optional n)
  "Scroll the page's content right by N steps of `ladybird-scroll-step'."
  (interactive "p")
  (ladybird--scroll (* (or n 1) (ladybird--scroll-step)) 0))

(defun ladybird-scroll-left (&optional n)
  "Scroll the page's content left by N steps of `ladybird-scroll-step'."
  (interactive "p")
  (ladybird--scroll (- (* (or n 1) (ladybird--scroll-step))) 0))

(defun ladybird-scroll-down-page (&optional arg)
  "Scroll the page's content down by nearly a window height.
With a numeric prefix ARG scroll by that many text lines."
  (interactive "P")
  (ladybird--scroll 0 (ladybird--scroll-page arg)))

(defun ladybird-scroll-up-page (&optional arg)
  "Scroll the page's content up by nearly a window height.
With a numeric prefix ARG scroll by that many text lines."
  (interactive "P")
  (ladybird--scroll 0 (- (ladybird--scroll-page arg))))

(defun ladybird-scroll-top ()
  "Scroll to the top of the page."
  (interactive)
  (ladybird--scroll 0 -1000000))

(defun ladybird-scroll-bottom ()
  "Scroll to the bottom of the page."
  (interactive)
  (ladybird--scroll 0 1000000))


;;; Keys

(defconst ladybird--modifier-prefixes
  (let ((prefixes '("")))
    (dolist (modifier '("s-" "S-" "M-" "C-"))
      (setq prefixes (append prefixes
                             (mapcar (lambda (p) (concat modifier p)) prefixes))))
    prefixes)
  "Every combination of the C-, M-, S- and s- event prefixes.")

(defconst ladybird--function-keys
  '(return tab backspace delete deletechar escape insert left right up down home end
    prior next f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12
    kp-0 kp-1 kp-2 kp-3 kp-4 kp-5 kp-6 kp-7 kp-8 kp-9 kp-add kp-subtract
    kp-multiply kp-divide kp-decimal kp-enter kp-equal kp-space kp-tab
    kp-left kp-right kp-up kp-down kp-home kp-end kp-prior kp-next
    kp-insert kp-delete)
  "Function keys that go to the page with any modifiers.")

(defvar ladybird--input-method-events nil
  "The events an input method made of a key.")

(defun ladybird--read-input-method ()
  "Let the input method translate the next key, in the minibuffer."
  (interactive)
  (let ((key (pop unread-command-events)))
    (setq ladybird--input-method-events (funcall input-method-function key))
    (exit-minibuffer)))

(defun ladybird--input-method-events (event)
  "Return the events the current input method makes of EVENT.
An input method works in a buffer it can insert into, so it runs in
the minibuffer."
  (if (and current-input-method input-method-function (characterp event))
      (let ((ladybird--input-method-events nil)
            (minibuffer-local-map (make-keymap)))
        (define-key minibuffer-local-map [ladybird-input-method]
                    #'ladybird--read-input-method)
        (push event unread-command-events)
        (push 'ladybird-input-method unread-command-events)
        (read-from-minibuffer "" nil nil nil nil nil t)
        ladybird--input-method-events)
    (list event)))

(defun ladybird--send-key (spec)
  "Send SPEC, a value of `ladybird-keys-event', to the page.
A key is pressed and released at once."
  (pcase spec
    (`(text ,text) (ladybird--send-view "text" `(text . ,text)))
    (`(,key ,code-point ,modifiers)
     (ladybird--send-view "key" '(kind . "down") `(key . ,key)
                        `(code_point . ,code-point)
                        `(modifiers . ,modifiers) '(repeat . :false))
     (ladybird--send-view "key" '(kind . "up") `(key . ,key)
                        `(code_point . ,code-point)
                        `(modifiers . ,modifiers)))))

(defun ladybird--meta-prefixed-p ()
  "Return non-nil if the current key arrived as ESC and a key.
A terminal sends a Meta key that way."
  (let ((keys (this-single-command-keys)))
    (and (> (length keys) 1) (eql (aref keys 0) ?\e))))

(defun ladybird-send-key (&optional n)
  "Send the key that invoked this command to the page, N times.
With an input method the characters it produces are sent."
  (declare (completion ignore))
  (interactive "p")
  (ladybird--check-input)
  (setq ladybird--last-buffer (current-buffer))
  (let* ((meta (ladybird--meta-prefixed-p))
         (specs (delq nil (mapcar (lambda (event) (ladybird-keys-event event meta))
                                  (ladybird--input-method-events
                                   last-command-event)))))
    (dotimes (_ (max 1 (or n 1)))
      (mapc #'ladybird--send-key specs))))

(defun ladybird--platform ()
  "Return the platform of the current buffer's server: `macos' or `other'."
  (if (equal (alist-get 'platform
                        (alist-get 'host (and ladybird--conn
                                              (ladybird--conn-server-info
                                               ladybird--conn))))
             "macos")
      'macos
    'other))

(defun ladybird-send-edit-key (&optional n)
  "Do in the page what the invoking Emacs key does, N times.
The key is translated for the server's platform by
`ladybird-keys-editing'; a key that has no translation is sent as it is."
  (declare (completion ignore))
  (interactive "p")
  (ladybird--check-input)
  (setq ladybird--last-buffer (current-buffer))
  (let* ((event last-command-event)
         (event (if (and (ladybird--meta-prefixed-p) (integerp event))
                    (event-convert-list (list 'meta event))
                  event))
         (actions (ladybird-keys-editing event (ladybird--platform))))
    (if (null actions)
        (ladybird-send-key n)
      (dotimes (_ (max 1 (or n 1)))
        (dolist (action actions)
          (pcase action
            (`(edit ,op) (ladybird--send-view "edit" `(op . ,op)))
            (_ (ladybird--send-key action))))))))

(defun ladybird--read-raw-key (prompt)
  "Read a key with PROMPT and return it; \\`C-g' is read as a key too.
A graphical frame gives the event as it is, passing over mouse
movement.  In a terminal `read-key' decodes the escape sequences of
function keys, and an ESC it reads with a key behind it, as a terminal
sends a Meta key, is that key with Meta."
  (let ((inhibit-quit t))
    (prog1 (if (display-graphic-p)
               (let (event)
                 (while (mouse-movement-p (setq event (read-event prompt))))
                 event)
             (let ((key (read-key prompt))
                   (keys (this-command-keys-vector)))
               (if (and (eql key ?\e) (= (length keys) 2))
                   (event-apply-modifier (aref keys 1) 'meta 27 "M-")
                 key)))
      (setq quit-flag nil))))

(defun ladybird-send-next-key (&optional n)
  "Read a key and send it to the page as it is, N times.
The key goes to the page whatever Emacs binds it to, so that \\`C-x',
\\`C-c', \\`C-g' or \\`C-s' reach it, untranslated.  A mouse or wheel
event is handled as usual."
  (interactive "p" ladybird-mode)
  (ladybird--check-use)
  (let* ((event (ladybird--read-raw-key "Key for the page: "))
         (spec (and (not (consp event)) (ladybird-keys-event event))))
    (cond
     ((consp event) (push event unread-command-events))
     ((null spec)
      (message "ladybird: %s has no key for the page"
               (key-description (vector event))))
     (t (setq ladybird--last-buffer (current-buffer))
        (dotimes (_ (max 1 (or n 1)))
          (ladybird--send-key spec))))))

(defun ladybird--paste (text)
  "Paste the string TEXT into the page."
  (ladybird--check-input)
  (ladybird--send-view "paste" `(text . ,(substring-no-properties text))))

(defun ladybird-yank ()
  "Paste the latest kill into the page."
  (interactive nil ladybird-mode)
  (ladybird--paste (current-kill 0)))

(defun ladybird-yank-from-kill-ring (text)
  "Paste TEXT, interactively a kill that is read with completion, into the page."
  (interactive (ladybird--read-args ladybird--private
                 (list (read-from-kill-ring "Paste into the page: ")))
               ladybird-mode)
  (ladybird--paste text))

(defun ladybird-xterm-paste (event)
  "Paste the text of the terminal's paste EVENT into the page."
  (interactive "e")
  (when-let* ((text (nth 1 event))
              ((stringp text)))
    (ladybird--paste text)))

(defun ladybird-copy-selection ()
  "Copy the page's selected text to the kill ring."
  (interactive nil ladybird-mode)
  (unless (and ladybird--view (ladybird--ready-p ladybird--conn))
    (user-error "This page is not connected"))
  (ladybird--request ladybird--conn "request_selection" `((view . ,ladybird--view))
                   (lambda (msg)
                     (let ((text (or (alist-get 'text msg) "")))
                       (cond
                        ((equal (alist-get 'type msg) "error")
                         (message "ladybird: %s" (alist-get 'message msg)))
                        ((string-empty-p text)
                         (message "The page has no selection"))
                        (t (kill-new text)
                           (message "Copied the page's selection")))))))

(defun ladybird-cut-selection ()
  "Move the selected text of the page's focused field to the kill ring."
  (interactive nil ladybird-mode)
  (ladybird--check-input)
  (ladybird--send-view "edit" '(op . "cut")))

(defun ladybird-select-all ()
  "Select everything in the page, or in its focused field."
  (interactive nil ladybird-mode)
  (ladybird--check-input)
  (ladybird--send-view "edit" '(op . "select_all")))

(defun ladybird-focus-next (&optional n)
  "Move the page's focus to the next link or field, N times.
This is the page's \\`TAB'."
  (interactive "p" ladybird-mode)
  (ladybird--check-use)
  (dotimes (_ (max 1 (or n 1)))
    (ladybird--send-key '("Tab" 9 0))))

(defun ladybird-focus-previous (&optional n)
  "Move the page's focus to the previous link or field, N times.
This is the page's \\`S-TAB'."
  (interactive "p" ladybird-mode)
  (ladybird--check-use)
  (dotimes (_ (max 1 (or n 1)))
    (ladybird--send-key `("Tab" 9 ,ladybird-keys-shift))))

(defcustom ladybird-translated-keys
  '("C-a" "C-e" "C-k" "C-d" "M-b" "M-f" "M-d" "M-DEL" "M-<backspace>"
    "C-<backspace>" "C-z" "C-/" "C-_" "C-?"
    "C-n" "C-p" "C-b" "C-f" "C-v" "M-v" "M-<" "M->")
  "Emacs editing and motion keys that do their job in the page.
Each is a string for `kbd'.  A key is translated to what does the same
in a browser on the server's platform: in a text field \\`C-a' and
\\`C-e' move to the start and the end of the line, \\`C-d' deletes a
character, \\`C-k' the rest of the line, \\`M-b' and \\`M-f' move by
words, \\`M-d', \\`M-DEL' and \\`C-<backspace>' delete a word, \\`C-z',
\\`C-/' and \\`C-_' undo and \\`C-?' redoes; \\`C-n', \\`C-p', \\`C-b' and
\\`C-f' are the cursor keys, \\`C-v' and \\`M-v' page down and up, and
\\`M-<' and \\`M->' go to the top and the bottom of the field or the
page.  Without a focused field the cursor keys, the page keys, \\`C-a'
and \\`C-e' scroll the page.  \\`C-M-_' and \\`C-S-z' (redo) can be added;
a key without a translation is sent as it is.  A key not in the list
keeps its Emacs meaning.  Set this with `setopt' or Custom, which
rebuild the keymap."
  :type '(repeat string)
  :group 'ladybird
  :set (lambda (symbol value)
         (set-default symbol value)
         (when (fboundp 'ladybird--rebuild-page-map)
           (ladybird--rebuild-page-map))))

(defcustom ladybird-emacs-keys '("<f1>" "<f3>" "<f4>" "<f10>" "<f11>")
  "Keys that keep their Emacs meaning in a page buffer.
Each is a string for `kbd'.  The defaults are help, the keyboard macro
keys, the menu bar and full screen; without them these keys go to the
page.  A key here wins over `ladybird-translated-keys'.  Set this with
`setopt' or Custom, which rebuild the keymap."
  :type '(repeat string)
  :group 'ladybird
  :set (lambda (symbol value)
         (set-default symbol value)
         (when (fboundp 'ladybird--rebuild-page-map)
           (ladybird--rebuild-page-map))))

(defun ladybird--build-page-map ()
  "Return the keymap of what `ladybird-mode' sends to the page.
That is the mouse and the wheel, the keys that insert themselves, the
function keys with any modifiers and `ladybird-translated-keys', less
`ladybird-emacs-keys'."
  (let ((map (make-sparse-keymap)))
    (dolist (prefix ladybird--modifier-prefixes)
      (dolist (button '("1" "2" "3" "8" "9"))
        (dolist (count '("" "double-" "triple-"))
          (define-key map (vector (intern (concat prefix count "down-mouse-"
                                                  button)))
                      #'ladybird-mouse-down)
          (define-key map (vector (intern (concat prefix count "mouse-" button)))
                      #'ladybird-mouse-up)
          (define-key map (vector (intern (concat prefix count "drag-mouse-"
                                                  button)))
                      #'ladybird-mouse-up)))
      (dolist (wheel '("wheel-up" "wheel-down" "wheel-left" "wheel-right"
                       "mouse-4" "mouse-5" "mouse-6" "mouse-7"))
        (define-key map (vector (intern (concat prefix wheel))) #'ladybird-wheel))
      (dolist (key ladybird--function-keys)
        (define-key map (vector (intern (concat prefix (symbol-name key))))
                    #'ladybird-send-key)))
    (define-key map [mouse-movement] #'ladybird-mouse-move)
    (define-key map [remap self-insert-command] #'ladybird-send-key)
    ;; Without a binding of its own S-SPC would arrive as SPC.
    (dolist (key '("RET" "TAB" "DEL" "<backtab>" "S-SPC"))
      (define-key map (kbd key) #'ladybird-send-key))
    (dolist (key ladybird-translated-keys)
      (define-key map (kbd key) #'ladybird-send-edit-key))
    (define-key map [xterm-paste] #'ladybird-xterm-paste)
    (dolist (key ladybird-emacs-keys)
      (define-key map (kbd key) nil t))
    map))

(defvar ladybird--page-map (ladybird--build-page-map)
  "Keymap of what `ladybird-mode' sends to the page; the parent of its map.")

(defun ladybird--rebuild-page-map ()
  "Build `ladybird--page-map' again from the options."
  (when (boundp 'ladybird--page-map)
    (setcdr ladybird--page-map (cdr (ladybird--build-page-map)))))

(defun ladybird-zoom-adjust ()
  "Zoom the page by the last key typed, as `text-scale-adjust' does text.
\\`+' and \\`=' zoom in, \\`-' out and \\`0' back to the normal size; after
\\`C-x C-+', \\`C-x C--' or \\`C-x C-0' these keys alone zoom further."
  (interactive nil ladybird-mode)
  (pcase (event-basic-type last-command-event)
    ((or ?- 'kp-subtract) (ladybird-zoom-out))
    ((or ?0 'kp-0) (ladybird-zoom-reset))
    (_ (ladybird-zoom-in)))
  (set-transient-map
   (let ((map (make-sparse-keymap)))
     ;; The page map binds the keypad keys, which Emacs would otherwise
     ;; translate to these characters.
     (dolist (key '("+" "=" "-" "0" "<kp-add>" "<kp-equal>" "<kp-subtract>" "<kp-0>"))
       (define-key map (kbd key) #'ladybird-zoom-adjust))
     map)
   nil nil "Use %k for further zooming"))


;;; Command mode

(defun ladybird-command-mode-self-insert ()
  "Say how to type into the page again."
  (declare (completion ignore))
  (interactive)
  (user-error "%s" (substitute-command-keys
                    "Keys are commands here; \\`i' sends them to the page again")))

(defvar ladybird-command-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map [remap self-insert-command] #'ladybird-command-mode-self-insert)
    (define-key map "i" #'ladybird-page-mode)
    (define-key map (kbd "RET") #'ladybird-page-mode)
    ;; The page map binds <return> and <backspace>, which Emacs would
    ;; otherwise translate to RET and DEL.
    (define-key map [return] #'ladybird-page-mode)
    (define-key map [kp-enter] #'ladybird-page-mode)
    (define-key map [backspace] #'ladybird-scroll-up-page)
    (define-key map "n" #'ladybird-scroll-down-line)
    (define-key map "p" #'ladybird-scroll-up-line)
    (define-key map " " #'ladybird-scroll-down-page)
    (define-key map (kbd "S-SPC") #'ladybird-scroll-up-page)
    (define-key map (kbd "DEL") #'ladybird-scroll-up-page)
    (define-key map "<" #'ladybird-scroll-top)
    (define-key map ">" #'ladybird-scroll-bottom)
    (dolist (binding '(([down] . ladybird-scroll-down-line)
                       ([up] . ladybird-scroll-up-line)
                       ([left] . ladybird-scroll-left)
                       ([right] . ladybird-scroll-right)
                       ([next] . ladybird-scroll-down-page)
                       ([prior] . ladybird-scroll-up-page)
                       ("\C-n" . ladybird-scroll-down-line)
                       ("\C-p" . ladybird-scroll-up-line)
                       ("\C-b" . ladybird-scroll-left)
                       ("\C-f" . ladybird-scroll-right)
                       ("\C-v" . ladybird-scroll-down-page)
                       ("\M-v" . ladybird-scroll-up-page)
                       ("\M-<" . ladybird-scroll-top)
                       ("\M->" . ladybird-scroll-bottom)))
      (define-key map (car binding) (cdr binding)))
    (define-key map "g" #'ladybird-goto-url)
    (define-key map "r" #'ladybird-reload)
    (define-key map "R" #'ladybird-reload-bypass-cache)
    (define-key map "k" #'ladybird-stop)
    (define-key map "s" #'ladybird-switch-to-page)
    (define-key map "b" #'ladybird-back)
    (define-key map "f" #'ladybird-forward)
    (define-key map "+" #'ladybird-zoom-in)
    (define-key map "=" #'ladybird-zoom-in)
    (define-key map "-" #'ladybird-zoom-out)
    (define-key map "0" #'ladybird-zoom-reset)
    (define-key map "D" #'ladybird-toggle-force-dark)
    (define-key map "B" #'ladybird-toggle-content-blocking)
    (define-key map "m" #'ladybird-toggle-mute)
    (define-key map "t" #'ladybird-toggle-observe)
    (define-key map "w" #'ladybird-copy-url)
    (define-key map "c" #'ladybird-new-buffer)
    (define-key map "u" #'ladybird-reopen)
    (define-key map "S" #'ladybird-screenshot)
    (define-key map "v" #'ladybird-view-source)
    (define-key map "o" #'ladybird-follow-hint)
    (define-key map "O" #'ladybird-follow-hint-new-buffer)
    (define-key map "l" #'ladybird-follow-link)
    (define-key map "q" #'ladybird-quit)
    (define-key map "Q" #'ladybird-close)
    (define-key map "d" #'ladybird-detach)
    (define-key map "a" #'ladybird-attach)
    map)
  "Keymap of `ladybird-command-mode'.")

(define-minor-mode ladybird-command-mode
  "Make single keys commands in a page buffer.
Keys that insert themselves and the motion keys are commands instead
of going to the page; other self-inserting keys say how to type into
the page again.  The page buffer's \\`C-c' commands, the mouse and the
wheel work as in page mode.

A text field of the page that gets the focus turns the mode off, and
it comes back when no field has the focus; see
`ladybird-field-focus-functions'.  The mode switched on by hand while a
field has the focus stays; page mode switched on by hand there also
ends when no field has the focus.

\\{ladybird-command-mode-map}"
  :lighter nil
  :keymap ladybird-command-mode-map
  :interactive (ladybird-mode)
  (unless (eq ladybird-command-mode ladybird--command-mode-was)
    (setq ladybird--command-mode-was ladybird-command-mode
          ladybird--field-hint nil
          ladybird--field-page-mode
          (and ladybird--field-focused (if ladybird-command-mode 'hand t))))
  (force-mode-line-update))

(defcustom ladybird-field-focus-functions (list #'ladybird-follow-field-focus)
  "Functions called as the focus moves into or out of the page's text fields.
Each is called in the page buffer with two arguments: FOCUSED is
non-nil when a field got the focus and nil when no field has it any
more, and ACTIVATION is non-nil when the user pressed a key or a
mouse button in the page in the last few seconds, unlike a focus that
autofocus or a script moves on its own.  ACTIVATION is nil also for a
key that moves the focus into a frame of another site.  A field that
got the focus without user input calls them again with ACTIVATION
when the user first presses a key or button while a field has the
focus; otherwise a focus moving from one field to another calls
nothing.  A text field is an editable input or textarea, or an
element or document that is editable.  An error a function signals is
reported and the others still run; once one kills the buffer, the
rest are not called.

The default, `ladybird-follow-field-focus', turns `ladybird-command-mode'
off while a field has the focus."
  :type 'hook
  :options (list #'ladybird-follow-field-focus)
  :group 'ladybird)

(defun ladybird--enter-field (&optional force)
  "Turn `ladybird-command-mode' off for a text field that got the focus.
Unless FORCE, command mode switched on by hand while a field has the
focus stays."
  (when (and ladybird-command-mode
             (or force (not (eq ladybird--field-page-mode 'hand))))
    (ladybird-command-mode -1)
    (setq ladybird--field-page-mode t)))

(defun ladybird-follow-field-focus (focused &optional _activation)
  "Leave `ladybird-command-mode' while a text field of the page has the focus.
FOCUSED non-nil turns the mode off for the field that got the focus;
nil turns it on again if it was turned off while a field had the focus,
by the field or by hand.  Command mode switched on by hand while a
field has the focus stays.  For `ladybird-field-focus-functions'."
  (cond (focused (ladybird--enter-field))
        ((eq ladybird--field-page-mode t) (ladybird-command-mode 1))))

(defun ladybird--set-field-focus (enabled activation)
  "Take ENABLED and ACTIVATION of `ime' as the state of the page's fields.
Run `ladybird-field-focus-functions' when that changes."
  (let ((focus (cond ((not enabled) nil)
                     ((or activation (eq ladybird--field-focused 'user)) 'user)
                     (t 'page))))
    (unless (eq focus ladybird--field-focused)
      (setq ladybird--field-focused focus
            ladybird--field-hint nil)
      (when (and (not focus) (eq ladybird--field-page-mode 'hand))
        (setq ladybird--field-page-mode nil))
      (ladybird--run-functions 'ladybird-field-focus-functions
                               (and focus t) activation))))

(ladybird--defhandler "ime" (conn msg)
  "Follow the focus into and out of the text fields of a page on CONN.
See `ladybird-field-focus-functions'.  In a page that is observed it is
the program that moves the focus."
  (ladybird--with-view conn msg
    (unless (ladybird--observing-p)
      (ladybird--set-field-focus (alist-get 'enabled msg)
                                 (and (alist-get 'activation msg) t)))))

(defun ladybird-page-mode ()
  "Send keys to the page again: turn `ladybird-command-mode' off."
  (interactive nil ladybird-mode)
  (ladybird--check-input)
  (when ladybird-command-mode
    (ladybird-command-mode -1)))


;;; Page hooks

(defcustom ladybird-load-finished-functions nil
  "Functions called when a page has finished loading, with its URL.
Each is called in the page buffer, where the URL and the title are those
of the page.  A load that was cancelled and one that ended on an error
page call them too, one ended by `ladybird-stop' does not.

Like those of the other hooks about pages the functions run in a
process filter: they can call `ladybird-eval', but neither wait, as
`ladybird-eval-sync' does, nor ask the user something.  An error one
signals is reported and the others still run; once one kills the
buffer, the rest are not called."
  :type 'hook
  :group 'ladybird)

(defcustom ladybird-url-changed-functions nil
  "Functions called when the URL of a page changes, with the new URL.
A load changes the URL as it starts, when the buffer still shows the
page before it; see `ladybird-load-finished-functions' for its end and
for how the functions are called."
  :type 'hook
  :group 'ladybird)

(defcustom ladybird-title-changed-functions nil
  "Functions called when the title of a page changes, with the new title.
See `ladybird-load-finished-functions' for how they are called."
  :type 'hook
  :group 'ladybird)

(defcustom ladybird-console-functions nil
  "Functions called with the console output of a page.
The two arguments are strings: the level, one of \"log\", \"info\",
\"warn\", \"error\", \"debug\" and \"trace\", and the text.  A page sends
its output while `ladybird-toggle-console' or `ladybird-repl' has it
on, beginning with what the server kept of its output from before.
See `ladybird-load-finished-functions' for how they are called."
  :type 'hook
  :group 'ladybird)

(defcustom ladybird-view-closed-functions nil
  "Functions called when a page was closed, before its buffer is killed.
The argument is the server's reason, \"closed\" for a page that closed
itself.  The buffer still has the page's URL and title, but no page to
run a script in.  A buffer killed in Emacs runs only `kill-buffer-hook'.  See
`ladybird-load-finished-functions' for how they are called."
  :type 'hook
  :group 'ladybird)

(defcustom ladybird-pages-changed-hook nil
  "Hook run after a page opened, closed or changed.
`ladybird-pages' has the pages.  Unlike those of the other hooks the
functions run from a timer, in no particular buffer, and once for all
changes of a tenth of a second."
  :type 'hook
  :group 'ladybird)


;;; Major mode

(defcustom ladybird-initial-mode 'command
  "Where the keys of a new page buffer go.
`command' starts the buffer in `ladybird-command-mode', where single
keys are commands; `page' sends them to the page."
  :type '(choice (const :tag "Command mode" command)
                 (const :tag "To the page" page))
  :group 'ladybird)

(defvar ladybird-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map ladybird--page-map)
    (define-key map [remap tab-line-new-tab] #'ladybird-tab-line-new-tab)
    (define-key map (kbd "C-c C-l") #'ladybird-goto-url)
    (define-key map (kbd "C-c C-o") #'ladybird-follow-hint)
    (define-key map (kbd "M-g l") #'ladybird-follow-link)
    (define-key map (kbd "C-c C-b") #'ladybird-back)
    (define-key map (kbd "C-c C-f") #'ladybird-forward)
    (define-key map (kbd "C-c C-r") #'ladybird-reload)
    (define-key map (kbd "C-c C-k") #'ladybird-stop)
    (define-key map (kbd "C-c C-s") #'ladybird-switch-to-page)
    (define-key map (kbd "C-c C-d") #'ladybird-detach)
    (define-key map (kbd "C-c C-a") #'ladybird-attach)
    (define-key map (kbd "C-c C-w") #'ladybird-copy-url)
    (define-key map (kbd "C-c C-t") #'ladybird-toggle-console)
    (define-key map (kbd "C-c C-v") #'ladybird-toggle-observe)
    (define-key map (kbd "C-c C-n") #'ladybird-focus-next)
    (define-key map (kbd "C-c C-p") #'ladybird-focus-previous)
    (define-key map (kbd "C-c C-q") #'ladybird-send-next-key)
    (define-key map [remap quoted-insert] #'ladybird-send-next-key)
    (define-key map (kbd "C-c C-y") #'ladybird-yank)
    (define-key map (kbd "C-y") #'ladybird-yank)
    (define-key map (kbd "M-y") #'ladybird-yank-from-kill-ring)
    (define-key map (kbd "C-c '") #'ladybird-edit-field)
    (define-key map (kbd "C-c C-u") #'ladybird-fill-login)
    (define-key map (kbd "C-c C-e") #'ladybird-command-mode)
    (define-key map (kbd "C-c C-j") #'ladybird-page-mode)
    (define-key map (kbd "C-s") #'ladybird-find)
    (define-key map (kbd "C-r") #'ladybird-find-backward)
    (define-key map (kbd "M-s n") #'ladybird-find-next)
    (define-key map (kbd "M-s p") #'ladybird-find-previous)
    (define-key map (kbd "M-w") #'ladybird-copy-selection)
    (define-key map (kbd "C-w") #'ladybird-cut-selection)
    (define-key map [remap mark-whole-buffer] #'ladybird-select-all)
    ;; `scroll-other-window' looks these up in the page buffer.
    (define-key map [remap scroll-up-command] #'ladybird-scroll-down-page)
    (define-key map [remap scroll-down-command] #'ladybird-scroll-up-page)
    (define-key map [remap text-scale-adjust] #'ladybird-zoom-adjust)
    map)
  "Keymap of `ladybird-mode'.
Its parent `ladybird--page-map' sends keys and mouse events to the page.")

(define-derived-mode ladybird-mode nil "Ladybird"
  "Major mode of buffers that show a page rendered by a Ladybird server.
A new buffer starts in `ladybird-command-mode' unless
`ladybird-initial-mode' says otherwise.  Outside it keys go to the
page: those that insert themselves, \\`RET', \\`TAB', \\`DEL', the cursor
and function keys, and the Emacs editing and motion keys of
`ladybird-translated-keys', translated for the server's platform.  The
mouse and the wheel act on the page.  Other keys, such as \\`C-x',
\\`C-h', \\`M-x', \\`C-u' and \\`C-g', keep their Emacs meaning.
\\<ladybird-mode-map>
  \\[ladybird-goto-url]  open a URL; with a prefix argument in a new buffer
  \\[ladybird-follow-hint]  activate a link, button or field by its label
  \\[ladybird-follow-link]  follow a link by its text or URL
  \\[ladybird-back], \\[ladybird-forward]  back, forward
  \\[ladybird-reload]  reload; with a prefix argument bypass the cache
  \\[ladybird-stop]  stop loading
  \\[ladybird-switch-to-page]  switch to another page by its title or URL
  \\[ladybird-detach]  detach from the server, which keeps the pages open
  \\[ladybird-attach]  give a page of the server without a buffer one
  \\[ladybird-copy-url]  copy the page's URL
  \\[ladybird-toggle-console]  console output on or off
  \\[ladybird-toggle-observe]  use a program's page, or only observe it again
  \\[ladybird-focus-next], \\[ladybird-focus-previous]  focus the next, the previous link or field
  \\[ladybird-send-next-key], \\`C-q'  send the next key to the page as it is
  \\[ladybird-yank], \\[ladybird-yank-from-kill-ring]  paste the latest kill, a chosen one
  \\[ladybird-edit-field]  edit the text of the focused field in a buffer
  \\[ladybird-fill-login]  fill in the login that `auth-sources' has for the site
  \\[ladybird-copy-selection], \\[ladybird-cut-selection]  copy the page's selection, cut it from a field
  \\[ladybird-select-all]  select all
  \\[ladybird-find], \\[ladybird-find-backward]  find in the page
  \\[ladybird-find-next], \\[ladybird-find-previous]  next, previous match
  \\`C-x C-+', \\`C-x C--', \\`C-x C-0'  zoom in, out, back
  \\[ladybird-command-mode]  `ladybird-command-mode': single keys are commands
  \\[ladybird-page-mode]  send keys to the page again

Killing the buffer closes the page, unless a program opened it, see
`ladybird-toggle-observe'.  \\[ladybird-detach] kills the page buffers
of a server on a socket and leaves their pages open there; with a
prefix argument only this buffer."
  :interactive nil
  (setq buffer-read-only t)
  (setq-local cursor-type nil
              cursor-in-non-selected-windows nil
              truncate-lines t
              line-spacing nil
              show-trailing-whitespace nil
              scroll-margin 0
              left-fringe-width 0
              right-fringe-width 0
              left-margin-width 0
              right-margin-width 0
              fringe-indicator-alist nil
              mode-line-process '(:eval (ladybird--mode-line-process))
              bookmark-make-record-function #'ladybird-bookmark-make-record
              revert-buffer-function #'ladybird--revert
              imenu-create-index-function #'ladybird--imenu-index
              imenu-auto-rescan t
              imenu-max-item-length nil
              imenu-space-replacement nil
              ;; `which-function-mode' would ask the page in an idle timer.
              which-func-mode nil
              thing-at-point-provider-alist
              (cons '(url . ladybird--url-at-point) thing-at-point-provider-alist))
  (when ladybird-header-line
    (setq-local header-line-format '(:eval (ladybird--header-line))))
  (setq ladybird--page-id (cl-incf ladybird--page-serial))
  (setq-local tab-line-tabs-function #'ladybird--tab-line-tabs
              tab-line-close-tab-function #'kill-buffer
              tab-line-new-button-functions (list #'ladybird--tab-line-tabs))
  (add-hook 'window-size-change-functions #'ladybird--window-size-changed nil t)
  ;; Global: a window that stops showing a page runs the hooks of the
  ;; buffer it shows now.
  (add-hook 'window-buffer-change-functions #'ladybird--window-buffer-changed)
  (add-hook 'delete-frame-functions #'ladybird--schedule-update)
  (add-hook 'enable-theme-functions #'ladybird--theme-changed)
  (add-hook 'disable-theme-functions #'ladybird--theme-changed)
  (add-hook 'after-make-frame-functions #'ladybird--theme-changed)
  (ladybird--follow-frame-visibility)
  (add-hook 'window-selection-change-functions #'ladybird--selection-changed
            nil t)
  (add-hook 'kill-buffer-hook #'ladybird--kill nil t)
  (add-hook 'post-command-hook #'ladybird--after-command)
  (remove-function after-focus-change-function #'ladybird--focus-changed)
  (add-function :after after-focus-change-function #'ladybird--focus-changed)
  (when (eq ladybird-initial-mode 'command)
    (ladybird-command-mode 1)))

(put 'ladybird-mode 'mode-class 'special)


;;; Commands

;;;###autoload
(defun ladybird-start-server ()
  "Start this machine's server on the default socket, in the background.
The server is `ladybird-program' with --server-default-socket and
--server-background: it runs in a session of its own and keeps its
pages when Emacs exits.  This waits until the socket accepts
connections; \\[keyboard-quit] stops only the waiting, and the echo
area tells how the start ended.  When the server cannot start, and
none accepts connections on the socket afterwards, this signals an
error with the last line the start wrote to its standard error.  A
server that runs there already is left as it is.  The pages that
`ladybird', `ladybird-browse-url' and `ladybird-connect' open next go to
the server on the socket.  Pages open on a server over standard input
and output stay there, and so do the pages opened from them, such as
new buffers, links followed in a new buffer and windows they open.
Return the socket, see `ladybird-default-socket'."
  (interactive)
  (let ((socket (ladybird-default-socket)))
    (if (ladybird--socket-live-p socket)
        (message "%s" (ladybird--started-message socket nil))
      (let* ((command (append (ladybird--server-command '(:kind local))
                              '("--server-default-socket" "--server-background")))
             (read-process-output-max (* 1024 1024))
             (stderr (ladybird--stderr-process))
             (output "")
             (waiting t)
             (reported nil)
             (process nil)
             (finish (lambda ()
                       ;; Read what the start said before the pipe goes away.
                       (when (process-live-p stderr)
                         (accept-process-output stderr 0 nil 1))
                       (delete-process stderr)))
             ;; A start left by \[keyboard-quit] says how it ended.
             (report (lambda ()
                       (unless reported
                         (setq reported t)
                         (funcall finish)
                         (message "%s" (or (ladybird--started-message
                                            socket (process-exit-status process)
                                            output)
                                           (format "ladybird: cannot start a \
server on %s%s" socket (ladybird--stderr-note (ladybird--last-line output)))))))))
        (set-process-filter stderr (lambda (pipe text)
                                     (setq output (concat output text))
                                     (internal-default-process-filter pipe text)))
        (setq process
              (condition-case err
                  (make-process
                   :name "ladybird start" :buffer nil :command command
                   :connection-type 'pipe :noquery t :stderr stderr
                   :sentinel
                   (lambda (process _change)
                     (unless (process-live-p process)
                       (funcall finish)
                       (unless waiting
                         (funcall report)))))
                (error (delete-process stderr)
                       (signal (car err) (cdr err)))))
        (message "ladybird: starting a server on %s..." socket)
        (unwind-protect
            (progn (while (process-live-p process)
                     (accept-process-output process 0.1))
                   ;; The end is reported below, also when the sentinel
                   ;; has not run yet.
                   (setq waiting nil
                         reported t))
          ;; Left waiting, the start reports when it ends, or now if
          ;; it ended already.
          (when waiting
            (setq waiting nil)
            (unless (process-live-p process)
              (funcall report))))
        (funcall finish)
        ;; Ended, but Emacs may not have taken note of that yet.
        (delete-process process)
        (message "%s" (or (ladybird--started-message
                           socket (process-exit-status process) output)
                          (error "Cannot start a server on %s%s" socket
                                 (ladybird--stderr-note
                                  (ladybird--last-line output)))))))
    socket))

(defun ladybird--started-message (socket status &optional output)
  "Return the message on the start of a server on SOCKET, or nil if it failed.
STATUS is the exit status of the start and OUTPUT what it wrote to its
standard error; a nil STATUS is no start.  A start that failed while a
server accepts connections on SOCKET found one there already.  The
message says where pages open on a server over standard input and
output stay."
  (let ((line (ladybird--last-line (or output "")))
        (pages (apply #'+ (mapcar (lambda (conn)
                                    (if (and (ladybird--stdio-conn-p conn)
                                             (not (eq (ladybird--conn-state conn)
                                                      'closed)))
                                        (hash-table-count (ladybird--conn-views conn))
                                      0))
                                  ladybird--conns))))
    (when (or (eql status 0) (ladybird--socket-live-p socket))
      (concat
       (if (eql status 0)
           (format "ladybird: started a server on %s" socket)
         (format "ladybird: a server runs on %s already" socket))
       (if (and (eql status 0) line
                (string-match "\\`zweipunkt logs to \\(.+\\)" line))
           (format ", logging to %s" (match-string 1 line))
         "")
       (pcase pages
         (0 "")
         (1 "; new pages open there, the page open over stdio stays until \
it is closed")
         (_ (format "; new pages open there, the %d pages open over stdio stay \
until they are closed" pages)))))))

;;;###autoload
(defun ladybird-stop-server (&optional ask)
  "Stop this machine's server on the default socket.
The server ends with all its pages, also for another client and for
programs that drive pages on it, such as agents.  With ASK, as
interactively, this asks first and says how many pages close.  The
connection of this Emacs to the server closes as with `ladybird-detach':
it is not dialled again, and its page buffers are killed.  The echo
area tells how it ended, and that no server is on the socket when
none is.

Signal an error when the server does not stop: one without
\"shut_down\" in its features cannot be stopped this way, and one
that does not answer within `ladybird-connect-timeout' seconds is
taken for stuck.  The connection and the page buffers stay then.

A server over standard input and output is not on the socket; it
ends with its connection."
  (interactive (list t))
  (let ((socket (ladybird-default-socket)))
    (if (not (ladybird--socket-live-p socket))
        (message "ladybird: no server on %s" socket)
      (let ((control (ladybird--control-open socket)))
        (unwind-protect
            (let ((welcome (ladybird--control-read control)))
              (unless (equal (alist-get 'type welcome) "welcome")
                (error "The server on %s takes no control connection%s" socket
                       (if-let* ((reason (alist-get 'reason welcome)))
                           (concat ": " reason)
                         "")))
              (unless (seq-contains-p (alist-get 'features welcome) "shut_down")
                (user-error "The server on %s cannot be stopped from Emacs; \
end its process" socket))
              (ladybird--control-send control '((type . "request_views")
                                                (request . 1)))
              (let* ((views (ladybird--control-read control))
                     (pages (length (alist-get 'views views))))
                (unless (equal (alist-get 'type views) "views")
                  (error "The server on %s does not answer" socket))
                (when (or (not ask)
                          (y-or-n-p (format "Stop the server on %s and close \
its %d page%s? " socket pages (if (= pages 1) "" "s"))))
                  (ladybird--control-send control '((type . "shut_down")
                                                    (request . 2)))
                  (let ((answer (ladybird--control-read control)))
                    (when (equal (alist-get 'type answer) "error")
                      (error "The server on %s did not stop: %s" socket
                             (alist-get 'message answer)))
                    ;; The stream ends once the server has shut down.
                    (when answer
                      (ladybird--control-read control)))
                  (when (process-live-p control)
                    (error "The server on %s did not stop" socket))
                  ;; A closed connection sends nothing: the buffers go
                  ;; without a `close_view'.
                  (dolist (conn (ladybird--socket-conns socket))
                    (let ((buffers (ladybird--buffers conn)))
                      (ladybird--disconnect conn)
                      (mapc #'kill-buffer buffers)))
                  (message "ladybird: stopped the server on %s" socket))))
          (delete-process control))))))

(defun ladybird--socket-conns (path)
  "Return the connections that dialled the Unix socket PATH."
  (seq-filter (lambda (conn)
                (let ((dialed (ladybird--conn-dialed conn)))
                  (and (eq (plist-get dialed :kind) 'unix)
                       (equal (plist-get dialed :path) path))))
              ladybird--conns))

(defun ladybird--new-stdio-host-p (host)
  "Return non-nil if HOST is the local server over stdio and none is connected.
HOST is a (LABEL ENDPOINT...) list; it is when its label is nil, its
endpoint is `ladybird-program' over standard input and output, and
neither a connection to the local server nor one with HOST's endpoints,
such as a host of `ladybird-hosts' with the endpoint \"local\", is open."
  (and (null (car host)) (equal (cdr host) '((:kind local)))
       (not (ladybird--local-conn))
       (let ((conn (ladybird--find-conn host)))
         (or (null conn) (eq (ladybird--conn-state conn) 'closed)))))

(defun ladybird--local-host (host &optional quiet)
  "Return HOST, or the server on the default socket that replaces it.
HOST is a (LABEL ENDPOINT...) list.  HOST of `ladybird--new-stdio-host-p'
is replaced as `ladybird-autostart-server' says; when it is not, the
echo area says that its pages end with Emacs, unless QUIET is non-nil.
Signal an error, before offering or starting a server, when the native
module is not loaded."
  (if (not (ladybird--new-stdio-host-p host))
      host
    (ladybird--ensure-module)
    (if (and ladybird-autostart-server
             (or (eq ladybird-autostart-server t)
                 ;; Batch Emacs has nobody to answer.
                 (and (not noninteractive)
                      (y-or-n-p "No Ladybird server is running.  Start one? "))))
        (list nil (list :kind 'unix :path (ladybird-start-server)))
      (unless quiet
        (message "ladybird: no server on %s; pages end with Emacs"
                 (ladybird-default-socket)))
      host)))

(defun ladybird--no-server ()
  "Signal that there is no server to open pages on."
  (user-error "No local server: none usable on %s and %s is not installed%s%s"
              (ladybird-default-socket) (or ladybird-program "zweipunkt")
              (if (ladybird--server-installable-p)
                  (substitute-command-keys "; \\[ladybird-install] installs it")
                "")
              (if (ladybird--hosts t)
                  "; a prefix argument or `ladybird-default-host' picks \
another host"
                "")))

(defun ladybird--offer-server ()
  "Offer to install the server and return the local host it makes.
Signal an error when nothing is installed.  This asks only when the
installed server would be the local one and `ladybird-autostart-server'
is non-nil, not in batch Emacs, and not without the native module."
  (unless (and (ladybird--server-installable-p)
               ladybird-autostart-server
               (not noninteractive)
               (progn
                 (ladybird--ensure-module)
                 (y-or-n-p (format "No Ladybird server is installed.  \
Download zweipunkt %s? " ladybird--wanted-server-version))))
    (ladybird--no-server))
  (ladybird--install-server ladybird--wanted-server-version)
  (car (ladybird--hosts)))

(defun ladybird--host (label &optional quiet)
  "Return the host with LABEL, a (LABEL ENDPOINT...) list.
A nil LABEL is the host `ladybird-default-host' says.  The local server
is passed through `ladybird--local-host', with QUIET."
  (if-let* ((label (if (stringp label)
                       label
                     (and (stringp ladybird-default-host) ladybird-default-host))))
      (or (assoc label (ladybird--hosts t))
          (user-error "No host %s in `ladybird-hosts'" label))
    (let ((hosts (ladybird--hosts)))
      (cond
       ((and (eq ladybird-default-host 'ask)
             (or (cdr hosts) (caar hosts)))
        (ladybird--read-host hosts quiet))
       ((or (not hosts) (caar hosts))
        (ladybird--local-host (ladybird--offer-server) quiet))
       (t (ladybird--local-host (car hosts) quiet))))))

(defun ladybird--read-host (&optional hosts quiet)
  "Read one of HOSTS, by default all hosts, and return it.
The local server is passed through `ladybird--local-host', with QUIET."
  (let* ((hosts (or hosts (ladybird--hosts) (list (ladybird--offer-server))))
         (names (mapcar (lambda (host) (cons (or (car host) "local") host))
                        hosts)))
    (ladybird--local-host
     (cdr (assoc (completing-read "Host: " names nil t nil nil (caar names))
                 names))
     quiet)))

(defun ladybird--display-new-page (buffer)
  "Show BUFFER, a new page buffer, as `ladybird-new-page-display' says."
  (pcase ladybird-new-page-display
    ('background
     (unless (display-buffer buffer '(display-buffer-no-window
                                      (allow-no-window . t)))
       (message "ladybird: %s opens in the background" (buffer-name buffer))))
    ('other-window
     (pop-to-buffer buffer '(nil (inhibit-same-window . t)))
     (setq ladybird--last-buffer buffer))
    (_ (pop-to-buffer-same-window buffer)
       (setq ladybird--last-buffer buffer))))

(defun ladybird--open (url host &optional private)
  "Open URL in a new page buffer on HOST and return the buffer.
HOST is a (LABEL ENDPOINT...) list.  PRIVATE non-nil makes it a private
page.  The buffer is shown as `ladybird-new-page-display' says.  A
connected server that holds as many pages as it can and holds only one
loads URL in it if that page is as private; otherwise, and on one that
holds more, URL is refused with a `user-error'."
  (ladybird--ensure-module)
  (let* ((conn (ladybird--find-conn host))
         (full (and (ladybird--ready-p conn)
                    (>= (ladybird--view-count conn) (ladybird--max-views conn))))
         (page (and full (= (ladybird--max-views conn) 1)
                    (ladybird--page-buffer conn)))
         (page (and page (eq (not private)
                             (not (buffer-local-value 'ladybird--private page)))
                    page)))
    (cond
     (page
      (ladybird--display-new-page page)
      (ladybird--load-in-page conn page url)
      page)
     (full (user-error "%s" (ladybird--full-message conn)))
     (t
      (let ((buffer (ladybird--make-view-buffer nil nil url host private)))
        (ladybird--display-new-page buffer)
        (condition-case err
            (let ((conn (ladybird--connect host
                                           (lambda (conn)
                                             (ladybird--adopt buffer conn)))))
              (when (buffer-live-p buffer)
                (with-current-buffer buffer
                  (unless ladybird--conn
                    (setq ladybird--conn conn)))))
          (error (kill-buffer buffer)
                 (signal (car err) (cdr err))))
        buffer)))))

;;;###autoload
(defun ladybird (&optional url host)
  "Open URL in a new page buffer.
URL defaults to `ladybird-home-url'.  HOST is a label of `ladybird-hosts',
or a (LABEL ENDPOINT...) list, and defaults to `ladybird-default-host';
with a prefix argument it is read.  Interactively HOST is connected to
first and URL read with the pages its server visited last as
completions."
  (interactive
   (let ((host (if current-prefix-arg (ladybird--read-host nil t) (ladybird--host nil t))))
     (list (ladybird--read-url-on host (format-prompt "URL" ladybird-home-url)
                                  ladybird-home-url)
           host)))
  (ladybird--open (if (or (null url) (string-empty-p url)) ladybird-home-url url)
                (if (consp host) host (ladybird--host host))))

;;;###autoload
(defun ladybird-private (&optional url host)
  "Open URL in a new private page buffer.
A private page is in the private session of its server: the cookies
and storage of its sites, and the permissions granted to them, are those
that all private pages of the server share, kept in memory until the
last of them closes and their downloads are over.  It adds nothing to
the server's history, what its commands and dialogs read in the
minibuffer enters no history of Emacs, and the pages it opens are
private too.  URL and HOST are as for `ladybird'."
  (interactive
   (ladybird--read-args t
     (let ((host (if current-prefix-arg (ladybird--read-host nil t) (ladybird--host nil t))))
       (list (ladybird--read-url-on host (format-prompt "Private URL" ladybird-home-url)
                                    ladybird-home-url)
             host))))
  (ladybird--open (if (or (null url) (string-empty-p url)) ladybird-home-url url)
                (if (consp host) host (ladybird--host host))
                t))

(defvar-keymap ladybird-url-prompt-map
  :doc "Keys of the URL prompt over those of the completion interface.
Text to search for has spaces and question marks."
  "SPC" #'self-insert-command
  "?" #'self-insert-command
  "C-c C-d" #'ladybird-remove-from-history)

(defconst ladybird--history-limit 1000
  "The number of pages of the browsing history that a URL prompt offers.")

(defun ladybird--browsing-history (conn)
  "Return the pages that CONN's server visited last, as (URL . TITLE).
The page visited last comes first.  Return nil when CONN is not ready
or its server keeps no history; a failure is reported in the echo area."
  (when (and (ladybird--ready-p conn) (ladybird--feature-p conn "history"))
    (condition-case err
        (mapcar (lambda (entry)
                  (cons (alist-get 'url entry) (alist-get 'title entry)))
                (ladybird--wait
                 (lambda (callback)
                   (ladybird--request
                    conn "request_browsing_history"
                    `((limit . ,ladybird--history-limit))
                    (lambda (msg)
                      (if (equal (alist-get 'type msg) "error")
                          (funcall callback nil (alist-get 'message msg))
                        (funcall callback (alist-get 'entries msg) nil)))))
                 5 conn))
      (error (message "ladybird: no history of %s: %s" (ladybird--conn-name conn)
                      (error-message-string err))
             nil))))

(defun ladybird--remove-from-history (conn url)
  "Remove the page at URL from the history of CONN's server and of Emacs.
The one of Emacs may have the URL as it was typed: without the scheme or
the last slash, or with a user name, a password or a fragment."
  (unless (ladybird--feature-p conn "history_removal")
    (user-error "The server on %s cannot remove a page from its history"
                (ladybird--conn-name conn)))
  (ladybird--wait
   (lambda (callback)
     (ladybird--request
      conn "remove_browsing_history" `((url . ,url))
      (lambda (msg)
        (funcall callback t (and (equal (alist-get 'type msg) "error")
                                 (alist-get 'message msg))))))
   5 conn)
  (let* ((bare (lambda (text)
                 (replace-regexp-in-string
                  "\\`https?://\\(?:[^/?#@]*@\\)?\\|/?\\(?:#.*\\)?\\'" "" text)))
         (page (funcall bare url)))
    (setq ladybird-url-history
          (seq-remove (lambda (text) (equal (funcall bare text) page))
                      ladybird-url-history))))

(defvar ladybird--url-to-remove nil
  "What `ladybird-remove-from-history' ended the URL prompt with, or nil.
This is a cons of the text typed there and the URL selected.")

(defun ladybird-remove-from-history ()
  "Remove the page selected in a URL prompt from the server's history.
The prompt goes on without it."
  (declare (completion ignore))
  (interactive)
  (let ((text (minibuffer-contents-no-properties)))
    ;; The completion interface knows which page is selected, and inserts
    ;; its URL as it exits.
    (add-hook 'minibuffer-exit-hook
              (lambda ()
                (setq ladybird--url-to-remove
                      (cons text (minibuffer-contents-no-properties))))
              nil t)
    (setq history-add-new-input nil)
    ;; As a command of its own, RET acts on the text typed last, which the
    ;; completion interface may not have looked at yet.
    (push '(no-record . ?\r) unread-command-events)))

(defun ladybird--read-url (prompt &optional default conn)
  "Read a URL in the minibuffer with PROMPT and return it.
Empty input gives DEFAULT, which
\\<minibuffer-local-map>\\[next-history-element] inserts.  The
completions are the pages that CONN's server visited last, the one
visited last first, with their titles beside them.
\\<ladybird-url-prompt-map>\\[ladybird-remove-from-history] removes one \
from the history."
  (let* ((pages (and conn (ladybird--browsing-history conn)))
         (titles (make-hash-table :test #'equal))
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      `(metadata (category . url)
                                 (annotation-function
                                  . ,(lambda (url)
                                       (when-let* ((title (gethash url titles)))
                                         (concat " " (propertize
                                                      title 'face
                                                      'completions-annotations)))))
                                 (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action pages string predicate))))
         (read (lambda (text)
                 (let ((history-add-new-input history-add-new-input))
                   (setq ladybird--url-to-remove nil)
                   (minibuffer-with-setup-hook
                       (:append (lambda ()
                                  (use-local-map
                                   (make-composed-keymap ladybird-url-prompt-map
                                                         (current-local-map)))))
                     (completing-read prompt table nil nil text
                                      'ladybird-url-history default)))))
         (ladybird--url-to-remove nil)
         (answer nil))
    (pcase-dolist (`(,url . ,title) pages)
      (when title
        (puthash url title titles)))
    (setq answer (funcall read nil))
    (while ladybird--url-to-remove
      (pcase-let ((`(,text . ,url) ladybird--url-to-remove))
        (condition-case err
            (progn
              (unless (assoc url pages)
                (user-error "No page of the history is selected"))
              (ladybird--remove-from-history conn url)
              (setq pages (assoc-delete-all url pages))
              (when (equal text url)
                (setq text nil)))
          (error (message "%s" (error-message-string err))
                 (sit-for 1)))
        (setq answer (funcall read text))))
    answer))

(defun ladybird--read-url-on (host prompt default)
  "Read a URL with PROMPT and DEFAULT as `ladybird--read-url' does.
The completions come from the server of HOST, a (LABEL ENDPOINT...)
list.  Without a connection to it one is opened first and waited for,
and its server's pages that no program opened get buffers; a connection
opened here closes again unless a page uses it.  A connection that fails
while it is waited for is a `user-error' with what the echo area said
about it.  For a new connection to the local server over standard input
and output the echo area says, once the URL is read, that its pages end
with Emacs."
  (ladybird--ensure-module)
  (let* ((conn (ladybird--find-conn host))
         (note (and (ladybird--new-stdio-host-p host)
                    (format "ladybird: no server on %s; pages end with Emacs"
                            (ladybird-default-socket))))
         ;; Nothing closes the connection while the URL is read.
         (linger (or (null conn)
                     (ladybird--linger-stop conn)
                     (not (process-live-p (ladybird--conn-process conn)))))
         (ready nil)
         (done nil)
         (shown nil))
    (unwind-protect
        (progn
          (setq conn (ladybird--connect host (lambda (conn)
                                               (setq ready t)
                                               (when (and done linger)
                                                 (ladybird--linger conn)))))
          (unless ready
            (let ((connecting (format "ladybird: connecting to %s..."
                                      (ladybird--conn-name conn))))
              (message "%s" connecting)
              (while (and (not ready)
                          (memq (ladybird--conn-state conn) '(dialing hello)))
                (accept-process-output nil 0.05))
              ;; Such as the pages found, or why the connection failed.
              (setq shown (let ((text (current-message)))
                            (and text (not (equal text connecting))
                                 (string-prefix-p "ladybird: " text)
                                 text)))
              (unless ready
                (user-error "%s" (or shown (format "Cannot reach %s"
                                                   (ladybird--conn-name conn)))))))
          ;; A page killed while the connection opened leaves it to close.
          (when (ladybird--linger-stop conn)
            (setq linger t))
          (prog1 (ladybird--read-url prompt default conn)
            (when-let* ((text (or note shown)))
              (message "%s" text))))
      (setq done t)
      (cond
       ((and ready linger) (ladybird--linger conn))
       ((and (not ready) conn (memq conn ladybird--conns)
             (eq (ladybird--conn-state conn) 'closed)
             (not (ladybird--conn-in-use-p conn)))
        (ladybird--disconnect conn))))))

;;;###autoload
(defun ladybird-connect (&optional host)
  "Connect to HOST without opening a page.
Every page open on the server gets a buffer, also on a connection that
is open already, where pages of buffers killed with
`ladybird-keep-view-on-kill' or detached alone with `ladybird-detach',
and those `ladybird-attach' gave no buffer, get one again.  A page that
another program opened gets none; `ladybird-attach' and
`ladybird-switch-to-page' offer it.  The page buffer used last is shown
if it is one of them, else the one with the lowest view id.
HOST is a label of `ladybird-hosts' or a (LABEL ENDPOINT...) list;
interactively it is read.  For a new connection to the local server
over standard input and output the message says that its pages end
with Emacs."
  (interactive (list (ladybird--read-host nil t)))
  (ladybird--ensure-module)
  (let* ((host (if (consp host) host (ladybird--host host t)))
         (note (if (ladybird--new-stdio-host-p host)
                   (format "; with no server on %s its pages end with Emacs"
                           (ladybird-default-socket))
                 "")))
    (ladybird--connect
     host
     (lambda (conn)
       (ladybird--linger-stop conn)
       (dolist (entry (reverse (ladybird--conn-kept conn)))
         (unless (alist-get 'owner (cdr entry))
           (ladybird--restore-kept conn (car entry))))
       (let* ((programs (ladybird--programs-note conn))
              (buffers (sort (seq-filter (lambda (buffer)
                                           (buffer-local-value 'ladybird--view buffer))
                                         (ladybird--buffers conn))
                             (lambda (a b)
                               (< (buffer-local-value 'ladybird--view a)
                                  (buffer-local-value 'ladybird--view b)))))
              (shown (if (memq ladybird--last-buffer buffers)
                         ladybird--last-buffer
                       (car buffers))))
         (if (null buffers)
             (message "ladybird: connected to %s%s%s" (ladybird--conn-name conn)
                      (or programs ", which has no page open") note)
           (setq ladybird--last-buffer shown)
           (pop-to-buffer-same-window shown)
           (message "ladybird: %d page%s on %s%s%s%s" (length buffers)
                    (if (cdr buffers) "s" "") (ladybird--conn-name conn)
                    (if (cdr buffers)
                        (substitute-command-keys
                         "; \\<ladybird-mode-map>\\[ladybird-switch-to-page] switches")
                      "")
                    (or programs "") note)))))))

(defun ladybird-reconnect ()
  "Dial the connection of the current page buffer again now."
  (interactive nil ladybird-mode)
  (unless ladybird--host
    (user-error "This buffer has no host"))
  (let ((buffer (current-buffer)))
    (if (ladybird--ready-p ladybird--conn)
        (message "ladybird: %s is connected" (ladybird--conn-name ladybird--conn))
      (ladybird--ensure-module)
      (ladybird--connect ladybird--host
                       (lambda (conn) (ladybird--adopt buffer conn))))))

(defun ladybird-quit ()
  "Bury the page buffer; its page stays open."
  (interactive nil ladybird-mode)
  (quit-window))

(defun ladybird--page-candidate (title url)
  "Return the completion string of a page with TITLE and URL.
The title is cut, the URL kept whole."
  (let ((title (ladybird--clean-title title))
        (url (ladybird--clean url)))
    (if (or (string-empty-p title) (equal title url))
        url
      (concat (truncate-string-to-width title 60 nil nil t) "  " url))))

(defun ladybird--page-candidates ()
  "Return an alist of completion strings and the pages they name.
A page is a buffer, or (CONN . VIEW) for a view of CONN's server
without a buffer here.  A string has the page's title and URL; the buffer
used last comes first, the current one last."
  (let ((buffers (seq-filter (lambda (buffer)
                               (buffer-local-value 'ladybird--conn buffer))
                             (ladybird--buffers)))
        (pages nil))
    (setq buffers (append (remq (current-buffer) buffers)
                          (and (memq (current-buffer) buffers)
                               (list (current-buffer)))))
    (dolist (buffer buffers)
      (with-current-buffer buffer
        (push (list buffer (alist-get 'title ladybird--state) (ladybird--url)) pages)))
    (dolist (conn ladybird--conns)
      (when (ladybird--ready-p conn)
        (dolist (entry (ladybird--conn-kept conn))
          (push (list (cons conn (car entry)) (alist-get 'title (cdr entry))
                      (alist-get 'url (cdr entry)))
                pages))))
    (ladybird--name-pages (nreverse pages))))

(defun ladybird--name-pages (pages &optional taken)
  "Return an alist of completion strings and the PAGES they name.
PAGES is a list of (PAGE TITLE URL).  A string has the title and URL;
the second and later of those that look alike are numbered in the
order of PAGES.  TAKEN is an alist of strings that are in use already."
  (let ((candidates nil))
    (dolist (page pages)
      (let* ((base (ladybird--page-candidate (nth 1 page) (or (nth 2 page) "")))
             (name base)
             (n 1))
        (while (or (assoc name candidates) (assoc name taken))
          (setq name (format "%s <%d>" base (cl-incf n))))
        (push (cons name (car page)) candidates)))
    (nreverse candidates)))

(defun ladybird--page-conn (page)
  "Return the connection of PAGE, a value of `ladybird--page-candidates'."
  (if (bufferp page) (buffer-local-value 'ladybird--conn page) (car page)))

(defun ladybird--page-sound (page)
  "Return an annotation that says whether PAGE plays or is muted, or nil.
PAGE is a value of `ladybird--page-candidates'."
  (when-let* ((sound (ladybird--sound
                      (if (bufferp page)
                          (buffer-local-value 'ladybird--state page)
                        (cdr (assq (cdr page) (ladybird--conn-kept (car page))))))))
    (format "  [%s]" sound)))

(defun ladybird--page-icon (page)
  "Return the icon of PAGE as an image, or nil.
PAGE is a value of `ladybird--page-candidates'."
  (if (bufferp page)
      (buffer-local-value 'ladybird--favicon page)
    (alist-get 'icon (cdr (assq (cdr page) (ladybird--conn-kept (car page)))))))

(defun ladybird--opener-name (page)
  "Return the name of the open page that opened PAGE, or nil.
PAGE is a value of `ladybird--page-candidates'."
  (when-let* ((conn (ladybird--page-conn page))
              (opener (if (bufferp page)
                          (buffer-local-value 'ladybird--opener page)
                        (alist-get 'opener (cdr (assq (cdr page)
                                                      (ladybird--conn-kept conn)))))))
    (if-let* ((buffer (ladybird--view-buffer conn `((view . ,opener)))))
        (buffer-name buffer)
      (when-let* ((state (cdr (assq opener (ladybird--conn-kept conn)))))
        (ladybird--page-candidate (alist-get 'title state)
                                  (or (alist-get 'url state) ""))))))

(defun ladybird--owner-name (page)
  "Return the name of the program that opened PAGE, or nil.
PAGE is a value of `ladybird--page-candidates'."
  (ladybird--program-name
   (if (bufferp page)
       (buffer-local-value 'ladybird--owner page)
     (alist-get 'owner (cdr (assq (cdr page) (ladybird--conn-kept (car page))))))))

(defun ladybird--opened-by (page)
  "Return an annotation that says what opened PAGE, or nil.
PAGE is a value of `ladybird--page-candidates'."
  (let ((program (ladybird--owner-name page))
        (opener (ladybird--opener-name page)))
    (when (or program opener)
      (concat "  opened by " program (and program opener " from ") opener))))

(defun ladybird--read-page (prompt candidates &optional annotate icon)
  "Read one of CANDIDATES with PROMPT and return the page it names.
CANDIDATES is an alist of completion strings and pages, offered in its
order; the first is the default.  ANNOTATE, if non-nil, is the
annotation function.  ICON, if non-nil, is a function that returns the
icon of a page to show before its string, or nil.  Any part of a string
completes, in the completion category `ladybird-page'.  The choice
enters no history."
  (let* ((affixate
          (lambda (names)
            (mapcar (lambda (name)
                      (list name
                            (concat
                             (propertize
                              " " 'display
                              (or (funcall icon (cdr (assoc name candidates)))
                                  ;; As wide as an icon.
                                  `(space :width (,(frame-char-height)))))
                             " ")
                            (propertize (or (and annotate (funcall annotate name)) "")
                                        'face 'completions-annotations)))
                    names)))
         (completion-category-defaults
          (cons '(ladybird-page (styles substring basic))
                completion-category-defaults))
         (history-add-new-input nil)
         (choice (completing-read
                  prompt
                  (lambda (string predicate action)
                    (if (eq action 'metadata)
                        `(metadata (category . ladybird-page)
                                   (display-sort-function . identity)
                                   (cycle-sort-function . identity)
                                   ,@(and annotate
                                          `((annotation-function . ,annotate)))
                                   ,@(and icon
                                          `((affixation-function . ,affixate))))
                      (complete-with-action action candidates string predicate)))
                  nil t nil nil (caar candidates))))
    (cdr (assoc choice candidates))))

(defvar ladybird--pages-timer nil
  "Timer that runs `ladybird-pages-changed-hook', or nil.")

(defun ladybird--pages-changed (&optional hidden)
  "Show a change of the pages in Emacs and run `ladybird-pages-changed-hook' soon.
The tab line of any window can show the page that changed, unless it is
HIDDEN, a page without a buffer."
  (unless hidden
    (force-mode-line-update t))
  (when (and ladybird-pages-changed-hook (not ladybird--pages-timer))
    (setq ladybird--pages-timer
          (run-at-time 0.1 nil #'ladybird--run-pages-changed))))

(defun ladybird--run-pages-changed ()
  "Run `ladybird-pages-changed-hook'."
  (setq ladybird--pages-timer nil)
  (run-hooks 'ladybird-pages-changed-hook))

(defun ladybird--page-plist (conn host state &optional buffer)
  "Return the element of `ladybird-pages' for the page with STATE in BUFFER.
CONN is the connection to its server and HOST the label of that.  STATE
is an alist like those in CONN's `kept'."
  (let ((title (ladybird--clean-title (alist-get 'title state)))
        (opener (alist-get 'opener state))
        (owner (alist-get 'owner state)))
    (list :id (alist-get 'page-id state)
          :buffer buffer
          :title (and (not (string-empty-p title)) title)
          :url (ladybird--clean (alist-get 'url state))
          :icon (alist-get 'icon state)
          :sound (ladybird--sound state)
          :loading (and (alist-get 'loading state) t)
          :private (and (alist-get 'private state) t)
          :host host
          :owner (and owner (ladybird--clean owner))
          :opener (and conn opener
                       (if-let* ((buffer (ladybird--view-buffer
                                          conn `((view . ,opener)))))
                           (buffer-local-value 'ladybird--page-id buffer)
                         (alist-get 'page-id
                                    (cdr (assq opener (ladybird--conn-kept conn)))))))))

(defun ladybird-pages ()
  "Return the open pages, also those of connected servers without a buffer here.
They are in the order they were opened.  Each is a plist:

`:id'       a number that no other page ever gets; it names the page for
            `ladybird-switch-to-page' and `ladybird-close-page'
`:buffer'   the buffer of the page, or nil
`:title'    the title, or nil
`:url'      the URL
`:icon'     the icon as an image, or nil
`:sound'    \"playing\", \"muted\" or nil
`:loading'  non-nil while it loads
`:private'  non-nil for a private page
`:host'     the label of its server, nil for the local one
`:owner'    the name of the program that opened it, \"\" for one that gave
            no name, or nil
`:opener'   the `:id' of the page that opened it, nil if there is none or
            it is closed"
  (let (pages)
    (dolist (buffer (ladybird--buffers))
      (with-current-buffer buffer
        (push (ladybird--page-plist
               ladybird--conn (car ladybird--host)
               `((page-id . ,ladybird--page-id) (url . ,(ladybird--url))
                 (opener . ,ladybird--opener) (owner . ,ladybird--owner)
                 (private . ,ladybird--private) (icon . ,ladybird--favicon)
                 ,@ladybird--state)
               buffer)
              pages)))
    (dolist (conn ladybird--conns)
      (when (ladybird--ready-p conn)
        (dolist (entry (ladybird--conn-kept conn))
          (push (ladybird--page-plist conn (ladybird--conn-host conn) (cdr entry))
                pages))))
    (sort pages :key (lambda (page) (plist-get page :id)))))

(defun ladybird--page-with-id (id)
  "Return the open page with ID, the `:id' of one of `ladybird-pages', or nil.
The page is a value of `ladybird--page-candidates'."
  (or (seq-find (lambda (buffer)
                  (eql id (buffer-local-value 'ladybird--page-id buffer)))
                (ladybird--buffers))
      (seq-some (lambda (conn)
                  (when-let* ((entry (seq-find
                                      (lambda (entry)
                                        (eql id (alist-get 'page-id (cdr entry))))
                                      (ladybird--conn-kept conn))))
                    (cons conn (car entry))))
                ladybird--conns)))

(defun ladybird-close-page (id)
  "Close the page with ID, the `:id' of one of `ladybird-pages'.
Its buffer is killed.  Nothing happens if the page is closed already."
  (pcase (ladybird--page-with-id id)
    (`(,conn . ,view) (ladybird--close-view conn view))
    ((and buffer (pred identity))
     (with-current-buffer buffer
       (ladybird-close)))))

(defun ladybird--tab-line-tabs ()
  "Return the tabs of `tab-line-mode' in a page buffer, one for each of them."
  (let (tabs)
    (dolist (page (ladybird-pages))
      (when-let* ((buffer (plist-get page :buffer)))
        (let ((icon (plist-get page :icon))
              (sound (plist-get page :sound)))
          (push `(tab (name . ,(concat
                                (and icon (concat (propertize " " 'display icon) " "))
                                (truncate-string-to-width
                                 (or (plist-get page :title) (plist-get page :url))
                                 tab-line-tab-name-truncated-max nil nil t)
                                (and sound (format " [%s]" sound))))
                      (buffer . ,buffer)
                      (selected . ,(eq buffer (window-buffer)))
                      ;; The tab line is drawn again when a tab is not
                      ;; `equal', which the icon in the name does not count for.
                      (icon . ,icon))
                tabs))))
    (nreverse tabs)))

(defun ladybird-tab-line-new-tab (event)
  "Read a URL and open it in a new page where the tab line EVENT clicked is.
The new page is on the server of the page there, and as private."
  (declare (completion ignore))
  (interactive "e")
  (when (tab-line-track-tap event)
    (select-window (posn-window (tab-line-event-start event)))
    ;; The release of the button would select the window again, and the
    ;; prompt would lose the keys to the page.
    (when (memq 'down (event-modifiers event))
      (while (mouse-movement-p (read-event))))
    (let* ((host ladybird--host)
           (private ladybird--private)
           (url (ladybird--with-history-unless private
                  (ladybird--read-url-on
                   host
                   (format-prompt (if private "Private URL" "URL") ladybird-home-url)
                   ladybird-home-url))))
      (ladybird--open url host private))))

(defun ladybird-switch-to-page (buffer)
  "Show the page BUFFER, read with completion over titles and URLs.
From Lisp BUFFER can be the `:id' of any of `ladybird-pages'.
The pages of every server are offered, also those of a connected server
without a buffer here: of buffers killed with `ladybird-keep-view-on-kill'
or detached alone with `ladybird-detach', those `ladybird-attach' gave
none and those another program opened.  Such a page gets a buffer.  A
page that a program or a page opened is annotated with that, one that
plays sound or is muted with that, and with several servers each page
with its host.  Icons stand before the titles once a page has one.  Any
part of a title or URL completes, in the completion
category `ladybird-page'.  The page chosen enters no history."
  (interactive
   (let* ((candidates (or (ladybird--page-candidates)
                          (user-error "No page is open")))
          (hosts (delete-dups
                  (mapcar (lambda (candidate) (ladybird--page-conn (cdr candidate)))
                          candidates)))
          (annotate
           (and (or (cdr hosts)
                    (seq-some (lambda (candidate)
                                (or (ladybird--page-sound (cdr candidate))
                                    (ladybird--opened-by (cdr candidate))))
                              candidates))
                (lambda (name)
                  (when-let* ((page (cdr (assoc name candidates))))
                    (concat (and (cdr hosts)
                                 (format "  [%s]" (ladybird--conn-name
                                                   (ladybird--page-conn page))))
                            (ladybird--page-sound page)
                            (ladybird--opened-by page)))))))
     (ladybird--read-args t
       (list (ladybird--read-page
              "Page: " candidates annotate
              (and (seq-some (lambda (candidate)
                               (ladybird--page-icon (cdr candidate)))
                             candidates)
                   #'ladybird--page-icon))))))
  (when (integerp buffer)
    (setq buffer (ladybird--page-with-id buffer)))
  (when (and (consp buffer) (memq (car buffer) ladybird--conns))
    (setq buffer (car (ladybird--restore-kept (car buffer) (cdr buffer)))))
  (unless (buffer-live-p buffer)
    (user-error "No such page"))
  (pop-to-buffer-same-window buffer)
  (setq ladybird--last-buffer buffer))

(defun ladybird-close ()
  "Close the page and kill its buffer."
  (interactive nil ladybird-mode)
  (let ((ladybird-keep-view-on-kill nil)
        (ladybird--program-page nil))
    (kill-buffer (current-buffer))))

(defun ladybird-detach (&optional only-this ask)
  "Kill the page buffers of this buffer's server and leave their pages open.
\\<ladybird-mode-map>The connection closes and is not dialled again.  The
server keeps every page.  The next connection to it, such as one of
`ladybird-connect', shows those again that no program opened, and
`ladybird-attach' offers all of them.  With ASK, as interactively, this
asks first when more than one buffer would go.

With ONLY-THIS, interactively the prefix argument, only the current
buffer is killed: its page stays open on the server, hidden, also
when the connection is dialled again, until \\[ladybird-switch-to-page] or
\\[ladybird-attach] gives it a buffer again, or `ladybird-connect' if no
program opened it.  The connection stays open, unless this was its last
page buffer, which detaches the connection.

A server over standard input and output, here or over ssh, ends its
pages with the connection; detaching from it is a `user-error'.  So
is detaching the connection while it is down and pages whose buffers
were killed meanwhile wait to be closed."
  (interactive (list current-prefix-arg t) ladybird-mode)
  (unless (derived-mode-p 'ladybird-mode)
    (user-error "Not a page buffer"))
  (let ((conn ladybird--conn))
    (unless conn
      (user-error "This buffer has no connection"))
    (unless (ladybird--conn-keeps-pages-p conn)
      (user-error "The server on %s talks over standard input and output; its \
pages end with the connection" (ladybird--conn-name conn)))
    (if (and only-this (remq (current-buffer) (ladybird--buffers conn)))
        (let ((name (buffer-name)))
          (unless ladybird--view
            (user-error "This page is not open yet"))
          (when (let ((ladybird-keep-view-on-kill t))
                  (kill-buffer (current-buffer)))
            (message (substitute-command-keys
                      "ladybird: %s detached; \
\\<ladybird-mode-map>\\[ladybird-switch-to-page] shows its page again")
                     name)))
      (let ((buffers (ladybird--buffers conn))
            (closing (length (ladybird--conn-closing conn))))
        (when (ladybird--closes-later-p conn)
          (user-error "Wait until %s is back to close the %d page%s killed \
meanwhile" (ladybird--conn-name conn) closing (if (= closing 1) "" "s")))
        (when (or (not ask) (null (cdr buffers))
                  (y-or-n-p (format "Detach %d pages of %s? " (length buffers)
                                    (ladybird--conn-name conn))))
          ;; A closed connection sends nothing: the buffers go without a
          ;; `close_view'.
          (ladybird--disconnect conn)
          (mapc #'kill-buffer buffers)
          (message "ladybird: detached from %s, which keeps its pages; \
C-u M-x ladybird-attach shows them again" (ladybird--conn-name conn)))))))

(defun ladybird--attach-candidates (conn)
  "Return an alist of completion strings and the pages `ladybird-attach' offers.
These are the views of CONN's server without a buffer, in the order of
their ids, and with more than one of them a last string for all of
them, which names t."
  (let* ((entries (sort (copy-sequence (ladybird--conn-kept conn))
                        (lambda (a b) (< (car a) (car b)))))
         (all (and (cdr entries)
                   (list (cons (format "All %d pages" (length entries)) t)))))
    (append (ladybird--name-pages
             (mapcar (lambda (entry)
                       (list (car entry) (alist-get 'title (cdr entry))
                             (alist-get 'url (cdr entry))))
                     entries)
             all)
            all)))

(defun ladybird--attach-none (conn)
  "Return the message that CONN's server has no page without a buffer."
  (if (ladybird--buffers conn)
      (format "Every page of %s has a buffer" (ladybird--conn-name conn))
    (format "%s has no page open" (ladybird--conn-name conn))))

(defun ladybird--attach-pick (conn)
  "Read a page of CONN's server without a buffer, give it one and show it.
The page read can be all of them.  A page that got a buffer meanwhile
shows that buffer.  Return nil when there is none.  A connection that
had no page buffer before this and has none after it, however this
ends, closes as one does with its last page buffer."
  (let ((had-buffers (ladybird--buffers conn)))
    ;; Nothing closes the connection while the page is read.
    (ladybird--linger-stop conn)
    (unwind-protect
        (when-let* (((or (ladybird--ready-p conn)
                         (user-error "%s is not connected" (ladybird--conn-name conn))))
                    (candidates (ladybird--attach-candidates conn)))
          (let* ((name (ladybird--conn-name conn))
                 (annotate (lambda (candidate)
                             (let ((page (cdr (assoc candidate candidates))))
                               (and (integerp page)
                                    (ladybird--opened-by (cons conn page))))))
                 (page (or (ladybird--read-page (format "Attach page of %s: " name)
                                                candidates annotate)
                           (user-error "No such page")))
                 (buffers (and (ladybird--ready-p conn)
                               (ladybird--restore-kept conn (unless (eq page t) page)))))
            (unless buffers
              (cond
               ((not (ladybird--ready-p conn))
                (user-error "%s is not connected" name))
               ((and (integerp page) (ladybird--view-buffer conn `((view . ,page))))
                (setq buffers (list (ladybird--view-buffer conn `((view . ,page))))))
               ((eq page t) (user-error "%s" (ladybird--attach-none conn)))
               (t (user-error "That page is no longer open on %s" name))))
            (ladybird--display-new-page (car buffers))
            (when (cdr buffers)
              (message (substitute-command-keys
                        "ladybird: %d pages of %s attached; \
\\<ladybird-mode-map>\\[ladybird-switch-to-page] switches")
                       (length buffers) name))
            buffers))
      (unless had-buffers
        (ladybird--attach-end conn)))))

(defun ladybird--attach-end (conn)
  "Close CONN if it has no page buffer and nothing waits for it.
A connection over a socket lingers, so that what was written to it
gets time to leave, see `ladybird--linger'."
  (when (and (memq conn ladybird--conns)
             (null (ladybird--buffers conn))
             (null (ladybird--conn-on-ready conn))
             (not (ladybird--closes-later-p conn)))
    (if (and (ladybird--ready-p conn)
             (ladybird--conn-socket-p conn))
        (ladybird--linger conn)
      (ladybird--disconnect conn))))

(defun ladybird--attach-offer (conn)
  "Offer the pages of CONN's server without a buffer, from a timer.
`ladybird-attach' waits with this for a connection; the welcome gives
no page a buffer then, see `ladybird--on-welcome'.  The offer ends
without a read when CONN closes for good or is taken over before it
opens."
  (ladybird--later
   (lambda ()
     (condition-case err
         (unless (ladybird--attach-pick conn)
           (message "ladybird: %s" (ladybird--attach-none conn)))
       (user-error (message "ladybird: %s" (error-message-string err)))))
   nil (list conn 'attach)))

;;;###autoload
(defun ladybird-attach (&optional host)
  "Give pages of a server that have no buffer here one.
The page is read with completion over the titles and URLs of the
server's pages without a buffer in this Emacs, in the completion
category `ladybird-page'; with more than one of them the last entry
is all of them.  A page that a program or a page opened is annotated
with that.  Its buffer is shown as `ladybird-new-page-display'
says, and of several the first.  Pages not chosen stay open on the
server, hidden and without a buffer, also when the connection is
dialled again.

The server is the one of the current page buffer, else the one
`ladybird' opens on, without `ladybird-autostart-server'.  HOST is a
label of `ladybird-hosts' or a (LABEL ENDPOINT...) list; interactively,
with a prefix argument, it is read.  Without a connection to the
server this dials the endpoints of HOST that keep their pages, on a
socket, and starts no server; a host without such an endpoint, or one
whose sockets cannot be opened, is a `user-error'.  An endpoint that
opens and then does not answer is reported as unreachable.  Once
connected, only the pages chosen get a buffer.  A connection left
without a page buffer, after \\[keyboard-quit] or with nothing to
attach, closes again unless it had page buffers before."
  (interactive (list (and current-prefix-arg
                          (let ((ladybird-autostart-server nil))
                            (ladybird--read-host nil t)))))
  (ladybird--ensure-module)
  (let* ((host (cond ((consp host) host)
                     (host (ladybird--host host t))
                     ((and (derived-mode-p 'ladybird-mode) ladybird--host))
                     (t (let ((ladybird-autostart-server nil))
                          (ladybird--host nil t)))))
         (conn (ladybird--find-conn host))
         (name (or (car host)
                   (if (equal (cdr host) '((:kind local)))
                       (ladybird-default-socket)
                     (ladybird--endpoint-name (cadr host))))))
    (cond
     ((ladybird--ready-p conn)
      (unless (ladybird--attach-pick conn)
        (user-error "%s" (ladybird--attach-none conn))))
     ((and conn (memq #'ladybird--attach-offer (ladybird--conn-on-ready conn)))
      (message "ladybird: connecting to %s; its pages are offered then"
               (ladybird--conn-name conn))
      nil)
     ((and conn (process-live-p (ladybird--conn-process conn)))
      (ladybird--connect host #'ladybird--attach-offer)
      nil)
     ((not (seq-some #'ladybird--endpoint-keeps-pages-p (cdr host)))
      (user-error "No server on %s" name))
     (t
      (condition-case err
          (ladybird--connect host #'ladybird--attach-offer
                             #'ladybird--endpoint-keeps-pages-p)
        ;; Such as (file-missing "make client process failed" "No such
        ;; file or directory" :name ...).
        (file-error
         (user-error "No server on %s: %s" name
                     (if (stringp (nth 2 err)) (nth 2 err) (error-message-string err)))))
      nil))))


;;; Navigation

(defun ladybird--check-view ()
  "Signal an error unless the current buffer has a connected view."
  (unless (derived-mode-p 'ladybird-mode)
    (user-error "Not a page buffer"))
  (unless (and ladybird--view (ladybird--ready-p ladybird--conn))
    (user-error "This page is not connected")))

(defun ladybird--check-use ()
  "Signal an error unless the current buffer has a connected view to act on."
  (ladybird--check-view)
  (ladybird--check-input))

(defun ladybird-toggle-observe (&optional adopt)
  "Use the page that a program opened, or only observe it again.
Such a page is observed at first: it gets no input from Emacs, and the
program works on it undisturbed.  When you use it, the program still can
act on it too.  Either way the page keeps the size that the program gave
it, scaled down to fit the window, and stays open when its buffer is
killed.

With ADOPT, interactively the prefix argument, use the page like those you
opened yourself: it gets the size of its window, and killing its buffer
closes it.  Observing it again gives it back its size."
  (interactive "P" ladybird-mode)
  (ladybird--check-view)
  (unless ladybird--owner
    (user-error "No program opened this page"))
  (let ((new (cond (adopt nil)
                   ((ladybird--observing-p) 'use)
                   (t 'observe))))
    (when (eq new 'observe)
      (ladybird--drop-pending-move)
      (ladybird--leave)
      (when ladybird--find-string
        (ladybird--send-find ""))
      (ladybird--set-field-focus nil nil)
      (setq ladybird--hover-url nil
            ladybird--tooltip nil))
    (cond
     ((and ladybird--program-page (not new))
      (setq ladybird--requested-size nil
            ladybird--program-size
            (and ladybird--canvas-size
                 (list (car ladybird--canvas-size) (cdr ladybird--canvas-size)
                       ladybird--page-dpr))))
     ((and new ladybird--program-size)
      (ladybird--send-size ladybird--program-size)
      (setq ladybird--program-size nil)))
    (setq ladybird--program-page new
          ladybird--visible 'unknown
          ladybird--focused 'unknown)
    (ladybird--sync-viewport (current-buffer))
    (ladybird--sync-focus (current-buffer))
    (force-mode-line-update)
    (message "ladybird: %s"
             (pcase new
               ('observe "the page gets no input from you")
               ('use "you can use the page")
               (_ "the page is yours and has the size of its window")))))

(defun ladybird-goto-url (url &optional new-buffer)
  "Load URL in the current page buffer, or with NEW-BUFFER in a new one.
Text that is no URL is searched for or taken as a host name, as the
server sees fit.  Interactively NEW-BUFFER is the prefix argument; a
new buffer opens on the current buffer's host, private when the current
page is.  URL is then read with the pages the server visited last as
completions, and the page's URL as default."
  (interactive
   (ladybird--read-args (prog1 ladybird--private
                          (unless current-prefix-arg
                            (ladybird--check-input)))
     (list (ladybird--read-url (if current-prefix-arg "URL in a new buffer: " "URL: ")
                               (ladybird--url) ladybird--conn)
           current-prefix-arg))
   ladybird-mode)
  (when (string-empty-p url)
    (user-error "No URL"))
  (if new-buffer
      (ladybird--open url ladybird--host ladybird--private)
    (ladybird--check-use)
    (ladybird--send-view "load" `(url . ,url))))

(defun ladybird-reload (&optional bypass-cache)
  "Load the page again; with BYPASS-CACHE without using the cache.
Interactively BYPASS-CACHE is the prefix argument."
  (interactive "P" ladybird-mode)
  (ladybird--check-use)
  (ladybird--send-view "reload" `(bypass_cache . ,(ladybird--bool bypass-cache))))

(defun ladybird-reload-bypass-cache ()
  "Load the page again without using the cache."
  (interactive nil ladybird-mode)
  (ladybird-reload t))

(defun ladybird-stop ()
  "Stop loading the page."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (ladybird--send-view "stop"))

(defun ladybird-back ()
  "Go back in the page's history."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (unless (alist-get 'can_go_back ladybird--state)
    (user-error "No page to go back to"))
  (ladybird--send-view "history" '(delta . -1)))

(defun ladybird-forward ()
  "Go forward in the page's history."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (unless (alist-get 'can_go_forward ladybird--state)
    (user-error "No page to go forward to"))
  (ladybird--send-view "history" '(delta . 1)))

(defun ladybird-zoom-in ()
  "Make the page larger."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (ladybird--send-view "zoom" '(op . "in")))

(defun ladybird-zoom-out ()
  "Make the page smaller."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (ladybird--send-view "zoom" '(op . "out")))

(defun ladybird-zoom-reset ()
  "Show the page at its normal size."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (ladybird--send-view "zoom" '(op . "reset")))

(defun ladybird-toggle-force-dark (&optional this-site)
  "Switch whether the server darkens pages that have no dark design.
It does that on all sites but those with a setting of their own; with
THIS-SITE, interactively the prefix argument, switch it for the site of
the page alone.  The server keeps the settings, see `about:settings'."
  (interactive "P" ladybird-mode)
  (ladybird--check-view)
  (unless (ladybird--feature-p ladybird--conn "force_dark")
    (user-error "The server on %s cannot switch force dark mode"
                (ladybird--conn-name ladybird--conn)))
  (ladybird--request
   ladybird--conn "toggle_force_dark"
   `((view . ,ladybird--view) (scope . ,(if this-site "site" "all")))
   (lambda (answer)
     (let ((all (if (alist-get 'all answer) "on" "off"))
           (site (and (assq 'site answer)
                      (if (alist-get 'site answer) "on" "off")))
           (host (alist-get 'host answer)))
       (message "ladybird: %s"
                (cond
                 ((equal (alist-get 'type answer) "error")
                  (alist-get 'message answer))
                 (this-site
                  (format "force dark mode %s for %s" (or site all) host))
                 ((and site (not (equal site all)))
                  (format "force dark mode %s, but %s for %s" all site host))
                 (t (format "force dark mode %s" all))))))))

(defun ladybird-toggle-content-blocking (&optional all-sites)
  "Switch whether the server blocks ads and trackers on the page's site.
With ALL-SITES, interactively the prefix argument, switch it for all
sites but those that it is off for.  Load the page again if it has a
site that this changes.  The server keeps the settings and has the
filters, see `about:settings#blocking'."
  (interactive "P" ladybird-mode)
  (ladybird--check-use)
  (unless (ladybird--feature-p ladybird--conn "content_blocking")
    (user-error "The server on %s cannot switch content blocking"
                (ladybird--conn-name ladybird--conn)))
  (let ((buffer (current-buffer))
        (url (ladybird--url)))
    (ladybird--request
     ladybird--conn "toggle_content_blocking"
     `((view . ,ladybird--view) (scope . ,(if all-sites "all" "site")))
     (lambda (answer)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (ladybird--content-blocking-toggled answer all-sites url)))))))

(defun ladybird--content-blocking-toggled (answer all-sites url)
  "Tell what ANSWER to `toggle_content_blocking' says and reload the page.
ALL-SITES is non-nil when the message was for all sites.  A page that is
no longer at URL is not reloaded."
  (let-alist answer
    (message "ladybird: %s"
             (cond
              ((equal .type "error") .message)
              ((and all-sites (not .all)) "content blocking off")
              ((not .all)
               (substitute-command-keys
                "content blocking is off for all sites; \\[universal-argument] \
\\[ladybird-toggle-content-blocking] switches it on"))
              ((not (or .site all-sites))
               (format "content blocking off for %s" .host))
              (t
               (concat "content blocking on"
                       (cond ((not all-sites) (format " for %s" .host))
                             ((and (not .site) (not (equal .host "")))
                              (format ", but off for %s" .host)))
                       (unless .filters
                         "; no filters are loaded yet, see about:settings#blocking")))))
    (when (and .filters (if all-sites .site .all) (equal url (ladybird--url)))
      (ladybird--send-view "reload" '(bypass_cache . :false)))))

(defun ladybird-toggle-mute ()
  "Mute the page, or let it be heard again.
It stays muted when it goes to another URL.  The header line says
whether a page is muted or plays sound."
  (interactive nil ladybird-mode)
  (ladybird--check-view)
  (unless (ladybird--feature-p ladybird--conn "mute")
    (user-error "The server on %s cannot mute a page"
                (ladybird--conn-name ladybird--conn)))
  (let ((mute (not (alist-get 'muted ladybird--state))))
    (ladybird--send-view "set_muted" `(muted . ,(ladybird--bool mute)))
    (message "ladybird: %s" (if mute "page muted" "page no longer muted"))))

(defun ladybird-copy-url ()
  "Copy the page's URL to the kill ring."
  (interactive nil ladybird-mode)
  (let ((url (or (ladybird--url) (user-error "This page has no URL"))))
    (kill-new url)
    (message "%s" url)))

(defun ladybird--url-at-point ()
  "Return the URL of the link under the mouse, else the page's URL.
This is `thing-at-point' of `url' in a page buffer."
  (or ladybird--hover-url (ladybird--url)))

(defun ladybird--revert (&rest _)
  "Load the page again, as `revert-buffer' does in a page buffer."
  (ladybird-reload))

(defun ladybird-new-buffer ()
  "Open the current page's URL in a new page buffer on the same host.
The new page is private when the current one is."
  (interactive nil ladybird-mode)
  (ladybird--open (or (ladybird--url) ladybird-home-url) ladybird--host
                  ladybird--private))

(defun ladybird-reopen ()
  "Open the page that was closed last again, on the same host.
Called again, open the one closed before it.  A page that cannot be
opened goes behind the others.  Private pages, pages that closed
themselves and pages without a connection do not come back."
  (interactive)
  (let ((page (or (pop ladybird--closed-pages)
                  (user-error "No page to open again"))))
    (condition-case err
        (ladybird--open (car page) (cdr page))
      (error
       (setq ladybird--closed-pages (append ladybird--closed-pages (list page)))
       (signal (car err) (cdr err))))))

(defun ladybird--read-screenshot-kind ()
  "Read what of a page to take a screenshot of, as a list (KIND SELECTOR)."
  (let ((kind (cadr (read-multiple-choice
                     "Screenshot of"
                     '((?v "visible" "What the window shows")
                       (?f "full" "The whole page")
                       (?e "element" "The element a selector finds"))))))
    (list kind (and (equal kind "element")
                    (read-string "Selector: " nil 'ladybird-selector-history)))))

(defun ladybird--show-screenshot (conn path error)
  "Show the screenshot PATH, a file of CONN's server, or the message ERROR.
One on a machine whose files Emacs cannot open is only reported."
  (let ((file (and path (ladybird--server-file conn path))))
    (cond (error (message "ladybird: %s" error))
          ;; From a timer, as the file can be on another machine.
          (file (run-at-time 0 nil (lambda ()
                                     (pop-to-buffer (find-file-noselect file)))))
          (t (ladybird--recv-screenshot-saved conn `((path . ,path)))))))

(defun ladybird-screenshot (path kind &optional callback selector)
  "Have the server save a screenshot of the page as the PNG file PATH.
PATH names a file on the server's machine; if it is nil or empty the
server chooses one.  KIND is \"visible\" for what the window shows,
\"full\" for the whole page, or \"element\" for the box of the element
that the CSS SELECTOR finds, which is waited for as `ladybird-click'
waits.  The page is that of the current page or REPL buffer, else of
the one used last.  One that no window shows becomes visible to its
scripts until the screenshot is taken.

CALLBACK, if non-nil, is called as that of `ladybird-eval' is, with the
path of the file instead of a value.  Without it the echo area tells
how it went.

Interactively, an empty PATH shows the screenshot in another window, or
only reports its name when it is on another machine that is not reached
by ssh."
  (interactive
   (progn
     (ladybird--check-view)
     (ladybird--read-args ladybird--private
       (let ((path (read-string (format "Save screenshot on %s as (empty: show it): "
                                        (ladybird--conn-name ladybird--conn))))
             (what (ladybird--read-screenshot-kind)))
         (list path (car what)
               (and (string-empty-p path)
                    (apply-partially #'ladybird--show-screenshot ladybird--conn))
               (cadr what)))))
   ladybird-mode)
  (let* ((buffer (ladybird--target-buffer t))
         (conn (buffer-local-value 'ladybird--conn buffer))
         (path (if (and path (not (string-empty-p path))
                        (ladybird--local-server-p conn))
                   (expand-file-name path)
                 path)))
    (with-current-buffer buffer
      (ladybird--request-value
       "screenshot"
       `((kind . ,kind)
         ,@(unless (member path '(nil "")) `((path . ,path)))
         ,@(when selector `((selector . ,selector))))
       'path
       (or callback
           (lambda (path error)
             (if error
                 (message "ladybird: %s" error)
               (ladybird--recv-screenshot-saved conn `((path . ,path))))))))))


;;; Pages from Lisp

(defun ladybird--target-buffer (&optional connected)
  "Return the page buffer that functions called from Lisp act on.
It is the current buffer if that is a page buffer, the REPL's page
buffer in a REPL, else the page buffer used last.  Without one, or
with CONNECTED when its page is not connected, signal a `user-error'."
  (let ((buffer (cond ((derived-mode-p 'ladybird-mode) (current-buffer))
                      ((derived-mode-p 'ladybird-repl-mode) ladybird--repl-page)
                      (t ladybird--last-buffer))))
    (unless (buffer-live-p buffer)
      (user-error "No page buffer"))
    (when connected
      (with-current-buffer buffer
        (ladybird--check-view)))
    buffer))

(defun ladybird--target-private-p ()
  "Return non-nil if the page of `ladybird--target-buffer' is private."
  (when-let* ((buffer (ignore-errors (ladybird--target-buffer))))
    (buffer-local-value 'ladybird--private buffer)))

(defun ladybird--request-value (type fields key callback)
  "Send a message of TYPE with FIELDS about the current buffer's view.
CALLBACK is called in the buffer, while it is live, with two arguments:
the field KEY of the answer, or the answer if KEY is nil, and nil; or nil
and the message of the error that came instead."
  (let ((buffer (current-buffer)))
    (ladybird--request
     ladybird--conn type `((view . ,ladybird--view) ,@fields)
     (lambda (msg)
       (with-current-buffer (if (buffer-live-p buffer) buffer (current-buffer))
         (if (equal (alist-get 'type msg) "error")
             (funcall callback nil (or (alist-get 'message msg) "unknown error"))
           (funcall callback (if key (alist-get key msg) msg) nil)))))))

(defun ladybird-current-url ()
  "Return the URL of a page.
The page is that of the current page or REPL buffer, else of the one
used last."
  (with-current-buffer (ladybird--target-buffer)
    (ladybird--url)))

(defun ladybird-current-title ()
  "Return the title of a page.
The page is that of the current page or REPL buffer, else of the one
used last."
  (with-current-buffer (ladybird--target-buffer)
    (alist-get 'title ladybird--state)))

(defun ladybird-load-html (html)
  "Show the string HTML in a page.
The page is that of the current page or REPL buffer, else of the one
used last."
  (with-current-buffer (ladybird--target-buffer t)
    (ladybird--check-input)
    (ladybird--send-view "load_html" `(html . ,html))))

(defun ladybird-page-source (&optional callback timeout)
  "Return the source of a page as the server received it.
The page is that of the current page or REPL buffer, else of the one
used last.  The source is without what scripts changed since, and that
of a PDF is the markup of its viewer.  It is empty until the whole page
has arrived, and for audio, video and images other than SVG.  Up to the
release 0.2.0 of the server it is also empty for text, such as plain
text, JSON, CSS and JavaScript.

Without CALLBACK wait for it and return it, or signal an error that says
what went wrong, such as TIMEOUT seconds without an answer, by default
30.  Waiting is not possible where `ladybird-eval-sync' cannot wait.

With CALLBACK return nil at once.  CALLBACK is called as that of
`ladybird-eval' is, with the source as the value."
  (if (not callback)
      (ladybird--wait (lambda (callback) (ladybird-page-source callback timeout))
                      (or timeout 30))
    (with-current-buffer (ladybird--target-buffer t)
      (unless (ladybird--feature-p ladybird--conn "source")
        (user-error "The server on %s does not offer page sources"
                    (ladybird--conn-name ladybird--conn)))
      (ladybird--request-value
       "request_source"
       (when timeout `((timeout . ,(round (* 1000 timeout)))))
       'text callback))
    nil))

(defun ladybird-view-source ()
  "Show the source of the page in another window.
It is the source as the server received it, see `ladybird-page-source'."
  (interactive nil ladybird-mode)
  (ladybird--check-view)
  (let ((source (ladybird-page-source)))
    (when (string-empty-p source)
      (user-error "This page has no source"))
    (with-current-buffer (get-buffer-create "*ladybird-source*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert source)
        (goto-char (point-min))
        (while (re-search-forward "\r\n?" nil t)
          (replace-match "\n"))
        (goto-char (point-min)))
      (mhtml-mode)
      (view-buffer-other-window (current-buffer)))))

(defun ladybird--report-error (_value error)
  "Show the message ERROR, if there is one."
  (when error
    (message "ladybird: %s" error)))

(defun ladybird--show-value (value error)
  "Show VALUE, what a script returned, or the message ERROR."
  (if error
      (message "ladybird: %s" error)
    (display-message-or-buffer (string-trim-right (pp-to-string value))
                               "*ladybird-eval*")))

(defun ladybird-eval (source &optional callback args timeout)
  "Run the JavaScript SOURCE in a page and call CALLBACK with its value.
The page is that of the current page or REPL buffer, else of the one
used last; a frame of the page from another site is out of reach.  The value is
that of the last expression in SOURCE, as in a browser's console:
\"document.title\" has one without a return.  A promise is awaited.

With ARGS, a non-empty list, SOURCE is a function that is called with
them, as in

  (ladybird-eval \"(sel) => document.querySelector(sel)?.href\"
                 #\='my-callback \='(\"a.next\"))

Each is a value that `json-serialize' takes, or nil for null; inside a
vector or an alist null is `:null'.

CALLBACK is called once, in the page buffer if that is live, with two
arguments: the value and nil, or nil and a string that says what went
wrong.  An object is an alist with symbols as keys, an array a vector;
null, false and undefined are nil.  The page can make the value
anything, so do not trust it.  These go wrong:

- the script throws, or its value is no JSON or longer than 16 MiB;
- it has no value within TIMEOUT seconds, by default 30; it is not
  stopped then;
- the page goes to another document, crashes or closes;
- the connection is lost, which can be before this returns.

CALLBACK can run in a process filter, with the limits that
`ladybird-load-finished-functions' describes.  Without it only an error
is shown.

Interactively, show the value."
  (interactive (ladybird--read-args (ladybird--target-private-p)
                 (list (read-string "Eval in page: " nil 'ladybird-eval-history)
                       #'ladybird--show-value)))
  (with-current-buffer (ladybird--target-buffer t)
    (unless (ladybird--feature-p ladybird--conn "eval")
      (user-error "The server on %s does not offer eval"
                  (ladybird--conn-name ladybird--conn)))
    (ladybird--request-value
     "eval"
     `((source . ,source)
       ,@(when args
           `((args . ,(vconcat (mapcar (lambda (arg) (or arg :null)) args)))))
       ,@(when timeout `((timeout . ,(round (* 1000 timeout))))))
     'value
     (or callback #'ladybird--report-error))
    nil))

(defun ladybird-eval-sync (source &optional args timeout)
  "Run the JavaScript SOURCE in a page and return its value.
SOURCE, ARGS and the value are those of `ladybird-eval'.  What goes
wrong is signalled as an error, also when there is no value within
TIMEOUT seconds, by default 5.

Emacs waits for the value.  This cannot be called in a callback of
`ladybird-eval' or a function of the hooks about pages."
  (let ((timeout (or timeout 5)))
    (ladybird--wait (lambda (callback) (ladybird-eval source callback args timeout))
                    timeout)))

(defun ladybird--wait (start timeout &optional conn)
  "Call START with a callback and wait until that is called.
The callback takes a value and an error message, as that of
`ladybird-eval' does.  Return the value, or signal the message as an
error.  The server is that of CONN, by default that of the page of
`ladybird--target-buffer'.  It is to answer within TIMEOUT seconds;
after 2 more the wait ends with an error."
  (let* ((conn (or conn (buffer-local-value 'ladybird--conn
                                            (ladybird--target-buffer t))))
         (deadline (+ (float-time) timeout 2))
         (answer nil))
    (when (ladybird--conn-draining conn)
      (error "Cannot wait for a page while a message of its server is handled"))
    (funcall start (lambda (value error) (setq answer (list value error))))
    (while (and (not answer) (< (float-time) deadline))
      (accept-process-output (ladybird--conn-process conn) 0.1))
    (pcase answer
      ('nil (error "No answer from %s" (ladybird--conn-name conn)))
      (`(,value nil) value)
      (`(,_ ,error) (error "%s" error)))))


;;; Elements

(defun ladybird--act (type selector fields callback timeout)
  "Send TYPE with FIELDS about the element that SELECTOR finds.
CALLBACK and TIMEOUT are those of `ladybird-click'."
  (if (not callback)
      (ladybird--wait (lambda (callback)
                        (ladybird--act type selector fields callback timeout))
                      (or timeout 30))
    (with-current-buffer (ladybird--target-buffer t)
      (unless (ladybird--feature-p ladybird--conn "elements")
        (user-error "The server on %s does not offer elements"
                    (ladybird--conn-name ladybird--conn)))
      (unless (equal type "wait_for")
        (ladybird--check-input))
      (ladybird--request-value
       type
       `((selector . ,selector) ,@fields
         ,@(when timeout `((timeout . ,(round (* 1000 timeout))))))
       'type
       (lambda (done error) (funcall callback (and done t) error))))
    nil))

(defun ladybird-click (selector &optional callback timeout)
  "Click the element that the CSS SELECTOR finds.
The page is that of the current page or REPL buffer, else of the one
used last.
The element is the first match that shows in the document of the page.
If the server lists the \"elements_in_frames\" feature, its shadow trees
and then the documents of its frames are looked in after that.
It is scrolled into view and pressed and released in its middle, and
the page takes that for a click of the user: it may open a window then,
for example.  While nothing that matches shows, or the element is
disabled or covered, it is waited for, also in the next document the
page goes to.  When the click leads to another page, as one on a link
does, it is done when that page has loaded, if the server lists the
\"click_load\" feature.  A page that asks the network for the next one
and shows it itself is waited for too, for up to three seconds.  A
dialog that stays open after the click ends the wait.

Without CALLBACK wait until it is done and return t, or signal an error
that says what went wrong: TIMEOUT seconds passed, by default 30, before
or after the click was made; the page that the click leads to could not
be loaded; SELECTOR is no selector; the page crashed or closed; the
connection was lost.  Waiting is not possible where
`ladybird-eval-sync' cannot wait.

With CALLBACK return nil at once.  CALLBACK is called as that of
`ladybird-eval' is, with t instead of a value.

Interactively, read SELECTOR and do not wait."
  (interactive (ladybird--read-args (ladybird--target-private-p)
                 (list (read-string "Click: " nil 'ladybird-selector-history)
                       #'ladybird--report-error)))
  (ladybird--act "click" selector nil callback timeout))

(defun ladybird-fill (selector text &optional callback timeout)
  "Put TEXT in the field that the CSS SELECTOR finds, as if it was typed.
The field is found and waited for as `ladybird-click' finds and waits
for an element, also while it is read-only, and it gets the focus.  What
a text field, a text area or an editable element holds is replaced with
TEXT; an empty TEXT clears it.  A select chooses the option whose label
is TEXT, else the one whose value is.  An input for a date, a time, a
colour or a range takes TEXT as its value, written as a script reads
it: \"2026-12-18\", \"09:30\", \"#ff0000\", \"7\".  Another element, a select
without that option, or a TEXT that is no value of such an input is an
error at once.  It is done when what the page began with the text has
ended, as `ladybird-click' is.  CALLBACK and TIMEOUT are those of that.

Interactively, read SELECTOR and TEXT and do not wait."
  (interactive (ladybird--read-args (ladybird--target-private-p)
                 (list (read-string "Fill: " nil 'ladybird-selector-history)
                       (read-string "Text: ")
                       #'ladybird--report-error)))
  (ladybird--act "fill" selector `((text . ,text)) callback timeout))

(defun ladybird-wait-for (selector &optional callback timeout)
  "Wait until an element that the CSS SELECTOR finds shows in the page.
The element is found as `ladybird-click' finds it.  CALLBACK and
TIMEOUT are those of `ladybird-click'."
  (ladybird--act "wait_for" selector nil callback timeout))


;;; Editing a field in a buffer

(defconst ladybird--edit-field-source
  "(id) => {
  let field = document.activeElement;
  for (let inner = field; inner;
       inner = field.shadowRoot?.activeElement ?? field.contentDocument?.activeElement)
    field = inner;
  const isInput = field?.matches('input, textarea');
  if (!(isInput ? field.matches(':read-write') && field.type !== 'password'
        : field?.isContentEditable && field.hasAttribute('contenteditable')))
    return null;
  if (id) field.setAttribute('data-ladybird-field', id);
  else field.removeAttribute('data-ladybird-field');
  if (isInput) return field.value;
  // innerText has an empty line between two paragraphs, which would become a
  // paragraph when the text is put back.
  const parts = [...field.childNodes].filter(
    (node) => node.nodeType === 1 || (node.nodeType === 3 && node.data.trim()));
  return parts.length && parts.every(
    (node) => node.nodeType === 1 && getComputedStyle(node).display === 'block')
    ? parts.map((node) => node.innerText.replace(/\\n$/, '')).join('\\n')
    : field.innerText;
}"
  "JavaScript function that returns the text of the focused field.
It is null without a field that can be edited, and for a password.  The
field gets the argument as an attribute, by which it is found again, and
loses that for null.")

(defun ladybird--marked-field (id)
  "Return a selector for the field that a script gave the attribute ID."
  (format "[data-ladybird-field=\"%s\"]" id))

(defun ladybird-edit-field ()
  "Edit the text of the page's focused field in a buffer of its own.
\\<string-edit-minor-mode-map>\\[string-edit-done] in that buffer puts \
the text in the field and \\[string-edit-abort] leaves
the field as it is.  A text that the field does not take goes to the
kill ring."
  (interactive nil ladybird-mode)
  (ladybird--check-input)
  (let* ((page (current-buffer))
         (id (format "%x" (random most-positive-fixnum)))
         (text (ladybird-eval-sync ladybird--edit-field-source (list id))))
    (unless (stringp text)
      (user-error "No text field that can be edited here has the focus"))
    (string-edit
     nil text
     (lambda (edited)
       (unless (equal edited text)
         (ladybird--fill-edited page (ladybird--marked-field id) edited))))))

(defun ladybird--fill-edited (page selector text)
  "Put TEXT in the field that SELECTOR finds in the page of the buffer PAGE.
When the field does not have it then, put it in the kill ring."
  (let* ((keep (lambda (why)
                 (kill-new text)
                 (message "ladybird: %s; the text is in the kill ring" why)))
         (words (lambda (string) (split-string string "[ \t\n\r\u00a0]+" t)))
         (check (lambda (value error)
                  ;; An editable element has white space of its own.
                  (unless (and (stringp value)
                               (equal (funcall words value) (funcall words text)))
                    (funcall keep (or error "the field has another text now")))))
         (done (lambda (_done error)
                 (if error
                     (funcall keep error)
                   (ladybird-eval ladybird--edit-field-source check '(nil))))))
    (condition-case err
        (with-current-buffer page
          (ladybird-fill selector text done 5))
      (error (funcall keep (error-message-string err))))))


;;; Logins

(defconst ladybird--login-fields-source
  "(origin, id) => {
  // A page can replace self.origin, and location.origin of a sandboxed one is
  // that of its URL.
  if (location.origin !== origin || self.origin !== origin) return null;
  const fields = [...document.querySelectorAll('input')].filter(
    (field) => field.matches(':read-write') && field.offsetWidth && field.offsetHeight
      && field.checkVisibility({ opacityProperty: true, visibilityProperty: true }));
  const names = (field, ...purposes) =>
    (field.getAttribute('autocomplete') ?? '').toLowerCase().split(/\\s+/)
      .some((word) => purposes.includes(word));
  const passwords = fields.filter((field) => field.type === 'password'
    && !names(field, 'new-password', 'one-time-code'));
  const password = passwords.find((field) => names(field, 'current-password'))
    ?? passwords[0];
  const users = fields.filter((field) => ['text', 'email', 'tel'].includes(field.type)
    && (!password || (field.form === password.form
                      && fields.indexOf(field) < fields.indexOf(password))));
  const user = users.find((field) => names(field, 'username'))
    ?? (password ? users.at(-1) : users.find((field) => names(field, 'email')));
  user?.setAttribute('data-ladybird-field', id + '-user');
  password?.setAttribute('data-ladybird-field', id + '-password');
  return [Boolean(user), Boolean(password)];
}"
  "JavaScript function that finds the login form of a page.
It returns whether there are a field for the user name and one for the
password, and gives them its second argument as an attribute.  On a page
that is not of the origin that is its first argument it returns null.")

(defun ladybird--page-origin ()
  "Return the origin of the current page, or nil if it is no http(s) page."
  (let ((url (url-generic-parse-url (ladybird--url))))
    (when (member (url-type url) '("http" "https"))
      (concat (url-type url) "://" (url-host url)
              (when-let* ((port (url-port-if-non-default url)))
                (format ":%d" port))))))

(defun ladybird--read-login (origin)
  "Return a login that `auth-sources' has for ORIGIN.
With those of more than one user, read the name of the user."
  (let ((logins (seq-uniq
                 (mapcar (lambda (login) (cons (or (plist-get login :user) "") login))
                         (ladybird--stored-logins origin nil 100))
                 (lambda (one other) (equal (car one) (car other))))))
    (unless logins
      (user-error "No login for %s is stored" origin))
    (cdr (if (cdr logins)
             (assoc (completing-read (format-prompt "User name for %s" (caar logins) origin)
                                     logins nil t nil t (caar logins))
                    logins)
           (car logins)))))

(defun ladybird-fill-login ()
  "Fill in the login that `auth-sources' has for the site of the page.
The user name and the password go to the first form for them that shows,
outside the frames of the page.  On a page that asks for the user name
alone only that is filled in.  The form is not sent."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (let* ((page (current-buffer))
         (origin (or (ladybird--page-origin) (user-error "This page is of no site")))
         (login (ladybird--read-login origin))
         (name (plist-get login :user))
         (id (format "%x" (random most-positive-fixnum))))
    (unless (or (string-match-p
                 "\\`\\(?:https:\\|http://\\(?:localhost\\|127\\.0\\.0\\.1\\|\\[::1]\\)\\(?:\\'\\|:\\)\\)"
                 origin)
                (yes-or-no-p (format "%s is not encrypted; fill in the login? " origin)))
      (user-error "Nothing was filled in"))
    (pcase (ladybird-eval-sync ladybird--login-fields-source (list origin id))
      ;; The page can have gone to another site while the login was read.
      ((guard (not (equal origin (ladybird--page-origin))))
       (user-error "The page has gone to another site"))
      (`[,user ,password]
       (unless (or password (and user name))
         (user-error "The page has no form for the login"))
       (let* ((secret (and password (auth-info-password login)))
              ;; An error can quote the password.
              (failed (lambda () (message "ladybird: the password was not filled in")))
              (fill-password
               (lambda (_done error)
                 (cond (error (ladybird--report-error nil error))
                       ((and password (buffer-live-p page))
                        (condition-case nil
                            (ladybird-fill
                             (ladybird--marked-field (concat id "-password")) secret
                             (lambda (_done error) (when error (funcall failed))) 5)
                          (error (funcall failed))))))))
         (if (and user name)
             (ladybird-fill (ladybird--marked-field (concat id "-user"))
                            name fill-password 5)
           (funcall fill-password t nil))))
      (_ (user-error "The page is not known to be one of %s" origin)))))


;;; Headings

(defconst ladybird--headings-source
  "Array.from(document.querySelectorAll('h1, h2, h3, h4, h5, h6'),
  (heading) => [Number(heading.localName[1]),
                heading.getClientRects().length ? heading.innerText : ''])"
  "JavaScript whose value is the headings of a page.
Each is an array of its level and its text, which is empty for one that
does not show.")

(defconst ladybird--scroll-to-heading-source
  "(index, text) => {
  const headings = [...document.querySelectorAll('h1, h2, h3, h4, h5, h6')];
  const heading = [headings[index], ...headings].find((h) => h?.innerText === text)
    ?? headings[index];
  if (!heading) throw new Error('The page has this heading no more');
  heading.scrollIntoView({block: 'start', behavior: 'instant'});
}"
  "JavaScript function that scrolls to a heading of a page.
It takes the index and the text that `ladybird--headings-source' had for
it.  When the headings have changed since, the text finds it.")

(defun ladybird--imenu-index ()
  "Return the headings of the page as an index for `imenu'.
They are in the order of the page, indented by their level, and a name
that is there already gets a number."
  ;; The page changes without a change of the buffer, so an index that a
  ;; command has kept for `buffer-modified-tick' is not to be used again.
  (restore-buffer-modified-p t)
  (restore-buffer-modified-p nil)
  (cl-loop
   with names = (make-hash-table :test #'equal)
   for heading across (ladybird-eval-sync ladybird--headings-source)
   for index from 0
   for text = (aref heading 1)
   for name = (string-clean-whitespace (ladybird--clean text))
   unless (string-empty-p name)
   ;; The page can answer with any level.
   collect (let* ((level (max 1 (min 6 (aref heading 0))))
                  (indent (make-string (* 2 (1- level)) ?\s))
                  (name (concat indent name))
                  (count (cl-incf (gethash name names 0))))
             (list (if (= count 1) name (format "%s (%d)" name count))
                   (point-min) #'ladybird--scroll-to-heading index text))))

(defun ladybird--scroll-to-heading (_name _position index text)
  "Scroll the page to the heading with INDEX and TEXT.
See `ladybird--scroll-to-heading-source'."
  (ladybird--check-input)
  (ladybird-eval ladybird--scroll-to-heading-source nil (list index text)))


;;; Links by text

(defconst ladybird--links-source
  "Array.from(document.links, (link) => [
  link.innerText.trim() || link.getAttribute('aria-label') || link.title
    || link.alt || link.querySelector('img[alt]')?.alt || '',
  link.href])"
  "JavaScript whose value is the links of a page.
Each is an array of its text and its URL.")

(defun ladybird--read-link ()
  "Read a link of the current page by its text or its URL and return the URL.
The links are in the order of the page, the first one the default.  Only
those that `ladybird--link-url-p' accepts are among them.  Any part of a
text or a URL completes."
  (let* ((completion-category-defaults
          (cons '(multi-category (styles substring basic))
                completion-category-defaults))
         (links
          (cl-loop
           for link across (ladybird-eval-sync ladybird--links-source)
           for text = (string-clean-whitespace (ladybird--clean (aref link 0)))
           for url = (aref link 1)
           when (ladybird--link-url-p url (ladybird--url))
           collect (cons (propertize
                          (concat (truncate-string-to-width text 80 nil nil t)
                                  (unless (string-empty-p text) "  ")
                                  (propertize (ladybird--clean url)
                                              'face 'completions-annotations))
                          ;; By this Embark acts on the URL.
                          'multi-category (cons 'url url))
                         url)))
         (links (or (delete-dups links) (user-error "The page has no links"))))
    (cdr (assoc (completing-read
                 "Link: "
                 (lambda (string predicate action)
                   (if (eq action 'metadata)
                       '(metadata (category . multi-category)
                                  (display-sort-function . identity)
                                  (cycle-sort-function . identity))
                     (complete-with-action action links string predicate)))
                 nil t nil t (caar links))
                links))))

(defun ladybird-follow-link (url &optional new-buffer)
  "Load URL, that of a link of the page.
Interactively, read one of the links of the page by its text or its URL,
also one that does not show, but none in a frame or a shadow root.  A
link to a file here shows the file in another window, as a click does.
With a prefix argument NEW-BUFFER the link opens in a new page buffer."
  (interactive
   (let ((page (current-buffer)))
     (ladybird--check-view)
     (unless current-prefix-arg
       (ladybird--check-input))
     (ladybird--read-args ladybird--private
       (list (prog1 (ladybird--read-link)
               (unless (eq (current-buffer) page)
                 (user-error "The page has closed")))
             current-prefix-arg)))
   ladybird-mode)
  (if-let* ((file (and (not new-buffer) (ladybird--file-link url))))
      (ladybird--open-file-link file)
    (ladybird--follow-link url new-buffer)))


;;; JavaScript REPL

(defvar ladybird-repl-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map comint-mode-map)
    (define-key map (kbd "TAB") #'completion-at-point)
    map)
  "Keymap of `ladybird-repl-mode'.")

(define-derived-mode ladybird-repl-mode comint-mode "Ladybird REPL"
  "Major mode of the JavaScript REPL of a page; see `ladybird-repl'."
  (setq-local comint-input-sender #'ladybird--repl-send)
  (setq-local comint-prompt-regexp "^js> ")
  (setq-local comint-prompt-read-only t)
  (setq-local completion-at-point-functions (list #'ladybird--repl-complete)))

(defun ladybird-repl ()
  "Show the JavaScript REPL of a page.
The page is that of the current page or REPL buffer, else of the one
used last.
A line of input runs as `ladybird-eval' runs a script, and its value is
shown as a browser's console shows it.  The page sends its console
output while the REPL is there, and it shows up in the REPL too.
\\<ladybird-repl-mode-map>\\[completion-at-point] completes the name of a global or a
property before point."
  (interactive)
  (let ((page (ladybird--target-buffer t)))
    (pop-to-buffer
     (with-current-buffer page
       (unless (buffer-live-p ladybird--repl)
         (setq ladybird--repl (generate-new-buffer
                               (format "*ladybird-repl: %s*" (buffer-name))))
         (with-current-buffer ladybird--repl
           (ladybird-repl-mode)
           (setq ladybird--repl-page page)
           (add-hook 'kill-buffer-hook #'ladybird--repl-killed nil t)
           (comint-output-filter (make-pipe-process :name "ladybird-repl"
                                                    :buffer (current-buffer)
                                                    :noquery t)
                                 "js> "))
         (add-hook 'ladybird-console-functions #'ladybird--repl-console nil t)
         (ladybird--send-console))
       ladybird--repl))))

(defun ladybird--send-console ()
  "Have the page send its console output while the console or the REPL wants it."
  (ladybird--send-view "set_console"
                       `(enabled . ,(ladybird--bool (or ladybird--console
                                                        (buffer-live-p ladybird--repl))))))

(defun ladybird--repl-killed ()
  "Let the page of the REPL that is killed stop sending what only it wanted."
  (let ((repl (current-buffer)))
    (when (buffer-live-p ladybird--repl-page)
      (with-current-buffer ladybird--repl-page
        (when (eq ladybird--repl repl)
          (setq ladybird--repl nil)
          (remove-hook 'ladybird-console-functions #'ladybird--repl-console t)
          (when (and ladybird--view (ladybird--ready-p ladybird--conn))
            (ladybird--send-console)))))))

(defun ladybird--repl-show (process text)
  "Show TEXT, unless it is nil, then a prompt in the REPL of PROCESS."
  (when (buffer-live-p (process-buffer process))
    (with-current-buffer (process-buffer process)
      (comint-output-filter process (concat text (and text "\n") "js> ")))))

(defun ladybird--repl-send (process input)
  "Run INPUT in the page of the REPL of PROCESS and show its value."
  (let ((page ladybird--repl-page)
        (show (lambda (value error)
                (ladybird--repl-show
                 process (if error
                             (propertize (bidi-string-strip-control-characters error)
                                         'font-lock-face 'error)
                           (bidi-string-strip-control-characters value))))))
    (cond
     ((string-blank-p input) (ladybird--repl-show process nil))
     ((not (buffer-live-p page)) (funcall show nil "The page is closed"))
     (t
      (with-current-buffer page
        (condition-case err
            (progn
              (ladybird--check-view)
              (unless (ladybird--feature-p ladybird--conn "eval")
                (user-error "The server on %s does not offer eval"
                            (ladybird--conn-name ladybird--conn)))
              (ladybird--request-value
               "eval" `((source . ,input) (print . t)) 'value show))
          (user-error (funcall show nil (error-message-string err)))))))))

(defun ladybird--repl-console (level text)
  "Show console output TEXT of LEVEL in the REPL of the current page buffer.
It goes above a prompt that waits for input."
  (when-let* (((buffer-live-p ladybird--repl))
              (process (get-buffer-process ladybird--repl)))
    (with-current-buffer ladybird--repl
      (let ((inhibit-read-only t))
        (save-excursion
          (goto-char (if (and comint-last-prompt
                              (= (cdr comint-last-prompt) (process-mark process)))
                         (car comint-last-prompt)
                       (process-mark process)))
          (insert-before-markers
           (propertize (concat (bidi-string-strip-control-characters text) "\n")
                       'font-lock-face (pcase level
                                         ("error" 'error)
                                         ("warn" 'warning))
                       'field 'output)))))))

(defun ladybird--repl-complete ()
  "Complete the name of a global or a property before point.
The names are those of the REPL's page, which is asked for them once
they are needed; a function of `completion-at-point-functions'."
  (when-let* ((process (get-buffer-process (current-buffer)))
              (mark (process-mark process))
              ((>= (point) mark))
              (page ladybird--repl-page)
              ((buffer-live-p page)))
    (let ((source (buffer-substring-no-properties mark (point)))
          (matches 'unknown))
      ;; Output can come before the input while the page is asked.
      (list (copy-marker (save-excursion (skip-chars-backward "[:alnum:]_$" mark)
                                         (point)))
            (copy-marker (point) t)
            ;; The page matches a name in lower case without regard to case.
            (completion-table-case-fold
             (lambda (string predicate action)
               (when (eq matches 'unknown)
                 (setq matches (ladybird--repl-matches page source)))
               (complete-with-action action matches string predicate)))))))

(defun ladybird--repl-matches (page source)
  "Return the names that the page of the buffer PAGE has to complete SOURCE.
Return nil when it has none or does not answer within a second."
  (with-current-buffer page
    (ignore-errors
      (and (ladybird--feature-p ladybird--conn "eval")
           (append (alist-get 'matches
                              (ladybird--wait
                               (lambda (callback)
                                 (ladybird--request-value
                                  "complete" `((source . ,source) (timeout . 1000))
                                  nil callback))
                               1))
                   nil)))))


;;; Bookmarks

(defun ladybird-bookmark-make-record ()
  "Return a bookmark record of the current page: its title, URL and host."
  (let ((url (or (ladybird--url) (user-error "This page has no URL")))
        (title (ladybird--clean (alist-get 'title ladybird--state))))
    `(,(if (string-empty-p title) url title)
      (location . ,url)
      (host . ,(car ladybird--host))
      (handler . ladybird-bookmark-jump))))

;;;###autoload
(defun ladybird-bookmark-jump (bookmark)
  "Open the page of BOOKMARK in a new page buffer and make it current.
It opens on the host with the label it was on, or, for a page of the
local server, where `ladybird' opens pages."
  (let ((url (bookmark-prop-get bookmark 'location))
        (host (bookmark-prop-get bookmark 'host)))
    (set-buffer (ladybird--open url (ladybird--host host)))))

(put 'ladybird-bookmark-jump 'bookmark-handler-type "Ladybird")


;;; Downloads

(defcustom ladybird-download-finished-functions nil
  "Functions called when a download is over, with the download.
The download is an alist of what the server says of it: `status' is
\"completed\", \"failed\" or \"canceled\", `name' is the file's name,
`path' its path on the server's machine, `url' where it came from and
`error' why it failed.  `file' is the name Emacs opens the file by, or
nil when the server is on another machine and reached otherwise than
by ssh.  They are called in the page buffer that started the download
while it is there; see `ladybird-load-finished-functions' for how."
  :type 'hook
  :group 'ladybird)

(defconst ladybird--downloads-buffer "*ladybird-downloads*"
  "Name of the buffer of `ladybird-downloads'.")

(defun ladybird--server-file (conn path)
  "Return the name Emacs opens PATH by, a file of CONN's server, or nil.
That is PATH for a server on this machine, a remote file name for one
reached by ssh, and nil for others."
  (let ((endpoint (or (ladybird--conn-endpoint conn) (ladybird--conn-dialed conn))))
    (cond ((ladybird--local-server-p conn) path)
          ((eq (plist-get endpoint :kind) 'ssh)
           (let ((port (plist-get endpoint :port)))
             (concat "/ssh:" (plist-get endpoint :host)
                     (and port (format "#%d" port)) ":" path))))))

(defun ladybird--download-place (conn download)
  "Return where DOWNLOAD of CONN is, to be shown."
  (let ((path (alist-get 'path download)))
    (or (ladybird--server-file conn path)
        (format "%s on %s" path (ladybird--conn-name conn)))))

(defun ladybird--note-download (conn download &optional quiet)
  "Keep DOWNLOAD of CONN and report how its status changed.
A download that is over runs `ladybird-download-finished-functions'.
With QUIET a download that CONN did not have is not reported."
  (let* ((id (alist-get 'id download))
         (old (gethash id (ladybird--conn-downloads conn)))
         (status (alist-get 'status download))
         (name (alist-get 'name download)))
    (puthash id download (ladybird--conn-downloads conn))
    (unless (or (equal status (alist-get 'status old))
                (and quiet (not old)))
      (pcase status
        ("in_progress"
         (unless old
           (message "ladybird: downloading %s" name)))
        ("completed"
         (message "ladybird: downloaded %s to %s" name
                  (ladybird--download-place conn download)))
        ("failed"
         (message "ladybird: download of %s failed: %s" name
                  (alist-get 'error download)))
        ("canceled"
         (message "ladybird: download of %s canceled" name)))
      (when (member status '("completed" "failed" "canceled"))
        (let ((buffer (gethash (alist-get 'view download)
                               (ladybird--conn-views conn))))
          (with-current-buffer (if (buffer-live-p buffer) buffer (current-buffer))
            (ladybird--run-functions
             'ladybird-download-finished-functions
             (cons (cons 'file (ladybird--server-file
                                conn (alist-get 'path download)))
                   download))))))))

(ladybird--defhandler "download" (conn msg)
  "Keep the download that MSG of CONN describes, and report its changes."
  (ladybird--note-download conn (assq-delete-all 'type (copy-alist msg)))
  (ladybird--downloads-changed))

(defun ladybird--welcome-downloads (conn welcome)
  "Take the downloads that WELCOME lists as those of CONN.
Those that the same server process had before and that changed while
CONN was away are reported, as `download' messages would be."
  (let ((old (ladybird--conn-downloads conn)))
    (setf (ladybird--conn-downloads conn) (make-hash-table))
    (seq-doseq (download (alist-get 'downloads welcome))
      (let ((known (and (not (ladybird--conn-server-changed conn))
                        (gethash (alist-get 'id download) old))))
        (when known
          (puthash (alist-get 'id download) known (ladybird--conn-downloads conn)))
        (ladybird--note-download conn download t)))))

(ladybird--defhandler "download_removed" (conn msg)
  "Forget the download of CONN that MSG names."
  (remhash (alist-get 'id msg) (ladybird--conn-downloads conn))
  (ladybird--downloads-changed))

(defun ladybird--downloads-changed ()
  "Show the downloads again in the buffer of `ladybird-downloads'.
The windows that show it keep their start, and stay at their download."
  (when-let* ((buffer (get-buffer ladybird--downloads-buffer)))
    (with-current-buffer buffer
      (when (derived-mode-p 'ladybird-downloads-mode)
        (let ((places (mapcar (lambda (window)
                                (save-excursion
                                  (goto-char (window-point window))
                                  (list window (window-start window)
                                        (tabulated-list-get-id) (current-column))))
                              (get-buffer-window-list buffer nil t))))
          (tabulated-list-print t)
          (pcase-dolist (`(,window ,start ,id ,column) places)
            (set-window-start window (min start (point-max)) t)
            (unless (eq window (selected-window))
              (save-excursion
                (goto-char (if id (point-min) (point-max)))
                (while (and (not (eobp)) (not (equal (tabulated-list-get-id) id)))
                  (forward-line 1))
                (move-to-column column)
                (set-window-point window (point))))))))))

(defun ladybird--download-entries ()
  "Return the entries of `ladybird-downloads-mode'."
  (let (entries)
    (dolist (conn (reverse ladybird--conns))
      (let (downloads)
        (maphash (lambda (_id download) (push download downloads))
                 (ladybird--conn-downloads conn))
        (dolist (download (sort downloads
                                (lambda (a b) (< (alist-get 'id a) (alist-get 'id b)))))
          (push (list (cons conn (alist-get 'id download))
                      (vector (alist-get 'name download)
                              (ladybird--download-status conn download)
                              (ladybird--download-size download)
                              (ladybird--download-place conn download)))
                entries))))
    (nreverse entries)))

(defun ladybird--download-status (conn download)
  "Return the status of DOWNLOAD of CONN as it is shown.
What became of one that is not over is not known while CONN is down."
  (pcase (alist-get 'status download)
    ((and (or "in_progress" "paused") (guard (not (ladybird--ready-p conn))))
     "disconnected")
    ("in_progress" "in progress")
    (status status)))

(defun ladybird--download-size (download)
  "Return how much of DOWNLOAD came, as it is shown."
  (let ((received (or (alist-get 'received download) 0))
        (total (alist-get 'total download)))
    (cond
     ((equal (alist-get 'status download) "completed")
      (file-size-human-readable received))
     ((and total (> total 0))
      (format "%s of %s, %d%%" (file-size-human-readable received)
              (file-size-human-readable total) (/ (* 100 received) total)))
     (t (file-size-human-readable received)))))

(defvar ladybird-downloads-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'ladybird-download-open)
    (define-key map (kbd "o") #'ladybird-download-open-other-window)
    (define-key map (kbd "d") #'ladybird-download-dired)
    (define-key map (kbd "k") #'ladybird-download-cancel)
    (define-key map (kbd "P") #'ladybird-download-pause-or-resume)
    (define-key map (kbd "C") #'ladybird-download-clear)
    map)
  "Keymap of `ladybird-downloads-mode'.")

(define-derived-mode ladybird-downloads-mode tabulated-list-mode "Ladybird Downloads"
  "Major mode of the list of downloads of `ladybird-downloads'.
\\{ladybird-downloads-mode-map}"
  (setq tabulated-list-format [("Name" 30 t) ("Status" 12 t) ("Size" 24 nil)
                               ("File" 0 t)]
        tabulated-list-padding 1
        tabulated-list-entries #'ladybird--download-entries)
  (tabulated-list-init-header))

;;;###autoload
(defun ladybird-downloads ()
  "List the downloads of the pages, with what came of them so far.
The list goes on changing while it is shown."
  (interactive)
  (with-current-buffer (get-buffer-create ladybird--downloads-buffer)
    (unless (derived-mode-p 'ladybird-downloads-mode)
      (ladybird-downloads-mode))
    (tabulated-list-print t))
  (pop-to-buffer ladybird--downloads-buffer))

(defun ladybird--download-at-point ()
  "Return (CONN . DOWNLOAD) of the line at point, or signal a `user-error'."
  (pcase (tabulated-list-get-id)
    (`(,conn . ,id)
     (cons conn (or (gethash id (ladybird--conn-downloads conn))
                    (user-error "The download is gone"))))
    (_ (user-error "No download on this line"))))

(defun ladybird--download-command (type)
  "Send TYPE about the download at point to its server."
  (pcase-let ((`(,conn . ,download) (ladybird--download-at-point)))
    (unless (ladybird--ready-p conn)
      (user-error "Not connected to %s" (ladybird--conn-name conn)))
    (ladybird--send conn `((type . ,type) (id . ,(alist-get 'id download))))))

(defun ladybird--download-open-file ()
  "Return the file of the completed download at point."
  (pcase-let ((`(,conn . ,download) (ladybird--download-at-point)))
    (unless (equal (alist-get 'status download) "completed")
      (user-error "%s is not downloaded" (alist-get 'name download)))
    (or (ladybird--server-file conn (alist-get 'path download))
        (user-error "%s is on %s, the server's machine"
                    (alist-get 'path download) (ladybird--conn-name conn)))))

(defun ladybird-download-open ()
  "Visit the file of the download at point."
  (interactive nil ladybird-downloads-mode)
  (find-file (ladybird--download-open-file)))

(defun ladybird-download-open-other-window ()
  "Visit the file of the download at point in another window."
  (interactive nil ladybird-downloads-mode)
  (find-file-other-window (ladybird--download-open-file)))

(defun ladybird-download-dired ()
  "Show the directory of the download at point in Dired, at its file."
  (interactive nil ladybird-downloads-mode)
  (pcase-let ((`(,conn . ,download) (ladybird--download-at-point)))
    (dired-jump nil (or (ladybird--server-file conn (alist-get 'path download))
                        (user-error "%s is on %s, the server's machine"
                                    (alist-get 'path download)
                                    (ladybird--conn-name conn))))))

(defun ladybird-download-cancel ()
  "Stop the download at point and delete what it saved."
  (interactive nil ladybird-downloads-mode)
  (pcase-let ((`(,_ . ,download) (ladybird--download-at-point)))
    (unless (member (alist-get 'status download) '("in_progress" "paused"))
      (user-error "The download of %s is over" (alist-get 'name download)))
    (ladybird--download-command "cancel_download")))

(defun ladybird-download-pause-or-resume ()
  "Pause the download at point, or resume it when it is paused."
  (interactive nil ladybird-downloads-mode)
  (pcase-let ((`(,_ . ,download) (ladybird--download-at-point)))
    (pcase (alist-get 'status download)
      ("paused" (ladybird--download-command "resume_download"))
      ("in_progress"
       (unless (alist-get 'resumable download)
         (user-error "The server cannot go on with %s later, so it cannot pause it"
                     (alist-get 'name download)))
       (ladybird--download-command "pause_download"))
      (_ (user-error "The download of %s is over" (alist-get 'name download))))))

(defun ladybird-download-clear ()
  "Forget the downloads that are over, on every server."
  (interactive nil ladybird-downloads-mode)
  (dolist (conn ladybird--conns)
    (when (and (ladybird--ready-p conn) (ladybird--feature-p conn "downloads"))
      (ladybird--send conn '((type . "clear_downloads"))))))

;;; Console and browse-url

(defun ladybird-toggle-console ()
  "Turn the page's console output on or off.
The output is collected in the buffer `ladybird-console-buffer',
beginning with what the server kept of it from before."
  (interactive nil ladybird-mode)
  (ladybird--check-view)
  (setq ladybird--console (not ladybird--console))
  (ladybird--send-console)
  (if (not ladybird--console)
      (message "Console output off")
    (with-current-buffer (get-buffer-create ladybird-console-buffer)
      (unless (derived-mode-p 'special-mode)
        (special-mode)))
    (display-buffer ladybird-console-buffer)))

;;;###autoload
(defun ladybird-browse-url (url &optional new-session)
  "Show URL in a page buffer; a function for `browse-url-browser-function'.
The page buffer used last loads URL, unless there is none, its page is a
program's or NEW-SESSION is non-nil: then URL opens in a new page buffer on
`ladybird-default-host'."
  (interactive (progn (require 'browse-url)
                      (ladybird--read-args
                          (and (buffer-live-p ladybird--last-buffer)
                               (buffer-local-value 'ladybird--private ladybird--last-buffer))
                        (browse-url-interactive-arg "URL: "))))
  (let ((buffer (and (not new-session)
                     (buffer-live-p ladybird--last-buffer)
                     (with-current-buffer ladybird--last-buffer
                       (and ladybird--view (ladybird--ready-p ladybird--conn)
                            (not ladybird--program-page)))
                     ladybird--last-buffer)))
    (if (not buffer)
        (ladybird--open url (ladybird--host nil))
      (pop-to-buffer-same-window buffer)
      (ladybird--send-view "load" `(url . ,url))
      buffer)))

;;;###autoload
(function-put 'ladybird-browse-url 'browse-url-browser-kind 'internal)


;;; Find

(defun ladybird--send-find (query)
  "Search the current buffer's page for QUERY; an empty QUERY ends the search.
The search ignores case unless QUERY has an upper case letter."
  (setq ladybird--find-string (and (not (string-empty-p query)) query)
        ladybird--find-ended nil
        ladybird--find-result nil)
  (ladybird--send-view "find" `(query . ,query)
                     `(case_sensitive
                       . ,(ladybird--bool
                           (let ((case-fold-search nil))
                             (string-match-p "[[:upper:]]" query))))))

(defun ladybird--find-end ()
  "End the search in the page so that a step can take it up again."
  (setq ladybird--find-ended (or ladybird--find-string ladybird--find-ended)
        ladybird--find-string nil)
  (ladybird--send-view "find" '(query . "")
                     `(case_sensitive . ,(ladybird--bool nil))))

(defun ladybird--find-step (direction)
  "Move to the next match in DIRECTION, \"next\" or \"previous\".
A search that `ladybird--find-end' ended is taken up for this step only."
  (ladybird--check-input)
  (unless (or ladybird--find-string ladybird--find-ended)
    (user-error "No search in this page"))
  (ladybird--send-view "find_step" `(direction . ,direction))
  (unless ladybird--find-string
    (ladybird--find-end)))

(defun ladybird-find-next ()
  "Move to the next match of the last search in the page."
  (interactive nil ladybird-mode)
  (ladybird--find-step "next"))

(defun ladybird-find-previous ()
  "Move to the previous match of the last search in the page."
  (interactive nil ladybird-mode)
  (ladybird--find-step "previous"))

(defun ladybird--find-show (text)
  "Show TEXT, the match count, after the minibuffer's contents."
  (when-let* ((window (active-minibuffer-window)))
    (with-current-buffer (window-buffer window)
      (unless (overlayp ladybird--find-overlay)
        (setq ladybird--find-overlay (make-overlay (point-max) (point-max) nil t t)))
      (move-overlay ladybird--find-overlay (point-max) (point-max) (current-buffer))
      (overlay-put ladybird--find-overlay 'after-string
                   (and text (propertize text 'face 'minibuffer-prompt
                                         'cursor t))))))

(defun ladybird--find-update ()
  "Search the page for what the minibuffer holds, if that changed."
  (when (timerp ladybird--find-timer)
    (cancel-timer ladybird--find-timer))
  (setq ladybird--find-timer nil)
  (when-let* ((window (active-minibuffer-window))
              ((buffer-live-p ladybird--find-buffer)))
    (let ((query (with-current-buffer (window-buffer window)
                   (minibuffer-contents-no-properties))))
      (with-current-buffer ladybird--find-buffer
        (unless (equal query (or ladybird--find-string ""))
          (ladybird--find-show nil)
          (ladybird--send-find query))))))

(defun ladybird--find-changed (&rest _)
  "Search for the minibuffer's contents once typing pauses."
  (when (timerp ladybird--find-timer)
    (cancel-timer ladybird--find-timer))
  (setq ladybird--find-timer (run-at-time 0.1 nil #'ladybird--find-update)))

(defun ladybird--find-step-in-minibuffer (direction)
  "Move to the next match in DIRECTION while the search string is read.
With nothing typed yet the last string of `ladybird-find-history' is
taken up again."
  (when (and (string-empty-p (minibuffer-contents)) (car ladybird-find-history))
    (insert (car ladybird-find-history)))
  (let ((sent (with-current-buffer ladybird--find-buffer
                (or ladybird--find-string ladybird--find-ended))))
    (ladybird--find-update)
    (when (equal sent (minibuffer-contents-no-properties))
      (with-current-buffer ladybird--find-buffer
        (ladybird--find-step direction)))))

(defun ladybird-find-minibuffer-next ()
  "Move to the next match of the search string being typed."
  (interactive)
  (ladybird--find-step-in-minibuffer "next"))

(defun ladybird-find-minibuffer-previous ()
  "Move to the previous match of the search string being typed."
  (interactive)
  (ladybird--find-step-in-minibuffer "previous"))

(defvar ladybird--find-minibuffer-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map minibuffer-local-map)
    (define-key map (kbd "C-s") #'ladybird-find-minibuffer-next)
    (define-key map (kbd "C-r") #'ladybird-find-minibuffer-previous)
    map)
  "Keymap of the minibuffer while `ladybird-find' reads the search string.")

(defun ladybird-find ()
  "Search the page for a string read in the minibuffer.
The page shows the matches while the string is typed.
\\<ladybird--find-minibuffer-map>\\[ladybird-find-minibuffer-next] and \
\\[ladybird-find-minibuffer-previous] move to the next and the previous match, \
\\[exit-minibuffer] ends
the search with the match left selected, and \\[abort-minibuffers] cancels it.
After \\[exit-minibuffer], \\<ladybird-mode-map>\\[ladybird-find-next] and \
\\[ladybird-find-previous] go on from that match."
  (interactive nil ladybird-mode)
  (ladybird--check-use)
  (let ((buffer (current-buffer))
        (found nil))
    (setq ladybird--find-buffer buffer)
    (unwind-protect
        (let ((query (minibuffer-with-setup-hook
                         (lambda ()
                           (add-hook 'after-change-functions
                                     #'ladybird--find-changed nil t))
                       (ladybird--with-history-unless ladybird--private
                         (read-from-minibuffer "Find in page: " nil
                                               ladybird--find-minibuffer-map nil
                                               'ladybird-find-history)))))
          (setq found t)
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (unless (equal query (or ladybird--find-string ""))
                (ladybird--send-find query))
              (when ladybird--find-string
                (ladybird--find-end)))))
      (when (timerp ladybird--find-timer)
        (cancel-timer ladybird--find-timer))
      (when (overlayp ladybird--find-overlay)
        (delete-overlay ladybird--find-overlay))
      (setq ladybird--find-timer nil
            ladybird--find-overlay nil
            ladybird--find-buffer nil)
      (when (and (not found) (buffer-live-p buffer))
        (with-current-buffer buffer
          (ladybird--send-find ""))))))

(defun ladybird-find-backward ()
  "Search the page for a string read in the minibuffer.
This is `ladybird-find'; \\<ladybird--find-minibuffer-map>\
\\[ladybird-find-minibuffer-previous] in the minibuffer moves backward."
  (interactive nil ladybird-mode)
  (ladybird-find))

(ladybird--defhandler "find_result" (conn msg)
  "Show the match count of a search in a page on CONN.
The index of the current match counts from 1 and is 0 without a match;
the total is nil when the server does not know it.  A result for
another string than the one searched for is dropped."
  (ladybird--with-view conn msg
    (let ((query (alist-get 'query msg))
          (index (or (alist-get 'index msg) 0))
          (total (alist-get 'total msg))
          (string (or ladybird--find-string ladybird--find-ended)))
      (when (and string
                 (or (equal query string)
                     ;; A result after the end of a search has an empty query.
                     ;; So has the one for a new document, without a total.
                     (and (not ladybird--find-string) (equal query "") total)))
        (let ((text (cond ((= index 0) "no match")
                          (total (format "%d/%d" index total))
                          (t (format "%d/?" index)))))
          (setq ladybird--find-result (cons index total))
          (if (and (eq ladybird--find-buffer buffer) (active-minibuffer-window))
              (ladybird--find-show (format " [%s]" text))
            (when (ladybird--echo-free-p)
              (message "Find %s: %s" string text))))))))


;;; Hints

(defvar ladybird-hint-map
  (let ((map (make-keymap)))
    (set-char-table-range (nth 1 map) (cons ?\s (max-char))
                          #'ladybird-hint-add-char)
    (define-key map (kbd "DEL") #'ladybird-hint-delete-char)
    (define-key map [backspace] #'ladybird-hint-delete-char)
    ;; The page map binds the keypad digits, which Emacs would otherwise
    ;; translate to digits.
    (dotimes (digit 10)
      (define-key map (vector (intern (format "kp-%d" digit)))
                  #'ladybird-hint-add-char))
    (define-key map (kbd "C-g") #'ladybird-hint-quit)
    (define-key map [escape] #'ladybird-hint-quit)
    map)
  "Keymap in force while `ladybird-follow-hint' reads a label.
Characters add to the label.  A key this map does not bind ends the
hints and then does what it does otherwise.")

(defvar ladybird--hint-map-alist (list (cons 'ladybird--hint ladybird-hint-map))
  "Entry of `emulation-mode-map-alists' for `ladybird-hint-map'.
The map is in force exactly while `ladybird--hint' is non-nil, in
every buffer and above the minor and major modes' maps.")

(defun ladybird--hint-alphabet-p (alphabet)
  "Return non-nil if ALPHABET is a string the server makes labels of."
  (let ((case-fold-search nil))
    (and (stringp alphabet)
         (<= 2 (length alphabet) 36)
         (string-match-p "\\`[a-z0-9]*\\'" alphabet)
         (= (length (delete-dups (string-to-list alphabet))) (length alphabet)))))

(defun ladybird--hint-of-p (conn msg)
  "Return non-nil if MSG on CONN names the hint session in progress."
  (and ladybird--hint
       (eq (ladybird--hint-conn ladybird--hint) conn)
       (equal (alist-get 'view msg) (ladybird--hint-view ladybird--hint))
       (equal (alist-get 'id msg) (ladybird--hint-id ladybird--hint))))

(defun ladybird--hint-note-ended (conn view id)
  "Let CONN ignore the errors about the hint session ID of VIEW.
It knows the 16 sessions noted last."
  (setf (ladybird--conn-hints-ended conn)
        (take 16 (cons (cons view id) (ladybird--conn-hints-ended conn)))))

(defun ladybird--hint-ended-p (conn msg)
  "Return non-nil if MSG on CONN names a hint session that is over."
  (and (alist-get 'id msg)
       (member (cons (alist-get 'view msg) (alist-get 'id msg))
               (ladybird--conn-hints-ended conn))))

(defun ladybird--hint-send (hint type &rest fields)
  "Send a message of TYPE with the alist FIELDS about the session HINT.
Nothing is sent on a connection that is not ready.  Return non-nil if
it was sent."
  (let ((conn (ladybird--hint-conn hint)))
    (and (ladybird--ready-p conn)
         (ladybird--send conn `((type . ,type) (view . ,(ladybird--hint-view hint))
                                (id . ,(ladybird--hint-id hint)) ,@fields)))))

(defun ladybird--hint-stop (&optional tell)
  "End the hint session in progress, if there is one.
`ladybird-hint-map' goes out of force with it.  The connection keeps
the session's view and id among the 16 that ended last.  With TELL the
server gets a `hints_end' that activates nothing."
  (when-let* ((hint ladybird--hint))
    (setq ladybird--hint nil)
    (remove-hook 'pre-command-hook #'ladybird--hint-pre-command)
    (remove-hook 'minibuffer-setup-hook #'ladybird--hint-minibuffer)
    (ladybird--hint-note-ended (ladybird--hint-conn hint) (ladybird--hint-view hint)
                               (ladybird--hint-id hint))
    (when tell
      (ladybird--hint-send hint "hints_end" '(activate . :null)))
    (when (and ladybird--hint-shown (equal (current-message) ladybird--hint-shown))
      (message nil))
    (setq ladybird--hint-shown nil)))

(defun ladybird--hint-keep-p ()
  "Return non-nil if the command about to run continues the hints.
The commands of `ladybird-hint-map' and mouse movement do."
  (or (mouse-movement-p last-command-event)
      (let ((command (lookup-key ladybird-hint-map (this-command-keys-vector))))
        (and command (eq command this-command)))))

(defun ladybird--hint-pre-command ()
  "End the hints before a command that does not continue them."
  (when (and ladybird--hint (not (ladybird--hint-keep-p)))
    (with-demoted-errors "ladybird: ending the hints: %S"
      (ladybird--hint-stop t))))

(defun ladybird--hint-minibuffer ()
  "End the hints as the minibuffer opens."
  (ladybird--hint-stop t))

(defun ladybird--hint-here-p ()
  "Return non-nil if a session's selected window shows its page.
In another buffer the hints end and the keys of the current command
are read again, with `ladybird-hint-map' out of force.  Without a
session the keys are dropped."
  (cond
   ((null ladybird--hint) nil)
   ((eq (window-buffer (selected-window)) (ladybird--hint-buffer ladybird--hint)) t)
   (t (ladybird--hint-stop t)
      (setq unread-command-events (append (this-command-keys-vector)
                                          unread-command-events))
      nil)))

(defun ladybird--hint-remaining (hint &optional prefix)
  "Return the items of HINT whose label starts with PREFIX.
PREFIX defaults to what has been typed."
  (let ((prefix (or prefix (ladybird--hint-prefix hint))))
    (seq-filter (lambda (item) (string-prefix-p prefix (alist-get 'label item)))
                (ladybird--hint-items hint))))

(defun ladybird--hint-describe (item)
  "Return the text of the hint ITEM, or its URL if it has no text."
  (let ((text (string-trim (or (alist-get 'text item) ""))))
    (if (string-empty-p text)
        (or (alist-get 'url item) (alist-get 'kind item) "")
      text)))

(defun ladybird--hint-prompt ()
  "Show what has been typed of a label and how many items remain."
  (when-let* ((hint ladybird--hint))
    (let* ((remaining (ladybird--hint-remaining hint))
           (text (ladybird--echo-line
                  (concat
                   (if (ladybird--hint-new-buffer hint) "Hint (new buffer): " "Hint: ")
                   (ladybird--hint-prefix hint)
                   (cond ((ladybird--hint-waiting hint) "  [waiting for the labels]")
                         (t (format "  [%d left%s]" (length remaining)
                                    (if (ladybird--hint-truncated hint)
                                        ", more not labelled"
                                      ""))))
                   (and (not (ladybird--hint-waiting hint))
                        (= (length remaining) 1)
                        (concat " " (ladybird--hint-describe (car remaining)))))))
           (message-log-max nil))
      (setq ladybird--hint-shown text)
      (message "%s" text))))

(defun ladybird--hint-items-p (items alphabet)
  "Return non-nil if ITEMS is a usable `items' field of a `hints_list'.
It is an array of objects, each with an integer `index', a `label' of
the characters of ALPHABET, and a `kind', `text' and `url' that are
strings or null."
  (and (vectorp items)
       (seq-every-p
        (lambda (item)
          (and (consp item) (proper-list-p item) (seq-every-p #'consp item)
               (integerp (alist-get 'index item))
               (let ((label (alist-get 'label item)))
                 (and (stringp label) (not (string-empty-p label))
                      (seq-every-p (lambda (char) (seq-contains-p alphabet char))
                                   label)))
               (seq-every-p (lambda (key)
                              (let ((value (alist-get key item)))
                                (or (null value) (stringp value))))
                            '(kind text url))))
        items)))

(defun ladybird--link-url-p (url page-url)
  "Return non-nil if URL, a link of the page at PAGE-URL, may be loaded.
The page names URL: http and https are loaded, file only from a page
that is a file itself."
  (let ((case-fold-search t))
    (and (stringp url)
         (or (string-match-p "\\`https?:" url)
             (and (string-match-p "\\`file:" url)
                  (stringp page-url)
                  (string-match-p "\\`file:" page-url))))))

(defun ladybird--follow-link (url &optional new-buffer)
  "Load URL, a link of the current page, in the page.
With NEW-BUFFER it opens in a new page buffer, private when the current
page is.  A URL that `ladybird--link-url-p' does not accept is refused
with a message."
  (cond
   ((not (ladybird--link-url-p url (ladybird--url)))
    (message "ladybird: not opening %s" (ladybird--echo-line (format "%s" url))))
   (new-buffer (ladybird--open url ladybird--host ladybird--private))
   (t (ladybird--send-view "load" `(url . ,url)))))

(defun ladybird--hint-choose (hint item)
  "End the session HINT by activating ITEM.
With HINT's prefix argument a link opens in a new buffer instead, as
`ladybird--follow-link' allows; without it a link to a file here, as
`ladybird--file-link' finds it, shows the file in another window.  A
text field gets the focus and `ladybird-command-mode' is turned off
until `ladybird-follow-field-focus' turns it on again, or
`ladybird--hint-refused' when the server does not activate the field."
  (let* ((url (alist-get 'url item))
         (kind (alist-get 'kind item))
         (open (and (ladybird--hint-new-buffer hint) (equal kind "link")
                    url (not (string-empty-p url))))
         (buffer (ladybird--hint-buffer hint))
         (file (and (not open) (equal kind "link") (buffer-live-p buffer)
                    (with-current-buffer buffer (ladybird--file-link url)))))
    (ladybird--hint-stop)
    (unless (or open file)
      ;; An error then says why nothing was activated.
      (pop (ladybird--conn-hints-ended (ladybird--hint-conn hint))))
    (ladybird--hint-send hint "hints_end"
                         `(activate . ,(if (or open file)
                                           :null
                                         (alist-get 'index item))))
    (cond
     (file (ladybird--open-file-link file))
     ((buffer-live-p buffer)
      (with-current-buffer buffer
        (cond (open (ladybird--follow-link url t))
              ((equal kind "input")
               (let ((undo (and ladybird-command-mode
                                (cons (ladybird--hint-id hint)
                                      ladybird--field-page-mode))))
                 (ladybird--enter-field t)
                 (setq ladybird--field-hint undo)))))))))

(defun ladybird--hint-refused (conn msg)
  "Undo what choosing a text field did if MSG on CONN names its hint session.
The server did not activate the field: `ladybird-command-mode' is
turned on again if it was on before."
  (ladybird--with-view conn msg
    (let ((undo ladybird--field-hint))
      (when (and undo (equal (alist-get 'id msg) (car undo)))
        (ladybird-command-mode 1)
        (setq ladybird--field-page-mode (cdr undo))))))

(defun ladybird--hint-add (char)
  "Add CHAR to the label typed in the hint session in progress.
Before the labels arrive it is kept; then a character that continues
no label is refused, and one that completes a label activates its
item."
  (let* ((hint ladybird--hint)
         (prefix (concat (ladybird--hint-prefix hint) (string char))))
    (if (ladybird--hint-waiting hint)
        (setf (ladybird--hint-prefix hint) prefix)
      (let* ((remaining (ladybird--hint-remaining hint prefix))
             (chosen (seq-find (lambda (item)
                                 (equal (alist-get 'label item) prefix))
                               remaining)))
        (cond
         ((null remaining) (ding))
         (chosen (ladybird--hint-choose hint chosen))
         (t (setf (ladybird--hint-prefix hint) prefix)
            (ladybird--hint-send hint "hints_narrow" `(prefix . ,prefix))))))
    (ladybird--hint-prompt)))

(defun ladybird--hint-take-up (hint)
  "Take up the characters typed in HINT before its labels arrived.
This runs from a timer: a completed label is activated outside the
process filter."
  (when (and (eq ladybird--hint hint) (ladybird--hint-waiting hint))
    (let ((typed (ladybird--hint-prefix hint)))
      (setf (ladybird--hint-waiting hint) nil
            (ladybird--hint-prefix hint) "")
      ;; A command it runs may refuse; from a timer that is a message.
      (condition-case err
          (seq-doseq (char typed)
            (when (eq ladybird--hint hint)
              (ladybird--hint-add char)))
        (user-error (message "%s" (error-message-string err))))
      (ladybird--hint-prompt))))

(defun ladybird-follow-hint (&optional new-buffer)
  "Activate a link, a button or a field of the page by typing its label.
The page labels what can be activated in its window with strings of
the characters of `ladybird-hint-alphabet'.  Each character typed
narrows the labels shown, and completing a label activates its
element: a link or button is clicked, a link to a file here shows the
file in another window, as a click does, a text field gets the focus and
`ladybird-command-mode' turns off until `ladybird-follow-field-focus'
turns it on again.
\\<ladybird-hint-map>\\[ladybird-hint-delete-char] deletes the last character
and \\[ladybird-hint-quit] ends the hints; a key that is not a character ends them
and does what it does otherwise.

With a prefix argument NEW-BUFFER a link opens in a new page buffer,
if it is an http or https URL, or a file URL of a page that is a file."
  (interactive "P" ladybird-mode)
  (ladybird--check-use)
  (when (ladybird--covered-p)
    (user-error "The next page asks for a password"))
  (unless (ladybird--hint-alphabet-p ladybird-hint-alphabet)
    (user-error "`ladybird-hint-alphabet' needs 2 to 36 different characters \
of a-z and 0-9"))
  (unless (ladybird--feature-p ladybird--conn "hints")
    (user-error "The server on %s does not offer hints"
                (ladybird--conn-name ladybird--conn)))
  (ladybird--hint-stop t)
  (let* ((conn ladybird--conn)
         (hint (ladybird--make-hint
                :conn conn :view ladybird--view :buffer (current-buffer)
                :id (cl-incf (ladybird--conn-next-request conn))
                :alphabet ladybird-hint-alphabet
                :new-buffer (and new-buffer t))))
    (when (ladybird--hint-send hint "hints" `(alphabet . ,ladybird-hint-alphabet))
      (add-to-list 'emulation-mode-map-alists 'ladybird--hint-map-alist)
      (setq ladybird--hint hint
            ladybird--last-buffer (current-buffer))
      (add-hook 'pre-command-hook #'ladybird--hint-pre-command)
      (add-hook 'minibuffer-setup-hook #'ladybird--hint-minibuffer)
      (ladybird--hint-prompt))))

(defun ladybird-follow-hint-new-buffer ()
  "Open a link of the page in a new buffer by typing its label.
This is `ladybird-follow-hint' with a prefix argument."
  (interactive nil ladybird-mode)
  (ladybird-follow-hint t))

(defun ladybird-hint-add-char ()
  "Add the character typed to the label of `ladybird-follow-hint'.
A character that continues no label is refused."
  (declare (completion ignore))
  (interactive)
  (when (ladybird--hint-here-p)
    (let ((event last-command-event))
      (ladybird--hint-add
       (if (symbolp event)
           (string-to-char (string-remove-prefix "kp-" (symbol-name event)))
         (downcase event))))))

(defun ladybird-hint-delete-char ()
  "Delete the last character typed of the label of `ladybird-follow-hint'."
  (declare (completion ignore))
  (interactive)
  (when (ladybird--hint-here-p)
    (let* ((hint ladybird--hint)
           (prefix (ladybird--hint-prefix hint)))
      (if (string-empty-p prefix)
          (ding)
        (setq prefix (substring prefix 0 -1))
        (setf (ladybird--hint-prefix hint) prefix)
        (unless (ladybird--hint-waiting hint)
          (ladybird--hint-send hint "hints_narrow" `(prefix . ,prefix))))
      (ladybird--hint-prompt))))

(defun ladybird-hint-quit ()
  "End `ladybird-follow-hint' without activating anything."
  (declare (completion ignore))
  (interactive)
  (ladybird--hint-stop t))

(ladybird--defhandler "hints_cancelled" (conn msg)
  "End the hint session the server on CONN ended; nothing is sent.
If the choice of an item ended the session here before, the item is not
activated, and the `error' that answers its `hints_end' is ignored."
  (let ((current (ladybird--hint-of-p conn msg)))
    (when (or current (not (ladybird--hint-ended-p conn msg)))
      (if current
          (ladybird--hint-stop)
        (ladybird--hint-note-ended conn (alist-get 'view msg) (alist-get 'id msg))
        (ladybird--hint-refused conn msg))
      (message "The page ended the hint session"))))

(ladybird--defhandler "hints_list" (conn msg)
  "Take the labels a page on CONN shows for the hint session in progress.
A list for another session is ignored; an empty one ends the session,
and one that is unusable ends it with a `hints_end'.  The characters
typed while the labels were awaited are taken up from a timer."
  (let ((hint ladybird--hint)
        (items (alist-get 'items msg)))
    (when (and (ladybird--hint-of-p conn msg) (ladybird--hint-waiting hint)
               (null (ladybird--hint-items hint)))
      (cond
       ((not (ladybird--hint-items-p items (ladybird--hint-alphabet hint)))
        (ladybird--hint-stop t)
        (message "ladybird: the page sent unusable hints"))
       ((seq-empty-p items)
        (ladybird--hint-stop)
        (message "No hints in view"))
       (t
        (setf (ladybird--hint-items hint) (append items nil)
              (ladybird--hint-truncated hint) (alist-get 'truncated msg))
        (if (string-empty-p (ladybird--hint-prefix hint))
            (progn (setf (ladybird--hint-waiting hint) nil)
                   (ladybird--hint-prompt))
          (run-at-time 0 nil #'ladybird--hint-take-up hint)))))))


;;; Page events

(ladybird--defhandler "cursor" (conn msg)
  "Show the pointer shape the page on CONN asks for."
  (ladybird--with-view conn msg
    (setq ladybird--cursor (ladybird-keys-pointer (alist-get 'cursor msg)))
    (let ((inhibit-read-only t))
      (with-silent-modifications
        (put-text-property 1 2 'pointer ladybird--cursor)))))

(defun ladybird--echo-free-p ()
  "Return non-nil when the echo area may be used for a hover message.
It is not while it shows a prompt."
  (not (or (active-minibuffer-window) cursor-in-echo-area ladybird--hint)))

(defun ladybird--echo-line (text)
  "Return TEXT cut to one line of the echo area.
A longer message would grow the echo area and with it resize the page."
  (truncate-string-to-width
   (ladybird--clean text)
   (max 1 (1- (window-width (minibuffer-window)))) nil nil t))

(defun ladybird--tooltip-frame-p ()
  "Return non-nil when tooltips are shown in frames of their own."
  (and (bound-and-true-p tooltip-mode) (display-graphic-p)))

(defun ladybird--show-hover ()
  "Show the page's tooltip or the URL of the link under the mouse.
The echo area shows the tooltip when it has no frame of its own, else
the URL.  Emacs empties the echo area for each input event, mouse
movements included, so every movement over the page shows it again."
  (when-let* ((text (or (and (not (ladybird--tooltip-frame-p)) ladybird--tooltip)
                        (and ladybird-show-link-hover ladybird--hover-url)))
              ((ladybird--echo-free-p)))
    (let ((message-log-max nil))
      (message "%s" (ladybird--echo-line text)))))

(defun ladybird--clear-hover (text)
  "Empty the echo area if it shows TEXT, which went away on the page."
  (when (and text (ladybird--echo-free-p)
             (equal (current-message) (ladybird--echo-line text)))
    (message nil)))

(ladybird--defhandler "link_hover" (conn msg)
  "Show the URL of the link under the mouse in a page on CONN.
In a page that is observed the mouse is the program's."
  (ladybird--with-view conn msg
    (let ((url (and (not (ladybird--observing-p)) (alist-get 'url msg))))
      (unless url
        (ladybird--clear-hover ladybird--hover-url))
      (setq ladybird--hover-url url)
      (ladybird--show-hover))))

(ladybird--defhandler "tooltip" (conn msg)
  "Show the tooltip of a page on CONN, unless the page is observed."
  (ladybird--with-view conn msg
    (let ((text (and (not (ladybird--observing-p)) (alist-get 'text msg))))
      (cond
       ((not (ladybird--tooltip-frame-p))
        (unless text
          (ladybird--clear-hover ladybird--tooltip)))
       (text (tooltip-show text))
       (t (tooltip-hide)))
      (setq ladybird--tooltip text)
      (ladybird--show-hover))))

(ladybird--defhandler "favicon" (conn msg)
  "Take the icon of a page on CONN."
  (let ((icon (ignore-errors
                (create-image (base64-decode-string (alist-get 'png msg)) 'png t
                              :height (frame-char-height) :ascent 'center
                              :scale 1)))
        (kept (assq (alist-get 'view msg) (ladybird--conn-kept conn))))
    (if kept
        (setf (alist-get 'icon (cdr kept)) icon)
      (ladybird--with-view conn msg
        (setq ladybird--favicon icon)))
    (ladybird--pages-changed kept)))

(ladybird--defhandler "console" (conn msg)
  "Append console output of a page on CONN to the console buffer.
Run `ladybird-console-functions'.  The console buffer gets the output
while `ladybird-toggle-console' has it on."
  (ladybird--with-view conn msg
    (ladybird--run-functions 'ladybird-console-functions
                             (alist-get 'level msg) (alist-get 'text msg)))
  (let ((buffer (ladybird--view-buffer conn msg)))
    (when (or (not buffer) (buffer-local-value 'ladybird--console buffer))
      (let ((name (if buffer
                      (buffer-name buffer)
                    (format "view %s" (alist-get 'view msg)))))
        (with-current-buffer (get-buffer-create ladybird-console-buffer)
          (unless (derived-mode-p 'special-mode)
            (special-mode))
          (let ((inhibit-read-only t)
                (end (= (point) (point-max))))
            (save-excursion
              (goto-char (point-max))
              (insert (format "%s [%s] %s\n" name (alist-get 'level msg)
                              (alist-get 'text msg)))
              (when (> (forward-line (- ladybird-console-max-lines)) -1)
                (delete-region (point-min) (point))))
            (when end
              (goto-char (point-max)))))))))

(ladybird--defhandler "clipboard" (_conn msg)
  "Put text a page copied on the kill ring."
  (when-let* ((text (alist-get 'text msg))
              ((not (string-empty-p text))))
    (kill-new text)
    (message "Copied from the page")))

(ladybird--defhandler "selection" (_conn msg)
  "Put a page's selection nobody waits for on the kill ring."
  (when-let* ((text (alist-get 'text msg))
              ((not (string-empty-p text))))
    (kill-new text)))

(ladybird--defhandler "screenshot_saved" (conn msg)
  "Report where the server on CONN saved a screenshot."
  (message "ladybird: screenshot saved on %s as %s" (ladybird--conn-name conn)
           (alist-get 'path msg)))

(ladybird--defhandler "error" (conn msg)
  "Report a command the server on CONN could not carry out.
An error with the id of the hint session in progress ends the session;
one with the id of a session that is over is ignored, unless an item
was chosen in it.
An error that names neither a request nor a view, while a buffer waits
for a view, is the answer to the oldest `create_view' of a server
without the feature \"eval\", which does not name the request."
  (cond
   ((ladybird--hint-of-p conn msg)
    (ladybird--hint-stop)
    (message "ladybird: %s: %s" (ladybird--conn-name conn)
             (alist-get 'message msg)))
   ((ladybird--hint-ended-p conn msg))
   ((and (ladybird--conn-creating conn) (null (alist-get 'view msg))
         (not (ladybird--feature-p conn "eval")))
    (ladybird--create-failed conn (ladybird--pop-creating conn)
                             (alist-get 'message msg)))
   (t (ladybird--hint-refused conn msg)
      (message "ladybird: %s: %s" (ladybird--conn-name conn)
               (alist-get 'message msg)))))

(ladybird--defhandler "popup_blocked" (conn msg)
  "Remember the window a page on CONN tried to open.
A window without a URL is reported and not remembered.  The message
says what `ladybird-open-blocked-popup' does: open the URL as a new
page, load it in the page of a server that holds one, or nothing on a
server that has all the pages it can hold."
  (ladybird--with-view conn msg
    (let ((url (alist-get 'url msg))
          (max (ladybird--max-views conn)))
      (when (stringp url)
        (setq ladybird--blocked-popup url))
      (message "Popup blocked: %s%s"
               (if (stringp url) (ladybird--clean url) "a window without a URL")
               (cond ((not (stringp url)) "")
                     ((and (> max 1) (>= (ladybird--view-count conn) max))
                      (format "  (%s holds no more pages)" (ladybird--conn-name conn)))
                     (t (substitute-command-keys
                         (if (= max 1)
                             "  (\\[ladybird-open-blocked-popup] loads it here)"
                           "  (\\[ladybird-open-blocked-popup] opens it)"))))))))

(defun ladybird-open-blocked-popup ()
  "Open the window the page last tried to open in a new page buffer.
The new page is private when the current one is."
  (interactive nil ladybird-mode)
  (unless ladybird--blocked-popup
    (user-error "The page tried to open no window"))
  (ladybird--open ladybird--blocked-popup ladybird--host ladybird--private))


;;; Dialogs and pickers

(defun ladybird--prompt-key (conn msg)
  "Return the key of the prompt for the request MSG on CONN."
  (list conn (alist-get 'view msg) (alist-get 'id msg)))

(defun ladybird--prompt-later (conn msg function on-quit)
  "Call FUNCTION, which prompts for the request MSG on CONN, from a timer.
ON-QUIT declines the request, see `ladybird--later'.  What FUNCTION
reads for a private page enters no history."
  (let* ((buffer (ladybird--view-buffer conn msg))
         (private (if buffer
                      (buffer-local-value 'ladybird--private buffer)
                    (alist-get 'private (cdr (assq (alist-get 'view msg)
                                                   (ladybird--conn-kept conn)))))))
    (ladybird--later (lambda ()
                       (let ((history-add-new-input
                              (and (not private)
                                   (default-toplevel-value 'history-add-new-input))))
                         (funcall function)))
                     on-quit (ladybird--prompt-key conn msg))))

(defun ladybird--answer (conn msg type &rest fields)
  "Answer the request MSG on CONN with a message of TYPE and FIELDS.
Nothing is sent for a dropped prompt, see `ladybird--drop-prompts'."
  (when (ladybird--note-answer (ladybird--prompt-key conn msg))
    (ladybird--send conn `((type . ,type)
                         (view . ,(alist-get 'view msg))
                         (id . ,(alist-get 'id msg))
                         ,@fields))))

(defun ladybird--page-name (conn msg)
  "Return a name for the page of the request MSG on CONN."
  (let ((origin (ladybird--clean (alist-get 'origin msg))))
    (cond ((not (string-empty-p origin)) origin)
          ((ladybird--view-buffer conn msg)
           (buffer-name (ladybird--view-buffer conn msg)))
          (t "The page"))))

(ladybird--defhandler "dialog" (conn msg)
  "Show the alert, confirmation or prompt of a page on CONN."
  (let* ((kind (alist-get 'kind msg))
         (text (ladybird--clean (alist-get 'message msg)))
         (page (ladybird--page-name conn msg))
         (close (lambda (accepted &optional input)
                  (apply #'ladybird--answer conn msg "dialog_closed"
                         `(accepted . ,(ladybird--bool accepted))
                         (and input `((text . ,input)))))))
    (if (and (equal kind "alert") (eq ladybird-alert-style 'echo))
        ;; Answered without a prompt: `ladybird--answer' would hold the
        ;; answer back for a dropped prompt of the same request.
        (progn (message "%s: %s" page text)
               (ladybird--send conn `((type . "dialog_closed")
                                      (view . ,(alist-get 'view msg))
                                      (id . ,(alist-get 'id msg))
                                      (accepted . t))))
      (ladybird--prompt-later
       conn msg
       (lambda ()
         (pcase kind
           ("alert"
            (ladybird--prompt-reads-keys)
            (read-key (format "%s: %s  (press a key) " page text))
            (message nil)
            (funcall close t))
           ("confirm"
            (funcall close (y-or-n-p (format "%s: %s — OK? " page text))))
           ("beforeunload"
            (funcall close (y-or-n-p (format "%s: leave this page? " page))))
           ("prompt"
            (funcall close t (read-string (format "%s: %s: " page text)
                                          (alist-get 'default msg))))
           (_ (funcall close nil))))
       (lambda () (funcall close nil))))))

(defun ladybird--select-candidates (items)
  "Return an alist of labels and ids of the choosable select ITEMS.
An item's group prefixes its label; equal labels are numbered."
  (let (candidates)
    (seq-doseq (item items)
      (unless (or (alist-get 'separator item) (alist-get 'disabled item))
        (let* ((group (alist-get 'group item))
               (label (ladybird--clean
                       (concat (and group (not (string-empty-p group))
                                    (concat group " / "))
                               (or (alist-get 'label item) ""))))
               (name label)
               (n 1))
          (while (assoc name candidates)
            (setq name (format "%s (%d)" label (cl-incf n))))
          (push (list name (alist-get 'id item) (alist-get 'selected item))
                candidates))))
    (nreverse candidates)))

(ladybird--defhandler "select" (conn msg)
  "Read the choice for a select element of a page on CONN."
  (let ((close (lambda (item)
                 (ladybird--answer conn msg "select_closed"
                                 `(item . ,(or item :null))))))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (let* ((candidates (ladybird--select-candidates (alist-get 'items msg)))
              (default (car (seq-find (lambda (c) (nth 2 c)) candidates)))
              (completion-ignore-case t)
              (choice (completing-read
                       (format-prompt "Select" default)
                       (lambda (string predicate action)
                         (if (eq action 'metadata)
                             '(metadata (display-sort-function . identity)
                                        (cycle-sort-function . identity))
                           (complete-with-action action candidates string
                                                 predicate)))
                       nil t nil nil default)))
         (funcall close (cadr (assoc choice candidates)))))
     (lambda () (funcall close nil)))))

(defun ladybird--local-server-p (conn)
  "Return non-nil if CONN's server sees this machine's files.
A server started here does.  A Unix socket can be one forwarded from
another machine: its server is local if the endpoint does not rule out
shared memory, no segment of a server there has failed to map and the
server names this machine as its host."
  (let* ((endpoint (or (ladybird--conn-endpoint conn) (ladybird--conn-dialed conn)))
         (host (alist-get 'hostname
                          (alist-get 'host (ladybird--conn-server-info conn)))))
    (pcase (plist-get endpoint :kind)
      ('local t)
      ('unix (and (ladybird--shm-p endpoint)
                  (not (ladybird--conn-shm-failed conn))
                  (stringp host)
                  (string= (downcase host) (downcase (system-name))))))))

(defun ladybird--local-directory (directory)
  "Return DIRECTORY if it is an absolute name of a local directory, else nil.
DIRECTORY is a hint of the server."
  (and (stringp directory)
       (file-name-absolute-p directory)
       (not (file-remote-p directory))
       directory))

(ladybird--defhandler "file_picker" (conn msg)
  "Read the files for a file input of a page on CONN.
The paths name files on the server's machine."
  (let ((close (lambda (paths)
                 (ladybird--answer conn msg "file_picker_closed"
                                 `(paths . ,(vconcat paths)))))
        (multiple (alist-get 'multiple msg))
        (directory (alist-get 'directory msg)))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (funcall
        close
        (if (ladybird--local-server-p conn)
            (let (paths)
              (while (progn
                       (push (expand-file-name
                              (read-file-name
                               (if multiple
                                   (format "File %d for the page: "
                                           (1+ (length paths)))
                                 "File for the page: ")
                               (ladybird--local-directory directory) nil t))
                             paths)
                       (and multiple (y-or-n-p "Add another file? "))))
              (nreverse paths))
          (let ((path (read-string
                       (format "Path on %s, the server's machine: "
                               (ladybird--conn-name conn))
                       directory)))
            (and (not (string-empty-p path)) (list path))))))
     (lambda () (funcall close nil)))))

(defun ladybird--color-hex (color)
  "Return the colour named COLOR as \"#rrggbb\", or nil."
  (when-let* ((values (or (color-values-from-color-spec color)
                          (ignore-errors (color-values color)))))
    (apply #'format "#%02x%02x%02x" (mapcar (lambda (v) (ash v -8)) values))))

(ladybird--defhandler "color_picker" (conn msg)
  "Read the colour for a colour input of a page on CONN."
  (let ((close (lambda (color)
                 (ladybird--answer conn msg "color_picker_closed"
                                 `(color . ,(or color :null))))))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (funcall close (ladybird--color-hex
                       (read-color (format-prompt "Color"
                                                  (alist-get 'current msg))))))
     (lambda () (funcall close nil)))))

(ladybird--defhandler "date_picker" (conn msg)
  "Read the value for a date or time input of a page on CONN."
  (let ((close (lambda (value)
                 (ladybird--answer conn msg "date_picker_closed"
                                 `(value . ,(or value :null))))))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (require 'ladybird-date)
       (funcall close (ladybird-date-read (alist-get 'input_type msg)
                                          (alist-get 'value msg)
                                          (alist-get 'min msg)
                                          (alist-get 'max msg))))
     (lambda () (funcall close nil)))))

(defun ladybird--read-answer (prompt choices)
  "Read one of the strings CHOICES in the minibuffer and return it.
PROMPT asks the question.  Return nil if the input is empty.  Keys
typed before the prompt opened are discarded, and a choice has to be
typed or completed in full: \\`RET' on a part of one, or on anything
else, asks again with the input gone.  What PROMPT asks is the server's
question, and keys meant for the page do not answer it."
  (let ((answer nil)
        (asked nil))
    (while (progn
             (discard-input)
             (setq answer (completing-read
                           (format "%s%s (%s) "
                                   (if asked "Type a choice in full: " "")
                                   prompt (string-join choices ", "))
                           choices nil nil)
                   asked t)
             (not (or (string-empty-p answer) (member answer choices)))))
    (car (member answer choices))))

(ladybird--defhandler "permission" (conn msg)
  "Ask whether a page on CONN may use a device or feature."
  (let ((close (lambda (outcome)
                 (ladybird--answer conn msg "permission_closed"
                                 `(outcome . ,outcome)))))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (funcall
        close
        (pcase (ladybird--read-answer
                (format "Allow %s for %s?" (alist-get 'name msg)
                        (ladybird--page-name conn msg))
                '("allow once" "allow always" "deny"))
          ("allow once" "allow_once")
          ("allow always" "allow_always")
          ("deny" "deny")
          (_ "dismiss"))))
     (lambda () (funcall close "dismiss")))))

(ladybird--defhandler "permission_cancelled" (conn msg)
  "Close the prompt for a permission a page on CONN no longer wants."
  (ladybird--cancel-prompt-later (ladybird--prompt-key conn msg)))

(ladybird--defhandler "request_cancelled" (conn msg)
  "Close the prompt for a request the server on CONN withdrew.
No answer is sent; a request without a prompt is ignored."
  (ladybird--cancel-prompt-later (ladybird--prompt-key conn msg)))

(defun ladybird--open-here-p (url)
  "Return non-nil if URL may be handed to this machine's browser.
A page names the URL; only web and mail addresses are passed on."
  (let ((case-fold-search t))
    (and (stringp url)
         (string-match-p "\\`\\(?:https?\\|mailto\\):" url))))

(ladybird--defhandler "external_url" (conn msg)
  "Ask what to do with a URL a page on CONN hands to another program."
  (let ((close (lambda (open)
                 (ladybird--answer conn msg "external_url_closed"
                                 `(open . ,(ladybird--bool open)))))
        (url (alist-get 'url msg)))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (pcase (ladybird--read-answer
               (format "Open %s with %s?"
                       (ladybird--echo-line (or url ""))
                       (or (alist-get 'application msg) "its program"))
               `("open on server"
                 ,@(and (ladybird--open-here-p url) '("open here"))
                 "deny"))
         ("open on server" (funcall close t))
         ("open here"
          (funcall close nil)
          (if (ladybird--open-here-p url)
              (funcall (or (bound-and-true-p
                            browse-url-secondary-browser-function)
                           #'browse-url)
                       url)
            (message "ladybird: not opening %s here" url)))
         (_ (funcall close nil))))
     (lambda () (funcall close nil)))))

(defun ladybird--stored-login (origin &optional username)
  "Return what `auth-source-search' has for ORIGIN, or nil.
With USERNAME it is the login of that user."
  (car (ladybird--stored-logins origin username 1)))

(defun ladybird--stored-logins (origin username max)
  "Return up to MAX logins that `auth-source-search' has for ORIGIN.
With USERNAME they are those of that user."
  (let* ((url (url-generic-parse-url origin))
         (port (url-port url)))
    (with-demoted-errors "ladybird: no stored passwords: %S"
      (require 'auth-source)
      (auth-source-search
       :host (string-trim (url-host url) "\\[" "\\]")
       :port (cons (number-to-string port)
                   (unless (url-port-if-non-default url)
                     (list (url-type url))))
       :user username :require '(:secret) :max max))))

(ladybird--defhandler "authentication" (conn msg)
  "Ask for the user name and the password that a web server on CONN wants.
The stored password of the user is sent without a question, unless it
was the last answer: the web server then did not take it."
  (let ((close (lambda (&rest fields)
                 (apply #'ladybird--answer conn msg "authentication_closed" fields)))
        (view (alist-get 'view msg))
        (origin (ladybird--clean (alist-get 'origin msg))))
    (ladybird--prompt-later
     conn msg
     (lambda ()
       (let* ((site (concat origin
                            (unless (eq (alist-get 'secure msg) t)
                              ", which is not encrypted")
                            (when (eq (alist-get 'cross_site msg) t)
                              ", for a part of a page of another site")))
              (stored (ladybird--stored-login origin))
              (default (plist-get stored :user))
              (username (read-string
                         (format-prompt "User name for %s" default site)
                         nil t default))
              (login (cons origin username)))
         (unless (equal username default)
           (setq stored (ladybird--stored-login origin username)))
         (when (equal login (alist-get view (ladybird--conn-stored-logins conn)))
           (setq stored nil))
         (let ((password (if stored
                             (auth-info-password stored)
                           (read-passwd (format "Password of %s for %s: "
                                                username site)))))
           (setf (alist-get view (ladybird--conn-stored-logins conn) nil t)
                 (and stored login))
           (funcall close `(username . ,username) `(password . ,password)))))
     close)))

(defun ladybird--context-menu-items (msg)
  "Return the context menu for MSG as a list of (LABEL . FUNCTION).
The functions run in the page's buffer."
  (let ((link (alist-get 'link_url msg))
        (image (alist-get 'image_url msg))
        (media (alist-get 'media_url msg))
        (selection (alist-get 'selection msg))
        (load (lambda (url) (lambda () (ladybird--send-view "load" `(url . ,url)))))
        (copy (lambda (text) (lambda () (kill-new text) (message "Copied %s" text))))
        (edit (lambda (op) (lambda () (ladybird--send-view "edit" `(op . ,op))))))
    (append
     (when link
       `(("Open Link" . ,(lambda () (ladybird--follow-link link)))
         ("Open Link in New Buffer" . ,(lambda () (ladybird--follow-link link t)))
         ("Copy Link" . ,(funcall copy link))))
     (when image
       `(("Open Image" . ,(funcall load image))
         ("Copy Image URL" . ,(funcall copy image))))
     (when media
       `(("Copy Media URL" . ,(funcall copy media))))
     (when (and selection (not (string-empty-p selection)))
       `(("Copy" . ,(funcall copy selection))
         ("Search Selection" . ,(funcall load selection))))
     (when (alist-get 'editable msg)
       `(("Paste" . ladybird-yank)
         ("Cut" . ,(funcall edit "cut"))
         ("Select All" . ,(funcall edit "select_all"))
         ("Undo" . ,(funcall edit "undo"))
         ("Redo" . ,(funcall edit "redo"))))
     `(("Back" . ,(lambda () (ladybird--send-view "history" '(delta . -1))))
       ("Forward" . ,(lambda () (ladybird--send-view "history" '(delta . 1))))
       ("Reload" . ,(lambda () (ladybird--send-view "reload"
                                                  '(bypass_cache . :false))))))))

(ladybird--defhandler "context_menu" (conn msg)
  "Pop up the context menu of a page on CONN, unless the page is observed."
  (when-let* ((buffer (ladybird--view-buffer conn msg))
              ((not (with-current-buffer buffer (ladybird--observing-p)))))
    (ladybird--later
     (lambda ()
       (let* ((items (ladybird--context-menu-items msg))
              (choice (x-popup-menu
                       t (list "Page"
                               (cons "" (seq-map-indexed
                                         (lambda (item index)
                                           (cons (car item) index))
                                         items))))))
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             ;; The menu can have taken the release of the button.
             (when (member "right" ladybird--buttons)
               (setq ladybird--buttons (remove "right" ladybird--buttons))
               (ladybird--send-mouse "up" ladybird--last-xy
                                     '(button . "right")
                                     `(buttons . ,(vconcat ladybird--buttons))
                                     '(modifiers . 0)
                                     `(clicks . ,ladybird--clicks)))
             (when (integerp choice)
               (funcall (cdr (nth choice items)))))))))))

(defun ladybird-unload-function ()
  "Undo what ladybird set up outside its buffers, for `unload-feature'.
Pages are closed, connections and timers ended, and hooks, keymaps and
mouse tracking put back.  While a prompt of ladybird is being read this
is a `user-error'."
  (when ladybird--prompts
    (user-error "Cannot unload ladybird while one of its prompts is open"))
  (mapc #'kill-buffer (ladybird--buffers))
  (mapc #'ladybird--disconnect ladybird--conns)
  ;; Prompts not yet opened, such as context menus, are not opened.
  (setq ladybird--queued-prompts nil)
  (ladybird--hint-stop)
  (dolist (entry '((post-command-hook . ladybird--after-command)
                   (window-buffer-change-functions . ladybird--window-buffer-changed)
                   (delete-frame-functions . ladybird--schedule-update)
                   (enable-theme-functions . ladybird--theme-changed)
                   (disable-theme-functions . ladybird--theme-changed)
                   (after-make-frame-functions . ladybird--theme-changed)
                   (pre-command-hook . ladybird--hint-pre-command)
                   (minibuffer-setup-hook . ladybird--hint-minibuffer)))
    (remove-hook (car entry) (cdr entry)))
  (remove-function after-focus-change-function #'ladybird--focus-changed)
  (setq emulation-mode-map-alists
        (delq 'ladybird--hint-map-alist emulation-mode-map-alists))
  (dolist (entry ladybird--special-events)
    (define-key special-event-map (vector (car entry)) (cdr entry)))
  (setq ladybird--special-events nil)
  (when ladybird--saved-tracking
    (setq track-mouse (nth 0 ladybird--saved-tracking)
          mouse-fine-grained-tracking (nth 1 ladybird--saved-tracking)
          ladybird--saved-tracking nil))
  (dolist (timer (append timer-list timer-idle-list))
    (let ((function (timer--function timer)))
      (when (and (symbolp function)
                 (string-prefix-p "ladybird-" (symbol-name function)))
        (cancel-timer timer))))
  ;; Go on with the standard unloading.
  nil)

(provide 'ladybird)

;;; ladybird.el ends here
