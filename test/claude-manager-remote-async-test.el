;;; claude-manager-remote-async-test.el --- Tests for the asynchronous ssh core  -*- lexical-binding: t; -*-

;; T155-T165 (add-worktrees-column, 1.1 and 1.2): `claude-manager-remote--run-async'
;; runs a command locally (REMOTE nil, `sh -c') or through ssh (the stub of
;; test/bin/ssh-stub) without blocking Emacs, and `claude-manager-remote--run'
;; keeps its contract on top of it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-remote nil t)

(defvar claude-manager-remote--preflight-timeout)

(declare-function claude-manager-remote--run-async "claude-manager-remote")
(declare-function claude-manager-remote--run "claude-manager-remote")

(defconst claude-manager-remote-async-test--remote
  '(:user nil :host "box" :port nil)
  "Remote plist used with the ssh stub.")

(defun claude-manager-remote-async-test--await (remote command &optional input timeout cap)
  "Run COMMAND with `--run-async' and wait for the callback (at most CAP seconds).
Return (:result LIST :calls N :proc PROC :elapsed SECONDS)."
  (let* ((result nil) (calls 0) (t0 (float-time))
         (proc (claude-manager-remote--run-async
                remote command input (or timeout 10)
                (lambda (&rest r) (cl-incf calls) (setq result r)))))
    (claude-manager-test-wait-until (lambda () (> calls 0)) (or cap 10))
    (list :result result :calls calls :proc proc :elapsed (- (float-time) t0))))

(defun claude-manager-remote-async-test--stub-pid ()
  "Pid of the first ssh-stub call in the stub log."
  (plist-get (car (claude-manager-remote-test-calls)) :pid))

(defun claude-manager-remote-async-test--gone-p (pid &optional timeout)
  "Wait until process PID is no longer alive; non-nil if it went away."
  (claude-manager-test-wait-until
   (lambda () (not (claude-manager-remote-test-process-alive-p pid)))
   (or timeout 2)))

;;; Results

(ert-deftest claude-manager-remote-async-local-command-gives-exit-stdout-and-stderr-and-returns-before-it-ends ()
  "T155: REMOTE nil runs `sh -c'; the call returns a process before the command ends."
  :tags '(:integration)
  (let* ((result nil) (calls 0)
         (proc (claude-manager-remote--run-async
                nil "sleep 0.3; echo out; echo err >&2; exit 7" nil 10
                (lambda (&rest r) (cl-incf calls) (setq result r)))))
    (should (processp proc))
    (should (= 0 calls))
    (should (claude-manager-test-wait-until (lambda () (> calls 0))))
    (should (equal '(7 "out\n" "err\n") result))))

(ert-deftest claude-manager-remote-async-ssh-command-gives-the-same-triple-with-batch-options ()
  "T156: through the stub the result is the same and ssh is called non-interactively."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-remote-test-with
      (let ((r (claude-manager-remote-async-test--await
                claude-manager-remote-async-test--remote
                "echo out; echo err >&2; exit 7")))
        (should (equal '(7 "out\n" "err\n") (plist-get r :result)))
        (let ((argv (plist-get (car (claude-manager-remote-test-calls)) :argv)))
          (should (member "BatchMode=yes" argv))
          (should (member "ConnectTimeout=5" argv))
          (should (member "box" argv))
          (should (member "--" argv))
          (should-not (member "-tt" argv)))))))

(ert-deftest claude-manager-remote-async-input-reaches-stdin-locally-and-through-ssh ()
  "T157: INPUT is the stdin of the command; INPUT nil gives EOF at once."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-remote-test-with
      (dolist (remote (list nil claude-manager-remote-async-test--remote))
        (ert-info ((format "remote %S" remote))
          (should (equal '(0 "hello\nworld\n" "")
                         (plist-get (claude-manager-remote-async-test--await
                                     remote "cat" "hello\nworld\n")
                                    :result)))
          (let ((r (claude-manager-remote-async-test--await remote "cat" nil)))
            (should (equal '(0 "" "") (plist-get r :result)))
            (should (< (plist-get r :elapsed) 2))))))))

;;; Timeout

(ert-deftest claude-manager-remote-async-timeout-gives-nil-exit-and-leaves-no-process-behind ()
  "T70 (was T158): on the fake clock a local `sleep' is cut at TIMEOUT, not before, and no child survives."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (let* ((marker "4001.31") (calls 0) (result nil) (t0 (float-time))
             (proc (claude-manager-remote--run-async
                    nil (format "sleep %s; true" marker) nil 10
                    (lambda (&rest r) (cl-incf calls) (setq result r)))))
        (unwind-protect
            (progn
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-worktrees-test-live-pids-with marker))
                       3))
              (claude-manager-test-advance-clock 9.9)
              (claude-manager-test-settle 0.1)
              (should (= 0 calls))
              (should (process-live-p proc))
              (claude-manager-test-advance-clock 0.1)
              (should (claude-manager-test-wait-until (lambda () (> calls 0)) 2))
              (should (= 1 calls))
              (should (null (car result)))
              (should (claude-manager-test-wait-until
                       (lambda () (null (claude-manager-worktrees-test-live-pids-with marker)))
                       2))
              (claude-manager-test-advance-clock 30)
              (claude-manager-test-settle 0.1)
              (should (= 1 calls))
              (should (< (- (float-time) t0) 2.5)))
          (when (process-live-p proc) (delete-process proc))
          (dolist (pid (claude-manager-worktrees-test-live-pids-with marker))
            (ignore-errors (signal-process pid 9))))))))

