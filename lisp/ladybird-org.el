;;; ladybird-org.el --- Ladybird pages in Org -*- lexical-binding: t; -*-

;; Copyright (c) 2026 Daniel Kraus <daniel@kraus.my>

;; Author: Daniel Kraus <daniel@kraus.my>
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is NOT part of GNU Emacs.

;;; Commentary:

;; Makes `org-store-link' in a page buffer store the page's URL with its
;; title as the description.  The link is an ordinary one, which Org
;; opens with `browse-url'.  `org-capture' there has the page's selection
;; as the initial text, %i in a template, and
;; `ladybird-org-insert-screenshot' attaches a picture of a page to an
;; entry.
;;
;; Enable it with
;;
;;    (with-eval-after-load 'org (require 'ladybird-org))

;;; Code:

(require 'ol)
(require 'ladybird)

(declare-function org-attach-attach "org-attach" (file &optional visit-dir method))
(declare-function org-attach-dir "org-attach" (&optional create-if-not-exists-p no-fs-check))
(declare-function org-capture "org-capture" (&optional goto keys))
(defvar org-capture-initial)

(defun ladybird-org-store-link (&optional _interactive)
  "Store a link to the page of the current page buffer."
  (when (derived-mode-p 'ladybird-mode)
    (let ((url (or (ladybird--url) (user-error "This page has no URL")))
          (title (ladybird--clean (alist-get 'title ladybird--state))))
      (org-link-store-props
       :type (url-type (url-generic-parse-url url))
       :link url
       :description (if (string-empty-p title) url title)))))

(org-link-set-parameters "ladybird" :store #'ladybird-org-store-link)

(defun ladybird-org--selection ()
  "Return the selected text of the current page buffer, or nil without any.
A failure is reported in the echo area."
  (condition-case err
      (let ((text (progn
                    (ladybird--check-view)
                    (ladybird--wait
                     (lambda (callback)
                       (ladybird--request-value "request_selection" nil 'text callback))
                     1))))
        (unless (string-empty-p text)
          text))
    (error
     (message "ladybird: no selection: %s" (error-message-string err))
     nil)))

(defun ladybird-org-capture (&optional goto keys)
  "Run `org-capture' with the page's selection as the initial text.
A template has it as %i.  GOTO and KEYS are those of `org-capture'."
  (interactive "P" ladybird-mode)
  (require 'org-capture)
  ;; With a plain prefix argument nothing is captured.
  (let ((org-capture-initial (unless (consp goto) (ladybird-org--selection))))
    (org-capture goto keys)))

(define-key ladybird-mode-map [remap org-capture] #'ladybird-org-capture)

(defun ladybird-org-insert-screenshot (kind &optional selector)
  "Insert a screenshot of a page at point as an attachment of the Org entry.
The page is the one used last.  KIND and SELECTOR are those of
`ladybird-screenshot'.  The picture is attached, linked and shown once
the server has taken it."
  (interactive (progn
                 (ladybird--target-buffer t)
                 (ladybird--with-history-unless (ladybird--target-private-p)
                   (ladybird--read-screenshot-kind)))
               org-mode)
  (barf-if-buffer-read-only)
  (require 'org-attach)
  (let ((conn (buffer-local-value 'ladybird--conn (ladybird--target-buffer t)))
        (marker (progn
                  ;; What Org asks or refuses comes before the screenshot.
                  (org-attach-dir 'get-create)
                  (point-marker))))
    (ladybird-screenshot
     nil kind
     (lambda (path error)
       (if error
           (message "ladybird: %s" error)
         ;; From a timer, as the file can be on another machine.
         (run-at-time 0 nil #'ladybird-org--insert-screenshot marker conn path)))
     selector)))

(defun ladybird-org--insert-screenshot (marker conn path)
  "Attach the file PATH of CONN's server at MARKER and link it there.
The server's file is deleted then."
  (let ((file (ladybird--server-file conn path))
        (buffer (marker-buffer marker)))
    (if (not (and file (buffer-live-p buffer)))
        (ladybird--recv-screenshot-saved conn `((path . ,path)))
      (let* ((directory (make-temp-file "ladybird-" t))
             (name (format-time-string "ladybird-%Y%m%d-%H%M%S-%3N.png"))
             (copy (expand-file-name name directory)))
        (unwind-protect
            (with-current-buffer buffer
              (save-excursion
                (copy-file file copy)
                (goto-char marker)
                (org-attach-attach copy nil 'mv)
                (insert (org-link-make-string (concat "attachment:" name)))
                (org-link-preview-region nil nil marker (point))
                (delete-file file)))
          (set-marker marker nil)
          (delete-directory directory t))))))

(defun ladybird-org-unload-function ()
  "Take the link type and the key back, for `unload-feature'."
  (setq org-link-parameters (assoc-delete-all "ladybird" org-link-parameters))
  (define-key ladybird-mode-map [remap org-capture] nil t)
  nil)

(provide 'ladybird-org)
;;; ladybird-org.el ends here
