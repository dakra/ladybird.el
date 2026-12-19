;;; ladybird-install.el --- Install and update the ladybird server -*- lexical-binding: t; -*-

;; Author: Daniel Kraus <daniel@kraus.my>
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `ladybird-install' installs the release of the server, zweipunkt, that
;; this package is made for, and the native module when it is missing.
;; `ladybird-update' looks for a newer release of the server.  Each version
;; has a directory of its own, see `ladybird--server-directory'.

;;; Code:

(require 'subr-x)
(require 'ladybird-conn)
(require 'ladybird-module-load)

(declare-function ladybird-stop-server "ladybird" (&optional ask))

(defconst ladybird--wanted-server-version "0.1.0"
  "Version of the server this package is made for.
`ladybird-install' installs it, and an older server that Emacs connects
to is reported.")

(defvar ladybird--server-releases-url
  "https://github.com/dakra/zweipunkt/releases/"
  "URL of the releases of the server.")

(defvar ladybird--old-servers-reported nil
  "Older servers reported by this Emacs, a list of (HOST-LABEL VERSION).")

(defun ladybird--server-platform ()
  "Return the platform of this Emacs as releases of the server name it, or nil.
Nil means that releases have no server for it."
  (cdr (assoc (ladybird--module-platform)
              '(("aarch64-macos" . "macos-arm64")
                ("x86_64-linux" . "linux-x86_64")))))

(defun ladybird--server-platform-or-error ()
  "Return `ladybird--server-platform', or signal a `user-error' without one."
  (or (ladybird--server-platform)
      (user-error "There is no release of zweipunkt for %s; it has to be built \
from source" system-configuration)))

(defun ladybird--server-installable-p ()
  "Return non-nil if an installed server would be the local one.
That takes a release for this platform and no `ladybird-program'."
  (and (null ladybird-program) (ladybird--server-platform)))

(defun ladybird--run-to-install (program &rest arguments)
  "Run PROGRAM with ARGUMENTS and signal an error with its output if it fails."
  (with-temp-buffer
    (unless (eql 0 (apply #'call-process program nil t nil arguments))
      (error "%s failed: %s" (file-name-nondirectory program)
             (string-trim (buffer-string))))))

(defun ladybird--unpack-server (version)
  "Download VERSION of the server and unpack it into its directory.
It gets there only after its program has run."
  (let ((directory (expand-file-name version (ladybird--server-directory))))
    (when (file-exists-p directory)
      (user-error "%s has no program; delete it and try again" directory))
    (let* ((name (format "zweipunkt-%s-%s" version
                         (ladybird--server-platform-or-error)))
           (archive (concat name ".tar.xz"))
           (contents (ladybird--fetch-release-file
                      (format "%sdownload/v%s/" ladybird--server-releases-url
                              version)
                      archive))
           (parent (file-name-directory directory))
           (new (progn
                  ;; The server keeps its profiles there too.
                  (with-file-modes #o700
                    (make-directory parent t))
                  (file-name-as-directory
                   (make-temp-file (concat parent "new-") t)))))
      (unwind-protect
          (let ((default-directory new)
                (coding-system-for-write 'binary))
            (write-region contents nil (concat new archive) nil 'silent)
            (ladybird--run-to-install "tar" "-xf" (concat new archive) "-C" new)
            (ladybird--run-to-install (concat new name "/bin/zweipunkt") "--version")
            (condition-case err
                (rename-file (concat new name) directory)
              ;; Another Emacs or an agent may have installed it meanwhile.
              (file-error
               (unless (file-executable-p (ladybird--installed-program version))
                 (signal (car err) (cdr err))))))
        (delete-directory new t)))))

(defun ladybird--delete-killed-installations ()
  "Delete what installations left that were killed while they unpacked.
One that runs needs its directory for seconds, so those older than an
hour are deleted."
  (let ((parent (ladybird--server-directory)))
    (when (file-directory-p parent)
      (dolist (directory (directory-files parent t "\\`new-"))
        (when (time-less-p 3600 (time-since (file-attribute-modification-time
                                             (file-attributes directory))))
          (ignore-errors
            (delete-directory directory t)))))))

(defun ladybird--install-server (version)
  "Install VERSION of the server unless it or a newer one is installed.
Then do as `ladybird--retire-servers' does."
  (ladybird--delete-killed-installations)
  (let* ((installed (car (ladybird--installed-servers)))
         (new (or (null installed) (version< installed version))))
    (when new
      (message "ladybird: downloading zweipunkt %s..." version)
      (ladybird--unpack-server version))
    (message "ladybird: zweipunkt %s is installed%s in %s%s"
             (if new version installed)
             (if new "" " already")
             (abbreviate-file-name (ladybird--server-directory))
             (if ladybird-program
                 (format "; `ladybird-program' is %s, which runs instead"
                         ladybird-program)
               "")))
  (ladybird--retire-servers))

(defun ladybird--socket-server-version (socket)
  "Return the version of the server on SOCKET, or nil if it does not tell."
  (let ((control (ladybird--control-open socket)))
    (unwind-protect
        (ladybird--welcome-version (ladybird--control-read control))
      (delete-process control))))

