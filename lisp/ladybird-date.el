;;; ladybird-date.el --- Read dates and times for Ladybird pages -*- lexical-binding: t; -*-

;; Copyright (c) 2026 Daniel Kraus <daniel@kraus.my>

;; Author: Daniel Kraus <daniel@kraus.my>
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is NOT part of GNU Emacs.

;;; Commentary:

;; `ladybird-date-read' reads the value of a date or time input.  For a
;; date it uses the prompt of Org, which has a calendar and shows the date
;; that the text stands for.  The text is read here: Org takes the default
;; for a word that it does not know, and a page would get that date.
;;
;; Dates and times are decoded times that have no time zone, like the
;; values of these inputs.

;;; Code:

(require 'cal-iso)
(require 'cl-lib)
(require 'org)
(require 'parse-time)
(require 'subr-x)
(require 'time-date)

;; Bound by `org-read-date' to the date chosen in its calendar.
(defvar org-ans1)
(defvar org-ans2)

(defconst ladybird-date--types
  (let ((date "[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9]")
        (time "[0-9][0-9]:[0-9][0-9]\\(?::[0-9][0-9]\\(?:\\.[0-9]+\\)?\\)?"))
    `(("date" "%Y-%m-%d" ,date)
      ("month" "%Y-%m" "[0-9]\\{4\\}-[0-9][0-9]")
      ("week" "%G-W%V" "[0-9]\\{4\\}-W[0-9][0-9]")
      ("time" "%H:%M" ,time)
      ("datetime-local" "%Y-%m-%dT%H:%M" ,(concat date "[T ]" time))))
  "Alist of the types of date and time inputs.
Each has the format of its values and a regexp for them.")

(defun ladybird-date--value (decoded type)
  "Return DECODED as the value of an input of TYPE."
  (pcase-let ((`(,second ,minute ,hour ,day ,month ,year . ,_) decoded))
    (format-time-string (concat (cadr (assoc type ladybird-date--types))
                                (and (member type '("time" "datetime-local"))
                                     (/= second 0)
                                     ":%S"))
                        (encode-time (list second minute hour day month year nil nil t))
                        t)))

