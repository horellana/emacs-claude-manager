;;; claude-manager-mode-line-nw-test.el --- The mode line indicator as Emacs renders it  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T16-T19.  `format-mode-line' returns "" under --batch, so one child
;; `emacs -nw' running test/claude-manager-mode-line-nw-driver.el renders every
;; case and each test reads its own section of the results.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-nw-test-helper)

(defvar claude-manager-mode-line-nw-test--results nil
  "Results of the child, once it has run to the end.")

(defun claude-manager-mode-line-nw-test--section (label)
  "The results of section LABEL of the child; fail if it did not complete."
  (unless claude-manager-mode-line-nw-test--results
    (unless (executable-find "script")
      (ert-fail "script is not installed"))
    (claude-manager-test-with-env
      (setq claude-manager-mode-line-nw-test--results
            (car (claude-manager-nw-test-run
                  "claude-manager-mode-line-nw-driver.el")))))
  (let ((section (cl-find label claude-manager-mode-line-nw-test--results
                          :key (lambda (f) (plist-get f :label))
                          :test #'equal)))
    (unless section
      (ert-fail (list "The child did not report this section" label
                      claude-manager-mode-line-nw-test--results)))
    (when (plist-get section :failure)
      (ert-fail (list "The section failed in the child" label
                      (plist-get section :failure))))
    section))

(defun claude-manager-mode-line-nw-test--check-mark (chars face)
  "CHARS, one plist per character of a mark, have FACE, a help text and a click."
  (should chars)
  (dolist (c chars)
    (should (memq face (plist-get c :faces)))
    (should (stringp (plist-get c :help)))
    (should (plist-get c :command))))

;;; T16

(ert-deftest claude-manager-mode-line-nw-renders-both-counts-with-faces-help-and-click ()
  "T16: what is rendered keeps the faces, the help text and the keymap."
  :tags '(:integration)
  (let ((r (claude-manager-mode-line-nw-test--section "t16")))
    (should (string-search " Claude !1 ✓2" (plist-get r :text)))
    (claude-manager-mode-line-nw-test--check-mark
     (plist-get r :waiting) 'claude-manager-state-needs-permission)
    (claude-manager-mode-line-nw-test--check-mark
     (plist-get r :finished) 'claude-manager-state-done)))

;;; T17

(ert-deftest claude-manager-mode-line-nw-coexists-with-whatever-global-mode-string-holds ()
  "T17: enabled, the other text and the indicator once; disabled, as before."
  :tags '(:integration)
  (let ((cases (plist-get (claude-manager-mode-line-nw-test--section "t17")
                          :cases)))
    (should (equal '("" "other" "other" "other" "alt" "other")
                   (mapcar (lambda (c) (plist-get c :before)) cases)))
    (dolist (c cases)
      (let ((label (plist-get c :initial))
            (before (plist-get c :before)))
        (should (equal (list label (concat before " Claude !1"))
                       (list label (plist-get c :enabled))))
        (should (equal (list label before)
                       (list label (plist-get c :after))))))))

;;; T18

(ert-deftest claude-manager-mode-line-nw-leaves-no-trace-with-nothing-pending ()
  "T18: enabled at zero, before and after showing one, renders as before."
  :tags '(:integration)
  (claude-manager-mode-line-nw-test--section "t18")
  (let ((r (claude-manager-mode-line-nw-test--section "t18-result")))
    (should (equal "other" (plist-get r :before)))
    (should (equal "other Claude !1" (plist-get r :shown)))
    (should (equal "other" (plist-get r :at-zero)))
    (should (equal "other" (plist-get r :at-zero-again)))))

;;; T19

(ert-deftest claude-manager-mode-line-nw-click-opens-the-panel-in-the-selected-window ()
  "T19: the command bound to mouse-1 on the rendered text opens the panel."
  :tags '(:integration)
  (let ((r (claude-manager-mode-line-nw-test--section "t19")))
    (should-not (plist-get r :panel-before))
    (should (equal "*claude-manager*" (plist-get r :clicked-buffer)))
    (should (equal "*claude-manager*" (plist-get r :selected-buffer)))
    (should (equal "claude-manager-panel-mode" (plist-get r :mode)))))

(provide 'claude-manager-mode-line-nw-test)
;;; claude-manager-mode-line-nw-test.el ends here
