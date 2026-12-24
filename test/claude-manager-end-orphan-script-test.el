;;; claude-manager-end-orphan-script-test.el --- Tests for the end-orphan script  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T147-T154: the script of `claude-manager-core--end-orphan-script' run by
;; the real `dash' and `bash' against real process groups started with
;; `setsid'.  The script must work under both shells: dash rejects the `--'
;; before a negative pid that bash accepts.  A missing shell fails the test
;; (it never skips): add it to manifest.scm.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-core nil t)

(declare-function claude-manager-core--end-orphan-script "claude-manager-core")

(defvar claude-manager-core--end-orphan-wait)

(defconst claude-manager-end-orphan-test-cap 20
  "Seconds after which a shell running the script is killed.")

(defun claude-manager-end-orphan-test--shell (name)
  "Return the absolute path of shell NAME, or fail the test naming it."
  (or (executable-find name)
      (ert-fail (format "%s not found: add it to manifest.scm" name))))

(defvar claude-manager-end-orphan-test--seq 0
  "Counter that makes the argv marker of each spawned group unique.")

(defun claude-manager-end-orphan-test--spawn (body)
  "Start `setsid sh -c BODY' in its own session; return its process group id."
  (let* ((marker (format "cm-end-orphan-%d-%d" (emacs-pid)
                         (cl-incf claude-manager-end-orphan-test--seq)))
         (deadline (+ (float-time) 5))
         pgid)
    (call-process "sh" nil nil nil "-c"
                  "setsid \"$@\" </dev/null >/dev/null 2>&1 &"
                  "spawn" "sh" "-c" body marker)
    (while (and (not pgid) (< (float-time) deadline))
      (dolist (pid (list-system-processes))
        (let ((cl (claude-manager-remote-test--cmdline pid)))
          (when (and cl (equal (car cl) "sh") (equal (car (last cl)) marker))
            (setq pgid (alist-get 'pgrp (ignore-errors
                                          (process-attributes pid)))))))
      (unless pgid (sleep-for 0.02)))
    (or pgid (error "Process group for %s did not start" marker))))

(defun claude-manager-end-orphan-test--kill (pgid)
  "Send SIGKILL to the process group PGID, ignoring errors."
  (ignore-errors (signal-process (- pgid) 9)))

(defun claude-manager-end-orphan-test--wait-gone (pgid)
  "Wait up to 5 seconds until the group PGID has no live process."
  (let ((deadline (+ (float-time) 5)))
    (while (and (claude-manager-remote-test-group-alive-p pgid)
                (< (float-time) deadline))
      (sleep-for 0.02))))

(defun claude-manager-end-orphan-test--run (shell script)
  "Run SCRIPT with SHELL -c, capped; return (EXIT-CODE . SECONDS)."
  (let* ((start (float-time))
         (proc (make-process :name "cm-end-orphan" :command (list shell "-c" script)
                             :connection-type 'pipe :noquery t
                             :buffer nil :stderr nil))
         (deadline (+ start claude-manager-end-orphan-test-cap)))
    (while (and (process-live-p proc) (< (float-time) deadline))
      (accept-process-output proc 0.1))
    (when (process-live-p proc)
      (kill-process proc)
      (while (process-live-p proc) (accept-process-output proc 0.1)))
    (cons (process-exit-status proc) (- (float-time) start))))

(defconst claude-manager-end-orphan-test--loop "while :; do sleep 0.2; done")