(defun ladybird--server-in-use-p ()
  "Return non-nil if a server on this machine may run from an installed version.
That is one on the default socket or one this Emacs is connected to."
  (or (ladybird--socket-live-p (ladybird-default-socket))
      (seq-some (lambda (conn)
                  (and (not (eq (ladybird--conn-state conn) 'closed))
                       (memq (plist-get (ladybird--conn-dialed conn) :kind)
                             '(local unix))))
                ladybird--conns)))

(defun ladybird--retire-servers ()
  "Offer to stop an older server and to delete the older versions.
The server is the one on the default socket.  A server whose files are
gone crashes with the next page, so nothing is deleted while
`ladybird--server-in-use-p'.  With `ladybird-program' set, and in batch
Emacs, this does nothing."
  (unless (or noninteractive ladybird-program)
    (let ((socket (ladybird-default-socket))
          (versions (ladybird--installed-servers)))
      ;; Keys typed during a download are no answers.  With none left to
      ;; read, `input-pending-p' fetches those the window system has.
      (dotimes (_ 2)
        (when (input-pending-p)
          (discard-input)))
      (when-let* (((ladybird--socket-live-p socket))
                  (running (ladybird--socket-server-version socket))
                  ((version< running (car versions))))
        (ladybird-stop-server t))
      (when (and (cdr versions)
                 (not (ladybird--server-in-use-p))
                 (y-or-n-p (format "Delete zweipunkt %s (a server still \
running from there, as of another Emacs or an agent, crashes)? "
                                   (string-join (cdr versions) ", "))))
        (dolist (version (cdr versions))
          (delete-directory (expand-file-name version (ladybird--server-directory))
                            t))))))

(defun ladybird--welcome-version (welcome)
  "Return the version of zweipunkt that WELCOME names, or nil."
  (let ((server (alist-get 'server welcome)))
    (and (stringp server)
         (string-match "\\`zweipunkt \\([0-9]+\\(?:\\.[0-9]+\\)*\\)\\(?: \\|\\'\\)"
                       server)
         (match-string 1 server))))

(defun ladybird--check-server-version (conn welcome)
  "Report, once, that the server of CONN that sent WELCOME is too old.
It is when it is older than `ladybird--wanted-server-version'.  For a
server that `ladybird-install' can replace this offers to do that.
Batch Emacs reports nothing."
  (let* ((version (ladybird--welcome-version welcome))
         (server (list (ladybird--conn-host conn) version))
         (endpoint (ladybird--conn-dialed conn)))
    (when (and version
               (not noninteractive)
               (version< version ladybird--wanted-server-version)
               (not (member server ladybird--old-servers-reported)))
      (push server ladybird--old-servers-reported)
      (run-with-idle-timer
       0.5 nil #'ladybird--report-old-server
       (format "%s runs zweipunkt %s, older than the %s this package is made for"
               (ladybird--conn-name conn) version ladybird--wanted-server-version)
       (and (ladybird--server-installable-p)
            (or (equal endpoint '(:kind local))
                (and (eq (plist-get endpoint :kind) 'unix)
                     (equal (plist-get endpoint :path)
                            (ladybird-default-socket)))))))))

(defun ladybird--report-old-server (text offer)
  "Show TEXT, which says that a server is too old; with OFFER, offer an update.
The update can stop the server, so this waits for the command that
connected to it, which may be reading a URL in the minibuffer."
  (cond ((> (minibuffer-depth) 0)
         ;; An idle timer made while Emacs is idle runs at once.
         (run-at-time 1 nil #'run-with-idle-timer
                      0.5 nil #'ladybird--report-old-server text offer))
        (offer
         (ladybird--later
          (lambda ()
            (when (y-or-n-p (concat text ".  Update it? "))
              (condition-case err
                  (with-local-quit (ladybird-install))
                (error (message "ladybird: %s" (error-message-string err))))))))
        (t (message "ladybird: %s" text))))

;;;###autoload
(defun ladybird-install ()
  "Install what this package needs on this machine: the module and the server.
The native module is installed when it is missing or too old, as
`ladybird-module-auto-install' says.  The server is the release of
zweipunkt that this package is made for, downloaded from GitHub; with it
or a newer one installed nothing is downloaded.  It goes into a
directory named after its version, in ~/Library/Application
Support/zweipunkt on macOS and in zweipunkt in XDG_DATA_HOME, by default
~/.local/share, elsewhere.  It is the local server from then on, unless
`ladybird-program' names another.

When an older server runs on the default socket, this asks whether to
stop it, which closes its pages; until it stops it stays in use.  With
no server there, and Emacs connected to none on this machine, it asks
whether to delete the older versions.  With `ladybird-program' set it
asks neither."
  (interactive)
  (ladybird-load-module t)
  (ladybird--install-server ladybird--wanted-server-version))

;;;###autoload
(defun ladybird-update ()
  "Look for a newer release of the server on GitHub and offer to install it.
It is installed as `ladybird-install' does."
  (interactive)
  (let* ((platform (ladybird--server-platform-or-error))
         (sums (ladybird--fetch (concat ladybird--server-releases-url
                                        "latest/download/SHA256SUMS")))
         (version (if (string-match
                       (format "  zweipunkt-\\([0-9.]+\\)-%s\\.tar\\.xz$" platform)
                       sums)
                      (match-string 1 sums)
                    (user-error "The newest release has no zweipunkt for %s"
                                platform)))
         (installed (car (ladybird--installed-servers))))
    (cond ((and installed (version<= version installed))
           (message "ladybird: zweipunkt %s is installed, and no release is newer"
                    installed)
           (ladybird--retire-servers))
          ((y-or-n-p (format "Version %s of zweipunkt is released%s.  Install it? "
                             version
                             (if installed
                                 (format ", %s is installed" installed)
                               "")))
           (ladybird--install-server version)))))

(provide 'ladybird-install)

;;; ladybird-install.el ends here