(ert-deftest claude-manager-remote-async-callback-runs-exactly-once-whichever-ends-first ()
  "T71 (was T159, first half): after an exit the timeout timer is gone and never calls again."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (let ((calls 0))
        (claude-manager-remote--run-async nil "echo hi" nil 10
                                          (lambda (&rest _) (cl-incf calls)))
        (should (claude-manager-test-wait-until (lambda () (> calls 0)) 5))
        (should (null (claude-manager-test-fake-timers)))
        (claude-manager-test-advance-clock 20)
        (should (= 1 calls))))))

(ert-deftest claude-manager-remote-async-ssh-timeout-gives-nil-exit-and-kills-the-stub ()
  "T72 (was T160): on the fake clock a stub that sleeps 30 s is cut at TIMEOUT and is gone afterwards."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-env
      (claude-manager-test-with-clock 1000.0
        (claude-manager-remote-test-with
          :env '("SSH_STUB_SLEEP=30")
          (let ((calls 0) (result nil))
            (claude-manager-remote--run-async
             claude-manager-remote-async-test--remote "echo never" nil 10
             (lambda (&rest r) (cl-incf calls) (setq result r)))
            (should (claude-manager-test-wait-until
                     (lambda () (claude-manager-remote-async-test--stub-pid)) 3))
            (let ((pid (claude-manager-remote-async-test--stub-pid)))
              (claude-manager-test-advance-clock 10)
              (should (claude-manager-test-wait-until (lambda () (> calls 0)) 2))
              (should (= 1 calls))
              (should (null (car result)))
              (should (claude-manager-remote-async-test--gone-p pid)))))))))

(ert-deftest claude-manager-remote-async-ssh-connection-failure-gives-exit-255-quickly ()
  "T161: SSH_STUB_EXIT=255 reaches the callback as exit 255, without waiting."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-remote-test-with
      :env '("SSH_STUB_EXIT=255")
      (let ((r (claude-manager-remote-async-test--await
                claude-manager-remote-async-test--remote "echo never")))
        (should (eql 255 (car (plist-get r :result))))
        (should (< (plist-get r :elapsed) 2))))))

;;; Not blocking

