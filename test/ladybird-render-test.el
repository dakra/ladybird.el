;;; ladybird-render-test.el --- Tests for ladybird.el -*- lexical-binding: t; -*-

;;; Commentary:

;; ERT tests of the page buffers: canvas and sizing, mouse and wheel,
;; keys, page and command mode, dialogs and the other page events.  They use
;; the harness of ladybird-conn-test.el: a pipe process for the connection,
;; a recorder for what is sent, and the fake module.

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'cl-lib)
(require 'map)
(require 'ladybird-conn-test)
(require 'ladybird)

(defvar auth-sources)
(defvar auth-source-do-cache)
(defvar browse-url-secondary-browser-function)

(defvar ladybird-render-test-size nil
  "The size a test's stand-in for `ladybird--desired-size' returns.")

(defmacro ladybird-render-test-with-view (&rest body)
  "Run BODY in a page buffer with view 1 on a ready test connection.
`conn' is the connection and `buffer' the buffer."
  (declare (indent 0) (debug t))
  `(ladybird-test-with-env
     (let* ((ladybird--frame-function #'ladybird--on-frame)
            (ladybird--welcome-function #'ladybird--on-welcome)
            (ladybird--change-function #'ladybird--on-conn-change)
            (ladybird--viewport-function #'ladybird--hello-viewport)
            (ladybird-device-pixel-ratio 1.0)
            (ladybird-initial-mode 'page)
            (ladybird--update-timer nil)
            (ladybird--saved-tracking nil)
            (ladybird--dragging nil)
            (ladybird--queued-prompts nil)
            (ladybird--last-buffer nil)
            (kill-ring nil)
            (kill-ring-yank-pointer nil)
            (interprogram-cut-function nil)
            (interprogram-paste-function nil)
            (conn (ladybird-test-connect))
            (buffer (ladybird--make-view-buffer conn 1 "mock://one")))
       (ignore conn)
       (unwind-protect
           (with-current-buffer buffer
             (setq ladybird-test-sent nil)
             ,@body)
         ;; Killing a page buffer schedules an update.
         (dolist (buffer (ladybird--buffers))
           (kill-buffer buffer))
         (when (timerp ladybird--update-timer)
           (cancel-timer ladybird--update-timer))))))

(defun ladybird-render-test-update ()
  "Run `ladybird--update' now, in place of the update scheduled."
  (when (timerp ladybird--update-timer)
    (cancel-timer ladybird--update-timer))
  (ladybird--update))

(defmacro ladybird-render-test-messages (&rest body)
  "Run BODY and return the messages it showed, oldest first."
  (declare (indent 0) (debug t))
  (let ((messages (make-symbol "messages")))
    `(let ((,messages nil))
       (cl-letf (((symbol-function 'message)
                  (lambda (format &rest args)
                    (when format
                      (push (apply #'format format args) ,messages))
                    nil)))
         ,@body)
       (nreverse ,messages))))

(defmacro ladybird-render-test-prompting (&rest body)
  "Run BODY with prompts opened at once instead of from a timer."
  (declare (indent 0) (debug t))
  `(cl-letf (((symbol-function 'ladybird--later) #'ladybird--call-prompt))
     ,@body))

(defun ladybird-render-test-state (&rest fields)
  "Return a state message for view 1 with the alist FIELDS overriding."
  `((type . "state") (view . 1) ,@fields (url . "mock://one")
    (title . "One") (loading . :false) (can_go_back . :false)
    (can_go_forward . :false) (zoom . 1.0)))

(defun ladybird-render-test-posn (x y &optional window area)
  "Return a mouse position at X, Y of the canvas shown in WINDOW.
AREA is a window area such as `mode-line'; the position is then off
the canvas."
  (list (or window (selected-window)) (or area 1) (cons x y) 0 nil 1
        (cons 0 0) (and (not area) ladybird--canvas) (cons x y)
        (cons 10 10)))

(defun ladybird-render-test-show (&optional dpr)
  "Show the current page buffer and give it a 40 x 30 frame at DPR."
  (set-window-buffer (selected-window) (current-buffer))
  (ladybird-test-receive ladybird--conn
                       (ladybird-test-frame 1 1 40 30 nil 0 t (or dpr 1.0)))
  (setq ladybird-test-sent nil))


;;; C1: buffers, canvas, sizing

(ert-deftest ladybird-render-test-buffer ()
  (ladybird-render-test-with-view
    (should (derived-mode-p 'ladybird-mode))
    (should buffer-read-only)
    (should (equal (buffer-string) " \n"))
    (should-not (get-text-property 1 'display))
    (should (eq (gethash 1 (ladybird--conn-views conn)) buffer))
    (should (equal (buffer-name) "*ladybird: mock://one*"))
    (should (memq #'ladybird--kill kill-buffer-hook))))

(ert-deftest ladybird-render-test-canvas ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-test-frame 1 1 4 3 nil 1 t))
    (let ((first ladybird--canvas))
      (should (equal (ladybird-test-sent)
                     '(((type . "frame_ack") (view . 1) (seq . 1)))))
      (should (eq (get-text-property 1 'display) first))
      (should (eq (plist-get (cdr first) :type) 'canvas))
      (should (symbolp (plist-get (cdr first) :id)))
      (should (equal (list (plist-get (cdr first) :data-width)
                           (plist-get (cdr first) :data-height))
                     '(4 3)))
      (should (equal ladybird--canvas-size '(4 . 3)))
      (should-not (plist-member (cdr first) :scale))
      (should-not (plist-member (cdr first) :transform-smoothing))
      (should (= (ladybird-module-canvas-pixel first 3 2)
                 (ladybird-test-pixel 3 2 1 4 3)))
      ;; A frame of the same size is painted into the same canvas.
      (ladybird-test-receive conn (ladybird-test-frame 2 1 4 3 '(1 1 2 1) 2))
      (should (eq ladybird--canvas first))
      (should (= (ladybird-module-canvas-pixel first 2 1)
                 (ladybird-test-pixel 2 1 2 4 3)))
      ;; A frame of another size gets a new canvas.
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn (ladybird-test-frame 3 1 6 5 nil 3 t 2.0))
      (should-not (eq ladybird--canvas first))
      (should (eq (get-text-property 1 'display) ladybird--canvas))
      (should (equal ladybird--canvas-size '(6 . 5)))
      (should (= ladybird--dpr 2.0))
      (should (= (plist-get (cdr ladybird--canvas) :scale) 0.5))
      (should-not (plist-member (cdr ladybird--canvas) :transform-smoothing))
      (should-not (eq (plist-get (cdr ladybird--canvas) :id)
                      (plist-get (cdr first) :id)))
      (should (= (ladybird-module-canvas-pixel ladybird--canvas 5 4)
                 (ladybird-test-pixel 5 4 3 6 5)))
      (should (equal (ladybird-test-sent)
                     '(((type . "frame_ack") (view . 1) (seq . 3)))))
      ;; Frames that cannot be used are counted.
      (ladybird-test-receive conn (ladybird-test-frame 4 1 9 9 '(0 0 1 1)))
      (should (= ladybird--dropped-frames 1)))))

(ert-deftest ladybird-render-test-frame-unknown-view ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-test-frame 5 77 4 3 nil 1 t))
    (should (equal (ladybird-test-sent)
                   '(((type . "frame_ack") (view . 77) (seq . 5)))))
    (should-not ladybird--canvas)))

(ert-deftest ladybird-render-test-desired-size ()
  (ladybird-render-test-with-view
    (should-not (ladybird--desired-size))
    (save-window-excursion
      (delete-other-windows)
      (let* ((one (selected-window))
             (two (split-window one nil t))
             (three (split-window one 4))
             (ladybird-device-pixel-ratio 2.0))
        (set-window-buffer one buffer)
        (should (equal (ladybird--desired-size)
                       (list (* 2 (window-body-width one t))
                             (* 2 (window-body-height one t))
                             2.0)))
        (set-window-buffer two buffer)
        (set-window-buffer three buffer)
        (should (/= (window-body-height one t) (window-body-height two t)))
        (should (equal (ladybird--desired-size)
                       (list (* 2 (min (window-body-width one t)
                                       (window-body-width two t)
                                       (window-body-width three t)))
                             (* 2 (min (window-body-height one t)
                                       (window-body-height two t)
                                       (window-body-height three t)))
                             2.0)))
        (let ((ladybird-device-pixel-ratio nil))
          (should (= (nth 2 (ladybird--desired-size))
                     (frame-scale-factor))))))))

(ert-deftest ladybird-render-test-sync-viewport ()
  (ladybird-render-test-with-view
    (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
     (save-window-excursion
      (delete-other-windows)
      (ladybird--sync-viewport buffer)
      (should (equal (ladybird-test-sent)
                     '(((type . "set_visibility") (view . 1) (visible)))))
      (setq ladybird-test-sent nil)
      (set-window-buffer (selected-window) buffer)
      (ladybird-render-test-update)
      (should (equal (ladybird-test-sent)
                     `(((type . "set_viewport") (view . 1)
                        (width . ,(window-body-width nil t))
                        (height . ,(window-body-height nil t))
                        (dpr . 1.0))
                       ((type . "set_visibility") (view . 1) (visible . t))
                       ((type . "set_focus") (view . 1) (focused . t)))))
      ;; Nothing changed: nothing is sent.
      (setq ladybird-test-sent nil)
      (ladybird-render-test-update)
      (should-not (ladybird-test-sent))
      ;; A smaller window is a new viewport.
      (split-window nil 5)
      (ladybird-render-test-update)
      (should (equal (ladybird-test-sent)
                     `(((type . "set_viewport") (view . 1)
                        (width . ,(window-body-width nil t))
                        (height . ,(window-body-height nil t))
                        (dpr . 1.0)))))
      (should (timerp (ladybird--schedule-update)))
      (should (eq (ladybird--schedule-update) ladybird--update-timer))))))

(ert-deftest ladybird-render-test-mini-window ()
  ;; A grown mini-window does not resize the page.
  (ladybird-render-test-with-view
    (let ((excess 0))
      (cl-letf (((symbol-function 'ladybird--mini-window-excess)
                 (lambda (_frame) excess))
                ((symbol-function 'ladybird--desired-size)
                 (lambda (&rest _) ladybird-render-test-size)))
        (save-window-excursion
          (set-window-buffer (selected-window) buffer)
          (let ((sizes (lambda ()
                         (mapcar (lambda (m) (list (alist-get 'width m)
                                                   (alist-get 'height m)))
                                 (ladybird-test-sent "set_viewport")))))
            (setq ladybird-render-test-size '(800 600 1.0))
            (ladybird--sync-viewport buffer)
            (should (equal (funcall sizes) '((800 600))))
            ;; The mini-window takes 40 pixels: nothing is sent.
            (setq excess 40
                  ladybird-render-test-size '(800 560 1.0))
            (ladybird--sync-viewport buffer)
            (setq ladybird-render-test-size '(800 580 1.0))
            (ladybird--sync-viewport buffer)
            (should (equal (funcall sizes) '((800 600))))
            (should (equal ladybird--requested-size '(800 600 1.0)))
            ;; It gives them back: still nothing.
            (setq excess 0
                  ladybird-render-test-size '(800 600 1.0))
            (ladybird--sync-viewport buffer)
            (should (equal (funcall sizes) '((800 600))))
            ;; A change larger than what it took, in width, or a gain in
            ;; height is a resize of the window.
            (setq excess 40
                  ladybird-render-test-size '(800 500 1.0))
            (ladybird--sync-viewport buffer)
            (setq ladybird-render-test-size '(700 480 1.0))
            (ladybird--sync-viewport buffer)
            (setq ladybird-render-test-size '(700 520 1.0))
            (ladybird--sync-viewport buffer)
            (should (equal (funcall sizes)
                           '((800 600) (800 500) (700 480) (700 520))))
            ;; So is any change while the mini-window has one line.
            (setq excess 0
                  ladybird-render-test-size '(700 519 1.0))
            (ladybird--sync-viewport buffer)
            (should (equal (car (last (funcall sizes))) '(700 519)))
            ;; Device pixels count at a higher ratio.
            (setq ladybird-render-test-size '(1400 1000 2.0))
            (ladybird--sync-viewport buffer)
            (setq excess 40
                  ladybird-render-test-size '(1400 920 2.0))
            (ladybird--sync-viewport buffer)
            (should (equal (car (last (funcall sizes))) '(1400 1000)))
            (setq ladybird-render-test-size '(1400 918 2.0))
            (ladybird--sync-viewport buffer)
            (should (equal (car (last (funcall sizes))) '(1400 918)))))))))

(ert-deftest ladybird-render-test-mini-window-excess ()
  (should (= (ladybird--mini-window-excess (selected-frame)) 0))
  (let ((mini (minibuffer-window)))
    (cl-letf (((symbol-function 'window-pixel-height)
               (lambda (&optional window)
                 (if (eq window mini) (* 3 (frame-char-height)) 100))))
      (should (= (ladybird--mini-window-excess (selected-frame))
                 (* 2 (frame-char-height)))))))

(ert-deftest ladybird-render-test-connect-command ()
  (ladybird-test-with-env
    (let* ((ladybird--frame-function #'ladybird--on-frame)
           (ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--change-function #'ladybird--on-conn-change)
           (ladybird-device-pixel-ratio 1.0)
           (ladybird--last-buffer nil)
           (messages nil)
           (conn nil))
      (save-window-excursion
        (unwind-protect
            (progn
              ;; The server has two pages: the first is shown.
              (setq conn (ladybird-connect ladybird-test-host))
              (ladybird-test-receive
               conn (ladybird-test-welcome '(((view . 4) (url . "mock://four"))
                                           ((view . 2) (url . "mock://two")))))
              (should (= (length (ladybird--buffers conn)) 2))
              (should (eq (window-buffer) (gethash 2 (ladybird--conn-views conn))))
              (should (eq ladybird--last-buffer (window-buffer)))
              ;; A connection that is ready shows it again.
              (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
              (ladybird-connect ladybird-test-host)
              (should (eq (window-buffer) (gethash 2 (ladybird--conn-views conn))))
              ;; A server without pages is only reported.
              (let ((inhibit-message nil))
                (setq messages
                      (ladybird-render-test-messages
                        (let ((empty (ladybird-connect '("empty" (:kind unix
                                                                :path "/e")))))
                          (ladybird-test-receive empty (ladybird-test-welcome)))))))
          (mapc #'kill-buffer (ladybird--buffers))))
      (should (equal messages
                     '("ladybird: connected to empty, which has no page open"))))))

(ert-deftest ladybird-render-test-state ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-render-test-state))
    (should (equal (buffer-name) "*ladybird: One*"))
    (should (equal (alist-get 'url ladybird--state) "mock://one"))
    (let ((ladybird-buffer-name-format "%h|%u|%t"))
      (ladybird-test-receive conn (ladybird-render-test-state '(title . "")))
      (should (equal (buffer-name) "test|mock://one|mock://one")))
    ;; Another buffer of the same title keeps the name it got.
    (let ((other (ladybird--make-view-buffer conn 2 "mock://two")))
      (ladybird-test-receive conn `((type . "state") (view . 2) (title . "One")
                                  (url . "mock://two")))
      (should (equal (buffer-name other) "*ladybird: One*"))
      (ladybird-test-receive conn (ladybird-render-test-state))
      (should (equal (buffer-name) "*ladybird: One*<2>"))
      (ladybird-test-receive conn (ladybird-render-test-state))
      (should (equal (buffer-name) "*ladybird: One*<2>")))))

(ert-deftest ladybird-render-test-header-line ()
  (ladybird-render-test-with-view
    (ladybird-test-receive
     conn (ladybird-render-test-state '(url . "mock://a%20b") '(loading . t)))
    (should (equal (substring-no-properties (ladybird--header-line))
                   " mock://a%%20b — One [loading]"))
    (should (equal (substring-no-properties (ladybird--mode-line-process))
                   ":Page:Loading"))
    ;; A long URL is cut so that the tags stay in the window.
    (ladybird-test-receive
     conn (ladybird-render-test-state
           `(url . ,(concat "mock://" (make-string 500 ?a))) '(loading . t)))
    (let ((header (ladybird--header-line)))
      (should (string-prefix-p " mock://aaa" header))
      (should (string-suffix-p " [loading]" header))
      (should (<= (string-width header) (window-width))))
    ;; A long title cannot push the URL's scheme and host out of the
    ;; window, nor stand where the URL is read.
    (ladybird-test-receive
     conn (ladybird-render-test-state
           '(url . "https://evil.example/login?next=/a/long/path/of/the/page")
           `(title . ,(concat "https://bank.example/ " (make-string 300 ?x)))
           '(loading . t)))
    (let ((header (substring-no-properties (ladybird--header-line))))
      (should (string-prefix-p " https://evil.example" header))
      (should (string-match-p " — https://bank.example/ x+…? \\[loading\\]\\'"
                              header))
      (should (<= (string-width header) (window-width))))
    ;; A title with line breaks stays on the line.
    (ladybird-test-receive
     conn (ladybird-render-test-state '(title . "two\nlines\there")))
    (should (equal (substring-no-properties (ladybird--header-line))
                   " mock://one — two lines here"))
    (should (equal (ladybird--url-origin "https://user@host.example:8080/p?q#f")
                   "https://user@host.example:8080"))
    (should (equal (ladybird--url-origin "about:blank") "about:"))
    (should (equal (ladybird--url-origin "no scheme") "no scheme"))
    (ladybird-test-receive
     conn (ladybird-render-test-state '(url . "mock://a%20b") '(loading . t)))
    (ladybird-test-receive conn (ladybird-render-test-state))
    (should (equal (substring-no-properties (ladybird--mode-line-process))
                   ":Page"))
    (ladybird-command-mode 1)
    (should (equal (substring-no-properties (ladybird--mode-line-process))
                   ":Command"))
    ;; A click on the tag switches the mode of the clicked window's buffer,
    ;; also when another window is selected.
    (let ((map (get-text-property 0 'local-map (ladybird--mode-line-process))))
      (should (eq (lookup-key map [mode-line mouse-1]) #'ladybird-mode-line-toggle)))
    (save-window-excursion
      (delete-other-windows)
      (set-window-buffer (selected-window) buffer)
      (let ((page (selected-window))
            (other (split-window)))
        (with-temp-buffer
          (set-window-buffer other (current-buffer))
          (select-window other)
          (ladybird-mode-line-toggle `(mouse-1 (,page mode-line (0 . 0) 0)))
          (should (eq (selected-window) other))
          (should-not (buffer-local-value 'ladybird-command-mode buffer))
          (ladybird-mode-line-toggle `(mouse-1 (,page mode-line (0 . 0) 0)))
          (should (buffer-local-value 'ladybird-command-mode buffer)))))
    (ladybird-command-mode -1)
    (ladybird-test-receive conn '((type . "replaced")))
    (should (string-suffix-p " [taken over]" (ladybird--header-line)))
    (ladybird--connect ladybird-test-host #'ignore)
    (should (string-suffix-p " [connecting]" (ladybird--header-line)))
    (ladybird-test-receive conn (ladybird-test-welcome))
    (ladybird--drop conn)
    (should (string-match-p " \\[reconnecting in [01]s\\]\\'"
                            (ladybird--header-line)))))

(ert-deftest ladybird-render-test-mute ()
  (ladybird-render-test-with-view
    (should-error (ladybird-toggle-mute) :type 'user-error)
    (should-not (ladybird-test-sent))
    (setf (alist-get 'features (ladybird--conn-server-info conn)) ["mute"])
    (ladybird-command-mode 1)
    (should (eq (key-binding "m") #'ladybird-toggle-mute))
    (let ((header (lambda (&rest fields)
                    (ladybird-test-receive
                     conn (apply #'ladybird-render-test-state fields))
                    (substring-no-properties (ladybird--header-line))))
          (name "One  mock://one"))
      (should (equal (funcall header '(audible . t)) " mock://one — One [playing]"))
      (should (equal (ladybird-render-test-annotation name) "  [playing]"))
      (should (equal (ladybird-render-test-messages (ladybird-toggle-mute))
                     '("ladybird: page muted")))
      ;; Muted is what the page is, also while it plays or loads.
      (should (equal (funcall header '(audible . t) '(muted . t) '(loading . t))
                     " mock://one — One [muted] [loading]"))
      (should (equal (ladybird-render-test-annotation name) "  [muted]"))
      (should (equal (ladybird-render-test-messages (ladybird-toggle-mute))
                     '("ladybird: page no longer muted")))
      (should (equal (ladybird-test-sent "set_muted")
                     '(((type . "set_muted") (view . 1) (muted . t))
                       ((type . "set_muted") (view . 1) (muted . nil)))))
      (should (equal (funcall header) " mock://one — One")))))

(ert-deftest ladybird-render-test-welcome-views ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-test-frame 1 1 4 3 nil 1 t))
    (ladybird-test-receive conn (ladybird-render-test-state '(url . "mock://now")))
    (let ((canvas ladybird--canvas))
      (ladybird--drop conn)
      (should (eq (ladybird--conn-state conn) 'redialing))
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      ;; The server lists view 7 and no longer has view 1.
      (ladybird-test-receive
       conn (ladybird-test-welcome
             '(((view . 7) (url . "mock://seven") (title . "Seven")
                (loading . :false) (width . 800) (height . 600) (dpr . 1.0)))))
      (let ((seven (gethash 7 (ladybird--conn-views conn))))
        (should (buffer-live-p seven))
        (should-not (eq seven buffer))
        (should (equal (buffer-name seven) "*ladybird: Seven*"))
        (should (eq (buffer-local-value 'ladybird--conn seven) conn))
        (should (= (length (ladybird--buffers conn)) 2)))
      (should-not ladybird--view)
      (should-not (gethash 1 (ladybird--conn-views conn)))
      (let ((create (car (ladybird-test-sent "create_view"))))
        (should (equal (alist-get 'url create) "mock://now"))
        (should (integerp (alist-get 'width create)))
        (should (= (alist-get 'dpr create) 1.0)))
      (should (= (length (ladybird-test-sent "create_view")) 1))
      ;; Every view is told its visibility from a timer the welcome set,
      ;; an undisplayed one that it is hidden.
      (should-not (ladybird-test-sent "set_visibility"))
      (should (timerp ladybird--update-timer))
      (ladybird-render-test-update)
      (should (equal (ladybird-test-sent "set_visibility")
                     '(((type . "set_visibility") (view . 7) (visible)))))
      (ladybird-test-receive conn '((type . "view_created") (view . 8)
                                  (url . "mock://now") (title . "Now")
                                  (width . 80) (height . 25) (dpr . 1.0)))
      (should (= ladybird--view 8))
      (should (eq (gethash 8 (ladybird--conn-views conn)) buffer))
      (should (equal (buffer-name) "*ladybird: Now*"))
      ;; The canvas shows the new view's frames.
      (ladybird-test-receive conn (ladybird-test-frame 1 8 4 3 nil 5 t))
      (should (eq ladybird--canvas canvas))
      (should (= (ladybird-module-canvas-pixel canvas 1 1)
                 (ladybird-test-pixel 1 1 5 4 3)))
      ;; A second welcome that lists both views makes no buffer.
      (ladybird--drop conn)
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive
       conn (ladybird-test-welcome '(((view . 7) (url . "mock://seven"))
                                   ((view . 8) (url . "mock://now")))))
      (should (= (length (ladybird--buffers conn)) 2))
      (should-not (ladybird-test-sent "create_view"))
      (should (= ladybird--view 8)))))

(ert-deftest ladybird-render-test-view-created-order ()
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn nil "mock://2"))
          (third (ladybird--make-view-buffer conn nil "mock://3")))
      (with-current-buffer second (ladybird--create-view))
      (with-current-buffer third
        (ladybird--create-view)
        ;; Asking twice sends once.
        (ladybird--create-view))
      (should (equal (mapcar (lambda (m) (alist-get 'url m))
                             (ladybird-test-sent "create_view"))
                     '("mock://2" "mock://3")))
      ;; The view of a buffer killed meanwhile is closed.
      (kill-buffer second)
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn '((type . "view_created") (view . 2)))
      (should (equal (ladybird-test-sent)
                     '(((type . "close_view") (view . 2)))))
      (ladybird-test-receive conn '((type . "view_created") (view . 3)
                                  (url . "mock://3") (title . "Three")))
      (should (= (buffer-local-value 'ladybird--view third) 3))
      (should (equal (buffer-name third) "*ladybird: Three*")))))

(ert-deftest ladybird-render-test-kill ()
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
          (process (ladybird--conn-process conn)))
      (kill-buffer second)
      (should (equal (ladybird-test-sent)
                     '(((type . "close_view") (view . 2)))))
      (should-not (gethash 2 (ladybird--conn-views conn)))
      (should (process-live-p process))
      ;; The last buffer takes the connection with it.  A view that is
      ;; kept is hidden and loses the focus.
      (setq ladybird-test-sent nil)
      (let ((ladybird-keep-view-on-kill t))
        (kill-buffer buffer))
      (should (equal (ladybird-test-sent)
                     '(((type . "set_visibility") (view . 1) (visible))
                       ((type . "set_focus") (view . 1) (focused)))))
      (should-not (process-live-p process))
      (should-not ladybird--conns))))

(ert-deftest ladybird-render-test-kill-canvas-source ()
  (ladybird-render-test-with-view
    (let ((canvas (list 'image :type 'canvas))
          (calls nil))
      (cl-letf (((symbol-function 'gpu-canvas-set-source)
                 (lambda (&rest args) (push args calls))))
        ;; Also when the connection is gone.
        (with-current-buffer buffer
          (setq ladybird--canvas canvas
                ladybird--view nil))
        (kill-buffer buffer)
        (should (equal calls (list (list canvas nil))))))))

(ert-deftest ladybird-render-test-close ()
  (ladybird-render-test-with-view
    (let ((ladybird-keep-view-on-kill t))
      (ladybird-close))
    (should-not (buffer-live-p buffer))
    (should (equal (ladybird-test-sent)
                   '(((type . "close_view") (view . 1)))))))

(ert-deftest ladybird-render-test-detach ()
  ;; The page buffers go, the server is told nothing and keeps the
  ;; pages, and the connection closes for good.
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
          (process (ladybird--conn-process conn))
          (ladybird-keep-view-on-kill nil))
      (should (eq (key-binding (kbd "C-c C-d")) #'ladybird-detach))
      (should (eq (lookup-key ladybird-command-mode-map "d") #'ladybird-detach))
      (should (equal (ladybird-render-test-messages (ladybird-detach))
                     '("ladybird: detached from test, which keeps its pages; \
C-u M-x ladybird-attach shows them again")))
      (should-not (buffer-live-p buffer))
      (should-not (buffer-live-p second))
      (should-not (ladybird-test-sent))
      (should-not (process-live-p process))
      (should (eq (ladybird--conn-state conn) 'closed))
      (should-not (ladybird--conn-timer conn))
      (should (= (hash-table-count (ladybird--conn-views conn)) 0))
      (should-not ladybird--conns)))
  ;; A connection being dialled again stops being dialled.
  (ladybird-render-test-with-view
    (ladybird--drop conn)
    (should (eq (ladybird--conn-state conn) 'redialing))
    (let ((timer (ladybird--conn-timer conn)))
      (ladybird-detach)
      (should-not (buffer-live-p buffer))
      (should-not (memq timer timer-list))
      (should-not (ladybird--conn-timer conn))
      (should-not ladybird--conns)
      (should-not (ladybird-test-sent)))))

(ert-deftest ladybird-render-test-detach-asks ()
  ;; Interactively a detach of several buffers asks first; one of a
  ;; single buffer does not.
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
          (answer nil)
          (asked nil)
          (current-prefix-arg nil))
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (prompt) (push prompt asked) answer)))
        (call-interactively #'ladybird-detach)
        (should (equal asked '("Detach 2 pages of test? ")))
        (should (buffer-live-p second))
        (should (ladybird--ready-p conn))
        (setq answer t)
        (call-interactively #'ladybird-detach)
        (should-not (buffer-live-p second))
        (should-not ladybird--conns)
        (should-not (ladybird-test-sent)))))
  (ladybird-render-test-with-view
    (cl-letf (((symbol-function 'y-or-n-p)
               (lambda (&rest _) (ert-fail "asked")))
              (current-prefix-arg nil))
      (call-interactively #'ladybird-detach))
    (should-not (buffer-live-p buffer))
    (should-not ladybird--conns)))

(ert-deftest ladybird-render-test-detach-while-closing ()
  ;; A connection that is down while a killed buffer's page waits to be
  ;; closed is not detached: the page is closed once it is back.
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2")))
      (ladybird--drop conn)
      (kill-buffer buffer)
      (should (equal (ladybird--conn-closing conn) '(1)))
      (with-current-buffer second
        (dolist (only-this '(nil t))
          (should (equal (cadr (should-error (ladybird-detach only-this)
                                             :type 'user-error))
                         "Wait until test is back to close the 1 page killed \
meanwhile"))))
      (should (buffer-live-p second))
      (should (eq (ladybird--conn-state conn) 'redialing))
      (should (ladybird--conn-timer conn))
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (ladybird-test-receive
       conn (ladybird-test-welcome '(((view . 1) (url . "mock://one"))
                                   ((view . 2) (url . "mock://2")))))
      (should (equal (ladybird-test-sent "close_view")
                     '(((type . "close_view") (view . 1)))))
      (setq ladybird-test-sent nil)
      (with-current-buffer second
        (ladybird-detach))
      (should-not (buffer-live-p second))
      (should-not (ladybird-test-sent)))))

;; A failed `should' or `ert-fail' inside a prompt is caught as a failed
;; prompt and only reported in a message; the prompt tests run their
;; prompts in `ladybird-render-test-prompts', which fails on that message.

(defmacro ladybird-render-test-prompts (&rest body)
  "Run BODY, which opens prompts, and fail if one of them failed.
A timer that fails inside it fails the test too.
Return the other messages BODY showed, oldest first."
  (declare (indent 0) (debug t))
  (let ((messages (make-symbol "messages")))
    `(let ((,messages (ladybird-render-test-messages ,@body)))
       (should-not (seq-filter
                    (lambda (text)
                      (string-match-p (rx bos (or "ladybird: a prompt failed"
                                                  "ladybird: declining"
                                                  "Error running timer"))
                                      text))
                    ,messages))
       ,messages)))

(defalias 'ladybird-render-test-close-timer #'ladybird-test-close-timer)

(ert-deftest ladybird-render-test-detach-ends-prompts ()
  ;; The prompts for the requests of a detached connection end without
  ;; an answer: one waiting to be opened never opens, the one being
  ;; read closes.
  (ladybird-render-test-with-view
    (let ((other (ladybird--make-conn :host "other")))
      (ladybird-test-receive conn '((type . "dialog") (view . 1) (id . 7)
                                    (kind . "confirm") (message . "hi")))
      (ladybird--later #'ignore nil (list other 1 7))
      (should (= (length ladybird--queued-prompts) 2))
      (ladybird-detach)
      (should (equal (mapcar #'car ladybird--queued-prompts)
                     (list (list other 1 7))))
      (setq ladybird--queued-prompts nil)
      (dolist (timer timer-list)
        (when (eq (timer--function timer) #'ladybird--run-prompt)
          (cancel-timer timer)))))
  (ladybird-render-test-with-view
    (let ((declined nil)
          (continued nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird-detach)
           (ladybird-test-run-timer (ladybird-render-test-close-timer))
           (setq continued t))
         (lambda () (setq declined t))
         (list conn 1 7)))
      (should-not continued)
      (should-not declined)
      (should-not (ladybird-test-sent)))))

(ert-deftest ladybird-render-test-dropped-prompt-quit ()
  ;; A dropped prompt left by a quit or an error before it is closed
  ;; sends no answer that declines.
  (dolist (exit '(quit error))
    (ladybird-render-test-with-view
      (let ((declined nil))
        (ladybird-render-test-messages
          (ladybird--call-prompt
           (lambda ()
             (ladybird-detach)
             (if (eq exit 'quit)
                 (signal 'quit nil)
               (error "Minibuffer gone")))
           (lambda () (setq declined t))
           (list conn 1 7)))
        (should-not declined)
        (should-not (ladybird-test-sent))
        (should-not (ladybird-render-test-close-timer))))))

(ert-deftest ladybird-render-test-detach-outer-prompt ()
  ;; A prompt of the detached connection open around one of another
  ;; connection stays open until that one ends, so as not to end it, and
  ;; sends neither its answer nor the one that declines.
  (dolist (close '(nil t))
    (ladybird-render-test-with-view
      (let ((other (ladybird-test-connect
                    '("other" (:kind unix :path "/nonexistent/other"))))
            (declined nil)
            (inner-done nil)
            (outer-done nil))
        (should-not
         (seq-remove
          (lambda (text) (string-prefix-p "ladybird: detached from" text))
          (ladybird-render-test-prompts
            (ladybird--call-prompt
             (lambda ()
               (ladybird--call-prompt
                (lambda ()
                  (with-current-buffer buffer
                    (ladybird-detach))
                  (should-not (ladybird-render-test-close-timer))
                  (ladybird--answer other '((view . 1) (id . 8)) "dialog_closed"
                                    '(accepted . t))
                  (setq inner-done t))
                (lambda () (ert-fail "the inner prompt was declined"))
                (list other 1 8))
               (should inner-done)
               ;; The outer prompt closes once it is the innermost.
               (let ((timer (ladybird-render-test-close-timer)))
                 (should timer)
                 (if close
                     (ladybird-test-run-timer timer)
                   (cancel-timer timer)))
               (ladybird--answer conn '((view . 1) (id . 7)) "dialog_closed"
                                 '(accepted . t))
               (setq outer-done t))
             (lambda () (setq declined t))
             (list conn 1 7)))))
        (should (eq outer-done (not close)))
        (should-not declined)
        (should-not ladybird--prompts)
        (should (equal (ladybird-test-sent)
                       '(((type . "dialog_closed") (view . 1) (id . 8)
                          (accepted . t)))))))))

(ert-deftest ladybird-render-test-dropped-prompts-cascade ()
  ;; Nested prompts of a detached connection close one after the other.
  (ladybird-render-test-with-view
    (let ((inner-done nil)
          (outer-done nil)
          (declined nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--call-prompt
            (lambda ()
              (ladybird-detach)
              (ladybird-test-run-timer (ladybird-render-test-close-timer))
              (setq inner-done t))
            (lambda () (setq declined t))
            (list conn 2 8))
           (ladybird-test-run-timer (ladybird-render-test-close-timer))
           (setq outer-done t))
         (lambda () (setq declined t))
         (list conn 1 7)))
      (should-not inner-done)
      (should-not outer-done)
      (should-not declined)
      (should-not (ladybird-render-test-close-timer))
      (should-not (ladybird-test-sent)))))

(ert-deftest ladybird-render-test-close-waits-for-inner-prompt ()
  ;; A dropped prompt due to close while another connection's prompt
  ;; opened inside it leaves that one alone and closes after it.
  (ladybird-render-test-with-view
    (let ((other (ladybird-test-connect
                  '("other" (:kind unix :path "/nonexistent/other"))))
          (inner-done nil)
          (outer-done nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird-detach)
           (let ((timer (ladybird-render-test-close-timer)))
             (ladybird--call-prompt
              (lambda ()
                (ladybird-test-run-timer timer)
                (setq inner-done t))
              #'ignore (list other 1 8)))
           (ladybird-test-run-timer (ladybird-render-test-close-timer))
           (setq outer-done t))
         #'ignore (list conn 1 7)))
      (should inner-done)
      (should-not outer-done)
      (should-not (ladybird-render-test-close-timer)))))

(ert-deftest ladybird-render-test-close-waits-for-minibuffer ()
  ;; A dropped prompt does not close while a minibuffer opened inside it,
  ;; such as one of a command the user runs there, is in use.
  (ladybird-render-test-with-view
    (let ((depth (minibuffer-depth))
          (retried nil)
          (outer-done nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird-detach)
           (let ((timer (ladybird-render-test-close-timer)))
             (cl-letf (((symbol-function 'minibuffer-depth)
                        (lambda () (+ depth 2))))
               (ladybird-test-run-timer timer)))
           (setq retried (ladybird-render-test-close-timer))
           (ladybird-test-run-timer retried)
           (setq outer-done t))
         #'ignore (list conn 1 7)))
      (should retried)
      (should-not outer-done)
      (should-not (ladybird-render-test-close-timer)))))

(ert-deftest ladybird-render-test-alert-close-waits-for-minibuffer ()
  ;; An alert waits for a key outside the minibuffer: withdrawn while
  ;; another minibuffer is open inside it, it waits for that one.
  (ladybird-render-test-with-view
    (let ((ladybird-alert-style 'prompt)
          (depth (minibuffer-depth))
          (waited nil)
          (continued nil))
      (ladybird-render-test-prompts
        (ladybird-render-test-prompting
          (cl-letf (((symbol-function 'read-key)
                     (lambda (&rest _)
                       ;; The prompt runs inside the process filter here,
                       ;; which takes no further record: the handler is
                       ;; called.
                       (ladybird--handle-control
                        conn '((type . "request_cancelled") (view . 1) (id . 5)))
                       ;; A minibuffer another package opened from a timer.
                       (cl-letf (((symbol-function 'minibuffer-depth)
                                  (lambda () (1+ depth))))
                         (ladybird-test-run-timer (ladybird-render-test-close-timer)))
                       (setq waited (and (ladybird-render-test-close-timer) t))
                       (ladybird-test-run-timer (ladybird-render-test-close-timer))
                       (setq continued t)
                       ?x)))
            (ladybird-test-receive
             conn (ladybird-render-test-request "dialog" '(kind . "alert"))))))
      (should waited)
      (should-not continued)
      (should-not (ladybird-test-sent)))))

(ert-deftest ladybird-render-test-close-during-decline ()
  ;; A prompt withdrawn while its decline is being sent, which can run
  ;; timers, is not closed again, and the prompt around it goes on.
  (ladybird-render-test-with-view
    (let ((outer-done nil)
          (declined nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--call-prompt
            (lambda () (signal 'quit nil))
            (lambda ()
              (ladybird--cancel-prompt-later '(inner))
              (when-let* ((timer (ladybird-render-test-close-timer)))
                (timer-event-handler timer))
              (setq declined t))
            '(inner))
           (setq outer-done t)
           (ladybird--note-answer '(outer)))
         #'ignore '(outer)))
      (should declined)
      (should outer-done)
      (should-not (ladybird-render-test-close-timer)))))

(ert-deftest ladybird-render-test-one-close-timer ()
  ;; A dropped prompt has one timer that closes it, however often it is
  ;; dropped.
  (ladybird-render-test-with-view
    (let ((count nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--cancel-prompt-later (list conn 1 7))
           (ladybird--cancel-prompt-later (list conn 1 7))
           (ladybird-detach)
           (setq count (seq-count (lambda (timer)
                                    (eq (timer--function timer)
                                        #'ladybird--close-dropped))
                                  timer-list)))
         #'ignore (list conn 1 7)))
      (should (eql count 1))
      (should-not (ladybird-render-test-close-timer)))))

(ert-deftest ladybird-render-test-answer-of-another-request ()
  ;; An alert answered in the echo area while a prompt is open leaves
  ;; that prompt unanswered: a quit declines it.
  (ladybird-render-test-with-view
    (let ((ladybird-alert-style 'echo))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird-test-receive conn '((type . "dialog") (view . 1) (id . 9)
                                         (kind . "alert") (message . "x")))
           (signal 'quit nil))
         (lambda ()
           (ladybird--answer conn '((view . 1) (id . 7)) "dialog_closed"
                             '(accepted . :false)))
         (list conn 1 7)))
      (should (equal (ladybird-test-sent "dialog_closed")
                     '(((type . "dialog_closed") (view . 1) (id . 9)
                        (accepted . t))
                       ((type . "dialog_closed") (view . 1) (id . 7)
                        (accepted))))))))

(ert-deftest ladybird-render-test-decline-under-dropped-prompt ()
  ;; A request asked again after a takeover, while its dropped prompt is
  ;; still open around another, is declined by a quit.
  (ladybird-render-test-with-view
    (let ((other (ladybird-test-connect
                  '("other" (:kind unix :path "/nonexistent/other"))))
          (key (list conn 1 7))
          (msg '((view . 1) (id . 7))))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--call-prompt
            (lambda ()
              (ladybird-test-receive conn '((type . "replaced"))))
            #'ignore (list other 1 8))
           ;; Its close is due; the request comes again before it.
           (should (ladybird-render-test-close-timer))
           (with-current-buffer buffer
             (ladybird-reconnect))
           (ladybird-test-receive
            conn (ladybird-test-welcome '(((view . 1) (url . "mock://one")))))
           (should (ladybird--ready-p conn))
           (setq ladybird-test-sent nil)
           (ladybird--call-prompt
            (lambda () (signal 'quit nil))
            (lambda ()
              (ladybird--answer conn msg "dialog_closed" '(accepted . :false)))
            key))
         #'ignore key))
      (should-not (ladybird-render-test-close-timer))
      (should (equal (ladybird-test-sent "dialog_closed")
                     '(((type . "dialog_closed") (view . 1) (id . 7)
                        (accepted))))))))

(ert-deftest ladybird-render-test-echo-alert-under-dropped-prompt ()
  ;; An alert shown in the echo area, asked again after a takeover while
  ;; its dropped prompt is still open around another, is answered.
  (ladybird-render-test-with-view
    (let ((other (ladybird-test-connect
                  '("other" (:kind unix :path "/nonexistent/other"))))
          (ladybird-alert-style 'echo))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--call-prompt
            (lambda ()
              (ladybird-test-receive conn '((type . "replaced"))))
            #'ignore (list other 1 8))
           (with-current-buffer buffer
             (ladybird-reconnect))
           (ladybird-test-receive
            conn (ladybird-test-welcome '(((view . 1) (url . "mock://one")))))
           (setq ladybird-test-sent nil)
           (ladybird-test-receive conn '((type . "dialog") (view . 1) (id . 7)
                                         (kind . "alert") (message . "x"))))
         #'ignore (list conn 1 7)))
      (should (equal (ladybird-test-sent "dialog_closed")
                     '(((type . "dialog_closed") (view . 1) (id . 7)
                        (accepted . t))))))))

(ert-deftest ladybird-render-test-prompt-without-dialog-box ()
  ;; A prompt opened by a click reads in the minibuffer, not in a dialog
  ;; box, which could not be closed from a timer.
  (let ((use-dialog-box t)
        (inside 'unset))
    (ladybird--call-prompt (lambda () (setq inside use-dialog-box)) nil '(x))
    (should-not inside)
    (should use-dialog-box)))

(ert-deftest ladybird-render-test-withdrawn-outer-prompt ()
  ;; A request withdrawn while its prompt has another inside it sends
  ;; nothing: the prompt closes once the other one ends.
  (ladybird-render-test-with-view
    (let ((inner-done nil)
          (outer-done nil)
          (declined nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--call-prompt
            (lambda ()
              (ladybird-test-receive conn '((type . "request_cancelled")
                                            (view . 1) (id . 7)))
              (should-not (ladybird-render-test-close-timer))
              (ladybird--answer conn '((view . 1) (id . 8)) "select_closed"
                                '(item . :null))
              (setq inner-done t))
            (lambda () (ert-fail "the inner prompt was declined"))
            (list conn 1 8))
           (ladybird-test-run-timer (ladybird-render-test-close-timer))
           (setq outer-done t))
         (lambda () (setq declined t))
         (list conn 1 7)))
      (should inner-done)
      (should-not outer-done)
      (should-not declined)
      (should (equal (ladybird-test-sent)
                     '(((type . "select_closed") (view . 1) (id . 8)
                        (item))))))))

(ert-deftest ladybird-render-test-replaced-ends-prompts ()
  ;; A connection taken over ends the prompts for its requests without
  ;; an answer; the server asks the other client.
  (ladybird-render-test-with-view
    (ladybird-test-receive conn '((type . "dialog") (view . 1) (id . 7)
                                  (kind . "confirm") (message . "hi")))
    (should (= (length ladybird--queued-prompts) 1))
    (ladybird-test-receive conn '((type . "replaced")))
    (should (eq (ladybird--conn-state conn) 'replaced))
    (should-not ladybird--queued-prompts)
    (dolist (timer timer-list)
      (when (eq (timer--function timer) #'ladybird--run-prompt)
        (cancel-timer timer))))
  (ladybird-render-test-with-view
    (let ((declined nil)
          (continued nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird-test-receive conn '((type . "replaced")))
           (ladybird-test-run-timer (ladybird-render-test-close-timer))
           (setq continued t))
         (lambda () (setq declined t))
         (list conn 1 7)))
      (should-not continued)
      (should-not declined)
      (should-not (ladybird-test-sent)))))

;; A redial ends the prompts of the earlier session; the server sends
;; again what is still open.
(ert-deftest ladybird-render-test-redial-ends-prompts ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn '((type . "dialog") (view . 1) (id . 7)
                                  (kind . "confirm") (message . "hi")))
    (ladybird--drop conn)
    (should (eq (ladybird--conn-state conn) 'redialing))
    (should (= (length ladybird--queued-prompts) 1))
    (ladybird-test-run-timer (ladybird--conn-timer conn))
    (ladybird-test-receive
     conn (ladybird-test-welcome '(((view . 1) (url . "mock://one")))))
    (should-not ladybird--queued-prompts)
    (ladybird-test-receive conn '((type . "dialog") (view . 1) (id . 7)
                                  (kind . "confirm") (message . "hi")))
    (should (= (length ladybird--queued-prompts) 1))
    (dolist (timer timer-list)
      (when (eq (timer--function timer) #'ladybird--run-prompt)
        (cancel-timer timer))))
  (ladybird-render-test-with-view
    (let ((declined nil)
          (continued nil))
      (ladybird-render-test-prompts
        (ladybird--call-prompt
         (lambda ()
           (ladybird--drop conn)
           (ladybird-test-run-timer (ladybird--conn-timer conn))
           (ladybird-test-receive
            conn (ladybird-test-welcome '(((view . 1) (url . "mock://one")))))
           (setq ladybird-test-sent nil)
           (ladybird-test-run-timer (ladybird-render-test-close-timer))
           (setq continued t))
         (lambda () (setq declined t))
         (list conn 1 7)))
      (should-not continued)
      (should-not declined)
      (should-not (ladybird-test-sent "dialog_closed")))))

(ert-deftest ladybird-render-test-detach-one ()
  ;; With a prefix argument only the current buffer goes: its page is
  ;; hidden on the server and kept, the connection stays.
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
          (process (ladybird--conn-process conn)))
      (with-current-buffer second
        (should (equal (ladybird-render-test-messages (ladybird-detach t))
                       '("ladybird: *ladybird: mock://2* detached; C-c C-s \
shows its page again"))))
      (should-not (buffer-live-p second))
      (should (buffer-live-p buffer))
      (should (equal (ladybird-test-sent)
                     '(((type . "set_visibility") (view . 2) (visible))
                       ((type . "set_focus") (view . 2) (focused)))))
      (should (process-live-p process))
      (should (ladybird--ready-p conn))
      (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(2)))
      (should-not (gethash 2 (ladybird--conn-views conn)))
      ;; The last buffer detaches the connection.
      (setq ladybird-test-sent nil)
      (ladybird-detach t)
      (should-not (buffer-live-p buffer))
      (should-not (ladybird-test-sent "close_view"))
      (should-not (process-live-p process))
      (should-not ladybird--conns)))
  ;; Killing a buffer still closes its page.
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2")))
      (with-current-buffer second
        (ladybird-detach t))
      (kill-buffer buffer)
      (should (equal (ladybird-test-sent "close_view")
                     '(((type . "close_view") (view . 1))))))))

(ert-deftest ladybird-render-test-reopen ()
  (ladybird-render-test-with-view
    (let ((ladybird--closed-pages nil)
          (opened nil))
      (cl-letf (((symbol-function 'ladybird--open)
                 (lambda (url host)
                   (when (equal url "https://example.org/3")
                     (user-error "The server is full"))
                   (push (list url host) opened)))
                (close (lambda (id url &rest variables)
                         (with-current-buffer (ladybird--make-view-buffer conn id url)
                           (cl-loop for (variable value) on variables by #'cddr
                                    do (set variable value))
                           (kill-buffer)))))
        (should-error (ladybird-reopen) :type 'user-error)
        (funcall close 2 "https://example.org/2")
        (funcall close 3 "https://example.org/3")
        (funcall close 4 "https://example.org/4" 'ladybird--private t)
        (funcall close 5 "about:blank")
        ;; Neither is one that stays open on the server closed, nor one
        ;; that the server closed.
        (let ((ladybird-keep-view-on-kill t))
          (funcall close 6 "https://example.org/6"))
        (ladybird--make-view-buffer conn 7 "https://example.org/7")
        (ladybird-test-receive conn '((type . "view_closed") (view . 7)
                                      (reason . "closed")))
        ;; One that a full server refuses is behind the others then.
        (should-error (ladybird-reopen) :type 'user-error)
        (ladybird-reopen)
        (should (equal opened `(("https://example.org/2" ,ladybird--host))))
        (should (equal (mapcar #'car ladybird--closed-pages)
                       '("https://example.org/3")))
        ;; The last 20 are kept.
        (dotimes (index 21)
          (funcall close (+ index 10) (format "https://example.org/%d" (+ index 10))))
        (should (equal (length ladybird--closed-pages) 20))
        (setq ladybird--closed-pages nil)
        (should-error (ladybird-reopen) :type 'user-error)))))

(ert-deftest ladybird-render-test-detach-stdio ()
  ;; A server over standard input and output ends its pages with the
  ;; connection: detaching from it is refused and changes nothing.
  (dolist (host '((nil (:kind local))
                  ("devbox" (:kind ssh :host "devbox"))
                  ("cmd" (:kind local :command ("ladybird-server")))))
    (ladybird-render-test-with-view
      (ladybird-render-test-messages (kill-buffer buffer))
      (setq conn (ladybird-test-connect host)
            buffer (ladybird--make-view-buffer conn 1 "mock://one"))
      (with-current-buffer buffer
        (let ((second (ladybird--make-view-buffer conn 2 "mock://2")))
          (dolist (only-this '(nil t))
            (should (string-match-p
                     "talks over standard input and output; its pages end with \
the connection"
                     (cadr (should-error (ladybird-detach only-this)
                                         :type 'user-error)))))
          (should (buffer-live-p buffer))
          (should (buffer-live-p second))
          (should (ladybird--ready-p conn))
          (should-not (ladybird-test-sent)))))))

(ert-deftest ladybird-render-test-lost-and-quit-keep-pages ()
  ;; A lost connection sends nothing and keeps the buffers, which wait
  ;; for it to come back.  Quitting Emacs runs no hook of the package,
  ;; and kills no buffer.
  (ladybird-render-test-with-view
    (ladybird--drop conn)
    (should (buffer-live-p buffer))
    (should (eq (ladybird--conn-state conn) 'redialing))
    (should-not (ladybird-test-sent))
    (dolist (hook '(kill-emacs-hook kill-emacs-query-functions))
      (should-not (seq-find (lambda (function)
                              (and (symbolp function)
                                   (string-prefix-p "ladybird"
                                                    (symbol-name function))))
                            (symbol-value hook))))))

(ert-deftest ladybird-render-test-view-closed ()
  (ladybird-render-test-with-view
    (let ((messages (ladybird-render-test-messages
                      (ladybird-test-receive
                       conn '((type . "crashed") (view . 1) (reason . "oom")))
                      (should (buffer-live-p buffer))
                      (ladybird-test-receive
                       conn '((type . "view_closed") (view . 1)
                              (reason . "closed"))))))
      (should (equal messages
                     '("ladybird: the page in *ladybird: mock://one* crashed: oom"
                       "ladybird: *ladybird: mock://one* was closed by its page"))))
    (should-not (buffer-live-p buffer))
    (should-not (ladybird-test-sent "close_view"))))

(ert-deftest ladybird-render-test-command ()
  (ladybird-test-with-env
    (let* ((ladybird--frame-function #'ladybird--on-frame)
           (ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--change-function #'ladybird--on-conn-change)
           (ladybird--viewport-function #'ladybird--hello-viewport)
           (ladybird-device-pixel-ratio 2.0)
           (ladybird-program "ladybird-no-such-program")
           (ladybird-hosts '(("test" . "/nonexistent/ladybird")))
           (ladybird-default-host "test")
           buffer)
      (save-window-excursion
        (unwind-protect
            (progn
              (setq buffer (ladybird "mock://x"))
              (should (eq (window-buffer) buffer))
              (with-current-buffer buffer
                (should (equal (alist-get 'viewport
                                          (car (ladybird-test-sent "hello")))
                               `((width . ,(* 2 (window-body-width nil t)))
                                 (height . ,(* 2 (window-body-height nil t)))
                                 (dpr . 2.0))))
                (should (string-suffix-p " [connecting]" (ladybird--header-line)))
                (ladybird-test-receive ladybird--conn (ladybird-test-welcome))
                (should (equal (map-delete
                                (copy-alist (car (ladybird-test-sent "create_view")))
                                'request)
                               `((type . "create_view") (url . "mock://x")
                                 (width . ,(* 2 (window-body-width nil t)))
                                 (height . ,(* 2 (window-body-height nil t)))
                                 (dpr . 2.0))))
                (should (integerp (alist-get 'request
                                             (car (ladybird-test-sent
                                                   "create_view")))))
                (should (string-suffix-p " [opening]" (ladybird--header-line)))
                (ladybird-test-receive
                 ladybird--conn '((type . "view_created") (view . 1)
                                (url . "mock://x") (title . "Mock: mock://x")))
                (should (= ladybird--view 1))
                (should (equal (buffer-name) "*ladybird: Mock: mock://x*"))
                ;; The size asked for at creation is not asked for again.
                (should-not (ladybird-test-sent "set_viewport"))
                (should (equal ladybird--host
                               '("test" (:kind unix :path "/nonexistent/ladybird"))))))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))
      (should-error (ladybird "mock://x" "nowhere") :type 'user-error)
      (let ((ladybird-hosts nil))
        (should-error (ladybird "mock://x") :type 'user-error)))))

(ert-deftest ladybird-render-test-reconnect-command ()
  (ladybird-render-test-with-view
    (let ((ladybird-reconnect nil))
      (ladybird--drop conn)
      (should (eq (ladybird--conn-state conn) 'closed))
      (ladybird-reconnect)
      (should (eq (ladybird--conn-state conn) 'hello))
      (ladybird-test-receive conn (ladybird-test-welcome))
      (should (= (length (ladybird-test-sent "create_view")) 1)))))

(ert-deftest ladybird-render-test-background ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn '((type . "background_color") (view . 1)
                                (rgb . "#102030")))
    (should (equal (alist-get 'default face-remapping-alist)
                   '((:background "#102030") default)))
    (ladybird-test-receive conn '((type . "background_color") (view . 1)
                                (rgb . "#ffffff")))
    (should (equal (alist-get 'default face-remapping-alist)
                   '((:background "#ffffff") default)))))


;;; C2: mouse and wheel

(ert-deftest ladybird-render-test-mouse-click ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show 2.0)
    (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 7)))
    (ladybird-mouse-up `(mouse-1 ,(ladybird-render-test-posn 5 7)))
    (should (equal (ladybird-test-sent)
                   '(((type . "mouse") (view . 1) (kind . "down")
                      (x . 10) (y . 14) (button . "left") (buttons . ["left"])
                      (modifiers . 0) (clicks . 1))
                     ((type . "mouse") (view . 1) (kind . "up")
                      (x . 10) (y . 14) (button . "left") (buttons . [])
                      (modifiers . 0) (clicks . 1)))))
    (should-not ladybird--buttons)))

(ert-deftest ladybird-render-test-mouse-double-and-modifiers ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (ladybird-mouse-down `(double-down-mouse-1 ,(ladybird-render-test-posn 3 4) 2))
    (ladybird-mouse-up `(double-mouse-1 ,(ladybird-render-test-posn 3 4) 2))
    (should (equal (mapcar (lambda (m) (alist-get 'clicks m)) (ladybird-test-sent))
                   '(2 2)))
    (setq ladybird-test-sent nil)
    (ladybird-mouse-down `(C-S-down-mouse-3 ,(ladybird-render-test-posn 1 2)))
    (let ((down (car (ladybird-test-sent))))
      (should (equal (alist-get 'button down) "right"))
      (should (equal (alist-get 'modifiers down) 3))
      (should (equal (alist-get 'clicks down) 1)))
    ;; A second button joins the held ones.
    (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 1 2)))
    (should (equal (alist-get 'buttons (cadr (ladybird-test-sent)))
                   ["left" "right"]))))

(ert-deftest ladybird-render-test-mouse-drag ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (let ((ladybird-hover-interval 0))
      (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 5)))
      (should (eq track-mouse 'dragging))
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 8 9)))
      ;; Off the canvas the position is clamped while a button is held.
      (ladybird-mouse-move
       `(mouse-movement ,(list (selected-window) 1 (cons 200 -5) 0)))
      (ladybird-mouse-up
       `(drag-mouse-1 ,(ladybird-render-test-posn 5 5)
                      ,(list (selected-window) 'mode-line (cons 12 0) 0)))
      (should (equal (mapcar (lambda (m)
                               (list (alist-get 'kind m) (alist-get 'x m)
                                     (alist-get 'y m) (alist-get 'buttons m)))
                             (ladybird-test-sent))
                     '(("down" 5 5 ["left"])
                       ("move" 8 9 ["left"])
                       ("move" 39 0 ["left"])
                       ("up" 39 0 [])))))
    (setq track-mouse nil)))

(ert-deftest ladybird-render-test-mouse-drag-release ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (let ((ladybird-hover-interval 60))
      (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 5)))
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 8 9)))
      ;; This movement is held back and the release comes before its timer.
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 20 9)))
      (ladybird-mouse-up `(drag-mouse-1 ,(ladybird-render-test-posn 5 5)
                                      ,(ladybird-render-test-posn 30 9)))
      (should (equal (mapcar (lambda (m)
                               (list (alist-get 'kind m) (alist-get 'x m)
                                     (alist-get 'y m) (alist-get 'buttons m)))
                             (ladybird-test-sent))
                     '(("down" 5 5 ["left"])
                       ("move" 8 9 ["left"])
                       ("move" 30 9 ["left"])
                       ("up" 30 9 []))))
      (should-not ladybird--move-timer))
    (setq track-mouse nil)))

(ert-deftest ladybird-render-test-mouse-outside ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    ;; A press off the canvas is not sent, nor is its release.
    (ladybird-mouse-down
     `(down-mouse-1 ,(list (selected-window) 2 (cons 300 300) 0)))
    (ladybird-mouse-up `(mouse-1 ,(list (selected-window) 2 (cons 300 300) 0)))
    (should-not (ladybird-test-sent))
    (ladybird-mouse-down `(down-mouse-5 ,(ladybird-render-test-posn 1 1)))
    (should-not (ladybird-test-sent))))

(ert-deftest ladybird-render-test-mouse-move ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (let ((ladybird-hover-interval 60))
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 1 1)))
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 2 2)))
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 3 3)))
      (should (equal (ladybird-test-sent)
                     '(((type . "mouse") (view . 1) (kind . "move")
                        (x . 1) (y . 1) (buttons . []) (modifiers . 0)))))
      ;; The movement held back is sent by the timer, the last one only.
      (should (timerp ladybird--move-timer))
      (setq ladybird-test-sent nil)
      (ladybird-test-run-timer ladybird--move-timer)
      (should (equal (mapcar (lambda (m) (alist-get 'x m)) (ladybird-test-sent))
                     '(3)))
      (should-not ladybird--move-timer))
    ;; Leaving the canvas is reported once.
    (let ((ladybird-hover-interval 0)
          (off `(mouse-movement
                 ,(list (selected-window) 'mode-line (cons 5 0) 0))))
      (setq ladybird-test-sent nil)
      (ladybird-mouse-move off)
      (ladybird-mouse-move off)
      (should (equal (ladybird-test-sent)
                     '(((type . "mouse") (view . 1) (kind . "leave")))))
      ;; So is moving on to a window that shows another buffer.
      (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 1 1)))
      (setq ladybird-test-sent nil)
      (with-temp-buffer
        (save-window-excursion
          (set-window-buffer (selected-window) (current-buffer))
          (ladybird-mouse-move
           `(mouse-movement ,(list (selected-window) 1 (cons 1 1) 0)))))
      (should (equal (ladybird-test-sent)
                     '(((type . "mouse") (view . 1) (kind . "leave"))))))))

(ert-deftest ladybird-render-test-wheel ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show 2.0)
    (ladybird-wheel `(wheel-up ,(ladybird-render-test-posn 5 6) 1 1 (0.0 . 24.0)))
    (should (equal (ladybird-test-sent)
                   '(((type . "mouse") (view . 1) (kind . "wheel")
                      (x . 10) (y . 12) (dx . 0) (dy . -48) (modifiers . 0)
                      (precise . t)))))
    (setq ladybird-test-sent nil)
    (ladybird-wheel `(C-wheel-down ,(ladybird-render-test-posn 5 6) 1 2 nil))
    (let ((wheel (car (ladybird-test-sent))))
      (should (= (alist-get 'dy wheel) (* 2 2 (default-line-height))))
      (should (= (alist-get 'modifiers wheel) 2))
      (should-not (alist-get 'precise wheel)))
    ;; A wheel event off the canvas scrolls at its middle.
    (setq ladybird-test-sent nil)
    (ladybird-wheel `(wheel-down ,(list (selected-window) 2 (cons 0 0) 0) 1 1
                               (0.0 . -10.0)))
    (let ((wheel (car (ladybird-test-sent))))
      (should (equal (list (alist-get 'x wheel) (alist-get 'y wheel)
                           (alist-get 'dy wheel))
                     '(20 15 20))))))

(ert-deftest ladybird-render-test-scroll-other-window ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show 2.0)
    (with-selected-window (split-window)
      (switch-to-buffer (get-buffer-create "*scratch*"))
      (dolist (command-mode '(nil t))
        (with-current-buffer buffer
          (ladybird-command-mode (if command-mode 1 -1)))
        (setq ladybird-test-sent nil)
        (scroll-other-window)
        (scroll-other-window-down 2)
        (should (equal (mapcar (lambda (m) (cl-signum (alist-get 'dy m)))
                               (ladybird-test-sent))
                       '(1 -1)))))))

(ert-deftest ladybird-render-test-scroll-commands ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show 2.0)
    (let ((ladybird-scroll-step 10))
      (ladybird-scroll-down-line)
      (ladybird-scroll-up-line 2)
      (ladybird-scroll-right)
      (ladybird-scroll-left)
      (ladybird-scroll-down-page)
      (ladybird-scroll-up-page)
      (ladybird-scroll-down-page 3)
      (ladybird-scroll-up-page '-)
      (ladybird-scroll-top)
      (ladybird-scroll-bottom))
    (let ((page (* 2 (- (window-body-height nil t) (frame-char-height)))))
      (should (equal (mapcar (lambda (m)
                               (list (alist-get 'x m) (alist-get 'y m)
                                     (alist-get 'dx m) (alist-get 'dy m)))
                             (ladybird-test-sent))
                     `((20 15 0 20) (20 15 0 -40) (20 15 20 0) (20 15 -20 0)
                       (20 15 0 ,page) (20 15 0 ,(- page))
                       (20 15 0 ,(* 2 3 (frame-char-height))) (20 15 0 ,page)
                       (20 15 0 -2000000) (20 15 0 2000000)))))
    (dolist (command-mode '(nil t))
      (ladybird-command-mode (if command-mode 1 -1))
      (should (eq (key-binding [down-mouse-1]) #'ladybird-mouse-down))
      (should (eq (key-binding [C-M-S-s-triple-drag-mouse-3]) #'ladybird-mouse-up))
      (should (eq (key-binding [M-wheel-left]) #'ladybird-wheel))
      (should (eq (key-binding [mouse-movement]) #'ladybird-mouse-move)))
    ;; Command mode scrolls with single keys and the motion keys.
    (dolist (binding '(("n" . ladybird-scroll-down-line) ("p" . ladybird-scroll-up-line)
                       ("SPC" . ladybird-scroll-down-page)
                       ("DEL" . ladybird-scroll-up-page)
                       ("S-SPC" . ladybird-scroll-up-page)
                       ("<" . ladybird-scroll-top) (">" . ladybird-scroll-bottom)
                       ("<down>" . ladybird-scroll-down-line)
                       ("<up>" . ladybird-scroll-up-line)
                       ("<left>" . ladybird-scroll-left)
                       ("<right>" . ladybird-scroll-right)
                       ("<next>" . ladybird-scroll-down-page)
                       ("<prior>" . ladybird-scroll-up-page)
                       ("C-n" . ladybird-scroll-down-line)
                       ("C-p" . ladybird-scroll-up-line)
                       ("C-f" . ladybird-scroll-right)
                       ("C-b" . ladybird-scroll-left)
                       ("C-v" . ladybird-scroll-down-page)
                       ("M-v" . ladybird-scroll-up-page)
                       ("M-<" . ladybird-scroll-top) ("M->" . ladybird-scroll-bottom)))
      (ert-info ((car binding))
        (should (eq (key-binding (kbd (car binding))) (cdr binding)))))
    (ladybird-command-mode -1)))

(ert-deftest ladybird-render-test-tracking ()
  (ladybird-render-test-with-view
    (save-window-excursion
      (let ((track-mouse nil)
            (mouse-fine-grained-tracking nil))
        (set-window-buffer (selected-window) buffer)
        (ladybird--sync-tracking)
        (should (eq track-mouse t))
        (should (eq mouse-fine-grained-tracking t))
        (with-temp-buffer
          (set-window-buffer (selected-window) (current-buffer))
          (ladybird--sync-tracking))
        (should-not track-mouse)
        (should-not mouse-fine-grained-tracking)
        (let ((ladybird-track-hover nil))
          (set-window-buffer (selected-window) buffer)
          (ladybird--sync-tracking)
          (should-not track-mouse))))))

(ert-deftest ladybird-render-test-leave ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 5)))
    (setq ladybird-test-sent nil)
    (ladybird--leave)
    (ladybird--leave)
    (should (equal (ladybird-test-sent)
                   '(((type . "mouse") (view . 1) (kind . "leave")))))
    (should-not ladybird--buttons)
    (setq track-mouse nil)))


;;; C3: keys, page and command mode, paste

(ert-deftest ladybird-render-test-key-bindings ()
  ;; Page mode: keys go to the page, a few stay with Emacs.
  (ladybird-render-test-with-view
    (should-not ladybird-command-mode)
    (dolist (key '("a" "n" "q" "Q" "o" "é" "!" "0" "-" "SPC" "RET" "TAB" "DEL"
                   "<return>" "<backspace>" "<escape>" "<left>" "C-<left>"
                   "C-M-S-s-<f5>" "S-<return>" "<kp-7>" "<backtab>" "M-<left>"
                   "<home>" "<delete>" "S-<left>" "C-<delete>" "<next>" "<prior>"))
      (ert-info ((format "key %s" key))
        (should (eq (key-binding (kbd key)) #'ladybird-send-key))))
    (dolist (key '("C-a" "C-e" "C-k" "C-d" "M-b" "M-f" "M-d" "M-DEL"
                   "M-<backspace>" "C-<backspace>" "C-z" "C-/" "C-_" "C-?"
                   "C-n" "C-p" "C-b" "C-f" "C-v" "M-v" "M-<" "M->"))
      (ert-info ((format "key %s" key))
        (should (eq (key-binding (kbd key)) #'ladybird-send-edit-key))))
    (dolist (binding '(("C-x C-f" . find-file) ("M-x" . execute-extended-command)
                       ("C-g" . keyboard-quit) ("C-h k" . describe-key)
                       ("C-u" . universal-argument) ("M-:" . eval-expression)
                       ("C-l" . recenter-top-bottom)))
      (ert-info ((car binding))
        (should (eq (key-binding (kbd (car binding))) (cdr binding)))))
    (should (eq (key-binding [xterm-paste]) #'ladybird-xterm-paste))
    (should (eq (key-binding [deletechar]) #'ladybird-send-key))
    (should (eq (key-binding (kbd "C-q")) #'ladybird-send-next-key))
    ;; The keys of `ladybird-emacs-keys' stay with Emacs, also when they are
    ;; in `ladybird-translated-keys' too; a key with a modifier goes on.
    (dolist (key '("<f1>" "<f3>" "<f4>" "<f10>" "<f11>"))
      (ert-info ((format "key %s" key))
        (should (eq (key-binding (kbd key)) (global-key-binding (kbd key))))))
    (should (eq (key-binding (kbd "C-<f1>")) #'ladybird-send-key))
    (unwind-protect
        (let ((ladybird-emacs-keys '("C-a" "<f5>"))
              (ladybird-translated-keys '("C-a" "C-e")))
          (ladybird--rebuild-page-map)
          (should (eq (key-binding (kbd "C-a")) #'move-beginning-of-line))
          (should (eq (key-binding (kbd "<f5>")) (global-key-binding (kbd "<f5>"))))
          (should (eq (key-binding (kbd "C-e")) #'ladybird-send-edit-key))
          (should (eq (key-binding (kbd "<f1>")) #'ladybird-send-key)))
      (ladybird--rebuild-page-map))
    ;; The page's key commands are not offered by M-x.
    (should (eq (function-get 'ladybird-send-key 'completion-predicate) #'ignore))
    (should (eq (function-get 'ladybird-send-edit-key 'completion-predicate) #'ignore))
    ;; An editing key outside the option keeps its Emacs meaning.
    (unwind-protect
        (let ((ladybird-translated-keys nil))
          (ladybird--rebuild-page-map)
          (should (eq (key-binding (kbd "C-a")) #'move-beginning-of-line))
          (should (eq (key-binding (kbd "M-f")) #'forward-word))
          (should (eq (key-binding (kbd "C-n")) #'next-line))
          (should (eq (key-binding "a") #'ladybird-send-key)))
      (ladybird--rebuild-page-map))
    (should (eq (key-binding (kbd "C-a")) #'ladybird-send-edit-key))
    ;; Command mode: single keys are commands, others say how to type.
    (ladybird-command-mode 1)
    (should (eq (key-binding "z") #'ladybird-command-mode-self-insert))
    (should (eq (key-binding "é") #'ladybird-command-mode-self-insert))
    (should (equal (cadr (should-error (ladybird-command-mode-self-insert)
                                       :type 'user-error))
                   "Keys are commands here; i sends them to the page again"))
    (should (eq (key-binding (kbd "<f5>")) #'ladybird-send-key))
    (should (eq (key-binding (kbd "C-a")) #'ladybird-send-edit-key))
    ;; Return and Backspace of a graphical frame do the jobs of RET and DEL.
    (should (eq (key-binding [return]) #'ladybird-page-mode))
    (should (eq (key-binding [kp-enter]) #'ladybird-page-mode))
    (should (eq (key-binding (kbd "RET")) #'ladybird-page-mode))
    (should (eq (key-binding [backspace]) #'ladybird-scroll-up-page))
    (should (eq (key-binding (kbd "DEL")) #'ladybird-scroll-up-page))
    (ladybird-command-mode -1)
    (should (eq (key-binding [return]) #'ladybird-send-key))
    (should (eq (key-binding [backspace]) #'ladybird-send-key))
    (should (eq (key-binding "a") #'ladybird-send-key))))

(ert-deftest ladybird-render-test-modes ()
  ;; C-c C-e and C-c C-j switch, i and RET go back; the option sets
  ;; where a new buffer starts.
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (ladybird-render-test-keys-in-page "C-c C-e")
    (should ladybird-command-mode)
    (ladybird-render-test-keys-in-page "i")
    (should-not ladybird-command-mode)
    (ladybird-render-test-keys-in-page "C-c C-e RET")
    (should-not ladybird-command-mode)
    (ladybird-render-test-keys-in-page "C-c C-e C-c C-j")
    (should-not ladybird-command-mode)
    (ladybird-render-test-keys-in-page "C-c C-e C-c C-e")
    (should-not ladybird-command-mode)
    (ladybird-render-test-keys-in-page "C-c C-j")
    (should-not ladybird-command-mode)
    (should-not (ladybird-test-sent))
    (let ((ladybird-initial-mode 'command))
      (with-current-buffer (ladybird--make-view-buffer conn 2 "mock://2")
        (should ladybird-command-mode)))
    (with-current-buffer (ladybird--make-view-buffer conn 3 "mock://3")
      (should-not ladybird-command-mode))
    (should (eq (eval (car (get 'ladybird-initial-mode 'standard-value)) t)
                'command))))

(ert-deftest ladybird-render-test-field-focus ()
  ;; A text field that gets the focus turns command mode off until it
  ;; loses the focus; a switch by hand in between stays.
  (ladybird-render-test-with-view
    (let* ((calls nil)
           (ladybird-field-focus-functions
            (list #'ladybird-follow-field-focus
                  (lambda (&rest args) (push args calls))))
           (ime (lambda (enabled &optional activation)
                  ;; Another buffer is current while a message arrives.
                  (with-temp-buffer
                    (ladybird-test-receive
                     conn `((type . "ime") (view . 1) (enabled . ,enabled)
                            (activation . ,(if activation t :false))
                            (caret . :null)))))))
      (ladybird-command-mode 1)
      (funcall ime t)
      (should-not ladybird-command-mode)
      (should (equal calls '((t nil))))
      (funcall ime t)
      (should (equal calls '((t nil))))
      ;; A field focused without user input is reported again when the
      ;; user first clicks or types, and not when the activation ends.
      (funcall ime t t)
      (should (equal calls '((t t) (t nil))))
      (funcall ime t)
      (should (= (length calls) 2))
      (funcall ime :false)
      (should ladybird-command-mode)
      (should (equal (car calls) '(nil nil)))
      (funcall ime :false)
      (should (= (length calls) 3))
      ;; Command mode switched on in a field stays while a field has the
      ;; focus, also through the first click in an autofocused one; page
      ;; mode switched on after it ends as the field's would.
      (funcall ime t)
      (should-not ladybird-command-mode)
      (ladybird-command-mode 1)
      (funcall ime t t)
      (should (equal (car calls) '(t t)))
      (should ladybird-command-mode)
      (ladybird-page-mode)
      (funcall ime :false)
      (should ladybird-command-mode)
      ;; With no field focused the switch by hand is done with.
      (funcall ime t)
      (ladybird-command-mode 1)
      (funcall ime :false)
      (should ladybird-command-mode)
      (funcall ime t t)
      (should-not ladybird-command-mode)
      (funcall ime :false)
      (should ladybird-command-mode)
      ;; C-c C-j or C-u - C-c C-e in page mode changes nothing.
      (ladybird-page-mode)
      (funcall ime t)
      (ladybird-page-mode)
      (ladybird-command-mode -1)
      (funcall ime :false)
      (should-not ladybird-command-mode)
      (ladybird-command-mode 1)
      ;; A hint chooses the field over command mode switched on by hand.
      (funcall ime t t)
      (ladybird-command-mode 1)
      (ladybird--enter-field t)
      (should-not ladybird-command-mode)
      (funcall ime :false)
      (should ladybird-command-mode)
      (ladybird-page-mode)
      ;; Page mode switched on by hand stays when a field loses the focus.
      (funcall ime t)
      (funcall ime :false)
      (should-not ladybird-command-mode)
      ;; Without `ladybird-follow-field-focus' the mode stays.
      (ladybird-command-mode 1)
      (let ((ladybird-field-focus-functions nil))
        (funcall ime t)
        (funcall ime :false))
      (should ladybird-command-mode)
      ;; The README's function that waits for the user.
      (let ((ladybird-field-focus-functions
             (list (lambda (focused activation)
                     (when (or activation (not focused))
                       (ladybird-follow-field-focus focused))))))
        (funcall ime t)
        (should ladybird-command-mode)
        (funcall ime t t)
        (should-not ladybird-command-mode)
        (funcall ime :false)
        (should ladybird-command-mode))
      ;; A function that signals is reported and the others still run.
      (let ((ladybird-field-focus-functions
             (list (lambda (&rest _) (error "Boom"))
                   #'ladybird-follow-field-focus)))
        (should (equal (ladybird-render-test-messages (funcall ime t))
                       '("ladybird-field-focus-functions: (error \"Boom\")")))
        (should-not ladybird-command-mode))
      ;; A forgotten view takes its field with it.
      (setq calls nil)
      (ladybird--forget-view)
      (should (equal calls '((nil nil))))
      (should ladybird-command-mode)
      (should-not ladybird--field-focused))))

(ert-deftest ladybird-render-test-field-focus-kill ()
  ;; Killing a buffer whose field has the focus calls no hook.
  (ladybird-render-test-with-view
    (let* ((calls nil)
           (ladybird-field-focus-functions
            (list #'ladybird-follow-field-focus
                  (lambda (&rest args) (push args calls)))))
      ;; Nor does a view the server closes.
      (let ((other (ladybird--make-view-buffer conn 2 "mock://2")))
        (ladybird-test-receive conn '((type . "ime") (view . 2) (enabled . t)
                                      (activation . t) (caret . :null)))
        (should (equal calls '((t t))))
        (ladybird-test-receive conn '((type . "view_closed") (view . 2)
                                      (reason . "client")))
        (should-not (buffer-live-p other))
        (should (equal calls '((t t)))))
      (ladybird-test-receive conn '((type . "ime") (view . 1) (enabled . t)
                                    (activation . t) (caret . :null)))
      (should (equal calls '((t t) (t t))))
      (kill-buffer buffer)
      (should (= (length calls) 2)))))

(ert-deftest ladybird-render-test-field-focus-welcome ()
  ;; A view the server keeps keeps its field; one of a new server
  ;; process reports its fields gone.
  (ladybird-render-test-with-view
    (let* ((calls nil)
           (ladybird-field-focus-functions
            (list #'ladybird-follow-field-focus
                  (lambda (&rest args) (push args calls)))))
      (ladybird-command-mode 1)
      (ladybird-test-receive conn '((type . "ime") (view . 1) (enabled . t)
                                    (activation . t) (caret . :null)))
      (should-not ladybird-command-mode)
      (ladybird--on-welcome conn '((views . (((view . 1) (url . "mock://one"))))))
      (should (eq ladybird--field-focused 'user))
      (should (equal calls '((t t))))
      ;; A function may kill another page buffer, which then stays out.
      (let ((other (ladybird--make-view-buffer conn 2 "mock://2"))
            (ladybird-field-focus-functions
             (cons (lambda (focused _)
                     (unless focused
                       (kill-buffer (get-buffer "*ladybird: mock://2*"))))
                   ladybird-field-focus-functions)))
        (ladybird-test-receive conn '((type . "ime") (view . 2) (enabled . t)
                                      (activation . t) (caret . :null)))
        (setq calls nil)
        (setf (ladybird--conn-server-changed conn) t)
        (ladybird--on-welcome conn '((views . nil)))
        (should-not (buffer-live-p other))
        (should (equal calls '((nil nil))))
        (should ladybird-command-mode)))))

(ert-deftest ladybird-render-test-field-focus-buffers ()
  ;; Each function runs in the page buffer, and none after one that
  ;; kills it.
  (ladybird-render-test-with-view
    (let* ((other (ladybird--make-view-buffer conn 2 "mock://2"))
           (where nil)
           (ladybird-field-focus-functions
            (list (lambda (&rest _) (set-buffer other))
                  (lambda (&rest _) (push (current-buffer) where))
                  (lambda (focused _) (unless focused (kill-buffer)))
                  (lambda (&rest _) (push (current-buffer) where)))))
      (ladybird-test-receive conn '((type . "ime") (view . 1) (enabled . t)
                                    (activation . t) (caret . :null)))
      (should (equal where (list buffer buffer)))
      (setq where nil)
      (with-current-buffer other
        (ladybird-test-receive conn '((type . "ime") (view . 1)
                                      (enabled . :false) (activation . :false)
                                      (caret . :null)))
        (should (eq (current-buffer) other)))
      (should-not (buffer-live-p buffer))
      (should (equal where (list buffer))))))

(defun ladybird-render-test-keys-in-page (keys)
  "Type KEYS, a string for `kbd', in the page buffer shown in the window."
  (execute-kbd-macro (kbd keys)))

(ert-deftest ladybird-render-test-send-key ()
  (ladybird-render-test-with-view
    (ladybird--send-key '("Return" 10 0))
    (should (equal (ladybird-test-sent)
                   '(((type . "key") (view . 1) (kind . "down") (key . "Return")
                      (code_point . 10) (modifiers . 0) (repeat))
                     ((type . "key") (view . 1) (kind . "up") (key . "Return")
                      (code_point . 10) (modifiers . 0)))))
    (setq ladybird-test-sent nil)
    (ladybird--send-key '(text "héllo"))
    (should (equal (ladybird-test-sent)
                   '(((type . "text") (view . 1) (text . "héllo")))))))

(defun ladybird-render-test-key-downs ()
  "Return the keys sent as (KEY CODE-POINT MODIFIERS) of their presses, or text."
  (delq nil (mapcar (lambda (m)
                      (cond ((alist-get 'text m))
                            ((equal (alist-get 'kind m) "down")
                             (list (alist-get 'key m) (alist-get 'code_point m)
                                   (alist-get 'modifiers m)))))
                    (ladybird-test-sent))))

(ert-deftest ladybird-render-test-page-keys ()
  (ladybird-render-test-with-view
    (dolist (last-command-event (list ?H ?! ?\r ?é 'C-left 'lshift))
      (ladybird-send-key))
    (should (equal (mapcar (lambda (m)
                             (or (alist-get 'text m)
                                 (list (alist-get 'kind m) (alist-get 'key m)
                                       (alist-get 'code_point m)
                                       (alist-get 'modifiers m))))
                           (ladybird-test-sent))
                   '(("down" "H" 72 1) ("up" "H" 72 1)
                     ("down" "ExclamationPoint" 33 0)
                     ("up" "ExclamationPoint" 33 0)
                     ("down" "Return" 10 0) ("up" "Return" 10 0)
                     "é"
                     ("down" "Left" 0 2) ("up" "Left" 0 2))))
    ;; Typed through the command loop, with no mode to switch first.
    (ladybird-render-test-show)
    (ladybird-render-test-keys-in-page "H i SPC 5 - q RET <f5>")
    (should (equal (ladybird-render-test-key-downs)
                   '(("H" 72 1) ("I" 105 0) ("Space" 32 0) ("5" 53 0)
                     ("Minus" 45 0) ("Q" 113 0) ("Return" 10 0) ("F5" 0 0))))
    ;; A numeric prefix argument repeats a key; C-u stays Emacs's.
    (setq ladybird-test-sent nil)
    (ladybird-render-test-keys-in-page "C-u 3 a C-u C-n")
    (should (equal (ladybird-render-test-key-downs)
                   '(("A" 97 0) ("A" 97 0) ("A" 97 0)
                     ("Down" 0 0) ("Down" 0 0) ("Down" 0 0) ("Down" 0 0))))
    ;; A keyboard macro replays the keys.
    (setq ladybird-test-sent nil)
    (let ((last-kbd-macro (kbd "x y")))
      (execute-kbd-macro last-kbd-macro 2))
    (should (equal (mapcar #'car (ladybird-render-test-key-downs))
                   '("X" "Y" "X" "Y")))
    ;; ESC and a key, as a terminal sends Meta, is the Meta key.
    (setq ladybird-test-sent nil)
    (ladybird-render-test-keys-in-page "ESC b ESC f")
    (should (equal (ladybird-render-test-key-downs) '(("Left" 0 2) ("Right" 0 2))))))

(defun ladybird-render-test-edit-keys (&rest keys)
  "Run `ladybird-send-edit-key' for each of KEYS; return what was sent.
A key press is (KEY MODIFIERS), an edit message its operation."
  (setq ladybird-test-sent nil)
  (dolist (key keys)
    (let ((last-command-event (aref (key-parse key) 0)))
      (ladybird-send-edit-key)))
  (delq nil (mapcar (lambda (m)
                      (pcase (alist-get 'type m)
                        ("edit" (alist-get 'op m))
                        ("key" (and (equal (alist-get 'kind m) "down")
                                    (list (alist-get 'key m)
                                          (alist-get 'modifiers m))))))
                    (ladybird-test-sent))))

(ert-deftest ladybird-render-test-edit-keys ()
  (ladybird-render-test-with-view
    (should (eq (ladybird--platform) 'other))
    (should (equal (ladybird-render-test-edit-keys
                    "C-a" "C-e" "C-d" "C-k" "M-b" "M-f" "M-d" "M-DEL"
                    "C-<backspace>" "C-z" "C-/" "C-?")
                   '(("Home" 0) ("End" 0) ("Delete" 0) ("End" 1) ("Delete" 0)
                     ("Left" 2) ("Right" 2) ("Delete" 2) ("Backspace" 2)
                     ("Backspace" 2) "undo" "undo" "redo")))
    (should (equal (ladybird-render-test-edit-keys
                    "C-n" "C-p" "C-b" "C-f" "C-v" "M-v" "M-<" "M->")
                   '(("Down" 0) ("Up" 0) ("Left" 0) ("Right" 0)
                     ("PageDown" 0) ("PageUp" 0) ("Home" 2) ("End" 2))))
    ;; Every press is released.
    (ladybird-render-test-edit-keys "C-k")
    (should (equal (mapcar (lambda (m) (alist-get 'kind m)) (ladybird-test-sent))
                   '("down" "up" "down" "up")))
    ;; A server on macOS moves and deletes by words with the alt key and
    ;; reaches the ends with the command key.
    (setf (ladybird--conn-server-info conn)
          '((host . ((hostname . "mac") (platform . "macos")))))
    (should (eq (ladybird--platform) 'macos))
    (should (equal (ladybird-render-test-edit-keys
                    "C-a" "C-e" "C-k" "M-b" "M-f" "M-d" "M-DEL" "M-<backspace>"
                    "C-<backspace>" "C-z")
                   '(("Home" 0) ("End" 0) ("End" 1) ("Delete" 0) ("Left" 4)
                     ("Right" 4) ("Delete" 4) ("Backspace" 4) ("Backspace" 4)
                     ("Backspace" 4) "undo")))
    (should (equal (ladybird-render-test-edit-keys
                    "C-n" "C-p" "C-b" "C-f" "C-v" "M-v" "M-<" "M->")
                   '(("Down" 0) ("Up" 0) ("Left" 0) ("Right" 0)
                     ("PageDown" 0) ("PageUp" 0) ("Up" 8) ("Down" 8))))
    ;; A key without a translation goes as it is.
    (should (equal (ladybird-render-test-edit-keys "C-o") '(("O" 2))))))

(ert-deftest ladybird-render-test-send-next-key ()
  ;; C-c C-q sends the next key as it is, whatever Emacs binds it to.
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (let ((keys nil)
          (sequence nil))
      (cl-letf (((symbol-function 'read-key)
                 (lambda (&rest _)
                   (setq sequence (vconcat keys))
                   (prog1 (car keys) (setq keys nil))))
                ((symbol-function 'this-command-keys-vector)
                 (lambda () sequence)))
        (dolist (case `((,(aref (kbd "C-x") 0) ("X" 120 2))
                        (?\C-g ("G" 103 2))
                        (,(aref (kbd "C-s") 0) ("S" 115 2))
                        (,(aref (kbd "C-a") 0) ("A" 97 2))
                        (f5 ("F5" 0 0))
                        (,(aref (kbd "M-x") 0) ("X" 120 4))))
          (setq keys (list (car case))
                ladybird-test-sent nil)
          (ladybird-send-next-key)
          (should (equal (ladybird-render-test-key-downs) (list (cadr case)))))
        ;; ESC and a key read as one sequence, as a terminal sends Meta.
        (setq keys (list ?\e ?x) ladybird-test-sent nil)
        (ladybird-send-next-key)
        (should (equal (ladybird-render-test-key-downs) '(("X" 120 4))))
        ;; A lone ESC is Escape.
        (setq keys (list ?\e) ladybird-test-sent nil)
        (ladybird-send-next-key)
        (should (equal (ladybird-render-test-key-downs) '(("Escape" 27 0))))
        ;; A prefix argument repeats it.
        (setq keys (list ?\C-x) ladybird-test-sent nil)
        (ladybird-send-next-key 2)
        (should (= (length (ladybird-render-test-key-downs)) 2))
        ;; A mouse event is handled as usual.
        (let ((unread-command-events nil)
              (click `(mouse-1 ,(ladybird-render-test-posn 3 3))))
          (setq keys (list click) ladybird-test-sent nil)
          (ladybird-send-next-key)
          (should-not (ladybird-test-sent))
          (should (equal unread-command-events (list click))))))
    ;; In a graphical frame the event is read as it is, past mouse movement.
    (let ((events (list `(mouse-movement ,(ladybird-render-test-posn 1 1)) ?\C-x)))
      (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                ((symbol-function 'read-event) (lambda (&rest _) (pop events))))
        (setq ladybird-test-sent nil)
        (ladybird-send-next-key)
        (should (equal (ladybird-render-test-key-downs) '(("X" 120 2))))))
    ;; Through the command loop.
    (setq ladybird-test-sent nil)
    (ladybird-render-test-keys-in-page "C-c C-q C-s a C-c C-q C-c")
    (should (equal (ladybird-render-test-key-downs)
                   '(("S" 115 2) ("A" 97 0) ("C" 99 2))))))

(ert-deftest ladybird-render-test-focus-and-zoom ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (ladybird-render-test-keys-in-page "C-c C-n C-u 2 C-c C-p")
    (should (equal (ladybird-render-test-key-downs)
                   '(("Tab" 9 0) ("Tab" 9 1) ("Tab" 9 1))))
    ;; C-x C-+ zooms, and + - 0 alone go on zooming as text-scale-adjust
    ;; does; the next other key goes to the page again.
    (setq ladybird-test-sent nil)
    (ladybird-render-test-keys-in-page
     "C-x C-+ + = - 0 C-x C-- C-x C-0 C-x C-= <kp-add> <kp-subtract> <kp-0> a")
    (should (equal (mapcar (lambda (m) (or (alist-get 'op m) (alist-get 'key m)))
                           (seq-filter (lambda (m)
                                         (member (alist-get 'kind m) '(nil "down")))
                                       (ladybird-test-sent)))
                   '("in" "in" "in" "out" "reset" "out" "reset" "in" "in" "out" "reset"
                     "A")))))

(ert-deftest ladybird-render-test-describe-mode ()
  ;; C-h m lists the commands, not the generated mouse and key bindings.
  (ladybird-render-test-with-view
    (dolist (command-mode '(nil t))
      (ladybird-command-mode (if command-mode 1 -1))
      (save-window-excursion
        (let ((help-window-select nil))
          (describe-mode buffer)
          (with-current-buffer (help-buffer)
            (let* ((end (save-excursion
                          (goto-char (point-min))
                          (if (re-search-forward "^Global minor mode" nil t)
                              (match-beginning 0)
                            (point-max))))
                   (text (buffer-substring-no-properties (point-min) end)))
              (ert-info ((format "command mode %s:\n%s" command-mode text))
                (should (string-match-p "C-c C-o  activate a link" text))
                (should-not (string-match-p
                             "down-mouse\\|wheel-\\|kp-[0-9]\\|kp-add\\|mouse-movement\\|<f5>"
                             text))
                (should (< (length (string-lines text)) (if command-mode 150 80)))
                (should (equal (string-match-p "q\t+ladybird-quit" text)
                               (and command-mode
                                    (string-match-p "q\t+ladybird-quit" text))))))))))
    (ladybird-command-mode -1)))

(ert-deftest ladybird-render-test-paste ()
  (ladybird-render-test-with-view
    (kill-new (propertize "pasted ✓" 'face 'bold))
    (ladybird-yank)
    (ladybird-xterm-paste '(xterm-paste "from the terminal"))
    (cl-letf (((symbol-function 'read-from-kill-ring) (lambda (_) "older")))
      (call-interactively (key-binding (kbd "M-y"))))
    (ladybird-select-all)
    (call-interactively (key-binding (kbd "C-w")))
    (should (equal (ladybird-test-sent)
                   '(((type . "paste") (view . 1) (text . "pasted ✓"))
                     ((type . "paste") (view . 1) (text . "from the terminal"))
                     ((type . "paste") (view . 1) (text . "older"))
                     ((type . "edit") (view . 1) (op . "select_all"))
                     ((type . "edit") (view . 1) (op . "cut")))))))

(ert-deftest ladybird-render-test-copy-selection ()
  (ladybird-render-test-with-view
    (ladybird-copy-selection)
    (let ((request (car (ladybird-test-sent))))
      (should (equal (alist-get 'type request) "request_selection"))
      (should (equal (alist-get 'view request) 1))
      (ladybird-test-receive conn `((type . "selection") (view . 1)
                                  (request . ,(alist-get 'request request))
                                  (text . "chosen")))
      (should (equal (current-kill 0) "chosen")))
    ;; A selection nobody asked for is kept too.
    (ladybird-test-receive conn '((type . "selection") (view . 1) (request . 99)
                                (text . "unasked")))
    (should (equal (current-kill 0) "unasked"))))


;;; C4: page events, dialogs and pickers

(defun ladybird-render-test-request (type &rest fields)
  "Return a request message of TYPE with id 5 for view 1 and FIELDS."
  `((type . ,type) (view . 1) (id . 5) ,@fields))

(ert-deftest ladybird-render-test-alert ()
  (ladybird-render-test-with-view
    (let* ((alert (ladybird-render-test-request
                   "dialog" '(kind . "alert") '(message . "Hi")
                   '(origin . "https://example.org")))
           (messages (ladybird-render-test-messages
                       (ladybird-test-receive conn alert))))
      (should (equal messages '("https://example.org: Hi")))
      (should (equal (ladybird-test-sent)
                     '(((type . "dialog_closed") (view . 1) (id . 5)
                        (accepted . t)))))
      (setq ladybird-test-sent nil)
      (let ((ladybird-alert-style 'prompt)
            (prompt nil))
        (ladybird-render-test-prompting
          (cl-letf (((symbol-function 'read-key)
                     (lambda (text) (setq prompt text) ?x)))
            (ladybird-test-receive conn alert)))
        (should (string-prefix-p "https://example.org: Hi" prompt))
        (should (equal (ladybird-test-sent)
                       '(((type . "dialog_closed") (view . 1) (id . 5)
                          (accepted . t)))))))))

(ert-deftest ladybird-render-test-confirm ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (dolist (case '(("confirm" t t) ("confirm" nil nil)
                      ("beforeunload" t t) ("confirm" quit nil)))
        (pcase-let ((`(,kind ,answer ,accepted) case))
          (setq ladybird-test-sent nil)
          (cl-letf (((symbol-function 'y-or-n-p)
                     (lambda (_prompt)
                       (if (eq answer 'quit) (signal 'quit nil) answer))))
            (ladybird-test-receive
             conn (ladybird-render-test-request "dialog" `(kind . ,kind)
                                              '(message . "Sure?"))))
          (should (equal (ladybird-test-sent)
                         `(((type . "dialog_closed") (view . 1) (id . 5)
                            (accepted . ,accepted))))))))))

(ert-deftest ladybird-render-test-prompt ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (let ((seen nil)
            (prompt (ladybird-render-test-request
                     "dialog" '(kind . "prompt") '(message . "Name")
                     '(default . "nobody"))))
        (cl-letf (((symbol-function 'read-string)
                   (lambda (prompt &optional initial &rest _)
                     (setq seen (list prompt initial))
                     "Ada ✓")))
          (ladybird-test-receive conn prompt))
        (should (equal seen '("*ladybird: mock://one*: Name: " "nobody")))
        (should (equal (ladybird-test-sent)
                       '(((type . "dialog_closed") (view . 1) (id . 5)
                          (accepted . t) (text . "Ada ✓")))))
        (setq ladybird-test-sent nil)
        (cl-letf (((symbol-function 'read-string)
                   (lambda (&rest _) (signal 'quit nil))))
          (ladybird-test-receive conn prompt))
        (should (equal (ladybird-test-sent)
                       '(((type . "dialog_closed") (view . 1) (id . 5)
                          (accepted)))))))))

(ert-deftest ladybird-render-test-dialog-is-deferred ()
  ;; A prompt opens from a timer, not from the process filter.
  (ladybird-render-test-with-view
    (progn
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (_) (ert-fail "prompted from the filter"))))
        (ladybird-test-receive
         conn (ladybird-render-test-request "dialog" '(kind . "confirm"))
         (ladybird-render-test-state '(title . "Later"))))
      (should-not (ladybird-test-sent "dialog_closed"))
      ;; The record after the dialog was handled.
      (should (equal (buffer-name) "*ladybird: Later*"))
      (let ((timer (seq-find (lambda (timer)
                               (eq (timer--function timer) #'ladybird--run-prompt))
                             timer-list)))
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
          (ladybird-test-run-timer timer)))
      (should (equal (ladybird-test-sent "dialog_closed")
                     '(((type . "dialog_closed") (view . 1) (id . 5)
                        (accepted . t))))))))

(defconst ladybird-render-test-select
  (ladybird-render-test-request
   "select" '(x . 1) '(y . 2) '(min_width . 100)
   '(items . [((id . 1) (label . "One"))
              ((id . 2) (label . "Two") (selected . t))
              ((separator . t))
              ((id . 3) (label . "Three") (disabled . t))
              ((id . 4) (label . "Four") (group . "More"))
              ((id . 5) (label . "One"))]))
  "A select request.")

(ert-deftest ladybird-render-test-select ()
  (ladybird-render-test-with-view
    (should (equal (ladybird--select-candidates
                    (alist-get 'items ladybird-render-test-select))
                   '(("One" 1 nil) ("Two" 2 t) ("More / Four" 4 nil)
                     ("One (2)" 5 nil))))
    (ladybird-render-test-prompting
      (let ((seen nil))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt collection &optional _predicate require
                                   _initial _history default &rest _)
                     (setq seen (list prompt (all-completions "" collection)
                                      require default))
                     "More / Four")))
          (ladybird-test-receive conn ladybird-render-test-select))
        (should (equal seen '("Select (default Two): "
                              ("One" "Two" "More / Four" "One (2)") t "Two")))
        (should (equal (ladybird-test-sent)
                       '(((type . "select_closed") (view . 1) (id . 5)
                          (item . 4)))))
        (setq ladybird-test-sent nil)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _) (signal 'quit nil))))
          (ladybird-test-receive conn ladybird-render-test-select))
        (should (equal (ladybird-test-sent)
                       '(((type . "select_closed") (view . 1) (id . 5)
                          (item)))))))))

(ert-deftest ladybird-render-test-file-picker ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (let ((files '("/tmp/a.txt" "~/b.txt"))
            (more '(t nil)))
        (cl-letf (((symbol-function 'read-file-name)
                   (lambda (&rest _) (pop files)))
                  ((symbol-function 'y-or-n-p) (lambda (_) (pop more))))
          (ladybird-test-receive
           conn (ladybird-render-test-request "file_picker" '(multiple . :false)))
          (should (equal (ladybird-test-sent)
                         '(((type . "file_picker_closed") (view . 1) (id . 5)
                            (paths . ["/tmp/a.txt"])))))
          (setq ladybird-test-sent nil
                files '("/tmp/a.txt" "~/b.txt"))
          (ladybird-test-receive
           conn (ladybird-render-test-request "file_picker" '(multiple . t)))
          (should (equal (alist-get 'paths (car (ladybird-test-sent)))
                         (vector "/tmp/a.txt" (expand-file-name "~/b.txt")))))
        (setq ladybird-test-sent nil)
        (cl-letf (((symbol-function 'read-file-name)
                   (lambda (&rest _) (signal 'quit nil))))
          (ladybird-test-receive
           conn (ladybird-render-test-request "file_picker")))
        (should (equal (ladybird-test-sent)
                       '(((type . "file_picker_closed") (view . 1) (id . 5)
                          (paths . [])))))))))

(ert-deftest ladybird-render-test-file-picker-remote ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (let* ((remote (ladybird-test-connect
                      '("far" (:kind tcp :host "far" :port 9000))))
             (prompt nil))
        (ladybird--make-view-buffer remote 1 "mock://far")
        (cl-letf (((symbol-function 'read-string)
                   (lambda (text &rest _) (setq prompt text) "/srv/file")))
          (ladybird-test-receive
           remote (ladybird-render-test-request "file_picker")))
        (should (equal prompt "Path on far, the server's machine: "))
        (should (equal (ladybird-test-sent)
                       '(((type . "file_picker_closed") (view . 1) (id . 5)
                          (paths . ["/srv/file"])))))))))

(defvar org-read-date-popup-calendar)
(declare-function ladybird-date-read "ladybird-date" (type value min max))
(declare-function ladybird-date--text "ladybird-date"
                  (text type default now &optional chosen instead))
(declare-function ladybird-date--parse "ladybird-date" (value type now))
(declare-function ladybird-date--value "ladybird-date" (decoded type))

(ert-deftest ladybird-render-test-color-and-date ()
  (require 'ladybird-date)
  (ladybird-render-test-with-view
    (should (equal (ladybird--color-hex "#00ff00") "#00ff00"))
    (should (equal (ladybird--color-hex "#0000ffff0000") "#00ff00"))
    (should-not (ladybird--color-hex "no such colour"))
    (ladybird-render-test-prompting
      (cl-letf (((symbol-function 'read-color) (lambda (&rest _) "#00ff00")))
        (ladybird-test-receive
         conn (ladybird-render-test-request "color_picker" '(current . "#ff0000"))))
      (cl-letf (((symbol-function 'read-color)
                 (lambda (&rest _) (signal 'quit nil))))
        (ladybird-test-receive conn (ladybird-render-test-request "color_picker")))
      (let ((dates '("2026-11-09" ""))
            (org-read-date-popup-calendar nil))
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (pop dates))))
          (dotimes (_ 2)
            (ladybird-test-receive
             conn (ladybird-render-test-request
                   "date_picker" '(input_type . "date") '(value . "2026-01-02")
                   '(min . "") '(max . "")))))
        (cl-letf (((symbol-function 'read-string)
                   (lambda (&rest _) (signal 'quit nil))))
          (ladybird-test-receive
           conn (ladybird-render-test-request
                 "date_picker" '(input_type . "date") '(value . "2026-01-02"))))))
    (should (equal (ladybird-test-sent)
                   '(((type . "color_picker_closed") (view . 1) (id . 5)
                      (color . "#00ff00"))
                     ((type . "color_picker_closed") (view . 1) (id . 5)
                      (color))
                     ((type . "date_picker_closed") (view . 1) (id . 5)
                      (value . "2026-11-09"))
                     ((type . "date_picker_closed") (view . 1) (id . 5)
                      (value . "2026-01-02"))
                     ((type . "date_picker_closed") (view . 1) (id . 5)
                      (value)))))))

(ert-deftest ladybird-render-test-date-text ()
  ;; What a text stands for, on a Tuesday.
  (require 'ladybird-date)
  (pcase-dolist
      (`(,type ,default ,now . ,texts)
       '(("date" "2026-12-24" "2026-12-22T13:00"
          ("" "2026-12-24") ("2026-12-31" "2026-12-31") ("2026/12/31" "2026-12-31")
          ("31.12.2026" "2026-12-31") ("31.12.26" "2026-12-31") ("31.12" "2026-12-31")
          ("12/31/2026" "2026-12-31") ("31/12/2026" "2026-12-31") ("5/6" "2027-05-06")
          ("5.6." "2027-06-05") ("12.5.1965" "1965-05-12") ("12.5.2041" "2041-05-12")
          ("31 Dec" "2026-12-31") ("dec 31 2027" "2027-12-31") ("21 dec" "2027-12-21")
          ("29.2." "2028-02-29") ("Fri, 1 Jan 2027" "2027-01-01") ("fri 25" "2026-12-25")
          ("fri" "2026-12-25") ("tue" "2026-12-29") ("-tue" "2026-12-15")
          ("+2tue" "2027-01-05") ("today" "2026-12-22") ("." "2026-12-22")
          ("Tomorrow" "2026-12-23") ("yesterday" "2026-12-21") ("+2d" "2026-12-24")
          ("+2" "2026-12-24") ("++2d" "2026-12-26") ("-1w" "2026-12-15")
          ("+1m" "2027-01-22") ("+1y" "2027-12-22") ("22" "2026-12-22")
          ("5" "2027-01-05") ("w53" "2026-12-28") ("w3" "2027-01-18")
          ("nonsense") ("tomorow") ("+") ("+90min") ("2026-13-01") ("31.2.2026")
          ("32") ("0") ("32.5.") ("dec 32") ("12/32") ("mon 25") ("fri tomorrow")
          ("5 6 2026") ("2026") ("jan 2027") ("31 dec 1430") ("14:30") ("w54")
          ("2027-w53") ("2026-12/31"))
         ("time" "09:15" "2026-12-22T13:00"
          ("" "09:15") ("14:30" "14:30") ("2:30 PM" "14:30") ("2pm" "14:00")
          ("12am" "00:00") ("12 pm" "12:00") ("1430" "14:30") ("930" "09:30")
          ("9" "09:00") ("14:30:15" "14:30:15") ("+2h" "11:15") ("-1h" "08:15")
          ("24:00") ("2570") ("13pm") ("0am") ("tomorrow") ("+1d") ("9 10") ("9 +2h"))
         ("datetime-local" "2026-12-24T09:00" "2026-12-22T13:00"
          ("" "2026-12-24T09:00") ("2026-12-31T14:30" "2026-12-31T14:30")
          ("31.12. 14:30" "2026-12-31T14:30") ("14:30" "2026-12-24T14:30")
          ("14:30 tomorrow" "2026-12-23T14:30") ("fri 9:15" "2026-12-25T09:15")
          ("fri 1.1.2027 2 pm" "2027-01-01T14:00") ("+1d" "2026-12-23T09:00")
          ("+20h" "2026-12-25T05:00") ("28.3.2027 2:30" "2027-03-28T02:30")
          ("tomorrow 1430") ("1430") ("5 jan 1430") ("fri 9") ("fri 8")
          ("14:00 15:00"))
         ("month" "2026-05" "2026-12-31T13:00"
          ("" "2026-05") ("2027-02" "2027-02") ("2/2027" "2027-02") ("02.2027" "2027-02")
          ("feb 2027" "2027-02") ("2 2027" "2027-02") ("dec" "2026-12") ("nov" "2027-11")
          ("3" "2027-03") ("+2m" "2027-02") ("++1m" "2026-06") ("24.5.2027" "2027-05")
          ("5 jan 2027" "2027-01") ("31 dec" "2026-12") ("13") ("12/28"))
         ("week" "2026-W52" "2026-12-22T13:00"
          ("" "2026-W52") ("2027-W03" "2027-W03") ("w3" "2027-W03") ("3" "2027-W03")
          ("53" "2026-W53") ("+1w" "2026-W53") ("1.1.2027" "2026-W53")
          ("Fri, 1 Jan 2027" "2026-W53") ("60") ("3/27"))))
    (let* ((now (ladybird-date--parse now "datetime-local" (decode-time)))
           (default (ladybird-date--parse default type now)))
      (pcase-dolist (`(,text ,value) texts)
        (ert-info ((format "%S for a %s" text type))
          (let ((time (ladybird-date--text text type default now)))
            (should (equal (and time (ladybird-date--value time type)) value)))))
      (when (equal type "datetime-local")
        ;; The calendar gives the date that the text has not, or the one
        ;; that was chosen after the text was typed.
        (pcase-dolist (`(,text ,instead ,value)
                       '(("" nil "2026-12-26T09:00") ("14:30" nil "2026-12-26T14:30")
                         ("+1d" nil "2026-12-23T09:00") ("+1d" t "2026-12-26T09:00")
                         ("31.12. 14:30" t "2026-12-26T14:30") ("14;30" t nil)))
          (ert-info ((format "%S with a date of the calendar" text))
            (let ((time (ladybird-date--text text type default now "2026-12-26" instead)))
              (should (equal (and time (ladybird-date--value time type)) value)))))))))

(defun ladybird-render-test-read-date (type value min max &rest texts)
  "Read an input of TYPE with VALUE, MIN and MAX, typing TEXTS one by one.
A text is a string or a vector of keys, typed after what the prompt has
already, and RET follows it.  Return the value and the prompts of the
texts after the first."
  (let* ((prompts nil)
         (minibuffer-setup-hook
          (list (lambda ()
                  (push (minibuffer-prompt) prompts)
                  (when (length> prompts (length texts))
                    (throw 'asked-again nil)))))
         (read (catch 'asked-again
                 (ert-simulate-keys (mapcan (lambda (text) (append text (list ?\r))) texts)
                   (ladybird-date-read type value min max)))))
    (should (length= prompts (length texts)))
    (cons read (cdr (nreverse prompts)))))

(ert-deftest ladybird-render-test-read-date ()
  (require 'ladybird-date)
  (dolist (org-read-date-popup-calendar '(t nil))
    ;; An empty text keeps the value as it is.
    (pcase-dolist (`(,type . ,value) '(("date" . "2026-12-24") ("month" . "2026-12")
                                       ("week" . "2026-W52") ("time" . "09:15:20.250")
                                       ("datetime-local" . "2026-12-24T09:15:20")))
      (should (equal (ladybird-render-test-read-date type value "" "" "") (list value))))
    (should (equal (ladybird-render-test-read-date "date" "" "" "" "31.12.2027")
                   '("2027-12-31")))
    ;; Without a value it is a day that the page takes, and what the page
    ;; has for a limit may be anything.
    (should (equal (ladybird-render-test-read-date "date" "" "" "2020-05-01" "")
                   '("2020-05-01")))
    (should (equal (ladybird-render-test-read-date "date" "" "%s" "2020" "31.12.2027")
                   '("2027-12-31")))
    (should (equal (ladybird-render-test-read-date "date" "" "0001-01-01" "" "1.6.1990")
                   '("1990-06-01"))))
  ;; A text that is no date, or none that the page takes, is asked for again.
  (let ((org-read-date-popup-calendar t)
        (label "Date from 2026-12-20 to 2026-12-31: Date+time [2026-12-24]: "))
    (should (equal (ladybird-render-test-read-date
                    "date" "2026-12-24" "2026-12-20" "2026-12-31"
                    "foo" "\C-a\C-k2027-01-01" "\C-a\C-k2026-12-31")
                   (list "2026-12-31"
                         (concat "Not understood.  " label)
                         (concat "Out of range.  " label)))))
  ;; Times can start before midnight and end after it.
  (should (equal (ladybird-render-test-read-date
                  "time" "23:00" "22:00" "02:00" "12:00" "\C-a\C-k1:00")
                 '("01:00" "Out of range.  Time from 22:00 to 02:00 (default 23:00): "))))

(defvar org-ans1)
(defvar org-read-date-minibuffer-local-map)
(declare-function org-read-date "org" (&optional with-time to-time from-string prompt
                                                 default-time default-input inactive))

(ert-deftest ladybird-render-test-read-date-calendar ()
  (require 'ladybird-date)
  (let* ((org-read-date-popup-calendar t)
         (enable-recursive-minibuffers t)
         (nested nil)
         (org-read-date-minibuffer-local-map
          (make-composed-keymap
           (define-keymap
             ;; What a click on the day does.
             "<f5>" (lambda ()
                      (interactive)
                      (setq org-ans1 "2026-12-25")
                      (exit-minibuffer))
             "<f6>" (lambda ()
                      (interactive)
                      (setq nested
                            (cons (org-read-date nil nil "2027-12-31")
                                  (ladybird-render-test-read-date
                                   "datetime-local" "2026-12-24T00:00" "" ""
                                   "31.12.27 14:30")))))
           org-read-date-minibuffer-local-map)))
    (pcase-dolist
        (`(,value . ,texts)
         '(("2026-12-25" [S-right])
           ;; The last thing done counts.
           ("2026-12-25" [?3 ?1 S-right])
           ("2026-12-31" [S-right ?3 ?1 ?. ?1 ?2 ?. ?2 ?6])
           ("2026-12-25" [S-right ?3 ?1 f5])
           ("2026-12-25" [?f ?o ?o f5])
           ;; The calendar works on when the text is refused.
           ("2026-12-25" "31.11.2026" [S-right])
           ;; Another prompt for a date can be open inside this one.
           ("2026-12-25" [f6 ?+ ?+ ?1 ?d])))
      (should (equal (car (apply #'ladybird-render-test-read-date
                                 "date" "2026-12-24" "" "" texts))
                     value)))
    (should (equal nested '("2027-12-31" "2027-12-31T14:30")))
    ;; The prompt goes on from the date chosen in the calendar when the
    ;; time is refused.
    (should (equal (car (ladybird-render-test-read-date
                         "datetime-local" "2026-12-24T09:00" "" "2026-12-31T12:00"
                         [S-down ?1 ?4 ?: ?3 ?0] "\C-a\C-k11:30"))
                   "2026-12-31T11:30"))))

(defmacro ladybird-render-test-answering (answer &rest body)
  "Run BODY with `ladybird--read-answer' prompts answered by ANSWER.
ANSWER is evaluated at each prompt: a string to return, or `quit'.
`ladybird-render-test-asked' is the list of (PROMPT CHOICES) of the
prompts, newest first."
  (declare (indent 1) (debug t))
  `(cl-letf (((symbol-function 'completing-read)
              (lambda (prompt collection &optional _predicate require &rest _)
                (push (list prompt collection require)
                      ladybird-render-test-asked)
                (let ((answer ,answer))
                  (if (eq answer 'quit) (signal 'quit nil) answer))))
             ((symbol-function 'discard-input)
              (lambda () (push 'discard-input ladybird-render-test-asked))))
     ,@body))

(defvar ladybird-render-test-asked nil
  "What the prompts of a test asked, newest first.")

(ert-deftest ladybird-render-test-permission ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (let ((request (ladybird-render-test-request
                      "permission" '(name . "geolocation")
                      '(origin . "https://example.org")))
            (ladybird-render-test-asked nil))
        (dolist (case '((("allow once") . "allow_once")
                        (("allow always") . "allow_always")
                        (("deny") . "deny")
                        ;; Nothing chosen.
                        (("") . "dismiss")
                        ((quit) . "dismiss")
                        ;; A part of a choice, or text typed for the page,
                        ;; answers nothing: the question is asked again.
                        (("d" "a" "allow a" "") . "dismiss")
                        (("d" "deny") . "deny")))
          (setq ladybird-test-sent nil
                ladybird-render-test-asked nil)
          (let ((answers (car case)))
            (ladybird-render-test-answering (pop answers)
              (ladybird-test-receive conn request)))
          (should (equal (ladybird-test-sent)
                         `(((type . "permission_closed") (view . 1) (id . 5)
                            (outcome . ,(cdr case))))))
          ;; Every question discards the keys typed before it.
          (should (= (seq-count (lambda (entry) (eq entry 'discard-input))
                                ladybird-render-test-asked)
                     (length (car case)))))
        ;; The answer is typed or completed in full: no require-match
        ;; that would complete a part of a choice on RET.
        (should (equal (take 2 (last ladybird-render-test-asked 2))
                       '(("Allow geolocation for https://example.org? \
(allow once, allow always, deny) "
                          ("allow once" "allow always" "deny") nil)
                         discard-input)))
        (should (equal (car (car ladybird-render-test-asked))
                       "Type a choice in full: Allow geolocation for \
https://example.org? (allow once, allow always, deny) "))
        ;; A request the page withdrew closes the prompt unanswered.
        (dolist (type '("permission_cancelled" "request_cancelled"))
          (setq ladybird-test-sent nil)
          (ladybird-render-test-answering
              ;; The prompt runs inside the process filter here, which
              ;; takes no further record: the handler is called.
              (progn (ladybird--handle-control conn `((type . ,type) (view . 1)
                                                      (id . 6)))
                     (should-not (ladybird-render-test-close-timer))
                     (ladybird--handle-control conn `((type . ,type) (view . 1)
                                                      (id . 5)))
                     (ladybird-test-run-timer (ladybird-render-test-close-timer))
                     (ert-fail "the prompt stayed open"))
            (ladybird-test-receive conn request))
          (should-not (ladybird-test-sent))
          ;; From the process filter the prompt closes from a timer.
          (let ((timer nil)
                (continued nil))
            (ladybird--call-prompt
             (lambda ()
               (ladybird-test-receive conn `((type . ,type) (view . 1) (id . 5)))
               (setq timer (ladybird-render-test-close-timer)
                     continued t))
             nil (list conn 1 5))
            (should continued)
            (should (equal (ladybird--open-prompt-key (car (timer--args timer)))
                           (list conn 1 5)))
            (cancel-timer timer)))))))

(ert-deftest ladybird-render-test-request-cancelled ()
  ;; A withdrawn request closes whichever kind of prompt is open, and one
  ;; that waits to be opened never opens; no answer is sent.
  (require 'ladybird-date)
  (ladybird-render-test-with-view
    (let ((ladybird--queued-prompts nil)
          (auth-sources nil))
      (ladybird-render-test-prompting
        (dolist (request (list (ladybird-render-test-request
                                "dialog" '(kind . "confirm"))
                               (ladybird-render-test-request
                                "dialog" '(kind . "prompt"))
                               ladybird-render-test-select
                               (ladybird-render-test-request "file_picker")
                               (ladybird-render-test-request "color_picker")
                               (ladybird-render-test-request "date_picker")
                               (ladybird-render-test-request
                                "external_url" '(url . "https://example.org"))
                               (ladybird-render-test-request
                                "authentication" '(origin . "https://example.org"))))
          ;; The prompt runs inside the process filter here, which takes
          ;; no further record: the handler is called.
          (let ((withdraw (lambda (&rest _)
                            (ladybird--handle-control
                             conn '((type . "request_cancelled") (view . 1) (id . 5)))
                            (ladybird-test-run-timer
                             (ladybird-render-test-close-timer))
                            (ert-fail "the prompt stayed open"))))
            (cl-letf (((symbol-function 'y-or-n-p) withdraw)
                      ((symbol-function 'read-string) withdraw)
                      ((symbol-function 'completing-read) withdraw)
                      ((symbol-function 'read-file-name) withdraw)
                      ((symbol-function 'read-color) withdraw)
                      ((symbol-function 'ladybird-date-read) withdraw))
              (ladybird-test-receive conn request)))
          (should-not (ladybird-test-sent))))
      ;; Queued, then withdrawn before the timer ran.
      (ladybird-test-receive
       conn (ladybird-render-test-request "dialog" '(kind . "confirm")))
      (should (= (length ladybird--queued-prompts) 1))
      (ladybird-test-receive conn '((type . "request_cancelled") (view . 1)
                                    (id . 5)))
      (should-not ladybird--queued-prompts)
      ;; An id nobody asked about is ignored.
      (ladybird-test-receive conn '((type . "request_cancelled") (view . 1)
                                    (id . 99)))
      (should-not (ladybird-test-sent))
      (dolist (timer timer-list)
        (when (memq (timer--function timer)
                    '(ladybird--close-dropped ladybird--run-prompt))
          (cancel-timer timer))))))

(ert-deftest ladybird-render-test-external-url ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (let* ((opened nil)
             (browse-url-secondary-browser-function
              (lambda (url &rest _) (push url opened)))
             (ladybird-render-test-asked nil)
             (request (lambda (url)
                        (ladybird-render-test-request
                         "external_url" `(url . ,url) '(application . "Mail")))))
        (dolist (case '(("open on server" . t) ("open here" . nil)
                        ("deny" . nil) ("" . nil) (quit . nil)))
          (setq ladybird-test-sent nil)
          (ladybird-render-test-answering (car case)
            (ladybird-test-receive conn (funcall request "mailto:a@example.org")))
          (should (equal (ladybird-test-sent)
                         `(((type . "external_url_closed") (view . 1) (id . 5)
                            (open . ,(cdr case)))))))
        (should (equal opened '("mailto:a@example.org")))
        (should (equal (take 2 ladybird-render-test-asked)
                       '(("Open mailto:a@example.org with Mail? \
(open on server, open here, deny) "
                          ("open on server" "open here" "deny") nil)
                         discard-input)))
        ;; A part of a choice is asked again.
        (setq ladybird-test-sent nil)
        (let ((answers (list "o" "open " "open on server")))
          (ladybird-render-test-answering (pop answers)
            (ladybird-test-receive conn (funcall request "mailto:a@example.org"))))
        (should (equal (alist-get 'open (car (ladybird-test-sent))) t))
        ;; Only web and mail addresses are opened here: for anything else
        ;; that choice is not offered, and it is refused if it is made.
        (dolist (url '("file:///etc/passwd" "javascript:alert(1)"
                       "x-apple-reminder://x" "/Applications/Calculator.app"
                       " https://example.org" "ssh://host"))
          (setq opened nil
                ladybird-test-sent nil
                ladybird-render-test-asked nil)
          (let ((answers (list "open here" "")))
            (ladybird-render-test-answering (pop answers)
              (ladybird-test-receive conn (funcall request url))))
          (should-not opened)
          (should (equal (nth 1 (car ladybird-render-test-asked))
                         '("open on server" "deny")))
          (should (equal (ladybird-test-sent)
                         '(((type . "external_url_closed") (view . 1) (id . 5)
                            (open))))))
        (should-not (ladybird--open-here-p nil))
        (should (ladybird--open-here-p "HTTPS://example.org/"))
        (should (ladybird--open-here-p "http://example.org/"))))))

(defmacro ladybird-render-test-logging-in (stored inputs &rest body)
  "Run BODY with the lines STORED in `auth-sources' and INPUTS typed.
INPUTS is evaluated once; each input answers a prompt for a user name or
a password, nil a quit.  The variable `asked' has the prompts, newest
first."
  (declare (indent 2) (debug t))
  `(ert-with-temp-file file
     :suffix ".authinfo"
     :text ,stored
     (require 'auth-source)
     (let ((auth-sources (list file))
           (auth-source-do-cache nil)
           (inputs ,inputs)
           (asked nil))
       (cl-flet ((answer (prompt default)
                   (push prompt asked)
                   (let ((input (pop inputs)))
                     (cond ((null input) (signal 'quit nil))
                           ((string-empty-p input) (or default ""))
                           (t input)))))
         (cl-letf (((symbol-function 'read-string)
                    (lambda (prompt &optional _initial _history default &rest _)
                      (answer prompt default)))
                   ((symbol-function 'read-passwd)
                    (lambda (prompt &rest _) (answer prompt nil))))
           ,@body)))))

(ert-deftest ladybird-render-test-authentication ()
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (cl-flet ((ask (origin &rest fields)
                  (setq ladybird-test-sent nil)
                  (ladybird-test-receive
                   conn (apply #'ladybird-render-test-request "authentication"
                               `(origin . ,origin)
                               (append fields '((secure . t) (cross_site . :false)))))
                  (pcase (ladybird-test-sent)
                    (`(((type . "authentication_closed") (view . 1) (id . 5) . ,given))
                     (mapcar #'cdr given))
                    (sent (ert-fail sent)))))
        ;; Nothing is stored.
        (ladybird-render-test-logging-in "" '("ada" "one" nil "ada" nil)
          (should (equal (ask "https://example.org") '("ada" "one")))
          (should (equal asked '("Password of ada for https://example.org: "
                                 "User name for https://example.org: ")))
          (should (equal (ask "https://example.org") nil))
          (should (equal (ask "https://example.org") nil))
          (should-not inputs))
        ;; What others can read, and what is not of the page, says so.
        (ladybird-render-test-logging-in "" '("ada" "one" "ada" "one")
          (ask "http://example.org" '(secure . :false))
          (should (equal (car asked) "Password of ada for http://example.org, \
which is not encrypted: "))
          (ask "https://example.org" '(cross_site . t))
          (should (equal (car asked)
                         "Password of ada for https://example.org, \
for a part of a page of another site: ")))
        (ladybird-render-test-logging-in "machine example.org login ada password one
machine example.org login bob password two
machine example.org port 8443 login eve password three
machine other.org port https login tim password four
machine ::1 login zoe password seven\n"
            (list "" "bob" "carl" "five")
          (should (equal (ask "https://example.org") '("ada" "one")))
          (should (equal asked '("User name for https://example.org (default ada): ")))
          (should (equal (ask "https://example.org") '("bob" "two")))
          (should (equal (ask "https://example.org") '("carl" "five")))
          (should (equal (car asked) "Password of carl for https://example.org: "))
          (should-not inputs)
          ;; A stored password that is refused is not sent again, until a
          ;; page has loaded.
          (setq inputs (list "" "" "six" "" "" ""))
          (should (equal (ask "https://example.org") '("ada" "one")))
          (should (equal (ask "https://example.org") '("ada" "six")))
          (should (equal (ask "https://example.org") '("ada" "one")))
          (ladybird-test-receive conn '((type . "load_finished") (view . 1)
                                        (url . "https://example.org/")))
          (should (equal (ask "https://example.org") '("ada" "one")))
          ;; The password of a port is for that port.
          (setq inputs (list "" "" "eve" nil))
          (should (equal (ask "http://[::1]:8000") '("zoe" "seven")))
          (should (equal (ask "https://other.org") '("tim" "four")))
          (should (equal (ask "https://example.org:8443") '("eve" "three")))
          (should (equal (ask "https://other.org:8443") nil))
          (should (equal (car asked) "User name for https://other.org:8443: "))
          (should-not inputs)
          ;; A view without a buffer is treated as one that has one.
          (remhash 1 (ladybird--conn-views conn))
          (push '(1) (ladybird--conn-kept conn))
          (setq inputs (list "" "" "six"))
          (should (equal (ask "https://example.org") '("ada" "one")))
          (should (equal (ask "https://example.org") '("ada" "six")))
          ;; Another server was sent nothing yet.
          (setq inputs (list "" ""))
          (should (equal (ask "https://example.org") '("ada" "one")))
          (setf (ladybird--conn-server-changed conn) t)
          (ladybird--on-welcome conn '((views . [])))
          (should (equal (ask "https://example.org") '("ada" "one"))))))))

(ert-deftest ladybird-render-test-covered ()
  ;; The page is not shown while the next one asks, and gets no input.
  (ladybird-render-test-with-view
    (ladybird-render-test-show 2.0)
    (should (eq (get-text-property 1 'display) ladybird--canvas))
    (ladybird-test-receive conn (ladybird-render-test-state '(covered . t)))
    (should (equal (get-text-property 1 'display)
                   '(space :width (20) :height (15) :ascent 100)))
    ;; A frame of another size does not show it.
    (ladybird-test-receive conn (ladybird-test-frame 2 1 20 10 nil 0 t 1.0))
    (should (equal (get-text-property 1 'display)
                   '(space :width (20) :height (10) :ascent 100)))
    (setq ladybird-test-sent nil)
    (ladybird--send-key '(text "a"))
    (ladybird--paste "a")
    (ladybird-select-all)
    (ladybird--send-wheel '(1 . 1) 0 10 0)
    (should (equal (should-error (ladybird-follow-hint) :type 'user-error)
                   '(user-error "The next page asks for a password")))
    (should-not (ladybird-test-sent))
    (ladybird-test-receive conn (ladybird-render-test-state))
    (should (eq (get-text-property 1 'display) ladybird--canvas))
    (ladybird--send-key '(text "a"))
    (should (equal (ladybird-test-sent)
                   '(((type . "text") (view . 1) (text . "a")))))))

(ert-deftest ladybird-render-test-context-menu ()
  (ladybird-render-test-with-view
    (let ((menu '((type . "context_menu") (view . 1) (x . 1) (y . 2)
                  (kind . "link") (link_url . "https://example.org/linked")
                  (selection . "chosen words") (editable . t)))
          (shown nil))
      (should (equal (mapcar #'car (ladybird--context-menu-items menu))
                     '("Open Link" "Open Link in New Buffer" "Copy Link"
                       "Copy" "Search Selection"
                       "Paste" "Cut" "Select All" "Undo" "Redo"
                       "Back" "Forward" "Reload")))
      (should (equal (mapcar #'car (ladybird--context-menu-items
                                    '((image_url . "mock://i")
                                      (media_url . "mock://m")
                                      (selection . ""))))
                     '("Open Image" "Copy Image URL" "Copy Media URL"
                       "Back" "Forward" "Reload")))
      (ladybird-render-test-prompting
        (kill-new "to paste")
        (dolist (label '("Open Link" "Copy Link" "Search Selection" "Paste"
                         "Cut" "Back" "Reload" nil))
          (cl-letf (((symbol-function 'x-popup-menu)
                     (lambda (position menu)
                       (setq shown (list position (car menu)))
                       (cdr (assoc label (cdr (cadr menu)))))))
            (with-temp-buffer
              (ladybird-test-receive conn menu)))))
      (should (equal shown '(t "Page")))
      (should (equal (current-kill 0) "https://example.org/linked"))
      (should (equal (ladybird-test-sent)
                     '(((type . "load") (view . 1) (url . "https://example.org/linked"))
                       ((type . "load") (view . 1) (url . "chosen words"))
                       ((type . "paste") (view . 1) (text . "https://example.org/linked"))
                       ((type . "edit") (view . 1) (op . "cut"))
                       ((type . "history") (view . 1) (delta . -1))
                       ((type . "reload") (view . 1) (bypass_cache))))))
      ;; A link is loaded only with http or https, or with file from a file.
      (ladybird-render-test-prompting
        (dolist (case '(("file:///etc/passwd" "https://example.org/" nil)
                        ("javascript:alert(1)" "https://example.org/" nil)
                        ("mock://linked" "mock://one" nil)
                        ("HTTP://example.org/" "about:blank" t)
                        ("file:///tmp/b.html" "file:///tmp/a.html" t)))
          (pcase-let ((`(,link ,page ,loaded) case))
            (dolist (label '("Open Link" "Open Link in New Buffer"))
              (ert-info ((format "%s %s from %s" label link page))
                (setq ladybird-test-sent nil
                      ladybird--state `((url . ,page)))
                (let ((messages
                       (ladybird-render-test-messages
                         (cl-letf (((symbol-function 'x-popup-menu)
                                    (lambda (_position menu)
                                      (cdr (assoc label (cdr (cadr menu)))))))
                           (ladybird-test-receive
                            conn `((type . "context_menu") (view . 1) (x . 1) (y . 2)
                                   (kind . "link") (link_url . ,link)))))))
                  (if loaded
                      (should (equal (alist-get 'url (car (ladybird-test-sent)))
                                     link))
                    (should-not (ladybird-test-sent))
                    (should (equal messages
                                   (list (concat "ladybird: not opening " link)))))
                  (mapc #'kill-buffer (remq buffer (ladybird--buffers)))))))))))

(ert-deftest ladybird-render-test-popup-blocked ()
  (ladybird-render-test-with-view
    (should-error (ladybird-open-blocked-popup) :type 'user-error)
    (let ((messages (ladybird-render-test-messages
                      (ladybird-test-receive
                       conn '((type . "popup_blocked") (view . 1)
                              (url . "mock://popped"))))))
      (should (equal messages '("Popup blocked: mock://popped  (M-x ladybird-open-blocked-popup opens it)"))))
    (should (equal ladybird--blocked-popup "mock://popped"))
    ;; A window without a URL is reported and forgets nothing.
    (should (equal (ladybird-render-test-messages
                     (ladybird-test-receive conn '((type . "popup_blocked") (view . 1)
                                                   (url))))
                   '("Popup blocked: a window without a URL")))
    (should (equal ladybird--blocked-popup "mock://popped"))
    ;; A server that holds no more pages: the message says so.
    (ladybird-render-test-max-views conn 2)
    (ladybird--make-view-buffer conn 2 "mock://2")
    (should (equal (ladybird-render-test-messages
                     (ladybird-test-receive conn '((type . "popup_blocked") (view . 1)
                                                   (url . "mock://popped"))))
                   '("Popup blocked: mock://popped  (test holds no more pages)")))
    (kill-buffer (gethash 2 (ladybird--conn-views conn)))
    ;; On a server that holds one page the command loads it there.
    (ladybird-render-test-one-page-server conn)
    (should (equal (ladybird-render-test-messages
                     (ladybird-test-receive conn '((type . "popup_blocked") (view . 1)
                                                   (url . "mock://popped"))))
                   '("Popup blocked: mock://popped  (M-x ladybird-open-blocked-popup loads it here)")))
    (setf (ladybird--conn-server-info conn) (ladybird-test-welcome))
    (setq ladybird-test-sent nil)
    (save-window-excursion
      (let ((popup (ladybird-open-blocked-popup)))
        (should (equal (map-delete
                        (copy-alist (car (ladybird-test-sent "create_view")))
                        'request)
                       `((type . "create_view") (url . "mock://popped")
                         (width . ,(window-body-width nil t))
                         (height . ,(window-body-height nil t))
                         (dpr . 1.0))))
        (should (eq (buffer-local-value 'ladybird--conn popup) conn))))))

(ert-deftest ladybird-render-test-private ()
  (ladybird-render-test-with-view
    (save-window-excursion
      ;; A private page asks for a view in the private session, and so do
      ;; the pages opened from it.
      (with-current-buffer (ladybird-private "mock://p" ladybird--host)
        (should ladybird--private)
        (should (string-match-p ":Private" (ladybird--mode-line-process)))
        (should (eq (alist-get 'private (car (ladybird-test-sent "create_view"))) t))
        (setq ladybird-test-sent nil)
        (should (buffer-local-value 'ladybird--private (ladybird-new-buffer)))
        (should (eq (alist-get 'private (car (ladybird-test-sent "create_view"))) t)))
      ;; Those opened from a page that is not private are not.
      (should-not (string-match-p ":Private" (ladybird--mode-line-process)))
      (setq ladybird-test-sent nil)
      (should-not (buffer-local-value 'ladybird--private (ladybird-new-buffer)))
      (should-not (assq 'private (car (ladybird-test-sent "create_view")))))
    ;; A page that a page opened is private when the server says so, also
    ;; while it has no buffer.
    (ladybird-test-receive conn '((type . "view_created") (view . 7) (opener . 1)
                                  (url . "about:blank") (private . t)))
    (let ((ladybird-keep-view-on-kill t))
      (kill-buffer (gethash 7 (ladybird--conn-views conn))))
    (ladybird-test-receive conn '((type . "state") (view . 7) (url . "mock://p")
                                  (title . "P") (loading) (can_go_back)
                                  (can_go_forward) (zoom . 1.0)))
    (should (buffer-local-value 'ladybird--private (car (ladybird--restore-kept conn 7))))
    ;; So is a page of the welcome, and a buffer whose view is gone asks
    ;; for one as private as it was.
    (ladybird--drop conn)
    (ladybird-test-run-timer (ladybird--conn-timer conn))
    (setq ladybird-test-sent nil)
    (ladybird-test-receive conn (ladybird-test-welcome
                                 '(((view . 1) (url . "mock://one"))
                                   ((view . 8) (url . "mock://w") (private . t)))))
    (should (buffer-local-value 'ladybird--private (gethash 8 (ladybird--conn-views conn))))
    (should-not ladybird--private)
    (let ((created (ladybird-test-sent "create_view")))
      (should (= (length created) 4))
      (should (= (seq-count (lambda (message) (alist-get 'private message)) created) 3)))))

(ert-deftest ladybird-render-test-private-one-page ()
  ;; A server that holds one page loads a page there only when it is as private.
  (ladybird-render-test-with-view
    (ladybird-render-test-one-page-server conn)
    (save-window-excursion
      (should-error (ladybird-private "mock://p" ladybird--host) :type 'user-error)
      (ladybird-new-buffer)
      (should (equal (alist-get 'url (car (ladybird-test-sent "load"))) "mock://one"))
      ;; A blocked popup of a private page opens private.
      (setf (ladybird--conn-server-info conn) (ladybird-test-welcome))
      (setq ladybird--private t
            ladybird--blocked-popup "mock://popped"
            ladybird-test-sent nil)
      (should (buffer-local-value 'ladybird--private (ladybird-open-blocked-popup)))
      (should (eq (alist-get 'private (car (ladybird-test-sent "create_view"))) t)))))

(ert-deftest ladybird-render-test-private-history ()
  ;; What is read for a private page enters no history, what is read for
  ;; another does; a page chosen by its name enters none.
  (ladybird-render-test-with-view
    (let* ((current-prefix-arg nil)
           (adds nil)
           (reader (lambda (&rest args)
                     (push history-add-new-input adds)
                     (or (nth 6 args) "mock://a")))
           (prompt (lambda (view)
                     ;; From the timer of `ladybird--later', run here.
                     (ladybird-test-receive
                      conn `((type . "dialog") (view . ,view) (id . 5)
                             (kind . "prompt") (message . "Name")))
                     (ladybird--run-prompt (car ladybird--queued-prompts))))
           (read-all
            (lambda ()
              (setq adds nil)
              (cl-letf (((symbol-function 'completing-read) reader)
                        ((symbol-function 'read-from-minibuffer) reader)
                        ((symbol-function 'read-string) reader))
                (call-interactively #'ladybird-goto-url)
                (call-interactively #'ladybird-find)
                (advice-eval-interactive-spec (cadr (interactive-form #'ladybird-eval)))
                (funcall prompt 1))
              (nreverse adds))))
      (should (equal (funcall read-all) '(t t t t)))
      (setq ladybird--private t)
      (should (equal (funcall read-all) '(nil nil nil nil)))
      (setq ladybird--private nil)
      ;; A page without a buffer here, by the privacy it was kept with.
      (push '(7 (private . t)) (ladybird--conn-kept conn))
      (push '(8 (private)) (ladybird--conn-kept conn))
      (setq adds nil)
      (cl-letf (((symbol-function 'read-string) reader))
        (funcall prompt 7)
        (funcall prompt 8)
        ;; A prompt of a page that opens inside one of a private page.
        (let ((history-add-new-input nil))
          (funcall prompt 1)))
      (should (equal (nreverse adds) '(nil t t)))
      ;; The host and URL of a new private page.
      (setq adds nil)
      (let ((current-prefix-arg '(4)))
        (cl-letf (((symbol-function 'ladybird--read-host)
                   (lambda (&rest args) (apply reader args) ladybird-test-host))
                  ((symbol-function 'ladybird--read-url-on) reader))
          (advice-eval-interactive-spec (cadr (interactive-form #'ladybird-private)))))
      (should (equal adds '(nil nil)))
      (setq adds nil)
      (cl-letf (((symbol-function 'completing-read) reader))
        (call-interactively #'ladybird-switch-to-page))
      (should (equal adds '(nil))))))

(ert-deftest ladybird-render-test-private-command-history ()
  ;; Nor do calls with what was read for a private page stay in the command
  ;; history; what replaces them asks again.
  ;; Loaded by the command, it would replace the stub of its function.
  (require 'browse-url)
  (ladybird-render-test-with-view
    (let* ((commands '(ladybird-goto-url ladybird-follow-link ladybird-eval ladybird-click
                       ladybird-fill ladybird-screenshot ladybird-yank-from-kill-ring
                       ladybird-browse-url))
           (older '((older "mock://a")))
           (reading #'ignore)
           (read (lambda (&rest _) (funcall reading) (concat "mock://" "a")))
           (call (lambda (command)
                   (cl-letf (((symbol-function 'read-string) read)
                             ((symbol-function 'ladybird--host)
                              (lambda (&rest _) ladybird-test-host))
                             ((symbol-function 'browse-url-interactive-arg)
                              (lambda (_prompt) (list (funcall read) nil)))
                             ((symbol-function 'ladybird--read-url) read)
                             ((symbol-function 'ladybird--read-url-on) read)
                             ((symbol-function 'ladybird--read-link) read)
                             ((symbol-function 'read-from-kill-ring) read)
                             ((symbol-function 'ladybird--read-screenshot-kind)
                              (lambda () '("visible"))))
                     ;; Whether the command then works is not of interest.
                     (save-current-buffer
                       (ignore-errors (call-interactively command t)))
                     (run-hooks 'post-command-hook))))
           (kept (lambda (command)
                   (setq command-history older)
                   (funcall call command)
                   (should (eq (cdr command-history) older))
                   (car command-history)))
           (asking (lambda (command) `(ladybird--call-again ',command ',current-prefix-arg)))
           (command-history nil))
      (setq ladybird--last-buffer buffer)
      (dolist (command commands)
        (should (equal (take 2 (funcall kept command)) (list command "mock://a"))))
      (setq ladybird--private t)
      (dolist (command (cons 'ladybird-private commands))
        (should (equal (funcall kept command) (funcall asking command))))
      ;; The prefix argument stays.
      (let ((current-prefix-arg '(4)))
        (should (equal (funcall kept 'ladybird-goto-url)
                       (funcall asking 'ladybird-goto-url))))
      (cl-letf (((symbol-function 'ladybird-goto-url)
                 (lambda (arg) (interactive "P") (should (equal arg '(4))))))
        (let ((call (car command-history)))
          (apply (car call) (mapcar #'eval (cdr call)))))
      ;; A page chosen by its name is not kept either, private or not.
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt _table &rest args) (nth 4 args))))
        (dolist (private '(t nil))
          (setq ladybird--private private)
          (should (equal (funcall kept 'ladybird-switch-to-page)
                         (funcall asking 'ladybird-switch-to-page)))))
      ;; `repeat' asks again too, instead of taking an older call.
      (setq ladybird--private t
            command-history '((ladybird-goto-url "mock://older" nil))
            ladybird-test-sent nil)
      (funcall call 'ladybird-goto-url)
      (cl-letf (((symbol-function 'repeat-message) #'ignore)
                (last-repeatable-command 'ladybird-goto-url)
                (last-command-event ?z))
        (funcall call 'repeat))
      (should (equal (mapcar (lambda (sent) (alist-get 'url sent)) (ladybird-test-sent "load"))
                     '("mock://a" "mock://a")))
      (should (equal (car (last command-history)) '(ladybird-goto-url "mock://older" nil)))
      ;; A call from Lisp takes nothing away.
      (setq command-history '((ladybird-eval "mock://a" ignore)))
      (ignore-errors (ladybird-eval "mock://a" #'ignore))
      (run-hooks 'post-command-hook)
      (should (equal command-history '((ladybird-eval "mock://a" ignore))))
      ;; Nor does one of `call-interactively' that is not recorded.
      (setq command-history `((other ,buffer)))
      (let ((ladybird--unrecorded `(((,buffer) nil ,command-history))))
        (ladybird--unrecord))
      (should (equal command-history `((other ,buffer))))
      ;; What counts is the page as the reading begins.
      (setq ladybird--last-buffer buffer)
      (with-temp-buffer
        (setq reading (lambda () (with-current-buffer buffer (setq ladybird--private nil))))
        (should (equal (funcall kept 'ladybird-eval) (funcall asking 'ladybird-eval)))))))

(ert-deftest ladybird-render-test-clipboard ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn '((type . "clipboard") (view . 1)
                                (text . "copied by the page")))
    (should (equal (current-kill 0) "copied by the page"))
    (ladybird-test-receive conn '((type . "clipboard") (view . 1) (text . "")))
    (should (equal (current-kill 0) "copied by the page"))))

(ert-deftest ladybird-render-test-cursor ()
  (ladybird-render-test-with-view
    (should (eq (get-text-property 1 'pointer) 'arrow))
    (ladybird-test-receive conn '((type . "cursor") (view . 1)
                                (cursor . "pointer")))
    (should (eq (get-text-property 1 'pointer) 'hand))
    (should-not (buffer-modified-p))
    ;; A new canvas keeps the shape.
    (ladybird-test-receive conn (ladybird-test-frame 1 1 4 3 nil 1 t))
    (should (eq (get-text-property 1 'pointer) 'hand))
    (ladybird-test-receive conn '((type . "cursor") (view . 1)
                                (cursor . "no-such-cursor")))
    (should (eq (get-text-property 1 'pointer) 'arrow))))

(ert-deftest ladybird-render-test-hover ()
  (ladybird-render-test-with-view
    (let ((shown 'none))
      (cl-letf (((symbol-function 'message)
                 (lambda (format &rest args)
                   (setq shown (and format (apply #'format format args)))))
                ((symbol-function 'current-message) (lambda () shown)))
        (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                    (url . "https://example.org/100%")))
        (should (equal shown "https://example.org/100%"))
        (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
        (should-not shown)
        ;; Emacs empties the echo area for each mouse movement, which
        ;; shows the URL again while the mouse is over the link.
        (ladybird-render-test-show)
        (let ((ladybird-hover-interval 0))
          (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                      (url . "https://example.org/a")))
          (setq shown nil)
          (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 8 9)))
          (should (equal shown "https://example.org/a"))
          (let ((ladybird-show-link-hover nil))
            (setq shown nil)
            (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 9 9)))
            (should-not shown))
          (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
          (should-not shown)
          (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 8 9)))
          (should-not shown))
        ;; A URL wider than the echo area is cut to one line.
        (let ((long (concat "https://example.org/" (make-string 1000 ?a))))
          (ladybird-test-receive conn `((type . "link_hover") (view . 1)
                                      (url . ,long)))
          (should (string-prefix-p "https://example.org/aaa" shown))
          (should (< (string-width shown) (window-width (minibuffer-window))))
          (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
          (should-not shown))
        ;; Another message in the echo area is left alone.
        (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                    (url . "https://example.org/")))
        (setq shown "something else")
        (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
        (should (equal shown "something else"))
        (let ((ladybird-show-link-hover nil))
          (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                      (url . "https://example.org/")))
          (should (equal shown "something else")))
        (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
        ;; A tooltip takes the echo area from the URL, comes back after a
        ;; mouse movement and gives the echo area back to the URL.
        (let ((ladybird-hover-interval 0))
          (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                      (url . "https://example.org/b")))
          (ladybird-test-receive conn '((type . "tooltip") (view . 1)
                                      (text . "a tip")))
          (should (equal shown "a tip"))
          (setq shown nil)
          (ladybird-mouse-move `(mouse-movement ,(ladybird-render-test-posn 8 9)))
          (should (equal shown "a tip"))
          (ladybird-test-receive conn '((type . "tooltip") (view . 1) (text)))
          (should (equal shown "https://example.org/b"))
          (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
          (should-not shown)
          ;; A tooltip in a frame of its own stays out of the echo area.
          (let ((tooltip-mode t)
                (tip nil))
            (cl-letf (((symbol-function 'display-graphic-p) #'always)
                      ((symbol-function 'tooltip-show)
                       (lambda (text &rest _) (setq tip text)))
                      ((symbol-function 'tooltip-hide)
                       (lambda (&rest _) (setq tip nil))))
              (ladybird-test-receive conn '((type . "tooltip") (view . 1)
                                          (text . "a tip")))
              (should (equal tip "a tip"))
              (ladybird-mouse-move
               `(mouse-movement ,(ladybird-render-test-posn 9 9)))
              (should-not shown)
              (ladybird-test-receive conn '((type . "tooltip") (view . 1) (text)))
              (should-not tip))))))))

(defmacro ladybird-render-test-with-files (&rest body)
  "Run BODY with `dir', a temporary directory with the file `a b.txt'.
The file has ten lines, \"line 1\" to \"line 10\".  `file' is its name;
`pulsed' collects the regions `pulse-momentary-highlight-region' got.
Buffers of files in `dir' are killed afterwards."
  (declare (indent 0) (debug t))
  `(let* ((dir (file-name-as-directory (make-temp-file "ladybird-test" t)))
          (file (expand-file-name "a b.txt" dir))
          (pulsed nil))
     (ignore pulsed)
     (with-temp-file file
       (dotimes (i 10) (insert (format "line %d\n" (1+ i)))))
     (unwind-protect
         (cl-letf (((symbol-function 'pulse-momentary-highlight-region)
                    (lambda (start end &rest _)
                      (push (buffer-substring-no-properties start end) pulsed))))
           ,@body)
       (dolist (b (buffer-list))
         (when (and (buffer-file-name b) (string-prefix-p dir (buffer-file-name b)))
           (kill-buffer b)))
       (delete-directory dir t))))

(ert-deftest ladybird-render-test-file-link ()
  (ladybird-render-test-with-view
    (ladybird-render-test-with-files
      (setq ladybird--host '(nil (:kind unix :path "/nonexistent")))
      (let ((url (concat "http://localhost:6419" (url-hexify-string file url-path-allowed-chars))))
        (should (string-match-p "%20" url))
        (should (equal (ladybird--file-link url) (list file nil nil nil)))
        (should (equal (ladybird--file-link (concat url "#L3")) (list file 3 nil nil)))
        (should (equal (ladybird--file-link (concat url "#L3C5")) (list file 3 5 nil)))
        (should (equal (ladybird--file-link (concat url "#L3-L5")) (list file 3 nil 5)))
        (should (equal (ladybird--file-link (concat url "#4-2")) (list file 4 nil 2)))
        (should (equal (ladybird--file-link (concat url "#readme")) (list file nil nil nil)))
        (dolist (prefix '("https://127.0.0.1" "http://[::1]:80" "file://" "file://localhost"))
          (should (equal (ladybird--file-link
                          (concat prefix (url-hexify-string file url-path-allowed-chars)))
                         (list file nil nil nil))))
        ;; Not a file here: another host, a directory, a missing file, not a URL.
        (dolist (other (list (concat "http://example.org" (url-hexify-string file url-path-allowed-chars))
                             (concat "file://" (directory-file-name dir))
                             (concat url ".missing")
                             "http://localhost:6419/a/relative.md"
                             nil))
          (should-not (ladybird--file-link other)))
        ;; Nor is it on another server.
        (setq ladybird--host ladybird-test-host)
        (should-not (ladybird--file-link url))))))

(ert-deftest ladybird-render-test-file-link-click ()
  (ladybird-render-test-with-view
    (ladybird-render-test-with-files
      (ladybird-render-test-show)
      (setq ladybird--host '(nil (:kind unix :path "/nonexistent")))
      (delete-other-windows)
      (let ((url (concat "file://" file))
            (ladybird-show-link-hover nil)
            (transient-mark-mode t))
        ;; The URL under the mouse is kept without being shown.
        (ladybird-test-receive conn `((type . "link_hover") (view . 1) (url . ,(concat url "#L3"))))
        (should (equal ladybird--hover-url (concat url "#L3")))
        (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 7)))
        (ladybird-mouse-up `(mouse-1 ,(ladybird-render-test-posn 5 7)))
        (should-not (ladybird-test-sent))
        (should-not ladybird--buttons)
        (should (equal (buffer-file-name (window-buffer)) file))
        (should (eq (get-buffer-window buffer) (next-window)))
        (with-current-buffer (window-buffer)
          (should (= (line-number-at-pos) 3))
          (should (bolp))
          (should-not (region-active-p)))
        (should (equal pulsed '("line 3\n")))
        ;; A range becomes the region, a column moves point.
        (select-window (get-buffer-window buffer))
        (setq pulsed nil)
        (ladybird-test-receive conn `((type . "link_hover") (view . 1) (url . ,(concat url "#L5-L7"))))
        (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 7)))
        (with-current-buffer (window-buffer)
          (should (= (line-number-at-pos) 5))
          (should (region-active-p))
          (should (equal (buffer-substring (region-beginning) (region-end))
                         "line 5\nline 6\nline 7\n")))
        (should (equal pulsed '("line 5\nline 6\nline 7\n")))
        (select-window (get-buffer-window buffer))
        (ladybird-test-receive conn `((type . "link_hover") (view . 1) (url . ,(concat url "#L2C4"))))
        (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 7)))
        (with-current-buffer (window-buffer)
          (should (= (line-number-at-pos) 2))
          (should (= (current-column) 3))
          (should-not (region-active-p)))
        ;; Other buttons, modifiers and other links go to the page.
        (select-window (get-buffer-window buffer))
        (dolist (event '(down-mouse-2 C-down-mouse-1))
          (setq ladybird-test-sent nil)
          (ladybird-mouse-down `(,event ,(ladybird-render-test-posn 5 7)))
          (should (equal (alist-get 'kind (car (ladybird-test-sent))) "down"))
          (setq ladybird--buttons nil))
        (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url . "https://example.org/")))
        (setq ladybird-test-sent nil)
        (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 7)))
        (should (equal (alist-get 'kind (car (ladybird-test-sent))) "down"))
        (setq ladybird--buttons nil)
        (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
        (should-not ladybird--hover-url)))))

(ert-deftest ladybird-render-test-favicon ()
  (skip-unless (image-type-available-p 'png))
  (ladybird-render-test-with-view
    (ladybird-test-receive
     conn `((type . "favicon") (view . 1)
            (png . ,(concat "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAA"
                            "DUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="))))
    (should (eq (car ladybird--favicon) 'image))
    (should (eq (plist-get (cdr ladybird--favicon) :type) 'png))
    (should (string-prefix-p "\x89PNG" (plist-get (cdr ladybird--favicon) :data)))
    (should (get-text-property 1 'display (ladybird--header-line)))
    (ladybird-test-receive conn '((type . "favicon") (view . 1) (png . "%%%")))
    (should-not ladybird--favicon)))

(ert-deftest ladybird-render-test-page-icons ()
  ;; A page keeps its icon without a buffer, and `C-c C-s' shows it.
  (ladybird-render-test-with-view
    (let* ((image (lambda (data &rest _) (and (equal data "icon") '(image :type png))))
           (icon (lambda (view data)
                   (cl-letf (((symbol-function 'create-image) image))
                     (ladybird-test-receive
                      conn `((type . "favicon") (view . ,view)
                             (png . ,(base64-encode-string data)))))))
           (icons (lambda () (mapcar #'car (ladybird-render-test-pages :icon))))
           (blank `(space :width (,(frame-char-height))))
           (affixes (lambda ()
                      (let (result)
                        (cl-letf (((symbol-function 'completing-read)
                                   (lambda (_prompt table &rest _)
                                     (let ((affixate (alist-get
                                                      'affixation-function
                                                      (cdr (funcall table "" nil 'metadata)))))
                                       (setq result
                                             (and affixate
                                                  (funcall affixate
                                                           (all-completions "" table)))))
                                     "mock://one")))
                          (save-window-excursion
                            (call-interactively #'ladybird-switch-to-page)))
                        (mapcar (lambda (affix)
                                  (list (nth 0 affix)
                                        (get-text-property 0 'display (nth 1 affix))
                                        (nth 2 affix)
                                        (get-text-property 0 'face (nth 2 affix))))
                                result)))))
      (ladybird-test-receive conn '((type . "view_added") (view . 2) (url . "mock://two")
                                  (owner . "claude")))
      (should-not (funcall affixes))
      (funcall icon 2 "icon")
      (should (equal (funcall icons) '(nil (image :type png))))
      (should (equal (funcall affixes)
                     `(("mock://one" ,blank "" nil)
                       ("mock://two" (image :type png) "  opened by claude"
                        completions-annotations))))
      ;; It stays when the page changes, gets a buffer and loses it.
      (ladybird-test-receive conn '((type . "state") (view . 2) (url . "mock://two")))
      (should (equal (funcall icons) '(nil (image :type png))))
      (let ((two (car (ladybird--restore-kept conn 2))))
        (should (equal (buffer-local-value 'ladybird--favicon two) '(image :type png)))
        (should (equal (funcall icons) '(nil (image :type png))))
        (kill-buffer two))
      (should (equal (funcall icons) '(nil (image :type png))))
      (funcall icon 2 "none")
      (should (equal (funcall icons) '(nil nil))))))

(ert-deftest ladybird-render-test-console ()
  (ladybird-render-test-with-view
    (let ((ladybird-console-buffer " *ladybird-test-console*"))
      (unwind-protect
          (progn
            (setq ladybird--console t)
            (ladybird-test-receive conn '((type . "console") (view . 1)
                                        (level . "log") (text . "one")))
            (ladybird-test-receive conn '((type . "console") (view . 9)
                                        (level . "error") (text . "two")))
            ;; Output of a page whose console is off, which a REPL asked
            ;; for, stays out.
            (setq ladybird--console nil)
            (ladybird-test-receive conn '((type . "console") (view . 1)
                                        (level . "log") (text . "three")))
            (with-current-buffer ladybird-console-buffer
              (should (derived-mode-p 'special-mode))
              (should (equal (buffer-string)
                             (concat "*ladybird: mock://one* [log] one\n"
                                     "view 9 [error] two\n")))))
        (when (get-buffer ladybird-console-buffer)
          (kill-buffer ladybird-console-buffer))))))

(ert-deftest ladybird-render-test-downloads ()
  (ladybird-render-test-with-view
    (push '(features . ["hints" "eval" "elements" "downloads"])
          (ladybird--conn-server-info conn))
    (let* ((finished nil)
           (opened nil)
           (ladybird-download-finished-functions
            (list (lambda (download) (push (cons (current-buffer) download) finished))))
           (download (lambda (id name status &rest fields)
                       (ladybird-test-receive
                        conn `(,@fields
                               (type . "download") (id . ,id) (view . 1)
                               (url . ,(concat "https://example.org/" name))
                               (name . ,name) (path . ,(concat "/tmp/dl/" name))
                               (status . ,status) (received . 0) (total . 1000)
                               (resumable . t) (error)))))
           (line (lambda (name)
                   (with-current-buffer "*ladybird-downloads*"
                     (goto-char (point-min))
                     (search-forward name)
                     (buffer-substring (line-beginning-position)
                                       (line-end-position))))))
      (unwind-protect
          (progn
            (should (equal (ladybird-render-test-messages
                             (funcall download 1 "a.pdf" "in_progress")
                             (funcall download 1 "a.pdf" "in_progress"
                                      '(received . 500)))
                           '("ladybird: downloading a.pdf")))
            (save-window-excursion (ladybird-downloads))
            (should (string-match-p "a\\.pdf +in progress +500 of 1000, 50% +/tmp/dl/a\\.pdf"
                                    (funcall line "a.pdf")))
            (with-current-buffer "*ladybird-downloads*"
              (setq ladybird-test-sent nil)
              (ladybird-download-pause-or-resume)
              (should (equal (car ladybird-test-sent)
                             '((type . "pause_download") (id . 1))))
              (funcall download 1 "a.pdf" "paused" '(received . 600)))
            (should (string-match-p "paused +600 of 1000, 60%" (funcall line "a.pdf")))
            (with-current-buffer "*ladybird-downloads*"
              (ladybird-download-pause-or-resume)
              (should (equal (car ladybird-test-sent)
                             '((type . "resume_download") (id . 1))))
              (ladybird-download-cancel)
              (should (equal (car ladybird-test-sent)
                             '((type . "cancel_download") (id . 1))))
              (should (equal (should-error (ladybird-download-open) :type 'user-error)
                             '(user-error "a.pdf is not downloaded")))
              (funcall download 1 "a.pdf" "in_progress" '(resumable))
              (should (string-match-p "cannot pause"
                                      (cadr (should-error (ladybird-download-pause-or-resume)
                                                          :type 'user-error)))))
            (should (equal (ladybird-render-test-messages
                             (funcall download 1 "a.pdf" "completed" '(received . 1000)))
                           '("ladybird: downloaded a.pdf to /tmp/dl/a.pdf")))
            (should (string-match-p "completed +1000 +/tmp/dl/a\\.pdf" (funcall line "a.pdf")))
            (should (eq (caar finished) buffer))
            (should (equal (alist-get 'file (cdar finished)) "/tmp/dl/a.pdf"))
            (should (equal (alist-get 'status (cdar finished)) "completed"))
            (with-current-buffer "*ladybird-downloads*"
              (cl-letf (((symbol-function 'find-file)
                         (lambda (file) (setq opened file))))
                (ladybird-download-open))
              (should (equal opened "/tmp/dl/a.pdf"))
              (should (equal (should-error (ladybird-download-cancel) :type 'user-error)
                             '(user-error "The download of a.pdf is over"))))
            ;; One of a page that is gone runs the hook too.
            (should (equal (ladybird-render-test-messages
                             (funcall download 2 "b.zip" "in_progress" '(view . 7))
                             (funcall download 2 "b.zip" "failed" '(view . 7)
                                      '(error . "network")))
                           '("ladybird: downloading b.zip"
                             "ladybird: download of b.zip failed: network")))
            (should (= (length finished) 2))
            (should (equal (alist-get 'error (cdar finished)) "network"))
            (with-current-buffer "*ladybird-downloads*"
              (setq ladybird-test-sent nil)
              (ladybird-download-clear)
              (should (equal ladybird-test-sent '(((type . "clear_downloads"))))))
            (ladybird-test-receive conn '((type . "download_removed") (id . 1)))
            (with-current-buffer "*ladybird-downloads*"
              (should-not (string-search "a.pdf" (buffer-string)))
              (should (string-search "b.zip" (buffer-string)))))
        (when (get-buffer "*ladybird-downloads*")
          (kill-buffer "*ladybird-downloads*"))))))

(defun ladybird-render-test-download (conn id name status &rest fields)
  "Receive on CONN the `download' ID of NAME with STATUS and FIELDS."
  (ladybird-test-receive
   conn `(,@fields
          (type . "download") (id . ,id) (view . 1)
          (url . ,(concat "https://example.org/" name))
          (name . ,name) (path . ,(concat "/tmp/dl/" name))
          (status . ,status) (received . 0) (total . 1000)
          (resumable . t) (error))))

;; A download that ends while the connection is down is reported with
;; the welcome of the same server; those of another server are not.
(ert-deftest ladybird-render-test-downloads-away ()
  (ladybird-render-test-with-view
    (let* ((finished nil)
           (ladybird-download-finished-functions
            (list (lambda (download) (push (alist-get 'name download) finished))))
           (entry (lambda (id name status)
                    `((id . ,id) (view . 1) (name . ,name)
                      (path . ,(concat "/tmp/dl/" name)) (status . ,status)
                      (received . 1000) (total . 1000)))))
      (unwind-protect
          (progn
            (ladybird-render-test-download conn 1 "a.pdf" "in_progress")
            (save-window-excursion (ladybird-downloads))
            (ladybird--drop conn)
            (should (eq (ladybird--conn-state conn) 'redialing))
            (with-current-buffer "*ladybird-downloads*"
              (should (string-match-p "a\\.pdf +disconnected" (buffer-string))))
            (ladybird-test-run-timer (ladybird--conn-timer conn))
            (should (equal (ladybird-render-test-messages
                             (ladybird-test-receive
                              conn (append (ladybird-test-welcome
                                            '(((view . 1) (url . "mock://one"))))
                                           `((downloads . [,(funcall entry 1 "a.pdf" "completed")
                                                           ,(funcall entry 2 "b.pdf" "completed")])))))
                           '("ladybird: downloaded a.pdf to /tmp/dl/a.pdf")))
            (should (equal finished '("a.pdf")))
            (with-current-buffer "*ladybird-downloads*"
              (should (string-match-p "a\\.pdf +completed" (buffer-string)))
              (should (string-match-p "b\\.pdf +completed" (buffer-string))))
            ;; Another server process has downloads of its own.
            (ladybird--drop conn)
            (ladybird-test-run-timer (ladybird--conn-timer conn))
            (should-not (seq-filter
                         (apply-partially #'string-search "download")
                         (ladybird-render-test-messages
                          (ladybird-test-receive
                           conn (append `((log . "/dev/other")
                                          (downloads . [,(funcall entry 1 "c.pdf" "canceled")]))
                                        (ladybird-test-welcome
                                         '(((view . 1) (url . "mock://one")))))))))
            (should (equal finished '("a.pdf")))
            (with-current-buffer "*ladybird-downloads*"
              (should-not (string-search "a.pdf" (buffer-string)))
              (should (string-search "c.pdf" (buffer-string)))))
        (when (get-buffer "*ladybird-downloads*")
          (kill-buffer "*ladybird-downloads*"))))))

;; A window of the list that is not selected stays at its download when
;; the list is shown again.
(ert-deftest ladybird-render-test-downloads-window ()
  (ladybird-render-test-with-view
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (dotimes (i 3)
            (ladybird-render-test-download conn (1+ i) (format "%d.pdf" i) "in_progress"))
          (let ((list (display-buffer (get-buffer-create "*ladybird-downloads*")
                                      '(display-buffer-pop-up-window))))
            (with-current-buffer "*ladybird-downloads*"
              (ladybird-downloads-mode)
              (tabulated-list-print))
            (should-not (eq list (selected-window)))
            (set-window-point list (with-current-buffer "*ladybird-downloads*"
                                     (goto-char (point-min))
                                     (forward-line 2)
                                     (point)))
            (ladybird-render-test-download conn 2 "1.pdf" "in_progress" '(received . 500))
            (with-current-buffer "*ladybird-downloads*"
              (should (string-match-p "1\\.pdf +in progress +500 of 1000"
                                      (buffer-string)))
              (goto-char (window-point list))
              (should (string-prefix-p " 2.pdf" (buffer-substring (pos-bol) (pos-eol)))))
            ;; A line above it goes.
            (ladybird-test-receive conn '((type . "download_removed") (id . 1)))
            (with-current-buffer "*ladybird-downloads*"
              (goto-char (window-point list))
              (should (string-prefix-p " 2.pdf" (buffer-substring (pos-bol) (pos-eol)))))))
      (when (get-buffer "*ladybird-downloads*")
        (kill-buffer "*ladybird-downloads*")))))

(ert-deftest ladybird-render-test-download-file ()
  (let ((ssh (ladybird--make-conn :host "box"
                                  :endpoint '(:kind ssh :host "me@box" :port 2222)))
        (tcp (ladybird--make-conn :host "far" :endpoint '(:kind tcp :host "far" :port 1))))
    (should (equal (ladybird--server-file ssh "/home/me/a.pdf")
                   "/ssh:me@box#2222:/home/me/a.pdf"))
    (should-not (ladybird--server-file tcp "/home/me/a.pdf"))
    (should (equal (ladybird--download-place tcp '((path . "/home/me/a.pdf")))
                   "/home/me/a.pdf on far"))))

(ert-deftest ladybird-render-test-reports ()
  (ladybird-render-test-with-view
    (should (equal (ladybird-render-test-messages
                     (ladybird-test-receive
                      conn '((type . "screenshot_saved") (view . 1)
                             (request . 77) (path . "/tmp/shot.png")))
                     (ladybird-test-receive
                      conn '((type . "error") (view . 1)
                             (message . "bad URL"))))
                   '("ladybird: screenshot saved on test as /tmp/shot.png"
                     "ladybird: test: bad URL")))))

;;; Dark pages

(ert-deftest ladybird-render-test-color-scheme ()
  "A server learns the scheme before a view is made, and each new one."
  (let ((mode 'dark)
        (features '((features . ["color_scheme"]))))
    (cl-letf* ((frame-parameter (symbol-function 'frame-parameter))
               ((symbol-function 'frame-parameter)
                (lambda (frame parameter)
                  (if (eq parameter 'background-mode)
                      mode
                    (funcall frame-parameter frame parameter))))
               (schemes (lambda ()
                          (prog1 (mapcar (lambda (message)
                                           (alist-get 'color_scheme message))
                                         (ladybird-test-sent "set_color_scheme"))
                            (setq ladybird-test-sent nil)))))
      (ladybird-render-test-with-view
        ;; The server of `conn' does not know the message.
        (ladybird--send-color-schemes)
        (should-not (ladybird-test-sent))
        (setf (ladybird--conn-state conn) 'hello)
        (ladybird-test-receive conn (append (ladybird-test-welcome) features))
        (should (equal (mapcar (lambda (message) (alist-get 'type message))
                               (seq-take (ladybird-test-sent) 2))
                       '("set_color_scheme" "create_view")))
        (should (equal (funcall schemes) '("dark")))
        (setq mode 'light)
        (dolist (hook '(enable-theme-functions disable-theme-functions
                        after-make-frame-functions))
          (should (memq #'ladybird--theme-changed (symbol-value hook))))
        (let ((timer (ladybird--theme-changed 'some-theme)))
          (should-not (funcall schemes))
          (ladybird-test-run-timer timer))
        (should (equal (funcall schemes) '("light")))
        ;; One that is not connected is told with its next welcome.
        (setf (ladybird--conn-state conn) 'redialing)
        (ladybird--send-color-schemes)
        (should-not (funcall schemes))))))

(ert-deftest ladybird-render-test-toggle-force-dark ()
  (ladybird-render-test-with-view
    (should-error (ladybird-toggle-force-dark) :type 'user-error)
    (should-not (ladybird-test-sent))
    (push '(features . ["force_dark"]) (ladybird--conn-server-info conn))
    (pcase-dolist
        (`(,this-site ,scope ,answer ,text)
         '((nil "all" ((all . t) (host . "example.org")) "force dark mode on")
           (nil "all" ((all . :false) (site . t) (host . "example.org"))
                "force dark mode off, but on for example.org")
           (nil "all" ((all . t) (site . :false) (host . "example.org"))
                "force dark mode on, but off for example.org")
           (nil "all" ((all . t) (site . t) (host . "example.org"))
                "force dark mode on")
           ((4) "site" ((all . t) (site . :false) (host . "example.org"))
            "force dark mode off for example.org")
           ((4) "site" ((all . t) (host . "example.org"))
            "force dark mode on for example.org")
           ((4) "site" ((type . "error") (message . "the page has no site"))
            "the page has no site")))
      (setq ladybird-test-sent nil)
      (ladybird-toggle-force-dark this-site)
      (let ((sent (car (ladybird-test-sent "toggle_force_dark"))))
        (should (equal (alist-get 'scope sent) scope))
        (should (equal (alist-get 'view sent) 1))
        (should (equal (ladybird-render-test-messages
                        (ladybird-test-receive
                         conn `(,@answer (type . "force_dark") (view . 1)
                                (request . ,(alist-get 'request sent)))))
                       (list (concat "ladybird: " text))))))))

(ert-deftest ladybird-render-test-toggle-content-blocking ()
  (ladybird-render-test-with-view
    (should-error (ladybird-toggle-content-blocking) :type 'user-error)
    (should-not (ladybird-test-sent))
    (push '(features . ["content_blocking"]) (ladybird--conn-server-info conn))
    (ladybird-command-mode 1)
    (should (eq (key-binding "B") #'ladybird-toggle-content-blocking))
    (pcase-dolist
        (`(,all-sites ,answer ,text ,reloads)
         '((nil ((all . t) (site . :false) (filters . t))
                "content blocking off for example.org" t)
           (nil ((all . t) (site . t) (filters . t))
                "content blocking on for example.org" t)
           (nil ((all . :false) (site . t) (filters . t))
                "content blocking is off for all sites; C-u B switches it on" nil)
           (nil ((type . "error") (message . "the page has no site"))
                "the page has no site" nil)
           ((4) ((all . t) (site . t) (filters . t)) "content blocking on" t)
           ((4) ((all . t) (site . :false) (filters . t))
            "content blocking on, but off for example.org" nil)
           ((4) ((all . t) (site . t) (filters . :false))
            "content blocking on; no filters are loaded yet, see about:settings#blocking"
            nil)
           ((4) ((all . t) (host . "") (filters . t)) "content blocking on" nil)
           ((4) ((all . :false) (site . t) (filters . t)) "content blocking off" t)))
      (setq ladybird-test-sent nil)
      (ladybird-toggle-content-blocking all-sites)
      (let ((sent (car (ladybird-test-sent "toggle_content_blocking"))))
        (should (equal (alist-get 'scope sent) (if all-sites "all" "site")))
        (should (equal (alist-get 'view sent) 1))
        (should (equal (ladybird-render-test-messages
                        (ladybird-test-receive
                         conn `(,@answer (type . "content_blocking") (view . 1)
                                (host . "example.org")
                                (request . ,(alist-get 'request sent)))))
                       (list (concat "ladybird: " text))))
        (should (equal (length (ladybird-test-sent "reload")) (if reloads 1 0)))))
    ;; The page went elsewhere, or its buffer is gone, before the answer.
    (ladybird--make-view-buffer conn 2 "mock://keeps-the-connection")
    (pcase-dolist
        (`(,change . ,messages)
         `((,(lambda () (push '(url . "mock://two") ladybird--state))
            "ladybird: content blocking on for one")
           (,(lambda () (kill-buffer buffer)))))
      (setq ladybird-test-sent nil)
      (with-current-buffer buffer
        (ladybird-toggle-content-blocking)
        (funcall change))
      (should (equal (ladybird-render-test-messages
                      (ladybird-test-receive
                       conn `((type . "content_blocking") (view . 1) (all . t) (site . t)
                              (host . "one") (filters . t)
                              (request
                               . ,(alist-get 'request (car (ladybird-test-sent
                                                            "toggle_content_blocking")))))))
                     messages))
      (should-not (ladybird-test-sent "reload")))))

;;; D1: navigation

(ert-deftest ladybird-render-test-navigation ()
  (ladybird-render-test-with-view
    (ladybird-goto-url "example.org/a b")
    (ladybird-reload)
    (ladybird-reload-bypass-cache)
    (ladybird-stop)
    (ladybird-zoom-in)
    (ladybird-zoom-out)
    (ladybird-zoom-reset)
    (should (equal (ladybird-test-sent)
                   '(((type . "load") (view . 1) (url . "example.org/a b"))
                     ((type . "reload") (view . 1) (bypass_cache))
                     ((type . "reload") (view . 1) (bypass_cache . t))
                     ((type . "stop") (view . 1))
                     ((type . "zoom") (view . 1) (op . "in"))
                     ((type . "zoom") (view . 1) (op . "out"))
                     ((type . "zoom") (view . 1) (op . "reset")))))
    (should-error (ladybird-goto-url "") :type 'user-error)
    ;; A prefix argument bypasses the cache.
    (setq ladybird-test-sent nil)
    (ladybird-reload '(4))
    (should (equal (ladybird-test-sent)
                   '(((type . "reload") (view . 1) (bypass_cache . t)))))
    ;; The C-c commands, in both modes.
    (dolist (command-mode '(nil t))
      (ladybird-command-mode (if command-mode 1 -1))
      (dolist (binding '(("C-c C-l" . ladybird-goto-url)
                         ("C-c C-o" . ladybird-follow-hint)
                         ("C-c C-b" . ladybird-back) ("C-c C-f" . ladybird-forward)
                         ("C-c C-r" . ladybird-reload) ("C-c C-k" . ladybird-stop)
                         ("C-c C-w" . ladybird-copy-url)
                         ("C-c C-t" . ladybird-toggle-console)
                         ("C-c C-n" . ladybird-focus-next)
                         ("C-c C-p" . ladybird-focus-previous)
                         ("C-c C-q" . ladybird-send-next-key)
                         ("C-c C-y" . ladybird-yank) ("C-y" . ladybird-yank)
                         ("C-c C-e" . ladybird-command-mode)
                         ("C-c C-j" . ladybird-page-mode)
                         ("M-y" . ladybird-yank-from-kill-ring) ("C-w" . ladybird-cut-selection)
                         ("C-c '" . ladybird-edit-field)
                         ("C-c C-u" . ladybird-fill-login)
                         ("C-s" . ladybird-find) ("C-r" . ladybird-find-backward)
                         ("M-s n" . ladybird-find-next)
                         ("M-s p" . ladybird-find-previous)
                         ("M-g l" . ladybird-follow-link)
                         ("M-w" . ladybird-copy-selection)
                         ("C-x h" . ladybird-select-all)
                         ("C-x C-+" . ladybird-zoom-adjust)
                         ("C-x C-=" . ladybird-zoom-adjust)
                         ("C-x C--" . ladybird-zoom-adjust)
                         ("C-x C-0" . ladybird-zoom-adjust)))
        (ert-info ((format "%s in %s mode" (car binding)
                           (if command-mode "command" "page")))
          (should (eq (key-binding (kbd (car binding))) (cdr binding))))))
    ;; The single keys of command mode.
    (dolist (binding '(("g" . ladybird-goto-url)
                       ("r" . ladybird-reload) ("R" . ladybird-reload-bypass-cache)
                       ("k" . ladybird-stop) ("s" . ladybird-switch-to-page)
                       ("b" . ladybird-back)
                       ("f" . ladybird-forward) ("+" . ladybird-zoom-in)
                       ("=" . ladybird-zoom-in) ("-" . ladybird-zoom-out)
                       ("0" . ladybird-zoom-reset) ("w" . ladybird-copy-url)
                       ("c" . ladybird-new-buffer) ("u" . ladybird-reopen) ("S" . ladybird-screenshot)
                       ("v" . ladybird-view-source)
                       ("o" . ladybird-follow-hint) ("O" . ladybird-follow-hint-new-buffer)
                       ("l" . ladybird-follow-link) ("q" . ladybird-quit)
                       ("Q" . ladybird-close) ("i" . ladybird-page-mode)
                       ("RET" . ladybird-page-mode)))
      (should (eq (key-binding (kbd (car binding))) (cdr binding))))
    (ladybird-command-mode -1)))

(ert-deftest ladybird-render-test-history ()
  (ladybird-render-test-with-view
    (should-error (ladybird-back) :type 'user-error)
    (should-error (ladybird-forward) :type 'user-error)
    (ladybird-test-receive conn (ladybird-render-test-state '(can_go_back . t)))
    (ladybird-back)
    (should-error (ladybird-forward) :type 'user-error)
    (ladybird-test-receive conn (ladybird-render-test-state '(can_go_forward . t)))
    (ladybird-forward)
    (should (equal (ladybird-test-sent)
                   '(((type . "history") (view . 1) (delta . -1))
                     ((type . "history") (view . 1) (delta . 1)))))))

;;; The URL prompt

(defun ladybird-render-test-serve-history (conn entries)
  "Answer CONN's browsing history requests with ENTRIES.
Return a function to put in place of `accept-process-output'.  Until
CONN is ready it gets a welcome whose server keeps a history."
  (lambda (&rest _)
    (if (memq (ladybird--conn-state conn) '(dialing hello))
        (ladybird-test-receive conn (append (ladybird-test-welcome)
                                            '((features . ["history"]))))
      (dolist (request (ladybird-test-sent "request_browsing_history"))
        (setq ladybird-test-sent (delete request ladybird-test-sent))
        (ladybird-test-receive
         conn (if (stringp entries)
                  `((type . "error") (request . ,(alist-get 'request request))
                    (message . ,entries))
                `((type . "browsing_history") (request . ,(alist-get 'request request))
                  (entries . ,entries))))))
    t))

(ert-deftest ladybird-render-test-read-url ()
  (ladybird-render-test-with-view
    (setf (alist-get 'features (ladybird--conn-server-info conn)) ["history"])
    (let ((read nil))
      (cl-letf (((symbol-function 'accept-process-output)
                 (ladybird-render-test-serve-history
                  conn [((url . "https://b.example/") (title . "B"))
                        ((url . "https://a.example/") (title . nil))]))
                ((symbol-function 'completing-read)
                 (lambda (prompt table _predicate require-match initial history default)
                   (let ((metadata (completion-metadata "" table nil)))
                     (setq read (list prompt (all-completions "" table) require-match
                                      initial history default
                                      (completion-metadata-get metadata 'category)
                                      (mapcar (completion-metadata-get
                                               metadata 'annotation-function)
                                              (all-completions "" table))
                                      (funcall (completion-metadata-get
                                                metadata 'display-sort-function)
                                               '("z" "a"))
                                      (with-temp-buffer
                                        (run-hooks 'minibuffer-setup-hook)
                                        (list (key-binding " ") (key-binding "?"))))))
                   "search words?")))
        (call-interactively #'ladybird-goto-url))
      (should (equal read '("URL: " ("https://b.example/" "https://a.example/") nil nil
                            ladybird-url-history "mock://one" url (" B" nil) ("z" "a")
                            (self-insert-command self-insert-command))))
      (should (equal (ladybird-test-sent)
                     '(((type . "load") (view . 1) (url . "search words?")))))
      ;; A history that cannot be had leaves the prompt without completions.
      (setq ladybird-test-sent nil)
      (should (equal (ladybird-render-test-messages
                       (cl-letf (((symbol-function 'accept-process-output)
                                  (ladybird-render-test-serve-history conn "no database"))
                                 ((symbol-function 'completing-read)
                                  (lambda (_prompt table &rest _)
                                    (setq read (all-completions "" table))
                                    "x")))
                         (call-interactively #'ladybird-goto-url)))
                     '("ladybird: no history of test: no database")))
      (should-not read)
      ;; A server without a history is not asked.
      (setf (alist-get 'features (ladybird--conn-server-info conn)) nil)
      (setq ladybird-test-sent nil)
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "y")))
        (call-interactively #'ladybird-goto-url))
      (should (equal (ladybird-test-sent)
                     '(((type . "load") (view . 1) (url . "y"))))))))

(ert-deftest ladybird-render-test-remove-from-history ()
  (ladybird-render-test-with-view
    (setf (alist-get 'features (ladybird--conn-server-info conn))
          ["history" "history_removal"])
    (let ((ladybird-url-history (list "https://b.example/" "https://a.example/"))
          (serve (ladybird-render-test-serve-history
                  conn [((url . "https://b.example/") (title . "B"))
                        ((url . "https://a.example/") (title . "A"))
                        ((url . "https://home.example/") (title . "Home"))]))
          (removal '((type . "browsing_history_removed")))
          (removed nil))
      (cl-letf* (((symbol-function 'accept-process-output)
                  (lambda (&rest _)
                    (dolist (request (ladybird-test-sent "remove_browsing_history"))
                      (setq ladybird-test-sent (delete request ladybird-test-sent))
                      (push (alist-get 'url request) removed)
                      (ladybird-test-receive
                       conn `((request . ,(alist-get 'request request)) ,@removal)))
                    (funcall serve)))
                 ((symbol-function 'sit-for) #'ignore)
                 (typed
                  (lambda (keys)
                    (setq removed nil)
                    (ert-simulate-keys (append (kbd keys) nil)
                      (ladybird--read-url "URL: " "https://home.example/" conn)))))
        ;; The prompt goes on without the page.
        (should (equal (funcall typed "https://b TAB C-c C-d https:// TAB h TAB RET")
                       "https://home.example/"))
        (should (equal removed '("https://b.example/")))
        (should (equal ladybird-url-history '("https://home.example/" "https://a.example/")))
        ;; A completion interface selects another page for the text typed
        ;; last before its own command for RET, and the text stays.
        (let ((selected "https://home.example/"))
          (minibuffer-with-setup-hook
              (lambda ()
                (use-local-map
                 (define-keymap :parent (current-local-map)
                   "RET" (lambda ()
                           (interactive)
                           (delete-minibuffer-contents)
                           (insert selected)
                           (exit-minibuffer))))
                (add-hook 'pre-command-hook
                          (lambda ()
                            (when (and (equal (this-command-keys) "\r")
                                       (equal (minibuffer-contents) "a.ex"))
                              (setq selected "https://a.example/")))
                          nil t))
            (should (equal (funcall typed "a.ex C-c C-d C-e C-j") "a.ex"))))
        (should (equal removed '("https://a.example/")))
        ;; Emacs also forgets the page's URL as it was typed.
        (setq ladybird-url-history
              (list "b.example" "https://b.example/#part" "http://b.example"
                    "https://ada:secret@b.example/"
                    "https://b.example/other" "b example"))
        (funcall typed "https://b TAB C-c C-d x RET")
        (should (equal ladybird-url-history
                       '("x" "https://b.example/other" "b example")))
        (setq ladybird-url-history
              (list "https://home.example/" "https://a.example/"))
        ;; Without a page of the history nothing is removed: not the default
        ;; that no text stands for, and not what else was typed.
        (should (equal (remove "" (ladybird-render-test-messages
                                    (should (equal (funcall typed "C-c C-d x C-c C-d y RET")
                                                   "xy"))))
                       (make-list 2 "No page of the history is selected")))
        (should-not removed)
        (should (equal ladybird-url-history
                       '("xy" "https://home.example/" "https://a.example/")))
        ;; The prompt also goes on when the server removes nothing.
        (setq removal '((type . "error") (message . "no luck")))
        (should (member "no luck"
                        (ladybird-render-test-messages
                         (funcall typed "https://a TAB C-c C-d z RET"))))
        (should (equal removed '("https://a.example/")))
        (setf (alist-get 'features (ladybird--conn-server-info conn)) ["history"])
        (should (seq-some (lambda (message)
                            (string-search "cannot remove a page" message))
                          (ladybird-render-test-messages
                           (funcall typed "https://a TAB C-c C-d z RET"))))
        (should-not removed)
        (should (member "https://a.example/" ladybird-url-history))))))

(ert-deftest ladybird-render-test-read-url-connects ()
  (ladybird-render-test-with-view
    (let* ((host '("far" (:kind tcp :host "far" :port 9000)))
           (completions nil)
           (serve (lambda (&rest args)
                    (apply (ladybird-render-test-serve-history
                            (ladybird--find-conn host)
                            [((url . "https://far.example/") (title . "Far"))])
                           args))))
      ;; A connection is made first, and closes when no page uses it.
      (cl-letf (((symbol-function 'accept-process-output) serve)
                ((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _)
                   (setq completions (all-completions "" table))
                   "https://far.example/")))
        (should (equal (ladybird--read-url-on host "URL: " "about:blank")
                       "https://far.example/")))
      (should (equal completions '("https://far.example/")))
      (let ((far (ladybird--find-conn host)))
        (should (ladybird--ready-p far))
        (ladybird-test-run-timer (ladybird--conn-lingering far))
        (should-not (memq far ladybird--conns)))
      ;; So it does when the prompt is left.
      (cl-letf (((symbol-function 'accept-process-output) serve)
                ((symbol-function 'completing-read)
                 (lambda (&rest _) (signal 'quit nil))))
        (should (eq (condition-case nil
                        (ladybird--read-url-on host "URL: " nil)
                      (quit 'quit))
                    'quit)))
      (let ((far (ladybird--find-conn host)))
        (ladybird-test-run-timer (ladybird--conn-lingering far))
        (should-not (memq far ladybird--conns)))
      ;; One that cannot be made is an error before the prompt, with what
      ;; the echo area said, and is forgotten.
      (let ((shown nil))
        (cl-letf (((symbol-function 'accept-process-output)
                   (lambda (&rest _)
                     (let ((ladybird-reconnect nil))
                       (ladybird--drop (ladybird--find-conn host)))))
                  ((symbol-function 'message)
                   (lambda (format &rest args)
                     (setq shown (apply #'format-message format args))))
                  ((symbol-function 'current-message) (lambda () shown))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _) (ert-fail "prompted"))))
          (should (equal (cadr (should-error (ladybird--read-url-on host "URL: " nil)
                                             :type 'user-error))
                         "ladybird: cannot reach far"))))
      (should-not (ladybird--find-conn host))
      ;; One that someone else dials is left to them.
      (let ((far (ladybird--connect host #'ignore)))
        (cl-letf (((symbol-function 'accept-process-output) serve)
                  ((symbol-function 'completing-read) (lambda (&rest _) "z")))
          (should (equal (ladybird--read-url-on host "URL: " nil) "z")))
        (should (ladybird--ready-p far))
        (should-not (ladybird--conn-lingering far))
        (ladybird--disconnect far))
      ;; A connection that is ready is used as it is.
      (setq ladybird-test-sent nil)
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "z")))
        (should (equal (ladybird--read-url-on ladybird-test-host "URL: " nil) "z")))
      (should-not (ladybird--conn-lingering conn))
      ;; One about to close stays open while the URL is read.
      (let ((buffers (ladybird--buffers conn)))
        (cl-letf (((symbol-function 'ladybird--buffers) (lambda (_) nil)))
          (ladybird--linger conn)
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (&rest _)
                       (should-not (ladybird--conn-lingering conn))
                       "z")))
            (should (equal (ladybird--read-url-on ladybird-test-host "URL: " nil) "z")))
          (should (timerp (ladybird--conn-lingering conn)))
          (cancel-timer (ladybird--conn-lingering conn))
          (setf (ladybird--conn-lingering conn) nil))
        (should (equal (ladybird--buffers conn) buffers))))))

(ert-deftest ladybird-render-test-not-connected ()
  (ladybird-render-test-with-view
    (let ((ladybird-reconnect nil))
      (ladybird--drop conn))
    (dolist (command '(ladybird-reload ladybird-stop ladybird-zoom-in ladybird-find
                       ladybird-toggle-console ladybird-copy-selection))
      (should-error (funcall command) :type 'user-error))
    (should-not (ladybird-test-sent))))

(ert-deftest ladybird-render-test-url-at-point-and-revert ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-render-test-state '(url . "mock://now")))
    (should (equal (thing-at-point 'url) "mock://now"))
    (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                  (url . "https://link.example/")))
    (should (equal (thing-at-point 'url) "https://link.example/"))
    (require 'browse-url)
    (should (equal (browse-url-url-at-point) "https://link.example/"))
    (ladybird-test-receive conn '((type . "link_hover") (view . 1) (url)))
    (should (equal (thing-at-point 'url) "mock://now"))
    (with-temp-buffer
      (should-not (thing-at-point 'url)))
    (setq ladybird-test-sent nil)
    (revert-buffer)
    (should (equal (ladybird-test-sent)
                   '(((type . "reload") (view . 1) (bypass_cache)))))
    ;; A view made again has no link under the mouse until the page says so.
    (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                  (url . "https://link.example/")))
    (ladybird--forget-view)
    (should (equal (thing-at-point 'url) "mock://now"))))

(ert-deftest ladybird-render-test-copy-url-and-new-buffer ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-render-test-state '(url . "mock://now")))
    (ladybird-copy-url)
    (should (equal (current-kill 0) "mock://now"))
    (save-window-excursion
      (let ((new (ladybird-new-buffer)))
        (should-not (eq new buffer))
        (should (eq (window-buffer) new))
        (should (equal (alist-get 'url (car (ladybird-test-sent "create_view")))
                       "mock://now"))
        (should (equal (buffer-local-value 'ladybird--host new) ladybird--host))))))

(ert-deftest ladybird-render-test-screenshot ()
  (ladybird-render-test-with-view
    (ladybird-screenshot "/tmp/shot.png" "full")
    (ladybird-screenshot "" "visible")
    (pcase-let ((`(,first ,second) (ladybird-test-sent)))
      (should (equal (map-delete (copy-alist first) 'request)
                     '((type . "screenshot") (view . 1) (kind . "full")
                       (path . "/tmp/shot.png"))))
      (should (equal (map-delete (copy-alist second) 'request)
                     '((type . "screenshot") (view . 1) (kind . "visible"))))
      (should (equal (ladybird-render-test-messages
                       (ladybird-test-receive
                        conn `((type . "screenshot_saved") (view . 1)
                               (request . ,(alist-get 'request first))
                               (path . "/tmp/shot.png"))))
                     '("ladybird: screenshot saved on test as /tmp/shot.png"))))))

(ert-deftest ladybird-render-test-screenshot-callback ()
  (ladybird-render-test-with-view
    (let* ((answers nil)
           (callback (lambda (path error) (push (list path error) answers)))
           (answer (lambda (type &rest fields)
                     (ladybird-test-receive
                      conn `((type . ,type) (view . 1)
                             (request . ,(alist-get 'request (car ladybird-test-sent)))
                             ,@fields)))))
      (ladybird-screenshot nil "visible" callback)
      (should-not (assq 'path (car ladybird-test-sent)))
      (funcall answer "screenshot_saved" '(path . "/tmp/a.png"))
      (ladybird-screenshot nil "visible" callback)
      (funcall answer "error" '(message . "no frame"))
      (should (equal answers '((nil "no frame") ("/tmp/a.png" nil))))
      ;; Without one the echo area has the error.
      (ladybird-screenshot nil "visible")
      (should (equal (ladybird-render-test-messages
                       (funcall answer "error" '(message . "no frame")))
                     '("ladybird: no frame")))
      (ladybird-copy-selection)
      (should (equal (ladybird-render-test-messages
                       (funcall answer "error" '(message . "no selection")))
                     '("ladybird: no selection"))))))

(defmacro ladybird-render-test-with-eval (&rest body)
  "Run BODY as `ladybird-render-test-with-view' does, on a server with eval.
`answers' has the argument lists of `callback', newest first, and
`answer' answers the last message sent with a message of its first
argument as type and the others as fields."
  (declare (indent 0) (debug t))
  `(ladybird-render-test-with-view
     (push '(features . ["hints" "eval" "elements"]) (ladybird--conn-server-info conn))
     (let* ((answers nil)
            (callback (lambda (&rest arguments) (push arguments answers)))
            (answer (lambda (type &rest fields)
                      (ladybird-test-receive
                       conn `((type . ,type) (view . 1)
                              (request . ,(alist-get 'request
                                                     (car ladybird-test-sent)))
                              ,@fields)))))
       (ignore answers callback answer)
       ,@body)))

(ert-deftest ladybird-render-test-eval ()
  (ladybird-render-test-with-eval
    (should-not (ladybird-eval "document.title" callback))
    (should (equal (map-delete (copy-alist (car (ladybird-test-sent))) 'request)
                   '((type . "eval") (view . 1) (source . "document.title"))))
    ;; The value arrives in the page buffer.
    (with-temp-buffer
      (funcall answer "eval_result"
               '(value . ((a . [1 :null :false t]) (b . "é")))))
    (should (equal answers '((((a . [1 nil nil t]) (b . "é")) nil))))
    (ladybird-eval "nowhere" callback)
    (funcall answer "error" '(message . "ReferenceError: no"))
    (should (equal (car answers) '(nil "ReferenceError: no")))
    (let ((seen nil))
      (ladybird-eval "1" (lambda (&rest _) (setq seen (current-buffer))))
      (with-temp-buffer
        (funcall answer "eval_result" '(value . 1)))
      (should (eq seen buffer)))
    ;; Arguments and the time in milliseconds.
    (ladybird-eval "f" callback '("a.next" nil 5 ((k . "v")) [1]) 0.25)
    (should (equal (map-delete (copy-alist (car ladybird-test-sent)) 'request)
                   '((type . "eval") (view . 1) (source . "f")
                     (args . ["a.next" nil 5 ((k . "v")) [1]]) (timeout . 250))))
    ;; Without a callback only an error is told.
    (ladybird-eval "1")
    (should-not (ladybird-render-test-messages
                  (funcall answer "eval_result" '(value . 1))))
    (ladybird-eval "1")
    (should (equal (ladybird-render-test-messages
                     (funcall answer "error" '(message . "100% wrong")))
                   '("ladybird: 100% wrong")))
    ;; Arguments that are no JSON leave the connection alone.
    (should-error (ladybird-eval "f" callback (list buffer)))
    (should (ladybird--ready-p conn))))

(ert-deftest ladybird-render-test-eval-page ()
  ;; Away from a page buffer the page used last is meant.
  (ladybird-render-test-with-eval
    (with-temp-buffer
      (dolist (call (list (lambda () (ladybird-eval "1"))
                          (lambda () (ladybird-eval-sync "1"))
                          (lambda () (ladybird-load-html "a"))
                          (lambda () (ladybird-screenshot nil "full"))
                          #'ladybird-current-url #'ladybird-current-title))
        (should-error (funcall call) :type 'user-error))
      (should-not (ladybird-test-sent))
      (setq ladybird--last-buffer buffer)
      (ladybird-eval "1" callback)
      (ladybird-load-html "<p>é")
      (should (equal (mapcar (lambda (m) (map-delete (copy-alist m) 'request))
                             (ladybird-test-sent))
                     '(((type . "eval") (view . 1) (source . "1"))
                       ((type . "load_html") (view . 1) (html . "<p>é")))))
      (ladybird-test-receive conn (ladybird-render-test-state))
      (ladybird--drop conn)
      (should (equal answers '((nil "the connection to test was lost"))))
      ;; The page has its URL and title while the connection is down.
      (should-error (ladybird-eval "1") :type 'user-error)
      (should (equal (ladybird-current-url) "mock://one"))
      (should (equal (ladybird-current-title) "One"))))
  ;; The callback of a page whose buffer is killed is called too.
  (ladybird-render-test-with-eval
    (ladybird-eval "1" callback)
    (kill-buffer buffer)
    (should (equal answers '((nil "the connection to test was lost")))))
  ;; A server without eval is not asked.
  (ladybird-render-test-with-view
    (should-error (ladybird-eval "1") :type 'user-error)
    (should-not (ladybird-test-sent))))

(ert-deftest ladybird-render-test-edit-field ()
  (ladybird-render-test-with-eval
    (let ((page (current-buffer))
          (text "One\ntwo")
          (id nil)
          (kill-ring nil))
      (cl-letf* (((symbol-function 'ladybird-eval-sync)
                  (lambda (source &optional args &rest _)
                    (should (eq source ladybird--edit-field-source))
                    (setq id (car args))
                    text))
                 (edit (lambda (finish &optional insert)
                         (with-current-buffer page
                           (ladybird-edit-field)
                           (with-current-buffer (window-buffer)
                             (should (equal (buffer-string) text))
                             (when insert (insert insert))
                             (funcall finish))
                           (car (ladybird-test-sent))))))
        (save-window-excursion
          (should-not (funcall edit #'string-edit-abort "x"))
          (should-not (funcall edit #'string-edit-done))
          (let ((sent (funcall edit #'string-edit-done "é ")))
            (should (equal (map-delete (copy-alist sent) 'request)
                           `((type . "fill") (view . 1)
                             (selector . ,(format "[data-ladybird-field=\"%s\"]" id))
                             (text . "é One\ntwo") (timeout . 5000)))))
          (funcall answer "done")
          (should (equal (map-delete (copy-alist (car ladybird-test-sent)) 'request)
                         `((type . "eval") (view . 1)
                           (source . ,ladybird--edit-field-source) (args . [nil]))))
          (funcall answer "eval_result" '(value . "é One\n\ntwo\n"))
          (should-not kill-ring)
          ;; What the field does not take is kept.
          (funcall edit #'string-edit-done "1 ")
          (funcall answer "done")
          (should (equal (ladybird-render-test-messages
                           (funcall answer "eval_result" '(value . "1 On")))
                         '("ladybird: the field has another text now; \
the text is in the kill ring")))
          (should (equal (car kill-ring) "1 One\ntwo"))
          (funcall edit #'string-edit-done "2 ")
          (should (equal (ladybird-render-test-messages
                           (funcall answer "error" '(message . "nothing matches")))
                         '("ladybird: nothing matches; the text is in the kill ring")))
          (should (equal (car kill-ring) "2 One\ntwo"))
          (setq ladybird--view nil
                ladybird-test-sent nil)
          (should-not (funcall edit #'string-edit-done "3 "))
          (should (equal (car kill-ring) "3 One\ntwo"))
          (setq text nil)
          (should-error (ladybird-edit-field) :type 'user-error))))))

(ert-deftest ladybird-render-test-fill-login ()
  (ladybird-render-test-with-eval
    (let ((fields [t t])
          (arguments nil)
          (during nil)
          (confirm nil))
      (cl-letf* (((symbol-function 'ladybird-eval-sync)
                  (lambda (source args)
                    (should (eq source ladybird--login-fields-source))
                    (setq arguments args)
                    (when during (funcall during))
                    fields))
                 ((symbol-function 'completing-read)
                  (lambda (_prompt logins &rest _)
                    (should (member (mapcar #'car logins)
                                    '(("ada" "bob") ("ada" "eve"))))
                    (car (car (last logins)))))
                 ((symbol-function 'yes-or-no-p) (lambda (_) confirm))
                 (visit (lambda (url) (setf (alist-get 'url ladybird--state) url)))
                 (login (lambda (url)
                          (setq ladybird-test-sent nil)
                          (funcall visit url)
                          (ladybird-fill-login)
                          (cl-loop while (cdr (assq 'text (car ladybird-test-sent)))
                                   for sent = (car ladybird-test-sent)
                                   for filled = (cons (alist-get 'selector sent)
                                                      (alist-get 'text sent))
                                   until (member filled all)
                                   collect filled into all
                                   do (funcall answer "done")
                                   finally return all)))
                 (field (lambda (kind)
                          (format "[data-ladybird-field=\"%s-%s\"]"
                                  (cadr arguments) kind))))
        (ladybird-render-test-logging-in "machine example.org login ada password one
machine example.org port 443 login bob password two
machine example.org port https login ada password one
machine example.org port 8443 login eve password three
machine localhost login joe password four\n"
            nil
          (should (equal (funcall login "https://example.org/login?a=b")
                         `((,(funcall field "user") . "bob")
                           (,(funcall field "password") . "two"))))
          (should (equal (car arguments) "https://example.org"))
          (setq fields [t nil])
          (should (equal (funcall login "https://example.org/")
                         `((,(funcall field "user") . "bob"))))
          (setq fields [nil t])
          (should (equal (funcall login "https://example.org/")
                         `((,(funcall field "password") . "two"))))
          ;; A user name that cannot be filled in keeps the password back.
          (setq fields [t t]
                ladybird-test-sent nil)
          (ladybird-fill-login)
          (funcall answer "error" '(message . "hidden"))
          (should (= (length ladybird-test-sent) 1))
          ;; A page that is killed meanwhile leaves it to no other page.
          (let ((page (current-buffer))
                (live (symbol-function 'buffer-live-p)))
            (setq ladybird-test-sent nil)
            (ladybird-fill-login)
            (cl-letf (((symbol-function 'buffer-live-p)
                       (lambda (object) (and (not (eq object page)) (funcall live object)))))
              (funcall answer "done"))
            (should (= (length ladybird-test-sent) 1)))
          ;; What the server says about the password can quote it.
          (setq fields [nil t])
          (ladybird-fill-login)
          (should (equal (ladybird-render-test-messages
                           (funcall answer "error" '(message . "no value: two")))
                         '("ladybird: the password was not filled in")))
          ;; Ports, and a page that is not encrypted but of the machine itself.
          (setq fields [t t])
          (should (equal (mapcar #'cdr (funcall login "https://example.org:8443/"))
                         '("eve" "three")))
          (should (equal (car arguments) "https://example.org:8443"))
          (should (equal (mapcar #'cdr (funcall login "http://localhost:8080/"))
                         '("joe" "four")))
          ;; Without a form, for another site, or in the clear.
          (setq ladybird-test-sent nil)
          (dolist (answer '([nil nil] nil))
            (setq fields answer)
            (should-error (ladybird-fill-login) :type 'user-error))
          (setq fields [t t]
                during (lambda () (funcall visit "https://example.com/")))
          (should-error (ladybird-fill-login) :type 'user-error)
          (setq during nil)
          (dolist (url '("https://example.com/" "about:blank" "file:///example.org"
                         "http://example.org/"))
            (funcall visit url)
            (should-error (ladybird-fill-login) :type 'user-error))
          (should-not ladybird-test-sent)
          (setq confirm t)
          (should (= (length (funcall login "http://example.org/")) 2))
          (should (equal (car arguments) "http://example.org")))
        ;; Some backends take t for the name of a user.
        (cl-letf (((symbol-function 'auth-source-search) #'list))
          (should-not (plist-get (ladybird--stored-logins "https://example.org" nil 1)
                                 :user)))))))

(ert-deftest ladybird-render-test-imenu ()
  (ladybird-render-test-with-eval
    (require 'imenu)
    (cl-letf* ((headings [[1 "Mock"] [2 "Setup"] [3 " Exam\nple "] [2 ""]
                          [3 "Exam\tple"] [1000000 "Deep"]])
               ((symbol-function 'ladybird-eval-sync)
                (lambda (source &rest _)
                  (should (eq source ladybird--headings-source))
                  headings))
               (tick (buffer-modified-tick))
               (index (imenu--make-index-alist)))
      ;; One without a text is left out, and the names differ.
      (should (equal (mapcar #'car index)
                     '("Mock" "  Setup" "    Exam ple" "    Exam ple (2)"
                       "          Deep")))
      (imenu (nth 3 index))
      (should (equal (map-delete (copy-alist (car (ladybird-test-sent))) 'request)
                     `((type . "eval") (view . 1)
                       (source . ,ladybird--scroll-to-heading-source)
                       (args . [4 "Exam\tple"]))))
      (should (equal (ladybird-render-test-messages
                       (funcall answer "error" '(message . "Error: gone")))
                     '("ladybird: Error: gone")))
      ;; What was kept is not used again.
      (should-not (= tick (buffer-modified-tick)))
      (should-not (buffer-modified-p))
      (setq headings [[1 "Other"]])
      (should (equal (mapcar #'car (imenu--make-index-alist)) '("Other")))
      (setq headings [])
      (should-error (imenu--make-index-alist) :type 'imenu-unavailable))))

(ert-deftest ladybird-render-test-follow-link ()
  (ladybird-render-test-with-eval
    (let ((links [["" "https://example.org/a"] ["Mail" "mailto:a@example.org"]
                  [" Set\nup " "https://example.org/b"]
                  ["Setup" "https://example.org/b"] ["Setup" "https://example.org/b"]
                  ["Setup" "https://example.org/c"]])
          (choice "Setup  https://example.org/c")
          (opened nil))
      (cl-letf (((symbol-function 'ladybird-eval-sync)
                 (lambda (source &rest _)
                   (should (eq source ladybird--links-source))
                   links))
                ((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _)
                   (let ((all (all-completions "" table)))
                     (should (equal all '("https://example.org/a"
                                          "Set up  https://example.org/b"
                                          "Setup  https://example.org/b"
                                          "Setup  https://example.org/c")))
                     ;; What Embark takes for the target.
                     (should (equal (get-text-property 0 'multi-category (nth 1 all))
                                    '(url . "https://example.org/b"))))
                   (should (eq (completion-metadata-get
                                (completion-metadata "" table nil) 'category)
                               'multi-category))
                   ;; A part of the URL completes too.
                   (should (equal (car (completion-try-completion
                                        "org/c" table nil 5
                                        (completion-metadata "" table nil)))
                                  "Setup  https://example.org/c"))
                   (if (functionp choice) (funcall choice) choice)))
                ((symbol-function 'ladybird--open)
                 (lambda (&rest arguments) (push arguments opened))))
        (call-interactively #'ladybird-follow-link)
        (should (equal (ladybird-test-sent)
                       '(((type . "load") (view . 1) (url . "https://example.org/c")))))
        (let ((current-prefix-arg '(4)))
          (call-interactively #'ladybird-follow-link))
        (should (equal opened `(("https://example.org/c" ,ladybird--host nil))))
        ;; A link to a file here shows the file.
        (cl-letf (((symbol-function 'ladybird--file-link) #'identity)
                  ((symbol-function 'ladybird--open-file-link)
                   (lambda (file) (push file opened))))
          (call-interactively #'ladybird-follow-link)
          (should (equal (pop opened) "https://example.org/c")))
        ;; A page that closes while its link is read has no other follow it.
        (let ((other (ladybird--make-view-buffer conn 2 "https://example.org/other"))
              (page (current-buffer)))
          (setq choice (lambda () (set-buffer other) "Setup  https://example.org/c"))
          (should-error (call-interactively #'ladybird-follow-link) :type 'user-error)
          (set-buffer page))
        (setq links [["Mail" "mailto:a@example.org"]])
        (should-error (call-interactively #'ladybird-follow-link) :type 'user-error)
        (should (equal (length (ladybird-test-sent "load")) 1))))))

(ert-deftest ladybird-render-test-eval-command ()
  (ladybird-render-test-with-eval
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "1")))
      (call-interactively #'ladybird-eval))
    (should (equal (ladybird-render-test-messages
                     (funcall answer "error" '(message . "TypeError: no")))
                   '("ladybird: TypeError: no")))
    (let ((shown nil))
      (cl-letf (((symbol-function 'display-message-or-buffer)
                 (lambda (text &rest _) (push text shown))))
        (ladybird--show-value '((a . [1 nil])) nil)
        (ladybird--show-value "%s" nil))
      (should (equal shown '("\"%s\"" "((a . [1 nil]))"))))))

(ert-deftest ladybird-render-test-elements ()
  (ladybird-render-test-with-eval
    (let ((sent (lambda () (map-delete (copy-alist (car ladybird-test-sent)) 'request))))
      (should-not (ladybird-click "#go" callback))
      (should (equal (funcall sent) '((type . "click") (view . 1) (selector . "#go"))))
      (funcall answer "done")
      (should (equal answers '((t nil))))
      (ladybird-fill "#q" "é" callback 0.5)
      (should (equal (funcall sent) '((type . "fill") (view . 1) (selector . "#q")
                                      (text . "é") (timeout . 500))))
      (funcall answer "error" '(message . "nothing matches #q, after 500 ms"))
      (should (equal (car answers) '(nil "nothing matches #q, after 500 ms")))
      (ladybird-wait-for "#late" callback)
      (should (equal (funcall sent) '((type . "wait_for") (view . 1) (selector . "#late"))))
      (ladybird-screenshot "/tmp/a.png" "element" callback "#go")
      (should (equal (funcall sent) '((type . "screenshot") (view . 1) (kind . "element")
                                      (path . "/tmp/a.png") (selector . "#go"))))
      ;; Interactively only an error is told.
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "#go")))
        (call-interactively #'ladybird-click)
        (should (equal (funcall sent) '((type . "click") (view . 1) (selector . "#go"))))
        (should-not (ladybird-render-test-messages (funcall answer "done")))
        (call-interactively #'ladybird-fill)
        (should (equal (funcall sent) '((type . "fill") (view . 1) (selector . "#go")
                                        (text . "#go"))))
        (should (equal (ladybird-render-test-messages
                         (funcall answer "error" '(message . "no")))
                       '("ladybird: no"))))))
  ;; A server without elements is not asked.
  (ladybird-render-test-with-view
    (push '(features . ["eval"]) (ladybird--conn-server-info conn))
    (should-error (ladybird-click "a" #'ignore) :type 'user-error)
    (should-error (ladybird-wait-for "a" #'ignore) :type 'user-error)
    (should-not (ladybird-test-sent))))

(ert-deftest ladybird-render-test-repl ()
  (ladybird-render-test-with-eval
    (let ((ladybird-console-buffer " *ladybird-test-console*")
          (console (lambda (level text)
                     (ladybird-test-receive conn `((type . "console") (view . 1)
                                                   (level . ,level) (text . ,text)))))
          (input (lambda (text)
                   (goto-char (point-max))
                   (insert text)
                   (comint-send-input))))
      (save-window-excursion
        (ladybird-repl)
        (should (eq (current-buffer) (buffer-local-value 'ladybird--repl buffer)))
        (should (eq ladybird--repl-page buffer)))
      (let ((repl (buffer-local-value 'ladybird--repl buffer)))
        (unwind-protect
            (with-current-buffer repl
              ;; The page's console output is turned on once.
              (should (equal (ladybird-test-sent "set_console")
                             '(((type . "set_console") (view . 1) (enabled . t)))))
              (should (equal (buffer-string) "js> "))
              (should (eq (key-binding (kbd "TAB")) #'completion-at-point))
              (funcall input "document.title")
              (should (equal (map-delete (copy-alist (car ladybird-test-sent)) 'request)
                             '((type . "eval") (view . 1) (source . "document.title")
                               (print . t))))
              ;; Output while the script runs comes before its value.
              (funcall console "log" "during")
              (funcall answer "eval_result" '(value . "\"One\""))
              (should (equal (buffer-string) "js> document.title\nduring\n\"One\"\njs> "))
              ;; Output while a prompt waits goes above it.
              (insert "doc")
              (funcall console "warn" "later")
              (should (equal (buffer-string)
                             "js> document.title\nduring\n\"One\"\nlater\njs> doc"))
              (should (eq (get-text-property (- (point-max) 10) 'font-lock-face) 'warning))
              (should (= (point) (point-max)))
              (should (= (marker-position (process-mark (get-buffer-process repl)))
                         (- (point-max) 3)))
              (funcall input "")
              (funcall answer "error" '(message . "ReferenceError: doc"))
              (should (string-suffix-p "js> doc\nReferenceError: doc\njs> " (buffer-string)))
              (should (eq (get-text-property (- (point-max) 6) 'font-lock-face) 'error))
              ;; A blank line asks nothing.
              (setq ladybird-test-sent nil)
              (funcall input " ")
              (should (string-suffix-p "js>  \njs> " (buffer-string)))
              (should-not ladybird-test-sent)
              ;; Output that comes while the page is asked for names goes
              ;; before the input that is completed.
              (insert "document.bo")
              (cl-letf (((symbol-function 'ladybird--repl-matches)
                         (lambda (&rest _)
                           (funcall console "log" "tick")
                           '("body" "bgColor"))))
                (completion-at-point))
              (should (string-suffix-p "tick\njs> document.body" (buffer-string)))
              (delete-region (process-mark (get-buffer-process repl)) (point-max))
              ;; The REPL of a page is kept, and acts on that page.
              (with-current-buffer buffer
                (save-window-excursion (ladybird-repl))
                (should (eq ladybird--repl repl)))
              (should (= (length (ladybird-test-sent "set_console")) 0))
              (let ((ladybird--last-buffer nil))
                (should (eq (ladybird--target-buffer) buffer)))
              ;; Output of the page goes to the console buffer only while
              ;; the console is on, which the REPL keeps the page sending.
              (should-not (get-buffer ladybird-console-buffer))
              (with-current-buffer buffer
                (save-window-excursion (ladybird-toggle-console))
                (funcall console "log" "both")
                (ladybird-toggle-console))
              (should (string-suffix-p "both\njs> " (buffer-string)))
              (should (with-current-buffer ladybird-console-buffer
                        (string-suffix-p "[log] both\n" (buffer-string))))
              (should (equal (mapcar (lambda (m) (alist-get 'enabled m))
                                     (ladybird-test-sent "set_console"))
                             '(t t)))
              ;; Without the page there is nothing to run input in.
              (kill-buffer buffer)
              (let ((ladybird--last-buffer (current-buffer)))
                (should-error (ladybird--target-buffer) :type 'user-error))
              (funcall input "1")
              (should (string-suffix-p "js> 1\nThe page is closed\njs> " (buffer-string))))
          (kill-buffer repl)
          (when (get-buffer ladybird-console-buffer)
            (kill-buffer ladybird-console-buffer))))))
  ;; Killing the REPL stops the output only it wanted.
  (ladybird-render-test-with-eval
    (save-window-excursion (ladybird-repl))
    (let ((repl (buffer-local-value 'ladybird--repl buffer)))
      (setq ladybird-test-sent nil)
      (kill-buffer repl)
      (should-not (buffer-local-value 'ladybird--repl buffer))
      (should (equal (ladybird-test-sent "set_console")
                     '(((type . "set_console") (view . 1) (enabled)))))
      (should-not (memq #'ladybird--repl-console
                        (buffer-local-value 'ladybird-console-functions buffer))))))

(ert-deftest ladybird-render-test-page-hooks ()
  (ladybird-render-test-with-view
    (let* ((calls nil)
           (record (lambda (name)
                     (lambda (&rest arguments)
                       (push (cons name arguments) calls)
                       (should (eq (current-buffer) buffer)))))
           (ladybird-console-buffer " *ladybird-test-console*")
           (ladybird-load-finished-functions
            (list (lambda (_) (error "Boom")) (funcall record 'finished)))
           (ladybird-url-changed-functions (list (funcall record 'url)))
           (ladybird-title-changed-functions (list (funcall record 'title)))
           (ladybird-console-functions (list (funcall record 'console)))
           (ladybird-view-closed-functions (list (funcall record 'closed)))
           (receive (lambda (&rest messages)
                      (setq calls nil)
                      (with-temp-buffer
                        (apply #'ladybird-test-receive conn messages))
                      (reverse calls))))
      (should (equal (funcall receive (ladybird-render-test-state))
                     '((url "mock://one") (title "One"))))
      (should-not (funcall receive (ladybird-render-test-state '(loading . t))))
      (should (equal (funcall receive (ladybird-render-test-state '(title . "Two")))
                     '((title "Two"))))
      (should (equal (ladybird-render-test-messages
                       (should (equal (funcall receive
                                               '((type . "load_finished") (view . 1)
                                                 (url . "mock://one")))
                                      '((finished "mock://one")))))
                     '("ladybird-load-finished-functions: (error \"Boom\")")))
      (unwind-protect
          (should (equal (funcall receive '((type . "console") (view . 1)
                                            (level . "warn") (text . "careful")))
                         '((console "warn" "careful"))))
        (when (get-buffer ladybird-console-buffer)
          (kill-buffer ladybird-console-buffer)))
      ;; A view without a buffer calls nothing.
      (should-not (funcall receive '((type . "load_finished") (view . 2)
                                     (url . "mock://two"))))
      (should (equal (funcall receive '((type . "view_closed") (view . 1)
                                        (reason . "closed")))
                     '((closed "closed"))))
      (should-not (buffer-live-p buffer)))))

(ert-deftest ladybird-render-test-page-hook-kills ()
  (ladybird-render-test-with-view
    (let ((ladybird-url-changed-functions (list (lambda (_) (kill-buffer))))
          (ladybird-title-changed-functions (list (lambda (_) (ert-fail "called")))))
      (should-not (ladybird-render-test-messages
                    (ladybird-test-receive conn (ladybird-render-test-state))))
      (should-not (buffer-live-p buffer))))
  ;; The server is not asked to close a view that is closed.
  (ladybird-render-test-with-view
    (let ((ladybird-view-closed-functions (list (lambda (_) (kill-buffer)))))
      (ladybird-test-receive conn (ladybird-render-test-state)
                             '((type . "view_closed") (view . 1) (reason . "client")))
      (should-not (buffer-live-p buffer))
      (should-not (ladybird-test-sent "close_view")))))

(ert-deftest ladybird-render-test-create-view-not-sent ()
  ;; A buffer whose `create_view' cannot be written stays and asks again.
  (ladybird-render-test-with-view
    (let ((new (ladybird--make-view-buffer conn nil "mock://two")))
      (cl-letf (((symbol-function 'ladybird--write)
                 (lambda (&rest _) (error "Broken pipe"))))
        (with-current-buffer new
          (ladybird--create-view)
          (should-not ladybird--creating)))
      (should (buffer-live-p new)))))

(ert-deftest ladybird-render-test-create-view-not-json ()
  ;; A buffer whose `create_view' is no JSON does not wait for a view.
  (ladybird-render-test-with-view
    (with-current-buffer (ladybird--make-view-buffer conn nil "http://x/\377")
      (should-error (ladybird--create-view))
      (should-not (ladybird--conn-creating conn)))))

(ert-deftest ladybird-render-test-lost-while-creating ()
  ;; A connection that is lost while its only page asks for a view is
  ;; dialled again, and the page asks again.
  (ladybird-render-test-with-view
    (pcase-dolist (`(,function . ,lost)
                   `((ladybird--write . ,(lambda (&rest _) (error "Broken pipe")))
                     ;; The process has ended, its sentinel has not run.
                     (process-live-p . ignore)))
      (ladybird--forget-view)
      (cl-letf (((symbol-function function) lost))
        (ladybird--create-view))
      (when (ladybird--conn-process conn)
        (ladybird--drop conn))
      (should (eq (ladybird--conn-state conn) 'redialing))
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn (ladybird-test-welcome))
      (should (= (length (ladybird-test-sent "create_view")) 1))
      (ladybird-test-receive conn '((type . "view_created") (view . 5)
                                    (url . "mock://one") (title . "One")))
      (should (= ladybird--view 5))
      (should-not (ladybird--conn-creating conn)))))

(ert-deftest ladybird-render-test-screenshot-path ()
  ;; The directory of the buffer the caller is in counts.
  (ladybird-render-test-with-view
    (setq default-directory "/page/"
          ladybird--last-buffer buffer)
    (cl-letf (((symbol-function 'ladybird--local-server-p) #'always))
      (with-temp-buffer
        (setq default-directory "/caller/")
        (ladybird-screenshot "shot.png" "visible")))
    (should (equal (alist-get 'path (car ladybird-test-sent)) "/caller/shot.png"))))

(ert-deftest ladybird-render-test-bookmark ()
  (require 'bookmark)
  (ladybird-render-test-with-view
    (setq ladybird--host '("one" (:kind ssh :host "one")))
    (let ((record (funcall bookmark-make-record-function)))
      (should (equal record '("mock://one" (location . "mock://one") (host . "one")
                              (handler . ladybird-bookmark-jump))))
      (ladybird-test-receive conn (ladybird-render-test-state '(title . "A\nb")))
      (should (equal (car (funcall bookmark-make-record-function)) "A b"))
      ;; The page opens on its host and the command that jumps shows it.
      (let ((bookmark-alist (list record))
            (bookmark-use-annotations nil)
            (ladybird-hosts '(("one" . "ssh:one")))
            (opened nil)
            (page (generate-new-buffer " *ladybird-test-page*")))
        (unwind-protect
            (save-window-excursion
              (delete-other-windows)
              (cl-letf (((symbol-function 'ladybird--open)
                         (lambda (&rest arguments)
                           (push arguments opened)
                           (switch-to-buffer page))))
                (let ((before (window-buffer)))
                  (bookmark-jump-other-window "mock://one")
                  (should (equal opened
                                 '(("mock://one" ("one" (:kind ssh :host "one"))))))
                  (should (eq (window-buffer) page))
                  (should (eq (window-buffer (next-window)) before)))))
          (kill-buffer page))))))

(ert-deftest ladybird-render-test-org-link ()
  (require 'ladybird-org)
  (defvar org-stored-links)
  (defvar org-store-link-plist)
  (ladybird-render-test-with-view
    (let ((org-stored-links nil)
          (org-store-link-plist nil))
      (ladybird-test-receive conn (ladybird-render-test-state
                                   '(url . "https://mock.invalid/a?b=c")
                                   '(title . "A [title]")))
      (call-interactively #'org-store-link)
      (should (equal org-stored-links
                     '(("https://mock.invalid/a?b=c" "A [title]"))))
      (with-temp-buffer
        (should-not (ladybird-org-store-link))))))

(defun ladybird-render-test-pages (&rest fields)
  "Return the values that each of `ladybird-pages' has for the keywords FIELDS."
  (mapcar (lambda (page) (mapcar (lambda (field) (plist-get page field)) fields))
          (ladybird-pages)))

(ert-deftest ladybird-render-test-pages ()
  (ladybird-render-test-with-view
    (should (equal (ladybird-render-test-pages :buffer :host :title :url :sound
                                               :loading :private :owner :opener)
                   `((,buffer "test" nil "mock://one" nil nil nil nil nil))))
    (ladybird-test-receive
     conn (ladybird-render-test-state '(title . " A\n title ") '(loading . t) '(audible . t))
     ;; A program opened one, which opened another.
     '((type . "view_added") (view . 3) (url . "mock://agent") (title . "Agent")
       (owner . "claude") (private . t))
     '((type . "view_added") (view . 4) (opener . 3) (url . "mock://child")
       (owner . "")))
    (should (equal (ladybird-render-test-pages :title :url :sound :loading :private)
                   '(("A title" "mock://one" "playing" t nil)
                     ("Agent" "mock://agent" nil nil t)
                     (nil "mock://child" nil nil nil))))
    (should (equal (ladybird-render-test-pages :buffer :owner)
                   `((,buffer nil) (nil "claude") (nil ""))))
    (let* ((ids (mapcar #'car (ladybird-render-test-pages :id)))
           (agent (nth 1 ids)))
      (should (equal (ladybird-render-test-pages :opener) `((nil) (nil) (,agent))))
      ;; The pages are in the order they were opened, whichever buffer was
      ;; used last, and a page keeps its id when its buffer comes and goes.
      (let ((new (ladybird--make-view-buffer nil nil "mock://new" ladybird-test-host)))
        (save-window-excursion
          (switch-to-buffer new)
          (ladybird-switch-to-page agent)
          (let ((shown (current-buffer)))
            (should (equal (ladybird-render-test-pages :buffer)
                           `((,buffer) (,shown) (nil) (,new))))
            (should (equal (take 3 (mapcar #'car (ladybird-render-test-pages :id))) ids))
            (should (equal (ladybird-render-test-pages :opener)
                           `((nil) (nil) (,agent) (nil))))
            (kill-buffer shown)))
        (should (equal (ladybird-render-test-pages :buffer) `((,buffer) (nil) (nil) (,new))))
        (should (equal (take 3 (mapcar #'car (ladybird-render-test-pages :id))) ids))
        (kill-buffer new))
      ;; Those without a buffer are out of reach while the server is.
      (ladybird--drop conn)
      (should (equal (ladybird-render-test-pages :url) '(("mock://one")))))))

(ert-deftest ladybird-render-test-pages-in-mode-hook ()
  ;; A new page is one of the pages when `ladybird-mode-hook' runs.
  (ladybird-render-test-with-view
    (let* ((ids nil)
           (ladybird-mode-hook
            (list (lambda () (setq ids (ladybird-render-test-pages :id)))))
           (two (ladybird--make-view-buffer conn 2 "mock://two")))
      (should (= (length ids) 2))
      (should (equal ids (ladybird-render-test-pages :id)))
      (kill-buffer two))))

(ert-deftest ladybird-render-test-pages-of-two-servers ()
  ;; Servers count their views from 1, each for itself.
  (ladybird-render-test-with-view
    (let* ((other (ladybird-test-connect '("other" (:kind unix :path "/x"))))
           (far (ladybird--make-view-buffer other 1 "mock://far")))
      (dolist (first (list buffer far))
        (save-window-excursion
          (switch-to-buffer first)
          (should (equal (ladybird-render-test-pages :buffer) `((,buffer) (,far))))))
      (pcase-let ((`((,one) (,two)) (ladybird-render-test-pages :id)))
        (should-not (equal one two))
        (ladybird-close-page two)
        (should (buffer-live-p buffer))
        (should-not (buffer-live-p far))))))

(ert-deftest ladybird-render-test-pages-server-restart ()
  ;; The pages of another server process are others, whatever their views.
  (ladybird-render-test-with-view
    (let* ((log (alist-get 'log (ladybird-test-welcome)))
           (welcome (lambda (log &rest views)
                      (ladybird--drop conn)
                      (ladybird-test-run-timer (ladybird--conn-timer conn))
                      (ladybird-test-receive
                       conn `((log . ,log)
                              ,@(assq-delete-all 'log (ladybird-test-welcome views)))))))
      (funcall welcome log '((view . 1) (url . "mock://one"))
               '((view . 2) (url . "mock://agent") (owner . "claude")))
      (let ((ids (mapcar #'car (ladybird-render-test-pages :id))))
        ;; The same process lists the same pages.
        (funcall welcome log '((view . 1) (url . "mock://one"))
                 '((view . 2) (url . "mock://agent") (owner . "claude")))
        (should (equal (mapcar #'car (ladybird-render-test-pages :id)) ids))
        (funcall welcome (concat log ".other") '((view . 2) (url . "mock://else") (owner . "codex")))
        (should (equal (ladybird-render-test-pages :url) '(("mock://one") ("mock://else"))))
        (should (equal (car (ladybird-render-test-pages :id)) (list (car ids))))
        (should-not (equal (nth 1 (ladybird-render-test-pages :id)) (cdr ids)))
        (setq ladybird-test-sent nil)
        (ladybird-close-page (nth 1 ids))
        (should-not (ladybird-test-sent "close_view"))
        (should-error (ladybird-switch-to-page (nth 1 ids)) :type 'user-error)))))

(ert-deftest ladybird-render-test-pages-detached ()
  ;; The pages of a connection that is closed cannot be shown.
  (ladybird-render-test-with-view
    (ladybird-test-receive conn '((type . "view_added") (view . 2) (url . "mock://two")))
    (let ((two (caar (last (ladybird-render-test-pages :id)))))
      (ladybird-detach)
      (should-not (ladybird-pages))
      (should-error (ladybird-switch-to-page two) :type 'user-error)
      ;; One that the prompt read before the connection was closed.
      (should-error (ladybird-switch-to-page (cons conn 2)) :type 'user-error)
      (ladybird-close-page two)
      (should-not (ladybird-pages)))))

(ert-deftest ladybird-render-test-close-page ()
  (ladybird-render-test-with-view
    (let ((added (lambda (view)
                   (ladybird-test-receive conn `((type . "view_added") (view . ,view)
                                               (url . "mock://agent") (owner . "claude")))
                   (plist-get (car (last (ladybird-pages))) :id)))
          (closed (lambda (page)
                    (setq ladybird-test-sent nil)
                    (ladybird-close-page page)
                    (mapcar (lambda (message) (alist-get 'view message))
                            (ladybird-test-sent "close_view")))))
      (let ((page (funcall added 2)))
        (should (equal (funcall closed page) '(2)))
        (ladybird-test-receive conn '((type . "view_closed") (view . 2) (reason . "client")))
        (should-not (funcall closed page)))
      ;; The page of a program is closed too when it has a buffer.
      (let ((page (funcall added 3)))
        (ladybird--restore-kept conn 3)
        (should (equal (funcall closed page) '(3)))
        (should (equal (ladybird-render-test-pages :buffer) `((,buffer)))))
      (let ((ladybird-keep-view-on-kill t)
            (page (caar (ladybird-render-test-pages :id))))
        (should (equal (funcall closed page) '(1)))
        (should-not (buffer-live-p buffer))
        (should-not (funcall closed page))))))

(ert-deftest ladybird-render-test-pages-changed ()
  (ladybird-render-test-with-view
    (let* ((runs 0)
           (ladybird--pages-timer nil)
           (ladybird-pages-changed-hook (list (lambda () (cl-incf runs))))
           (runs-of (lambda (&rest messages)
                      (setq runs 0)
                      (if (functionp (car messages))
                          (funcall (car messages))
                        (apply #'ladybird-test-receive conn messages))
                      (should (= runs 0))
                      (when ladybird--pages-timer
                        (ladybird-test-run-timer ladybird--pages-timer))
                      (should-not ladybird--pages-timer)
                      runs)))
      (should (= (funcall runs-of (ladybird-render-test-state)
                          (ladybird-render-test-state '(title . "Two")))
                 1))
      (should (= (funcall runs-of '((type . "favicon") (view . 1) (png . ""))) 1))
      (should (= (funcall runs-of '((type . "cursor") (view . 1) (cursor . "text"))) 0))
      ;; A page without a buffer.
      (should (= (funcall runs-of '((type . "view_added") (view . 2) (url . "mock://two"))) 1))
      (should (= (funcall runs-of '((type . "state") (view . 2) (title . "Two"))) 1))
      (should (= (funcall runs-of '((type . "view_closed") (view . 2) (reason . "client"))) 1))
      (let ((new nil))
        (should (= (funcall runs-of (lambda ()
                                      (setq new (ladybird--make-view-buffer
                                                 conn nil "mock://new"))))
                   1))
        (should (= (funcall runs-of (lambda () (kill-buffer new))) 1)))
      (let ((ladybird-pages-changed-hook nil))
        (ladybird-test-receive conn (ladybird-render-test-state))
        (should-not ladybird--pages-timer))
      (should (= (funcall runs-of (lambda () (ladybird--drop conn))) 1)))))

(ert-deftest ladybird-render-test-tab-line ()
  (require 'tab-line)
  (ladybird-render-test-with-view
    (should-not tab-line-format)
    (let* ((two (ladybird--make-view-buffer conn 2 "mock://two"))
           (names (lambda ()
                    (mapcar (lambda (tab) (substring-no-properties (alist-get 'name tab)))
                            (funcall tab-line-tabs-function))))
           (key (lambda ()
                  (funcall tab-line-cache-key-function (funcall tab-line-tabs-function))))
           (title (lambda (view title &rest fields)
                    (ladybird-test-receive conn `((type . "state") (view . ,view)
                                                (url . "mock://page") (title . ,title)
                                                ,@fields)))))
      (save-window-excursion
        (switch-to-buffer buffer)
        (tab-line-mode 1)
        (should (equal (funcall names) '("mock://one" "mock://two")))
        ;; A tab stays where it is when its page goes to another URL, and
        ;; the line is drawn again for a page in the background.
        (funcall title 1 "Zebra")
        (let ((before (funcall key)))
          (funcall title 2 "A title of more than twenty columns" '(audible . t))
          (should-not (equal (funcall key) before)))
        (should (equal (funcall names) '("Zebra" "A title of more tha… [playing]")))
        (let ((before (funcall key)))
          (with-current-buffer two
            (setq ladybird--favicon '(image :type png :data "icon")))
          (should-not (equal (funcall key) before))
          (should (equal (get-text-property
                          0 'display (alist-get 'name (nth 1 (funcall tab-line-tabs-function))))
                         '(image :type png :data "icon"))))
        (should (equal (mapcar (lambda (tab) (alist-get 'selected tab))
                               (funcall tab-line-tabs-function))
                       '(t nil)))
        ;; A page without a buffer has no tab.
        (ladybird-test-receive conn '((type . "view_added") (view . 3) (url . "mock://three")))
        (should (= (length (funcall names)) 2))
        (should (memq tab-line-new-button
                      (tab-line-format-template (funcall tab-line-tabs-function))))
        ;; The new button opens a page in its window, on the server of the
        ;; one there and as private, and takes the release of the mouse button.
        (should (eq (command-remapping 'tab-line-new-tab) #'ladybird-tab-line-new-tab))
        (let* ((window (selected-window))
               (opened nil)
               (click (lambda ()
                        (let ((unread-command-events
                               '((mouse-movement nil) (mouse-1 nil) ?a)))
                          (with-selected-window (split-window)
                            (with-temp-buffer
                              (ladybird-tab-line-new-tab
                               `(down-mouse-1 (,window tab-line (0 . 0) 0)))))
                          (should (equal unread-command-events '(?a))))
                        (delete-other-windows window)
                        (pop opened))))
          (cl-letf (((symbol-function 'ladybird--read-url-on)
                     (lambda (host prompt _default)
                       (list host prompt history-add-new-input)))
                    ((symbol-function 'ladybird--open)
                     (lambda (&rest args)
                       (push (cons (selected-window) args) opened))))
            (let ((ladybird-default-host "elsewhere")
                  (ladybird-home-url "mock://home"))
              (should (equal (funcall click)
                             `(,window (,ladybird--host "URL (default mock://home): " t)
                                       ,ladybird--host nil)))
              (setq ladybird--private t)
              (should (equal (funcall click)
                             `(,window
                               (,ladybird--host "Private URL (default mock://home): " nil)
                               ,ladybird--host t))))))
        (tab-line-switch-to-next-tab)
        (should (eq (window-buffer) two))
        (set-buffer two)
        (setq ladybird-test-sent nil)
        (tab-line-close-tab)
        (should-not (buffer-live-p two))
        (should (equal (ladybird-test-sent "close_view")
                       '(((type . "close_view") (view . 2)))))))))

(ert-deftest ladybird-render-test-view-added ()
  ;; The page of a control connection has no buffer until one is asked for.
  (ladybird-render-test-with-view
    (let ((buffers (buffer-list)))
      (ladybird-test-receive conn '((type . "view_added") (view . 7)
                                    (url . "about:blank") (title . "")))
      (ladybird-test-receive conn '((type . "state") (view . 7)
                                    (url . "mock://agent") (title . "Agent")))
      (should (equal (buffer-list) buffers))
      (should-not ladybird-test-sent)
      (should (assoc "Agent  mock://agent" (ladybird--page-candidates)))
      (let ((new (car (ladybird--restore-kept conn 7))))
        (should (equal (alist-get 'title (buffer-local-value 'ladybird--state new))
                       "Agent"))
        (should (eq (gethash 7 (ladybird--conn-views conn)) new))))
    ;; One that closes first is forgotten.
    (ladybird-test-receive conn '((type . "view_added") (view . 8)
                                  (url . "about:blank") (title . "")))
    (ladybird-test-receive conn '((type . "view_closed") (view . 8)
                                  (reason . "client")))
    (should-not (ladybird--conn-kept conn))
    ;; The page that such a page opens has no buffer either.  The one that a
    ;; page with a buffer opened while no window showed it has one, as it
    ;; would have were the page shown.
    (ladybird-test-receive conn '((type . "view_added") (view . 9)
                                  (url . "about:blank") (title . "")))
    (let ((buffers (buffer-list)))
      (ladybird-test-receive conn '((type . "view_added") (view . 10) (opener . 9)
                                    (url . "about:blank") (title . "")))
      (should (equal (buffer-list) buffers))
      (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(10 9))))
    ;; It keeps its opener with the states that follow, and for its buffer.
    (ladybird-test-receive conn '((type . "state") (view . 9)
                                  (url . "mock://agent") (title . "Agent")))
    (ladybird-test-receive conn '((type . "state") (view . 10)
                                  (url . "mock://child") (title . "Child")))
    (should (equal (ladybird--opener-name (cons conn 10)) "Agent  mock://agent"))
    (should-not (ladybird--opener-name (cons conn 9)))
    (let ((child (car (ladybird--restore-kept conn 10))))
      (should (eql (buffer-local-value 'ladybird--opener child) 9))
      (should (equal (ladybird--opener-name child) "Agent  mock://agent"))
      ;; So it does when its buffer is killed and the page stays open.
      (let ((ladybird-keep-view-on-kill t))
        (kill-buffer child))
      (should (equal (ladybird--opener-name (cons conn 10)) "Agent  mock://agent"))
      (ladybird-test-sent))
    (ladybird-render-test-max-views conn 8)
    (ladybird-test-receive conn '((type . "view_added") (view . 11) (opener . 1)
                                  (url . "about:blank") (title . "")))
    (let ((popup (gethash 11 (ladybird--conn-views conn))))
      (should (buffer-live-p popup))
      (should (eql (buffer-local-value 'ladybird--opener popup) 1))
      (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(10 9))))))

(ert-deftest ladybird-render-test-program-pages ()
  ;; A page that a program opened gets a buffer when it is picked, and not
  ;; with a connection.
  (ladybird-test-with-env
    (let* ((ladybird--frame-function #'ladybird--on-frame)
           (ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--change-function #'ladybird--on-conn-change)
           (ladybird-device-pixel-ratio 1.0)
           (ladybird--last-buffer nil)
           (inhibit-message nil)
           (kept (lambda (conn) (sort (mapcar #'car (ladybird--conn-kept conn)) #'<)))
           (own '((view . 1) (url . "mock://own")))
           (agents '((view . 2) (url . "mock://agents") (title . "Agents") (owner . "my-agent")))
           (nameless '((view . 3) (url . "mock://nameless") (owner . "")))
           (note "; C-u M-x ladybird-attach offers 2 pages that programs opened")
           conn)
      (save-window-excursion
        (unwind-protect
            (progn
              (should
               (equal (ladybird-render-test-messages
                        (setq conn (ladybird-connect ladybird-test-host))
                        (ladybird-test-receive
                         conn (ladybird-test-welcome (list own agents nameless))))
                      (list (concat "ladybird: 1 page found on test" note)
                            (concat "ladybird: 1 page on test" note))))
              (should (equal (mapcar (lambda (buffer) (buffer-local-value 'ladybird--view buffer))
                                     (ladybird--buffers conn))
                             '(1)))
              (should (equal (funcall kept conn) '(2 3)))
              ;; Emacs shows neither, and the server is told so.
              (should (member '((type . "set_visibility") (view . 2) (visible))
                              (ladybird-test-sent "set_visibility")))
              ;; Nor does one get a buffer when it came while the connection was down.
              (ladybird--drop conn)
              (ladybird-test-run-timer (ladybird--conn-timer conn))
              (should
               (equal (ladybird-render-test-messages
                        (ladybird-test-receive
                         conn (ladybird-test-welcome
                               (list own agents nameless
                                     '((view . 4) (url . "mock://late") (owner . "my-agent"))))))
                      '("ladybird: connected to test; C-u M-x ladybird-attach offers 3 pages \
that programs opened")))
              (should (equal (funcall kept conn) '(2 3 4)))
              ;; A connection that finds no new one says nothing of them.
              (ladybird--drop conn)
              (ladybird-test-run-timer (ladybird--conn-timer conn))
              (should-not (ladybird-render-test-messages
                            (ladybird-test-receive
                             conn (ladybird-test-welcome
                                   (list own agents nameless
                                         '((view . 4) (url . "mock://late") (owner . "my-agent")))))))
              (ladybird-test-receive conn '((type . "view_closed") (view . 4) (reason . "client")))
              ;; They are offered with the program, also once a state has come.
              (ladybird-test-receive conn '((type . "state") (view . 2) (url . "mock://agents")
                                            (title . "Later")))
              (ladybird-test-receive conn '((type . "view_added") (view . 5) (opener . 2)
                                            (url . "mock://child") (owner . "my-agent")))
              (should (equal (mapcar (lambda (candidate) (ladybird--opened-by (cdr candidate)))
                                     (ladybird--page-candidates))
                             '(nil "  opened by my-agent from Later  mock://agents"
                                   "  opened by a program" "  opened by my-agent")))
              (let ((notes nil))
                (cl-letf (((symbol-function 'completing-read)
                           (lambda (_prompt table &rest _)
                             (let ((annotate (alist-get 'annotation-function
                                                        (cdr (funcall table "" nil 'metadata)))))
                               (setq notes (mapcar annotate (all-completions "" table))))
                             "Later  mock://agents")))
                  (ladybird-attach ladybird-test-host))
                (should (equal notes '("  opened by my-agent" "  opened by a program"
                                       "  opened by my-agent from Later  mock://agents" nil))))
              ;; The one picked has its program in the header line, and keeps it with its page.
              (let ((page (gethash 2 (ladybird--conn-views conn))))
                (should (eq (window-buffer) page))
                (with-current-buffer page
                  (should (equal (substring-no-properties (ladybird--header-line))
                                 " mock://agents — Later [my-agent]")))
                (ladybird-test-receive conn '((type . "state") (view . 2) (url . "mock://agents")
                                              (title . "Later still")))
                (should (equal (ladybird--opened-by page) "  opened by my-agent"))
                ;; The page that it opens in a window is the program's too.
                (ladybird-test-receive conn '((type . "view_created") (view . 6) (opener . 2)
                                              (url . "mock://popup") (owner . "my-agent")))
                (should (equal (ladybird--opened-by (gethash 6 (ladybird--conn-views conn)))
                               "  opened by my-agent from *ladybird: Later still*"))
                (let ((ladybird-keep-view-on-kill t))
                  (kill-buffer page))
                (should (equal (ladybird--opened-by (cons conn 2)) "  opened by my-agent")))
              ;; `ladybird-connect' gives the others a buffer.
              (let ((ladybird-keep-view-on-kill t))
                (ladybird-test-receive conn '((type . "view_created") (view . 7) (opener . 1)
                                              (url . "mock://mine")))
                (kill-buffer (gethash 7 (ladybird--conn-views conn))))
              (should (equal (funcall kept conn) '(2 3 5 7)))
              (ladybird-connect ladybird-test-host)
              (should (gethash 7 (ladybird--conn-views conn)))
              (should (equal (funcall kept conn) '(2 3 5)))
              ;; All of them are those of programs too.
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_prompt table &rest _) (car (last (all-completions "" table))))))
                (ladybird-attach ladybird-test-host))
              (should-not (ladybird--conn-kept conn)))
          (mapc #'kill-buffer (ladybird--buffers)))))))

(ert-deftest ladybird-render-test-program-page-of-ended-server ()
  ;; The page that another server process opens for the buffer is the user's.
  (ladybird-render-test-with-view
    (setq ladybird--owner "my-agent")
    (ladybird--apply-state '((view . 1) (url . "mock://one") (owner . "my-agent")))
    (setf (ladybird--conn-server-changed conn) t)
    (ladybird--on-welcome conn (ladybird-test-welcome))
    (let ((request (alist-get 'request (car (ladybird-test-sent "create_view")))))
      (ladybird-test-receive conn `((type . "view_created") (request . ,request) (view . 9)
                                    (url . "about:blank"))))
    (should (eql ladybird--view 9))
    (should-not (string-search "my-agent" (ladybird--header-line)))
    (should-not (ladybird--opened-by buffer))
    (let ((ladybird-keep-view-on-kill t)
          (kept conn))
      (ladybird--make-view-buffer conn 10 "mock://10")
      (kill-buffer buffer)
      (should (equal (mapcar #'car (ladybird--conn-kept kept)) '(9)))
      (should-not (ladybird--opened-by (cons kept 9))))))

(ert-deftest ladybird-render-test-program-pages-only ()
  ;; A server that has pages of programs alone is not one without a page.
  (ladybird-test-with-env
    (let* ((ladybird--frame-function #'ladybird--on-frame)
           (ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--change-function #'ladybird--on-conn-change)
           (inhibit-message nil)
           conn)
      (should
       (equal (seq-uniq
               (ladybird-render-test-messages
                 (setq conn (ladybird-connect ladybird-test-host))
                 (ladybird-test-receive
                  conn (ladybird-test-welcome '(((view . 2) (url . "mock://2") (owner . "x")))))))
              '("ladybird: connected to test; C-u M-x ladybird-attach offers 1 page that programs \
opened")))
      (should-not (ladybird--buffers conn)))))

;;; Pages of programs that are observed

(defmacro ladybird-render-test-with-program-page (&rest body)
  "Run BODY in the buffer of view 2, which \"my-agent\" opened, as attached.
A window of 800 x 400 device pixels shows it."
  (declare (indent 0) (debug t))
  `(ladybird-render-test-with-view
     (let ((ladybird-render-test-size '(800 400 1.0))
           (ladybird--unscaled-canvas nil))
       (cl-letf (((symbol-function 'ladybird--desired-size)
                  (lambda (&rest _) ladybird-render-test-size))
                 ((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
         (setf (ladybird--conn-kept conn)
               (list (cons 2 '((view . 2) (url . "mock://two") (owner . "my-agent")))))
         (save-window-excursion
           (let ((page (car (ladybird--restore-kept conn 2))))
             (set-window-buffer (selected-window) page)
             (with-current-buffer page
               (ladybird-render-test-update)
               ,@body)))))))

(ert-deftest ladybird-render-test-observe ()
  (ladybird-render-test-with-program-page
    ;; The server hears that the page is shown, and nothing of its size
    ;; and the focus.
    (should (equal (seq-filter (lambda (m) (eql (alist-get 'view m) 2))
                               (ladybird-test-sent))
                   '(((type . "set_visibility") (view . 2) (visible . t) (observe . t)))))
    (should (string-search ":Observing" (ladybird--mode-line-process)))
    (ladybird-test-receive conn (ladybird-test-frame 1 2 40 30 nil 0 t 1.0))
    (setq ladybird-test-sent nil)
    ;; No input reaches it.
    (let ((posn (ladybird-render-test-posn 3 4)))
      (ladybird-mouse-move (list 'mouse-movement posn))
      (should-error (ladybird-mouse-down (list 'down-mouse-1 posn)) :type 'user-error)
      (should-not ladybird--buttons)
      (should-error (ladybird-wheel (list 'wheel-down posn)) :type 'user-error))
    (dolist (key '("a" "RET" "C-a" "C-y" "C-w" "C-x h" "C-c C-n" "C-c C-l" "C-c C-r"
                   "C-c C-b" "C-c C-o" "C-c '" "C-x C-+" "C-s" "M-g l"))
      (kill-new "text")
      (ert-info (key)
        (let ((last-command-event (aref (kbd key) (1- (length (kbd key))))))
          (should (equal (should-error (call-interactively (key-binding (kbd key)))
                                       :type 'user-error)
                         '(user-error "You only observe this page; C-c C-v lets you use it"))))))
    (should-not (ladybird-test-sent))
    ;; What the program's mouse and keys do in the page changes nothing here.
    (ladybird-command-mode 1)
    (should-error (ladybird-page-mode) :type 'user-error)
    (ladybird-test-receive conn '((type . "ime") (view . 2) (enabled . t)))
    (should ladybird-command-mode)
    (should-not (ladybird-render-test-messages
                  (ladybird-test-receive conn '((type . "link_hover") (view . 2)
                                                (url . "mock://link")))
                  (ladybird-test-receive conn '((type . "tooltip") (view . 2)
                                                (text . "Tip")))))
    (should-not ladybird--hover-url)))

(ert-deftest ladybird-render-test-observe-fit ()
  (ladybird-render-test-with-program-page
    (let ((scale (lambda () (plist-get (cdr ladybird--canvas) :scale))))
      ;; A page that fits has its size, a larger one is scaled down.
      (ladybird-test-receive conn (ladybird-test-frame 1 2 400 300 nil 0 t 1.0))
      (should-not (funcall scale))
      (ladybird-test-receive conn (ladybird-test-frame 2 2 1600 1200 nil 0 t 1.0))
      (should (= (funcall scale) (/ 1 3.0)))
      (should (equal (ladybird--mouse-posn-xy (ladybird-render-test-posn 10 20))
                     '(30 . 60)))
      ;; It follows the window, without a word to the server.
      (setq ladybird-test-sent nil
            ladybird-render-test-size '(800 800 1.0))
      (ladybird-render-test-update)
      (should (= (funcall scale) 0.5))
      (should (= (ladybird-module-canvas-pixel ladybird--canvas 5 4)
                 (ladybird-test-pixel 5 4 0 1600 1200)))
      (let ((canvas ladybird--canvas))
        (ladybird-render-test-update)
        (should (eq ladybird--canvas canvas)))
      ;; On a screen of a higher density it is as large.
      (setq ladybird-render-test-size '(1600 1600 2.0))
      (ladybird-render-test-update)
      (should (= (funcall scale) 0.5))
      (should-not (seq-find (lambda (m) (eql (alist-get 'view m) 2))
                            (ladybird-test-sent "set_viewport"))))))

(ert-deftest ladybird-render-test-observe-unscaled ()
  ;; Where Emacs draws a canvas unscaled, the mouse is where it shows.
  (ladybird-render-test-with-program-page
    (let ((ladybird--unscaled-canvas t)
          (ladybird-device-pixel-ratio 1.0))
      (ladybird-test-receive conn (ladybird-test-frame 1 2 1600 1200 nil 0 t 1.0))
      (should-not (plist-get (cdr ladybird--canvas) :scale))
      (should (equal (ladybird--mouse-posn-xy (ladybird-render-test-posn 10 20))
                     '(10 . 20)))
      ;; A patched Emacs is told to scale with a ratio of nil.
      (let ((ladybird-device-pixel-ratio nil))
        (ladybird--fit-canvas)
        (should (= (plist-get (cdr ladybird--canvas) :scale) (/ 1 3.0)))))))

(ert-deftest ladybird-render-test-observe-ratio ()
  ;; The same size at another ratio is another page.
  (ladybird-render-test-with-program-page
    (ladybird-test-receive conn (ladybird-test-frame 1 2 800 400 nil 0 t 2.0))
    (should (= (plist-get (cdr ladybird--canvas) :scale) 0.5))
    (ladybird-test-receive conn (ladybird-test-frame 2 2 800 400 nil 0 t 1.0))
    (should-not (plist-get (cdr ladybird--canvas) :scale))
    (should (= ladybird--dpr 1.0))))

(ert-deftest ladybird-render-test-observe-scroll ()
  ;; A page lower than its window scrolls by its own height.
  (ladybird-render-test-with-program-page
    (ladybird-toggle-observe)
    (let* ((window (window-body-height nil t))
           (height (/ window 2)))
      (ladybird-test-receive conn (ladybird-test-frame 1 2 40 height nil 0 t 1.0))
      (should (= (ladybird--scroll-page nil) (max 1 (- height (frame-char-height)))))
      (ladybird-test-receive conn (ladybird-test-frame 2 2 40 (* 2 window) nil 0 t 1.0))
      (setq ladybird--dpr 1.0)
      (should (= (ladybird--scroll-page nil) (- window (frame-char-height)))))))

(ert-deftest ladybird-render-test-observe-lisp ()
  ;; What acts on the page for the user is refused, also from elsewhere.
  (ladybird-render-test-with-program-page
    (setf (alist-get 'features (ladybird--conn-server-info conn)) ["elements" "eval"])
    (setq ladybird--last-buffer page
          ladybird-test-sent nil)
    (with-temp-buffer
      (dolist (call '((ladybird-load-html "<p>text")
                      (ladybird-click "#button" ignore)
                      (ladybird-fill "#field" "text" ignore)))
        (ert-info ((format "%S" call))
          (should-error (apply call) :type 'user-error))))
    (should-error (ladybird--scroll-to-heading "Text" 1 0 "Text") :type 'user-error)
    (should-not (ladybird-test-sent))
    (ladybird-wait-for "#button" #'ignore)
    (should (ladybird-test-sent "wait_for"))
    ;; The menu that the program opens is not the user's.
    (cl-letf (((symbol-function 'ladybird--later)
               (lambda (&rest _) (ert-fail "A menu"))))
      (ladybird-test-receive conn '((type . "context_menu") (view . 2) (x . 1) (y . 2)
                                    (kind . "page"))))))

(ert-deftest ladybird-render-test-observe-one-page ()
  ;; A server that holds only the page of a program has no room.
  (ladybird-render-test-with-program-page
    (kill-buffer buffer)
    (ladybird-render-test-one-page-server conn)
    (setq ladybird-test-sent nil)
    (should-error (ladybird--open "mock://link" ladybird-test-host) :type 'user-error)
    (should-not (ladybird-test-sent "load"))))

(ert-deftest ladybird-render-test-observe-toggle ()
  (ladybird-render-test-with-program-page
    (ladybird-test-receive conn (ladybird-test-frame 1 2 1600 1200 nil 0 t 1.0))
    (ladybird-command-mode 1)
    (setq ladybird-test-sent nil)
    ;; Used, the page gets input and the focus, and keeps its size.
    (execute-kbd-macro "t")
    (should (equal (ladybird-test-sent)
                   '(((type . "set_visibility") (view . 2) (visible . t))
                     ((type . "set_focus") (view . 2) (focused . t)))))
    (should-not (string-search ":Observing" (ladybird--mode-line-process)))
    (ladybird-test-receive conn '((type . "ime") (view . 2) (enabled . t)))
    (should-not ladybird-command-mode)
    (setq ladybird-test-sent nil)
    (ladybird-mouse-move (list 'mouse-movement (ladybird-render-test-posn 10 20)))
    (should (equal (mapcar (lambda (m) (list (alist-get 'x m) (alist-get 'y m)))
                           (ladybird-test-sent "mouse"))
                   '((30 60))))
    ;; Observed again, it is left as the program had it.
    (setq ladybird-test-sent nil)
    (ladybird-toggle-observe)
    (should ladybird-command-mode)
    (should (equal (ladybird-test-sent)
                   '(((type . "mouse") (view . 2) (kind . "leave"))
                     ((type . "set_visibility") (view . 2) (visible . t) (observe . t)))))
    ;; Adopted, it gets the size of its window, and gives it back.
    (setq ladybird-test-sent nil)
    (ladybird-toggle-observe t)
    (should (equal (ladybird-test-sent "set_viewport")
                   '(((type . "set_viewport") (view . 2) (width . 800) (height . 400)
                      (dpr . 1.0)))))
    (ladybird-test-receive conn (ladybird-test-frame 2 2 800 400 nil 0 t 1.0))
    (should-not (plist-get (cdr ladybird--canvas) :scale))
    (setq ladybird-test-sent nil)
    (ladybird-toggle-observe)
    (should (equal (ladybird-test-sent "set_viewport")
                   '(((type . "set_viewport") (view . 2) (width . 1600) (height . 1200)
                      (dpr . 1.0)))))
    (ladybird-test-receive conn (ladybird-test-frame 3 2 1600 1200 nil 0 t 1.0))
    (should (= (plist-get (cdr ladybird--canvas) :scale) (/ 1 3.0)))
    ;; A search of the user ends, and a mouse that never came does not leave.
    (ladybird-mouse-move (list 'mouse-movement (ladybird-render-test-posn 10 20)))
    (ladybird-toggle-observe)
    (ladybird--send-find "text")
    (setq ladybird-test-sent nil)
    (ladybird-toggle-observe)
    (should (equal (alist-get 'query (car (ladybird-test-sent "find"))) ""))
    (should-not (ladybird-test-sent "mouse")))
  ;; A page of one's own is not observed.
  (ladybird-render-test-with-view
    (should-error (ladybird-toggle-observe) :type 'user-error)))

(ert-deftest ladybird-render-test-observe-kill ()
  ;; The page stays when its buffer goes, unless it was adopted or is closed.
  (dolist (case '((ignore . nil)
                  (ladybird-toggle-observe . nil)
                  ((lambda () (ladybird-toggle-observe t)) . t)))
    (ladybird-render-test-with-program-page
      (funcall (car case))
      (kill-buffer page)
      (should (eq (and (ladybird-test-sent "close_view") t) (cdr case)))
      (should (eq (and (assq 2 (ladybird--conn-kept conn)) t) (not (cdr case))))))
  (ladybird-render-test-with-program-page
    (ladybird-close)
    (should (ladybird-test-sent "close_view")))
  ;; It has the focus and the size that the program gave it.
  (ladybird-render-test-with-program-page
    (ladybird-test-receive conn (ladybird-test-frame 1 2 1600 1200 nil 0 t 1.0))
    (ladybird-toggle-observe t)
    (setq ladybird-test-sent nil)
    (ladybird-detach t)
    (should (equal (seq-filter (lambda (m) (eql (alist-get 'view m) 2))
                               (ladybird-test-sent))
                   '(((type . "set_viewport") (view . 2) (width . 1600) (height . 1200)
                      (dpr . 1.0))
                     ((type . "set_visibility") (view . 2) (visible)))))))

(ert-deftest ladybird-render-test-observe-reconnect ()
  (ladybird-render-test-with-program-page
    (ladybird--drop conn)
    (ladybird-test-run-timer (ladybird--conn-timer conn))
    (setq ladybird-test-sent nil)
    (ladybird-test-receive
     conn (ladybird-test-welcome '(((view . 1) (url . "mock://one"))
                                   ((view . 2) (url . "mock://two") (owner . "my-agent")))))
    (ladybird-render-test-update)
    (should (ladybird--observing-p))
    (should (equal (seq-filter (lambda (m) (eql (alist-get 'view m) 2))
                               (ladybird-test-sent))
                   '(((type . "set_visibility") (view . 2) (visible . t) (observe . t)))))))

(ert-deftest ladybird-render-test-observe-reconnect-gone ()
  ;; The page of a program that is gone is not opened again for the user.
  (dolist (adopted '(nil t))
    (ladybird-render-test-with-program-page
      (when adopted
        (ladybird-toggle-observe t))
      (ladybird--drop conn)
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (let* ((reasons nil)
             (ladybird-view-closed-functions
              (list (lambda (reason) (push (cons (buffer-name) reason) reasons))))
             (name (buffer-name)))
        (ladybird-test-receive
         conn (ladybird-test-welcome '(((view . 1) (url . "mock://one")))))
        (should (eq (buffer-live-p page) adopted))
        (should (equal reasons (unless adopted `((,name . "closed")))))
        (should (equal (mapcar (lambda (m) (alist-get 'url m))
                               (ladybird-test-sent "create_view"))
                       (and adopted '("mock://two"))))
        (should (ladybird--ready-p conn))
        (should (buffer-live-p buffer))))))

(ert-deftest ladybird-render-test-observe-window ()
  ;; A window that the page opens is shown as the page is.
  (dolist (use '(nil t))
    (ladybird-render-test-with-program-page
      (when use
        (ladybird-toggle-observe))
      (ladybird-test-receive conn '((type . "view_added") (view . 3) (opener . 2)
                                    (url . "mock://popup") (owner . "my-agent")))
      (with-current-buffer (gethash 3 (ladybird--conn-views conn))
        (should (eq ladybird--program-page (if use 'use 'observe)))))))

(ert-deftest ladybird-render-test-observe-browse-url ()
  ;; A link from elsewhere in Emacs does not go to the page of a program.
  (ladybird-render-test-with-program-page
    (setq ladybird--last-buffer page)
    (let ((opened nil))
      (cl-letf (((symbol-function 'ladybird--host) #'ignore)
                ((symbol-function 'ladybird--open)
                 (lambda (url &rest _) (setq opened url))))
        (ladybird-browse-url "mock://link"))
      (should (equal opened "mock://link"))
      (should-not (ladybird-test-sent "load")))))

(ert-deftest ladybird-render-test-program-name ()
  (should-not (ladybird--program-name nil))
  (should (equal (ladybird--program-name "") "a program"))
  (should (equal (ladybird--program-name " \n\u202e ") "a program"))
  (should (equal (ladybird--program-name "two\nlines") "two lines"))
  (should (equal (ladybird--program-name (make-string 31 ?x))
                 (concat (make-string 29 ?x) (truncate-string-ellipsis))))
  ;; In the header line it leaves the URL its scheme and host, and the tags
  ;; their place.
  (ladybird-render-test-with-view
    (setq ladybird--owner "100% agent")
    (ladybird-test-receive conn (ladybird-render-test-state '(loading . t)))
    (should (equal (substring-no-properties (ladybird--header-line))
                   " mock://one — One [100%% agent] [loading]"))
    (ladybird-test-receive
     conn (ladybird-render-test-state
           `(url . ,(concat "https://" (make-string (- (window-width) 25) ?h) ".example/path"))))
    (should-not (string-search "agent" (ladybird--header-line)))
    (should (string-search "h.example" (ladybird--header-line)))))

(ert-deftest ladybird-render-test-page-source ()
  (ladybird-render-test-with-view
    (let ((answers nil)
          (answer (lambda (&rest fields)
                    (ladybird-test-receive
                     conn `((view . 1)
                            (request . ,(alist-get 'request (car ladybird-test-sent)))
                            ,@fields)))))
      (should-error (ladybird-page-source #'ignore) :type 'user-error)
      (should-not ladybird-test-sent)
      (setf (alist-get 'features (ladybird--conn-server-info conn)) ["source"])
      (ladybird-page-source (lambda (text error) (push (list text error) answers)) 2)
      (should (equal (alist-get 'timeout (car (ladybird-test-sent "request_source")))
                     2000))
      (funcall answer '(type . "source") '(text . "<p>"))
      (ladybird-page-source (lambda (text error) (push (list text error) answers)))
      (should-not (assq 'timeout (car ladybird-test-sent)))
      (funcall answer '(type . "error") '(message . "the page crashed"))
      (should (equal answers '((nil "the page crashed") ("<p>" nil))))
      ;; The command waits, and shows it.
      (let ((text "<p>One\r\nTwo\rThree\n"))
        (cl-letf (((symbol-function 'accept-process-output)
                   (lambda (&rest _)
                     (funcall answer '(type . "source") `(text . ,text))
                     t)))
          (unwind-protect
              (save-window-excursion
                (ladybird-view-source)
                (should (equal (buffer-name (window-buffer)) "*ladybird-source*"))
                (with-current-buffer "*ladybird-source*"
                  (should (equal (buffer-string) "<p>One\nTwo\nThree\n"))
                  (should (derived-mode-p 'mhtml-mode))
                  (should buffer-read-only))
                (set-buffer buffer)
                (setq text "<b>")
                (ladybird-view-source)
                (with-current-buffer "*ladybird-source*"
                  (should (equal (buffer-string) "<b>")))
                (set-buffer buffer)
                (setq text "")
                (should-error (ladybird-view-source) :type 'user-error))
            (when (get-buffer "*ladybird-source*")
              (kill-buffer "*ladybird-source*"))))))))

(defvar org-capture-templates)
(defvar org-adapt-indentation)
(defvar org-id-track-globally)
(defvar org-attach-id-dir)

(ert-deftest ladybird-render-test-org-capture ()
  (require 'ladybird-org)
  (require 'org-capture)
  (let* ((file (make-temp-file "ladybird-test-" nil ".org"))
         (org-capture-templates
          `(("p" "Page" entry (file ,file) "* %a\n%i\n" :immediate-finish t)))
         (answer nil))
    (unwind-protect
        (ladybird-render-test-with-view
          (ladybird-test-receive conn (ladybird-render-test-state
                                       '(url . "https://mock.invalid/")
                                       '(title . "Mock")))
          (should (eq (command-remapping 'org-capture) 'ladybird-org-capture))
          (cl-letf (((symbol-function 'accept-process-output)
                     (lambda (&rest _)
                       (when-let* ((sent (car (ladybird-test-sent "request_selection"))))
                         (setq ladybird-test-sent nil)
                         (ladybird-test-receive
                          conn `((view . 1) (request . ,(alist-get 'request sent))
                                 ,@answer))
                         t))))
            (cl-flet ((captured ()
                        (with-current-buffer buffer
                          (ladybird-org-capture nil "p"))
                        (with-current-buffer (find-file-noselect file)
                          (prog1 (buffer-substring-no-properties
                                  (point-min) (point-max))
                            (erase-buffer)))))
              (setq answer '((type . "selection") (text . "two\nlines")))
              (should (equal (captured)
                             "* [[https://mock.invalid/][Mock]]\ntwo\nlines\n"))
              ;; Without a selection there is no text.
              (setq answer '((type . "selection") (text . "")))
              (should (equal (captured) "* [[https://mock.invalid/][Mock]]\n"))
              (setq answer '((type . "error") (message . "the page crashed")))
              (should (member "ladybird: no selection: the page crashed"
                              (ladybird-render-test-messages
                                (should (equal (captured)
                                               "* [[https://mock.invalid/][Mock]]\n"))))))))
      (when-let* ((visiting (find-buffer-visiting file)))
        (with-current-buffer visiting (set-buffer-modified-p nil))
        (kill-buffer visiting))
      (delete-file file))))

(ert-deftest ladybird-render-test-org-screenshot ()
  (require 'ladybird-org)
  (require 'org-attach)
  (let* ((directory (file-name-as-directory (make-temp-file "ladybird-test-" t)))
         (shot (expand-file-name "shot.png" directory))
         (org-attach-id-dir (expand-file-name "data" directory))
         (org-id-track-globally nil)
         (org-adapt-indentation nil))
    (unwind-protect
        (ladybird-render-test-with-view
          (setq ladybird--last-buffer buffer)
          (with-temp-file shot (insert "a picture"))
          (cl-letf (((symbol-function 'ladybird--local-server-p) #'always)
                    ((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args) (apply function args))))
            (with-temp-buffer
              (setq buffer-file-name (expand-file-name "a.org" directory)
                    default-directory directory)
              (insert "* Entry\nSee here.\n")
              (org-mode)
              (goto-char (point-min))
              (search-forward "See ")
              (ladybird-org-insert-screenshot "element" "#go")
              (let ((sent (car (ladybird-test-sent "screenshot"))))
                (should (equal (alist-get 'selector sent) "#go"))
                (should-not (assq 'path sent))
                ;; The picture goes where point was.
                (goto-char (point-max))
                (ladybird-test-receive
                 conn `((type . "screenshot_saved") (view . 1) (path . ,shot)
                        (request . ,(alist-get 'request sent)))))
              (goto-char (point-min))
              (should (re-search-forward
                       "^See \\[\\[attachment:\\(ladybird-[0-9-]+\\.png\\)\\]\\]here\\.$" nil t))
              (let ((file (expand-file-name (match-string 1) (org-attach-dir))))
                (should (equal (with-temp-buffer
                                 (insert-file-contents file)
                                 (buffer-string))
                               "a picture")))
              (should-not (file-exists-p shot))
              ;; Of a private page the call is not kept.
              (with-current-buffer buffer (setq ladybird--private t))
              (let ((command-history nil))
                (cl-letf (((symbol-function 'ladybird--read-screenshot-kind)
                           (lambda () '("element" "#go"))))
                  (call-interactively #'ladybird-org-insert-screenshot t))
                (run-hooks 'post-command-hook)
                (should (= (length (ladybird-test-sent "screenshot")) 2))
                (should (equal command-history
                               '((ladybird--call-again 'ladybird-org-insert-screenshot 'nil)))))
              (set-buffer-modified-p nil))))
      (delete-directory directory t))))

(ert-deftest ladybird-render-test-screenshot-shown ()
  (ladybird-render-test-with-view
    (let ((file (make-temp-file "ladybird-test-" nil ".png")) (local t))
      (unwind-protect
          (cl-letf (((symbol-function 'ladybird--local-server-p) (lambda (_) local))
                    ((symbol-function 'read-string) (lambda (&rest _) ""))
                    ((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?f "full")))
                    ((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args) (apply function args))))
            (cl-flet ((shoot ()
                        (call-interactively #'ladybird-screenshot)
                        (ladybird-test-receive
                         conn `((type . "screenshot_saved") (view . 1) (path . ,file)
                                (request . ,(alist-get 'request
                                                       (car ladybird-test-sent)))))))
              (save-window-excursion
                (shoot)
                (should (equal (buffer-file-name (window-buffer)) file)))
              (kill-buffer (find-buffer-visiting file))
              ;; The files of a server that is not reached by ssh are out of reach.
              (setq local nil)
              (should (equal (ladybird-render-test-messages (shoot))
                             (list (format "ladybird: screenshot saved on test as %s"
                                           file))))
              (should-not (find-buffer-visiting file))))
        (delete-file file)))))

(ert-deftest ladybird-render-test-toggle-console ()
  (ladybird-render-test-with-view
    (let ((ladybird-console-buffer " *ladybird-test-console*"))
      (unwind-protect
          (save-window-excursion
            (ladybird-toggle-console)
            (should (get-buffer-window ladybird-console-buffer))
            (ladybird-toggle-console)
            (should (equal (ladybird-test-sent)
                           '(((type . "set_console") (view . 1) (enabled . t))
                             ((type . "set_console") (view . 1) (enabled))))))
        (when (get-buffer ladybird-console-buffer)
          (kill-buffer ladybird-console-buffer))))))

(ert-deftest ladybird-render-test-host ()
  ;; A host picked by its label needs no look at the default socket.
  (ladybird-test-with-env
    (let ((ladybird-program "ladybird-no-such-program")
          (ladybird-hosts '(("one" . "ssh:one")))
          (ladybird-default-host nil)
          (probed nil))
      (cl-letf (((symbol-function 'ladybird--socket-live-p)
                 (lambda (_path) (setq probed t) nil)))
        (should (equal (ladybird--host "one") '("one" (:kind ssh :host "one"))))
        (should-error (ladybird--host "two") :type 'user-error)
        (let ((ladybird-default-host "one"))
          (should (equal (ladybird--host nil) '("one" (:kind ssh :host "one")))))
        (should-not probed)
        ;; Without a local server no other host takes its place.
        (should (string-match-p
                 "ladybird-default-host"
                 (cadr (should-error (ladybird--host nil) :type 'user-error))))
        (should probed)
        (let ((ladybird-default-host 'ask))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "one")))
            (should (equal (ladybird--host nil)
                           '("one" (:kind ssh :host "one"))))))
        (let ((ladybird-hosts nil))
          (should (string-match-p
                   (regexp-quote (ladybird-default-socket))
                   (cadr (should-error (ladybird--host nil) :type 'user-error)))))))))

;;; Starting a server

(defmacro ladybird-render-test-autostart (&rest body)
  "Run BODY where the local server is `ladybird-program' over stdio.
`ladybird-start-server' is a stand-in that returns the default socket;
`started' counts its calls, `asked' the questions `y-or-n-p' was asked
and `answer' is its answer."
  (declare (indent 0) (debug t))
  `(ladybird-test-with-env
     (let ((ladybird-program "sh")
           (ladybird-hosts nil)
           (ladybird-default-host nil)
           (ladybird-autostart-server 'ask)
           (noninteractive nil)
           (started 0)
           (asked nil)
           (answer nil))
       (cl-letf (((symbol-function 'ladybird-start-server)
                  (lambda () (cl-incf started) (ladybird-default-socket)))
                 ((symbol-function 'y-or-n-p)
                  (lambda (prompt) (push prompt asked) answer)))
         ,@body))))

(ert-deftest ladybird-render-test-autostart ()
  (ladybird-render-test-autostart
    (let ((stdio '(nil (:kind local)))
          (socket (list nil (list :kind 'unix :path (ladybird-default-socket))))
          (note (format "ladybird: no server on %s; pages end with Emacs"
                        (ladybird-default-socket))))
      ;; t starts a server without asking.
      (let ((ladybird-autostart-server t))
        (should (equal (ladybird--host nil) socket))
        (should (= started 1))
        (should-not asked))
      ;; ask starts one when the answer is yes.
      (setq answer t)
      (should (equal (ladybird--host nil) socket))
      (should (= started 2))
      (should (equal asked '("No Ladybird server is running.  Start one? ")))
      ;; No is the server over stdio, and so is nil, which does not ask.
      (setq answer nil asked nil)
      (should (equal (ladybird-render-test-messages
                       (should (equal (ladybird--host nil) stdio)))
                     (list note)))
      (should (= (length asked) 1))
      (let ((ladybird-autostart-server nil))
        (setq asked nil)
        (should (equal (ladybird-render-test-messages
                         (should (equal (ladybird--host nil) stdio)))
                       (list note)))
        (should-not asked))
      ;; Batch Emacs takes ask for nil.
      (setq answer t)
      (let ((noninteractive t))
        (should (equal (ladybird-render-test-messages
                         (should (equal (ladybird--host nil) stdio)))
                       (list note)))
        (should-not asked))
      (setq answer nil)
      (should (= started 2))
      ;; The local entry picked from several hosts.
      (let ((ladybird-hosts '(("one" . "ssh:one")))
            (ladybird-autostart-server t))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _) "local")))
          (should (equal (ladybird--read-host) socket))
          (let ((ladybird-default-host 'ask))
            (should (equal (ladybird--host nil) socket))))
        (should (= started 4))
        ;; The implicit local host comes first with hosts too.
        (should (equal (ladybird--host nil) socket))
        (should (= started 5))))))

(ert-deftest ladybird-render-test-autostart-not ()
  ;; Neither the question nor the stdio server where the local server
  ;; is not the one over stdio.
  (ladybird-render-test-autostart
    (setq answer t)
    ;; A configured host is used as it is, and failing to reach it is an
    ;; error.
    (let ((ladybird-hosts '(("one" . "ssh:one") ("two" . "local"))))
      (should (equal (ladybird--host "one") '("one" (:kind ssh :host "one"))))
      (should (equal (ladybird--host "two") '("two" (:kind local))))
      (let ((ladybird-default-host "one"))
        (should (equal (ladybird--host nil) '("one" (:kind ssh :host "one")))))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "one")))
        (should (equal (ladybird--read-host) '("one" (:kind ssh :host "one")))))
      (let ((ladybird-test-open-error t))
        (should-error (ladybird-connect "one"))
        (should (equal ladybird-test-opened '((:kind ssh :host "one"))))))
    ;; No program: no question, and no server.
    (let ((ladybird-program "ladybird-no-such-program"))
      (should-error (ladybird--host nil) :type 'user-error)
      (let ((ladybird-hosts '(("one" . "ssh:one"))))
        (should-error (ladybird--host nil) :type 'user-error)))
    ;; A server on the default socket.
    (ladybird-test-with-runtime
      (let ((listener (funcall listen)))
        (should (equal (ladybird--host nil) (list nil socket)))
        (delete-process listener)))
    ;; An open connection of a host whose endpoint is "local".
    (let ((ladybird-hosts '(("here" . "local"))))
      (let ((here (ladybird-test-connect (assoc "here" (ladybird--hosts t)))))
        (should (equal (ladybird-render-test-messages
                         (dotimes (_ 2)
                           (let ((host (ladybird--host nil)))
                             (should (equal host '(nil (:kind local))))
                             (should (eq (ladybird--find-conn host) here)))))
                       nil))
        (ladybird--disconnect here)))
    ;; An open connection to the local server over stdio.
    (let ((ladybird-autostart-server nil))
      (ladybird-render-test-messages
        (ladybird-test-connect (ladybird--host nil))))
    (should (equal (ladybird-render-test-messages
                     (should (equal (ladybird--host nil) '(nil (:kind local)))))
                   nil))
    (should-not asked)
    (should (= started 0))))

(ert-deftest ladybird-render-test-offer-server ()
  ;; Without a program the commands that open pages offer to install the
  ;; server and then go on as with one.
  (ladybird-render-test-autostart
    (let ((ladybird-program nil)
          (platform "linux-x86_64")
          (installed nil)
          (socket (list nil (list :kind 'unix :path (ladybird-default-socket)))))
      (cl-letf (((symbol-function 'ladybird--server-platform) (lambda () platform))
                ((symbol-function 'ladybird--local-program)
                 (lambda () (and installed "/zweipunkt")))
                ((symbol-function 'ladybird--install-server)
                 (lambda (version) (push version installed)))
                ((symbol-function 'completing-read) (lambda (&rest _) "local")))
        (let ((refused (lambda (&optional function)
                         (cadr (should-error (funcall (or function #'ladybird--host) nil)
                                             :type 'user-error)))))
          (should (string-match-p "zweipunkt is not installed; M-x ladybird-install"
                                  (funcall refused)))
          (should (= (length asked) 1))
          (should (string-prefix-p "No Ladybird server is installed." (car asked)))
          ;; Nothing is asked where the answer could not help, nor by
          ;; `ladybird-attach', which needs a server with pages.
          (setq asked nil answer t)
          (let ((noninteractive t))
            (funcall refused))
          (let ((ladybird-autostart-server nil))
            (funcall refused))
          (funcall refused #'ladybird-attach)
          (let ((ladybird-program "ladybird-no-such-program"))
            (should-not (string-search "ladybird-install" (funcall refused))))
          (setq platform nil)
          (should-not (string-search "ladybird-install" (funcall refused)))
          (setq platform "linux-x86_64")
          (cl-letf (((symbol-function 'ladybird--module-available-p) #'ignore)
                    ((symbol-function 'ladybird-load-module) #'ignore))
            (should (string-search "module" (funcall refused))))
          (should-not asked)
          (should-not installed))
        ;; A yes installs, and the next question is about the start.
        (should (equal (ladybird--host nil) socket))
        (should (equal installed (list ladybird--wanted-server-version)))
        (should (= (length asked) 2))
        (should (= started 1))
        ;; So does reading the host, and a server is then started as
        ;; `ladybird-autostart-server' says.
        (setq asked nil installed nil)
        (let ((ladybird-autostart-server t))
          (should (equal (ladybird--read-host) socket)))
        (should (= (length asked) 1))
        (should (= started 2))))))

(ert-deftest ladybird-render-test-old-server ()
  ;; A server older than the package is made for is reported once; the
  ;; local one is offered to be updated.
  (ladybird-test-with-env
    (let* ((ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--old-servers-reported nil)
           (ladybird--wanted-server-version "0.2.0")
           (ladybird-program nil)
           (noninteractive nil)
           (asked nil)
           (installs 0)
           (local '(nil (:kind local)))
           (connect
            (lambda (host server)
              (setq asked nil)
              (let ((messages
                     (ladybird-render-test-messages
                       (ladybird-render-test-prompting
                         (let ((conn (ladybird--connect host #'ignore)))
                           (ladybird-test-receive
                            conn (cons (cons 'server server)
                                       (ladybird-test-welcome)))
                           (should (ladybird--ready-p conn))
                           (ladybird--disconnect conn))))))
                (append asked messages)))))
      (cl-letf (((symbol-function 'ladybird--server-platform)
                 (lambda () "linux-x86_64"))
                ((symbol-function 'y-or-n-p)
                 (lambda (prompt)
                   ;; As a prompt of `ladybird--later'.
                   (should ladybird--prompts)
                   (push prompt asked)
                   t))
                ((symbol-function 'ladybird-install) (lambda () (cl-incf installs)))
                ((symbol-function 'run-with-idle-timer)
                 (lambda (_seconds _repeat function &rest arguments)
                   (apply function arguments))))
        (dolist (server '("zweipunkt 0.2.0 (Ladybird 3056c211b1f, 2026-12-19)"
                          "zweipunkt 0.10.0" "test" "zweipunkt"))
          (should-not (funcall connect local server)))
        (let ((noninteractive t))
          (should-not (funcall connect local "zweipunkt 0.1.0 (Ladybird 1, 2026)")))
        (should (equal (funcall connect local "zweipunkt 0.1.0 (Ladybird 1, 2026)")
                       '("local runs zweipunkt 0.1.0, older than the 0.2.0 this \
package is made for.  Update it? ")))
        (should (= installs 1))
        (should-not (funcall connect local "zweipunkt 0.1.0 (Ladybird 1, 2026)"))
        (should (equal (length (funcall connect
                                        (list nil (list :kind 'unix :path
                                                        (ladybird-default-socket)))
                                        "zweipunkt 0.1.1"))
                       1))
        (should (= installs 2))
        ;; What this Emacs cannot replace is only reported.
        (should (equal (funcall connect '("one" (:kind ssh :host "one"))
                                "zweipunkt 0.1.0")
                       '("ladybird: one runs zweipunkt 0.1.0, older than the \
0.2.0 this package is made for")))
        (let ((ladybird-program "sh"))
          (should (string-prefix-p "ladybird: local runs zweipunkt 0.1.2"
                                   (car (funcall connect local "zweipunkt 0.1.2")))))
        (should (= installs 2))
        ;; While a minibuffer is open it waits, and not by running again
        ;; at once.
        (let ((depth 1) (waiting nil))
          (setq asked nil)
          (cl-letf (((symbol-function 'minibuffer-depth) (lambda () depth))
                    ((symbol-function 'run-at-time)
                     (lambda (seconds _repeat function &rest arguments)
                       (should (> seconds 0))
                       (push (cons function arguments) waiting))))
            (ladybird-render-test-prompting
              (ladybird--report-old-server "old" t)
              (should-not asked)
              (should (= (length waiting) 1))
              (setq depth 0)
              (apply (pop waiting))
              (should (equal asked '("old.  Update it? ")))
              (should-not waiting))))))))

(ert-deftest ladybird-render-test-autostart-pages ()
  ;; M-x ladybird with the server over stdio says once that its pages
  ;; end with Emacs; started, the server on the default socket gets them.
  (ladybird-render-test-autostart
    (let ((ladybird--frame-function #'ladybird--on-frame)
          (ladybird--welcome-function #'ladybird--on-welcome)
          (ladybird--change-function #'ladybird--on-conn-change)
          (ladybird--viewport-function #'ladybird--hello-viewport)
          (ladybird-device-pixel-ratio 1.0)
          (ladybird--last-buffer nil))
      (save-window-excursion
        (unwind-protect
            (progn
              (should (equal (seq-filter
                              (lambda (m) (string-search "pages end with Emacs" m))
                              (ladybird-render-test-messages
                                (ladybird "mock://one")
                                (ladybird "mock://two")))
                             (list (format "ladybird: no server on %s; pages end \
with Emacs" (ladybird-default-socket)))))
              (should (equal ladybird-test-opened '((:kind local))))
              (should (= (length asked) 1))
              (mapc #'kill-buffer (ladybird--buffers))
              (mapc #'ladybird--disconnect ladybird--conns)
              (setq answer t)
              (ladybird "mock://three")
              (should (= started 1))
              (should (equal (car ladybird-test-opened)
                             (list :kind 'unix :path (ladybird-default-socket)))))
          (mapc #'kill-buffer (ladybird--buffers)))))))

(ert-deftest ladybird-render-test-autostart-no-module ()
  ;; Without the module, which a command offers to install once, nothing
  ;; is asked or started.
  (ladybird-render-test-autostart
    (setq answer t)
    (let ((offers nil))
      (cl-letf (((symbol-function 'ladybird--module-available-p) #'ignore)
                ((symbol-function 'ladybird-load-module)
                 (lambda (&optional install) (push install offers) nil))
                ((symbol-function 'completing-read) (lambda (&rest _) "local")))
        (dolist (command (list (lambda () (ladybird "mock://one"))
                               (lambda () (call-interactively #'ladybird))
                               (lambda () (call-interactively #'ladybird-connect))
                               (lambda () (call-interactively #'ladybird-attach))))
          (should (equal (should-error (funcall command) :type 'user-error)
                         '(user-error "The ladybird-module is not loaded")))
          (should (equal offers '(t)))
          (setq offers nil))))
    (should-not asked)
    (should (= started 0))))

(ert-deftest ladybird-render-test-autostart-connect ()
  ;; `ladybird-connect' to a new server over stdio says in its own
  ;; message that the pages end with Emacs.
  (ladybird-render-test-autostart
    (let ((note (format "ladybird: connected to local, which has no page open; \
with no server on %s its pages end with Emacs" (ladybird-default-socket))))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "local")))
        (should (equal (ladybird-render-test-messages
                         (call-interactively #'ladybird-connect)
                         (ladybird-test-receive (car ladybird--conns)
                                                (ladybird-test-welcome)))
                       (list note)))
        (should (equal (ladybird-render-test-messages
                         (call-interactively #'ladybird-connect))
                       '("ladybird: connected to local, which has no page open")))
        (should (= (length asked) 1))))))

(defun ladybird-render-test-program (script)
  "Return an executable shell script with the text SCRIPT."
  (let ((file (make-temp-file "ladybird-program" nil ".sh"
                              (concat "#!/bin/sh\n" script "\n"))))
    (set-file-modes file #o700)
    file))

(ert-deftest ladybird-render-test-start-server-ends-once ()
  ;; A start that Emacs sees end before it has run the start's sentinel,
  ;; as under load, reports once and leaves no process behind.
  (ladybird-test-with-env
    (ladybird-test-with-runtime
      (let* ((path (plist-get socket :path))
             (ladybird-program-arguments nil)
             (ladybird-program
              (ladybird-render-test-program
               "echo 'zweipunkt logs to /tmp/l.log' >&2"))
             (processes (length (process-list)))
             (accept (symbol-function 'accept-process-output)))
        (unwind-protect
            (progn
              (should (equal
                       (ladybird-render-test-messages
                         ;; The wait for the start takes no note of its end.
                         (cl-letf (((symbol-function 'accept-process-output)
                                    (lambda (&optional process &rest args)
                                      (if (equal (and (processp process)
                                                      (process-name process))
                                                 "ladybird start")
                                          (call-process "sleep" nil nil nil "0.1")
                                        (apply accept process args)))))
                           (should (equal (ladybird-start-server) path))))
                       (list (format "ladybird: starting a server on %s..." path)
                             (format "ladybird: started a server on %s, \
logging to /tmp/l.log" path))))
              (should (= (length (process-list)) processes)))
          (delete-file ladybird-program))))))

(ert-deftest ladybird-render-test-start-server ()
  (ladybird-test-with-env
    (ladybird-test-with-runtime
      (let* ((path (plist-get socket :path))
             (arguments (make-temp-file "ladybird-arguments"))
             (ladybird-program-arguments '("--x"))
             (ladybird-program
              (ladybird-render-test-program
               (format "printf '%%s\\n' \"$@\" > %s
sleep 0.3
echo 'zweipunkt logs to /tmp/l.log' >&2"
                       arguments)))
             (processes (length (process-list))))
        (unwind-protect
            (progn
              ;; The start returns once the program exited, and what it
              ;; wrote to stderr is in the buffer of servers' stderr too.
              (should (equal (ladybird-render-test-messages
                               (should (equal (ladybird-start-server) path)))
                             (list (format "ladybird: starting a server on %s..." path)
                                   (format "ladybird: started a server on %s, \
logging to /tmp/l.log" path))))
              (with-current-buffer ladybird--stderr-buffer
                (should (string-suffix-p "zweipunkt logs to /tmp/l.log\n"
                                         (buffer-string))))
              (should (equal (with-temp-buffer
                               (insert-file-contents arguments)
                               (split-string (buffer-string) "\n" t))
                             '("--x" "--server-default-socket"
                               "--server-background")))
              (should (= (length (process-list)) processes))
              ;; A start that fails names the last line of its stderr.
              (delete-file ladybird-program)
              (setq ladybird-program
                    (ladybird-render-test-program
                     "echo 'Starting' >&2
echo 'Unable to start the server: no room' >&2
sleep 0.4
exit 1"))
              ;; What another server writes meanwhile is not its reason.
              (run-at-time 0.2 nil
                           (lambda ()
                             (with-current-buffer ladybird--stderr-buffer
                               (goto-char (point-max))
                               (insert "Another server's line\n"))))
              (should (equal (cadr (should-error (ladybird-start-server)))
                             (format "Cannot start a server on %s: Unable to start \
the server: no room (see buffer \" *ladybird-stderr*\")" path)))
              (should (= (length (process-list)) processes))
              ;; A server on the socket already is left as it is.
              (delete-file arguments)
              (let ((listener (funcall listen)))
                (should (equal (ladybird-render-test-messages
                                 (should (equal (ladybird-start-server) path)))
                               (list (format "ladybird: a server runs on %s already"
                                             path))))
                (delete-process listener))
              (should-not (file-exists-p arguments))
              ;; A start that fails because another one made a server on
              ;; the socket meanwhile finds that server.
              (delete-file path)
              (let ((listener (funcall listen))
                    (checks 0)
                    (live (symbol-function 'ladybird--socket-live-p)))
                (cl-letf (((symbol-function 'ladybird--socket-live-p)
                           (lambda (path)
                             (and (> (cl-incf checks) 1) (funcall live path)))))
                  (should (equal (ladybird-render-test-messages
                                   (should (equal (ladybird-start-server) path)))
                                 (list (format "ladybird: starting a server on %s..."
                                               path)
                                       (format "ladybird: a server runs on %s already"
                                               path)))))
                (should (= checks 2))
                (delete-process listener))
              ;; \[keyboard-quit] leaves the start running, and the echo
              ;; area says how it ended.
              (delete-file ladybird-program)
              (setq ladybird-program
                    (ladybird-render-test-program
                     (format "sleep 0.4
echo 'zweipunkt logs to /tmp/l.log' >&2
touch %s" arguments)))
              (should (equal
                       (ladybird-render-test-messages
                         (let ((accept (symbol-function 'accept-process-output)))
                           (cl-letf (((symbol-function 'accept-process-output)
                                      (lambda (&rest _) (signal 'quit nil))))
                             (should (eq (condition-case nil
                                             (ladybird-start-server)
                                           (quit 'quit))
                                         'quit)))
                           (with-timeout (5 (ert-fail "the start did not end"))
                             (while (> (length (process-list)) processes)
                               (funcall accept nil 0.05)))))
                       (list (format "ladybird: starting a server on %s..." path)
                             (format "ladybird: started a server on %s, \
logging to /tmp/l.log" path))))
              (should (file-exists-p arguments))
              ;; Pages open over stdio stay there.
              (delete-file path)
              (let ((stdio (ladybird--connect '(nil (:kind local)) #'ignore)))
                (puthash 1 (current-buffer) (ladybird--conn-views stdio))
                (let ((listener (funcall listen)))
                  (should (equal (ladybird-render-test-messages
                                   (ladybird-start-server))
                                 (list (format "ladybird: a server runs on %s \
already; new pages open there, the page open over stdio stays until it is closed"
                                               path))))
                  (puthash 2 (current-buffer) (ladybird--conn-views stdio))
                  (should (equal (ladybird-render-test-messages
                                   (ladybird-start-server))
                                 (list (format "ladybird: a server runs on %s \
already; new pages open there, the 2 pages open over stdio stay until they are closed"
                                               path))))
                  (delete-process listener))
                (clrhash (ladybird--conn-views stdio))
                (ladybird--disconnect stdio))
              ;; Without the program nothing starts.
              (let ((ladybird-program "ladybird-no-such-program"))
                (should-error (ladybird-start-server))))
          (delete-file ladybird-program)
          (when (file-exists-p arguments)
            (delete-file arguments)))))))

(ert-deftest ladybird-render-test-browse-url ()
  (ladybird-render-test-with-view
    (let ((ladybird-program "ladybird-no-such-program")
          (ladybird-hosts '(("test" . "/nonexistent/ladybird")))
          (ladybird-default-host "test")
          (ladybird--last-buffer nil))
      (should (eq (function-get 'ladybird-browse-url 'browse-url-browser-kind)
                  'internal))
      (save-window-excursion
        ;; Without a page buffer in use a new one opens.
        (let ((new (ladybird-browse-url "mock://first")))
          (should-not (eq new buffer))
          (should (equal (alist-get 'url (car (ladybird-test-sent "create_view")))
                         "mock://first"))
          (ladybird-test-receive conn '((type . "view_created") (view . 2)
                                      (url . "mock://first")))
          ;; The buffer used last loads the next URL.
          (should (eq (ladybird-browse-url "mock://second") new))
          (should (eq (window-buffer) new))
          (should (equal (car (ladybird-test-sent "load"))
                         '((type . "load") (view . 2) (url . "mock://second"))))
          ;; NEW-SESSION opens another buffer.
          (should-not (memq (ladybird-browse-url "mock://third" t)
                            (list new buffer)))
          (should (= (length (ladybird-test-sent "create_view")) 2)))))))


;;; D2: find

(ert-deftest ladybird-render-test-find-messages ()
  (ladybird-render-test-with-view
    (should-error (ladybird-find-next) :type 'user-error)
    (ladybird--send-find "needle")
    (ladybird--send-find "Needle")
    (ladybird-find-next)
    (ladybird-find-previous)
    (ladybird--send-find "")
    (should (equal (ladybird-test-sent)
                   '(((type . "find") (view . 1) (query . "needle")
                      (case_sensitive))
                     ((type . "find") (view . 1) (query . "Needle")
                      (case_sensitive . t))
                     ((type . "find_step") (view . 1) (direction . "next"))
                     ((type . "find_step") (view . 1) (direction . "previous"))
                     ((type . "find") (view . 1) (query . "")
                      (case_sensitive)))))
    (should-not ladybird--find-string)))

(ert-deftest ladybird-render-test-find-result ()
  (ladybird-render-test-with-view
    (ladybird--send-find "new")
    (let ((messages (ladybird-render-test-messages
                      ;; A result for an earlier string is dropped.
                      (ladybird-test-receive
                       conn '((type . "find_result") (view . 1) (query . "old")
                              (index . 1) (total . 9)))
                      (should-not ladybird--find-result)
                      (ladybird-test-receive
                       conn '((type . "find_result") (view . 1) (query . "new")
                              (index . 2) (total . 3)))
                      (ladybird-test-receive
                       conn '((type . "find_result") (view . 1) (query . "new")
                              (index . 0) (total . 0))))))
      (should (equal messages '("Find new: 2/3" "Find new: no match")))
      (should (equal ladybird--find-result '(0 . 0))))
    ;; The first match has index 1; the total can be unknown.
    (should (equal (ladybird-render-test-messages
                     (ladybird-test-receive
                      conn '((type . "find_result") (view . 1) (query . "new")
                             (index . 1) (total . 1)))
                     (ladybird-test-receive
                      conn '((type . "find_result") (view . 1) (query . "new")
                             (index . 3) (total))))
                   '("Find new: 1/1" "Find new: 3/?")))
    (should (equal ladybird--find-result '(3)))))

(ert-deftest ladybird-render-test-find-step-after-end ()
  (ladybird-render-test-with-view
    (ladybird--send-find "needle")
    (ladybird--find-end)
    (setq ladybird-test-sent nil)
    (let ((end '((type . "find") (view . 1) (query . "") (case_sensitive))))
      ;; The search is ended again without waiting for the results.
      (ladybird-find-next)
      (ladybird-find-previous)
      (should (equal (ladybird-test-sent)
                     `(((type . "find_step") (view . 1) (direction . "next"))
                       ,end
                       ((type . "find_step") (view . 1) (direction . "previous"))
                       ,end)))
      (setq ladybird-test-sent nil)
      (should (equal (ladybird-render-test-messages
                       (dolist (index '(3 2))
                         (ladybird-test-receive
                          conn `((type . "find_result") (view . 1) (query . "")
                                 (index . ,index) (total . 3)))))
                     '("Find needle: 3/3" "Find needle: 2/3")))
      (should-not (ladybird-test-sent))
      (should (equal ladybird--find-result '(2 . 3)))
      ;; The result for a new document is not one of a step.
      (should-not (ladybird-render-test-messages
                    (ladybird-test-receive
                     conn '((type . "find_result") (view . 1) (query . "")
                            (index . 1) (total)))))
      ;; A step that was still under way is none of a new search.
      (ladybird-find-previous)
      (ladybird--send-find "other")
      (ladybird-test-receive
       conn '((type . "find_result") (view . 1) (query . "")
              (index . 1) (total . 3)))
      (should-not ladybird--find-result)
      (should (equal ladybird--find-string "other")))))

(ert-deftest ladybird-render-test-find-again-in-minibuffer ()
  (ladybird-render-test-with-view
    (ladybird--send-find "needle")
    (ladybird--find-end)
    (setq ladybird-test-sent nil)
    (let ((ladybird-find-history '("needle"))
          (ladybird--find-buffer buffer))
      (save-window-excursion
        (with-temp-buffer
          (set-window-buffer nil (current-buffer))
          (cl-letf (((symbol-function 'active-minibuffer-window) #'selected-window))
            ;; The string of the search that RET ended goes on to the next match.
            (ladybird-find-minibuffer-next)
            (should (equal (buffer-string) "needle"))
            (ladybird-find-minibuffer-previous)))))
    (should (equal (mapcar (lambda (m) (or (alist-get 'query m) (alist-get 'direction m)))
                           (append (ladybird-test-sent "find")
                                   (ladybird-test-sent "find_step")))
                   '("needle" "next" "previous")))))

(ert-deftest ladybird-render-test-find-command ()
  (ladybird-render-test-with-view
    (let ((prompt nil))
      ;; RET searches for what was typed, if the timer has not already, and
      ;; ends the search.
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (text _initial keymap &rest _)
                   (setq prompt (list text keymap ladybird--find-buffer))
                   "needle")))
        (ladybird-find))
      (should (equal prompt (list "Find in page: " ladybird--find-minibuffer-map
                                  buffer)))
      (should (equal (mapcar (lambda (m) (alist-get 'query m)) (ladybird-test-sent))
                     '("needle" "")))
      (should-not ladybird--find-string)
      (should-not ladybird--find-buffer)
      ;; The result can come before or after the server hears of the end.
      (dolist (query '("needle" ""))
        (should (equal (ladybird-render-test-messages
                         (ladybird-test-receive
                          conn `((type . "find_result") (view . 1) (query . ,query)
                                 (index . 1) (total . 3))))
                       '("Find needle: 1/3"))))
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (&rest _)
                   (with-current-buffer buffer (ladybird--send-find "needle"))
                   "needle")))
        (setq ladybird-test-sent nil)
        (ladybird-find-backward))
      (should (equal (mapcar (lambda (m) (alist-get 'query m)) (ladybird-test-sent))
                     '("needle" "")))
      ;; A quit ends the search for good.
      (setq ladybird-test-sent nil)
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (&rest _) (signal 'quit nil))))
        (should (eq (condition-case nil (ladybird-find) (quit 'quit)) 'quit)))
      (should (equal (mapcar (lambda (m) (alist-get 'query m)) (ladybird-test-sent))
                     '("")))
      (should-not ladybird--find-string)
      (should-error (ladybird-find-next) :type 'user-error)
      (should (eq (lookup-key ladybird--find-minibuffer-map (kbd "C-s"))
                  #'ladybird-find-minibuffer-next))
      (should (eq (lookup-key ladybird--find-minibuffer-map (kbd "C-r"))
                  #'ladybird-find-minibuffer-previous)))))


;;; Hints

(defconst ladybird-render-test-hint-items
  '(((index . 0) (label . "aa") (kind . "link") (text . "Home")
     (url . "https://example.org/home"))
    ((index . 1) (label . "as") (kind . "button") (text . "Send"))
    ((index . 2) (label . "ad") (kind . "input") (text . "Name"))
    ((index . 3) (label . "sa") (kind . "other") (text . ""))
    ((index . 4) (label . "sd") (kind . "link") (text . "  ")
     (url . "https://example.org/bare")))
  "The items of the hint lists of the tests.")

(defvar ladybird-render-test-beeps 0 "Number of times a test rang the bell.")

(defmacro ladybird-render-test-with-hints (&rest body)
  "Run BODY in a shown page buffer on a server that offers hints.
The keys typed go through the command loop; `ding' counts in
`ladybird-render-test-beeps'.  The hint session ends afterwards."
  (declare (indent 0) (debug t))
  `(ladybird-render-test-with-view
     (let ((ladybird--hint nil)
           (ladybird--hint-shown nil)
           (ladybird-hint-alphabet "asdfghjkl")
           (ladybird-render-test-beeps 0)
           (minibuffer-setup-hook minibuffer-setup-hook)
           (pre-command-hook pre-command-hook)
           (emulation-mode-map-alists emulation-mode-map-alists))
       (setf (ladybird--conn-server-info conn)
             (append '((features . ["hints"])) (ladybird--conn-server-info conn)))
       (ladybird-render-test-show)
       (unwind-protect
           (cl-letf (((symbol-function 'ding)
                      (lambda (&rest _) (cl-incf ladybird-render-test-beeps))))
             ,@body)
         (ladybird--hint-stop)
         (setq ladybird-command-mode nil)))))

(defmacro ladybird-render-test-hint-messages (&rest body)
  "Run BODY and return the messages it showed that are not empty."
  (declare (indent 0) (debug t))
  `(remove "" (ladybird-render-test-messages ,@body)))

(defun ladybird-render-test-keys (keys)
  "Type KEYS, a string for `kbd' or a vector of events."
  (execute-kbd-macro (if (stringp keys) (kbd keys) keys)))

(defun ladybird-render-test-hint-id ()
  "Return the id of the last `hints' sent."
  (alist-get 'id (car (last (ladybird-test-sent "hints")))))

(defun ladybird-render-test-hints-list (&optional id items truncated)
  "Return a `hints_list' for view 1 with ID, ITEMS and TRUNCATED.
ID defaults to the last one sent, ITEMS to the test items."
  `((type . "hints_list") (view . 1)
    (id . ,(or id (ladybird-render-test-hint-id)))
    (items . ,(vconcat (or items ladybird-render-test-hint-items)))
    (truncated . ,(ladybird--bool truncated))))

(defun ladybird-render-test-hint-start (&optional keys)
  "Start hints with KEYS, by default C-c C-o, and answer them; return the id."
  (ladybird-render-test-keys (or keys "C-c C-o"))
  (let ((id (ladybird-render-test-hint-id)))
    (ladybird-test-receive ladybird--conn (ladybird-render-test-hints-list id))
    (setq ladybird-test-sent nil)
    id))

(defun ladybird-render-test-take-up ()
  "Run the timers that take up what was typed before the labels came."
  (dolist (timer timer-list)
    (when (eq (timer--function timer) #'ladybird--hint-take-up)
      (cancel-timer timer)
      (apply #'ladybird--hint-take-up (timer--args timer)))))

(defun ladybird-render-test-hint-map-active-p ()
  "Return non-nil if `ladybird-hint-map' is active."
  (eq (key-binding "z") #'ladybird-hint-add-char))

(ert-deftest ladybird-render-test-hint-bindings ()
  (ladybird-render-test-with-view
    (should (eq (key-binding (kbd "C-c C-o")) #'ladybird-follow-hint))
    (should (eq (key-binding "o") #'ladybird-send-key))
    (ladybird-command-mode 1)
    (should (eq (key-binding (kbd "C-c C-o")) #'ladybird-follow-hint))
    (should (eq (key-binding "o") #'ladybird-follow-hint))
    (ladybird-command-mode -1))
  (dolist (key '("a" "z" "0" "A" "é" "SPC" "!"))
    (should (eq (lookup-key ladybird-hint-map (kbd key)) #'ladybird-hint-add-char)))
  (should (eq (lookup-key ladybird-hint-map (kbd "DEL")) #'ladybird-hint-delete-char))
  (should (eq (lookup-key ladybird-hint-map [backspace]) #'ladybird-hint-delete-char))
  (should (eq (lookup-key ladybird-hint-map (kbd "C-g")) #'ladybird-hint-quit))
  (should (eq (lookup-key ladybird-hint-map [escape]) #'ladybird-hint-quit))
  ;; Meta keys, ESC, control keys and mouse events are not the map's.
  (dolist (key (list (kbd "M-x") (kbd "ESC") (kbd "C-x") (kbd "RET") [mouse-1]
                     [wheel-down]))
    (should-not (lookup-key ladybird-hint-map key)))
  (should (equal (default-value 'ladybird-hint-alphabet) "fjdkslaghrueivmcn"))
  (dolist (good (list (default-value 'ladybird-hint-alphabet) "ab" "0123456789"
                      "abcdefghijklmnopqrstuvwxyz0123456789"))
    (should (ladybird--hint-alphabet-p good)))
  (dolist (bad '("a" "" "aa" "aB" "AB" "a b" "ab-" "äb"
                 "abcdefghijklmnopqrstuvwxyz0123456789x" nil ab))
    (should-not (ladybird--hint-alphabet-p bad))))

(ert-deftest ladybird-render-test-hint-narrow ()
  (ladybird-render-test-with-hints
    (let ((messages (ladybird-render-test-hint-messages (ladybird-render-test-keys "C-c C-o"))))
      (should (equal messages '("Hint:   [waiting for the labels]"))))
    (let ((id (ladybird-render-test-hint-id)))
      (should (equal (ladybird-test-sent)
                     `(((type . "hints") (view . 1) (id . ,id)
                        (alphabet . "asdfghjkl")))))
      (should (ladybird-render-test-hint-map-active-p))
      (setq ladybird-test-sent nil)
      (should (equal (ladybird-render-test-hint-messages
                       (ladybird-test-receive conn (ladybird-render-test-hints-list id)))
                     '("Hint:   [5 left]")))
      ;; Each character narrows.
      (should (equal (ladybird-render-test-hint-messages (ladybird-render-test-keys "s"))
                     '("Hint: s  [2 left]")))
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id)
                        (prefix . "s")))))
      ;; A character in no remaining label is refused and changes nothing.
      (setq ladybird-test-sent nil)
      (dolist (key '("s" "x" "SPC" "é"))
        (ladybird-render-test-keys key))
      (should (= ladybird-render-test-beeps 4))
      (should-not (ladybird-test-sent))
      (should (equal (ladybird--hint-prefix ladybird--hint) "s"))
      ;; DEL takes the last character back, and beeps with nothing to take.
      (ladybird-render-test-keys "DEL")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id)
                        (prefix . "")))))
      (ladybird-render-test-keys "DEL")
      (should (= ladybird-render-test-beeps 5))
      (should (= (length (ladybird-test-sent)) 1))
      ;; An upper case letter is taken as lower case; <backspace> is DEL.
      (setq ladybird-test-sent nil)
      (ladybird-render-test-keys "A")
      (should (equal (ladybird--hint-prefix ladybird--hint) "a"))
      (ladybird-render-test-keys "<backspace>")
      (should (equal (mapcar (lambda (m) (alist-get 'prefix m)) (ladybird-test-sent))
                     '("a" "")))
      (should (equal (ladybird--hint-id ladybird--hint) id)))))

(ert-deftest ladybird-render-test-hint-keypad ()
  ;; The keypad's digits are label characters too.
  (ladybird-render-test-with-hints
    (let ((ladybird-hint-alphabet "12"))
      (ladybird-render-test-keys "C-c C-o")
      (let ((id (ladybird-render-test-hint-id)))
        (ladybird-test-receive
         conn (ladybird-render-test-hints-list
               id '(((index . 0) (label . "11") (kind . "button"))
                    ((index . 1) (label . "12") (kind . "button")))))
        (setq ladybird-test-sent nil)
        (ladybird-render-test-keys "<kp-1> <kp-2>")
        (should (equal (ladybird-test-sent)
                       `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "1"))
                         ((type . "hints_end") (view . 1) (id . ,id)
                          (activate . 1)))))))))

(ert-deftest ladybird-render-test-hint-label-lengths ()
  ;; A label of one character chooses beside longer ones.
  (ladybird-render-test-with-hints
    (let ((ladybird-render-test-hint-items
           '(((index . 0) (label . "fa") (kind . "button"))
             ((index . 1) (label . "a") (kind . "button"))
             ((index . 2) (label . "fs") (kind . "button")))))
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "a")
        (should (equal (ladybird-test-sent)
                       `(((type . "hints_end") (view . 1) (id . ,id) (activate . 1))))))
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "fa")
        (should (equal (ladybird-test-sent)
                       `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "f"))
                         ((type . "hints_end") (view . 1) (id . ,id)
                          (activate . 0)))))))))

(ert-deftest ladybird-render-test-hint-prompt ()
  (ladybird-render-test-with-hints
    (ladybird-render-test-hint-start)
    (should (equal (ladybird-render-test-hint-messages (ladybird-render-test-keys "s"))
                   '("Hint: s  [2 left]")))
    (ladybird-render-test-keys "DEL")
    (let ((ladybird-render-test-hint-items
           (list (car ladybird-render-test-hint-items)
                 (nth 4 ladybird-render-test-hint-items))))
      (ladybird-render-test-keys "C-g")
      (ladybird-render-test-keys "C-c C-o")
      (should (equal (ladybird-render-test-hint-messages
                       (ladybird-test-receive conn (ladybird-render-test-hints-list))
                       (ladybird-render-test-keys "s"))
                     '("Hint:   [2 left]" "Hint: s  [1 left] https://example.org/bare")))
      (ladybird-render-test-keys "DEL")
      (should (equal (ladybird-render-test-hint-messages (ladybird-render-test-keys "a"))
                     '("Hint: a  [1 left] Home"))))
    ;; A list the server cut says so; a prefix argument says where links go.
    (ladybird-render-test-keys "C-g")
    (ladybird-render-test-keys "C-u C-c C-o")
    (should (equal (ladybird-render-test-hint-messages
                     (ladybird-test-receive
                      conn (ladybird-render-test-hints-list nil nil t)))
                   '("Hint (new buffer):   [5 left, more not labelled]")))
    ;; Hover and find messages leave the prompt alone.
    (should-not (ladybird-render-test-hint-messages
                  (ladybird-test-receive conn '((type . "link_hover") (view . 1)
                                                (url . "mock://hovered")))))))

(ert-deftest ladybird-render-test-hint-activate ()
  (ladybird-render-test-with-hints
    (let ((id (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys "a")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id)
                        (prefix . "a")))))
      (setq ladybird-test-sent nil)
      (ladybird-render-test-keys "s")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_end") (view . 1) (id . ,id) (activate . 1)))))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p))
      (should-not (memq #'ladybird--hint-minibuffer minibuffer-setup-hook))
      (should-not ladybird-command-mode)
      ;; The keys go to the page again.
      (setq ladybird-test-sent nil)
      (ladybird-render-test-keys "n")
      (should (equal (alist-get 'key (car (ladybird-test-sent))) "N")))
    ;; Index 0 is activated as any other; a link loads in the page.
    (let ((id (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys "aa")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "a"))
                       ((type . "hints_end") (view . 1) (id . ,id)
                        (activate . 0))))))))

(ert-deftest ladybird-render-test-hint-input ()
  ;; A text field leaves command mode, so that keys go to it.
  (ladybird-render-test-with-hints
    (ladybird-command-mode 1)
    (let ((id (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys "ad")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "a"))
                       ((type . "hints_end") (view . 1) (id . ,id) (activate . 2)))))
      (should-not ladybird-command-mode)
      (setq ladybird-test-sent nil)
      (ladybird-render-test-keys "x")
      (should (equal (alist-get 'key (car (ladybird-test-sent))) "X")))
    (setq ladybird-test-sent nil)
    (let ((id (ladybird-render-test-hint-start "C-c C-o")))
      ;; Characters are the label's, not the page's, until it is complete.
      (ladybird-render-test-keys "sa")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "s"))
                       ((type . "hints_end") (view . 1) (id . ,id) (activate . 3)))))
      (should-not ladybird-command-mode))
    ;; Command mode comes back when the field loses the focus.
    (ladybird-test-receive conn '((type . "ime") (view . 1) (enabled . t)
                                  (activation . :false) (caret . :null)))
    (should-not ladybird-command-mode)
    (ladybird-test-receive conn '((type . "ime") (view . 1) (enabled . :false)
                                  (activation . :false) (caret . :null)))
    (should ladybird-command-mode)))

(ert-deftest ladybird-render-test-hint-new-buffer ()
  (ladybird-render-test-with-hints
    (let ((id (ladybird-render-test-hint-start "C-u C-c C-o")))
      (ladybird-render-test-keys "aa")
      (should (equal (ladybird-test-sent "hints_end")
                     `(((type . "hints_end") (view . 1) (id . ,id) (activate)))))
      (let ((create (car (ladybird-test-sent "create_view"))))
        (should (equal (alist-get 'url create) "https://example.org/home")))
      (should (= (length (ladybird--buffers conn)) 2))
      (should-not (eq (window-buffer) buffer))
      (set-window-buffer (selected-window) buffer))
    ;; Anything but a link is activated in the page.
    (setq ladybird-test-sent nil)
    (let ((id (ladybird-render-test-hint-start "C-u C-c C-o")))
      (ladybird-render-test-keys "as")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "a"))
                       ((type . "hints_end") (view . 1) (id . ,id) (activate . 1)))))
      (should-not (ladybird-test-sent "create_view")))
    (setq ladybird-test-sent nil)
    (ladybird-command-mode 1)
    (ladybird-render-test-hint-start "O")
    (ladybird-render-test-keys "aa")
    (should (ladybird-test-sent "create_view"))))

(ert-deftest ladybird-render-test-hint-file-link ()
  ;; A link to a file here shows the file instead of being activated.
  (ladybird-render-test-with-hints
    (ladybird-render-test-with-files
      (setq ladybird--host '(nil (:kind unix :path "/nonexistent")))
      (let* ((url (concat "http://localhost:6419"
                          (url-hexify-string file url-path-allowed-chars) "#L4"))
             (ladybird-render-test-hint-items
              `(((index . 0) (label . "aa") (kind . "link") (text . "File")
                 (url . ,url))
                ((index . 1) (label . "as") (kind . "button") (text . "Send")))))
        (let ((id (ladybird-render-test-hint-start)))
          (ladybird-render-test-keys "aa")
          (should (equal (ladybird-test-sent "hints_end")
                         `(((type . "hints_end") (view . 1) (id . ,id) (activate)))))
          (should (equal (buffer-file-name (window-buffer)) file))
          (with-current-buffer (window-buffer)
            (should (= (line-number-at-pos) 4)))
          (should (equal pulsed '("line 4\n"))))
        ;; With the prefix argument it opens in a new page buffer.
        (select-window (get-buffer-window buffer))
        (setq pulsed nil)
        (let ((opened nil))
          (cl-letf (((symbol-function 'ladybird--open)
                     (lambda (url _host &optional _private) (push url opened))))
            (ladybird-render-test-hint-start "C-u C-c C-o")
            (ladybird-render-test-keys "aa"))
          (should (equal opened (list url)))
          (should-not pulsed))))))

(ert-deftest ladybird-render-test-hint-cancel ()
  (ladybird-render-test-with-hints
    (dolist (key (list "C-g" [escape]))
      (ert-info ((format "key %S" key))
        (let ((id (ladybird-render-test-hint-start)))
          (ladybird-render-test-keys "s")
          (setq ladybird-test-sent nil)
          (ladybird-render-test-keys key)
          (should (equal (ladybird-test-sent)
                         `(((type . "hints_end") (view . 1) (id . ,id)
                            (activate)))))
          (should-not ladybird--hint)
          (should-not (ladybird-render-test-hint-map-active-p))
          (setq ladybird-test-sent nil))))
    ;; While the labels are awaited too.
    (ladybird-render-test-keys "C-c C-o")
    (let ((id (ladybird-render-test-hint-id)))
      (setq ladybird-test-sent nil)
      (ladybird-render-test-keys "C-g")
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_end") (view . 1) (id . ,id) (activate)))))
      ;; Its list comes late and is ignored.
      (ladybird-test-receive conn (ladybird-render-test-hints-list id))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p)))))

(ert-deftest ladybird-render-test-hint-other-events ()
  ;; A key or event that is not a character ends the hints and does what
  ;; it does otherwise; mouse movement does not end them.
  (ladybird-render-test-with-hints
    (let ((id (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys
       (vector (list 'mouse-movement (ladybird-render-test-posn 5 6))))
      (should ladybird--hint)
      (should (equal (mapcar (lambda (m) (alist-get 'kind m)) (ladybird-test-sent))
                     '("move")))
      (setq ladybird-test-sent nil)
      (ladybird-render-test-keys
       (vector (list 'wheel-down (ladybird-render-test-posn 5 6))))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p))
      (should (equal (mapcar (lambda (m) (or (alist-get 'kind m) (alist-get 'type m)))
                             (ladybird-test-sent))
                     '("hints_end" "wheel")))
      (should (equal (alist-get 'id (car (ladybird-test-sent))) id)))
    (setq ladybird-test-sent nil)
    (ladybird-render-test-hint-start)
    (ladybird-render-test-keys
     (vector (list 'down-mouse-1 (ladybird-render-test-posn 5 6))
             (list 'mouse-1 (ladybird-render-test-posn 5 6))))
    (should (equal (mapcar (lambda (m) (or (alist-get 'kind m) (alist-get 'type m)))
                           (ladybird-test-sent))
                   '("hints_end" "down" "up")))
    (setq ladybird-test-sent nil
          track-mouse nil)
    ;; A control key: RET goes to the page.
    (ladybird-render-test-hint-start)
    (ladybird-render-test-keys "RET")
    (should-not ladybird--hint)
    (should (equal (mapcar (lambda (m) (or (alist-get 'key m) (alist-get 'type m)))
                           (ladybird-test-sent))
                   '("hints_end" "Return" "Return")))))

(ert-deftest ladybird-render-test-hint-second ()
  ;; A second `ladybird-follow-hint' ends the first session.
  (ladybird-render-test-with-hints
    (let ((first (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys "C-c C-o")
      (let ((second (ladybird-render-test-hint-id)))
        (should-not (equal first second))
        (should (equal (ladybird-test-sent)
                       `(((type . "hints_end") (view . 1) (id . ,first) (activate))
                         ((type . "hints") (view . 1) (id . ,second)
                          (alphabet . "asdfghjkl")))))
        ;; A late answer for the first is ignored, the second's is taken.
        (ladybird-test-receive conn (ladybird-render-test-hints-list first))
        (should (ladybird--hint-waiting ladybird--hint))
        (ladybird-test-receive conn (ladybird-render-test-hints-list second))
        (should-not (ladybird--hint-waiting ladybird--hint))
        (should (= (length (ladybird--hint-items ladybird--hint)) 5))
        ;; Calling the command directly does the same.
        (setq ladybird-test-sent nil)
        (ladybird-follow-hint)
        (should (equal (mapcar (lambda (m) (alist-get 'type m)) (ladybird-test-sent))
                       '("hints_end" "hints")))
        (should (equal (alist-get 'id (car (ladybird-test-sent))) second))
        (should (= (seq-count (lambda (entry) (eq entry 'ladybird--hint-map-alist))
                              emulation-mode-map-alists)
                   1))))))

(ert-deftest ladybird-render-test-hint-typed-ahead ()
  ;; Characters typed before the labels arrive are taken up then.
  (ladybird-render-test-with-hints
    (ladybird-render-test-keys "C-c C-o")
    (let ((id (ladybird-render-test-hint-id)))
      (setq ladybird-test-sent nil)
      (should (equal (ladybird-render-test-hint-messages (ladybird-render-test-keys "a"))
                     '("Hint: a  [waiting for the labels]")))
      (ladybird-render-test-keys "DEL s x")
      (should-not (ladybird-test-sent))
      (should (equal (ladybird--hint-prefix ladybird--hint) "sx"))
      (ladybird-test-receive conn (ladybird-render-test-hints-list id))
      ;; They are taken up from a timer, not in the process filter.
      (should-not (ladybird-test-sent))
      (should (ladybird--hint-waiting ladybird--hint))
      (ladybird-render-test-take-up)
      (should (= ladybird-render-test-beeps 1))
      (should (equal (ladybird-test-sent)
                     `(((type . "hints_narrow") (view . 1) (id . ,id)
                        (prefix . "s")))))
      (should (equal (ladybird--hint-prefix ladybird--hint) "s"))
      (setq ladybird-test-sent nil)
      ;; Typed ahead in full, a label is activated at once.
      (ladybird-render-test-keys "C-g C-c C-o s d")
      (let ((id (ladybird-render-test-hint-id)))
        (setq ladybird-test-sent nil)
        (ladybird-test-receive conn (ladybird-render-test-hints-list id))
        (should-not (ladybird-test-sent))
        (ladybird-render-test-take-up)
        (should (equal (ladybird-test-sent)
                       `(((type . "hints_narrow") (view . 1) (id . ,id) (prefix . "s"))
                         ((type . "hints_end") (view . 1) (id . ,id)
                          (activate . 4)))))
        (should-not ladybird--hint)))))

(ert-deftest ladybird-render-test-hint-empty ()
  (ladybird-render-test-with-hints
    (ladybird-render-test-keys "C-c C-o")
    (setq ladybird-test-sent nil)
    (should (equal (ladybird-render-test-hint-messages
                     (ladybird-test-receive
                      conn `((type . "hints_list") (view . 1)
                             (id . ,(ladybird--hint-id ladybird--hint))
                             (items . []) (truncated . :false))))
                   '("No hints in view")))
    (should-not ladybird--hint)
    (should-not (ladybird-render-test-hint-map-active-p))
    ;; The session is over: nothing is sent.
    (should-not (ladybird-test-sent))))

(ert-deftest ladybird-render-test-hint-cancelled ()
  (ladybird-render-test-with-hints
    (let ((id (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys "a")
      (setq ladybird-test-sent nil)
      ;; Another view's or another id's end is not the session's, and
      ;; `request_cancelled' is for prompts only.
      (ladybird-test-receive conn `((type . "hints_cancelled") (view . 2)
                                    (id . ,id)))
      (ladybird-test-receive conn `((type . "hints_cancelled") (view . 1)
                                    (id . ,(1+ id))))
      (ladybird-test-receive conn `((type . "request_cancelled") (view . 1)
                                    (id . ,id)))
      (should ladybird--hint)
      (should (ladybird-render-test-hint-map-active-p))
      (should (equal (ladybird-render-test-hint-messages
                       (ladybird-test-receive conn `((type . "hints_cancelled")
                                                     (view . 1) (id . ,id))))
                     '("The page ended the hint session")))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p))
      (should-not (ladybird-test-sent))
      ;; Keys go to the page again.
      (ladybird-render-test-keys "s")
      (should (equal (alist-get 'key (car (ladybird-test-sent))) "S")))
    ;; It can come in place of the labels.
    (setq ladybird-test-sent nil)
    (ladybird-render-test-keys "C-c C-o")
    (let ((id (ladybird-render-test-hint-id)))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn `((type . "hints_cancelled") (view . 1)
                                    (id . ,id)))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p))
      (should-not (ladybird-test-sent))
      ;; A dialog prompt with the same id is left alone.
      (let ((ladybird--queued-prompts nil))
        (ladybird-test-receive
         conn `((type . "dialog") (view . 1) (id . ,id) (kind . "confirm")))
        (ladybird-test-receive conn `((type . "hints_cancelled") (view . 1)
                                      (id . ,id)))
        (should (= (length ladybird--queued-prompts) 1))
        (dolist (timer timer-list)
          (when (memq (timer--function timer)
                      '(ladybird--close-dropped ladybird--run-prompt))
            (cancel-timer timer)))))))

(ert-deftest ladybird-render-test-hint-error ()
  ;; An error with the session's id ends it; others are only reported.
  (ladybird-render-test-with-hints
    (let ((id (ladybird-render-test-hint-start)))
      (setq ladybird-test-sent nil)
      (dolist (error `(((type . "error") (view . 1) (message . "other"))
                       ((type . "error") (view . 1) (id . ,(1+ id))
                        (message . "other id"))
                       ((type . "error") (view . 2) (id . ,id)
                        (message . "other view"))))
        (should (equal (ladybird-render-test-hint-messages
                         (ladybird-test-receive conn error))
                       (list (concat "ladybird: test: "
                                     (alist-get 'message error)))))
        (should ladybird--hint))
      (should (equal (ladybird-render-test-hint-messages
                       (ladybird-test-receive
                        conn `((type . "error") (view . 1) (id . ,id)
                               (message . "not the view's hint session"))))
                     '("ladybird: test: not the view's hint session")))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p))
      (should-not (ladybird-test-sent)))
    ;; Also while the labels are awaited.
    (ladybird-render-test-keys "C-c C-o")
    (let ((id (ladybird-render-test-hint-id)))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn `((type . "error") (view . 1) (id . ,id)
                                    (message . "bad hint alphabet")))
      (should-not ladybird--hint)
      (should-not (ladybird-test-sent)))))

(ert-deftest ladybird-render-test-hint-map-hidden ()
  ;; A session that ends while a prompt hides the keymaps, as `read-key'
  ;; does for an alert of `ladybird-alert-style' `prompt', leaves no
  ;; keymap behind: the next key goes to the page again.
  (dolist (end (list (lambda (id) `((type . "hints_cancelled") (view . 1) (id . ,id)))
                     (lambda (id) `((type . "error") (view . 1) (id . ,id)
                                    (message . "refused")))
                     (lambda (id) `((type . "hints_list") (view . 1) (id . ,id)
                                    (items . []) (truncated . :false)))
                     (lambda (_) 'drop)))
    (ladybird-render-test-with-hints
     (ert-info ((format "ended by %S" (funcall end 1)))
      (let ((ladybird-alert-style 'prompt)
            (ladybird--queued-prompts nil)
            (id nil))
        (if (eq (funcall end 0) 'drop)
            (ladybird-render-test-hint-start)
          ;; The empty list has to be the first answer.
          (ladybird-render-test-keys "C-c C-o")
          (unless (equal (alist-get 'type (funcall end 0)) "hints_list")
            (ladybird-test-receive conn (ladybird-render-test-hints-list))))
        (setq id (ladybird--hint-id ladybird--hint))
        (ladybird-render-test-prompting
          (cl-letf (((symbol-function 'read-key)
                     (lambda (&rest _)
                       (let ((overriding-terminal-local-map (make-sparse-keymap))
                             (overriding-local-map (make-sparse-keymap)))
                         (let ((msg (funcall end id)))
                           (if (eq msg 'drop)
                               (ladybird--drop conn)
                             (ladybird-test-receive conn msg))))
                       ?x)))
            (ladybird-test-receive
             conn '((type . "dialog") (view . 1) (id . 5) (kind . "alert")
                    (message . "Hi")))))
        (should-not ladybird--hint)
        (should-not (ladybird-render-test-hint-map-active-p))
        (unless (eq (funcall end 0) 'drop)
          (setq ladybird-test-sent nil)
          (ladybird-render-test-keys "n")
          (should (equal (alist-get 'key (car (ladybird-test-sent))) "N")))))))
  ;; A command of the map that finds no session drops its key.
  (ladybird-render-test-with-hints
    (let ((unread-command-events nil))
      (dolist (command '(ladybird-hint-add-char ladybird-hint-delete-char
                         ladybird-hint-quit))
        (let ((last-command-event ?a))
          (funcall command)))
      (should-not unread-command-events)
      (should-not (ladybird-test-sent)))))

(ert-deftest ladybird-render-test-hint-malformed ()
  ;; A list the client cannot use ends the session with `hints_end'.
  (ladybird-render-test-with-hints
    (dolist (items `("aa" [1] [nil] [((index . 0) (kind . "link"))]
                     [((index . 0) (label . "ax"))]
                     [((index . 0) (label . ""))]
                     [((index . 0) (label . 7))]
                     [((index . 1.5) (label . "aa"))]
                     [((label . "aa"))]
                     [((index . 0) (label . "aa") (text . 5))]
                     [((index . 0) (label . "aa") (url . ["x"]))]
                     [((index . 0) (label . "aa") (kind . t))]
                     ,(vconcat (append ladybird-render-test-hint-items
                                       '(((index . 5) (label . "Sd")))))))
      (ert-info ((format "items %S" items))
        (ladybird-render-test-keys "C-c C-o")
        (let ((id (ladybird-render-test-hint-id)))
          (setq ladybird-test-sent nil)
          (should (equal (ladybird-render-test-hint-messages
                           (ladybird-test-receive
                            conn `((type . "hints_list") (view . 1) (id . ,id)
                                   (items . ,items) (truncated . :false))))
                         '("ladybird: the page sent unusable hints")))
          (should-not ladybird--hint)
          (should-not (ladybird-render-test-hint-map-active-p))
          (should (equal (ladybird-test-sent)
                         `(((type . "hints_end") (view . 1) (id . ,id)
                            (activate))))))))
    ;; Nulls are fine, and so is a label of another session's alphabet's
    ;; characters as long as this one's has them.
    (ladybird-render-test-keys "C-c C-o")
    (ladybird-test-receive
     conn (ladybird-render-test-hints-list
           nil '(((index . 0) (label . "aa") (kind) (text) (url)))))
    (should (= (length (ladybird--hint-items ladybird--hint)) 1))))

(ert-deftest ladybird-render-test-hint-crossing ()
  ;; An error with the id of a session that is over is not shown, but for
  ;; one that says why the item chosen was not activated.
  (ladybird-render-test-with-hints
    (let ((first (ladybird-render-test-hint-start)))
      (ladybird-render-test-keys "a")
      (ladybird-test-receive conn `((type . "hints_cancelled") (view . 1)
                                    (id . ,first)))
      (let ((second (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "as")
        (should-not ladybird--hint)
        (should (equal (ladybird-render-test-hint-messages
                         (ladybird-test-receive
                          conn `((type . "error") (view . 1) (id . ,second)
                                 (message . "nothing was activated"))))
                       '("ladybird: test: nothing was activated")))
        ;; The end of the session crossed the choice, which comes to nothing.
        (should (equal (ladybird-render-test-hint-messages
                         (ladybird-test-receive
                          conn `((type . "hints_cancelled") (view . 1) (id . ,second))))
                       '("The page ended the hint session")))
        ;; It crossed the end of a session in which nothing was chosen.
        (let ((third (ladybird-render-test-hint-start)))
          (ladybird-render-test-keys "C-g")
          (should-not (ladybird-render-test-hint-messages
                        (ladybird-test-receive
                         conn `((type . "hints_cancelled") (view . 1)
                                (id . ,third))))))
        (should-not (ladybird-render-test-hint-messages
                      (dolist (id (list first second))
                        (ladybird-test-receive
                         conn `((type . "error") (view . 1) (id . ,id)
                                (message . "not the view's hint session"))))))
        ;; Another id, or another view, is reported.
        (should (equal (ladybird-render-test-hint-messages
                         (ladybird-test-receive
                          conn `((type . "error") (view . 1) (id . ,(+ second 50))
                                 (message . "late")))
                         (ladybird-test-receive
                          conn `((type . "error") (view . 2) (id . ,first)
                                 (message . "elsewhere"))))
                       '("ladybird: test: late" "ladybird: test: elsewhere")))
        ;; The connection keeps the last 16.
        (dotimes (_ 20)
          (ladybird-render-test-keys "C-c C-o C-g"))
        (should (= (length (ladybird--conn-hints-ended conn)) 16))
        (should-not (member (cons 1 first) (ladybird--conn-hints-ended conn)))))))

(ert-deftest ladybird-render-test-hint-field-refused ()
  ;; Command mode is on again when a text field chosen in it does not get
  ;; the focus, whether the server refuses it or had ended the session.
  (ladybird-render-test-with-hints
    (let ((ime (lambda (enabled)
                 (ladybird-test-receive
                  conn `((type . "ime") (view . 1) (enabled . ,enabled)))))
          (answer (lambda (type id)
                    (ladybird-test-receive
                     conn `((type . ,type) (view . 1) (id . ,id)
                            (message . "nothing was activated"))))))
      (ladybird-command-mode 1)
      (dolist (type '("error" "hints_cancelled"))
        (ert-info (type)
          (let ((id (ladybird-render-test-hint-start)))
            (ladybird-render-test-keys "ad")
            (should-not ladybird-command-mode)
            (funcall answer "error" (1- id))
            (should-not ladybird-command-mode)
            (funcall answer type id)
            (should ladybird-command-mode))))
      ;; Once the focus is in a field, an error about the hint leaves it there.
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "ad")
        (funcall ime t)
        (funcall answer "error" id)
        (should-not ladybird-command-mode))
      ;; Switched on by hand in a field, it is on as before.
      (ladybird-command-mode 1)
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "ad")
        (funcall answer "error" id)
        (should ladybird-command-mode)
        (should (eq ladybird--field-page-mode 'hand)))
      ;; On because no function turned it off for the field, it is not taken
      ;; for switched on by hand.
      (funcall ime :false)
      (let ((ladybird-field-focus-functions nil))
        (funcall ime t))
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "ad")
        (funcall answer "error" id)
        (should ladybird-command-mode)
        (should-not ladybird--field-page-mode))
      ;; A switch by hand after the choice counts.
      (funcall ime :false)
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "ad")
        (ladybird-command-mode 'toggle)
        (ladybird-command-mode 'toggle)
        (funcall answer "error" id)
        (should-not ladybird-command-mode))
      ;; Page mode stays.
      (let ((id (ladybird-render-test-hint-start)))
        (ladybird-render-test-keys "ad")
        (funcall answer "error" id)
        (should-not ladybird-command-mode)))))

(ert-deftest ladybird-render-test-hint-link-schemes ()
  ;; With a prefix argument a link opens in a new buffer only with http
  ;; or https, or with file from a page that is a file.
  (ladybird-render-test-with-hints
    (dolist (case '(("file:///etc/passwd" "https://example.org/" nil)
                    ("javascript:alert(1)" "https://example.org/" nil)
                    ("mock://x" "https://example.org/" nil)
                    ("http://example.org/a" "https://example.org/" t)
                    ("file:///tmp/b.html" "file:///tmp/a.html" t)))
      (pcase-let ((`(,url ,page ,opened) case))
        (ert-info ((format "%s from %s" url page))
          (setq ladybird--state `((url . ,page)))
          (ladybird-render-test-keys "C-u C-c C-o")
          (let ((id (ladybird-render-test-hint-id)))
            (ladybird-test-receive
             conn (ladybird-render-test-hints-list
                   id `(((index . 0) (label . "aa") (kind . "link") (text . "x")
                         (url . ,url))
                        ((index . 1) (label . "as") (kind . "button")))))
            (setq ladybird-test-sent nil)
            (let ((messages (ladybird-render-test-hint-messages
                              (ladybird-render-test-keys "aa"))))
              (should (equal (car (ladybird-test-sent "hints_end"))
                             `((type . "hints_end") (view . 1) (id . ,id)
                               (activate))))
              (if opened
                  (should (equal (alist-get 'url (car (ladybird-test-sent
                                                       "create_view")))
                                 url))
                (should-not (ladybird-test-sent "create_view"))
                (should (equal (car (last messages))
                             (concat "ladybird: not opening " url)))))
            (mapc #'kill-buffer (remq buffer (ladybird--buffers)))
            (set-window-buffer (selected-window) buffer)))))))

(ert-deftest ladybird-render-test-hint-no-feature ()
  (ladybird-render-test-with-hints
    (setf (ladybird--conn-server-info conn)
          (assq-delete-all 'features (copy-sequence
                                      (ladybird--conn-server-info conn))))
    (should (equal (cadr (should-error (ladybird-follow-hint) :type 'user-error))
                   "The server on test does not offer hints"))
    (setf (ladybird--conn-server-info conn)
          (cons '(features . ["other"]) (ladybird--conn-server-info conn)))
    (should-error (ladybird-follow-hint) :type 'user-error)
    (should-not (ladybird-test-sent))
    (should-not ladybird--hint)
    (should-not (ladybird-render-test-hint-map-active-p))))

(ert-deftest ladybird-render-test-hint-bad-alphabet ()
  (ladybird-render-test-with-hints
    (dolist (alphabet '("a" "aa" "Ab" "a-b" ""))
      (let ((ladybird-hint-alphabet alphabet))
        (should-error (ladybird-follow-hint) :type 'user-error)))
    (should-not (ladybird-test-sent))
    (should-not ladybird--hint)
    (let ((ladybird-hint-alphabet "ab"))
      (ladybird-follow-hint)
      (should (equal (alist-get 'alphabet (car (ladybird-test-sent))) "ab")))))

(ert-deftest ladybird-render-test-hint-connection-lost ()
  (ladybird-render-test-with-hints
    (ladybird-render-test-hint-start)
    (ladybird--drop conn)
    (should-not ladybird--hint)
    (should-not (ladybird-render-test-hint-map-active-p))
    (should-not (ladybird-test-sent "hints_end"))
    (should-error (ladybird-follow-hint) :type 'user-error))
  ;; A second client replacing this one ends it too.
  (ladybird-render-test-with-hints
    (ladybird-render-test-hint-start)
    (ladybird-test-receive conn '((type . "replaced")))
    (should-not ladybird--hint)
    (should-not (ladybird-test-sent "hints_end"))))

(ert-deftest ladybird-render-test-hint-kill ()
  (ladybird-render-test-with-hints
    (let ((id (ladybird-render-test-hint-start))
          (other (ladybird--make-view-buffer conn 2 "mock://2")))
      ;; Another page buffer's death leaves the session alone.
      (kill-buffer other)
      (should ladybird--hint)
      (setq ladybird-test-sent nil)
      (kill-buffer buffer)
      (should (equal (mapcar (lambda (m) (alist-get 'type m)) (ladybird-test-sent))
                     '("hints_end" "close_view")))
      (should (equal (alist-get 'id (car (ladybird-test-sent))) id))
      (should-not ladybird--hint)
      (should-not (ladybird-render-test-hint-map-active-p))))
  ;; A view the server closed gets no `hints_end'.
  (ladybird-render-test-with-hints
    (ladybird-render-test-hint-start)
    (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                  (reason . "closed")))
    (should-not (buffer-live-p buffer))
    (should-not ladybird--hint)
    (should-not (ladybird-test-sent "hints_end"))))

(ert-deftest ladybird-render-test-hint-elsewhere ()
  ;; A window that shows another buffer, or the minibuffer, ends the hints.
  (ladybird-render-test-with-hints
    (ladybird-render-test-hint-start)
    (with-temp-buffer
      (let ((other (current-buffer)))
        (set-window-buffer (selected-window) other)
        (ladybird-render-test-keys "a")
        (should-not ladybird--hint)
        (should (equal (mapcar (lambda (m) (alist-get 'type m))
                               (ladybird-test-sent))
                       '("hints_end")))
        ;; The key went to the buffer the window shows.
        (should (equal (with-current-buffer other (buffer-string)) "a"))
        (set-window-buffer (selected-window) buffer)))
    (setq ladybird-test-sent nil)
    (ladybird-render-test-hint-start)
    (run-hooks 'minibuffer-setup-hook)
    (should-not ladybird--hint)
    (should-not (ladybird-render-test-hint-map-active-p))
    (should (equal (mapcar (lambda (m) (alist-get 'type m)) (ladybird-test-sent))
                   '("hints_end")))))

(ert-deftest ladybird-render-test-hint-frames ()
  ;; Frames are painted while a label is typed.
  (ladybird-render-test-with-hints
    (ladybird-render-test-hint-start)
    (ladybird-render-test-keys "a")
    (setq ladybird-test-sent nil)
    (let ((canvas ladybird--canvas))
      (ladybird-test-receive conn (ladybird-test-frame 2 1 40 30 '(0 0 4 4) 3))
      (should (equal (ladybird-test-sent "frame_ack")
                     '(((type . "frame_ack") (view . 1) (seq . 2)))))
      (should (eq ladybird--canvas canvas))
      (should (= ladybird--dropped-frames 0))
      (should ladybird--hint)
      (should (equal (ladybird--hint-prefix ladybird--hint) "a")))))


;;; D3: lifecycle

(ert-deftest ladybird-render-test-replaced-and-reconnect ()
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-test-frame 1 1 4 3 nil 1 t))
    (let ((canvas ladybird--canvas))
      (ladybird-test-receive conn '((type . "replaced")))
      (should (eq (ladybird--conn-state conn) 'replaced))
      (should-not (ladybird--conn-timer conn))
      (should (string-suffix-p " [taken over]" (ladybird--header-line)))
      ;; The last frame stays, and input is dropped without a message.
      (should (eq (get-text-property 1 'display) canvas))
      (should-not (ladybird-render-test-messages
                    (ladybird--send-key '("A" 97 0))))
      (should-error (ladybird-reload) :type 'user-error)
      ;; Reconnecting takes the view over again.
      (setq ladybird-test-sent nil)
      (ladybird-reconnect)
      (ladybird-test-receive
       conn (ladybird-test-welcome '(((view . 1) (url . "mock://one")))))
      (should (= ladybird--view 1))
      (should (eq ladybird--canvas canvas))
      (should-not (ladybird-test-sent "create_view"))
      (should (= (length (ladybird--buffers conn)) 1))
      (should-not (ladybird--conn-tag)))))

(ert-deftest ladybird-render-test-focus-out ()
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 5)))
    (setq ladybird-test-sent nil)
    (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) nil)))
      (ladybird--focus-changed)
      (should (equal (ladybird-test-sent)
                     '(((type . "mouse") (view . 1) (kind . "leave")))))
      (should-not ladybird--buttons)
      (should (timerp ladybird--update-timer))
      (setq ladybird-test-sent nil)
      (ladybird-render-test-update)
      (should (equal (ladybird-test-sent "set_focus")
                     '(((type . "set_focus") (view . 1) (focused))))))
    (setq track-mouse nil)))

(ert-deftest ladybird-render-test-keep-view-on-kill ()
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
          (ladybird-keep-view-on-kill t))
      (kill-buffer second)
      (should-not (ladybird-test-sent "close_view"))
      (should-not (gethash 2 (ladybird--conn-views conn)))
      ;; The next welcome lists the view, which stays without a buffer,
      ;; hidden and without the focus.
      (ladybird--drop conn)
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive
       conn (ladybird-test-welcome '(((view . 1) (url . "mock://one"))
                                   ((view . 2) (url . "mock://2") (title . "Two")))))
      (should-not (gethash 2 (ladybird--conn-views conn)))
      (should (equal (mapcar (lambda (entry) (remq (assq 'page-id (cdr entry)) entry))
                             (ladybird--conn-kept conn))
                     '((2 (icon) (private) (owner) (opener) (view . 2) (url . "mock://2")
                          (title . "Two")))))
      (should (equal (ladybird-test-sent)
                     '(((type . "set_visibility") (view . 2) (visible))
                       ((type . "set_focus") (view . 2) (focused)))))
      (should (eq (gethash 1 (ladybird--conn-views conn)) buffer))
      (should (= (length (ladybird--buffers conn)) 1)))))


;;; Review fixes

(ert-deftest ladybird-render-test-create-request ()
  ;; The answer to `create_view' names its request, whatever the order.
  (ladybird-render-test-with-view
    (let* ((two (ladybird--make-view-buffer conn nil "mock://2"))
           (three (ladybird--make-view-buffer conn nil "mock://3"))
           (request (lambda (buffer)
                      (cdr (assq buffer (ladybird--conn-creating conn))))))
      (with-current-buffer two (ladybird--create-view))
      (with-current-buffer three (ladybird--create-view))
      (should (equal (mapcar (lambda (m) (alist-get 'request m))
                             (ladybird-test-sent "create_view"))
                     (list (funcall request two) (funcall request three))))
      ;; The later request is answered first.
      (ladybird-test-receive conn `((type . "view_created") (view . 9)
                                    (request . ,(funcall request three))
                                    (url . "mock://3") (title . "Three")))
      (should (= (buffer-local-value 'ladybird--view three) 9))
      (should-not (buffer-local-value 'ladybird--view two))
      (should (equal (mapcar #'car (ladybird--conn-creating conn)) (list two)))
      (ladybird-test-receive conn `((type . "view_created") (view . 8)
                                    (request . ,(funcall request two))))
      (should (= (buffer-local-value 'ladybird--view two) 8))
      (should-not (ladybird--conn-creating conn))
      (should (= (hash-table-count (ladybird--conn-pending conn)) 0))
      ;; The module keeps the frames of the new views.
      (should (equal (sort (mapcar #'car
                                   (plist-get (ladybird-module-stats
                                               (ladybird--conn-decoder conn))
                                              :views))
                           #'<)
                     '(1 8 9))))))

(defun ladybird-render-test-one-page-server (conn)
  "Make CONN's server one that holds one page, as one without `max_views'."
  (setf (ladybird--conn-server-info conn)
        (assq-delete-all 'max_views (copy-alist (ladybird--conn-server-info conn)))))

(defun ladybird-render-test-max-views (conn max)
  "Make CONN's server one that holds MAX pages."
  (ladybird-render-test-one-page-server conn)
  (push (cons 'max_views max) (ladybird--conn-server-info conn)))

(ert-deftest ladybird-render-test-create-refused ()
  ;; A server whose welcome has no `max_views' holds one page: a further
  ;; page is not asked for and its URL loads in the page there is.
  (ladybird-render-test-with-view
    (let ((ladybird-program "ladybird-no-such-program")
          (ladybird-hosts '(("test" . "/nonexistent/ladybird")))
          (ladybird-default-host "test"))
     (save-window-excursion
      (set-window-buffer (selected-window) buffer)
      (setq ladybird--last-buffer buffer)
      (ladybird-render-test-one-page-server conn)
      (should (= (ladybird--max-views conn) 1))
      (let ((messages (ladybird-render-test-messages
                        (should (eq (ladybird-new-buffer) buffer)))))
        (should (equal messages
                       '("ladybird: test holds one page; mock://one loaded in \
*ladybird: mock://one*"))))
      (setq ladybird-test-sent nil
            ladybird--blocked-popup "mock://popped")
      (should (eq (ladybird-open-blocked-popup) buffer))
      (should (eq (ladybird "mock://again" ladybird-test-host) buffer))
      (should (eq (ladybird-browse-url "mock://third" t) buffer))
      (should-not (ladybird-test-sent "create_view"))
      (should (equal (mapcar (lambda (m) (alist-get 'url m))
                             (ladybird-test-sent "load"))
                     '("mock://popped" "mock://again" "mock://third")))
      (should (= (length (ladybird--buffers)) 1))
      ;; A refusal of a server that holds one page loads the URL there too.
      (let ((second (ladybird--make-view-buffer conn nil "mock://2")))
        (with-current-buffer second (ladybird--create-view))
        (set-window-buffer (selected-window) second)
        (ladybird-test-receive
         conn `((type . "error")
                (request . ,(alist-get 'request (car (ladybird-test-sent "create_view"))))
                (message . "only one view is supported")))
        (should-not (buffer-live-p second))
        (should (eq (window-buffer) buffer))
        (should (equal (car (last (ladybird-test-sent "load")))
                       '((type . "load") (view . 1) (url . "mock://2")))))))))

(ert-deftest ladybird-render-test-create-refused-unnamed ()
  ;; A server that does not name the request: an error about no view
  ;; fails the buffer that has waited longest.
  (ladybird-render-test-with-view
    (ladybird-render-test-one-page-server conn)
    (let ((two (ladybird--make-view-buffer conn nil "mock://2"))
          (three (ladybird--make-view-buffer conn nil "mock://3")))
      (with-current-buffer two (ladybird--create-view))
      (with-current-buffer three (ladybird--create-view))
      ;; An error about a view is none about a create.
      (should (equal (ladybird-render-test-messages
                       (ladybird-test-receive conn '((type . "error") (view . 1)
                                                     (message . "bad URL"))))
                     '("ladybird: test: bad URL")))
      (should (buffer-live-p two))
      (ladybird-test-receive conn '((type . "error")
                                    (message . "only one view is supported")))
      (should-not (buffer-live-p two))
      (should (buffer-live-p three))
      (should (equal (car (ladybird-test-sent "load"))
                     '((type . "load") (view . 1) (url . "mock://2"))))
      (ladybird-test-receive conn '((type . "view_created") (view . 5)))
      (should (= (buffer-local-value 'ladybird--view three) 5))
      (should (= (hash-table-count (ladybird--conn-pending conn)) 0))
      ;; A view a page opened answers no request.
      (let ((four (ladybird--make-view-buffer conn nil "mock://4")))
        (with-current-buffer four (ladybird--create-view))
        (ladybird-test-receive conn '((type . "view_created") (view . 6)
                                      (opener . 1)))
        (should-not (buffer-local-value 'ladybird--view four))
        (should (buffer-live-p (gethash 6 (ladybird--conn-views conn))))))))

(ert-deftest ladybird-render-test-several-pages ()
  ;; A server that holds several pages gets a view for each new page,
  ;; until its `max_views'; then the command says so and asks for nothing.
  (ladybird-render-test-with-view
    (save-window-excursion
      (ladybird-render-test-max-views conn 3)
      (set-window-buffer (selected-window) buffer)
      (let* ((second (ladybird-new-buffer))
             (third (with-current-buffer second (ladybird-goto-url "mock://3" t))))
        (should-not (memq buffer (list second third)))
        (should (eq (window-buffer) third))
        (should (equal (mapcar (lambda (m) (alist-get 'url m))
                               (ladybird-test-sent "create_view"))
                       '("mock://one" "mock://3")))
        ;; Those still being made count.
        (should (= (ladybird--view-count conn) 3))
        (setq ladybird-test-sent nil)
        (should (equal (cadr (should-error (ladybird "mock://4" ladybird-test-host)
                                           :type 'user-error))
                       "ladybird: test has 3 pages open, the most it holds; \
close one first"))
        (with-current-buffer third
          (should-error (ladybird--follow-link "https://example.org/" t)
                        :type 'user-error))
        (should-not (ladybird-test-sent))
        (should (= (length (ladybird--buffers conn)) 3))
        ;; Each page gets its own view.
        (dolist (page (list second third))
          (ladybird-test-receive
           conn `((type . "view_created")
                  (request . ,(cdr (assq page (ladybird--conn-creating conn))))
                  (view . ,(if (eq page second) 2 3)))))
        (should (equal (mapcar (lambda (page) (buffer-local-value 'ladybird--view page))
                               (list buffer second third))
                       '(1 2 3)))
        ;; Frames go to their own views.
        (ladybird-test-receive conn (ladybird-test-frame 1 2 4 3 nil 1 t)
                               (ladybird-test-frame 1 3 4 3 nil 2 t)
                               (ladybird-test-frame 2 3 4 3 '(0 0 1 1) 3))
        (should (equal (mapcar (lambda (page)
                                 (with-current-buffer page
                                   (list ladybird--frame-count ladybird--full-frame-count)))
                               (list buffer second third))
                       '((0 0) (1 1) (2 1))))
        ;; A page closed makes room; one left on the server does not.
        (let ((ladybird-keep-view-on-kill t))
          (kill-buffer second))
        (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(2)))
        (should-error (ladybird "mock://4" ladybird-test-host) :type 'user-error)
        (kill-buffer third)
        (should (ladybird--ready-p conn))
        (should (equal (ladybird-test-sent "close_view")
                       '(((type . "close_view") (view . 3)))))
        (let ((fourth (ladybird "mock://4" ladybird-test-host)))
          (should (buffer-live-p fourth))
          ;; A refusal there is reported, and loads nothing elsewhere.
          (setq ladybird-test-sent nil)
          (should (equal (ladybird-render-test-messages
                           (ladybird-test-receive
                            conn `((type . "error")
                                   (request . ,(cdr (assq fourth
                                                          (ladybird--conn-creating conn))))
                                   (message . "only 3 views are supported"))))
                         '("ladybird: test opened no page: only 3 views are supported")))
          (should-not (buffer-live-p fourth))
          (should-not (ladybird-test-sent "load")))))))

(ert-deftest ladybird-render-test-kept-pages ()
  ;; Pages left on a connected server by killed buffers count against the
  ;; limit, keep their state, can be got back, and go when the server
  ;; closes them.
  (ladybird-render-test-with-view
    (save-window-excursion
      (set-window-buffer (selected-window) buffer)
      (ladybird-render-test-max-views conn 2)
      (let ((second (ladybird--make-view-buffer conn 2 "mock://2")))
        (with-current-buffer second
          (ladybird--apply-state '((view . 2) (url . "mock://2") (title . "Two"))))
        (let ((ladybird-keep-view-on-kill t))
          (kill-buffer second)))
      (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(2)))
      (should (equal (cadr (should-error (ladybird "mock://3" ladybird-test-host)
                                         :type 'user-error))
                     "ladybird: test has 2 pages open, the most it holds, 1 of them \
without a buffer here, which C-u M-x ladybird-attach shows; close one first"))
      ;; The server's state of the kept page is kept up to date.
      (ladybird-test-receive conn '((type . "state") (view . 2) (url . "mock://2b")
                                    (title . "Two later") (loading . :false)))
      (should (equal (alist-get 'title (cdr (assq 2 (ladybird--conn-kept conn))))
                     "Two later"))
      ;; C-c C-s offers it and gives it a buffer again.
      (should (equal (mapcar #'car (ladybird--page-candidates))
                     '("mock://one" "Two later  mock://2b")))
      (setq ladybird-test-sent nil)
      (ladybird-switch-to-page (cdr (assoc "Two later  mock://2b" (ladybird--page-candidates))))
      (let ((again (window-buffer)))
        (should (eq (gethash 2 (ladybird--conn-views conn)) again))
        (should (equal (buffer-name again) "*ladybird: Two later*"))
        (should-not (ladybird--conn-kept conn))
        ;; Shown, it is told it is visible, which brings its frame.
        (ladybird-render-test-update)
        (should (member '((type . "set_visibility") (view . 2) (visible . t))
                        (ladybird-test-sent "set_visibility")))
        (let ((ladybird-keep-view-on-kill t))
          (kill-buffer again)))
      ;; `ladybird-connect' on the open connection gives it a buffer too.
      (ladybird-connect ladybird-test-host)
      (should (gethash 2 (ladybird--conn-views conn)))
      (should-not (ladybird--conn-kept conn))
      ;; A kept page the server closes is forgotten.
      (let ((ladybird-keep-view-on-kill t))
        (kill-buffer (gethash 2 (ladybird--conn-views conn))))
      (should (ladybird--conn-kept conn))
      (ladybird-test-receive conn '((type . "view_closed") (view . 2) (reason . "closed")))
      (should-not (ladybird--conn-kept conn))
      (should (= (ladybird--view-count conn) 1)))))

(defvar ladybird-render-test-reads nil
  "The reads of `ladybird-render-test-reader', newest first.")

(defun ladybird-render-test-reader (choose)
  "Return a stand-in for `completing-read' that answers with CHOOSE.
CHOOSE gets the candidates and returns one of them.  Each read is
pushed to `ladybird-render-test-reads' as (PROMPT CANDIDATES METADATA
DEFAULT)."
  (lambda (prompt table _predicate _require _initial _history default &rest _)
    (let ((candidates (all-completions "" table)))
      (push (list prompt candidates (cdr (funcall table "" nil 'metadata)) default)
            ladybird-render-test-reads)
      (funcall choose candidates))))

(defun ladybird-render-test-run-prompt ()
  "Run the timer that opens a prompt still queued."
  (ladybird-test-run-timer
   (seq-find (lambda (timer)
               (and (eq (timer--function timer) #'ladybird--run-prompt)
                    (memq (car (timer--args timer)) ladybird--queued-prompts)))
             timer-list)))

(ert-deftest ladybird-render-test-attach ()
  ;; On a connected server the pages without a buffer are offered by
  ;; view id, look-alikes numbered, with one entry for all of them; the
  ;; page picked gets a buffer and is shown, the others stay hidden.
  (ladybird-render-test-with-view
    (save-window-excursion
      (set-window-buffer (selected-window) buffer)
      (should (eq (key-binding (kbd "C-c C-a")) #'ladybird-attach))
      (should (eq (lookup-key ladybird-command-mode-map "a") #'ladybird-attach))
      (should (equal (cadr (should-error (call-interactively #'ladybird-attach)
                                         :type 'user-error))
                     "Every page of test has a buffer"))
      (setf (ladybird--conn-kept conn)
            (list (cons 3 '((view . 3) (url . "mock://three") (title . "Three")))
                  (cons 4 '((view . 4) (url . "mock://same") (title . "Same")))
                  (cons 2 '((view . 2) (url . "mock://same") (title . "Same")))))
      (should (equal (ladybird--attach-candidates conn)
                     '(("Same  mock://same" . 2) ("Three  mock://three" . 3)
                       ("Same  mock://same <2>" . 4) ("All 3 pages" . t))))
      (let ((ladybird-render-test-reads nil))
        (cl-letf (((symbol-function 'completing-read)
                   (ladybird-render-test-reader
                    (lambda (candidates) (nth 1 candidates)))))
          (call-interactively #'ladybird-attach))
        (should (equal (mapcar (lambda (read) (seq-take read 2))
                               ladybird-render-test-reads)
                       '(("Attach page of test: "
                          ("Same  mock://same" "Three  mock://three"
                           "Same  mock://same <2>" "All 3 pages")))))
        (pcase-let ((`(,_ ,_ ,metadata ,default) (car ladybird-render-test-reads)))
          (should (eq (alist-get 'category metadata) 'ladybird-page))
          (should (equal default "Same  mock://same")))
        (let ((three (gethash 3 (ladybird--conn-views conn))))
          (should (eq (window-buffer) three))
          (should (eq ladybird--last-buffer three))
          (should (equal (buffer-name three) "*ladybird: Three*")))
        (should (equal (sort (mapcar #'car (ladybird--conn-kept conn)) #'<) '(2 4)))
        (should (= (length (ladybird--buffers conn)) 2))
        ;; All the others.
        (setq ladybird-render-test-reads nil)
        (should (equal (ladybird-render-test-messages
                         (cl-letf (((symbol-function 'completing-read)
                                    (ladybird-render-test-reader
                                     (lambda (candidates) (car (last candidates))))))
                           (call-interactively #'ladybird-attach)))
                       '("ladybird: 2 pages of test attached; C-c C-s switches")))
        (should (equal (cadr (car ladybird-render-test-reads))
                       '("Same  mock://same" "Same  mock://same <2>" "All 2 pages")))
        (should (eq (window-buffer) (gethash 2 (ladybird--conn-views conn))))
        (should (buffer-live-p (gethash 4 (ladybird--conn-views conn))))
        (should-not (ladybird--conn-kept conn))
        (should (= (length (ladybird--buffers conn)) 4)))
      ;; A single page has no entry for all.
      (setf (ladybird--conn-kept conn)
            (list (cons 5 '((view . 5) (url . "mock://five")))))
      (should (equal (ladybird--attach-candidates conn) '(("mock://five" . 5)))))))

(ert-deftest ladybird-render-test-attach-connect ()
  ;; Without a connection `ladybird-attach' connects, gives no page a
  ;; buffer, hides them and offers them; the pages not picked stay
  ;; without a buffer, also on a redial.  A plain connection shows every
  ;; page.
  (ladybird-test-with-env
    (let* ((ladybird--frame-function #'ladybird--on-frame)
           (ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--change-function #'ladybird--on-conn-change)
           (ladybird-device-pixel-ratio 1.0)
           (ladybird--last-buffer nil)
           (ladybird--queued-prompts nil)
           (ladybird-render-test-reads nil)
           (welcome (ladybird-test-welcome
                     '(((view . 1) (url . "mock://one") (title . "One"))
                       ((view . 2) (url . "mock://two") (title . "Two"))
                       ((view . 3) (url . "mock://three") (title . "Three"))))))
      (save-window-excursion
        (unwind-protect
            (cl-letf (((symbol-function 'completing-read)
                       (ladybird-render-test-reader
                        (lambda (candidates) (nth 1 candidates)))))
              (should-not (ladybird-attach ladybird-test-host))
              (let ((conn (car ladybird--conns)))
                (should-not (ladybird--ready-p conn))
                (setq ladybird-test-sent nil)
                (ladybird-test-receive conn welcome)
                (should-not (ladybird--buffers))
                (should (equal (sort (mapcar #'car (ladybird--conn-kept conn)) #'<)
                               '(1 2 3)))
                (should (equal (ladybird-test-sent)
                               (mapcan (lambda (view)
                                         `(((type . "set_visibility") (view . ,view)
                                            (visible))
                                           ((type . "set_focus") (view . ,view)
                                            (focused))))
                                       '(3 2 1))))
                (should-not ladybird-render-test-reads)
                (ladybird-render-test-prompts
                  (ladybird-render-test-run-prompt))
                (should (equal (cadr (car ladybird-render-test-reads))
                               '("One  mock://one" "Two  mock://two"
                                 "Three  mock://three" "All 3 pages")))
                (let ((two (gethash 2 (ladybird--conn-views conn))))
                  (should (equal (ladybird--buffers conn) (list two)))
                  (should (eq (window-buffer) two)))
                (should (equal (sort (mapcar #'car (ladybird--conn-kept conn)) #'<)
                               '(1 3)))
                ;; A redial gives the pages not picked no buffer.
                (ladybird--drop conn)
                (ladybird-test-run-timer (ladybird--conn-timer conn))
                (setq ladybird-test-sent nil)
                (ladybird-test-receive conn welcome)
                (should (ladybird--ready-p conn))
                (should (= (length (ladybird--buffers conn)) 1))
                (should (equal (sort (mapcar #'car (ladybird--conn-kept conn)) #'<)
                               '(1 3)))
                (should-not (ladybird-test-sent "create_view"))
                (should (equal (ladybird-test-sent "set_visibility")
                               '(((type . "set_visibility") (view . 3) (visible))
                                 ((type . "set_visibility") (view . 1) (visible)))))
                (should (= (length ladybird-render-test-reads) 1))
                ;; `ladybird-connect' gives them buffers.
                (ladybird-connect ladybird-test-host)
                (should (= (length (ladybird--buffers conn)) 3))
                (should-not (ladybird--conn-kept conn)))
              ;; A new plain connection shows every page.
              (let ((plain (ladybird-connect '("plain" (:kind unix :path "/p")))))
                (ladybird-test-receive plain welcome)
                (should (= (length (ladybird--buffers plain)) 3))
                (should-not (ladybird--conn-kept plain)))
              ;; So does `ladybird' on a new connection.
              (let* ((page (ladybird "mock://four" '("url" (:kind unix :path "/u"))))
                     (conn (buffer-local-value 'ladybird--conn page)))
                (ladybird-test-receive conn welcome)
                (should (= (length (ladybird--buffers conn)) 4))
                (should-not (ladybird--conn-kept conn)))
              ;; A server without a page to attach is only reported.
              (setq ladybird-render-test-reads nil)
              (ladybird-attach '("empty" (:kind unix :path "/e")))
              (ladybird-test-receive (car ladybird--conns) (ladybird-test-welcome))
              (should (member "ladybird: empty has no page open"
                              (ladybird-render-test-prompts
                                (ladybird-render-test-run-prompt))))
              (should-not ladybird-render-test-reads))
          (mapc #'kill-buffer (ladybird--buffers)))))))

(ert-deftest ladybird-render-test-attach-no-server ()
  ;; Nothing is started for `ladybird-attach': a server over standard
  ;; input and output that is not connected has no pages to attach, and
  ;; a socket that cannot be dialled has no server.
  (ladybird-test-with-env
    (let ((ladybird-hosts nil)
          (ladybird-default-host nil)
          (ladybird-autostart-server t)
          (ladybird-program (expand-file-name "true" "/usr/bin"))
          (socket (ladybird-default-socket)))
      (skip-unless (file-executable-p ladybird-program))
      (cl-letf (((symbol-function 'ladybird-start-server)
                 (lambda () (ert-fail "a server was started")))
                ((symbol-function 'y-or-n-p)
                 (lambda (&rest _) (ert-fail "a start was offered"))))
        (should (equal (cadr (should-error (call-interactively #'ladybird-attach)
                                           :type 'user-error))
                       (format "No server on %s" socket)))
        (should (equal (cadr (should-error (ladybird-attach '("box" (:kind local)))
                                           :type 'user-error))
                       "No server on box"))
        ;; Nor is a socket nothing listens on.
        (cl-letf (((symbol-function 'ladybird--open-process)
                   (lambda (_endpoint)
                     (signal 'file-missing '("make client process failed"
                                             "No such file or directory")))))
          (should (equal (cadr (should-error
                                (ladybird-attach '("sock" (:kind unix :path "/s")))
                                :type 'user-error))
                         "No server on sock: No such file or directory")))
        ;; A host whose socket is gone does not fall back to its other
        ;; endpoints.
        (let ((tried nil))
          (cl-letf (((symbol-function 'ladybird--open-process)
                     (lambda (endpoint)
                       (push endpoint tried)
                       (signal 'file-missing '("make client process failed"
                                               "No such file or directory")))))
            (should (equal (cadr (should-error
                                  (ladybird-attach '("work" (:kind unix :path "/w")
                                                     (:kind local)))
                                  :type 'user-error))
                           "No server on work: No such file or directory")))
          (should (equal tried '((:kind unix :path "/w")))))
        (should-not ladybird--conns)
        (should-not ladybird-test-opened)))))

(defmacro ladybird-render-test-with-attach (&rest body)
  "Run BODY in a test environment for `ladybird-attach'.
`welcome' is a welcome with the views 1, 2 and 3, titled One, Two and
Three."
  (declare (indent 0) (debug t))
  `(ladybird-test-with-env
     (let* ((ladybird--frame-function #'ladybird--on-frame)
            (ladybird--welcome-function #'ladybird--on-welcome)
            (ladybird--change-function #'ladybird--on-conn-change)
            (ladybird-device-pixel-ratio 1.0)
            (ladybird--last-buffer nil)
            (ladybird--queued-prompts nil)
            (ladybird-render-test-reads nil)
            (welcome (ladybird-test-welcome
                      '(((view . 1) (url . "mock://one") (title . "One"))
                        ((view . 2) (url . "mock://two") (title . "Two"))
                        ((view . 3) (url . "mock://three") (title . "Three"))))))
       (ignore welcome)
       (save-window-excursion
         (unwind-protect
             (progn ,@body)
           (mapc #'kill-buffer (ladybird--buffers))
           (dolist (timer timer-list)
             (when (eq (timer--function timer) #'ladybird--run-prompt)
               (cancel-timer timer))))))))

(defun ladybird-render-test-quit-reader (&rest _)
  "Stand in for `completing-read' that quits, as \\[keyboard-quit] does."
  (signal 'quit nil))

(ert-deftest ladybird-render-test-attach-name-pages ()
  ;; A page that looks like a string in use is numbered.
  (should (equal (ladybird--name-pages '((1 "" "All 2 pages") (2 "" "All 2 pages"))
                                       '(("All 2 pages" . t)))
                 '(("All 2 pages <2>" . 1) ("All 2 pages <3>" . 2)))))

(ert-deftest ladybird-render-test-attach-quit ()
  ;; A quit in the picker of a connection opened for the attach closes
  ;; it; one that had page buffers before stays.  So does nothing to
  ;; attach.
  (ladybird-render-test-with-attach
    (cl-letf (((symbol-function 'completing-read) #'ladybird-render-test-quit-reader))
      (ladybird-attach ladybird-test-host)
      (let* ((conn (car ladybird--conns))
             (process (ladybird--conn-process conn)))
        (ladybird-test-receive conn welcome)
        (ladybird-render-test-prompts
          (ladybird-render-test-run-prompt))
        (should-not (ladybird--buffers))
        (should-not (memq conn ladybird--conns))
        (should-not (process-live-p process))))
    (ladybird-attach '("empty" (:kind unix :path "/e")))
    (let ((conn (car ladybird--conns)))
      (ladybird-test-receive conn (ladybird-test-welcome))
      (ladybird-render-test-prompts
        (ladybird-render-test-run-prompt))
      (should-not (memq conn ladybird--conns))))
  (ladybird-render-test-with-view
    (setf (ladybird--conn-kept conn)
          (list (cons 2 '((view . 2) (url . "mock://two")))))
    (cl-letf (((symbol-function 'completing-read) #'ladybird-render-test-quit-reader))
      (should (eq (condition-case nil
                      (call-interactively #'ladybird-attach)
                    (quit 'quit))
                  'quit)))
    (should (ladybird--ready-p conn))
    (should (memq conn ladybird--conns))
    (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(2)))))

(ert-deftest ladybird-render-test-attach-dropped ()
  ;; A picker waiting to be opened goes when its connection closes for
  ;; good or is taken over, and opens no read; on a connection lost
  ;; meanwhile it says so.
  (ladybird-render-test-with-attach
    (cl-letf (((symbol-function 'completing-read)
               (ladybird-render-test-reader #'car)))
      (ladybird-attach ladybird-test-host)
      (let ((conn (car ladybird--conns)))
        (ladybird-test-receive conn welcome)
        (should (= (length ladybird--queued-prompts) 1))
        (ladybird--disconnect conn)
        (should-not ladybird--queued-prompts))
      (ladybird-attach ladybird-test-host)
      (let ((conn (car ladybird--conns)))
        (ladybird-test-receive conn welcome)
        (should (= (length ladybird--queued-prompts) 1))
        (ladybird-test-receive conn '((type . "replaced")))
        (should (eq (ladybird--conn-state conn) 'replaced))
        (should-not ladybird--queued-prompts)
        (ladybird--disconnect conn))
      (ladybird-attach ladybird-test-host)
      (let ((conn (car ladybird--conns)))
        (ladybird-test-receive conn welcome)
        (ladybird--drop conn)
        (should (member "ladybird: test is not connected"
                        (ladybird-render-test-prompts
                          (ladybird-render-test-run-prompt))))
        (should-not (memq conn ladybird--conns)))
      (should-not ladybird-render-test-reads))))

(ert-deftest ladybird-render-test-attach-with-connect ()
  ;; A second attach while the first waits opens no second picker; a
  ;; plain connection asked for meanwhile shows every page, and the
  ;; picker then has nothing to offer.
  (ladybird-render-test-with-attach
    (cl-letf (((symbol-function 'completing-read)
               (ladybird-render-test-reader #'car)))
      (ladybird-attach ladybird-test-host)
      (let ((conn (car ladybird--conns)))
        (should (equal (ladybird-render-test-messages
                         (ladybird-attach ladybird-test-host))
                       '("ladybird: connecting to test; its pages are offered then")))
        (should (equal (ladybird--conn-on-ready conn) (list #'ladybird--attach-offer)))
        (ladybird-connect ladybird-test-host)
        (ladybird-test-receive conn welcome)
        (should (= (length (ladybird--buffers conn)) 3))
        (should-not (ladybird--conn-kept conn))
        (should (= (length ladybird--queued-prompts) 1))
        (should (member "ladybird: Every page of test has a buffer"
                        (ladybird-render-test-prompts
                          (ladybird-render-test-run-prompt))))
        (should-not ladybird-render-test-reads)
        (should (ladybird--ready-p conn))))))

(ert-deftest ladybird-render-test-attach-closing ()
  ;; A connection dialled again for an attach with pages to close and no
  ;; buffer left closes them and does not linger under the picker.
  (ladybird-render-test-with-attach
    (ladybird-connect ladybird-test-host)
    (let ((conn (car ladybird--conns)))
      (ladybird-test-receive conn welcome)
      (ladybird--drop conn)
      (let ((ladybird-keep-view-on-kill t))
        (kill-buffer (gethash 3 (ladybird--conn-views conn)))
        (kill-buffer (gethash 2 (ladybird--conn-views conn))))
      (kill-buffer (gethash 1 (ladybird--conn-views conn)))
      (should (equal (ladybird--conn-closing conn) '(1)))
      (cl-letf (((symbol-function 'completing-read)
                 (ladybird-render-test-reader #'car)))
        (ladybird-attach ladybird-test-host)
        (should (eq (car ladybird--conns) conn))
        (setq ladybird-test-sent nil)
        (ladybird-test-receive conn welcome)
        (should (equal (ladybird-test-sent "close_view")
                       '(((type . "close_view") (view . 1)))))
        (should-not (ladybird--conn-lingering conn))
        (ladybird-render-test-prompts
          (ladybird-render-test-run-prompt))
        (should (equal (cadr (car ladybird-render-test-reads))
                       '("Two  mock://two" "Three  mock://three" "All 2 pages")))
        (should (memq conn ladybird--conns))
        (should (equal (mapcar (lambda (buffer) (buffer-local-value 'ladybird--view buffer))
                               (ladybird--buffers conn))
                       '(2)))))))

(ert-deftest ladybird-render-test-attach-lingering ()
  ;; A connection that lingers without a page buffer does not close
  ;; while the picker is open.
  (ladybird-render-test-with-attach
    (let ((conn (ladybird-connect ladybird-test-host))
          (ran nil))
      (ladybird-test-receive conn (ladybird-test-welcome))
      (setf (ladybird--conn-kept conn)
            (list (cons 2 '((view . 2) (url . "mock://two")))
                  (cons 3 '((view . 3) (url . "mock://three")))))
      (ladybird--linger conn)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   ;; More than a second passes.
                   (when (timerp (ladybird--conn-lingering conn))
                     (setq ran t)
                     (ladybird-test-run-timer (ladybird--conn-lingering conn)))
                   "mock://two")))
        (ladybird-attach ladybird-test-host))
      (should-not ran)
      (should (memq conn ladybird--conns))
      (should (equal (mapcar (lambda (buffer) (buffer-local-value 'ladybird--view buffer))
                             (ladybird--buffers conn))
                     '(2))))))

(ert-deftest ladybird-render-test-attach-lost-while-reading ()
  ;; A connection lost while the picker is open gets no buffer.
  (ladybird-render-test-with-attach
    (ladybird-attach ladybird-test-host)
    (let ((conn (car ladybird--conns)))
      (ladybird-test-receive conn welcome)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   (ladybird--drop conn)
                   "Two  mock://two")))
        (should (member "ladybird: test is not connected"
                        (ladybird-render-test-prompts
                          (ladybird-render-test-run-prompt)))))
      (should-not (ladybird--buffers))
      (should-not (memq conn ladybird--conns)))))

(ert-deftest ladybird-render-test-attach-quit-while-connecting ()
  ;; A quit in the picker leaves a connection that `ladybird-connect'
  ;; dials meanwhile, which then shows every page.
  (ladybird-render-test-with-attach
    (ladybird-attach ladybird-test-host)
    (let ((conn (car ladybird--conns)))
      (ladybird-test-receive conn welcome)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   (ladybird--drop conn)
                   (ladybird-connect ladybird-test-host)
                   (signal 'quit nil))))
        (ladybird-render-test-prompts
          (ladybird-render-test-run-prompt)))
      (should (memq conn ladybird--conns))
      (should (process-live-p (ladybird--conn-process conn)))
      (ladybird-test-receive conn welcome)
      (should (= (length (ladybird--buffers conn)) 3)))))

(ert-deftest ladybird-render-test-attach-stale ()
  ;; A page that got a buffer while the picker was open shows that
  ;; buffer; a string that names no page is refused.
  (ladybird-render-test-with-view
    (save-window-excursion
      (set-window-buffer (selected-window) buffer)
      (setf (ladybird--conn-kept conn)
            (list (cons 2 '((view . 2) (url . "mock://two")))
                  (cons 3 '((view . 3) (url . "mock://three")))))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   (ladybird--restore-kept conn 2)
                   "mock://two")))
        (call-interactively #'ladybird-attach))
      (should (eq (window-buffer) (gethash 2 (ladybird--conn-views conn))))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "bogus")))
        (should (equal (cadr (should-error (call-interactively #'ladybird-attach)
                                           :type 'user-error))
                       "No such page")))
      (should (equal (mapcar #'car (ladybird--conn-kept conn)) '(3))))))

(ert-deftest ladybird-render-test-clean-page-strings ()
  ;; Page strings lose control and bidi override characters wherever
  ;; they are shown; a long title does not push the URL out of a candidate.
  (ladybird-render-test-with-view
    (let ((evil (concat "Pay‮" "lmth.exe‬" "\n\ttail\a⁦x⁩")))
      (should (equal (ladybird--clean evil) "Paylmth.exe  tailx"))
      (ladybird--apply-state `((url . "https://example.org/‮abc") (title . ,evil)))
      (should (equal (buffer-name) "*ladybird: Paylmth.exe  tailx*"))
      (should (string-match-p "https://example.org/abc — Paylmth.exe tailx"
                              (substring-no-properties (ladybird--header-line))))
      (should-not (string-match-p "[‮\n\a]" (ladybird--echo-line evil)))
      (should (equal (ladybird--page-name conn `((origin . ,evil))) "Paylmth.exe  tailx"))
      ;; Candidates: the title is cut, the URL kept, look-alikes numbered.
      (let ((long (make-string 200 ?T))
            (second (ladybird--make-view-buffer conn 2 "mock://2")))
        (ladybird--apply-state `((url . "https://example.org/one") (title . ,long)))
        (with-current-buffer second
          (ladybird--apply-state `((url . "https://example.org/two") (title . ,long))))
        (let ((names (mapcar #'car (ladybird--page-candidates))))
          (should (= (length names) 2))
          (dolist (name names)
            (should (< (string-width name) 90)))
          (should (seq-find (lambda (name) (string-suffix-p "https://example.org/one" name))
                            names))
          (should (seq-find (lambda (name) (string-suffix-p "https://example.org/two" name))
                            names)))))))

(defun ladybird-render-test-opened (conn view &optional opener)
  "Make CONN receive the `view_created' of VIEW, which OPENER's page opened.
OPENER defaults to view 1.  Return the messages shown."
  (ladybird-render-test-messages
    (ladybird-test-receive conn `((type . "view_created") (view . ,view)
                                  (opener . ,(or opener 1)) (url . "about:blank")
                                  (title . "") (width . 40) (height . 30) (dpr . 1.0)))))

(defun ladybird-render-test-annotation (name)
  "Return the annotation `ladybird-switch-to-page' gives the page NAME."
  (let (annotation)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq annotation
                       (funcall (alist-get 'annotation-function
                                           (cdr (funcall table "" nil 'metadata)))
                                name))
                 name)))
      (call-interactively #'ladybird-switch-to-page))
    annotation))

(ert-deftest ladybird-render-test-page-opened ()
  ;; A page that a page opens gets a buffer in the background: no window
  ;; shows it or is selected for it, the server learns at once that it is
  ;; hidden, and the message names the opener and the way there.
  (ladybird-render-test-with-view
    (save-window-excursion
      (delete-other-windows)
      (set-window-buffer (selected-window) buffer)
      (ladybird-render-test-max-views conn 8)
      (let ((window (selected-window)))
        (should (equal (ladybird-render-test-opened conn 4)
                       '("ladybird: *ladybird: mock://one* opened a page in the \
background; C-c C-s switches to it")))
        (let ((popup (gethash 4 (ladybird--conn-views conn))))
          (should (buffer-live-p popup))
          (should (eq (buffer-local-value 'ladybird--conn popup) conn))
          (should (equal (buffer-local-value 'ladybird--host popup) ladybird--host))
          (should (eq (selected-window) window))
          (should (equal (window-list) (list window)))
          (should (eq (window-buffer window) buffer))
          (should-not (get-buffer-window popup t))
          (should (equal (ladybird-test-sent)
                         '(((type . "set_visibility") (view . 4) (visible))
                           ((type . "set_focus") (view . 4) (focused)))))
          ;; Its state and frame go to its buffer.
          (ladybird-test-receive conn '((type . "state") (view . 4) (url . "mock://popped")
                                        (title . "Popped") (loading . :false))
                                 (ladybird-test-frame 1 4 40 30 nil 0 t))
          (should (equal (buffer-name popup) "*ladybird: Popped*"))
          (should (= (buffer-local-value 'ladybird--frame-count popup) 1))
          ;; C-c C-s says which page opened it.
          (should (equal (ladybird-render-test-annotation "Popped  mock://popped")
                         "  opened by *ladybird: mock://one*"))
          (should (eq (window-buffer window) popup))
          (should (equal (ladybird-render-test-annotation "mock://one") ""))
          (should (eq (window-buffer window) buffer))
          ;; Many in a row: still no window, no selection, one line each.
          (setq ladybird-test-sent nil)
          (let ((messages (apply #'append
                                 (mapcar (lambda (view) (ladybird-render-test-opened conn view))
                                         '(5 6 7 8)))))
            (should (= (length messages) 4))
            (should-not (seq-find (lambda (m) (string-search "\n" m)) messages)))
          (should (equal (window-list) (list window)))
          (should (eq (window-buffer window) buffer))
          (should (eq (selected-window) window))
          (should (= (length (ladybird-test-sent "set_visibility")) 4))
          (should-not (ladybird-test-sent "set_viewport"))
          (should (= (ladybird--view-count conn) 6))
          ;; The page closing its window kills its buffer.
          (should (equal (ladybird-render-test-messages
                           (ladybird-test-receive conn '((type . "view_closed") (view . 4)
                                                         (reason . "closed"))))
                         '("ladybird: *ladybird: Popped* was closed by its page")))
          (should-not (buffer-live-p popup))
          (should-not (ladybird-test-sent "close_view"))
          ;; The user's kill closes the view as for any page.
          (kill-buffer (gethash 5 (ladybird--conn-views conn)))
          (should (equal (ladybird-test-sent "close_view")
                         '(((type . "close_view") (view . 5))))))))))

(ert-deftest ladybird-render-test-page-opened-shown ()
  ;; A rule of `display-buffer-alist' on the category shows such a page;
  ;; its window is not selected.  When the page closes itself the window
  ;; made for it goes, and the window the user selected meanwhile stays
  ;; selected.
  (ladybird-render-test-with-view
    (save-window-excursion
      (delete-other-windows)
      (set-window-buffer (selected-window) buffer)
      (let* ((window (selected-window))
             (display-buffer-alist '(((category . ladybird-popup)
                                      (display-buffer-pop-up-window))))
             other)
        (should (equal (ladybird-render-test-opened conn 4)
                       '("ladybird: *ladybird: mock://one* opened a page")))
        (let ((popup (gethash 4 (ladybird--conn-views conn))))
          (should (get-buffer-window popup))
          (should (eq (selected-window) window))
          (should (equal (mapcar (lambda (m) (alist-get 'type m)) (ladybird-test-sent))
                         '("set_viewport" "set_visibility" "set_focus")))
          (should (equal (ladybird-test-sent "set_visibility")
                         '(((type . "set_visibility") (view . 4) (visible . t)))))
          (setq other (split-window window))
          (set-window-buffer other (get-buffer-create " *ladybird-test-other*"))
          (select-window other)
          (ladybird-test-receive conn '((type . "view_closed") (view . 4)
                                        (reason . "closed")))
          (should-not (buffer-live-p popup))
          (should (eq (selected-window) other))
          (should (= (length (window-list)) 2))
          (should (window-live-p window))
          (should (eq (window-buffer window) buffer)))))))

(ert-deftest ladybird-render-test-closed-keeps-selection ()
  ;; A page shown in a window the user left closes itself: that window
  ;; shows what it showed before and the selection stays where it is.
  (ladybird-render-test-with-view
    (save-window-excursion
      (delete-other-windows)
      (let ((window (selected-window))
            (before (get-buffer-create " *ladybird-test-before*"))
            other)
        (set-window-buffer window before)
        (pop-to-buffer-same-window buffer)
        (setq other (split-window-right))
        (set-window-buffer other (get-buffer-create " *ladybird-test-other*"))
        (select-window other)
        (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                      (reason . "closed")))
        (should-not (buffer-live-p buffer))
        (should (eq (selected-window) other))
        (should (eq (window-buffer window) before))))))

(ert-deftest ladybird-render-test-display-error ()
  ;; A rule whose action fails still leaves the server told the page is
  ;; hidden.
  (ladybird-render-test-with-view
    (save-window-excursion
      (let ((display-buffer-alist `(((category . ladybird-popup)
                                     ,(lambda (&rest _) (error "Boom"))))))
        (ladybird-render-test-opened conn 4)
        (should (buffer-live-p (gethash 4 (ladybird--conn-views conn))))
        (should (equal (ladybird-test-sent "set_visibility")
                       '(((type . "set_visibility") (view . 4) (visible)))))))))

(ert-deftest ladybird-render-test-opened-download ()
  ;; A window whose first navigation is a download: the server's error
  ;; about it is the last word, the window goes without a message.
  (ladybird-render-test-with-view
    (let ((messages (ladybird-render-test-messages
                      (ladybird-render-test-opened conn 4)
                      (ladybird-test-receive
                       conn '((type . "state") (view . 4) (url . "about:blank")
                              (title . "") (loading . t))
                       '((type . "error") (view . 4)
                         (message . "download blocked: file.bin"))
                       '((type . "view_closed") (view . 4) (reason . "closed"))))))
      (should (equal (car (last messages)) "ladybird: test: download blocked: file.bin"))
      (should-not (gethash 4 (ladybird--conn-views conn)))
      (should-not (seq-find (lambda (b) (eql (buffer-local-value 'ladybird--view b) 4))
                            (ladybird--buffers)))
      (should-not (ladybird-test-sent "close_view")))))

(ert-deftest ladybird-render-test-one-page-background ()
  ;; On a server that holds one page, a new page in the background loads
  ;; in that page without showing it.
  (ladybird-render-test-with-view
    (save-window-excursion
      (ladybird-render-test-one-page-server conn)
      (with-temp-buffer
        (set-window-buffer (selected-window) (current-buffer))
        (let ((ladybird-new-page-display 'background))
          (should (eq (ladybird "mock://bg" ladybird-test-host) buffer)))
        (should (eq (window-buffer) (current-buffer)))
        (should-not (get-buffer-window buffer t))
        (should (equal (car (ladybird-test-sent "load"))
                       '((type . "load") (view . 1) (url . "mock://bg"))))))))

(ert-deftest ladybird-render-test-hint-refusal-message ()
  ;; A label typed ahead that opens a page the server has no room for is
  ;; refused with a message, not a timer error.
  (ladybird-render-test-with-hints
    (ladybird-render-test-max-views conn 2)
    (puthash 9 (ladybird--make-view-buffer conn 9 "mock://9") (ladybird--conn-views conn))
    (setq ladybird--state '((url . "https://example.org/")))
    (ladybird-render-test-keys "C-u C-c C-o a a")
    (ladybird-test-receive conn (ladybird-render-test-hints-list))
    (let ((messages (ladybird-render-test-messages (ladybird-render-test-take-up))))
      (should (member "ladybird: test has 2 pages open, the most it holds; close one first"
                      messages)))))

(ert-deftest ladybird-render-test-viewport-refused ()
  ;; A server that refuses a viewport, as one over its area cap does,
  ;; leaves the page as it was.
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (let ((canvas ladybird--canvas))
      (should (equal (ladybird-render-test-messages
                       (ladybird-test-receive conn '((type . "error") (view . 1)
                                                     (message . "viewport area over the cap"))))
                     '("ladybird: test: viewport area over the cap")))
      (should (eq ladybird--canvas canvas))
      (should (ladybird--ready-p conn))
      (ladybird-test-receive conn (ladybird-test-frame 2 1 40 30 '(0 0 2 2) 1))
      (should (= ladybird--frame-count 2)))))

(ert-deftest ladybird-render-test-frame-visibility-events ()
  ;; Iconifying a frame or showing it again schedules an update, and
  ;; runs what the event ran before.
  (ladybird-render-test-with-view
    (let ((special-event-map (copy-keymap special-event-map))
          (ladybird--special-events nil)
          (ran nil))
      (define-key special-event-map [iconify-frame] (lambda (_e) (interactive "e") (setq ran t)))
      (ladybird--follow-frame-visibility)
      (should (eq (lookup-key special-event-map [iconify-frame])
                  #'ladybird--frame-visibility-changed))
      (should (eq (lookup-key special-event-map [make-frame-visible])
                  #'ladybird--frame-visibility-changed))
      (cancel-timer ladybird--update-timer)
      (setq ladybird--update-timer nil)
      (ladybird--frame-visibility-changed (list 'iconify-frame (selected-frame)))
      (should (timerp ladybird--update-timer))
      (should ran))))

(ert-deftest ladybird-render-test-unload ()
  ;; `unload-feature' takes everything ladybird put outside its buffers.
  (skip-unless (executable-find (expand-file-name invocation-name invocation-directory)))
  (let* ((dir (file-name-directory (locate-library "ladybird")))
         (test-dir (file-name-directory (locate-library "ladybird-fake-module")))
         (output
          (with-temp-buffer
            (call-process
             (expand-file-name invocation-name invocation-directory) nil t nil
             "--batch" "-Q" "-L" dir "-L" test-dir
             "--eval"
             (prin1-to-string
              '(progn
                 (require 'ladybird-fake-module)
                 (require 'ladybird)
                 (with-current-buffer (get-buffer-create "page")
                   (ladybird-mode))
                 (setq ladybird--hint 'x)
                 (add-to-list 'emulation-mode-map-alists 'ladybird--hint-map-alist)
                 (setq ladybird--hint nil)
                 (ladybird--schedule-update)
                 (ladybird--later #'ignore)
                 (unload-feature 'ladybird t)
                 (let ((left nil))
                   (dolist (hook '(post-command-hook window-buffer-change-functions
                                   delete-frame-functions pre-command-hook
                                   minibuffer-setup-hook))
                     (dolist (f (default-value hook))
                       (when (and (symbolp f) (string-prefix-p "ladybird" (symbol-name f)))
                         (push (list hook f) left))))
                   (when (memq 'ladybird--hint-map-alist emulation-mode-map-alists)
                     (push 'emulation left))
                   (when ladybird--queued-prompts
                     (push 'queued-prompts left))
                   (when (eq (lookup-key special-event-map [iconify-frame])
                             'ladybird--frame-visibility-changed)
                     (push 'special-event-map left))
                   (dolist (timer timer-list)
                     (when (and (symbolp (timer--function timer))
                                (string-prefix-p "ladybird"
                                                 (symbol-name (timer--function timer))))
                       (push 'timer left)))
                   (princ (format "LEFT %S" left))))))
            (buffer-string))))
    (should (string-match-p "LEFT nil" output))))

(ert-deftest ladybird-render-test-unload-in-prompt ()
  ;; Neither ladybird nor ladybird-conn is unloaded while one of their
  ;; prompts is open; afterwards they are.
  (skip-unless (executable-find (expand-file-name invocation-name invocation-directory)))
  (let* ((dir (file-name-directory (locate-library "ladybird")))
         (test-dir (file-name-directory (locate-library "ladybird-fake-module")))
         (output
          (with-temp-buffer
            (call-process
             (expand-file-name invocation-name invocation-directory) nil t nil
             "--batch" "-Q" "-L" dir "-L" test-dir
             "--eval"
             (prin1-to-string
              '(progn
                 (require 'ladybird-fake-module)
                 (require 'ladybird)
                 (let ((refused nil))
                   (ladybird--call-prompt
                    (lambda ()
                      (dolist (feature '(ladybird ladybird-conn))
                        (condition-case err
                            (unload-feature feature t)
                          (user-error (push (cadr err) refused))))
                      (ladybird--note-answer '(x)))
                    nil '(x))
                   (princ (format "REFUSED %S LOADED %S\n" (nreverse refused)
                                  (list (featurep 'ladybird)
                                        (featurep 'ladybird-conn))))
                   (unload-feature 'ladybird t)
                   (unload-feature 'ladybird-conn t)
                   (princ (format "AFTER %S\n" (list (featurep 'ladybird)
                                                     (featurep 'ladybird-conn))))))))
            (buffer-string))))
    (should (string-match-p (regexp-quote "REFUSED (\"Cannot unload ladybird while \
one of its prompts is open\" \"Cannot unload ladybird-conn while one of its prompts \
is open\") LOADED (t t)") output))
    (should (string-match-p (regexp-quote "AFTER (nil nil)") output))))

(ert-deftest ladybird-render-test-new-page-display ()
  ;; Where a new page appears.
  (ladybird-render-test-with-view
    (save-window-excursion
      (delete-other-windows)
      (set-window-buffer (selected-window) buffer)
      (setq ladybird--last-buffer buffer)
      (let ((ladybird-new-page-display 'selected-window)
            (page (ladybird-new-buffer)))
        (should (eq (window-buffer) page))
        (should (eq ladybird--last-buffer page))
        (should (= (length (window-list)) 1)))
      (set-window-buffer (selected-window) buffer)
      (let* ((ladybird-new-page-display 'other-window)
             (page (ladybird-new-buffer)))
        (should (eq (window-buffer) page))
        (should (= (length (window-list)) 2))
        (should (memq buffer (mapcar #'window-buffer (window-list)))))
      (delete-other-windows)
      (set-window-buffer (selected-window) buffer)
      (setq ladybird--last-buffer buffer)
      (let* ((ladybird-new-page-display 'background)
             (messages nil)
             (page nil))
        (setq messages (ladybird-render-test-messages
                         (setq page (ladybird-new-buffer))))
        (should (buffer-live-p page))
        (should (eq (window-buffer) buffer))
        (should-not (get-buffer-window page t))
        (should (eq ladybird--last-buffer buffer))
        (should (equal messages
                       (list (format "ladybird: %s opens in the background"
                                     (buffer-name page)))))
        ;; It still asked for a view, with the size of the selected window.
        (should (equal (alist-get 'url (car (last (ladybird-test-sent "create_view"))))
                       "mock://one")))
      ;; A rule of `display-buffer-alist' comes first.
      (let* ((ladybird-new-page-display 'selected-window)
             (display-buffer-alist
              '(("\\*ladybird" (display-buffer-pop-up-window)
                 (inhibit-same-window . t))))
             (page (ladybird-new-buffer)))
        (should (get-buffer-window page))
        (should (eq (window-buffer (frame-first-window)) buffer))))))

(ert-deftest ladybird-render-test-visibility-per-page ()
  ;; Each view hears whether a window shows its buffer.
  (ladybird-render-test-with-view
    (save-window-excursion
      (delete-other-windows)
      (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
            (visible (lambda ()
                       (mapcar (lambda (m) (list (alist-get 'view m)
                                                 (alist-get 'visible m)))
                               (ladybird-test-sent "set_visibility")))))
        (set-window-buffer (selected-window) buffer)
        (setq ladybird-test-sent nil)
        (ladybird-render-test-update)
        (should (equal (sort (funcall visible) (lambda (a b) (< (car a) (car b))))
                       '((1 t) (2 nil))))
        ;; The global hook schedules an update when a window changes.
        (should (memq #'ladybird--window-buffer-changed
                      (default-value 'window-buffer-change-functions)))
        (setq ladybird-test-sent nil)
        (set-window-buffer (selected-window) second)
        (ladybird-render-test-update)
        (should (equal (sort (funcall visible) (lambda (a b) (< (car a) (car b))))
                       '((1 nil) (2 t))))
        ;; Two windows on one buffer: still one visible view, told once.
        (setq ladybird-test-sent nil)
        (set-window-buffer (split-window) second)
        (ladybird-render-test-update)
        (should-not (funcall visible))
        ;; A buffer in no window at all is hidden; shown again, visible.
        (with-temp-buffer
          (dolist (window (window-list))
            (set-window-buffer window (current-buffer)))
          (ladybird-render-test-update)
          (should (equal (funcall visible) '((2 nil)))))
        (setq ladybird-test-sent nil)
        (delete-other-windows)
        (set-window-buffer (selected-window) buffer)
        (ladybird-render-test-update)
        (should (equal (funcall visible) '((1 t))))))))

(ert-deftest ladybird-render-test-reattach-pages ()
  ;; Connecting to a server with several pages gives each a buffer and
  ;; shows the one used last, else the first.
  (ladybird-test-with-env
    (let ((ladybird--frame-function #'ladybird--on-frame)
          (ladybird--welcome-function #'ladybird--on-welcome)
          (ladybird--change-function #'ladybird--on-conn-change)
          (ladybird--viewport-function #'ladybird--hello-viewport)
          (ladybird-device-pixel-ratio 1.0)
          (ladybird--last-buffer nil)
          (ladybird--update-timer nil)
          (views '(((view . 3) (url . "mock://c") (title . "C"))
                   ((view . 1) (url . "mock://a") (title . "A"))
                   ((view . 2) (url . "mock://b") (title . "B")))))
      (unwind-protect
          (save-window-excursion
            (ladybird-connect ladybird-test-host)
            (let* ((conn (car ladybird--conns))
                   (messages (ladybird-render-test-messages
                               (ladybird-test-receive conn (ladybird-test-welcome views)))))
              (should (= (length (ladybird--buffers conn)) 3))
              (should (equal (buffer-local-value 'ladybird--view (window-buffer)) 1))
              ;; Each view is told its visibility once, the shown one visible.
              (setq ladybird-test-sent nil)
              (ladybird-render-test-update)
              (should (equal (sort (mapcar (lambda (m) (list (alist-get 'view m)
                                                             (alist-get 'visible m)))
                                           (ladybird-test-sent "set_visibility"))
                                   (lambda (a b) (< (car a) (car b))))
                             '((1 t) (2 nil) (3 nil))))
              (should (equal messages
                             '("ladybird: 3 pages found on test"
                               "ladybird: 3 pages on test; C-c C-s switches")))
              ;; Each buffer has its page's state.
              (should (equal (sort (mapcar (lambda (b) (buffer-local-value 'ladybird--state b))
                                           (ladybird--buffers conn))
                                   (lambda (a b) (< (alist-get 'view a) (alist-get 'view b))))
                             (sort (copy-sequence views)
                                   (lambda (a b) (< (alist-get 'view a) (alist-get 'view b))))))
              ;; Again, with the page of view 2 used last.
              (setq ladybird--last-buffer (gethash 2 (ladybird--conn-views conn)))
              (ladybird--drop conn)
              (ladybird-test-run-timer (ladybird--conn-timer conn))
              (ladybird-connect ladybird-test-host)
              (ladybird-test-receive conn (ladybird-test-welcome views))
              (should (= (length (ladybird--buffers conn)) 3))
              (should (equal (buffer-local-value 'ladybird--view (window-buffer)) 2))))
        (mapc #'kill-buffer (ladybird--buffers))
        (when (timerp ladybird--update-timer)
          (cancel-timer ladybird--update-timer))))))

(ert-deftest ladybird-render-test-last-page-on-socket ()
  ;; The last page of a socket server closed: the server keeps running.
  (ladybird-render-test-with-view
    (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
      (let ((second (ladybird--make-view-buffer conn 2 "mock://2")))
        (should-not (ladybird-render-test-messages (kill-buffer second)))
        (should (ladybird--ready-p conn))
        (should (equal (ladybird-render-test-messages
                         (let ((ladybird-keep-view-on-kill t))
                           (kill-buffer buffer)))
                       '("ladybird: no page is open here on test; its server keeps \
running with 1 page, which C-u M-x ladybird-attach shows"))))))
  (ladybird-render-test-with-view
    (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
      (should (equal (ladybird-render-test-messages (kill-buffer buffer))
                     '("ladybird: no page is open here on test; its server keeps \
running until it is stopped where it runs"))))))

(ert-deftest ladybird-render-test-last-page-on-ssh-socket ()
  ;; A socket reached by ssh is treated like any other socket.
  (ladybird-render-test-with-view
    (setf (ladybird--conn-dialed conn) '(:kind ssh :host "h" :path "/s"))
    (should (equal (ladybird-render-test-messages (kill-buffer buffer))
                   '("ladybird: no page is open here on test; its server keeps \
running until it is stopped where it runs")))
    (should (process-live-p (ladybird--conn-process conn)))
    (should (timerp (ladybird--conn-lingering conn))))
  (ladybird-test-with-env
    (let ((conn (ladybird-test-connect '("a" (:kind ssh :host "h" :path "/s")))))
      (ladybird--attach-end conn)
      (should (memq conn ladybird--conns))
      (should (timerp (ladybird--conn-lingering conn))))
    (let ((conn (ladybird-test-connect '("b" (:kind ssh :host "h")))))
      (ladybird--attach-end conn)
      (should-not (memq conn ladybird--conns)))))

(ert-deftest ladybird-render-test-switch-to-page ()
  ;; C-c C-s reads a page by its title and URL.
  (ladybird-render-test-with-view
    (save-window-excursion
      (set-window-buffer (selected-window) buffer)
      (should (eq (key-binding (kbd "C-c C-s")) #'ladybird-switch-to-page))
      (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
            (third (ladybird--make-view-buffer conn 3 "mock://3"))
            (asked nil))
        (with-current-buffer second
          (ladybird--apply-state '((url . "mock://2") (title . "Second"))))
        (with-current-buffer third
          (ladybird--apply-state '((url . "mock://3") (title . "Second"))))
        (should (equal (mapcar #'car (ladybird--page-candidates))
                       '("Second  mock://2" "Second  mock://3" "mock://one")))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt table &rest args)
                     (setq asked (list prompt (all-completions "" table)
                                       (completion-metadata-get
                                        (funcall table "" nil 'metadata)
                                        'annotation-function)
                                       (nth 4 args)
                                       (completion-metadata-get
                                        (funcall table "" nil 'metadata)
                                        'category)
                                       ;; A part of a URL completes.
                                       (completion-all-completions
                                        "mock://3" table nil 8
                                        (completion-metadata
                                         "" table nil))))
                     "Second  mock://3")))
          (call-interactively #'ladybird-switch-to-page))
        (should (eq (window-buffer) third))
        (should (eq ladybird--last-buffer third))
        (should (equal (take 2 asked)
                       '("Page: " ("Second  mock://2" "Second  mock://3" "mock://one"))))
        ;; One server: no host annotation; the default is the first.
        (should-not (nth 2 asked))
        (should (equal (nth 3 asked) "Second  mock://2"))
        (should (eq (nth 4 asked) 'ladybird-page))
        (should (member "Second  mock://3" (nth 5 asked)))
        ;; Several servers: each page says its host.
        (let* ((other (ladybird-test-connect '("elsewhere" (:kind unix :path "/x"))))
               (page (ladybird--make-view-buffer other 1 "mock://far")))
          (ignore page)
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt table &rest _)
                       (setq asked (funcall (completion-metadata-get
                                             (funcall table "" nil 'metadata)
                                             'annotation-function)
                                            "mock://far"))
                       "mock://far")))
            (call-interactively #'ladybird-switch-to-page))
          (should (equal asked "  [elsewhere]")))))))

(ert-deftest ladybird-render-test-create-refused-first ()
  ;; The only buffer of a connection gets no view: it is killed with a
  ;; message instead of staying at \"opening\".
  (ladybird-test-with-env
    (let* ((ladybird--welcome-function #'ladybird--on-welcome)
           (ladybird--change-function #'ladybird--on-conn-change)
           (ladybird-device-pixel-ratio 1.0)
           (ladybird-program "ladybird-no-such-program")
           (ladybird-hosts '(("test" . "/nonexistent/ladybird")))
           (ladybird--last-buffer nil)
           buffer messages)
      (save-window-excursion
        (setq buffer (ladybird "mock://x" "test"))
        (let ((conn (buffer-local-value 'ladybird--conn buffer)))
          (ladybird-test-receive conn (ladybird-test-welcome))
          (let ((inhibit-message nil))
            (setq messages
                  (ladybird-render-test-messages
                    (ladybird-test-receive
                     conn `((type . "error")
                            (request . ,(alist-get
                                         'request
                                         (car (ladybird-test-sent "create_view"))))
                            (message . "out of memory"))))))))
      (should-not (buffer-live-p buffer))
      (should (equal messages '("ladybird: test opened no page: out of memory")))
      (should-not ladybird--conns))))

(ert-deftest ladybird-render-test-create-error-without-request ()
  ;; An error that names no request answers the oldest `create_view' of
  ;; a server that does not name requests; on a server that names them
  ;; it is a report, such as one of a download command.
  (ladybird-render-test-with-view
    (let ((second (save-window-excursion (ladybird "mock://2" ladybird-test-host))))
      (should (ladybird--conn-creating conn))
      (should (equal (ladybird-render-test-messages
                       (ladybird-test-receive conn '((type . "error") (message . "full"))))
                     '("ladybird: test opened no page: full")))
      (should-not (buffer-live-p second)))
    (push '(features . ["eval" "downloads"]) (ladybird--conn-server-info conn))
    (let ((second (save-window-excursion (ladybird "mock://2" ladybird-test-host))))
      (should (equal (ladybird-render-test-messages
                       (ladybird-test-receive
                        conn '((type . "error") (message . "download 1 cannot be paused"))))
                     '("ladybird: test: download 1 cannot be paused")))
      (should (buffer-live-p second))
      (should (assq second (ladybird--conn-creating conn))))))

(ert-deftest ladybird-render-test-drag-and-hover-tracking ()
  ;; The drag and the hover tracking do not take each other's value for
  ;; the one to put back.
  (ladybird-render-test-with-view
    (save-window-excursion
      (let ((track-mouse nil)
            (mouse-fine-grained-tracking nil)
            (this-command nil)
            (end-drag (lambda ()
                        (setq ladybird--dragging nil)
                        (ladybird--sync-tracking t))))
        (ladybird-render-test-show)
        ;; A drag begins before the hover tracking has run.
        (let ((ladybird-track-hover nil))
          (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 5)))
          (should (eq track-mouse 'dragging))
          (should (equal ladybird--saved-tracking '(nil nil))))
        ;; The update timer fires during the drag.
        (ladybird-render-test-update)
        (should (eq track-mouse 'dragging))
        (should (equal ladybird--saved-tracking '(nil nil)))
        (funcall end-drag)
        (should (eq track-mouse t))
        ;; A drag while the hover tracking is on goes back to it.
        (ladybird-mouse-down `(down-mouse-1 ,(ladybird-render-test-posn 5 5)))
        (should (eq track-mouse 'dragging))
        (funcall end-drag)
        (should (eq track-mouse t))
        ;; Leaving the page puts back what was there before either.
        (with-temp-buffer
          (set-window-buffer (selected-window) (current-buffer))
          (ladybird-render-test-update))
        (should-not track-mouse)
        (should-not mouse-fine-grained-tracking)
        (should-not ladybird--saved-tracking)))))

(ert-deftest ladybird-render-test-tracking-bound ()
  ;; A value of `track-mouse' bound by a running command or inside a
  ;; recursive edit is neither saved nor overwritten.
  (ladybird-render-test-with-view
    (save-window-excursion
      (let ((track-mouse nil)
            (mouse-fine-grained-tracking nil)
            (this-command nil))
        (set-window-buffer (selected-window) buffer)
        ;; A timer runs while a command waits with the variable bound.
        (let ((track-mouse 'bound)
              (this-command 'mouse-drag-region))
          (ladybird-render-test-update)
          (should (eq track-mouse 'bound))
          (should-not ladybird--saved-tracking))
        ;; So does one inside a recursive edit.
        (cl-letf (((symbol-function 'recursion-depth) (lambda () 1)))
          (let ((track-mouse 'bound))
            (ladybird-render-test-update)
            (ladybird--after-command)
            (should (eq track-mouse 'bound))
            (should-not ladybird--saved-tracking)))
        (should-not track-mouse)
        ;; The end of the next command catches up.
        (let ((this-command 'other-window))
          (ladybird--after-command))
        (should (eq track-mouse t))
        (should (equal ladybird--saved-tracking '(nil nil)))
        ;; Leaving while a command has it bound waits as well.
        (with-temp-buffer
          (set-window-buffer (selected-window) (current-buffer))
          (let ((track-mouse 'bound)
                (this-command 'mouse-drag-region))
            (ladybird-render-test-update)
            (should (eq track-mouse 'bound))
            (should ladybird--saved-tracking))
          (should (eq track-mouse t))
          (ladybird--after-command))
        (should-not track-mouse)
        (should-not ladybird--saved-tracking)
        ;; A drag in another window sets the variable and puts back what
        ;; it found when it ends; the saved value waits for that.
        (set-window-buffer (selected-window) buffer)
        (ladybird--after-command)
        (should (eq track-mouse t))
        (with-temp-buffer
          (set-window-buffer (selected-window) (current-buffer))
          (setq track-mouse 'drag-tracking)
          (ladybird--after-command)
          (should (eq track-mouse 'drag-tracking))
          (should ladybird--saved-tracking)
          (setq track-mouse t)
          (ladybird--after-command))
        (should-not track-mouse)
        (should-not ladybird--saved-tracking)))))

(ert-deftest ladybird-render-test-local-server ()
  (ladybird-render-test-with-view
    ;; The test connection is a Unix socket whose server names this host.
    (should (ladybird--local-server-p conn))
    ;; A segment that could not be mapped: the socket is forwarded.
    (setf (ladybird--conn-shm-failed conn) t)
    (should-not (ladybird--local-server-p conn))
    (setf (ladybird--conn-shm-failed conn) nil)
    ;; The server names another machine.
    (setf (ladybird--conn-server-info conn)
          '((host . ((hostname . "elsewhere.example") (platform . "linux")))))
    (should-not (ladybird--local-server-p conn))
    (setf (ladybird--conn-server-info conn) '((host)))
    (should-not (ladybird--local-server-p conn))
    (setf (ladybird--conn-server-info conn)
          `((host . ((hostname . ,(upcase (system-name)))))))
    (should (ladybird--local-server-p conn))
    ;; An endpoint that rules shared memory out.
    (setf (ladybird--conn-endpoint conn) '(:kind unix :path "/s" :shm nil))
    (should-not (ladybird--local-server-p conn))
    (dolist (case '(((:kind local) . t)
                    ((:kind local :command ("x")) . t)
                    ((:kind ssh :host "h") . nil)
                    ((:kind tcp :host "h" :port 1) . nil)))
      (setf (ladybird--conn-endpoint conn) (car case))
      (should (eq (and (ladybird--local-server-p conn) t) (cdr case))))
    (should (equal (ladybird--local-directory "/tmp/x") "/tmp/x"))
    (dolist (hint '("/ssh:evil.example:/tmp" "/sudo::/root" "relative/dir" nil 7))
      (should-not (ladybird--local-directory hint)))))

(ert-deftest ladybird-render-test-file-picker-forwarded ()
  ;; Over a forwarded socket the picker asks for a path on the server's
  ;; machine, and a remote directory hint never reaches `read-file-name'.
  (ladybird-render-test-with-view
    (ladybird-render-test-prompting
      (let ((asked nil))
        (cl-letf (((symbol-function 'read-file-name)
                   (lambda (_prompt &optional directory &rest _)
                     (push (list 'file directory) asked)
                     "/tmp/a.txt"))
                  ((symbol-function 'read-string)
                   (lambda (prompt &rest _)
                     (push (list 'string prompt) asked)
                     "/srv/b.txt")))
          (ladybird-test-receive
           conn (ladybird-render-test-request
                 "file_picker" '(directory . "/ssh:evil.example:/tmp")))
          (should (equal asked '((file nil))))
          (ladybird-test-receive
           conn (ladybird-render-test-request
                 "file_picker" '(directory . "/tmp")))
          (should (equal (car asked) '(file "/tmp")))
          (setf (ladybird--conn-shm-failed conn) t)
          (setq ladybird-test-sent nil)
          (ladybird-test-receive conn (ladybird-render-test-request "file_picker"))
          (should (equal (car asked)
                         '(string "Path on test, the server's machine: ")))
          (should (equal (alist-get 'paths (car (ladybird-test-sent)))
                         ["/srv/b.txt"])))))))

(ert-deftest ladybird-render-test-close-while-down ()
  ;; A page closed while the connection is down is closed on the server
  ;; when the connection is back, and gets no buffer again.
  (ladybird-render-test-with-view
    (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
          (views '(((view . 1) (url . "mock://one"))
                   ((view . 2) (url . "mock://2")))))
      (ladybird--drop conn)
      (should (eq (ladybird--conn-state conn) 'redialing))
      (kill-buffer second)
      (should (equal (ladybird--conn-closing conn) '(2)))
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn (ladybird-test-welcome views))
      (should (equal (ladybird-test-sent "close_view")
                     '(((type . "close_view") (view . 2)))))
      (should (equal (ladybird--buffers conn) (list buffer)))
      (should-not (gethash 2 (ladybird--conn-views conn)))
      (should (equal (ladybird--conn-closing conn) '(2)))
      (ladybird-test-receive conn '((type . "view_closed") (view . 2)
                                    (reason . "client")))
      (should-not (ladybird--conn-closing conn))
      (should (buffer-live-p buffer))
      (should (ladybird--ready-p conn))
      ;; The last buffer killed while down: the connection is dialled
      ;; again to close its view, and then let go.
      (ladybird--drop conn)
      (kill-buffer buffer)
      (should (equal (ladybird--conn-closing conn) '(1)))
      (should (memq conn ladybird--conns))
      (should (eq (ladybird--conn-state conn) 'redialing))
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (ladybird-test-receive conn (ladybird-test-welcome (list (car views))))
      (should (equal (ladybird-test-sent "close_view")
                     '(((type . "close_view") (view . 1)))))
      (should-not (ladybird--buffers conn))
      (should (timerp (ladybird--conn-lingering conn)))
      (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                    (reason . "client")))
      (should-not ladybird--conns))))

(ert-deftest ladybird-render-test-other-server-process ()
  ;; After a server restart a view with the id of a buffer's old view is
  ;; another page: the buffer asks for a view of its own.
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-render-test-state '(url . "mock://mine")))
    (ladybird--drop conn)
    (ladybird-test-run-timer (ladybird--conn-timer conn))
    (setq ladybird-test-sent nil)
    (ladybird-test-receive
     conn `((log . "/tmp/zweipunkt-777.log")
            ,@(assq-delete-all
               'log (ladybird-test-welcome
                     '(((view . 1) (url . "mock://theirs") (title . "Theirs")))))))
    (should-not ladybird--view)
    (should (equal (alist-get 'url (car (ladybird-test-sent "create_view")))
                   "mock://mine"))
    (let ((theirs (gethash 1 (ladybird--conn-views conn))))
      (should (buffer-live-p theirs))
      (should-not (eq theirs buffer))
      (should (equal (buffer-name theirs) "*ladybird: Theirs*")))))

(ert-deftest ladybird-render-test-linger ()
  ;; On a network connection the last `close_view' gets time to leave.
  (ladybird-render-test-with-view
    (let ((process (ladybird--conn-process conn)))
      (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
        (kill-buffer buffer)
        (should (equal (ladybird-test-sent)
                       '(((type . "close_view") (view . 1)))))
        (should (process-live-p process))
        (should (memq conn ladybird--conns))
        (should (timerp (ladybird--conn-lingering conn)))
        ;; The server's answer ends the wait.
        (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                      (reason . "client")))
        (should-not (process-live-p process))
        (should-not ladybird--conns)
        (should-not (ladybird--conn-lingering conn))))
    ;; Without an answer the timer does; a connection in use again stays.
    (let* ((other (ladybird-test-connect '("other" (:kind unix :path "/o"))))
           (page (ladybird--make-view-buffer other 1 "mock://o")))
      (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
        (kill-buffer page))
      ;; Each thing written gets its second.
      (let ((timer (ladybird--conn-lingering other)))
        (ladybird--linger other)
        (should-not (memq timer timer-list)))
      (let ((timer (ladybird--conn-lingering other))
            (again (ladybird--make-view-buffer other 2 "mock://again")))
        (timer-event-handler timer)
        (should (memq other ladybird--conns))
        (kill-buffer again)))))

(ert-deftest ladybird-render-test-linger-for-every-view ()
  ;; The connection waits until the server has closed the last page of
  ;; several killed at once, also when the last one killed stays open.
  (dolist (ladybird-test-keep '(nil t))
    (ladybird-render-test-with-view
      (let ((second (ladybird--make-view-buffer conn 2 "mock://2"))
            (third (ladybird--make-view-buffer conn 3 "mock://3")))
        (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
          (kill-buffer second)
          (kill-buffer third)
          (let ((ladybird-keep-view-on-kill ladybird-test-keep))
            (kill-buffer buffer))
          (ladybird-test-receive conn '((type . "view_closed") (view . 2)
                                        (reason . "client")))
          (should (memq conn ladybird--conns))
          (should (timerp (ladybird--conn-lingering conn)))
          (unless ladybird-test-keep
            (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                          (reason . "client")))
            (should (memq conn ladybird--conns)))
          (ladybird-test-receive conn '((type . "view_closed") (view . 3)
                                        (reason . "client")))
          (should-not ladybird--conns))))))

(ert-deftest ladybird-render-test-kill-while-creating ()
  ;; A page whose buffer is killed before its view is there is closed
  ;; once it is, and the connection waits for that.
  (ladybird-render-test-with-view
    (let ((new (ladybird--make-view-buffer conn nil "mock://2"))
          request)
      (with-current-buffer new
        (ladybird--create-view))
      (setq request (alist-get 'request (car (ladybird-test-sent "create_view"))))
      (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
        (kill-buffer buffer)
        (kill-buffer new)
        (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                      (reason . "client")))
        (should (memq conn ladybird--conns))
        (setq ladybird-test-sent nil)
        (ladybird-test-receive conn `((type . "view_created") (view . 2)
                                      (request . ,request)))
        (should (equal (ladybird-test-sent)
                       '(((type . "close_view") (view . 2)))))
        (should (memq conn ladybird--conns))
        (ladybird-test-receive conn '((type . "view_closed") (view . 2)
                                      (reason . "client")))
        (should-not ladybird--conns)))))

(ert-deftest ladybird-render-test-lost-while-closing ()
  ;; A page that the server has not closed when the connection is lost is
  ;; closed when it is back; it does not keep the user from detaching.
  (ladybird-render-test-with-view
    (kill-buffer (ladybird--make-view-buffer conn 2 "mock://2"))
    (ladybird--drop conn)
    (ladybird-test-run-timer (ladybird--conn-timer conn))
    (setq ladybird-test-sent nil)
    (ladybird-test-receive conn (ladybird-test-welcome
                                 '(((view . 1) (url . "mock://one"))
                                   ((view . 2) (url . "mock://2")))))
    (should (equal (ladybird-test-sent "close_view")
                   '(((type . "close_view") (view . 2)))))
    (should (equal (ladybird--buffers conn) (list buffer)))
    (ladybird-detach)
    (should-not ladybird--conns)))

(ert-deftest ladybird-render-test-kill-while-dialing ()
  ;; Killed buffers that wait for a view do not keep the connection
  ;; dialling, nor open once it is ready.
  (dolist (answered '(nil t))
    (ladybird-render-test-with-view
      (ladybird--forget-view)
      (ladybird--create-view)
      (ladybird--drop conn)
      (let ((second (ladybird--open "mock://2" ladybird-test-host)))
        (should (eq (ladybird--conn-state conn) 'hello))
        (kill-buffer buffer)
        (kill-buffer second))
      (if (not answered)
          (progn
            (ladybird--drop conn)
            (should (eq (ladybird--conn-state conn) 'closed)))
        (setq ladybird-test-sent nil)
        (ladybird-test-receive conn (ladybird-test-welcome))
        (should-not (ladybird-test-sent))
        (ladybird-test-run-timer (ladybird--conn-lingering conn))
        (should-not ladybird--conns)))))

(ert-deftest ladybird-render-test-command-keeps-lingering ()
  ;; A connection that a page killed while it opened leaves to close stays
  ;; open for a command that waited for it too.
  (dolist (command '(connect read))
    (ladybird-test-with-env
      (kill-buffer (ladybird--open "mock://2" ladybird-test-host))
      (let ((conn (car ladybird--conns)))
        (if (eq command 'connect)
            (progn
              (ladybird-connect ladybird-test-host)
              (ladybird-test-receive conn (ladybird-test-welcome))
              (should-not (ladybird--conn-lingering conn)))
          (cl-letf (((symbol-function 'accept-process-output)
                     (lambda (&rest _)
                       (ladybird-test-receive conn (ladybird-test-welcome))))
                    ((symbol-function 'completing-read)
                     (lambda (&rest _)
                       (should-not (ladybird--conn-lingering conn))
                       "z")))
            (should (equal (ladybird--read-url-on ladybird-test-host "URL: " nil)
                           "z")))
          ;; It closes unless the URL is opened.
          (ladybird-test-run-timer (ladybird--conn-lingering conn))
          (should-not ladybird--conns))))))

(ert-deftest ladybird-render-test-lost-for-good-while-closing ()
  ;; Nothing waits for a connection that is not dialled again to close
  ;; pages.
  (dolist (how '(closed replaced))
    (ladybird-render-test-with-view
      (let ((ladybird-reconnect nil))
        (kill-buffer (ladybird--make-view-buffer conn 2 "mock://2"))
        (if (eq how 'closed)
            (ladybird--drop conn)
          (ladybird-test-receive conn '((type . "replaced"))))
        (should (eq (ladybird--conn-state conn) how))
        (should (ladybird--conn-closing conn))
        (if (eq how 'closed)
            (kill-buffer buffer)
          (ladybird-detach))
        (should-not ladybird--conns)))))

(ert-deftest ladybird-render-test-lost-while-lingering ()
  ;; The last page is closed when the connection is back; another server
  ;; has nothing to close.
  (dolist (other-server '(nil t))
    (ladybird-render-test-with-view
      (cl-letf (((symbol-function 'process-type) (lambda (_) 'network)))
        (kill-buffer buffer))
      (ladybird--drop conn)
      ;; Nor does the end of an attach or of the wait forget the page.
      (ladybird--attach-end conn)
      (ladybird-test-run-timer (ladybird--conn-lingering conn))
      (should (eq (ladybird--conn-state conn) 'redialing))
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (setq ladybird-test-sent nil)
      (let ((welcome (ladybird-test-welcome '(((view . 1) (url . "mock://one")
                                               (owner . "agent"))))))
        (when other-server
          (setf (alist-get 'log welcome) "/tmp/zweipunkt-4242.log"))
        (ladybird-test-receive conn welcome))
      (should (equal (ladybird-test-sent "close_view")
                     (unless other-server
                       '(((type . "close_view") (view . 1))))))
      (if other-server
          (ladybird-test-run-timer (ladybird--conn-lingering conn))
        (ladybird-test-receive conn '((type . "view_closed") (view . 1)
                                      (reason . "client"))))
      (should-not ladybird--conns))))

(ert-deftest ladybird-render-test-kill-last-of-lost-server ()
  ;; The pages of a server over standard input and output end with the
  ;; connection: it is not dialled again to close them.
  (ladybird-test-with-env
    (let* ((conn (ladybird-test-connect '("h" (:kind ssh :host "h"))))
           (page (ladybird--make-view-buffer conn 1 "mock://one")))
      (ladybird--drop conn)
      (should (eq (ladybird--conn-state conn) 'redialing))
      (kill-buffer page)
      (should-not ladybird--conns))))

(ert-deftest ladybird-render-test-kill-with-broken-connection ()
  ;; An error while closing the view does not keep the buffer alive.
  (ladybird-render-test-with-view
    (cl-letf (((symbol-function 'ladybird--write)
               (lambda (&rest _) (error "Process ladybird not running"))))
      (kill-buffer buffer))
    (should-not (buffer-live-p buffer))
    (let ((page (ladybird--make-view-buffer
                 (ladybird-test-connect '("other" (:kind unix :path "/o")))
                 1 "mock://o")))
      (cl-letf (((symbol-function 'ladybird--kill-view)
                 (lambda () (error "Boom"))))
        (should (equal (ladybird-render-test-messages (kill-buffer page))
                       '("ladybird: closing *ladybird: mock://o*: (error \"Boom\")"))))
      (should-not (buffer-live-p page)))))

(ert-deftest ladybird-render-test-forget-in-module ()
  ;; The module drops a view with its buffer, with `view_closed' and when
  ;; the view is gone after a reconnect.
  (ladybird-render-test-with-view
    (let ((views (lambda ()
                   (sort (mapcar #'car (plist-get (ladybird-module-stats
                                                   (ladybird--conn-decoder conn))
                                                  :views))
                         #'<)))
          (two (ladybird--make-view-buffer conn 2 "mock://2"))
          (three (ladybird--make-view-buffer conn 3 "mock://3")))
      (ladybird-test-receive conn (ladybird-test-frame 1 2 4 3 nil 1 t))
      (should (equal (funcall views) '(1 2 3)))
      (kill-buffer two)
      (should (equal (funcall views) '(1 3)))
      (ladybird-test-receive conn '((type . "view_closed") (view . 3)
                                    (reason . "closed")))
      (should-not (buffer-live-p three))
      (should (equal (funcall views) '(1)))
      (ladybird--drop conn)
      (ladybird-test-run-timer (ladybird--conn-timer conn))
      (ladybird-test-receive conn (ladybird-test-welcome))
      (should-not (funcall views))
      (ladybird-test-receive conn '((type . "view_created") (view . 6)))
      (should (equal (funcall views) '(6))))))

(ert-deftest ladybird-render-test-canvas-error ()
  ;; A canvas Emacs rejects is replaced.
  (ladybird-render-test-with-view
    (ladybird-test-receive conn (ladybird-test-frame 1 1 4 3 nil 1 t))
    (let ((canvas ladybird--canvas))
      (plist-put (cdr canvas) :data-width 'broken)
      (ladybird-test-receive conn (ladybird-test-frame 2 1 4 3 nil 2 t))
      (should-not (eq ladybird--canvas canvas))
      (should (= (ladybird-module-canvas-pixel ladybird--canvas 3 2)
                 (ladybird-test-pixel 3 2 2 4 3)))
      (should (equal (mapcar (lambda (m) (alist-get 'seq m))
                             (ladybird-test-sent "frame_ack"))
                     '(1 2))))))

(ert-deftest ladybird-render-test-context-menu-release ()
  ;; The menu can take the release of the button that opened it.
  (ladybird-render-test-with-view
    (ladybird-render-test-show)
    (ladybird-mouse-down `(down-mouse-3 ,(ladybird-render-test-posn 7 8)))
    (should (equal ladybird--buttons '("right")))
    (setq ladybird-test-sent nil)
    (ladybird-render-test-prompting
      (cl-letf (((symbol-function 'x-popup-menu) (lambda (&rest _) nil)))
        (ladybird-test-receive conn '((type . "context_menu") (view . 1)
                                      (x . 7) (y . 8)))))
    (should-not ladybird--buttons)
    (should (equal (ladybird-test-sent)
                   '(((type . "mouse") (view . 1) (kind . "up") (x . 7) (y . 8)
                      (button . "right") (buttons . []) (modifiers . 0)
                      (clicks . 1)))))
    ;; A release that arrived is not repeated.
    (setq ladybird-test-sent nil)
    (ladybird-render-test-prompting
      (cl-letf (((symbol-function 'x-popup-menu) (lambda (&rest _) nil)))
        (ladybird-test-receive conn '((type . "context_menu") (view . 1)))))
    (should-not (ladybird-test-sent))))

(ert-deftest ladybird-render-test-console-cap ()
  (ladybird-render-test-with-view
    (let ((ladybird-console-buffer " *ladybird-test-console*")
          (ladybird-console-max-lines 3))
      (unwind-protect
          (progn
            (dotimes (n 5)
              (ladybird-test-receive conn `((type . "console") (view . 9)
                                            (level . "log")
                                            (text . ,(format "line %d" n)))))
            (with-current-buffer ladybird-console-buffer
              (should (equal (buffer-string)
                             (concat "view 9 [log] line 2\n"
                                     "view 9 [log] line 3\n"
                                     "view 9 [log] line 4\n")))))
        (when (get-buffer ladybird-console-buffer)
          (kill-buffer ladybird-console-buffer))))))


;;; Mock server

(ert-deftest ladybird-mock-test-page ()
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird-device-pixel-ratio 1.0)
         (kill-ring nil)
         (kill-ring-yank-pointer nil)
         (interprogram-cut-function nil)
         (interprogram-paste-function nil)
         (inhibit-message t)
         (logged (lambda (type)
                   (seq-filter (lambda (m) (equal (alist-get 'type m) type))
                               (ladybird-test-log log))))
         buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one" (ladybird-test-mock-host log)))
            (with-current-buffer buffer
              (let ((conn ladybird--conn)
                    (size (cons (window-body-width nil t)
                                (window-body-height nil t))))
                (ladybird-test-wait conn (lambda () ladybird--canvas))
                (should (equal ladybird--canvas-size size))
                (should (equal (buffer-name) "*ladybird: Mock: mock://one*"))
                (should (eq (get-text-property 1 'display) ladybird--canvas))
                (should (= (ladybird-module-canvas-pixel ladybird--canvas 3 2)
                           (ladybird-test-pixel 3 2 0 (car size) (cdr size))))
                ;; A press paints the mock's square under the pointer.
                (ladybird-mouse-down
                 `(down-mouse-1 ,(ladybird-render-test-posn 40 10)))
                (ladybird-mouse-up `(mouse-1 ,(ladybird-render-test-posn 40 10)))
                (ladybird-test-wait
                 conn (lambda ()
                        (= (ladybird-module-canvas-pixel ladybird--canvas 40 10)
                           #xffffffff)))
                ;; Typing, the selection and a dialog make the round trip.
                (dolist (last-command-event '(?H ?i ?! ?\r))
                  (ladybird-send-key))
                (ladybird-copy-selection)
                (ladybird-test-wait conn (lambda () kill-ring))
                (should (equal (current-kill 0) "mock selection"))
                (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
                  (ladybird--send-view "load" '(url . "mock://confirm"))
                  (ladybird-test-wait
                   conn (lambda () (funcall logged "dialog_closed"))))
                (should (equal (alist-get 'accepted
                                          (car (funcall logged "dialog_closed")))
                               t))
                (should (equal (buffer-name) "*ladybird: Mock: mock://confirm*"))
                (should (equal (mapcar (lambda (m) (alist-get 'key m))
                                       (seq-filter
                                        (lambda (m)
                                          (equal (alist-get 'kind m) "down"))
                                        (funcall logged "key")))
                               '("H" "I" "ExclamationPoint" "Return")))
                (let ((down (car (funcall logged "mouse"))))
                  (should (equal (list (alist-get 'x down) (alist-get 'y down))
                                 '(40 10))))
                ;; Killing the buffer closes the view and the connection.
                (kill-buffer buffer)
                (should-not ladybird--conns)
                (with-timeout (5 (ert-fail "the view was not closed"))
                  (while (not (funcall logged "close_view"))
                    (sleep-for 0.05))))))
        (when (buffer-live-p buffer)
          (kill-buffer buffer))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-default-socket ()
  ;; With no hosts and no program, M-x ladybird finds the server on the
  ;; default socket and offers it shared memory; a second page goes to
  ;; the same connection.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((runtime (make-temp-file "ladybird-runtime" t))
         (process-environment (cons (concat "XDG_RUNTIME_DIR=" runtime)
                                    process-environment))
         (socket (ladybird-default-socket))
         (log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (ladybird-hosts nil)
         (ladybird-default-host nil)
         (ladybird-program "ladybird-no-such-program")
         (inhibit-message t)
         (logged (lambda (type)
                   (seq-filter (lambda (m) (equal (alist-get 'type m) type))
                               (ladybird-test-log log))))
         (server (make-process
                  :name "ladybird-test-mock" :buffer nil :noquery t
                  :command (list "python3" "-I" ladybird-test-mock "--fps" "0"
                                 "--log" log "--socket" socket))))
    (save-window-excursion
      (unwind-protect
          (progn
            (with-timeout (10 (ert-fail "the mock server does not listen"))
              (while (not (ladybird--socket-live-p socket))
                (sleep-for 0.05)))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (&rest _) "mock://one")))
              (let ((current-prefix-arg nil))
                (call-interactively #'ladybird)))
            (let* ((buffer (car (ladybird--buffers)))
                   (conn (buffer-local-value 'ladybird--conn buffer)))
              (should-not (ladybird--conn-host conn))
              (should (equal (ladybird--conn-endpoints conn)
                             `((:kind unix :path ,socket))))
              (ladybird-test-wait conn (lambda ()
                                         (buffer-local-value 'ladybird--canvas
                                                             buffer)))
              (should (eq (alist-get 'shm (car (funcall logged "hello"))) t))
              (let ((second (ladybird "mock://two")))
                (should (eq (buffer-local-value 'ladybird--conn second) conn)))
              (ladybird-test-wait
               conn (lambda () (= (length (funcall logged "create_view")) 2)))
              (should (= (length (funcall logged "hello")) 1))))
        (mapc #'kill-buffer (ladybird--buffers))
        (mapc #'ladybird--disconnect ladybird--conns)
        (delete-process server)
        (delete-file log)
        (delete-directory runtime t)))))

(defun ladybird-render-test-attach (log urls)
  "Connect to the local server and wait for the pages of URLS.
LOG is the mock server's log.  Return the page buffers, sorted by URL."
  (ladybird-connect (car (ladybird--hosts)))
  (let ((conn (car ladybird--conns))
        (urls (sort (copy-sequence urls) #'string<))
        (buffers nil))
    (ladybird-test-wait
     conn (lambda ()
            (setq buffers (sort (ladybird--buffers conn)
                                (lambda (a b)
                                  (string< (with-current-buffer a (ladybird--url))
                                           (with-current-buffer b (ladybird--url))))))
            (equal (mapcar (lambda (buffer)
                             (with-current-buffer buffer (ladybird--url)))
                           buffers)
                   urls)))
    (should-not (seq-find (lambda (m) (equal (alist-get 'type m) "close_view"))
                          (ladybird-test-log log)))
    buffers))

(defun ladybird-render-test-wait-unattached (log)
  "Wait until the mock server of LOG has no client.
Every connection it logged as made it has logged as gone."
  (let ((count (lambda (type)
                 (length (seq-filter (lambda (m) (equal (alist-get 'type m) type))
                                     (ladybird-test-log log))))))
    (with-timeout (10 (ert-fail "the server still has a client"))
      (while (< (funcall count "_disconnected") (funcall count "_connected"))
        (sleep-for 0.05)))))

(defun ladybird-render-test-child-attach (log how)
  "Attach a child Emacs to the local server and end it HOW.
HOW is `kill-emacs' or `crash'.  LOG is the mock server's log; this
returns once the server has seen the child go."
  (let* ((form
          `(let ((ladybird-hosts nil)
                 (ladybird-default-host nil)
                 (ladybird-program "ladybird-no-such-program")
                 (inhibit-message t))
             (ladybird-connect (car (ladybird--hosts)))
             (let ((conn (car ladybird--conns)))
               (with-timeout (10 (kill-emacs 2))
                 (while (< (length (ladybird--buffers conn)) 2)
                   (accept-process-output (ladybird--conn-process conn) 0.05))))
             ,(if (eq how 'crash)
                  '(signal-process (emacs-pid) 'kill)
                '(kill-emacs 0))))
         (status (call-process
                  (expand-file-name invocation-name invocation-directory)
                  nil nil nil "--batch" "-Q"
                  "-L" (expand-file-name "../lisp" ladybird-test-directory)
                  "-L" ladybird-test-directory
                  "-l" "ladybird-conn-test" "-l" "ladybird"
                  "--eval" (prin1-to-string form))))
    (if (eq how 'crash)
        (should (stringp status))
      (should (eql status 0)))
    (ladybird-render-test-wait-unattached log)))

(ert-deftest ladybird-mock-test-detach ()
  ;; A detach, quitting Emacs and a crash of Emacs leave the pages on a
  ;; server on a socket, and the next connection shows them again.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((runtime (make-temp-file "ladybird-runtime" t))
         (process-environment (cons (concat "XDG_RUNTIME_DIR=" runtime)
                                    process-environment))
         (socket (ladybird-default-socket))
         (log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (ladybird-hosts nil)
         (ladybird-default-host nil)
         (ladybird-program "ladybird-no-such-program")
         (ladybird-new-page-display 'background)
         (inhibit-message t)
         (logged (lambda (type)
                   (seq-filter (lambda (m) (equal (alist-get 'type m) type))
                               (ladybird-test-log log))))
         (server (make-process
                  :name "ladybird-test-mock" :buffer nil :noquery t
                  :command (list "python3" "-I" ladybird-test-mock "--fps" "0"
                                 "--log" log "--socket" socket))))
    (save-window-excursion
      (unwind-protect
          (progn
            (with-timeout (10 (ert-fail "the mock server does not listen"))
              (while (not (ladybird--socket-live-p socket))
                (sleep-for 0.05)))
            (let* ((one (ladybird "mock://one"))
                   (conn (buffer-local-value 'ladybird--conn one)))
              (ladybird "mock://two")
              (ladybird-test-wait
               conn (lambda () (= (hash-table-count (ladybird--conn-views conn)) 2)))
              (with-current-buffer one
                (ladybird-detach))
              (should-not (ladybird--buffers))
              (should-not ladybird--conns)
              (ladybird-render-test-wait-unattached log))
            (should-not (funcall logged "close_view"))
            ;; The pages come back, with their state.
            (let ((buffers (ladybird-render-test-attach log '("mock://one" "mock://two"))))
              (should (equal (mapcar (lambda (buffer) (buffer-local-value 'ladybird--view
                                                                          buffer))
                                     buffers)
                             '(1 2)))
              (should (equal (buffer-name (car buffers)) "*ladybird: Mock: mock://one*"))
              ;; One page detached alone stays on the server, the
              ;; connection stays open.
              (let ((conn (buffer-local-value 'ladybird--conn (car buffers))))
                (with-current-buffer (cadr buffers)
                  (ladybird-detach t))
                (should (ladybird--ready-p conn))
                (should (equal (ladybird--buffers conn) (list (car buffers))))
                (with-current-buffer (car buffers)
                  (ladybird-detach))))
            (ladybird-render-test-wait-unattached log)
            (should-not (funcall logged "close_view"))
            ;; Another Emacs that quits, or crashes, leaves them too.
            (ladybird-render-test-child-attach log 'kill-emacs)
            (ladybird-render-test-child-attach log 'crash)
            (ladybird-render-test-attach log '("mock://one" "mock://two"))
            (should (= (length (funcall logged "hello")) 5))
            (should (= (length (funcall logged "create_view")) 2)))
        (dolist (buffer (ladybird--buffers))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (ignore-errors (ladybird-detach)))))
        (mapc #'ladybird--disconnect ladybird--conns)
        (delete-process server)
        (delete-file log)
        (delete-directory runtime t)))))

(ert-deftest ladybird-mock-test-attach ()
  ;; After a detach `ladybird-attach' connects to the server on the
  ;; default socket and gives only the page picked a buffer; the others
  ;; stay hidden until all of them are picked.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((runtime (make-temp-file "ladybird-runtime" t))
         (process-environment (cons (concat "XDG_RUNTIME_DIR=" runtime)
                                    process-environment))
         (socket (ladybird-default-socket))
         (log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird--queued-prompts nil)
         (ladybird-device-pixel-ratio 1.0)
         (ladybird-hosts nil)
         (ladybird-default-host nil)
         (ladybird-program "ladybird-no-such-program")
         (ladybird-new-page-display 'background)
         (inhibit-message t)
         (logged (lambda (type)
                   (seq-filter (lambda (m) (equal (alist-get 'type m) type))
                               (ladybird-test-log log))))
         (server (make-process
                  :name "ladybird-test-mock" :buffer nil :noquery t
                  :command (list "python3" "-I" ladybird-test-mock "--fps" "0"
                                 "--log" log "--socket" socket)))
         (urls (lambda (conn)
                 (sort (mapcar (lambda (buffer)
                                 (with-current-buffer buffer (ladybird--url)))
                               (ladybird--buffers conn))
                       #'string<)))
         (choice nil))
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt table &rest _)
                       (seq-find (lambda (candidate)
                                   (string-suffix-p choice candidate))
                                 (all-completions "" table)))))
            (with-timeout (10 (ert-fail "the mock server does not listen"))
              (while (not (ladybird--socket-live-p socket))
                (sleep-for 0.05)))
            (let* ((one (ladybird "mock://one"))
                   (conn (buffer-local-value 'ladybird--conn one)))
              (ladybird "mock://two")
              (ladybird "mock://three")
              (ladybird-test-wait
               conn (lambda () (= (hash-table-count (ladybird--conn-views conn)) 3)))
              (with-current-buffer one
                (ladybird-detach))
              (should-not (ladybird--buffers))
              (ladybird-render-test-wait-unattached log))
            ;; One page picked.
            (setq choice "mock://two")
            (with-temp-buffer
              (ladybird-attach))
            (let ((conn (car ladybird--conns)))
              (ladybird-test-wait conn (lambda () (ladybird--buffers conn)))
              (should (equal (funcall urls conn) '("mock://two")))
              (should (equal (sort (mapcar #'car (ladybird--conn-kept conn)) #'<)
                             '(1 3)))
              ;; The server is told they are hidden, and not that they
              ;; are shown.
              (let ((since nil))
                (ladybird-test-wait
                 conn (lambda ()
                        ;; The messages since the last hello.
                        (setq since (seq-take-while
                                     (lambda (m) (not (equal (alist-get 'type m) "hello")))
                                     (reverse (ladybird-test-log log))))
                        (seq-every-p
                         (lambda (view)
                           (member `((type . "set_visibility") (view . ,view) (visible))
                                   since))
                         '(1 3))))
                (should-not (seq-find (lambda (m)
                                        (and (memq (alist-get 'view m) '(1 3))
                                             (alist-get 'visible m)))
                                      since)))
              ;; All the others.
              (setq choice "All 2 pages")
              (with-temp-buffer
                (ladybird-attach))
              (should (equal (funcall urls conn)
                             '("mock://one" "mock://three" "mock://two")))
              (should-not (ladybird--conn-kept conn))
              (should-error (ladybird-attach) :type 'user-error))
            (should-not (funcall logged "close_view"))
            (should (= (length (funcall logged "create_view")) 3))
            (should (= (length (funcall logged "hello")) 2)))
        (dolist (buffer (ladybird--buffers))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (ignore-errors (ladybird-detach)))))
        (mapc #'ladybird--disconnect ladybird--conns)
        (delete-process server)
        (delete-file log)
        (delete-directory runtime t)))))

(ert-deftest ladybird-mock-test-autostart ()
  ;; M-x ladybird without a server starts one in the background on the
  ;; default socket when asked to, and attaches to it; the server keeps
  ;; running when the connection ends.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((runtime (make-temp-file "ladybird-runtime" t))
         (process-environment (cons (concat "XDG_RUNTIME_DIR=" runtime)
                                    process-environment))
         (socket (ladybird-default-socket))
         (log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (ladybird-hosts nil)
         (ladybird-default-host nil)
         (ladybird-autostart-server 'ask)
         (ladybird-program
          (ladybird-render-test-program
           (format "exec python3 -I %s --fps 0 --log %s --exit-after 60 \"$@\""
                   ladybird-test-mock log)))
         (inhibit-message t)
         (noninteractive nil)
         (asked nil)
         (pid nil))
    (save-window-excursion
      (unwind-protect
          (progn
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (&rest _) "mock://one"))
                      ((symbol-function 'y-or-n-p)
                       (lambda (prompt) (push prompt asked) t)))
              (let ((current-prefix-arg nil))
                (call-interactively #'ladybird)))
            (should (= (length asked) 1))
            (let* ((buffer (car (ladybird--buffers)))
                   (conn (buffer-local-value 'ladybird--conn buffer)))
              (should (equal (ladybird--conn-endpoints conn)
                             `((:kind unix :path ,socket))))
              (ladybird-test-wait conn (lambda ()
                                         (buffer-local-value 'ladybird--canvas
                                                             buffer)))
              (let ((server (alist-get 'server (ladybird--conn-server-info conn))))
                (should (string-match "(\\([0-9]+\\))" server))
                (setq pid (string-to-number (match-string 1 server))))
              ;; The server is not a process of this Emacs.
              (should-not (seq-find (lambda (process)
                                      (eql (process-id process) pid))
                                    (process-list))))
            (mapc #'kill-buffer (ladybird--buffers))
            (mapc #'ladybird--disconnect ladybird--conns)
            (should (ladybird--socket-live-p socket))
            (should (equal (ladybird-start-server) socket))
            ;; Started again, the server refuses: one listens already.
            (should (string-match-p
                     "Another server already listens"
                     (cadr (should-error
                            (cl-letf (((symbol-function 'ladybird--socket-live-p)
                                       #'ignore))
                              (ladybird-start-server)))))))
        (mapc #'kill-buffer (ladybird--buffers))
        (mapc #'ladybird--disconnect ladybird--conns)
        (when pid
          (signal-process pid 'term))
        (delete-file ladybird-program)
        (delete-file log)
        (delete-directory runtime t)))))

(ert-deftest ladybird-mock-test-single-view ()
  ;; A server whose welcome has no max_views shows one page: the second
  ;; page loads in the first and is not asked for.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (host (ladybird-test-mock-host log "--no-max-views"))
         buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one" host))
            (let ((conn (buffer-local-value 'ladybird--conn buffer)))
              (ladybird-test-wait conn (lambda ()
                                         (buffer-local-value 'ladybird--canvas
                                                             buffer)))
              (should (= (ladybird--max-views conn) 1))
              (should (eq (ladybird "mock://two" host) buffer))
              (ladybird-test-wait
               conn (lambda ()
                      (equal (alist-get 'url (buffer-local-value 'ladybird--state
                                                                 buffer))
                             "mock://two")))
              (should (= (length (seq-filter
                                  (lambda (m)
                                    (equal (alist-get 'type m) "create_view"))
                                  (ladybird-test-log log)))
                         1))
              (should (= (length (ladybird--buffers)) 1))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-several-pages ()
  ;; Two pages on one server: each paints, a hidden one gets no frames
  ;; while the other animates, and a full frame when it is shown again;
  ;; the limit is the welcome's; the pages share the cookie.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (ladybird-resize-delay 0.01)
         (inhibit-message t)
         (host (ladybird-test-mock-host log "--max-views" "2" "--fps" "20"))
         (logged (lambda (type &rest fields)
                   (seq-filter (lambda (m)
                                 (and (equal (alist-get 'type m) type)
                                      (cl-loop for (key value) on fields by #'cddr
                                               always (equal (alist-get key m) value))))
                               (ladybird-test-log log))))
         one two)
    (save-window-excursion
      (unwind-protect
          (progn
            (delete-other-windows)
            (setq one (ladybird "mock://cookie/set/xyz" host))
            (let ((conn (buffer-local-value 'ladybird--conn one)))
              (ladybird-test-wait conn (lambda () (buffer-local-value 'ladybird--canvas one)))
              (should (= (ladybird--max-views conn) 2))
              (setq two (ladybird "mock://cookie" host))
              (should (eq (window-buffer) two))
              (ladybird-test-wait conn (lambda () (buffer-local-value 'ladybird--canvas two)))
              (should-not (= (buffer-local-value 'ladybird--view one)
                             (buffer-local-value 'ladybird--view two)))
              ;; The second page reads what the first set.
              (should (equal (alist-get 'title (buffer-local-value 'ladybird--state two))
                             "Mock: cookie=xyz"))
              ;; The limit.
              (should-error (ladybird "mock://three" host) :type 'user-error)
              (should (= 2 (length (funcall logged "create_view"))))
              ;; One is shown, the other is not: only the shown one animates.
              ;; Batch Emacs does no redisplay, which runs the window hooks.
              (ladybird-render-test-update)
              (ladybird-test-wait conn (lambda ()
                                         (funcall logged "set_visibility"
                                                  'view (buffer-local-value 'ladybird--view one)
                                                  'visible nil)))
              ;; A frame the server sent before it read that may be unread.
              (let ((until (+ (float-time) 0.5)))
                (while (< (float-time) until)
                  (accept-process-output (ladybird--conn-process conn) 0.05)))
              (let ((hidden (buffer-local-value 'ladybird--frame-count one))
                    (shown (buffer-local-value 'ladybird--frame-count two)))
                (ladybird-test-wait conn (lambda ()
                                           (> (buffer-local-value 'ladybird--frame-count two)
                                              (+ shown 5))))
                (should (= (buffer-local-value 'ladybird--frame-count one) hidden))
                ;; Shown again it starts with a full frame.
                (let ((full (buffer-local-value 'ladybird--full-frame-count one)))
                  (set-window-buffer (selected-window) one)
                  (ladybird-render-test-update)
                  (ladybird-test-wait conn (lambda ()
                                             (> (buffer-local-value 'ladybird--full-frame-count one)
                                                full)))))
              ;; Killing one page leaves the other working.
              (kill-buffer two)
              (ladybird-test-wait conn (lambda () (funcall logged "close_view")))
              (should (ladybird--ready-p conn))
              (let ((count (buffer-local-value 'ladybird--frame-count one)))
                (ladybird-test-wait conn (lambda ()
                                           (> (buffer-local-value 'ladybird--frame-count one)
                                              (+ count 3)))))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-page-opened ()
  ;; Pages that a page opens get buffers in the background until the
  ;; limit, then are blocked; one that closes itself takes its buffer
  ;; along; a kept page brought back has its state.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (host (ladybird-test-mock-host log "--max-views" "3"))
         (logged (lambda (type &rest fields)
                   (seq-filter (lambda (m)
                                 (and (equal (alist-get 'type m) type)
                                      (cl-loop for (key value) on fields by #'cddr
                                               always (equal (alist-get key m) value))))
                               (ladybird-test-log log))))
         one)
    (save-window-excursion
      (unwind-protect
          (progn
            (delete-other-windows)
            (setq one (ladybird "mock://one" host))
            (let* ((conn (buffer-local-value 'ladybird--conn one))
                   (opened (lambda ()
                             (seq-filter (lambda (buffer)
                                           (buffer-local-value 'ladybird--opener buffer))
                                         (ladybird--buffers conn))))
                   (window (selected-window)))
              (ladybird-test-wait conn (lambda () (buffer-local-value 'ladybird--canvas one)))
              (with-current-buffer one
                (ladybird--send-view "load" '(url . "mock://popup")))
              (ladybird-test-wait conn (lambda () (funcall opened)))
              (let* ((popup (car (funcall opened)))
                     (view (buffer-local-value 'ladybird--view popup)))
                (should (= (buffer-local-value 'ladybird--opener popup)
                           (buffer-local-value 'ladybird--view one)))
                (should-not (get-buffer-window popup t))
                (should (eq (selected-window) window))
                (should (eq (window-buffer window) one))
                (ladybird-test-wait conn (lambda ()
                                           (funcall logged "set_visibility"
                                                    'view view 'visible nil)))
                (ladybird-test-wait conn (lambda ()
                                           (equal (alist-get 'url (buffer-local-value
                                                                   'ladybird--state popup))
                                                  "mock://popped")))
                ;; A burst opens what fits and the rest is blocked.
                (with-current-buffer one
                  (ladybird--send-view "load" '(url . "mock://popups-3")))
                (ladybird-test-wait conn (lambda ()
                                           (buffer-local-value 'ladybird--blocked-popup one)))
                (should (= (length (funcall opened)) 2))
                (should (equal (window-list) (list window)))
                (should (eq (window-buffer window) one))
                (with-current-buffer one
                  (should-error (ladybird-open-blocked-popup) :type 'user-error))
                ;; Kept and brought back, it has its state.
                (let ((ladybird-keep-view-on-kill t))
                  (kill-buffer popup))
                (ladybird-connect host)
                (should (equal (alist-get 'url (buffer-local-value
                                                'ladybird--state
                                                (gethash view (ladybird--conn-views conn))))
                               "mock://popped"))
                ;; One that closes itself.
                (kill-buffer (gethash view (ladybird--conn-views conn)))
                (with-current-buffer one
                  (ladybird--send-view "load" '(url . "mock://popup-close")))
                (ladybird-test-wait conn (lambda () (= (length (funcall opened)) 2)))
                (ladybird-test-wait conn (lambda () (= (length (funcall opened)) 1)))
                (should (ladybird--ready-p conn)))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-interrupted-bands ()
  ;; A page hidden or closed while its frame is in bands: the server drops
  ;; the rest, the other page goes on, and shown again the page gets a
  ;; whole frame, painted right.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (host (ladybird-test-mock-host log "--band-rows" "8" "--band-pause" "0.3"))
         (sent (lambda (view &rest fields)
                 (seq-filter (lambda (m)
                               (and (equal (alist-get 'type m) "_frame_sent")
                                    (eql (alist-get 'view m) view)
                                    (cl-loop for (key value) on fields by #'cddr
                                             always (equal (alist-get key m) value))))
                             (ladybird-test-log log))))
         (dropped (lambda (why)
                    (seq-filter (lambda (m) (and (equal (alist-get 'type m) "_bands_dropped")
                                                 (equal (alist-get 'why m) why)))
                                (ladybird-test-log log))))
         (show (lambda (buffer)
                 (set-window-buffer (selected-window) buffer)
                 (ladybird-render-test-update)))
         one two)
    (save-window-excursion
      (unwind-protect
          (progn
            (delete-other-windows)
            (setq one (ladybird "mock://one" host))
            (let* ((conn (buffer-local-value 'ladybird--conn one))
                   (a (progn (ladybird-test-wait
                              conn (lambda () (buffer-local-value 'ladybird--view one)))
                             (buffer-local-value 'ladybird--view one))))
              (ladybird-test-wait conn (lambda () (funcall sent a 'more nil)))
              (setq two (ladybird "mock://two" host))
              (ladybird-render-test-update)
              (let ((b (progn (ladybird-test-wait
                               conn (lambda () (buffer-local-value 'ladybird--view two)))
                              (buffer-local-value 'ladybird--view two))))
                (ladybird-test-wait conn (lambda () (funcall sent b 'more nil)))
                ;; Shown again, the first page's whole frame starts; hidden
                ;; after its first band, the rest is dropped.
                (let ((before (length (funcall sent a 'full t))))
                  (funcall show one)
                  (ladybird-test-wait conn (lambda () (> (length (funcall sent a 'full t))
                                                         before)))
                  (funcall show two)
                  (ladybird-test-wait conn (lambda () (funcall dropped "hidden"))))
                ;; The second page is not held up.
                (let ((count (length (funcall sent b))))
                  (ladybird-test-wait conn (lambda () (> (length (funcall sent b 'more nil))
                                                         1)))
                  (should (> (length (funcall sent b)) count)))
                ;; Shown again, the first page gets its whole frame, all bands.
                (let ((full (buffer-local-value 'ladybird--full-frame-count one))
                      (done (length (funcall sent a 'more nil))))
                  (funcall show one)
                  (ladybird-test-wait conn (lambda () (> (length (funcall sent a 'more nil))
                                                         done)))
                  (ladybird-test-wait conn (lambda ()
                                             (> (buffer-local-value 'ladybird--full-frame-count one)
                                                full)))
                  (with-current-buffer one
                    (let ((h (cdr ladybird--canvas-size))
                          (w (car ladybird--canvas-size)))
                      (ladybird-test-wait
                       conn (lambda ()
                              (= (ladybird-module-canvas-pixel ladybird--canvas 3 (1- h))
                                 (ladybird-test-pixel 3 (1- h) 0 w h)))))))
                ;; Closed after the first band of a whole frame: the rest is
                ;; dropped and the other page goes on.
                (funcall show two)
                (ladybird-test-wait conn (lambda () (> (length (funcall sent b 'full t)) 1)))
                (kill-buffer two)
                (ladybird-test-wait conn (lambda () (funcall dropped "closed")))
                (should (ladybird--ready-p conn))
                (set-window-buffer (selected-window) one)
                (ladybird-render-test-update)
                (let ((count (buffer-local-value 'ladybird--frame-count one)))
                  (ladybird--send conn `((type . "mouse") (view . ,a) (kind . "down")
                                         (x . 5) (y . 5) (button . "left")
                                         (buttons . ["left"]) (modifiers . 0) (clicks . 1)))
                  (ladybird-test-wait conn (lambda ()
                                             (> (buffer-local-value 'ladybird--frame-count one)
                                                count)))))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-request-cancelled ()
  ;; The server withdraws a request while its prompt is open: the prompt
  ;; closes through the real timers and nothing is answered.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird--queued-prompts nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (prompted nil)
         (returned nil)
         buffer)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'y-or-n-p)
                     (lambda (prompt)
                       (setq prompted prompt)
                       ;; Wait as a prompt does, letting timers run.
                       (with-timeout (5 nil)
                         (while t (accept-process-output nil 0.05)))
                       (setq returned t)
                       nil)))
            (setq buffer (ladybird "mock://cancel-confirm"
                                   (ladybird-test-mock-host log)))
            (let ((conn (buffer-local-value 'ladybird--conn buffer))
                  (logged (lambda (type)
                            (seq-find (lambda (m) (equal (alist-get 'type m) type))
                                      (ladybird-test-log log)))))
              (ladybird-test-wait conn (lambda () prompted))
              (should (string-match-p "Mock confirm" prompted))
              ;; The prompt was left without returning, and unanswered.
              (should-not returned)
              (should-not ladybird--prompts)
              ;; The page is still served.
              (with-current-buffer buffer
                (ladybird--request conn "request_selection" `((view . ,ladybird--view))
                                   (lambda (_) (setq returned 'selection))))
              (ladybird-test-wait conn (lambda () (eq returned 'selection)))
              (should-not (funcall logged "dialog_closed"))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-hints ()
  ;; Keys typed through the command loop choose what the mock server's
  ;; page labels; the labels arrive as frames while they are typed.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird--hint nil)
         (ladybird-hint-alphabet "asdfghjkl")
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (logged (lambda (type &rest fields)
                   (seq-find (lambda (m)
                               (and (equal (alist-get 'type m) type)
                                    (cl-loop for (key value) on fields by #'cddr
                                             always (equal (alist-get key m)
                                                           value))))
                             (reverse (ladybird-test-log log)))))
         (label-pixel (lambda ()
                        ;; Inside the box of the first item's label.
                        (ladybird-module-canvas-pixel ladybird--canvas 3 3)))
         buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one" (ladybird-test-mock-host log)))
            (with-current-buffer buffer
              (let ((conn ladybird--conn))
                (ladybird-test-wait conn (lambda () ladybird--canvas))
                (should-not (= (funcall label-pixel) #xffffffff))
                (execute-kbd-macro (kbd "C-c C-o"))
                (ladybird-test-wait conn (lambda () (and ladybird--hint
                                                         (ladybird--hint-items
                                                          ladybird--hint))))
                (should (= (length (ladybird--hint-items ladybird--hint)) 12))
                (ladybird-test-wait
                 conn (lambda () (= (funcall label-pixel) #xffffffff)))
                ;; Narrowing to l hides the label of the first item.
                (execute-kbd-macro "l")
                (ladybird-test-wait
                 conn (lambda () (funcall logged "hints_narrow" 'prefix "l")))
                (ladybird-test-wait
                 conn (lambda () (/= (funcall label-pixel) #xffffffff)))
                (should ladybird--hint)
                (execute-kbd-macro "s")
                (ladybird-test-wait
                 conn (lambda () (funcall logged "_hint_activated"
                                          'index 9 'kind "button")))
                ;; A link loads in the page.
                (execute-kbd-macro (kbd "C-c C-o a"))
                (ladybird-test-wait
                 conn (lambda () (equal (alist-get 'url ladybird--state)
                                        "https://mock.invalid/link/1")))
                ;; With a prefix argument it opens in a new buffer.
                (execute-kbd-macro (kbd "C-u C-c C-o g"))
                (ladybird-test-wait
                 conn (lambda () (funcall logged "create_view"
                                          'url "https://mock.invalid/link/5")))
                (should (funcall logged "hints_end" 'activate nil))
                (should (= (length (ladybird--buffers conn)) 2))
                (set-window-buffer (selected-window) buffer)
                ;; A field leaves command mode.
                (ladybird-command-mode 1)
                (execute-kbd-macro (kbd "C-c C-o d"))
                (ladybird-test-wait
                 conn (lambda () (funcall logged "_hint_activated" 'index 2)))
                (should-not ladybird-command-mode)
                ;; The server ends a session through the real timers.
                (ladybird-goto-url "mock://hints-expire")
                (ladybird-test-wait
                 conn (lambda () (equal (alist-get 'url ladybird--state)
                                        "mock://hints-expire")))
                (execute-kbd-macro (kbd "C-c C-o"))
                (ladybird-test-wait conn (lambda () (and ladybird--hint
                                                         (ladybird--hint-items
                                                          ladybird--hint))))
                (let ((id (ladybird--hint-id ladybird--hint)))
                  (execute-kbd-macro "l")
                  (ladybird-test-wait conn (lambda () (null ladybird--hint)))
                  (should-not (funcall logged "hints_end" 'id id)))
                ;; A page that does not answer in time ends it before the
                ;; labels arrive.
                (ladybird-goto-url "mock://hints-timeout")
                (ladybird-test-wait
                 conn (lambda () (equal (alist-get 'url ladybird--state)
                                        "mock://hints-timeout")))
                (execute-kbd-macro (kbd "C-c C-o"))
                (should (ladybird--hint-waiting ladybird--hint))
                (let ((id (ladybird--hint-id ladybird--hint)))
                  (ladybird-test-wait conn (lambda () (null ladybird--hint)))
                  (should-not (funcall logged "hints_end" 'id id)))
                ;; The server refuses a session: its error ends it.
                (cl-letf (((symbol-function 'ladybird--hint-alphabet-p) #'always))
                  (let ((ladybird-hint-alphabet "aa"))
                    (execute-kbd-macro (kbd "C-c C-o"))))
                (let ((id (ladybird--hint-id ladybird--hint)))
                  (ladybird-test-wait conn (lambda () (null ladybird--hint)))
                  (should (funcall logged "hints" 'id id 'alphabet "aa"))
                  (should-not (funcall logged "hints_end" 'id id)))
                (should-not (eq (key-binding "z") #'ladybird-hint-add-char))
                (should-not (funcall logged "error")))))
        (ladybird--hint-stop)
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-eval ()
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (events nil)
         (answers nil)
         (callback (lambda (value error) (push (or error value) answers)))
         (ladybird-load-finished-functions
          (list (lambda (url)
                  (push url events)
                  ;; Waiting here would never end.
                  (push (condition-case err
                            (ladybird-eval-sync "document.title")
                          (error (car err)))
                        events)
                  (ladybird-eval "document.title"
                                 (lambda (title _) (push title events))))))
         buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one" (ladybird-test-mock-host log)))
            (ladybird-test-wait (buffer-local-value 'ladybird--conn buffer)
                                (lambda () (= (length events) 3)))
            (should (equal events '("Mock: mock://one" error "mock://one")))
            (setq ladybird-load-finished-functions nil)
            ;; As from emacsclient, in a buffer that shows no page.
            (with-temp-buffer
              (should (equal (ladybird-eval-sync "document.title") "Mock: mock://one"))
              (should (equal (ladybird-eval-sync "{\"a\":[1,null],\"b\":{\"request\":1}}")
                             '((a . [1 nil]) (b . ((request . 1))))))
              (should (equal (ladybird-eval-sync "f" '("é" nil ((a . 1.5))))
                             ["é" nil ((a . 1.5))]))
              (should-not (ladybird-eval-sync "null"))
              (should (equal (should-error (ladybird-eval-sync "mock.throw"))
                             '(error "Error: mock error")))
              (should (equal (should-error (ladybird-eval-sync "mock.hang" nil 0.1))
                             '(error "the script gave no value within 100 ms"))))
            ;; Another page ends what waits, as does the end of the connection.
            (with-current-buffer buffer
              (ladybird-eval "mock.hang" callback)
              (ladybird-goto-url "mock://two")
              (ladybird-test-wait ladybird--conn (lambda () answers))
              (should (equal answers '("the page went to another document")))
              (ladybird-eval "mock.hang" callback)
              (ladybird-eval "mock.disconnect" callback)
              (ladybird-test-wait ladybird--conn (lambda () (cddr answers)))
              (should (equal (take 2 answers)
                             (make-list 2 "the connection to mock was lost")))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-downloads ()
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (directory (make-temp-file "ladybird-downloads" t))
         (ladybird-download-directory directory)
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (finished nil)
         (ladybird-download-finished-functions
          (list (lambda (download) (push download finished))))
         buffer conn)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one" (ladybird-test-mock-host log)))
            (with-current-buffer buffer
              (setq conn ladybird--conn)
              (ladybird-test-wait conn (lambda () ladybird--canvas))
              (ladybird-goto-url "mock://download/a.txt"))
            (ladybird-test-wait conn (lambda () finished))
            (let ((file (expand-file-name "a.txt" directory)))
              (should (equal (alist-get 'file (car finished)) file))
              (ladybird-downloads)
              (with-current-buffer "*ladybird-downloads*"
                (goto-char (point-min))
                (search-forward "a.txt")
                (ladybird-download-open))
              (with-current-buffer (get-file-buffer file)
                (should (equal (buffer-string) "mock download a.txt\n"))
                (kill-buffer)))
            ;; A slow one is paused, resumed and canceled from the list.
            (with-current-buffer buffer
              (ladybird-goto-url "mock://download-slow/b.bin"))
            (let ((status (lambda ()
                            (seq-some (lambda (download)
                                        (and (equal (alist-get 'name download) "b.bin")
                                             (alist-get 'status download)))
                                      (hash-table-values (ladybird--conn-downloads conn))))))
              (ladybird-test-wait conn (lambda () (funcall status)))
              (with-current-buffer "*ladybird-downloads*"
                (goto-char (point-min))
                (search-forward "b.bin")
                (ladybird-download-pause-or-resume)
                (ladybird-test-wait conn (lambda () (equal (funcall status) "paused")))
                (ladybird-download-pause-or-resume)
                (ladybird-test-wait conn (lambda () (equal (funcall status) "in_progress")))
                (ladybird-download-cancel)
                (ladybird-test-wait conn (lambda () (equal (funcall status) "canceled")))
                (should (equal (alist-get 'status (car finished)) "canceled"))
                (ladybird-download-clear)
                (ladybird-test-wait conn (lambda () (zerop (hash-table-count
                                                            (ladybird--conn-downloads conn)))))
                (should (equal (string-trim (buffer-string)) "")))))
        (when (get-buffer "*ladybird-downloads*")
          (kill-buffer "*ladybird-downloads*"))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-directory directory t)
        (delete-file log)))))

(ert-deftest ladybird-mock-test-no-downloads ()
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (messages nil)
         buffer)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'message)
                     (lambda (format &rest args)
                       (when format (push (apply #'format format args) messages)))))
            (setq buffer (ladybird "mock://one" (ladybird-test-mock-host log "--no-downloads")))
            (with-current-buffer buffer
              (ladybird-test-wait ladybird--conn (lambda () ladybird--canvas))
              (ladybird-goto-url "mock://download/a.txt")
              (ladybird-test-wait ladybird--conn
                                  (lambda () (member "ladybird: mock: download blocked: a.txt"
                                                     messages)))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-history ()
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (host (ladybird-test-mock-host log))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         (read nil)
         (reader (lambda (answer)
                   (lambda (_prompt table _predicate _require-match _initial _history default)
                     (let ((urls (all-completions "" table)))
                       (setq read (list urls default
                                        (mapcar (completion-metadata-get
                                                 (completion-metadata "" table nil)
                                                 'annotation-function)
                                                urls))))
                     answer)))
         buffer conn)
    (save-window-excursion
      (unwind-protect
          (progn
            ;; The prompt connects first, and the page opens on that connection.
            (cl-letf (((symbol-function 'completing-read) (funcall reader "mock://one")))
              (setq buffer (ladybird (ladybird--read-url-on host "URL: " "mock://one")
                                     host)))
            (should (equal read '(nil "mock://one" nil)))
            (with-current-buffer buffer
              (setq conn ladybird--conn)
              (ladybird-test-wait conn (lambda () ladybird--canvas))
              (ladybird-goto-url "mock://two#a")
              (ladybird-test-wait conn (lambda () (equal (ladybird--url) "mock://two#a")))
              (ladybird-test-wait conn (lambda () (not (alist-get 'loading ladybird--state))))
              (cl-letf (((symbol-function 'completing-read) (funcall reader "mock://three")))
                (call-interactively #'ladybird-goto-url))
              (should (equal read '(("mock://two" "mock://one") "mock://two#a"
                                    (" Mock: mock://two#a" " Mock: mock://one"))))
              (ladybird-test-wait
               conn (lambda () (equal (ladybird--url) "mock://three"))))
            (should (= (length (seq-filter (lambda (m) (equal (alist-get 'type m) "hello"))
                                           (ladybird-test-log log)))
                       1)))
        (mapc #'kill-buffer (ladybird--buffers))
        (mapc #'ladybird--disconnect ladybird--conns)
        (delete-file log)))))

(ert-deftest ladybird-mock-test-elements ()
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (ladybird-console-buffer " *ladybird-test-console*")
         (inhibit-message t)
         (answers nil)
         (callback (lambda (value error) (push (or error value) answers)))
         buffer repl)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one" (ladybird-test-mock-host log)))
            (with-current-buffer buffer
              (ladybird-test-wait ladybird--conn (lambda () ladybird--canvas)))
            ;; As from emacsclient, in a buffer that shows no page.
            (with-temp-buffer
              (should (eq (ladybird-click "a") t))
              (should (eq (ladybird-fill "#q" "é") t))
              (should (eq (ladybird-wait-for "mock.later") t))
              (should (equal (should-error (ladybird-click "mock.missing" nil 0.1))
                             '(error "nothing matches mock.missing, after 100 ms")))
              (should (equal (should-error (ladybird-fill "[" "x"))
                             '(error "[ is not a selector"))))
            (with-current-buffer buffer
              (ladybird-screenshot nil "element" callback "b")
              (ladybird-test-wait ladybird--conn (lambda () answers))
              (should (file-exists-p (car answers)))
              (delete-file (car answers))
              (setq answers nil)
              ;; The REPL runs input, completes names and shows console output.
              (setq repl (ladybird-repl))
              (with-current-buffer repl
                (ladybird-test-wait (buffer-local-value 'ladybird--conn buffer)
                                    (lambda () (equal (buffer-string)
                                                      "console enabled\njs> ")))
                (goto-char (point-max))
                (insert "document.title")
                (comint-send-input)
                (ladybird-test-wait (buffer-local-value 'ladybird--conn buffer)
                                    (lambda () (string-suffix-p "\njs> " (buffer-string))))
                (should (equal (buffer-string) (concat "console enabled\njs> document.title\n"
                                                       "\"Mock: mock://one\"\njs> ")))
                ;; Names are asked for once they are needed, the case of
                ;; one in lower case aside, and nothing else is completed.
                (insert "document.b")
                (let ((sent (ladybird-test-log log)))
                  (should (= (nth 0 (ladybird--repl-complete)) (1- (point))))
                  (should (equal (ladybird-test-log log) sent)))
                (completion-at-point)
                (should (string-suffix-p "js> document.body" (buffer-string)))
                (insert ".x")
                (completion-at-point)
                (should (string-suffix-p "js> document.body.x" (buffer-string)))
                (delete-region (process-mark (get-buffer-process repl)) (point-max))
                (insert "document.u")
                (completion-at-point)
                (should (string-suffix-p "js> document.URL" (buffer-string))))
              (set-buffer buffer)
              ;; A wait ends with the view.
              (ladybird-wait-for "mock.missing" callback)
              (ladybird-goto-url "mock://close")
              (ladybird-test-wait ladybird--conn (lambda () answers))
              (should (equal answers '("the view is closed")))))
        (when (buffer-live-p repl)
          (kill-buffer repl))
        (when (get-buffer ladybird-console-buffer)
          (kill-buffer ladybird-console-buffer))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(ert-deftest ladybird-mock-test-no-hints ()
  ;; A server whose welcome lacks the feature gets nothing.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (let* ((log (make-temp-file "ladybird-mock" nil ".log"))
         (ladybird--conns nil)
         (ladybird--keepalive-timer nil)
         (ladybird--last-buffer nil)
         (ladybird-device-pixel-ratio 1.0)
         (inhibit-message t)
         buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (ladybird "mock://one"
                                   (ladybird-test-mock-host log "--no-hints"
                                                            "--no-eval"
                                                            "--no-elements")))
            (with-current-buffer buffer
              (ladybird-test-wait ladybird--conn (lambda () ladybird--canvas))
              (should-error (ladybird-follow-hint) :type 'user-error)
              (should-error (ladybird-eval "1") :type 'user-error)
              (should-error (ladybird-click "a") :type 'user-error)
              (should-not ladybird--hint)
              (ladybird--request ladybird--conn "request_selection"
                                 `((view . ,ladybird--view)) #'ignore)
              (ladybird-test-wait
               ladybird--conn
               (lambda () (seq-find (lambda (m) (equal (alist-get 'type m)
                                                       "request_selection"))
                                    (ladybird-test-log log))))
              (should-not (seq-find (lambda (m)
                                      (member (alist-get 'type m)
                                              '("hints" "eval" "click")))
                                    (ladybird-test-log log)))))
        (mapc #'kill-buffer (ladybird--buffers))
        (delete-file log)))))

(defmacro ladybird-render-test-with-default-socket (arguments &rest body)
  "Run BODY with a mock server on the default socket of a new runtime directory.
The server is started with ARGUMENTS.  `socket' is the socket, `server'
the server's process, `log' its log file and `logged' a function that
returns the messages of a type in it."
  (declare (indent 1) (debug t))
  `(let* ((runtime (make-temp-file "ladybird-runtime" t))
          (process-environment (cons (concat "XDG_RUNTIME_DIR=" runtime)
                                     process-environment))
          (socket (ladybird-default-socket))
          (log (make-temp-file "ladybird-mock" nil ".log"))
          (ladybird--conns nil)
          (ladybird--keepalive-timer nil)
          (ladybird--last-buffer nil)
          (ladybird-device-pixel-ratio 1.0)
          (ladybird-hosts nil)
          (ladybird-default-host nil)
          (ladybird-program "ladybird-no-such-program")
          (ladybird-reconnect t)
          (inhibit-message t)
          (logged (lambda (type)
                    (seq-filter (lambda (m) (equal (alist-get 'type m) type))
                                (ladybird-test-log log))))
          (server (make-process
                   :name "ladybird-test-mock" :buffer nil :noquery t
                   :command (list "python3" "-I" ladybird-test-mock "--fps" "0"
                                  "--log" log "--socket" socket ,@arguments))))
     (ignore logged)
     (save-window-excursion
       (unwind-protect
           (progn
             (with-timeout (10 (ert-fail "the mock server does not listen"))
               (while (not (ladybird--socket-live-p socket))
                 (sleep-for 0.05)))
             ,@body)
         (mapc #'kill-buffer (ladybird--buffers))
         (mapc #'ladybird--disconnect ladybird--conns)
         (delete-process server)
         (delete-file log)
         (delete-directory runtime t)))))

(ert-deftest ladybird-mock-test-stop-server ()
  ;; `ladybird-stop-server' asks with the number of pages of the server,
  ;; ends it, kills the page buffers and leaves no connection that is
  ;; dialled again.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (ladybird-render-test-with-default-socket ("--views" "1")
    (let* ((buffer (ladybird "mock://one"))
           (conn (buffer-local-value 'ladybird--conn buffer))
           (asked nil)
           (answer nil))
      (ladybird-test-wait conn (lambda ()
                                 (buffer-local-value 'ladybird--canvas buffer)))
      ;; NB: Batch Emacs dies of SIGPIPE when the update writes to the
      ;; connection of a server that has ended.
      (ladybird-render-test-update)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (prompt) (push prompt asked) answer)))
        ;; The server has a page that this Emacs shows no buffer of.
        (should-not (ladybird-render-test-messages
                      (call-interactively #'ladybird-stop-server)))
        (should (equal asked (list (format "Stop the server on %s and close \
its 2 pages? " socket))))
        (should (process-live-p server))
        (should (buffer-live-p buffer))
        (should (ladybird--ready-p conn))
        (setq answer t)
        (should (equal (ladybird-render-test-messages
                         (call-interactively #'ladybird-stop-server))
                       (list (format "ladybird: stopped the server on %s"
                                     socket)))))
      (should-not (buffer-live-p buffer))
      (should-not ladybird--conns)
      (should (eq (ladybird--conn-state conn) 'closed))
      (should-not (ladybird--conn-timer conn))
      (with-timeout (10 (ert-fail "the mock server did not exit"))
        (while (process-live-p server)
          (accept-process-output server 0.05)))
      (should (eql (process-exit-status server) 0))
      (should-not (ladybird--socket-live-p socket))
      (should (equal (mapcar (lambda (m) (alist-get 'type (alist-get 'message m)))
                             (funcall logged "_control"))
                     '("control_hello" "request_views" "control_hello"
                       "request_views" "shut_down")))
      (should-not (funcall logged "close_view"))
      ;; With no server it says so, without asking.
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (&rest _) (ert-fail "asked"))))
        (should (equal (ladybird-render-test-messages
                         (call-interactively #'ladybird-stop-server))
                       (list (format "ladybird: no server on %s" socket))))))))

(ert-deftest ladybird-mock-test-stop-server-unknown ()
  ;; A server without "shut_down" in its features stays, and so do the
  ;; page buffers and the connection.
  :tags '(mock)
  (skip-unless (executable-find "python3"))
  (ladybird-render-test-with-default-socket ("--no-shut-down")
    (let* ((buffer (ladybird "mock://one"))
           (conn (buffer-local-value 'ladybird--conn buffer)))
      (ladybird-test-wait conn (lambda ()
                                 (buffer-local-value 'ladybird--canvas buffer)))
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (&rest _) (ert-fail "asked"))))
        (should (equal (cadr (should-error (ladybird-stop-server t)
                                           :type 'user-error))
                       (format "The server on %s cannot be stopped from Emacs; \
end its process" socket))))
      (should (process-live-p server))
      (should (buffer-live-p buffer))
      (should (ladybird--ready-p conn))
      (should (equal (mapcar (lambda (m) (alist-get 'type (alist-get 'message m)))
                             (funcall logged "_control"))
                     '("control_hello"))))))

(provide 'ladybird-render-test)

;;; ladybird-render-test.el ends here