(defmacro claude-manager-end-orphan-test-with-groups (specs &rest body)
  "Bind each (VAR SCRIPT) of SPECS to a spawned group's pgid around BODY.
Every group is killed with SIGKILL afterwards."
  (declare (indent 1))
  `(let (cm--pgids)
     (unwind-protect
         (let* ,(mapcar (lambda (s)
                          `(,(car s)
                            (let ((p (claude-manager-end-orphan-test--spawn
                                      ,(cadr s))))
                              (push p cm--pgids)
                              p)))
                        specs)
           ,@body)
       (mapc #'claude-manager-end-orphan-test--kill cm--pgids))))

(defun claude-manager-end-orphan-test--ends-a-live-group (shell-name)
  "Check the script run by SHELL-NAME ends a live group and spares a bystander."
  (let* ((shell (claude-manager-end-orphan-test--shell shell-name)))
    (claude-manager-end-orphan-test-with-groups
        ((target claude-manager-end-orphan-test--loop)
         (bystander claude-manager-end-orphan-test--loop))
      (let ((result (claude-manager-end-orphan-test--run
                     shell (claude-manager-core--end-orphan-script target))))
        (should (eql 0 (car result)))
        (should-not (claude-manager-remote-test-group-alive-p target))
        (should (claude-manager-remote-test-group-alive-p bystander))))))

(defun claude-manager-end-orphan-test--fails-when-term-is-ignored (shell-name)
  "Check the script run by SHELL-NAME exits 1 for a group ignoring TERM.
The wait is 1 s, so it must fail in [0.8, 3) s."
  (let* ((shell (claude-manager-end-orphan-test--shell shell-name)))
    (claude-manager-end-orphan-test-with-groups
        ((target (concat "trap '' TERM; "
                         claude-manager-end-orphan-test--loop)))
      (let ((result (let ((claude-manager-core--end-orphan-wait 1))
                      (claude-manager-end-orphan-test--run
                       shell (claude-manager-core--end-orphan-script target)))))
        (should (eql 1 (car result)))
        (should (>= (cdr result) 0.8))
        (should (< (cdr result) 3))
        (should (claude-manager-remote-test-group-alive-p target))))))

(defun claude-manager-end-orphan-test--succeeds-when-group-is-gone (shell-name)
  "Check the script run by SHELL-NAME exits 0 at once for a vanished group."
  (let* ((shell (claude-manager-end-orphan-test--shell shell-name)))
    (claude-manager-end-orphan-test-with-groups
        ((target claude-manager-end-orphan-test--loop))
      (let ((script (claude-manager-core--end-orphan-script target)))
        (claude-manager-end-orphan-test--kill target)
        (claude-manager-end-orphan-test--wait-gone target)
        (should-not (claude-manager-remote-test-group-alive-p target))
        (let ((result (claude-manager-end-orphan-test--run shell script)))
          (should (eql 0 (car result)))
          (should (< (cdr result) 2)))))))

(ert-deftest claude-manager-end-orphan-script-ends-a-live-group-under-dash ()
  "T147, T154: dash ends the group, exits 0 and spares another group."
  :tags '(:integration)
  (claude-manager-end-orphan-test--ends-a-live-group "dash"))

(ert-deftest claude-manager-end-orphan-script-ends-a-live-group-under-bash ()
  "T148, T154: bash ends the group, exits 0 and spares another group."
  :tags '(:integration)
  (claude-manager-end-orphan-test--ends-a-live-group "bash"))

(ert-deftest claude-manager-end-orphan-script-fails-after-the-wait-when-term-is-ignored-under-dash ()
  "T149 (wait 1 s): dash exits 1 after the wait and the group is still alive."
  :tags '(:integration)
  (claude-manager-end-orphan-test--fails-when-term-is-ignored "dash"))

(ert-deftest claude-manager-end-orphan-script-fails-after-the-wait-when-term-is-ignored-under-bash ()
  "T150 (wait 1 s): bash exits 1 after the wait and the group is still alive."
  :tags '(:integration)
  (claude-manager-end-orphan-test--fails-when-term-is-ignored "bash"))

(ert-deftest claude-manager-end-orphan-script-succeeds-at-once-for-a-vanished-group-under-dash ()
  "T151: dash exits 0 quickly when the group no longer exists."
  :tags '(:integration)
  (claude-manager-end-orphan-test--succeeds-when-group-is-gone "dash"))

(ert-deftest claude-manager-end-orphan-script-succeeds-at-once-for-a-vanished-group-under-bash ()
  "T152: bash exits 0 quickly when the group no longer exists."
  :tags '(:integration)
  (claude-manager-end-orphan-test--succeeds-when-group-is-gone "bash"))

(ert-deftest claude-manager-end-orphan-script-ends-the-children-of-the-group-leader-under-dash ()
  "T153: dash leaves no process of the group, children included."
  :tags '(:integration)
  (let ((shell (claude-manager-end-orphan-test--shell "dash")))
    (claude-manager-end-orphan-test-with-groups
        ((target (concat "sleep 300 & " claude-manager-end-orphan-test--loop)))
      (let ((result (claude-manager-end-orphan-test--run
                     shell (claude-manager-core--end-orphan-script target))))
        (should (eql 0 (car result)))
        (should-not (claude-manager-remote-test-group-alive-p target))))))

(provide 'claude-manager-end-orphan-script-test)
;;; claude-manager-end-orphan-script-test.el ends here