(ert-deftest claude-manager-remote-async-does-not-block-emacs-during-a-long-command ()
  "T162: a 10 ms timer never gaps more than 100 ms while a 5 s command runs."
  :tags '(:integration)
  (let* ((probe (claude-manager-worktrees-test-start-gap-probe))
         (r (claude-manager-remote-async-test--await nil "sleep 5" nil 30 15))
         (gap (claude-manager-worktrees-test-stop-gap-probe probe)))
    (should (equal 0 (car (plist-get r :result))))
    (should (>= (plist-get r :elapsed) 4.9))
    (should (< gap 0.1))))

(ert-deftest claude-manager-remote-async-leaves-no-buffers-or-pipe-processes-after-many-calls ()
  "T163: after 20 calls (success, failure and timeout) nothing is left behind."
  :tags '(:integration)
  (let ((buffers-before (buffer-list))
        (processes-before (process-list))
        (done 0))
    (dotimes (i 20)
      (claude-manager-remote--run-async
       nil (pcase (mod i 4)
             (0 "echo ok")
             (1 "echo bad >&2; exit 3")
             (2 "sleep 4003.5")
             (_ "cat"))
       nil (if (= 2 (mod i 4)) 0.2 5)
       (lambda (&rest _) (cl-incf done))))
    (should (claude-manager-test-wait-until (lambda () (= done 20)) 8))
    (claude-manager-test-settle 0.5)
    (should (null (cl-set-difference (buffer-list) buffers-before)))
    (should (null (cl-set-difference (process-list) processes-before)))))

(ert-deftest claude-manager-remote-async-hostile-host-is-refused-before-starting-a-process ()
  "T164: a host that looks like an ssh option signals `user-error' and starts nothing."
  (let ((processes-before (process-list))
        (called nil))
    (should-error (claude-manager-remote--run-async
                   '(:user nil :host "-oProxyCommand=x" :port nil)
                   "echo hi" nil 1 (lambda (&rest _) (setq called t)))
                  :type 'user-error)
    (should (null (cl-set-difference (process-list) processes-before)))
    (claude-manager-test-settle 0.1)
    (should-not called)))

;;; The synchronous wrapper keeps its contract

(ert-deftest claude-manager-remote-run-waits-at-most-the-preflight-timeout-read-at-call-time ()
  "T165: rebinding the preflight timeout to 1 cuts a 30 s stub at about 1 s (exit nil)."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-remote-test-with
      :env '("SSH_STUB_SLEEP=30")
      (let* ((t0 (float-time))
             (result (let ((claude-manager-remote--preflight-timeout 1))
                       (claude-manager-remote--run
                        claude-manager-remote-async-test--remote "echo hi")))
             (elapsed (- (float-time) t0)))
        ;; The wrapper has always returned the "Process ... killed" text
        ;; Emacs puts in the buffer, so only the exit and the absence of real
        ;; output are part of the contract.
        (should (null (car result)))
        (should-not (string-match-p "hi" (nth 1 result)))
        (should (equal "" (nth 2 result)))
        (should (< elapsed 1.6))
        (should (>= elapsed 0.9))
        (let ((pid (claude-manager-remote-async-test--stub-pid)))
          (should pid)
          (should (claude-manager-remote-async-test--gone-p pid))))))
  (claude-manager-test-with-env
    (claude-manager-remote-test-with
      ;; The current wrapper leaves Emacs' "Process ... finished" lines after
      ;; the output, so the output is checked by prefix.
      (let ((result (claude-manager-remote--run
                     claude-manager-remote-async-test--remote
                     "echo out; echo err >&2")))
        (should (eql 0 (nth 0 result)))
        (should (string-prefix-p "out\n" (nth 1 result)))
        (should (string-prefix-p "err\n" (nth 2 result)))))))

