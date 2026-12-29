;;; claude-manager-host-eat-nw-test.el --- Terminal size of eat sessions in a tty Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T22-T28.  eat resizes its process from redisplay, which only runs for real
;; frames, so each case starts `emacs -nw' under `script' (a pty of 40 rows by
;; 120 columns) with test/claude-manager-host-eat-nw-driver.el, which creates a
;; session on test/bin/size-reporter, changes the windows and writes, for each
;; step, the size the process sees (`stty size'), the size of eat's terminal
;; and the size of the window.  The three must agree.  A hard timeout kills the
;; child; the driver reports failures (a missing backend among them) in its
;; results file, which is where these tests read them.
;;
;; T28 repeats T24 with the old terminal package loaded in the child, its
;; window-resize optimization on and a session of its own open.  It is skipped
;; when that package is not installed.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-nw-test-helper)

;; The child runner lives in claude-manager-nw-test-helper.el.
(defalias 'claude-manager-host-eat-nw-test--run #'claude-manager-nw-test-run)

(defun claude-manager-host-eat-nw-test--measurements (results)
  "The measurements of RESULTS (the plists that carry a :window)."
  (cl-remove-if-not (lambda (f) (plist-member f :window)) results))

(defun claude-manager-host-eat-nw-test--agree (m)
  "Fail unless the process, eat and the window of measurement M have one size."
  (let ((rep (plist-get m :reporter))
        (eat (plist-get m :eat))
        (win (plist-get m :window)))
    (unless (and rep (equal rep eat) (equal rep win))
      (ert-fail (list "Sizes disagree (rows cols)" :at (plist-get m :label)
                      :process rep :eat eat :window win)))))

(defun claude-manager-host-eat-nw-test--sizes (results labels)
  "Check that RESULTS hold measurements labelled LABELS, all agreeing.
Return their sizes, in order."
  (let ((ms (claude-manager-host-eat-nw-test--measurements results)))
    (should (equal labels (mapcar (lambda (m) (plist-get m :label)) ms)))
    (mapcar (lambda (m)
              (claude-manager-host-eat-nw-test--agree m)
              (plist-get m :reporter))
            ms)))

(defun claude-manager-host-eat-nw-test--height-changes (results)
  "Assertions of T24 over RESULTS."
  (pcase-let ((`(,full ,split ,joined)
               (claude-manager-host-eat-nw-test--sizes
                results '("full" "split-below" "joined"))))
    (should (< (car split) (car full)))
    (should (= (cadr split) (cadr full)))
    (should (equal full joined))))

;;; T22-T26

