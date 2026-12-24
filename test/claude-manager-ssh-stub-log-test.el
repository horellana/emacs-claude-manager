;;; claude-manager-ssh-stub-log-test.el --- Tests of the ssh stub call log  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T228-T230.  The stub log must stay readable while many stubs write to it
;; (change fix-ssh-stub-log-race): no reader sees a half-written record and no
;; two writers mix theirs, whether /bin/sh is dash or bash.  There is no
;; production code here: the subjects are test/bin/ssh-stub and
;; `claude-manager-remote-test-calls'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)

(defconst claude-manager-ssh-stub-log-test--count 80
  "Concurrent stub invocations in the stress test.")

(defun claude-manager-ssh-stub-log-test--arg (i)
  "Return a distinct argument of about 12 KiB for invocation I."
  (concat (format "arg-%03d-" i)
          (make-string 12000 (+ ?a (% i 26)))
          (format "-end-%03d" i)))

(defun claude-manager-ssh-stub-log-test--interpreter (name)
  "Absolute path of interpreter NAME, or nil for the stub's own shebang."
  (when name
    (or (executable-find name)
        (ert-fail (format "%s is not on PATH; the manifest must provide it" name)))))

(defun claude-manager-ssh-stub-log-test--start (interpreter args exit)
  "Start the stub (through INTERPRETER if non-nil) with ARGS and SSH_STUB_EXIT=EXIT."
  (let ((process-environment (cons (format "SSH_STUB_EXIT=%d" exit)
                                   process-environment)))
    (make-process
     :name "ssh-stub-log-test"
     :command (append (and interpreter (list interpreter))
                      (list claude-manager-remote-test-stub) args)
     :buffer nil :noquery t :connection-type 'pipe
     :sentinel #'ignore)))

(defun claude-manager-ssh-stub-log-test--stress (interpreter-name)
  "Run the stress scenario with the stub run by INTERPRETER-NAME (nil = shebang)."
  (let* ((n claude-manager-ssh-stub-log-test--count)
         (interp (claude-manager-ssh-stub-log-test--interpreter interpreter-name))
         (expected (cl-loop for i below n
                            collect (claude-manager-ssh-stub-log-test--arg i)))
         errors bad procs)
    (claude-manager-remote-test-with
      (let ((check
             (lambda ()
               (condition-case err
                   (dolist (c (claude-manager-remote-test-calls))
                     (let ((argv (plist-get c :argv)))
                       (unless (and (equal (length argv) 4)
                                    (member (car (last argv)) expected))
                         (push argv bad))))
                 (error (push err errors))))))
        (dotimes (i n)
          (push (claude-manager-ssh-stub-log-test--start
                 interp (list "-T" "host" "--"
                              (nth i expected))
                 (% i 7))
                procs))
        (let ((deadline (+ (float-time) 120)))
          (while (and (cl-some #'process-live-p procs)
                      (< (float-time) deadline))
            (funcall check)
            (accept-process-output nil 0.001)))
        (should-not (cl-some #'process-live-p procs))
        (funcall check)
        (should-not errors)
        (should-not bad)
        (let ((calls (claude-manager-remote-test-calls)))
          (should (= n (length calls)))
          (should (equal (sort (mapcar (lambda (c) (car (last (plist-get c :argv))))
                                       calls)
                               #'string<)
                         (sort (copy-sequence expected) #'string<)))
          (dolist (c calls)
            (should (equal '("-T" "host" "--")
                           (butlast (plist-get c :argv))))
            (should (integerp (plist-get c :exit)))))))))

(ert-deftest claude-manager-ssh-stub-log-stays-readable-under-concurrent-calls-with-the-default-shell ()
  "T228: 80 concurrent stub calls with 12 KiB arguments never break a concurrent reader; all are logged exactly."
  :tags '(:integration)
  (claude-manager-ssh-stub-log-test--stress nil))

(ert-deftest claude-manager-ssh-stub-log-stays-readable-under-concurrent-calls-with-bash ()
  "T228: the same stress scenario with the stub run by bash."
  :tags '(:integration)
  (claude-manager-ssh-stub-log-test--stress "bash"))

(ert-deftest claude-manager-ssh-stub-log-stays-readable-under-concurrent-calls-with-dash ()
  "T228: the same stress scenario with the stub run by dash."
  :tags '(:integration)
  (claude-manager-ssh-stub-log-test--stress "dash"))

(ert-deftest claude-manager-remote-test-calls-keeps-plists-in-call-order-with-exit-matched-by-pid ()
  "T229: calls come back as (:pid :argv :exit) plists, oldest first, each with its own exit code."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let (pids)
      (cl-loop for code in '(3 0 7 1)
               for k from 0
               do (let ((p (claude-manager-ssh-stub-log-test--start
                            nil (list "-T" "host" "--" (format "word-%d" k) "é ü")
                            code)))
                    (push (process-id p) pids)
                    (while (process-live-p p) (accept-process-output p 0.05))))
      (setq pids (nreverse pids))
      (let ((calls (claude-manager-remote-test-calls)))
        (should (equal pids (mapcar (lambda (c) (plist-get c :pid)) calls)))
        (should (equal '("-T" "host" "--" "word-0" "é ü")
                       (plist-get (car calls) :argv)))
        (should (equal '(3 0 7 1) (mapcar (lambda (c) (plist-get c :exit)) calls)))
        (should (equal '("word-0" "word-1" "word-2" "word-3")
                       (mapcar (lambda (c) (nth 3 (plist-get c :argv))) calls)))
        (dolist (c calls)
          (dolist (key '(:pid :argv :exit))
            (should (plist-member c key))))))))

(ert-deftest claude-manager-remote-test-log-is-a-directory-of-real-record-files ()
  "T230: after a call the log location is a directory holding regular record files, so a scan for secrets in it is not vacuous; no temporary file is left behind."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((p (claude-manager-ssh-stub-log-test--start
              nil '("-T" "host" "--" "word") 0)))
      (while (process-live-p p) (accept-process-output p 0.05)))
    (should (file-directory-p claude-manager-remote-test-log))
    (let ((files (cl-remove-if-not
                  #'file-regular-p
                  (directory-files-recursively
                   claude-manager-remote-test-log "" nil))))
      (should (>= (length files) 2))
      (should-not (cl-some (lambda (f) (string-prefix-p ".tmp" (file-name-nondirectory f)))
                           files))
      (should (cl-some
               (lambda (f)
                 (string-match-p (regexp-quote (base64-encode-string "word"))
                                 (or (claude-manager-remote-test--read-file f) "")))
               files)))))

(provide 'claude-manager-ssh-stub-log-test)
;;; claude-manager-ssh-stub-log-test.el ends here
