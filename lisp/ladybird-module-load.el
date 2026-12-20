;;; ladybird-module-load.el --- Install and load the ladybird native module -*- lexical-binding: t; -*-

;; Author: Daniel Kraus <daniel@kraus.my>
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Locates and loads `ladybird-module', the native module that parses the
;; ladybird byte stream and paints frames into Emacs canvas images.
;;
;; `ladybird-load-module' reads the version sidecar `ladybird-module.version'
;; next to the module before mapping the module, so a module older than
;; `ladybird--minimum-module-version' is never loaded.
;;
;; `ladybird-download-module' installs the module from the release of that
;; version on GitHub, `ladybird-build-module' builds it with Zig 0.17.  The
;; commands that need the module offer both when it is missing or too old.

;;; Code:

(declare-function ladybird-module-version "ladybird-module")

(defcustom ladybird-module-directory nil
  "Directory holding the ladybird native module.
When nil, the module is looked for in the directory of this file and in
its parent directory."
  :type '(choice (const :tag "Package directory" nil)
                 (directory :tag "Custom directory"))
  :group 'ladybird)

(defcustom ladybird-module-auto-install 'ask
  "How a command installs the native module when it is missing or too old.
`ask' asks whether to download or to build it, which batch Emacs does
not.  `download' is \\[ladybird-download-module], `build' is
\\[ladybird-build-module], and nil installs nothing.  Loading the package
never installs the module."
  :type '(choice (const :tag "Ask" ask)
                 (const :tag "Download it" download)
                 (const :tag "Build it with Zig" build)
                 (const :tag "Do nothing" nil))
  :group 'ladybird)

