;;; ladybird-conn.el --- Connections to a Ladybird server -*- lexical-binding: t; -*-

;; Copyright (c) 2026 Daniel Kraus <daniel@kraus.my>

;; Author: Daniel Kraus <daniel@kraus.my>
;; URL: https://github.com/dakra/ladybird.el
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is NOT part of GNU Emacs.

;;; Commentary:

;; The transport of ladybird: where servers are (`ladybird-hosts'), how they
;; are dialled (a local process, ssh, a Unix socket, TCP or TLS), the
;; record framing, the connection state machine with keepalive and
;; redial, and the dispatch of incoming records.
;;
;; A connection is a `ladybird--conn'.  Its state is one of
;;
;;   closed     nothing is open
;;   dialing    a process is opening
;;   hello      the hello is sent, the welcome is awaited
;;   ready      welcomed
;;   redialing  lost, a timer dials again
;;   replaced   another client took the server over
;;
;; Incoming bytes go to the native module, which returns control records
;; as JSON text and frame records as events.  Control records are
;; dispatched by type through `ladybird--handlers'; every frame event is
;; acknowledged and handed to `ladybird--frame-function'.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'url-util)

(declare-function gpu-frame-enabled-p "ext:gfxfns" (&optional frame))
(declare-function ladybird-module-create-session "ext:ladybird-module")
(declare-function ladybird-module-close "ext:ladybird-module" (session))
(declare-function ladybird-module-feed "ext:ladybird-module"
                  (session bytes &optional no-refresh))
(declare-function ladybird-module-reset "ext:ladybird-module" (session))
(declare-function ladybird-module-set-shm "ext:ladybird-module"
                  (session view name &optional ring))

(defconst ladybird-version "0.2.0"
  "Version of the ladybird package.")

(defconst ladybird--protocol 1
  "Version of the wire protocol this client speaks.")

(defgroup ladybird nil
  "Ladybird pages in an Emacs canvas."
  :group 'web
  :prefix "ladybird-")

(defcustom ladybird-program nil
  "Program of the local server.
With nil it is the newest zweipunkt that `ladybird-install' or
`ladybird-update' installed, else the one in the variable `exec-path'.
A host reached by ssh runs this program too, with nil the zweipunkt in
its PATH.

`ladybird-start-server' runs it with --server-default-socket and
--server-background, as a server on the default socket that outlives
Emacs, see `ladybird-default-socket'.  When nothing usable accepts
connections there and `ladybird-autostart-server' leads to no such
server, the local server is the program without these options, which
talks over its standard input and output and ends with Emacs."
  :type '(choice (const :tag "Installed, else in the path" nil) string))

(defcustom ladybird-program-arguments nil
  "Additional arguments for a server started locally or over ssh."
  :type '(repeat string))

(defcustom ladybird-ssh-program "ssh"
  "Program that reaches a server on another machine."
  :type 'string)

(defcustom ladybird-hosts nil
  "Servers to connect to, besides the local one.
An alist of (LABEL . ENDPOINT) or (LABEL ENDPOINT...); the endpoints of
a host are tried in order.  An endpoint is a string

  \"local\"                   the local `ladybird-program'
  \"ssh:HOST\", \"ssh://USER@HOST:PORT\"
                            `ladybird-program' on HOST, run by ssh
  \"/PATH\", \"unix:///PATH\"   a Unix socket
  \"/ssh:HOST:/PATH\", \"/ssh:USER@HOST#PORT:/PATH\"
                            a Unix socket on HOST, reached by ssh
  \"tcp://HOST:PORT\"         a TCP port
  \"tls://HOST:PORT\"         a TCP port, with TLS

or a plist: (:ssh HOST :program PROGRAM :args LIST) names the remote
program, (:command (PROGRAM ARG...)) runs that command locally as the
server, and (:kind unix :path PATH :shm nil) keeps shared memory off
for a socket forwarded from another machine."
  :type '(alist :key-type string :value-type sexp))

(defcustom ladybird-download-directory nil
  "Directory on the server's machine where pages' downloads are saved.
nil means the Downloads folder of the user that runs the server.  A
name is absolute or starts with \"~/\" for the home directory of that
user.  A server is told the directory as Emacs connects to it."
  :type '(choice (const :tag "The server's Downloads folder" nil) directory))

(defcustom ladybird-keepalive-interval 30
  "Seconds a connection may stay silent before it is pinged."
  :type 'number)

(defcustom ladybird-ping-timeout 10
  "Seconds to wait for the answer to a ping."
  :type 'number)

(defcustom ladybird-connect-timeout 10
  "Seconds a server may take to accept a connection and welcome it."
  :type 'number)

(defcustom ladybird-reconnect t
  "Whether to dial a lost connection again.
With t a connection that has views is dialled again after 1, 2, 4 and
up to 30 seconds, unless its server process exited.  With `always' a
server that exited is started again too."
  :type '(choice (const :tag "Never" nil)
                 (const :tag "Lost connections" t)
                 (const :tag "Also servers that exited" always)))

(cl-defstruct (ladybird--conn (:constructor ladybird--make-conn) (:copier nil))
  "A connection to a server."
  host                           ; label, or nil for the local server
  endpoints                      ; plists from `ladybird--parse-endpoint'
  endpoint                       ; the one that last answered
  dialed                         ; the one PROCESS connects to
  untried                        ; endpoints left in this dial
  process
  (state 'closed)
  decoder                        ; module session
  encoding shm server-info       ; from the welcome
  server-id                      ; what tells this server process from another
  server-changed                 ; non-nil if the last welcome came from another
  (views (make-hash-table))      ; view id -> buffer
  (downloads (make-hash-table))  ; download id -> the server's alist of it
  creating                       ; (BUFFER . REQUEST) awaiting a view, oldest first
  closing                        ; ids of views to close, until they are closed
  kept                           ; (VIEW . STATE) of views without a buffer here
  lingering                      ; timer that closes the connection left unused
  (pending (make-hash-table :test #'equal)) ; request id -> callback
  (next-request 0)
  on-ready                       ; functions of the connection, called when ready
  timer delay retry-at           ; redial timer, next delay, time it fires
  stable-timer                   ; timer that ends the backoff of a lasting connection
  hello-timer
  (ping-id 0) ping-timer
  (last-read 0.0)
  shm-failed                     ; non-nil once `shm_failed' was sent
  stored-logins                  ; (VIEW ORIGIN . USERNAME) of stored passwords just sent
  hints-ended                    ; (VIEW . ID) of the hint sessions that ended last
  stderr-start                   ; where the server's standard error begins
  input queue draining)          ; chunks not yet fed, events not yet handled

(defvar ladybird--conns nil
  "The connections, most recent first.")

