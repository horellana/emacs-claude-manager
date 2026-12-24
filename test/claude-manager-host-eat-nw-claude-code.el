;;; claude-manager-host-eat-nw-claude-code.el --- Driver for the claude-code.el independence case  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Not a test: loaded by `emacs -nw -l' from claude-manager-host-eat-nw-test.el
;; (T28).  Loads claude-code.el when installed, turns its window-resize
;; optimization on, opens one of its own sessions, then runs the T24 scenario on
;; a claude-manager session.  When claude-code.el is not installed it writes
;; (:skip REASON) and exits.  Needs CM_NW_RESULTS as the other driver does.

;;; Code:

(require 'claude-manager-host-eat-nw-driver)

(defvar claude-code-optimize-window-resize)
(defvar claude-code-program)
(defvar claude-code-program-switches)

(defun claude-manager-host-eat-nw-claude-code--open-own-session ()
  "Open a session of claude-code.el itself, on a stub that never exits."
  (let* ((dir (expand-file-name "own" (getenv "HOME")))
         (default-directory (file-name-as-directory dir))
         (claude-code-program (claude-manager-host-eat-nw--bin "term-stub"))
         (claude-code-program-switches nil))
    (make-directory dir t)
    (cl-letf (((symbol-function 'claude-code--directory)
               (lambda () default-directory))
              ((symbol-function 'claude-code--prompt-for-instance-name)
               (lambda (&rest _) "own")))
      (claude-code--start nil nil))
    (unless (cl-find-if (lambda (b) (string-prefix-p "*claude:" (buffer-name b)))
                        (buffer-list))
      (error "The claude-code.el session did not open"))
    (delete-other-windows)))

(if (not (locate-library "claude-code"))
    (progn (claude-manager-host-eat-nw--record
            :skip "claude-code.el is not installed")
           (kill-emacs 0))
  (require 'claude-code)
  (setq claude-code-optimize-window-resize t)
  (claude-manager-host-eat-nw-run
   't24 #'claude-manager-host-eat-nw-claude-code--open-own-session))

;;; claude-manager-host-eat-nw-claude-code.el ends here
