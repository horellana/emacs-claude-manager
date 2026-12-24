;;; claude-manager-worktrees-test-helper.el --- Helpers for the WT column tests  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Infrastructure shared by the tests of the `add-worktrees-column' change:
;;
;; - a real git repository builder (`-make-repo', `-add-worktree', `-write');
;; - a fake runner for `claude-manager-worktrees-runner-function' that records
;;   every call (REMOTE DIR MODE CALLBACK) and lets the test answer it when it
;;   wants, so scheduling can be checked without processes;
;; - a clock that follows real time plus an offset, so a test can "move" the
;;   clock and still translate the absolute time of a timer to fake time;
;; - helpers to fire the timers of the scheduler and a probe that measures the
;;   longest gap of a 10 ms timer (an Emacs that is not blocked has small gaps).
;;
;; Macros, from the lightest to the most complete:
;;
;;   `-with-cleanup'  resets the worktrees state around BODY, cancels the timers
;;                    BODY created and rebinds timeout and interval to 30/60.
;;   `-with-runner'   `-with-cleanup' plus the fake runner.
;;   `-with-env'      `-with-cleanup' plus a temp HOME, git environment, an
;;                    empty registry and no hooks; the real runner is used.
;;   `-with'          `-with-env' plus the fake runner and a movable clock
;;                    that starts at 1000.0.
;;
;; A missing tool (git, du) fails the test, it never skips it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-worktrees nil t)
(require 'claude-manager-panel nil t)
(require 'claude-manager-events nil t)

(defvar claude-manager-worktrees-runner-function)
(defvar claude-manager-worktrees-timeout)
(defvar claude-manager-worktrees-interval)
(defvar claude-manager-clock-function)
(defvar claude-manager--registry)
(defvar claude-manager-redraw-functions)
(defvar claude-manager-session-event-functions)
(defvar claude-manager-events--redraw-timer)
(defvar claude-manager-panel--tick-timer)

(declare-function claude-manager-worktrees-reset "claude-manager-worktrees")
(declare-function claude-manager-worktrees-schedule "claude-manager-worktrees")
(declare-function claude-manager-worktrees-note-event "claude-manager-worktrees")

;;; Temp layout

(defvar claude-manager-worktrees-test--base nil
  "Real path of the directory of the current test, or nil outside `-with-env'.")

(defvar claude-manager-worktrees-test--seq 0)

(defun claude-manager-worktrees-test-path (&rest components)
  "Return the absolute path of COMPONENTS under the base directory of the test."
  (apply #'file-name-concat claude-manager-worktrees-test--base components))

(defun claude-manager-worktrees-test-mkdir (&rest components)
  "Create the directory of COMPONENTS under the base; return its path."
  (let ((dir (apply #'claude-manager-worktrees-test-path components)))
    (make-directory dir t)
    dir))

(defun claude-manager-worktrees-test-write (path kib)
  "Write a file of KIB KiB of real data at PATH (parents are created)."
  (make-directory (file-name-directory path) t)
  (let ((coding-system-for-write 'no-conversion))
    (with-temp-file path
      (set-buffer-multibyte nil)
      (insert (make-string (* 1024 kib) ?x))))
  path)

;;; Git

(defun claude-manager-worktrees-test-git (dir &rest args)
  "Run git ARGS in DIR and return its output; fail the test if git fails."
  (unless (executable-find "git")
    (ert-fail "git not found: add it to manifest.scm"))
  (with-temp-buffer
    (let ((exit (apply #'call-process "git" nil t nil
                       "-C" dir
                       "-c" "user.name=t" "-c" "user.email=t@example.com"
                       "-c" "commit.gpgsign=false"
                       "-c" "init.defaultBranch=main"
                       args)))
      (unless (eql exit 0)
        (ert-fail (format "git %S failed (%s): %s" args exit (buffer-string))))
      (buffer-string))))

(defun claude-manager-worktrees-test-make-repo (&rest components)
  "Create a git repository with one commit at COMPONENTS; return its path."
  (let ((repo (apply #'claude-manager-worktrees-test-mkdir components)))
    (claude-manager-worktrees-test-git repo "init" "-q")
    (claude-manager-worktrees-test-git repo "commit" "-q" "--allow-empty"
                                       "-m" "init")
    repo))

(defun claude-manager-worktrees-test-add-worktree (repo path)
  "Add a git worktree of REPO at PATH on a new branch; return PATH."
  (claude-manager-worktrees-test-git
   repo "worktree" "add" "-q" "-b"
   (format "wt-branch-%d" (cl-incf claude-manager-worktrees-test--seq))
   path)
  path)

(defmacro claude-manager-worktrees-test-with-git-env (&rest body)
  "Run BODY with an environment in which git ignores system configuration."
  (declare (indent 0))
  `(let ((process-environment
          (append (list "GIT_CONFIG_NOSYSTEM=1" "GIT_TERMINAL_PROMPT=0")
                  process-environment)))
     ,@body))

;;; Clock that can be moved

(defvar claude-manager-worktrees-test--offset 0.0
  "Seconds added to real time by the test clock.")

(defun claude-manager-worktrees-test--clock ()
  (+ (float-time) claude-manager-worktrees-test--offset))

;; A timer is armed with a delay computed from the test clock at that moment, so
;; its absolute time only means something under the offset that was current
;; then.  Timers are therefore observed (their due time in test-clock seconds
;; is recorded) before the clock moves and when asked.
(defvar claude-manager-worktrees-test--timer-dues nil
  "Alist (TIMER . DUE) of scheduler timers seen, DUE in test-clock seconds.")

(defun claude-manager-worktrees-test--observe-timers ()
  "Record the due time, in test-clock seconds, of every scheduler timer not seen."
  (dolist (tm (cl-remove-if #'consp (claude-manager-worktrees-test-schedule-timers)))
    (unless (assq tm claude-manager-worktrees-test--timer-dues)
      (push (cons tm (+ (float-time (timer--time tm))
                        claude-manager-worktrees-test--offset))
            claude-manager-worktrees-test--timer-dues))))

(defun claude-manager-worktrees-test-timer-due (timer)
  "The due time of scheduler TIMER in test-clock seconds, as armed."
  (claude-manager-worktrees-test--observe-timers)
  (if (consp timer)
      (car timer)                       ; a fake timer: (DUE FN . ARGS)
    (cdr (assq timer claude-manager-worktrees-test--timer-dues))))

(defun claude-manager-worktrees-test-set-clock (time)
  "Make the test clock read TIME now; it keeps moving with real time."
  (claude-manager-worktrees-test--observe-timers)
  (setq claude-manager-worktrees-test--offset (- time (float-time))))

;;; Fake runner

(defvar claude-manager-worktrees-test--calls nil
  "Calls of the fake runner, newest first: plists (:remote :dir :mode :callback :answered).")

(defun claude-manager-worktrees-test--runner (remote dir mode callback)
  "Fake `claude-manager-worktrees-runner-function': record the call, do nothing."
  (push (list :remote remote :dir dir :mode (intern (format "%s" mode))
              :callback callback :answered nil)
        claude-manager-worktrees-test--calls)
  nil)

(defun claude-manager-worktrees-test-calls (&optional mode)
  "Calls of the fake runner so far, oldest first; only of MODE when given."
  (cl-remove-if-not (lambda (c) (or (null mode) (eq mode (plist-get c :mode))))
                    (reverse claude-manager-worktrees-test--calls)))

(defun claude-manager-worktrees-test-pending (&optional mode)
  "Calls of the fake runner not answered yet (of MODE when given), oldest first."
  (cl-remove-if (lambda (c) (plist-get c :answered))
                (claude-manager-worktrees-test-calls mode)))

(defun claude-manager-worktrees-test-answer (call exit stdout &optional stderr)
  "Answer CALL as the process would: EXIT, STDOUT, STDERR."
  (plist-put call :answered t)
  (funcall (plist-get call :callback) exit stdout (or stderr "")))

(defun claude-manager-worktrees-test-answer-resolve (call common)
  "Answer the resolve CALL with COMMON, or NOREPO when COMMON is `norepo'."
  (claude-manager-worktrees-test-answer
   call 0 (if (eq common 'norepo) "NOREPO\n" (format "COMMON %s\n" common))))

(defun claude-manager-worktrees-test-measure-output (common wts &optional inside)
  "Output of a successful measure: COMMON, one WT line per (KB . PATH) of WTS."
  (concat (format "COMMON %s\n" common)
          (mapconcat (lambda (w) (format "WT %d %s\n" (car w) (cdr w))) wts "")
          (if inside (format "INSIDE %s\n" inside) "")))

(defun claude-manager-worktrees-test-answer-measure (call common wts)
  "Answer the measure CALL successfully: COMMON and WTS, a list of (KB . PATH)."
  (claude-manager-worktrees-test-answer
   call 0 (claude-manager-worktrees-test-measure-output common wts)))

(defun claude-manager-worktrees-test-fail (call &optional exit)
  "Answer CALL as a failure (EXIT, default 255, no output)."
  (claude-manager-worktrees-test-answer call (or exit 255) ""))

;;; Timers

(defun claude-manager-worktrees-test-schedule-timers ()
  "Timers that run the scheduler: real ones in `timer-list' and fake ones.
A fake timer is the list (DUE FN . ARGS) of `claude-manager-test-fake-timers'."
  (append (cl-remove-if-not (lambda (tm)
                              (eq (timer--function tm)
                                  #'claude-manager-worktrees-schedule))
                            timer-list)
          (cl-remove-if-not (lambda (e)
                              (eq (cadr e) #'claude-manager-worktrees-schedule))
                            (claude-manager-test-fake-timers))))

(defun claude-manager-worktrees-test-fire ()
  "Run every timer that is due now, a few rounds (chains of `run-at-time 0')."
  (dotimes (_ 4) (claude-manager-test-run-timers)))

(defun claude-manager-worktrees-test-fire-all ()
  "Fire every scheduler timer now, due or not, then the due ones.
The scheduler decides by the test clock, so firing early is harmless: the
tests move the clock first, as the passing of time."
  (dolist (tm (claude-manager-worktrees-test-schedule-timers))
    (if (consp tm)
        ;; The scheduler disarms (cancels) its own timer when it runs.
        (apply (cadr tm) (cddr tm))
      (when (memq tm timer-list)
        (cancel-timer tm)
        (apply (timer--function tm) (timer--args tm)))))
  (claude-manager-worktrees-test-fire))

(defun claude-manager-worktrees-test-wait (pred &optional timeout)
  "Run due timers and process output until PRED is non-nil or TIMEOUT (default 8)."
  (claude-manager-test-wait-until
   (lambda () (claude-manager-test-run-timers) (funcall pred))
   (or timeout 8)))

(defun claude-manager-worktrees-test-start-gap-probe ()
  "Start a 10 ms repeating timer and return the probe for `-stop-gap-probe'."
  (let* ((probe (vector (float-time) 0.0 nil))
         (timer (run-with-timer
                 0.01 0.01
                 (lambda ()
                   (let* ((now (float-time)) (gap (- now (aref probe 0))))
                     (aset probe 0 now)
                     (when (> gap (aref probe 1)) (aset probe 1 gap)))))))
    (aset probe 2 timer)
    probe))

(defun claude-manager-worktrees-test-stop-gap-probe (probe)
  "Stop PROBE and return the longest gap, in seconds, between two firings."
  (cancel-timer (aref probe 2))
  (max (aref probe 1) (- (float-time) (aref probe 0))))

;;; Sessions

(defun claude-manager-worktrees-test-session (dir &optional state)
  "Register and return a session in DIR (nil for none) in STATE (default idle)."
  (let ((n (cl-incf claude-manager-worktrees-test--seq)))
    (claude-manager-session-register
     (make-claude-manager-session
      :id (format "wt-%d" n) :claude-session-id (format "cid-%d" n)
      :dir dir :state (or state 'idle) :changed-at 1.0))))

(defun claude-manager-worktrees-test-prime (session common wts)
  "Drive SESSION through resolution to COMMON and one measure answering WTS.
WTS is a list of (KB . PATH).  Resolve and measure calls that the scheduler
makes are answered; a measure is only answered if the scheduler asks for one."
  (claude-manager-worktrees-test-fire)
  (claude-manager-worktrees-note-event session)
  (claude-manager-worktrees-test-fire)
  (dolist (c (claude-manager-worktrees-test-pending 'resolve))
    (claude-manager-worktrees-test-answer-resolve c common))
  (claude-manager-worktrees-test-fire)
  (dolist (c (claude-manager-worktrees-test-pending 'measure))
    (claude-manager-worktrees-test-answer-measure c common wts))
  (claude-manager-worktrees-test-fire))

(defun claude-manager-worktrees-test-rows ()
  "Rows of the panel as (ID . COLUMNS)."
  (with-current-buffer (claude-manager-panel-buffer)
    (save-excursion
      (goto-char (point-min))
      (let (rows)
        (while (not (eobp))
          (when-let* ((id (tabulated-list-get-id)))
            (push (cons id (append (tabulated-list-get-entry) nil)) rows))
          (forward-line 1))
        (nreverse rows)))))

;;; Processes

(defun claude-manager-worktrees-test-live-pids-with (marker)
  "Pids of live processes whose command line has an argument containing MARKER."
  (cl-remove-if-not
   (lambda (pid)
     (and (claude-manager-remote-test-process-alive-p pid)
          (cl-some (lambda (arg) (string-search marker arg))
                   (claude-manager-remote-test--cmdline pid))))
   (list-system-processes)))

;;; Environments

(defmacro claude-manager-worktrees-test-with-cleanup (&rest body)
  "Run BODY with clean worktrees state; undo its timers and processes after."
  (declare (indent 0))
  `(let ((claude-manager-worktrees-timeout 30)
         (claude-manager-worktrees-interval 60)
         (claude-manager-worktrees-test--timer-dues nil)
         (cm-wt--timers-before (append timer-list timer-idle-list)))
     (when (fboundp 'claude-manager-worktrees-reset)
       (claude-manager-worktrees-reset))
     (unwind-protect (progn ,@body)
       (when (fboundp 'claude-manager-worktrees-reset)
         (ignore-errors (claude-manager-worktrees-reset)))
       (dolist (tm (append timer-list timer-idle-list))
         (unless (memq tm cm-wt--timers-before) (cancel-timer tm)))
       (when-let* ((b (get-buffer "*claude-manager*")))
         (let ((kill-buffer-query-functions nil)) (kill-buffer b))))))

(defmacro claude-manager-worktrees-test-with-runner (&rest body)
  "Run BODY with the fake runner bound and no calls recorded."
  (declare (indent 0))
  `(claude-manager-worktrees-test-with-cleanup
     (let ((claude-manager-worktrees-test--calls nil)
           (claude-manager-worktrees-runner-function
            #'claude-manager-worktrees-test--runner))
       ,@body)))

(defmacro claude-manager-worktrees-test-with-env (&rest body)
  "Run BODY in a temp HOME with git environment and an empty registry.
The runner is the real one."
  (declare (indent 0))
  `(claude-manager-test-with-env
     (claude-manager-worktrees-test-with-git-env
       (let* ((claude-manager-worktrees-test--base
               (file-truename (make-temp-file
                               (expand-file-name "wt-" claude-manager-test-root) t)))
              (claude-manager--registry (make-hash-table :test 'equal))
              (claude-manager-redraw-functions nil)
              (claude-manager-session-event-functions nil)
              (claude-manager-events--redraw-timer nil)
              (claude-manager-panel--tick-timer nil))
         (claude-manager-worktrees-test-with-cleanup ,@body)))))

(defmacro claude-manager-worktrees-test-with (&rest body)
  "Run BODY with `-with-env', the fake runner and a clock moved to 1000.0."
  (declare (indent 0))
  `(claude-manager-worktrees-test-with-env
     (let ((claude-manager-worktrees-test--offset 0.0)
           (claude-manager-clock-function #'claude-manager-worktrees-test--clock))
       (claude-manager-worktrees-test-set-clock 1000.0)
       (claude-manager-worktrees-test-with-runner ,@body))))

(provide 'claude-manager-worktrees-test-helper)
;;; claude-manager-worktrees-test-helper.el ends here