(defvar ladybird--handlers (make-hash-table :test #'equal)
  "Hash table of message type strings to functions of CONN and MSG.")

(defvar ladybird--keepalive-timer nil
  "Timer that pings silent connections.")

(defvar ladybird--frame-function #'ignore
  "Function called with CONN and a frame event after its acknowledgement.
The event is (frame VIEW SEQ FRAME-W FRAME-H DPR DX DY DW DH FULL STATUS).")

(defvar ladybird--welcome-function #'ignore
  "Function called with CONN and the welcome message once CONN is ready.
It runs before the functions waiting for the connection.")

(defvar ladybird--change-function #'ignore
  "Function called with CONN when its state changes.")

(defconst ladybird--stable-seconds 10
  "Seconds a connection must last before a loss is redialled at once again.")

(defvar ladybird--viewport-function
  (lambda () (list (window-body-width nil t) (window-body-height nil t) 1.0))
  "Function returning (WIDTH HEIGHT DPR) for the hello, in device pixels.")

(defmacro ladybird--defhandler (type arglist &rest body)
  "Define the handler of control messages of TYPE.
ARGLIST names the connection and the message, an alist; BODY handles
the message."
  (declare (indent 2) (doc-string 3))
  (let ((name (intern (format "ladybird--recv-%s" (string-replace "_" "-" type)))))
    `(progn
       (defun ,name ,arglist ,@body)
       (puthash ,type #',name ladybird--handlers))))


;;; Framing

(defun ladybird--u32le (n)
  "Return N as four little-endian bytes."
  (unibyte-string (logand n 255) (logand (ash n -8) 255)
                  (logand (ash n -16) 255) (logand (ash n -24) 255)))

(defun ladybird--encode-record (kind payload)
  "Return the record of KIND with the unibyte string PAYLOAD.
The length field counts the kind byte and the payload."
  (concat (ladybird--u32le (1+ (length payload))) (unibyte-string kind) payload))

(defun ladybird--bool (value)
  "Return VALUE as a JSON boolean for `json-serialize'."
  (if value t :false))


;;; Hosts and endpoints

(defun ladybird--parse-network (kind rest)
  "Return the endpoint of KIND for REST, the HOST:PORT of a URL."
  (when (string-match "\\`\\(\\[[^]]+\\]\\|[^][:/]+\\):\\([0-9]+\\)/?\\'" rest)
    (let ((host (match-string 1 rest))
          (port (match-string 2 rest)))
      (list :kind kind
            :host (string-trim host "\\[" "\\]")
            :port (string-to-number port)))))

(defun ladybird--parse-remote (name)
  "Return the endpoint of the remote file name NAME, or nil if malformed.
NAME is /ssh:HOST:/PATH or /ssh:USER@HOST#PORT:/PATH."
  (when (string-match
         "\\`/ssh:\\([^]/:#[:space:][-][^]/:#[:space:][]*\\)\\(?:#\\([0-9]+\\)\\)?:\\(/.+\\)\\'" name)
    `(:kind ssh :host ,(match-string 1 name)
            ,@(when-let* ((port (match-string 2 name)))
                (list :port (string-to-number port)))
            :path ,(match-string 3 name))))

(defun ladybird--parse-endpoint (endpoint)
  "Return ENDPOINT as a plist (:kind KIND ...), or nil if it is malformed.
ENDPOINT is a string or plist as in `ladybird-hosts'."
  (pcase endpoint
    ((or 'nil "local") (list :kind 'local))
    ((and (pred stringp) (pred (string-prefix-p "/ssh:")))
     (ladybird--parse-remote endpoint))
    ((and (pred stringp) (pred (string-prefix-p "/")))
     (list :kind 'unix :path endpoint))
    ((and (pred stringp) (pred (string-prefix-p "unix://")))
     (let ((path (url-unhex-string (substring endpoint (length "unix://")))))
       (and (string-prefix-p "/" path)
            (list :kind 'unix :path (decode-coding-string path 'utf-8)))))
    ((and (pred stringp) (pred (string-prefix-p "tcp://")))
     (ladybird--parse-network 'tcp (substring endpoint (length "tcp://"))))
    ((and (pred stringp) (pred (string-prefix-p "tls://")))
     (ladybird--parse-network 'tls (substring endpoint (length "tls://"))))
    ((and (pred stringp)
          (guard (string-match
                  "\\`ssh:\\(?://\\)?\\([^/:]+\\)\\(?::\\([0-9]+\\)\\)?/?\\'"
                  endpoint)))
     `(:kind ssh :host ,(match-string 1 endpoint)
             ,@(when-let* ((port (match-string 2 endpoint)))
                 (list :port (string-to-number port)))))
    ((and `(:ssh ,(and host (pred stringp)) . ,rest) (guard (plistp rest)))
     (ladybird--parse-endpoint `(:kind ssh :host ,host ,@rest)))
    ((and `(:command ,(and command `(,(pred stringp) . ,_)) . ,rest)
          (guard (plistp rest)))
     `(:kind local :command ,command ,@rest))
    ((and `(:kind ,kind . ,_) (guard (plistp endpoint)))
     (and (pcase kind
            ('local t)
            ('ssh (and (stringp (plist-get endpoint :host))
                       (let ((path (plist-get endpoint :path)))
                         (or (null path)
                             (and (stringp path) (string-prefix-p "/" path))))))
            ('unix (stringp (plist-get endpoint :path)))
            ((or 'tcp 'tls) (and (stringp (plist-get endpoint :host))
                                 (integerp (plist-get endpoint :port)))))
          endpoint))))

(defun ladybird--host-endpoints (value)
  "Return the endpoint plists of VALUE, the cdr of a `ladybird-hosts' entry."
  (delq nil (mapcar #'ladybird--parse-endpoint
                    (if (or (stringp value) (keywordp (car-safe value)))
                        (list value)
                      value))))

(defun ladybird--absolute-directory (variable)
  "Return the directory of environment VARIABLE without trailing slashes.
It is nil when VARIABLE is unset, empty or not an absolute file name."
  (let ((value (getenv variable)))
    (and value (string-prefix-p "/" value)
         (string-trim-right value "/+"))))

(defun ladybird-default-socket ()
  "Return the path of the default socket of a local server.
It is zweipunkt.sock in the directory XDG_RUNTIME_DIR names when that is
set to an absolute file name, else in the directory zweipunkt-UID of
TMPDIR, or of /tmp when TMPDIR is not an absolute file name, UID being
the real user id.  The server makes that directory with mode 0700."
  (concat (or (ladybird--absolute-directory "XDG_RUNTIME_DIR")
              (format "%s/zweipunkt-%d"
                      (or (ladybird--absolute-directory "TMPDIR") "/tmp")
                      (user-real-uid)))
          "/zweipunkt.sock"))

(defun ladybird--server-directory ()
  "Return the directory that has a directory for each installed server.
The name of such a directory is the version of the server."
  (expand-file-name "zweipunkt"
                    (if (eq system-type 'darwin)
                        "~/Library/Application Support"
                      (or (ladybird--absolute-directory "XDG_DATA_HOME")
                          "~/.local/share"))))

(defun ladybird--installed-program (version)
  "Return the file name of the program of the installed server VERSION."
  (expand-file-name (concat version "/bin/zweipunkt")
                    (ladybird--server-directory)))

(defun ladybird--installed-servers ()
  "Return the versions of the installed servers, the newest first."
  (let ((directory (ladybird--server-directory)))
    (when (file-directory-p directory)
      (sort (seq-filter (lambda (version)
                          (file-executable-p (ladybird--installed-program version)))
                        (directory-files directory nil
                                         "\\`[0-9]+\\(?:\\.[0-9]+\\)*\\'"))
            (lambda (a b) (version< b a))))))

(defun ladybird--local-program ()
  "Return the file name of the program of the local server, or nil.
See the option `ladybird-program'."
  (if-let* (((null ladybird-program))
            (version (car (ladybird--installed-servers))))
      (ladybird--installed-program version)
    (executable-find (or ladybird-program "zweipunkt"))))

(defun ladybird--private-directory-p (directory)
  "Return non-nil if DIRECTORY is a directory only this user can use.
It must be owned by this user and grant its group and others no
permission; a symbolic link does not count.  Its parent must be
owned by root or this user, and writable only by its owner unless it
is sticky."
  (let ((attributes (file-attributes directory 'integer))
        (parent (file-attributes (file-truename (file-name-directory directory))
                                 'integer))
        (case-fold-search nil))
    (and (eql (file-attribute-user-id attributes) (user-real-uid))
         ;; A directory, not a link, with no permission for group and
         ;; others; S and T are the setgid and sticky bits without x.
         (string-match-p "\\`d...--[-S]--[-T]\\'" (file-attribute-modes attributes))
         (memql (file-attribute-user-id parent) (list 0 (user-real-uid)))
         (let ((modes (file-attribute-modes parent)))
           (or (string-match-p "\\`d....-..-.\\'" modes)
               (string-match-p "[tT]\\'" modes))))))

(defun ladybird--socket-live-p (path)
  "Return non-nil if a server of this user listens on PATH.
PATH is the default socket of `ladybird-default-socket'.  It does not
count when another user owns it, nor outside XDG_RUNTIME_DIR when its
directory fails `ladybird--private-directory-p'."
  (and (or (ladybird--absolute-directory "XDG_RUNTIME_DIR")
           (ladybird--private-directory-p
            (directory-file-name (file-name-directory path))))
       (eql (file-attribute-user-id (file-attributes path 'integer)) (user-real-uid))
       (ignore-errors
         (delete-process (make-network-process :name "ladybird probe"
                                               :family 'local :service path
                                               :noquery t))
         t)))

(defun ladybird--stdio-conn-p (conn)
  "Return non-nil if CONN is to the local server over standard input and output."
  (and (null (ladybird--conn-host conn))
       (equal (ladybird--conn-endpoints conn) '((:kind local)))))

(defun ladybird--endpoint-keeps-pages-p (endpoint)
  "Return non-nil if the server at ENDPOINT keeps its pages without a client.
A server on a socket does, also on one reached by ssh; one over
standard input and output, here or over ssh, ends with its connection."
  (pcase (plist-get endpoint :kind)
    ((or 'unix 'tcp 'tls) t)
    ('ssh (and (plist-get endpoint :path) t))))

(defun ladybird--conn-keeps-pages-p (conn)
  "Return non-nil if CONN's server keeps its pages when CONN closes.
See `ladybird--endpoint-keeps-pages-p'."
  (ladybird--endpoint-keeps-pages-p (or (ladybird--conn-dialed conn)
                                        (car (ladybird--conn-endpoints conn)))))

(defun ladybird--conn-socket-p (conn)
  "Return non-nil if CONN's process is a socket, here or reached by ssh."
  (or (eq (process-type (ladybird--conn-process conn)) 'network)
      (let ((endpoint (ladybird--conn-dialed conn)))
        (and (eq (plist-get endpoint :kind) 'ssh)
             (plist-get endpoint :path)))))

(defun ladybird--local-conn ()
  "Return the open connection to the local server, or nil.
It is a connection that is not closed to the host labelled nil or one
that dialled the default socket of `ladybird-default-socket'; one that
is not `ladybird--stdio-conn-p' comes first."
  (let* ((path (ladybird-default-socket))
         (local (seq-filter
                 (lambda (conn)
                   (and (not (eq (ladybird--conn-state conn) 'closed))
                        (or (null (ladybird--conn-host conn))
                            (let ((dialed (ladybird--conn-dialed conn)))
                              (and (eq (plist-get dialed :kind) 'unix)
                                   (equal (plist-get dialed :path) path))))))
                 ladybird--conns)))
    (or (seq-find (lambda (conn) (not (ladybird--stdio-conn-p conn))) local)
        (car local))))

(defun ladybird--local-endpoints ()
  "Return the endpoints of the local server, or nil if there is none.
They are those of `ladybird--local-conn' when it is not over standard
input and output, else the default socket when `ladybird--socket-live-p'
finds a server there, else those of the connection over standard input
and output, else that of `ladybird--local-program' when there is one."
  (let ((path (ladybird-default-socket))
        (conn (ladybird--local-conn)))
    (cond ((and conn (not (ladybird--stdio-conn-p conn)))
           (ladybird--conn-endpoints conn))
          ((ladybird--socket-live-p path) (list (list :kind 'unix :path path)))
          (conn (ladybird--conn-endpoints conn))
          ((ladybird--local-program) (list (list :kind 'local))))))

(defun ladybird--hosts (&optional no-local)
  "Return the hosts as a list of (LABEL ENDPOINT...).
The local server of `ladybird--local-endpoints' has the label nil and
comes first; it is left out when there is none or NO-LOCAL is
non-nil.  Hosts without a valid endpoint are left out."
  (append (unless no-local
            (when-let* ((local (ladybird--local-endpoints)))
              (list (cons nil local))))
          (delq nil
                (mapcar (lambda (host)
                          (when-let* ((endpoints
                                       (ladybird--host-endpoints (cdr host))))
                            (cons (car host) endpoints)))
                        ladybird-hosts))))

(defvar ladybird--no-shm-endpoints nil
  "Endpoints whose server announced shared memory this Emacs could not map.
A Unix socket forwarded from another machine is one.")

(defun ladybird--shm-p (endpoint)
  "Return non-nil if a server at ENDPOINT may share memory with Emacs.
It may if it runs here or listens on a Unix socket, unless ENDPOINT
says :shm nil or a segment of a server there could not be mapped
before."
  (and (memq (plist-get endpoint :kind) '(local unix))
       (or (not (plist-member endpoint :shm))
           (plist-get endpoint :shm))
       (not (member endpoint ladybird--no-shm-endpoints))))

(defun ladybird--audio-p (endpoint)
  "Return non-nil if the sound of a server at ENDPOINT is heard here.
A Unix socket on which memory cannot be shared leads to another
machine."
  (or (eq (plist-get endpoint :kind) 'local)
      (ladybird--shm-p endpoint)))

(defun ladybird--shm-ring-p ()
  "Return non-nil if Emacs draws canvas pictures outside of redisplay.
That takes a build with `gpu-canvas-set-source' and the GPU for every
graphical frame.  Child frames do not count: the GPU draws them from
when they are first shown."
  (and (fboundp 'gpu-canvas-set-source)
       (when-let* ((frames (seq-filter (lambda (frame)
                                         (and (display-graphic-p frame)
                                              (not (frame-parent frame))))
                                       (frame-list))))
         (seq-every-p #'gpu-frame-enabled-p frames))))

(defun ladybird--endpoint-name (endpoint)
  "Return a short description of ENDPOINT."
  (pcase (plist-get endpoint :kind)
    ('local (if-let* ((command (plist-get endpoint :command)))
                (file-name-nondirectory (car command))
              "local"))
    ('ssh (if-let* ((path (plist-get endpoint :path)))
              (let ((port (plist-get endpoint :port)))
                (concat "/ssh:" (plist-get endpoint :host)
                        (and port (format "#%d" port)) ":" path))
            (concat "ssh:" (plist-get endpoint :host))))
    ('unix (plist-get endpoint :path))
    (kind (format "%s://%s:%s" kind (plist-get endpoint :host)
                  (plist-get endpoint :port)))))

(defun ladybird--conn-name (conn)
  "Return CONN's host label or endpoint for messages."
  (or (ladybird--conn-host conn)
      (ladybird--endpoint-name (or (ladybird--conn-endpoint conn)
                                 (ladybird--conn-dialed conn)
                                 (car (ladybird--conn-endpoints conn))))))

(defun ladybird--ready-p (conn)
  "Return non-nil when CONN has been welcomed."
  (and conn (eq (ladybird--conn-state conn) 'ready)))

(defun ladybird--set-state (conn state)
  "Set CONN's STATE and announce the change."
  (setf (ladybird--conn-state conn) state)
  (funcall ladybird--change-function conn))


;;; Processes

(defconst ladybird--stderr-buffer " *ladybird-stderr*"
  "Name of the buffer that collects what servers write to standard error.")

(defun ladybird--stderr-process ()
  "Return a pipe that collects a server's standard error."
  (make-pipe-process :name "ladybird stderr"
                     :buffer (get-buffer-create ladybird--stderr-buffer)
                     :noquery t :sentinel #'ignore))

(defun ladybird--server-command (endpoint)
  "Return the command line that reaches the server at the local or ssh ENDPOINT.
It runs the server, or connects to its socket when an ssh ENDPOINT has a :path."
  (let ((arguments (or (plist-get endpoint :args)
                       ladybird-program-arguments)))
    (pcase (plist-get endpoint :kind)
      ('local
       (or (plist-get endpoint :command)
           (cons (or (ladybird--local-program)
                     (error "Program %s not found"
                            (or ladybird-program "zweipunkt")))
                 arguments)))
      ('ssh
       `(,ladybird-ssh-program "-T"
         ,@(when-let* ((port (plist-get endpoint :port)))
             (list "-p" (number-to-string port)))
         ,@(if-let* ((path (plist-get endpoint :path)))
               ;; In the argument of -W a colon separates fields.
               (list "-W" (replace-regexp-in-string "[\\:]" "\\\\\\&" path)
                     (plist-get endpoint :host))
             `(,(plist-get endpoint :host) "exec"
               ,@(mapcar #'shell-quote-argument
                         (cons (or (plist-get endpoint :program)
                                   ladybird-program "zweipunkt")
                               arguments)))))))))

(defun ladybird--open-process (endpoint)
  "Return a process connected, or connecting, to the server at ENDPOINT.
Signal an error if the connection fails at once."
  (let ((read-process-output-max (* 1024 1024))
        (process-adaptive-read-buffering nil)
        (name (format "ladybird %s" (ladybird--endpoint-name endpoint))))
    (pcase (plist-get endpoint :kind)
      ((or 'local 'ssh)
       (let* ((stderr (ladybird--stderr-process))
              (start (with-current-buffer (process-buffer stderr) (point-max)))
              (process (condition-case err
                           (make-process
                            :name name :buffer nil
                            :command (ladybird--server-command endpoint)
                            :connection-type 'pipe :coding 'binary
                            :noquery t :stderr stderr)
                         (error (delete-process stderr)
                                (signal (car err) (cdr err))))))
         (process-put process :ladybird-stderr stderr)
         (process-put process :ladybird-stderr-start start)
         process))
      ('unix
       (make-network-process :name name :buffer nil :family 'local
                             :service (plist-get endpoint :path)
                             :coding 'binary :noquery t))
      ((and kind (or 'tcp 'tls))
       (let ((process (open-network-stream
                       name nil (plist-get endpoint :host)
                       (plist-get endpoint :port)
                       :type (if (eq kind 'tls) 'tls 'plain)
                       :nowait t :coding 'binary)))
         (when (eq (process-status process) 'failed)
           (delete-process process)
           (error "Cannot connect to %s" (ladybird--endpoint-name endpoint)))
         (set-process-query-on-exit-flag process nil)
         process))
      (_ (error "Bad endpoint %S" endpoint)))))

(defun ladybird--delete-process (process)
  "Close the connection PROCESS for good.
A server process gets an end of file, on which it exits, and is killed
if it has not exited two seconds later."
  (if (not (and (eq (process-type process) 'real) (process-live-p process)))
      (delete-process process)
    (let ((stderr (process-get process :ladybird-stderr)))
      (set-process-filter process #'ignore)
      (set-process-sentinel
       process (lambda (process _change)
                 (when (and stderr (not (process-live-p process)))
                   (delete-process stderr))))
      (condition-case nil
          (progn
            (process-send-eof process)
            (run-at-time 2 nil (lambda ()
                                 (when (process-live-p process)
                                   (delete-process process)))))
        (error (delete-process process)
               (when stderr (delete-process stderr)))))))

(defun ladybird--await-exit (conn process)
  "Give PROCESS, to which a write on CONN failed, a moment to end by itself.
The pipe of a program that exits breaks before Emacs has its exit
status, with which `ladybird--sentinel' handles the loss."
  (when (eq (process-type process) 'real)
    (let ((end (+ (float-time) 0.5)))
      (while (and (eq process (ladybird--conn-process conn))
                  (process-live-p process)
                  (< (float-time) end))
        (accept-process-output process 0.05 nil 1)))
    ;; Emacs calls no sentinel while output waits, as that of the
    ;; server's standard error does.
    (unless (process-live-p process)
      (ladybird--sentinel process nil))))

(defun ladybird--write (conn bytes)
  "Write the unibyte string BYTES to CONN's process."
  (process-send-string (ladybird--conn-process conn) bytes))


;;; Sending

(defun ladybird--send (conn message)
  "Send the alist MESSAGE as a control record on CONN.
Return non-nil if it was written.  A connection that is not ready
takes only the handshake and frame acknowledgements; input is dropped
silently and anything else with a message.  A write that fails drops
the connection and returns nil, after up to half a second in which a
server here or behind ssh can exit and what it sent is handled.  A
MESSAGE that is no JSON signals the error of `json-serialize'."
  (let ((type (alist-get 'type message))
        (process (and conn (ladybird--conn-process conn))))
    (cond
     ((and (process-live-p process)
           (or (eq (ladybird--conn-state conn) 'ready)
               (member type '("hello" "frame_ack" "pong" "shm_failed"))))
      (let ((record (ladybird--encode-record
                     1 (encode-coding-string (json-serialize message) 'utf-8 t))))
        (condition-case nil
            (progn
              (ladybird--write conn record)
              t)
          ;; A broken pipe is a plain `error', not a `file-error'.
          (error
           (ladybird--await-exit conn process)
           (when (eq process (ladybird--conn-process conn))
             (ladybird--drop conn))
           nil))))
     ((member type '("mouse" "key" "text" "frame_ack" "pong" "shm_failed")) nil)
     (t (message "ladybird: not connected%s; %s dropped"
                 (if conn (concat " to " (ladybird--conn-name conn)) "")
                 type)
        nil))))

(defun ladybird--request (conn type fields callback)
  "Send a message of TYPE with the alist FIELDS and a request id on CONN.
CALLBACK is called once with the message that answers it, and with an
`error' when the connection is lost before that or the message cannot be
sent.  Only the callback of a `create_view' is not called then: its
buffer asks again on the next connection."
  (let* ((id (cl-incf (ladybird--conn-next-request conn)))
         (pending (ladybird--conn-pending conn))
         (request (cons type callback))
         (sent nil))
    (puthash id request pending)
    (unwind-protect
        (setq sent (ladybird--send conn `((type . ,type) (request . ,id) ,@fields)))
      (unless sent
        ;; A write that lost the connection has answered the request.
        (setq request (gethash id pending))
        (remhash id pending)))
    (unless (or sent (null request) (equal type "create_view"))
      (ladybird--fail-requests conn (list callback)))
    id))

(defun ladybird--take-pending (conn)
  "Forget the requests on CONN that have no answer and return their callbacks.
Those of `create_view' messages are left out."
  (let (callbacks)
    (maphash (pcase-lambda (_id `(,type . ,callback))
               (unless (equal type "create_view")
                 (push callback callbacks)))
             (ladybird--conn-pending conn))
    (clrhash (ladybird--conn-pending conn))
    (nreverse callbacks)))

(defun ladybird--fail-requests (conn callbacks)
  "Answer CALLBACKS with the error that the connection of CONN is lost.
An error in a callback is reported and the others are still called."
  (dolist (callback callbacks)
    (condition-case err
        (funcall callback `((type . "error")
                            (message . ,(format "the connection to %s was lost"
                                                (ladybird--conn-name conn)))))
      (error (message "ladybird: %S" err)))))

(defun ladybird--send-hello (conn)
  "Send the hello that opens CONN and await the welcome."
  (pcase-let ((`(,width ,height ,dpr) (funcall ladybird--viewport-function)))
    (setf (ladybird--conn-state conn) 'hello)
    (ladybird--send
     conn `((type . "hello")
            (protocol . ,ladybird--protocol)
            (client . ,(concat "ladybird " ladybird-version))
            (viewport . ((width . ,width) (height . ,height)
                         (dpr . ,(float dpr))))
            (encodings . ["zstd" "raw"])
            (shm . ,(ladybird--bool (ladybird--shm-p (ladybird--conn-dialed conn))))
            (shm_ring . ,(ladybird--bool
                          (and (ladybird--shm-p (ladybird--conn-dialed conn))
                               (ladybird--shm-ring-p))))
            (audio . ,(ladybird--bool (ladybird--audio-p (ladybird--conn-dialed conn))))
            (popups . t)
            (authentication . t)
            ,@(and ladybird-download-directory
                   `((download_directory . ,ladybird-download-directory)))
            (token . :null)))))


;;; Dialling

(defun ladybird--module-available-p ()
  "Return non-nil when the native module's functions are defined."
  (fboundp 'ladybird-module-feed))

(defun ladybird--find-conn (host)
  "Return the connection to HOST, a (LABEL ENDPOINT...) list, or nil."
  (seq-find (lambda (conn) (equal (ladybird--conn-endpoints conn) (cdr host)))
            ladybird--conns))

(defun ladybird--connect (host callback &optional only)
  "Call CALLBACK with a ready connection to HOST, opening one if needed.
HOST is a (LABEL ENDPOINT...) list as `ladybird--hosts' returns them.
ONLY, if non-nil, is a predicate: a connection dialled now tries only
the endpoints that satisfy it, and none satisfying it is an error.  A
connection being dialled already goes on as it is.  Return the
connection."
  (unless (ladybird--module-available-p)
    (user-error "The ladybird-module is not loaded"))
  (let ((conn (ladybird--find-conn host)))
    (cond
     ((ladybird--ready-p conn) (funcall callback conn))
     ((and conn (process-live-p (ladybird--conn-process conn)))
      (push callback (ladybird--conn-on-ready conn)))
     (t
      (unless conn
        (setq conn (ladybird--make-conn :host (car host) :endpoints (cdr host)))
        (push conn ladybird--conns))
      (push callback (ladybird--conn-on-ready conn))
      (ladybird--cancel-redial conn)
      (setf (ladybird--conn-delay conn) nil)
      (condition-case err
          (ladybird--dial
           conn (and only
                     (or (seq-filter only (ladybird--dial-order conn))
                         (error "No endpoint of %s to dial"
                                (ladybird--conn-name conn)))))
        (error
         (setf (ladybird--conn-on-ready conn) nil)
         (cond ((not (ladybird--conn-in-use-p conn)) (ladybird--disconnect conn))
               ((ladybird--redial-p conn nil) (ladybird--reconnect conn)))
         (signal (car err) (cdr err))))))
    conn))

(defun ladybird--dial-order (conn)
  "Return CONN's endpoints in the order to dial them: the last that answered first."
  (let ((last (ladybird--conn-endpoint conn)))
    (append (and last (list last))
            (remove last (ladybird--conn-endpoints conn)))))

(defun ladybird--dial (conn &optional endpoints)
  "Open CONN's connection and send the hello.
Try ENDPOINTS in order until one can be dialled; the others stay in
CONN for when that one does not answer with a welcome.  By default
these are those of `ladybird--dial-order'.  Signal the last error if
none can be dialled."
  (let* ((endpoints (or endpoints (ladybird--dial-order conn)))
         process err)
    (ladybird--cancel-timers conn)
    (while (and endpoints (not process))
      (let ((endpoint (pop endpoints)))
        (condition-case e
            (progn (setq process (ladybird--open-process endpoint))
                   (setf (ladybird--conn-dialed conn) endpoint))
          (error (setq err e)))))
    (setf (ladybird--conn-untried conn) endpoints)
    (unless process
      (ladybird--set-state conn 'closed)
      (signal (car err) (cdr err)))
    (if (ladybird--conn-decoder conn)
        (ladybird-module-reset (ladybird--conn-decoder conn))
      (setf (ladybird--conn-decoder conn) (ladybird-module-create-session)))
    (setf (ladybird--conn-process conn) process
          (ladybird--conn-stderr-start conn)
          (process-get process :ladybird-stderr-start)
          (ladybird--conn-queue conn) nil
          (ladybird--conn-input conn) nil
          (ladybird--conn-shm-failed conn) nil
          (ladybird--conn-last-read conn) (float-time)
          (ladybird--conn-hello-timer conn)
          (run-at-time ladybird-connect-timeout nil #'ladybird--hello-timeout
                       conn process))
    (process-put process :ladybird-conn conn)
    (set-process-filter process #'ladybird--filter)
    (set-process-sentinel process #'ladybird--sentinel)
    (ladybird--set-state conn 'dialing)
    ;; A network connection that is still opening gets its hello from
    ;; the sentinel.
    (unless (eq (process-status process) 'connect)
      (ladybird--send-hello conn))))

(defun ladybird--hello-timeout (conn process)
  "Give up on PROCESS if it has not brought CONN a welcome."
  (setf (ladybird--conn-hello-timer conn) nil)
  (when (and (eq process (ladybird--conn-process conn))
             (memq (ladybird--conn-state conn) '(dialing hello)))
    ;; Emacs waiting on something else leaves the answer unread.
    (when (process-live-p process)
      (accept-process-output process 0 nil 1))
    (when (and (eq process (ladybird--conn-process conn))
               (memq (ladybird--conn-state conn) '(dialing hello)))
      (ladybird--drop conn))))

(defun ladybird--cancel-timers (conn)
  "Cancel CONN's hello and ping timers."
  (when (ladybird--conn-hello-timer conn)
    (cancel-timer (ladybird--conn-hello-timer conn)))
  (when (ladybird--conn-ping-timer conn)
    (cancel-timer (ladybird--conn-ping-timer conn)))
  (setf (ladybird--conn-hello-timer conn) nil
        (ladybird--conn-ping-timer conn) nil))

(defun ladybird--cancel-redial (conn)
  "Cancel CONN's redial timer."
  (when (ladybird--conn-timer conn)
    (cancel-timer (ladybird--conn-timer conn)))
  (setf (ladybird--conn-timer conn) nil
        (ladybird--conn-retry-at conn) nil))

(defun ladybird--conn-views-p (conn)
  "Return non-nil if CONN has views, buffers waiting for one or views to close."
  (or (> (hash-table-count (ladybird--conn-views conn)) 0)
      (seq-some (lambda (entry) (buffer-live-p (car entry)))
                (ladybird--conn-creating conn))
      (ladybird--conn-closing conn)))

(defun ladybird--conn-in-use-p (conn)
  "Return non-nil if `ladybird--conn-views-p' or a function waits for CONN."
  (or (ladybird--conn-views-p conn)
      (ladybird--conn-on-ready conn)))

(defun ladybird--redial-p (conn server-exit)
  "Return non-nil if the lost CONN is to be dialled again.
It is if `ladybird--conn-views-p'.  SERVER-EXIT is non-nil when the
server's process exited by itself."
  (and ladybird-reconnect
       (ladybird--conn-views-p conn)
       (or (not server-exit) (eq ladybird-reconnect 'always))))

(defun ladybird--reconnect (conn)
  "Dial CONN again after its delay, doubling it up to 30 seconds."
  (let ((delay (or (ladybird--conn-delay conn) 1)))
    (ladybird--cancel-redial conn)
    (setf (ladybird--conn-delay conn) (min 30 (* 2 delay))
          (ladybird--conn-retry-at conn) (+ (float-time) delay)
          (ladybird--conn-timer conn)
          (run-at-time delay nil #'ladybird--redial conn))
    (ladybird--set-state conn 'redialing)))

(defun ladybird--redial (conn)
  "Dial CONN again from its redial timer."
  (setf (ladybird--conn-timer conn) nil
        (ladybird--conn-retry-at conn) nil)
  (if (ladybird--redial-p conn nil)
      (condition-case nil
          (ladybird--dial conn)
        (error (ladybird--reconnect conn)))
    (ladybird--set-state conn 'closed)))

(defun ladybird--server-exit-p (conn process)
  "Return non-nil if PROCESS ended because CONN's server itself exited.
An ssh that exits with status 255 lost its connection instead, and so
did one that connected to a socket, whatever its status."
  (let* ((endpoint (ladybird--conn-dialed conn))
         (kind (plist-get endpoint :kind)))
    (and (memq kind '(local ssh))
         (not (ladybird--endpoint-keeps-pages-p endpoint))
         (memq (process-status process) '(exit signal))
         (not (and (eq kind 'ssh) (eql (process-exit-status process) 255))))))

(defun ladybird--last-line (text)
  "Return the last line of TEXT that is not empty, or nil if there is none."
  (car (last (split-string text "[\n\r]+" t "[ \t]+"))))

(defun ladybird--stderr-note (line)
  "Return LINE of a server's standard error for the end of a message.
It is cut to a length that fits the echo area and followed by the name
of `ladybird--stderr-buffer', which has all of it; a nil LINE is the
empty string."
  (if line
      (format ": %s (see buffer \"%s\")"
              (truncate-string-to-width line 200 nil nil t)
              ladybird--stderr-buffer)
    ""))

(defun ladybird--stderr-summary (start)
  "Return what a server wrote to its standard error after START, for a message.
START is a position of `ladybird--stderr-buffer'.  This is the
`ladybird--stderr-note' of the last line that is not empty, or the
empty string if the server wrote nothing."
  (ladybird--stderr-note
   (when-let* ((buffer (get-buffer ladybird--stderr-buffer)))
     (with-current-buffer buffer
       (ladybird--last-line (buffer-substring-no-properties
                           (min (point-max) (or start (point-max)))
                           (point-max)))))))

(defun ladybird--on-close (conn &optional process)
  "Handle the loss of CONN's connection.
PROCESS is the process that ended by itself, if one did.  Before a
welcome the endpoints not yet tried are dialled.  A connection that has
views, buffers waiting for one or views to close is dialled again as
`ladybird-reconnect' says, whether it was ready or still opening."
  (let ((state (ladybird--conn-state conn))
        (server-exit (and process (ladybird--server-exit-p conn process)))
        (stderr-start (ladybird--conn-stderr-start conn))
        (callbacks (ladybird--take-pending conn)))
    (ladybird--cancel-timers conn)
    (setf (ladybird--conn-process conn) nil
          (ladybird--conn-queue conn) nil
          (ladybird--conn-input conn) nil)
    (when (ladybird--conn-stable-timer conn)
      (cancel-timer (ladybird--conn-stable-timer conn))
      (setf (ladybird--conn-stable-timer conn) nil))
    (when-let* ((decoder (ladybird--conn-decoder conn)))
      (maphash (lambda (view _buffer)
                 (ignore-errors (ladybird-module-set-shm decoder view nil)))
               (ladybird--conn-views conn)))
    (when (and server-exit (memq state '(dialing hello ready)))
      (message "ladybird: the server on %s exited with status %s%s"
               (ladybird--conn-name conn) (process-exit-status process)
               (ladybird--stderr-summary stderr-start)))
    (pcase state
      ((or 'dialing 'hello)
       (let ((untried (ladybird--conn-untried conn)))
         (unless (and untried
                      (condition-case nil
                          (progn (ladybird--dial conn untried) t)
                        (error nil)))
           (if (ladybird--redial-p conn server-exit)
               (ladybird--reconnect conn)
             (when (ladybird--conn-on-ready conn)
               (message "ladybird: cannot reach %s%s" (ladybird--conn-name conn)
                        (ladybird--stderr-summary stderr-start)))
             (setf (ladybird--conn-on-ready conn) nil
                   (ladybird--conn-delay conn) nil)
             (ladybird--set-state conn 'closed)))))
      ('ready
       (if (ladybird--redial-p conn server-exit)
           (ladybird--reconnect conn)
         (ladybird--set-state conn 'closed))))
    (ladybird--fail-requests conn callbacks)))

(defun ladybird--drop (conn)
  "Delete CONN's process and handle the loss of the connection."
  (when-let* ((process (ladybird--conn-process conn)))
    (setf (ladybird--conn-process conn) nil)
    (ladybird--delete-process process))
  (ladybird--on-close conn))

(defun ladybird--disconnect (conn)
  "Close CONN for good and forget it.
The prompts for its requests end without an answer."
  (ladybird--cancel-timers conn)
  (ladybird--cancel-redial conn)
  (dolist (timer (list (ladybird--conn-stable-timer conn)
                       (ladybird--conn-lingering conn)))
    (when (timerp timer)
      (cancel-timer timer)))
  (setf (ladybird--conn-stable-timer conn) nil
        (ladybird--conn-lingering conn) nil)
  (when-let* ((process (ladybird--conn-process conn)))
    (setf (ladybird--conn-process conn) nil)
    (ladybird--delete-process process))
  (when-let* ((decoder (ladybird--conn-decoder conn)))
    (setf (ladybird--conn-decoder conn) nil)
    (ignore-errors (ladybird-module-close decoder)))
  (let ((callbacks (ladybird--take-pending conn)))
    (setf (ladybird--conn-on-ready conn) nil
          (ladybird--conn-creating conn) nil
          (ladybird--conn-closing conn) nil
          (ladybird--conn-delay conn) nil
          (ladybird--conn-queue conn) nil
          (ladybird--conn-input conn) nil)
    (ladybird--cancel-conn-prompts conn)
    (setq ladybird--conns (delq conn ladybird--conns))
    (ladybird--set-state conn 'closed)
    (ladybird--fail-requests conn callbacks)))

(defun ladybird--sentinel (process _change)
  "Follow the status of PROCESS, the process of a connection."
  (when-let* ((conn (process-get process :ladybird-conn))
              ((eq process (ladybird--conn-process conn))))
    (pcase (process-status process)
      ('open
       (when (eq (ladybird--conn-state conn) 'dialing)
         (ladybird--send-hello conn)))
      ((or 'exit 'signal 'failed 'closed)
       (when-let* ((stderr (process-get process :ladybird-stderr)))
         ;; Read what the server said before the pipe goes away.
         (when (process-live-p stderr)
           (accept-process-output stderr 0 nil 1))
         (delete-process stderr))
       (ladybird--on-close conn process)))))


;;; Reading

(defun ladybird--filter (process chunk)
  "Handle CHUNK, bytes PROCESS received from its server.
A send can run this filter again before the events of an earlier chunk
are all handled; the later chunk then waits its turn."
  (when-let* ((conn (process-get process :ladybird-conn))
              ((eq process (ladybird--conn-process conn))))
    (setf (ladybird--conn-last-read conn) (float-time)
          (ladybird--conn-input conn) (nconc (ladybird--conn-input conn)
                                           (list chunk)))
    (unless (ladybird--conn-draining conn)
      (setf (ladybird--conn-draining conn) t)
      (unwind-protect
          ;; The module stops after a control record that has bytes
          ;; behind it, so that record is handled before the next one is
          ;; decoded; feeding the empty string continues.
          (let ((more t))
            (while (and (eq process (ladybird--conn-process conn))
                        (or (ladybird--conn-queue conn) (ladybird--conn-input conn)
                            more))
              (if (ladybird--conn-queue conn)
                  (ladybird--handle-item conn (pop (ladybird--conn-queue conn)))
                (setf (ladybird--conn-queue conn)
                      (ladybird-module-feed (ladybird--conn-decoder conn)
                                          (or (pop (ladybird--conn-input conn))
                                              "")))
                (setq more (and (ladybird--conn-queue conn) t)))))
        (setf (ladybird--conn-draining conn) nil)))))

(defun ladybird--parse-json (text)
  "Parse the JSON TEXT into alists with symbol keys."
  (json-parse-string text :object-type 'alist
                     :null-object nil :false-object nil))

(defun ladybird--handle-item (conn item)
  "Handle ITEM, an event the module returned for CONN.
An error in a handler is reported and does not stop the events after
it."
  (condition-case err
      (pcase item
        ((pred stringp) (ladybird--handle-control conn (ladybird--parse-json item)))
        (`(frame . ,_) (ladybird--handle-frame conn item))
        (`(desync ,reason ,offset)
         (message "ladybird: %s sent a broken stream (%s at byte %s)"
                  (ladybird--conn-name conn) reason offset)
         (ladybird--drop conn)))
    (error
     (message "ladybird: %s: %S"
              (cond ((stringp item)
                     (if (string-match "\"type\" *: *\"\\([^\"]*\\)\"" item)
                         (match-string 1 item)
                       "message"))
                    (t (car-safe item)))
              err))))

(defun ladybird--handle-control (conn msg)
  "Dispatch the control message MSG received on CONN.
The answer to a request goes to the request's callback; other messages
go to the handler of their type, and unknown types are ignored."
  (let* ((request (alist-get 'request msg))
         (callback (and request
                        (cdr (gethash request (ladybird--conn-pending conn))))))
    (if callback
        (progn (remhash request (ladybird--conn-pending conn))
               (funcall callback msg))
      (when-let* ((handler (gethash (alist-get 'type msg) ladybird--handlers)))
        (funcall handler conn msg)))))

(defun ladybird--handle-frame (conn event)
  "Acknowledge the frame EVENT received on CONN and pass it on.
A frame the module could not read from shared memory makes the server
fall back to sending pixels in the stream.  A frame record too short
to name its view cannot be acknowledged, and the server would wait for
that for good: the connection is dropped like a broken stream."
  (pcase-let ((`(frame ,view ,seq . ,_) event))
    (if (not (and (integerp view) (integerp seq)))
        (progn
          (message "ladybird: %s sent a broken stream (a frame without a header)"
                   (ladybird--conn-name conn))
          (ladybird--drop conn))
      (ladybird--send conn `((type . "frame_ack") (view . ,view) (seq . ,seq)))
      (when (eq (car (last event)) 'shm-error)
        (ladybird--shm-failed conn view))
      (funcall ladybird--frame-function conn event))))

(defun ladybird--server-id (welcome)
  "Return what tells the server process that sent WELCOME from another.
The name of its log file has its process id."
  (list (alist-get 'server welcome) (alist-get 'log welcome)))

(defun ladybird--stable (conn process)
  "End the redial backoff of CONN if PROCESS is still its connection."
  (setf (ladybird--conn-stable-timer conn) nil)
  (when (and (eq process (ladybird--conn-process conn)) (ladybird--ready-p conn))
    (setf (ladybird--conn-delay conn) nil)))

(ladybird--defhandler "welcome" (conn msg)
  "Make CONN ready and call what waits for it.
The prompts for requests of an earlier session of CONN end without an
answer: the server sends again those still open."
  (when (eq (ladybird--conn-state conn) 'hello)
    (if (not (eql (alist-get 'protocol msg) ladybird--protocol))
        (progn
          (message "ladybird: %s speaks protocol %s, ladybird needs %s"
                   (ladybird--conn-name conn) (alist-get 'protocol msg)
                   ladybird--protocol)
          (setf (ladybird--conn-on-ready conn) nil)
          (ladybird--set-state conn 'closed)
          (ladybird--drop conn))
      (when (ladybird--conn-hello-timer conn)
        (cancel-timer (ladybird--conn-hello-timer conn)))
      (let ((id (ladybird--server-id msg)))
        (setf (ladybird--conn-hello-timer conn) nil
              (ladybird--conn-endpoint conn) (ladybird--conn-dialed conn)
              (ladybird--conn-untried conn) nil
              (ladybird--conn-encoding conn) (alist-get 'encoding msg)
              (ladybird--conn-shm conn) (alist-get 'shm msg)
              (ladybird--conn-server-info conn) msg
              (ladybird--conn-server-changed conn)
              (and (ladybird--conn-server-id conn)
                   (not (equal id (ladybird--conn-server-id conn))))
              (ladybird--conn-server-id conn) id
              ;; A server that welcomes and then goes away is not dialled
              ;; again at once: the backoff ends when the connection lasts.
              (ladybird--conn-stable-timer conn)
              (run-at-time ladybird--stable-seconds nil #'ladybird--stable conn
                           (ladybird--conn-process conn))))
      (ladybird--set-state conn 'ready)
      (ladybird--keepalive)
      ;; The server asks again what is still open of an earlier session.
      (ladybird--cancel-conn-prompts conn)
      (funcall ladybird--welcome-function conn msg)
      (let ((callbacks (nreverse (ladybird--conn-on-ready conn))))
        (setf (ladybird--conn-on-ready conn) nil)
        (dolist (callback callbacks)
          (funcall callback conn))))))

(ladybird--defhandler "reject" (conn msg)
  "Close CONN, which the server refused."
  (let ((reason (alist-get 'reason msg)))
    (message "ladybird: %s refused the connection: %s%s"
             (ladybird--conn-name conn) reason
             (if (equal reason "unsupported protocol version")
                 "; update the ladybird package or the server \
(on this machine with M-x ladybird-install)"
               "")))
  (setf (ladybird--conn-on-ready conn) nil
        (ladybird--conn-untried conn) nil
        (ladybird--conn-delay conn) nil)
  (ladybird--set-state conn 'closed)
  (ladybird--drop conn))

(ladybird--defhandler "replaced" (conn _msg)
  "Mark CONN taken over; another client has the server.
The prompts for CONN's requests end without an answer: the server asks
that client."
  (message "ladybird: another client took over %s" (ladybird--conn-name conn))
  (ladybird--cancel-conn-prompts conn)
  (ladybird--set-state conn 'replaced)
  (ladybird--drop conn))

(ladybird--defhandler "ping" (conn msg)
  "Answer the server's ping on CONN."
  (ladybird--send conn `((type . "pong") (id . ,(or (alist-get 'id msg) 0)))))

(ladybird--defhandler "pong" (conn _msg)
  "End the probe of CONN."
  (when (ladybird--conn-ping-timer conn)
    (cancel-timer (ladybird--conn-ping-timer conn))
    (setf (ladybird--conn-ping-timer conn) nil)))

(defun ladybird--shm-failed (conn view)
  "Tell CONN's server once that its shared memory cannot be used.
VIEW is the view whose segment or frame failed.  The endpoint is
remembered, so that later connections to it do not offer shared memory."
  (unless (ladybird--conn-shm-failed conn)
    (setf (ladybird--conn-shm-failed conn) t)
    (cl-pushnew (ladybird--conn-dialed conn) ladybird--no-shm-endpoints
                :test #'equal)
    (ladybird--send conn `((type . "shm_failed") (view . ,view)))))

(ladybird--defhandler "shm" (conn msg)
  "Map the shared memory segment the server announces for a view on CONN.
A segment that cannot be mapped, or is smaller than announced, is
answered with `shm_failed'.  A segment for a view without a buffer is
left alone; the frames of such a view are not kept."
  (let ((decoder (ladybird--conn-decoder conn))
        (view (alist-get 'view msg)))
    (when (gethash view (ladybird--conn-views conn))
      (unless (and (ladybird--shm-p (ladybird--conn-dialed conn))
                   (condition-case nil
                       (>= (ladybird-module-set-shm
                            decoder view (alist-get 'name msg)
                            (when-let* ((ring (alist-get 'ring msg)))
                              (mapcar (lambda (key) (alist-get key ring))
                                      '(slots offset slot_size stride
                                              width height))))
                           (alist-get 'size msg))
                     (error nil)))
        (ignore-errors (ladybird-module-set-shm decoder view nil))
        (ladybird--shm-failed conn view)))))


;;; Keepalive

(defun ladybird--keepalive ()
  "Probe every ready connection silent for `ladybird-keepalive-interval'.
Run again when the next connection falls due, until none is ready."
  (let ((now (float-time))
        next)
    (dolist (conn ladybird--conns)
      (when (ladybird--ready-p conn)
        (let ((due (+ (ladybird--conn-last-read conn) ladybird-keepalive-interval)))
          (when (<= due now)
            ;; One connection that fails does not end the timer of the
            ;; others.
            (condition-case err
                (ladybird--probe conn)
              (error (message "ladybird: probing %s: %S"
                              (ladybird--conn-name conn) err)))
            (setq due (+ now ladybird-keepalive-interval)))
          (setq next (min due (or next due))))))
    (when ladybird--keepalive-timer
      (cancel-timer ladybird--keepalive-timer))
    (setq ladybird--keepalive-timer
          (and next (run-at-time (max 1 (- next now)) nil #'ladybird--keepalive)))))

(defun ladybird--probe (conn)
  "Ping CONN and drop its connection if the server stays silent.
A connection has one probe at a time."
  (unless (ladybird--conn-ping-timer conn)
    (let ((sent (float-time)))
      (when (ladybird--send conn `((type . "ping")
                                 (id . ,(cl-incf (ladybird--conn-ping-id conn)))))
        (setf (ladybird--conn-ping-timer conn)
              (run-at-time ladybird-ping-timeout nil #'ladybird--probe-timeout
                           conn sent))))))

(defun ladybird--probe-timeout (conn sent)
  "Drop CONN's connection if nothing arrived since the ping at SENT."
  (setf (ladybird--conn-ping-timer conn) nil)
  (let ((process (ladybird--conn-process conn)))
    ;; Emacs waiting on another process leaves the answer unread.
    (when (and (process-live-p process) (< (ladybird--conn-last-read conn) sent))
      (accept-process-output process 0 nil 1))
    (when (and process (eq process (ladybird--conn-process conn))
               (< (ladybird--conn-last-read conn) sent))
      (ladybird--drop conn))))


;;; Control connections

(defun ladybird--control-send (process message)
  "Send the alist MESSAGE as a control record on the control connection PROCESS."
  (process-send-string
   process (ladybird--encode-record
            1 (encode-coding-string (json-serialize message) 'utf-8 t))))

(defun ladybird--control-open (path)
  "Return a control connection to the server on the Unix socket PATH.
It is a process that has sent its `control_hello'; the first message
`ladybird--control-read' returns of it is the server's answer to that.
A control connection leaves the server's client in place.  Signal an
error if nothing accepts the connection."
  (let ((process (make-network-process
                  :name "ladybird control" :buffer nil :family 'local
                  :service path :coding 'binary :noquery t
                  :filter (lambda (process chunk)
                            (process-put process :ladybird-input
                                         (concat (process-get process :ladybird-input)
                                                 chunk))))))
    (condition-case err
        (ladybird--control-send
         process `((type . "control_hello") (protocol . ,ladybird--protocol)
                   (client . ,(format "ladybird %s" ladybird-version))))
      (error (delete-process process)
             (signal (car err) (cdr err))))
    process))

(defun ladybird--control-take (process)
  "Return the next message the control connection PROCESS has read, or nil.
The message is an alist, see `ladybird--parse-json'."
  (let* ((input (or (process-get process :ladybird-input) ""))
         (end (and (>= (length input) 4)
                   (+ 4 (aref input 0) (ash (aref input 1) 8)
                      (ash (aref input 2) 16) (ash (aref input 3) 24)))))
    (when (and end (>= (length input) end))
      (process-put process :ladybird-input (substring input end))
      (ladybird--parse-json
       (decode-coding-string (substring input 5 end) 'utf-8)))))

(defun ladybird--control-read (process)
  "Return the next message of the control connection PROCESS, or nil.
Nil is for a connection that ended, and for one that sent no message
for `ladybird-connect-timeout' seconds."
  (let ((deadline (+ (float-time) ladybird-connect-timeout))
        message)
    (while (and (not (setq message (ladybird--control-take process)))
                (process-live-p process)
                (< (float-time) deadline))
      (accept-process-output process (max 0.01 (- deadline (float-time))) nil t))
    message))


;;; Prompting

(cl-defstruct (ladybird--open-prompt (:constructor ladybird--make-open-prompt)
                                     (:copier nil))
  "A prompt being read."
  key
  answered                    ; non-nil once its request has its answer
  dropped                     ; it sends neither its answer nor its decline
  depth                       ; `minibuffer-depth' while it waits for input
  timer                       ; the pending `ladybird--close-dropped'
  done)                       ; non-nil once FUNCTION has returned

(defvar ladybird--prompts nil
  "The `ladybird--open-prompt's being read, innermost first.")

(defvar ladybird--queued-prompts nil
  "Prompts not yet opened: a list of (KEY FUNCTION ON-QUIT).")

(defun ladybird--find-prompt (key)
  "Return the innermost prompt being read with KEY, or nil."
  (seq-find (lambda (prompt) (equal (ladybird--open-prompt-key prompt) key))
            ladybird--prompts))

(defun ladybird--call-prompt (function &optional on-quit key)
  "Call FUNCTION, which prompts and answers a request of the server.
ON-QUIT sends the answer that declines.  It is called when FUNCTION
ends without `ladybird--note-answer' for KEY, however it ends: by a
quit, an error or any other exit from the prompt.  The page that asked
waits for the answer.  KEY names the prompt for
`ladybird--cancel-prompt-later', which ends it without an answer; a KEY
that is a list starting with a connection ends so when that connection
closes for good, is taken over or is welcomed again after a redial, see
`ladybird--cancel-conn-prompts'.
FUNCTION waits for input in a minibuffer of its own, unless it says
otherwise with `ladybird--prompt-reads-keys'; it runs with
`use-dialog-box' nil."
  (let* ((prompt (ladybird--make-open-prompt
                  :key key :depth (1+ (minibuffer-depth))))
         (ladybird--prompts (cons prompt ladybird--prompts))
         (cancelled nil))
    (unwind-protect
        (condition-case err
            (when (eq (catch prompt
                        ;; A dialog box of the toolkit cannot be closed from
                        ;; a timer.
                        (let ((use-dialog-box nil))
                          (funcall function))
                        nil)
                      'cancelled)
              (setq cancelled t))
          (quit nil)
          (error (message "ladybird: a prompt failed: %S" err)))
      (setf (ladybird--open-prompt-done prompt) t)
      (unless (or cancelled (ladybird--open-prompt-answered prompt)
                  (ladybird--open-prompt-dropped prompt) (null on-quit))
        (condition-case err
            (funcall on-quit)
          (error (message "ladybird: declining a request: %S" err))))
      (when-let* ((timer (ladybird--open-prompt-timer prompt)))
        (cancel-timer timer))
      ;; A dropped prompt left open around this one closes now.
      (when-let* ((outer (cadr ladybird--prompts))
                  ((ladybird--open-prompt-dropped outer)))
        (ladybird--close-later outer 0)))))

(defun ladybird--prompt-reads-keys ()
  "Say that the prompt being read waits for keys outside the minibuffer."
  (when ladybird--prompts
    (setf (ladybird--open-prompt-depth (car ladybird--prompts))
          (minibuffer-depth))))

(defun ladybird--note-answer (key)
  "Note that the request of the prompt KEY has its answer.
Return nil if the answer is not to be sent: the prompt being read with
KEY is dropped."
  (let ((prompt (ladybird--find-prompt key)))
    (when prompt
      (setf (ladybird--open-prompt-answered prompt) t))
    (not (and prompt (ladybird--open-prompt-dropped prompt)))))

(defun ladybird--minibuffer-busy-p ()
  "Return non-nil if a prompt cannot use the minibuffer now."
  (and (> (minibuffer-depth) 0) (not enable-recursive-minibuffers)))

(defun ladybird--run-prompt (entry)
  "Open the queued prompt ENTRY, or wait while the minibuffer is in use."
  (when (memq entry ladybird--queued-prompts)
    (if (ladybird--minibuffer-busy-p)
        (run-at-time 0.2 nil #'ladybird--run-prompt entry)
      (setq ladybird--queued-prompts (delq entry ladybird--queued-prompts))
      (pcase-let ((`(,key ,function ,on-quit) entry))
        (ladybird--call-prompt function on-quit key)))))

(defun ladybird--later (function &optional on-quit key)
  "Call FUNCTION, which prompts, from a timer; see `ladybird--call-prompt'.
A prompt inside the process filter would hold up the records after it,
and a quit out of it would drop them.  While the minibuffer is in use
the prompt waits for it.  ON-QUIT declines the request; KEY names the
prompt for `ladybird--cancel-prompt-later'."
  (let ((entry (list key function on-quit)))
    (setq ladybird--queued-prompts
          (nconc ladybird--queued-prompts (list entry)))
    (run-at-time 0 nil #'ladybird--run-prompt entry)))

(defun ladybird--close-later (prompt delay)
  "Close PROMPT, a `ladybird--open-prompt', from a timer in DELAY seconds.
A prompt has one such timer at a time."
  (unless (ladybird--open-prompt-timer prompt)
    (setf (ladybird--open-prompt-timer prompt)
          (run-at-time delay nil #'ladybird--close-dropped prompt))))

(defun ladybird--close-dropped (prompt)
  "Close PROMPT, a `ladybird--open-prompt', if it is the innermost.
While a minibuffer that it did not open is in use inside it, such as one
of a command the user runs there, it waits for that one."
  (setf (ladybird--open-prompt-timer prompt) nil)
  (when (and (eq prompt (car ladybird--prompts))
             (not (ladybird--open-prompt-done prompt)))
    (if (> (minibuffer-depth) (ladybird--open-prompt-depth prompt))
        (ladybird--close-later prompt 0.2)
      (throw prompt 'cancelled))))

(defun ladybird--drop-prompts (predicate)
  "End the prompts whose key satisfies PREDICATE without an answer.
Those waiting to be opened are forgotten, and those being read are
dropped: they send neither their answer nor the one that declines.  The
innermost of them closes from a timer, and one around another prompt
closes when that one ends."
  (setq ladybird--queued-prompts
        (seq-remove (lambda (entry) (funcall predicate (car entry)))
                    ladybird--queued-prompts))
  (dolist (prompt ladybird--prompts)
    (when (funcall predicate (ladybird--open-prompt-key prompt))
      (setf (ladybird--open-prompt-dropped prompt) t)))
  (when-let* ((innermost (car ladybird--prompts))
              ((ladybird--open-prompt-dropped innermost)))
    (ladybird--close-later innermost 0)))

(defun ladybird--cancel-prompt-later (key)
  "End the prompt named KEY without an answer, see `ladybird--drop-prompts'.
The process filter cannot leave the prompt it interrupts: the prompt
closes from a timer."
  (when key
    (ladybird--drop-prompts (lambda (other) (equal other key)))))

(defun ladybird--cancel-conn-prompts (conn)
  "End the prompts for the requests of CONN without an answer.
These are the prompts whose key is a list that starts with CONN, see
`ladybird--drop-prompts'."
  (ladybird--drop-prompts (lambda (key) (eq (car-safe key) conn))))

(defun ladybird-conn-unload-function ()
  "Close every connection and stop the keepalive, for `unload-feature'.
While a prompt of ladybird is being read this is a `user-error'."
  (when ladybird--prompts
    (user-error "Cannot unload ladybird-conn while one of its prompts is open"))
  (mapc #'ladybird--disconnect ladybird--conns)
  (when (timerp ladybird--keepalive-timer)
    (cancel-timer ladybird--keepalive-timer))
  (setq ladybird--keepalive-timer nil)
  ;; Go on with the standard unloading.
  nil)

(provide 'ladybird-conn)

;;; ladybird-conn.el ends here