(defconst ladybird--minimum-module-version "0.2.0"
  "Oldest native module version this Elisp code works with.
A release of that version has the module to download.")

(defvar ladybird--module-release-url
  "https://github.com/dakra/ladybird.el/releases/download/v%s/"
  "Format of the URL of the directory with the files of a release.")

(define-error 'ladybird-module-error "Ladybird module error")

(defconst ladybird--module-load-directory
  (file-name-directory (or load-file-name buffer-file-name default-directory))
  "Directory this file was loaded from.")

(defun ladybird--module-file-name ()
  "Return the file name of the native module without its directory."
  (concat "ladybird-module" module-file-suffix))

(defun ladybird--module-lisp-directory ()
  "Return the directory of this file."
  (or (and-let* ((library (locate-library "ladybird-module-load")))
        (file-name-directory library))
      ladybird--module-load-directory))

(defun ladybird--module-locate (name)
  "Return the directory of this file or its parent, whichever has NAME, or nil."
  (let ((lisp-dir (ladybird--module-lisp-directory)))
    (seq-find (lambda (dir) (file-exists-p (expand-file-name name dir)))
              (list lisp-dir
                    (file-name-directory (directory-file-name lisp-dir))))))

(defun ladybird--module-directory ()
  "Return the directory of the native module.
This is `ladybird-module-directory' if set.  Otherwise it is the directory
of this file or its parent, whichever contains the module, else its
source, and the directory of this file when neither does."
  (if ladybird-module-directory
      (file-name-as-directory (expand-file-name ladybird-module-directory))
    (or (ladybird--module-locate (ladybird--module-file-name))
        (ladybird--module-locate "build.zig")
        (ladybird--module-lisp-directory))))

(defun ladybird--module-sidecar-version (dir)
  "Return the module version recorded in the sidecar file in DIR, or nil."
  (let ((file (expand-file-name "ladybird-module.version" dir)))
    (when (file-readable-p file)
      (let ((version (with-temp-buffer
                       (insert-file-contents file)
                       (string-trim (buffer-string)))))
        (and (not (string-empty-p version)) version)))))

(defun ladybird--module-version-ok-p (version)
  "Return non-nil if VERSION is a version string the Lisp code works with.
A string that is no version is not."
  (condition-case nil
      (not (version< version ladybird--minimum-module-version))
    (error nil)))

(defun ladybird--module-problem (dir)
  "Return why the native module in DIR cannot be loaded, or nil."
  (let ((file (expand-file-name (ladybird--module-file-name) dir))
        (version (ladybird--module-sidecar-version dir)))
    (cond
     ((not (file-exists-p file))
      (format "Native module %s not found" file))
     ((and version (not (ladybird--module-version-ok-p version)))
      (format "The native module in %s has version %s, and %s or later is needed"
              dir version ladybird--minimum-module-version)))))

(defun ladybird--module-platform ()
  "Return the platform of this Emacs as releases name it, or nil.
Nil means that releases have no module for it."
  (let ((architecture (pcase (car (split-string system-configuration "-"))
                        ((or "x86_64" "amd64") "x86_64")
                        ((or "aarch64" "arm64") "aarch64")))
        (system (pcase system-type
                  ('darwin "macos")
                  ('gnu/linux (unless (string-match-p "musl\\|android" system-configuration)
                                "linux")))))
    (and architecture system (concat architecture "-" system))))

(defun ladybird--fetch (url)
  "Return the contents of the file at URL, a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((coding-system-for-read 'binary))
      (url-insert-file-contents url))
    (buffer-string)))

(defun ladybird--fetch-release-file (release name)
  "Return the contents of the file NAME of a release.
RELEASE is the URL of the directory with its files.  Signal an error
unless the file has the checksum that SHA256SUMS there has for it."
  (let ((sums (ladybird--fetch (concat release "SHA256SUMS")))
        (contents (ladybird--fetch (concat release name))))
    (unless (string-match-p (format "^%s [ *]%s$" (secure-hash 'sha256 contents)
                                    (regexp-quote name))
                            sums)
      (error "The checksum of %s is not that of the release" name))
    contents))

(defun ladybird--download-module (dir)
  "Download the native module for this platform into DIR."
  (let* ((platform (or (ladybird--module-platform)
                       (error "There is no native module for %s to download"
                              system-configuration)))
         (asset (concat "ladybird-module-" platform module-file-suffix))
         (module (ladybird--fetch-release-file
                  (format ladybird--module-release-url
                          ladybird--minimum-module-version)
                  asset))
         (file (expand-file-name (ladybird--module-file-name) dir))
         (sidecar (expand-file-name "ladybird-module.version" dir))
         (new (concat file ".new")))
    (make-directory dir t)
    (let ((coding-system-for-write 'binary))
      (write-region module nil new nil 'silent))
    ;; An Emacs that has the old module loaded keeps its file, and
    ;; without a sidecar no version is wrong in between.
    (when (file-exists-p sidecar)
      (delete-file sidecar))
    (rename-file new file t)
    (write-region (concat ladybird--minimum-module-version "\n") nil sidecar
                  nil 'silent)))

(defun ladybird--build-module (dir)
  "Build the native module from its source and put it into DIR."
  (let ((default-directory
         (or (ladybird--module-locate "build.zig")
             (error "The source of the native module is not installed")))
        (buffer (get-buffer-create "*ladybird-module-build*")))
    (with-current-buffer buffer
      (erase-buffer))
    (unless (eql 0 (call-process "zig" nil buffer nil "build"
                                 "--prefix" (expand-file-name dir)
                                 "-Doptimize=ReleaseFast" "-Dcpu=baseline"))
      (display-buffer buffer)
      (error "The build of the native module failed"))))

(defun ladybird--install-module (how)
  "Install the native module as HOW, `download' or `build', says."
  (let ((dir (ladybird--module-directory)))
    (message "ladybird: %s the native module..."
             (if (eq how 'build) "building" "downloading"))
    (if (eq how 'build)
        (ladybird--build-module dir)
      (ladybird--download-module dir))
    (message "ladybird: the native module is in %s" (abbreviate-file-name dir))))

(defun ladybird--module-installers ()
  "Return the commands that can install the native module here.
They are elements (HOW . COMMAND) with the HOW of `ladybird--install-module'."
  `(,@(and (ladybird--module-platform)
           '((download . ladybird-download-module)))
    ,@(and (ladybird--module-locate "build.zig")
           '((build . ladybird-build-module)))))

(defun ladybird--ask-install-module (problem)
  "Ask how to install the native module, which PROBLEM keeps from loading.
Return `download', `build' or nil, without asking when neither can work."
  (when-let* ((installers (ladybird--module-installers)))
    (pcase (car (read-multiple-choice
                 (concat problem ".  Install the module?")
                 `(,@(and (assq 'download installers)
                          `((?d "download"
                                ,(concat "Download it from "
                                         (format ladybird--module-release-url
                                                 ladybird--minimum-module-version)))))
                   ,@(and (assq 'build installers)
                          '((?b "build" "Build it from source, which needs Zig 0.17")))
                   (?n "no" "Do nothing"))))
      (?d 'download)
      (?b 'build))))

(defun ladybird-load-module (&optional install)
  "Load the ladybird native module unless it is loaded.
With INSTALL non-nil, install one that is missing or too old first, as
`ladybird-module-auto-install' says.
Return non-nil if a module the Lisp code works with is loaded
afterwards.  A missing module, one whose version is malformed or older
than `ladybird--minimum-module-version', and one that fails to load
produce a warning and nil."
  (if (featurep 'ladybird-module)
      (ladybird--module-version-ok-p (ladybird-module-version))
    (condition-case err
        (progn
          (unless (fboundp 'module-load)
            (error "This Emacs does not support dynamic modules"))
          (when-let* ((problem (and install
                                    (ladybird--module-problem (ladybird--module-directory))))
                      (how (if (eq ladybird-module-auto-install 'ask)
                               (and (not noninteractive)
                                    (ladybird--ask-install-module problem))
                             ladybird-module-auto-install)))
            (ladybird--install-module how))
          (let ((dir (ladybird--module-directory)))
            (when-let* ((problem (ladybird--module-problem dir)))
              (error "%s%s" problem
                     (if-let* ((installers (ladybird--module-installers)))
                         (format "; %s installs it"
                                 (mapconcat (lambda (installer)
                                              (substitute-command-keys
                                               (format "\\[%s]" (cdr installer))))
                                            installers " or "))
                       "")))
            (module-load (expand-file-name (ladybird--module-file-name) dir)))
          (or (ladybird--module-version-ok-p (ladybird-module-version))
              (error "Loaded native module version %S is older than required %s"
                     (ladybird-module-version) ladybird--minimum-module-version)))
      (error
       (display-warning 'ladybird (error-message-string err))
       nil))))

(defun ladybird--install-and-load-module (how)
  "Install the native module as HOW says and load it."
  (let ((loaded (featurep 'ladybird-module)))
    (ladybird--install-module how)
    (if loaded
        (message "ladybird: the new native module is loaded when Emacs starts again")
      (ladybird-load-module))))

;;;###autoload
(defun ladybird-download-module ()
  "Download the native module of this version of the package and load it.
It comes from the release on GitHub and replaces one that is installed."
  (interactive)
  (ladybird--install-and-load-module 'download))

;;;###autoload
(defun ladybird-build-module ()
  "Build the native module with Zig 0.17 and load it.
It replaces one that is installed.  Emacs waits for the build."
  (interactive)
  (ladybird--install-and-load-module 'build))

(provide 'ladybird-module-load)
;;; ladybird-module-load.el ends here