(ert-deftest claude-manager-host-eat-nw-process-sees-the-window-of-a-session-shown-later ()
  "T22: started unshown and shown in a later step, process, terminal and window agree."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((r (car (claude-manager-host-eat-nw-test--run
                    "claude-manager-host-eat-nw-driver.el" "t22")))
           (sizes (claude-manager-host-eat-nw-test--sizes r '("shown-later"))))
      (should-not (equal '(24 80) (car sizes))))))

(ert-deftest claude-manager-host-eat-nw-process-sees-the-window-when-created-and-shown-in-one-command ()
  "T23: started and shown in the same callback, all three sizes agree and are not 24x80."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((r (car (claude-manager-host-eat-nw-test--run
                    "claude-manager-host-eat-nw-driver.el" "t23")))
           (sizes (claude-manager-host-eat-nw-test--sizes r '("shown-at-once"))))
      (should-not (equal '(24 80) (car sizes))))))

(ert-deftest claude-manager-host-eat-nw-process-follows-height-only-changes ()
  "T24: splitting below lowers the rows, deleting the other windows restores them; cols stay."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-host-eat-nw-test--height-changes
     (car (claude-manager-host-eat-nw-test--run
           "claude-manager-host-eat-nw-driver.el" "t24")))))

(ert-deftest claude-manager-host-eat-nw-process-follows-width-changes ()
  "T25: splitting to the right lowers the columns and keeps the rows."
  :tags '(:integration)
  (claude-manager-test-with-env
    (pcase-let ((`(,full ,split)
                 (claude-manager-host-eat-nw-test--sizes
                  (car (claude-manager-host-eat-nw-test--run
                        "claude-manager-host-eat-nw-driver.el" "t25"))
                  '("full" "split-right"))))
      (should (< (cadr split) (cadr full)))
      (should (= (car split) (car full))))))

(ert-deftest claude-manager-host-eat-nw-process-matches-the-new-window-when-shown-again-in-a-smaller-one ()
  "T26: shown, hidden, frame split, shown in the smaller window: the process matches it."
  :tags '(:integration)
  (claude-manager-test-with-env
    (pcase-let ((`(,full ,small)
                 (claude-manager-host-eat-nw-test--sizes
                  (car (claude-manager-host-eat-nw-test--run
                        "claude-manager-host-eat-nw-driver.el" "t26"))
                  '("full" "small-window"))))
      (should (< (car small) (car full))))))

;;; T27

(ert-deftest claude-manager-host-eat-nw-showing-and-splitting-a-finished-session-raises-no-error ()
  "T27: a session whose process exited can be shown and its window split without hook errors."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((r (car (claude-manager-host-eat-nw-test--run
                    "claude-manager-host-eat-nw-driver.el" "t27")))
           (m (cl-find "messages" r :key (lambda (f) (plist-get f :label))
                       :test #'equal)))
      (should m)
      (should (plist-get m :alive))
      (should-not (plist-get m :errors)))))

;;; Restarting a session in its buffer

(defun claude-manager-host-eat-nw-test--restart-run (scenario)
  "Run SCENARIO in a child Emacs; return its results."
  (car (claude-manager-host-eat-nw-test--run
        "claude-manager-host-eat-nw-driver.el" scenario)))

(defun claude-manager-host-eat-nw-test--record (results label)
  "Return the record of RESULTS labelled LABEL."
  (or (cl-find label results :key (lambda (f) (plist-get f :label)) :test #'equal)
      (ert-fail (list "No record" label results))))

(defun claude-manager-host-eat-nw-test--at-cursor (results label &optional windows)
  "Fail unless the WINDOWS (default 1) of record LABEL are at the cursor.
Each must show the buffer the session started with, with its point on the
cursor of the terminal (the end once the process ended), visible and not on
the first line."
  (let* ((record (claude-manager-host-eat-nw-test--record results label))
         (positions (plist-get record :positions)))
    (should (= (or windows 1) (length positions)))
    (dolist (p positions)
      (ert-info ((format "%s: %S" label p))
        (should (plist-get p :shows-session))
        (should (plist-get p :same-buffer))
        (should (plist-get p :at-cursor))
        (should (plist-get p :visible))
        (should (> (plist-get p :line) 1))))
    (should-not (plist-get record :errors))))

(ert-deftest claude-manager-host-eat-nw-a-restart-in-a-visible-window-stays-there-at-the-cursor ()
  "reuse T16: scrolled to the top of the dead buffer, the window follows the new run."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "restart-visible")))
      (should (equal 1 (plist-get (car (plist-get
                                        (claude-manager-host-eat-nw-test--record
                                         r "scrolled")
                                        :positions))
                                  :line)))
      (claude-manager-host-eat-nw-test--at-cursor r "restarted")
      (let ((sizes (claude-manager-host-eat-nw-test--sizes r '("restarted-size"))))
        (should-not (equal '(24 80) (car sizes)))))))

(ert-deftest claude-manager-host-eat-nw-a-restart-keeps-every-window-that-showed-the-buffer ()
  "reuse T17: two windows at different positions both show the new run at the cursor."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "restart-two-windows")))
      (should (equal '(1 8)
                     (mapcar (lambda (p) (plist-get p :line))
                             (plist-get (claude-manager-host-eat-nw-test--record
                                         r "scrolled")
                                        :positions))))
      (claude-manager-host-eat-nw-test--at-cursor r "restarted" 2)
      ;; eat picks one size for both windows.
      (let ((m (claude-manager-host-eat-nw-test--record r "restarted-size")))
        (should (plist-get m :reporter))
        (should (equal (plist-get m :reporter) (plist-get m :eat)))
        (should-not (equal '(24 80) (plist-get m :reporter)))))))

(ert-deftest claude-manager-host-eat-nw-a-hidden-buffer-reopens-at-the-cursor-with-switch-to-buffer ()
  "reuse T18: restarted twice while hidden, `switch-to-buffer' shows the cursor, not line 1."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-host-eat-nw-test--at-cursor
     (claude-manager-host-eat-nw-test--restart-run "hidden-switch")
     "shown-again")))

(ert-deftest claude-manager-host-eat-nw-a-hidden-buffer-reopens-at-the-cursor-with-previous-buffer ()
  "reuse T19: the same with `previous-buffer', which must still find the session."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-host-eat-nw-test--at-cursor
     (claude-manager-host-eat-nw-test--restart-run "hidden-previous")
     "shown-again")))

(ert-deftest claude-manager-host-eat-nw-a-position-chosen-after-the-first-display-is-respected ()
  "reuse T20: only the first display of each window is moved to the cursor."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "hidden-two-windows")))
      (claude-manager-host-eat-nw-test--at-cursor r "first")
      (dolist (label '("moved" "back"))
        (ert-info (label)
          (let ((p (car (plist-get (claude-manager-host-eat-nw-test--record r label)
                                   :positions))))
            (should (plist-get p :shows-session))
            (should (equal 6 (plist-get p :line))))))
      (claude-manager-host-eat-nw-test--at-cursor r "second"))))

(ert-deftest claude-manager-host-eat-nw-a-hidden-buffer-whose-new-run-already-ended-reopens-at-the-end ()
  "reuse T21: the new run ended while hidden: the window shows the end of the buffer."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-host-eat-nw-test--at-cursor
     (claude-manager-host-eat-nw-test--restart-run "hidden-ended")
     "shown-again")))

;;; Positions remembered outside the live windows, and positions to respect

(defun claude-manager-host-eat-nw-test--position (results label)
  "Return the only position of the record of RESULTS labelled LABEL."
  (let ((positions (plist-get (claude-manager-host-eat-nw-test--record
                               results label)
                              :positions)))
    (should (= 1 (length positions)))
    (car positions)))

(defun claude-manager-host-eat-nw-test--on-line (results label line)
  "Fail unless the window of record LABEL shows the session with point on LINE."
  (let ((p (claude-manager-host-eat-nw-test--position results label)))
    (ert-info ((format "%s: %S" label p))
      (should (plist-get p :shows-session))
      (should (plist-get p :same-buffer))
      (should (equal line (plist-get p :line))))))

(ert-deftest claude-manager-host-eat-nw-a-buffer-in-another-tab-reopens-at-the-cursor ()
  "reuse T34: restarted from another tab, going back shows the cursor, not line 1."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "other-tab")))
      (should (> (plist-get (claude-manager-host-eat-nw-test--position r "dead")
                            :line)
                 1))
      (claude-manager-host-eat-nw-test--at-cursor r "back"))))

(ert-deftest claude-manager-host-eat-nw-a-window-of-a-saved-configuration-reopens-at-the-cursor ()
  "reuse T35: its window was deleted at the restart; restoring it shows the cursor."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "saved-configuration")))
      (should (> (plist-get (claude-manager-host-eat-nw-test--position r "dead")
                            :line)
                 1))
      (claude-manager-host-eat-nw-test--at-cursor r "back"))))

