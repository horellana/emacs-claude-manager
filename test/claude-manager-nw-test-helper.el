;;; claude-manager-nw-test-helper.el --- Run a scenario in a child `emacs -nw'  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Shared by the tests that need a real tty frame: each starts `emacs -nw'
;; under `script' (a pty of 40 rows by 120 columns) with a driver file of
;; test/, under a hard timeout.  The driver writes one sexp per line to the
;; file named by CM_NW_RESULTS, which is where the tests read them.  It ends
;; with (:done t) or (:skip REASON), and reports failures as (:error MESSAGE).
;; The callers run inside `claude-manager-test-with-env', which gives the child
;; a temporary HOME.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)

(defconst claude-manager-nw-test--root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defconst claude-manager-nw-test--timeout 30
  "Seconds a child Emacs may run.")

(defun claude-manager-nw-test--driver (name)
  (expand-file-name name claude-manager-test-dir))

(defun claude-manager-nw-test--read-results (file)
  "Return the sexps of FILE, oldest first."
  (when (file-exists-p file)
    (with-temp-buffer
      (let ((coding-system-for-read 'utf-8-unix))
        (insert-file-contents file))
      (goto-char (point-min))
      (let (forms)
        (condition-case nil
            (while t (push (read (current-buffer)) forms))
          (end-of-file nil))
        (nreverse forms)))))

(defun claude-manager-nw-test-run (driver &optional scenario)
  "Run DRIVER (a file name in test/) in a tty Emacs; return (RESULTS . OUTPUT).
SCENARIO is the value of CM_NW_SCENARIO.  Fail if the child does not finish,
or reports an error."
  (unless (executable-find "script") (ert-skip "script is not installed"))
  (let* ((results (expand-file-name "nw-results.eld" claude-manager-test-root))
         (process-environment
          (append (list (concat "CM_NW_RESULTS=" results))
                  (and scenario (list (concat "CM_NW_SCENARIO=" scenario)))
                  process-environment))
         (emacs (expand-file-name invocation-name invocation-directory))
         (cmd (format "stty rows 40 cols 120; TERM=xterm-256color exec %s -nw -Q -L %s -L %s -l %s"
                      (shell-quote-argument emacs)
                      (shell-quote-argument
                       (directory-file-name claude-manager-nw-test--root))
                      (shell-quote-argument (directory-file-name claude-manager-test-dir))
                      (shell-quote-argument
                       (claude-manager-nw-test--driver driver))))
         (out (generate-new-buffer " *cm-nw-out*"))
         (proc (make-process :name "cm-nw" :buffer out
                             :command (list "script" "-qec" cmd "/dev/null")
                             :connection-type 'pipe :noquery t))
         (finished nil))
    (unwind-protect
        (progn
          (setq finished
                (claude-manager-test-wait-for-process
                 proc claude-manager-nw-test--timeout))
          (let ((forms (claude-manager-nw-test--read-results results))
                (output (with-current-buffer out (buffer-string))))
            (unless finished
              (ert-fail (list "The child Emacs did not finish in time"
                              :results forms :output (claude-manager-nw-test--tail output))))
            (dolist (f forms)
              (when (plist-get f :error)
                (ert-fail (list "The child Emacs reported an error"
                                :error (plist-get f :error)))))
            (unless (cl-find-if (lambda (f) (or (plist-get f :done)
                                                (plist-get f :skip)))
                                forms)
              (ert-fail (list "The child Emacs ended without finishing its scenario"
                              :results forms :output (claude-manager-nw-test--tail output))))
            (cons forms output)))
      (when (process-live-p proc)
        (ignore-errors (signal-process proc 'SIGKILL)))
      (kill-buffer out))))

(defun claude-manager-nw-test--tail (string)
  "Last 400 characters of STRING."
  (substring string (max 0 (- (length string) 400))))

(provide 'claude-manager-nw-test-helper)
;;; claude-manager-nw-test-helper.el ends here
