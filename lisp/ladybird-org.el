;;; ladybird-org.el --- Org links to Ladybird pages -*- lexical-binding: t; -*-

;; Copyright (c) 2026 Daniel Kraus <daniel@kraus.my>

;; Author: Daniel Kraus <daniel@kraus.my>
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is NOT part of GNU Emacs.

;;; Commentary:

;; Makes `org-store-link' in a page buffer store the page's URL with its
;; title as the description.  The link is an ordinary one, which Org
;; opens with `browse-url'.
;;
;; Enable it with
;;
;;    (with-eval-after-load 'org (require 'ladybird-org))

;;; Code:

(require 'ol)
(require 'ladybird)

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

(defun ladybird-org-unload-function ()
  "Take the link type from Org, for `unload-feature'."
  (setq org-link-parameters (assoc-delete-all "ladybird" org-link-parameters))
  nil)

(provide 'ladybird-org)
;;; ladybird-org.el ends here