(ert-deftest claude-manager-host-eat-nw-a-first-display-away-from-the-beginning-is-not-moved ()
  "reuse T36: shown after a restart at line 10, a new window and an old one stay there."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "chosen-position")))
      (claude-manager-host-eat-nw-test--on-line r "new-window" 10)
      (claude-manager-host-eat-nw-test--on-line r "old-window" 10))))

(ert-deftest claude-manager-host-eat-nw-a-window-that-kept-the-buffer-returns-to-the-beginning-it-left ()
  "reuse T36: visible at the restart, scrolled to line 1, left and shown again."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "top-of-visible")))
      (claude-manager-host-eat-nw-test--on-line r "top" 1)
      (claude-manager-host-eat-nw-test--on-line r "back" 1))))

(ert-deftest claude-manager-host-eat-nw-a-reopened-window-returns-to-the-beginning-it-left ()
  "reuse T36: first shown after the restart, scrolled to line 1, left and shown again."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (claude-manager-host-eat-nw-test--restart-run "top-of-reopened")))
      (claude-manager-host-eat-nw-test--at-cursor r "first")
      (claude-manager-host-eat-nw-test--on-line r "top" 1)
      (claude-manager-host-eat-nw-test--on-line r "back" 1))))

;;; T28

(ert-deftest claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use ()
  "T28: T24 again with the old package loaded, optimizing resizes, with a session of its own open."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((r (car (claude-manager-host-eat-nw-test--run
                   "claude-manager-host-eat-nw-claude-code.el"))))
      (when-let* ((skip (cl-find-if (lambda (f) (plist-get f :skip)) r)))
        (ert-skip (plist-get skip :skip)))
      (claude-manager-host-eat-nw-test--height-changes r))))

(provide 'claude-manager-host-eat-nw-test)
;;; claude-manager-host-eat-nw-test.el ends here
