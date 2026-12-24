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