(ert-deftest claude-manager-remote-run-times-out-on-real-time-inside-a-fake-clock-with-real-timers ()
  "T74: the synchronous wrapper still cuts a 30 s stub at the preflight timeout under real timers."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-env
      (claude-manager-test-with-clock 1000.0
        (claude-manager-test-with-real-timers
          (claude-manager-remote-test-with
            :env '("SSH_STUB_SLEEP=30")
            (let* ((t0 (float-time))
                   (result (let ((claude-manager-remote--preflight-timeout 1))
                             (claude-manager-remote--run
                              claude-manager-remote-async-test--remote "echo hi")))
                   (elapsed (- (float-time) t0)))
              (should (null (car result)))
              (should (>= elapsed 0.9))
              (should (< elapsed 1.6)))))))))

;;; Remote default-directory

(defconst claude-manager-remote-async-test--fake-dir
  "/ssh:nonexistent-host-for-test:/tmp/"
  "A TRAMP-looking directory handled only by the fake handler of the tests.")

(defvar claude-manager-remote-async-test--handler-ops nil
  "Operations the fake file-name handler was asked for, newest first.")

(defun claude-manager-remote-async-test--handler (operation &rest args)
  "Fake file-name handler: record OPERATION; processes are refused, the rest runs."
  (push operation claude-manager-remote-async-test--handler-ops)
  (if (memq operation '(make-process start-file-process process-file
                                     start-process shell-command))
      (error "Fake handler: process operation %s on a remote name" operation)
    (let ((inhibit-file-name-handlers
           (cons 'claude-manager-remote-async-test--handler
                 (and (eq inhibit-file-name-operation operation)
                      inhibit-file-name-handlers)))
          (inhibit-file-name-operation operation))
      (apply operation args))))

(defmacro claude-manager-remote-async-test-with-remote-default-dir (&rest body)
  "Run BODY in a buffer whose `default-directory' is a fake TRAMP name.
The fake handler records every operation in `--handler-ops'."
  (declare (indent 0))
  `(let ((claude-manager-remote-async-test--handler-ops nil)
         (file-name-handler-alist
          (cons (cons "\\`/ssh:nonexistent-host-for-test:"
                      #'claude-manager-remote-async-test--handler)
                file-name-handler-alist)))
     (with-temp-buffer
       (setq default-directory claude-manager-remote-async-test--fake-dir)
       ,@body)))

(defun claude-manager-remote-async-test--process-ops ()
  "Process operations the fake handler saw."
  (cl-intersection claude-manager-remote-async-test--handler-ops
                   '(make-process start-file-process process-file
                                  start-process shell-command)))

(ert-deftest claude-manager-remote-async-local-command-ignores-a-remote-default-directory ()
  "T226: REMOTE nil runs locally, with no file-name handler, whatever `default-directory' is."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-remote-async-test-with-remote-default-dir
      (let ((r (claude-manager-remote-async-test--await nil "pwd" nil 5 5)))
        (should (= 1 (plist-get r :calls)))
        (should (eql 0 (car (plist-get r :result))))
        (should (string-prefix-p "/" (nth 1 (plist-get r :result))))
        (should-not (string-prefix-p "/ssh:" (nth 1 (plist-get r :result))))
        (should-not (claude-manager-remote-async-test--process-ops))
        (when (fboundp 'tramp-list-connections)
          (should-not (tramp-list-connections)))))))

(ert-deftest claude-manager-remote-async-ssh-runs-locally-whatever-the-default-directory-is ()
  "T226: with a REMOTE the ssh client is started locally, not through a file-name handler."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-remote-test-with
      (claude-manager-remote-async-test-with-remote-default-dir
        (let ((r (claude-manager-remote-async-test--await
                  claude-manager-remote-async-test--remote "echo out" nil 5 5)))
          (should (= 1 (plist-get r :calls)))
          (should (equal '(0 "out\n" "") (plist-get r :result)))
          (should (= 1 (length (claude-manager-remote-test-calls))))
          (should-not (claude-manager-remote-async-test--process-ops))
          (when (fboundp 'tramp-list-connections)
            (should-not (tramp-list-connections))))))))

(provide 'claude-manager-remote-async-test)
;;; claude-manager-remote-async-test.el ends here
