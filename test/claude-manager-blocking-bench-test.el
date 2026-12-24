;;; claude-manager-blocking-bench-test.el --- How long session commands block  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Baseline and after measurement of change non-blocking-session-ops.  Each
;; case times how long the call to create or resume takes to return: that is
;; the time the user waits without being able to type.  A timer firing during
;; the call proves nothing: Emacs runs timers inside `accept-process-output'
;; and `sleep-for'.
;;
;; The calls pass a CALLBACK and return at once.  After the timed call the test
;; waits in real time (60 s at most) for the callback; whenever the operation
;; stops at CONFIRM it presses R on the row (`claude-manager-resume-session',
;; the question answered yes, the keychain password right) and times that call
;; too, as case "..., R".  Every timed call must take less than 50 ms and the
;; operation must end `ok'.  The measured part runs on the real clock and real
;; timers: the stub delays are real, and on the fake clock the grace of a
;; killed session would never end.  The time until the callback is reported
;; apart (it is not asserted).
;;
;; The ssh stub and the local `claude agents' stub are wrapped by a script that
;; sleeps CM_BENCH_DELAY seconds before each call.  Launching Claude Code is
;; replaced by a no-op: it is asynchronous and not part of the wait.
;;
;; Run: guix shell -m manifest.scm -- nice -n 20 emacs -Q --batch -L . -L test -l ert \
;;        -l test/claude-manager-blocking-bench-test.el \
;;        --eval "(ert-run-tests-batch-and-exit '(tag :bench))"
;; CM_BENCH_REPS (default 5) and CM_BENCH_DELAYS (default "0 2 5") tune it.
;; Each line of output starting with BENCH is one result.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-core nil t)
(require 'claude-manager-naming nil t)
(require 'claude-manager-commands nil t)

(defun claude-manager-bench--reps ()
  (string-to-number (or (getenv "CM_BENCH_REPS") "5")))

(defun claude-manager-bench--delays ()
  (mapcar #'string-to-number
          (split-string (or (getenv "CM_BENCH_DELAYS") "0 2 5"))))

(defun claude-manager-bench--wrapper (dir name target)
  "Write in DIR an executable NAME that sleeps $CM_BENCH_DELAY, then runs TARGET."
  (let ((file (expand-file-name name dir)))
    (with-temp-file file
      (insert "#!/bin/sh\n"
              "sleep \"${CM_BENCH_DELAY:-0}\"\n"
              (format "exec %s \"$@\"\n" (shell-quote-argument target))))
    (set-file-modes file #o755)
    file))

;;; Timing

(defconst claude-manager-bench--max-call 0.05
  "Seconds a command may take to return.")

(defvar claude-manager-bench--results nil
  "List of (CASE DELAY SECONDS CALLBACK-SECONDS), newest first.
CALLBACK-SECONDS is nil for a press of R.")

(defvar claude-manager-bench--failures nil
  "Strings that tell which case missed its criterion, newest first.")

(defmacro claude-manager-bench--real-time (&rest body)
  "Run BODY on the real clock and with real timers."
  (declare (indent 0))
  `(let ((claude-manager-clock-function #'float-time)
         (claude-manager-run-at-time-function #'run-at-time))
     ,@body))

(defun claude-manager-bench--record (case delay secs &optional cb-secs)
  "Record that CASE with DELAY took SECS to return; fail it if it took too long."
  (push (list case delay secs cb-secs) claude-manager-bench--results)
  (message "BENCH %s delay=%d %.3f%s" case delay secs
           (if cb-secs (format " callback=%.3f" cb-secs) ""))
  (when (>= secs claude-manager-bench--max-call)
    (push (format "%s, delay %d s: the call took %.3f s (limit %.2f s)"
                  case delay secs claude-manager-bench--max-call)
          claude-manager-bench--failures))
  (car claude-manager-bench--results))

(defun claude-manager-bench--press-r (id case delay)
  "Press R on the row of ID, time the call and record it as CASE, R."
  (unless (claude-manager-panel-buffer) (claude-manager-panel-open))
  (claude-manager-panel-refresh)
  (with-current-buffer (claude-manager-panel-buffer)
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
      (forward-line 1))
    (let* ((start (float-time))
           (_ (claude-manager-resume-session))
           (secs (- (float-time) start)))
      (claude-manager-bench--record (concat case ", R") delay secs))))

(defun claude-manager-bench--time (case delay start)
  "Time the call START under CASE and DELAY, and wait for the operation to end.
START is a function of a callback that starts the operation and returns the id
of its session.  Answer every pause with R."
  (let* ((status nil) (err nil) (cb-secs nil) (id nil) (row nil)
         (t0 (float-time))
         (deadline (+ t0 60))
         (callback (lambda (st _session e)
                     (setq status st err e cb-secs (- (float-time) t0)))))
    (setq id (funcall start callback))
    (setq row (claude-manager-bench--record case delay (- (float-time) t0)))
    (while (and (not status) (< (float-time) deadline))
      (claude-manager-test-wait-until
       (lambda () (or status (eq 'confirm (claude-manager-operation-step id))))
       (max 0.1 (- deadline (float-time))))
      (when (and (not status) (eq 'confirm (claude-manager-operation-step id)))
        (claude-manager-bench--press-r id case delay)))
    (setf (nth 3 row) cb-secs)
    (unless (eq 'ok status)
      (push (format "%s, delay %d s: ended %S (%S) instead of ok within 60 s"
                    case delay status err)
            claude-manager-bench--failures))
    status))

(defun claude-manager-bench--report ()
  "Print the median and the worst case of each CASE and DELAY."
  (let ((groups (make-hash-table :test #'equal))
        (callbacks (make-hash-table :test #'equal))
        keys)
    (dolist (r (reverse claude-manager-bench--results))
      (let ((k (list (nth 0 r) (nth 1 r))))
        (unless (gethash k groups) (push k keys))
        (push (nth 2 r) (gethash k groups))
        (when (nth 3 r) (push (nth 3 r) (gethash k callbacks)))))
    (cl-flet ((median (xs)
                (let* ((xs (sort (copy-sequence xs) #'<)) (n (length xs)))
                  (if (cl-oddp n) (nth (/ n 2) xs)
                    (/ (+ (nth (1- (/ n 2)) xs) (nth (/ n 2) xs)) 2.0)))))
      (dolist (k (nreverse keys))
        (let* ((xs (sort (copy-sequence (gethash k groups)) #'<))
               (cbs (gethash k callbacks)))
          (message "BENCH-SUMMARY | %s | %d s | %.3f | %.3f | %d | %s |"
                   (nth 0 k) (nth 1 k) (median xs) (car (last xs)) (length xs)
                   (if cbs (format "%.2f" (median cbs)) "-")))))))

(defmacro claude-manager-bench--no-launch (&rest body)
  "Run BODY with the launch of Claude Code replaced by a no-op."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'claude-manager-core--remote-launch) #'ignore)
             ((symbol-function 'claude-manager-core--launch) #'ignore))
     ,@body))

(defmacro claude-manager-bench--remote (env &rest body)
  "Run BODY with a fake remote whose ssh sleeps CM_BENCH_DELAY before each call.
ENV is a list of more stub environment entries; the keychain is locked when
it holds SSH_STUB_KEYCHAIN=locked."
  (declare (indent 1))
  `(claude-manager-remote-core-test-with
     :programs '("uname" "claude" "git" "security")
     :env ,env
     (let ((claude-manager-ssh-program
            (claude-manager-bench--wrapper
             (claude-manager-test-make-socket-dir) "ssh"
             claude-manager-remote-test-stub)))
       (claude-manager-bench--no-launch ,@body))))

(defun claude-manager-bench--seed-remote (claude-id)
  "Seed one dead remote session of CLAUDE-ID in a fresh registry; return its id."
  (clrhash claude-manager--registry)
  (setq claude-manager-core--started nil)
  (car (claude-manager-remote-core-test-seed
        (list :id (claude-manager-uuid) :claude-id claude-id
              :dir (claude-manager-remote-core-test-dir "proj") :name "api"))))

(defun claude-manager-bench--each-delay (fn)
  "Call FN with each delay, CM_BENCH_REPS times, with CM_BENCH_DELAY set."
  (dolist (delay (claude-manager-bench--delays))
    (let ((process-environment
           (cons (format "CM_BENCH_DELAY=%d" delay) process-environment)))
      (dotimes (_ (claude-manager-bench--reps))
        (funcall fn delay)))))

(defun claude-manager-bench--remote-path (name)
  "TRAMP name of a new directory NAME on the fake host."
  (claude-manager-remote-core-test-tramp
   (claude-manager-remote-core-test-dir name)))

(defun claude-manager-bench--resume (id)
  "Return the function of a callback that resumes ID and returns ID."
  (lambda (callback) (claude-manager-resume id callback) id))

(ert-deftest claude-manager-bench-remote-blocking ()
  "Remote create and resume: how long the call takes to return."
  :tags '(:bench)
  (setq claude-manager-bench--results nil
        claude-manager-bench--failures nil)
  ;; Create, resume with nothing alive, background, orphan, kill grace.
  (claude-manager-bench--remote nil
    (claude-manager-remote-core-test-ui nil t
      (claude-manager-bench--each-delay
       (lambda (delay)
         (claude-manager-bench--real-time
           (claude-manager-bench--time
            "create remote" delay
            (lambda (cb)
              (claude-manager-session-id
               (claude-manager-create
                (claude-manager-bench--remote-path "new") cb))))
           (let ((id (claude-manager-bench--seed-remote (claude-manager-uuid))))
             (claude-manager-bench--time
              "resume remote, nothing alive" delay
              (claude-manager-bench--resume id)))
           (let ((id (claude-manager-bench--seed-remote
                      claude-manager-test-bg-claude-id)))
             (claude-manager-remote-test-agents-install "background-pretty")
             (claude-manager-bench--time
              "resume remote, background" delay
              (claude-manager-bench--resume id)))
           (let* ((claude-id (claude-manager-uuid))
                  (id (claude-manager-bench--seed-remote claude-id)))
             (claude-manager-remote-test-spawn-orphan claude-id)
             (claude-manager-bench--time
              "resume remote, orphan" delay
              (claude-manager-bench--resume id)))
           (let* ((claude-id (claude-manager-uuid))
                  (id (claude-manager-bench--seed-remote claude-id)))
             (claude-manager-remote-test-spawn-orphan claude-id)
             (puthash id (claude-manager-now) claude-manager-core--killed-at)
             (claude-manager-bench--time
              "resume remote, within the grace" delay
              (claude-manager-bench--resume id))))))))
  ;; Verify the keychain password.
  (claude-manager-bench--remote
      '("SSH_STUB_UNAME=Darwin" "SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=locked"
        "SSH_STUB_KEYCHAIN_PASSWORD=Zq7-correct-pw")
    (let ((password-cache t) (password-cache-expiry 60))
      (claude-manager-remote-core-test-ui "Zq7-correct-pw" t
        (claude-manager-bench--each-delay
         (lambda (delay)
           (password-cache-remove claude-manager-remote-core-test--password-key)
           (claude-manager-bench--real-time
             (claude-manager-bench--time
              "create remote, locked keychain" delay
              (lambda (cb)
                (claude-manager-session-id
                 (claude-manager-create
                  (claude-manager-bench--remote-path "mac") cb)))))))
        (password-cache-remove claude-manager-remote-core-test--password-key))))
  (claude-manager-bench--report)
  (should-not (reverse claude-manager-bench--failures)))

(ert-deftest claude-manager-bench-local-blocking ()
  "Local resume: how long the call takes to return; local transcript read."
  :tags '(:bench)
  (setq claude-manager-bench--results nil
        claude-manager-bench--failures nil)
  (claude-manager-core-test-with
    (let* ((home (getenv "HOME"))
           (stub-dir (claude-manager-test-make-socket-dir))
           (_ (claude-manager-bench--wrapper stub-dir "claude"
                                             claude-manager-test-agents-stub))
           (exec-path (cons stub-dir exec-path))
           (process-environment
            (cons (concat "PATH=" stub-dir ":" (getenv "PATH"))
                  process-environment))
           (dir (make-temp-file "cm-bench-proj" t)))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
        (claude-manager-bench--no-launch
          (claude-manager-bench--each-delay
           (lambda (delay)
             (dolist (bg '(nil t))
               (clrhash claude-manager--registry)
               (setq claude-manager-core--started nil)
               (let ((id (claude-manager-uuid)))
                 (claude-manager-registry-save
                  (list (make-claude-manager-session
                         :id id :claude-session-id claude-manager-test-bg-claude-id
                         :dir dir :tags '("bench") :created 1700000000.0
                         :state 'idle)))
                 (claude-manager-startup)
                 (if bg
                     (claude-manager-test-agents-install home "background-pretty")
                   (claude-manager-test-agents-write home "[]"))
                 (claude-manager-bench--real-time
                   (claude-manager-bench--time
                    (if bg "resume local, background" "resume local, nothing alive")
                    delay
                    (claude-manager-bench--resume id))))))))))
    ;; Local transcript of 2 MiB: no stub delay applies.
    (let ((file (make-temp-file "cm-bench-transcript" nil ".jsonl"))
          (line (with-temp-buffer
                  (insert-file-contents
                   (expand-file-name "fixtures/transcripts/usage-main.jsonl"
                                     claude-manager-test-dir))
                  (buffer-string))))
      (with-temp-file file
        (while (< (buffer-size) (* 2 1024 1024)) (insert line)))
      (dotimes (_ (claude-manager-bench--reps))
        (let* ((start (float-time))
               (_ (should (claude-manager-naming-read-transcript file))))
          (claude-manager-bench--record "leer transcript local 2 MiB" 0
                                        (- (float-time) start))))
      (delete-file file)))
  (claude-manager-bench--report)
  (should-not (reverse claude-manager-bench--failures)))

(provide 'claude-manager-blocking-bench-test)
;;; claude-manager-blocking-bench-test.el ends here