(defun ladybird-date--local (decoded)
  "Return DECODED as a time in the local time zone."
  (encode-time (append (take 6 decoded) '(nil -1 nil))))

(defun ladybird-date--on (decoded year month day)
  "Return the time of day of DECODED on DAY of MONTH in YEAR."
  (append (take 3 decoded) (list day month year nil nil nil)))

;;;; Words

(defun ladybird-date--time-word (word bare)
  "Return (SECOND MINUTE HOUR) for WORD, or nil if it is no time of day.
With BARE it can be a number alone, such as 9 or 1430."
  (when (and (string-match (rx bos (group (** 1 2 digit))
                               (? (? ":") (group (= 2 digit))
                                  (? ":" (group (= 2 digit))))
                               (? (group (any "ap")) "m") eos)
                           word)
             (or bare (string-match-p "[:m]" word)))
    (let ((hour (string-to-number (match-string 1 word)))
          (minute (string-to-number (or (match-string 2 word) "0")))
          (second (string-to-number (or (match-string 3 word) "0")))
          (half (match-string 4 word)))
      (and (< minute 60) (< second 60)
           (if half (<= 1 hour 12) (< hour 24))
           (list second minute (if half
                                   (+ (mod hour 12) (if (equal half "p") 12 0))
                                 hour))))))

(defun ladybird-date--date-word (word type)
  "Return (KIND ARGUMENT...) for WORD, or nil if it is no part of a date.
KIND is `date' with a year, a month and a day, `week' with a year and a
week, `month', `year' or `number' with a number, or `relative' or
`weekday' with a word for `org-read-date-get-relative'.  A year that
WORD leaves out is nil.  TYPE is the type of the input."
  (let ((case-fold-search nil)
        (n (lambda (text) (and text (string-to-number text))))
        (y (lambda (text)
             (and text (if (length= text 2)
                           (org-small-year-to-year (string-to-number text))
                         (string-to-number text))))))
    (pcase word
      ((or "today" ".") '(relative "+0d"))
      ("tomorrow" '(relative "+1d"))
      ("yesterday" '(relative "-1d"))
      ((guard (assoc word parse-time-weekdays)) (list 'weekday (concat "+" word)))
      ((app (lambda (word) (cdr (assoc word parse-time-months)))
            (and month (pred identity)))
       (list 'month month))
      ;; Hours count from the default, which a doubled sign says.
      ((rx bos (let sign (any "-+")) (? (backref sign))
           (let count (** 1 4 digit)) "h" eos)
       (list 'relative (concat sign sign count "h")))
      ((rx bos (or "+" "++" "-" "--") (let count (** 0 4 digit)) (let unit (* alpha)) eos)
       (and (or (assoc unit parse-time-weekdays)
                (member unit '("d" "w" "m" "y"))
                (and (equal unit "") (not (equal count ""))))
            (list 'relative word)))
      ((rx bos (? (let year (= 4 digit)) "-") "w" (let week (** 1 2 digit)) eos)
       (list 'week (funcall n year) (funcall n week)))
      ((rx bos (** 1 2 digit) eos) (list 'number (funcall n word)))
      ((rx bos (or "19" "20") digit digit eos) (list 'year (funcall n word)))
      ((and (guard (equal type "month"))
            (or (rx bos (let year (= 4 digit)) "-" (let month (** 1 2 digit)) eos)
                (rx bos (let month (** 1 2 digit)) (any "./")
                    (let year (= 4 digit)) eos)))
       (list 'date (funcall n year) (funcall n month) 1))
      ((or (rx bos (let year (= 4 digit)) (let _mark (any "-./"))
               (let month (** 1 2 digit)) (backref _mark)
               (let day (** 1 2 digit)) eos)
           (rx bos (let day (** 1 2 digit)) "." (let month (** 1 2 digit)) "."
               (let year (? (or (= 4 digit) (= 2 digit)))) eos)
           (and (rx bos (let day (** 1 2 digit)) "." (let month (** 1 2 digit)) eos)
                (let year "")))
       (list 'date (and (not (equal year "")) (funcall y year))
             (funcall n month) (funcall n day)))
      ;; With slashes the month comes first, unless it cannot be one.  For a
      ;; month or a week two numbers could be that and its year.
      ((and (rx bos (let month (** 1 2 digit)) "/" (let day (** 1 2 digit))
                (? "/" (let year (or (= 4 digit) (= 2 digit)))) eos)
            (guard (or year (member type '("date" "datetime-local")))))
       (let ((month (funcall n month))
             (day (funcall n day)))
         (when (> month 12)
           (cl-rotatef month day))
         (list 'date (funcall y year) month day))))))

;;;; Dates

(defun ladybird-date--next (year month day type default now)
  "Return DAY of MONTH in YEAR at the time of DEFAULT, or nil.
There is none if MONTH has no such DAY.  Without YEAR or MONTH it is the
next such day from NOW on, or for an input of TYPE \"month\" the next
such month."
  (if year
      (and (calendar-date-is-valid-p (list month day year))
           (ladybird-date--on default year month day))
    ;; February 29 can be eight years away.
    (cl-loop for i from 0 to 96
             for months = (+ (decoded-time-month now) i -1)
             for this-year = (+ (decoded-time-year now) (/ months 12))
             for this-month = (1+ (% months 12))
             when (and (or (null month) (= month this-month))
                       (or (> i 0) (equal type "month")
                           (>= day (decoded-time-day now)))
                       (calendar-date-is-valid-p (list this-month day this-year)))
             return (ladybird-date--on default this-year this-month day))))

(defun ladybird-date--week (year week default now)
  "Return the monday of WEEK in YEAR at the time of DEFAULT, or nil.
There is none if YEAR has no such WEEK.  Without YEAR it is the next
such week from NOW on."
  (let ((this (calendar-iso-from-absolute
               (calendar-absolute-from-gregorian
                (list (decoded-time-month now) (decoded-time-day now)
                      (decoded-time-year now))))))
    (cl-loop for i from 0 to (if year 0 8)
             for iso-year = (or year (+ (nth 2 this) i))
             for iso = (list week 1 iso-year)
             for days = (calendar-iso-to-absolute iso)
             when (and (<= 1 week)
                       (equal (calendar-iso-from-absolute days) iso)
                       (or year (> i 0) (>= week (car this))))
             return (pcase-let ((`(,month ,day ,year)
                                 (calendar-gregorian-from-absolute days)))
                      (ladybird-date--on default year month day)))))

(defun ladybird-date--shift (word default now)
  "Return DEFAULT moved by WORD, which `org-read-date-get-relative' reads.
A single sign in WORD counts from the day of NOW."
  (pcase-let ((`(,count ,unit ,from-default)
               (org-read-date-get-relative word (ladybird-date--local now)
                                           (ladybird-date--local default))))
    (decoded-time-add (if from-default
                          default
                        (ladybird-date--on default (decoded-time-year now)
                                           (decoded-time-month now)
                                           (decoded-time-day now)))
                      (pcase unit
                        ("h" (make-decoded-time :hour count))
                        ("w" (make-decoded-time :day (* 7 count)))
                        ("m" (make-decoded-time :month count))
                        ("y" (make-decoded-time :year count))
                        (_ (make-decoded-time :day count))))))

(defun ladybird-date--day (dates type default now)
  "Return the day that DATES, results of `ladybird-date--date-word', make.
Return nil if they make none.  TYPE is the type of the input.  DEFAULT
gives the time of day and NOW is what the dates count from."
  (let ((number (cadr (assq 'number dates)))
        (month (cadr (assq 'month dates)))
        (year (cadr (assq 'year dates))))
    (pcase (mapcar #'car dates)
      ((or '(relative) '(weekday)) (ladybird-date--shift (cadar dates) default now))
      ('(date) (pcase-let ((`(,year ,month ,day) (cdar dates)))
                 (ladybird-date--next year month day type default now)))
      ('(week) (ladybird-date--week (cadar dates) (caddar dates) default now))
      ('(number) (pcase type
                   ("month" (ladybird-date--next nil number 1 type default now))
                   ("week" (ladybird-date--week nil number default now))
                   (_ (ladybird-date--next nil nil number type default now))))
      ((and '(number year) (guard (equal type "month")))
       (ladybird-date--next year number 1 type default now))
      ((and (or '(month) '(month year)) (guard (equal type "month")))
       (ladybird-date--next year month 1 type default now))
      ((or '(number month) '(month number) '(number month year) '(month number year))
       (ladybird-date--next year month number type default now))
      ;; A number after a weekday could be an hour.
      ((and `(weekday . ,rest)
            (guard (not (and (equal type "datetime-local") (equal rest '(number))))))
       (when-let* ((day (ladybird-date--day (cdr dates) type default now)))
         (and (= (cdr (assoc (substring (cadar dates) 1) parse-time-weekdays))
                 (calendar-day-of-week (list (decoded-time-month day)
                                             (decoded-time-day day)
                                             (decoded-time-year day))))
              day))))))

(defun ladybird-date--text (text type default now &optional chosen instead)
  "Return the time that TEXT, typed for an input of TYPE, stands for.
Return nil if TEXT has a word that is no part of a date or a time, or if
its words do not make one.  What it leaves out is that of DEFAULT, and
NOW is what it counts from.  CHOSEN is the date chosen in the calendar,
for a TEXT without a date or, with INSTEAD, in place of the date there."
  (setq text (thread-last
               ;; Only a time is left of a text whose date is replaced.
               (if (and instead (not (equal type "datetime-local"))) "" (downcase text))
               (replace-regexp-in-string "\\([0-9]\\)t\\([0-9]\\)" "\\1 \\2")
               (replace-regexp-in-string "\\([0-9]\\)[ \t]+\\([ap]m\\)\\_>" "\\1\\2")))
  (catch 'unknown
    (let (dates times)
      (dolist (word (split-string text "[ \t\n,]+" t))
        (if-let* ((time (ladybird-date--time-word word (equal type "time"))))
            (push time times)
          (push (or (ladybird-date--date-word word type)
                    (throw 'unknown nil))
                dates)))
      (when (or (cdr times)
                (and times (not (member type '("time" "datetime-local"))))
                ;; A time can only be moved by hours.
                (and dates (equal type "time")
                     (or times (cdr dates)
                         (not (string-suffix-p "h" (format "%s" (cadar dates)))))))
        (throw 'unknown nil))
      (when (and chosen (or instead (null dates)))
        (setq dates (list (cons 'date (mapcar #'string-to-number
                                              (split-string chosen "-"))))))
      (let ((day (if dates
                     (ladybird-date--day (nreverse dates) type default now)
                   default)))
        ;; A value has a year of four digits.
        (cond ((not (and day (<= 1000 (decoded-time-year day) 9999))) nil)
              (times (append (car times) (nthcdr 3 day)))
              (day))))))

(defun ladybird-date--parse (value type now)
  "Return the time that VALUE of an input of TYPE stands for, or nil.
NOW gives a time its day."
  (and (stringp value)
       (let ((case-fold-search nil))
         (string-match-p (concat "\\`\\(?:" (nth 2 (assoc type ladybird-date--types))
                                 "\\)\\'")
                         value))
       (ladybird-date--text (replace-regexp-in-string "\\.[0-9]+\\'" "" value)
                            type now now)))

;;;; Prompt

(defun ladybird-date--allowed-p (value first last)
  "Return non-nil if VALUE is between FIRST and LAST, which can be nil.
FIRST is after LAST for times around midnight."
  (let ((late (or (null first) (not (string< value first))))
        (early (or (null last) (not (string< last value)))))
    (if (and first last (string< last first))
        (or late early)
      (and late early))))

(defun ladybird-date--ask (type label problem text default now)
  "Read the date LABEL for an input of TYPE, with the initial TEXT.
PROBLEM, if non-nil, says what was wrong with TEXT.  DEFAULT is the date
for no text and NOW the present one.  Return a list of the text, the
date chosen in the calendar, if any, and whether that was chosen after
the text was typed."
  (if (or (equal type "time") (not org-read-date-popup-calendar))
      (list (string-trim
             (read-string (concat problem
                                  (format-prompt
                                   label (ladybird-date--value default type)))
                          text 'org-read-date-history)))
    (let* ((org-overriding-default-time nil)
           (org-read-date-analyze-futurep nil)
           (org-read-date-analyze-forced-year nil)
           ;; A list that no other prompt has, which may be open inside
           ;; this one or around it.
           (time (time-convert (ladybird-date--local default) 'list))
           (analyze (symbol-function 'org-read-date-analyze))
           (typed (or text ""))
           chosen instead
           (note (lambda (answer)
                   (let* ((date (or org-ans1 org-ans2))
                          (new (string-trim (string-remove-suffix (or date "") answer))))
                     (unless (equal date chosen)
                       (setq chosen date instead t))
                     (unless (equal new typed)
                       (setq typed new instead nil))
                     ;; This choice ended the prompt.
                     (when org-ans1
                       (setq instead t))))))
      (cl-letf (((symbol-function 'org-read-date-analyze)
                 (lambda (answer default-time decoded)
                   (if (not (eq default-time time))
                       (funcall analyze answer default-time decoded)
                     (funcall note answer)
                     (append (take 6 (or (ladybird-date--text typed type default now
                                                              chosen instead)
                                         default))
                             '(nil -1 nil))))))
        (minibuffer-with-setup-hook
            (lambda ()
              (add-hook 'post-command-hook
                        (lambda ()
                          (funcall note (concat (minibuffer-contents-no-properties)
                                                " " org-ans2)))
                        nil t))
          ;; The prompt of Org names a date itself.
          (org-read-date (equal type "datetime-local") t nil
                         (if (member label '("Date" "Date and time"))
                             (and problem (string-trim-right problem))
                           (concat problem label ":"))
                         time text)))
      (list typed chosen instead))))

(defun ladybird-date-read (type value min max)
  "Read the value of an input of TYPE in the minibuffer and return it.
TYPE is \"date\", \"month\", \"week\", \"time\" or \"datetime-local\".
VALUE is the one that it has, MIN and MAX are the first and the last
that the page takes; each can be empty.  An empty text keeps VALUE, or
without one stands for now, or for MIN or MAX if the page does not take
that.  A text that is not understood or not between MIN and MAX is asked
for again."
  (let* ((type (if (assoc type ladybird-date--types) type "date"))
         (now (cons 0 (cdr (decode-time))))
         (current (ladybird-date--parse value type now))
         (first (ladybird-date--parse min type now))
         (last (ladybird-date--parse max type now))
         (value-of (lambda (time) (and time (ladybird-date--value time type))))
         (first-value (funcall value-of first))
         (last-value (funcall value-of last))
         (now-value (funcall value-of now))
         (default (cond (current)
                        ((ladybird-date--allowed-p now-value first-value last-value) now)
                        ((and first (string< now-value first-value)) first)
                        (last)))
         (label (concat (pcase type
                          ("month" "Month")
                          ("week" "Week")
                          ("time" "Time")
                          ("datetime-local" "Date and time")
                          (_ "Date"))
                        (and first (concat " from " first-value))
                        (and last (concat " to " last-value))))
         text problem result)
    (while (not result)
      (pcase-let* ((`(,typed ,chosen ,instead)
                    (ladybird-date--ask type label problem text default now))
                   (time (ladybird-date--text typed type default now chosen instead)))
        (cond ((null time) (setq problem "Not understood.  "))
              ((and current (string-empty-p typed) (null chosen)
                    (eq time current))
               (setq result value))
              ((ladybird-date--allowed-p (funcall value-of time) first-value last-value)
               (setq result (funcall value-of time)))
              (t (setq problem "Out of range.  ")))
        (setq text typed)
        ;; A new prompt does not know what was chosen in this one.
        (when chosen
          (setq default (ladybird-date--text "" type default now chosen)))))
    result))

(provide 'ladybird-date)

;;; ladybird-date.el ends here
