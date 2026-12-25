;;; claude-manager-local-operations-test.el --- Local resume that does not block Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; non-blocking-session-ops, slice 3 (plan T67-T77 and T78s): resuming a
;; local session whose conversation may run in background, end to end.  `claude
;; agents --json' and `claude stop' are asynchronous processes (the stub of
;; test/bin/claude-agents-stub, first in PATH as `claude'), the wait for the
;; stop is polled on timers of the injected clock, and a background session
;; pauses the operation in CONFIRM exactly as the remote one does.
;;
;; Everything runs on the fake clock of `claude-manager-core-test-with'.  Real
;; time passes only for the stub processes, so "does not block" is asserted as
;; "the call returns in < 50 ms while the stub takes 1 s": a timer that fires
;; during the operation proves nothing, since Emacs runs timers inside
;; `accept-process-output' and `sleep-for'.  Deadlines are asserted by moving
;; the fake clock; `--advance' does it timer by timer and lets the processes
;; the timers start finish in between, as real time would.
;;
;; Every test is :integration (real subprocesses).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-chain-test-helper)
(require 'claude-manager-commands nil t)

(defvar claude-manager-core--agents-timeout)
(defvar claude-manager-core--background-stop-wait)
(defvar claude-manager-core--background-poll)
(defvar claude-manager-core--confirm-timeout)
(defvar claude-manager-resume-stop-running)

;;; Texts that are contracts

(defconst claude-manager-local-operations-test--cancelled "Operation cancelled")

(defconst claude-manager-local-operations-test--question
  (concat "The conversation is still in the background ("
          claude-manager-test-bg-short-id
          "). Stop it and resume it here? "))

(defconst claude-manager-local-operations-test--refusal
  (concat "The conversation is still in the background: open it with \"claude attach "
          claude-manager-test-bg-short-id "\""))

(defconst claude-manager-local-operations-test--failure
  (concat "Could not stop the background session "
          claude-manager-test-bg-short-id))

(defun claude-manager-local-operations-test--pause-regexp (name question)
  "Regexp of the message that tells the user an operation of NAME waits.
QUESTION is the text of the question it will ask."
  (concat "\\`\"" (regexp-quote name) "\": "
          (regexp-quote (string-trim question))
          " +Press R in the panel to answer or k to cancel\\.\\'"))

;;; Environment and helpers

(defmacro claude-manager-local-operations-test-with (&rest body)
  "Run BODY with the agents stub as the local `claude', on the fake clock.
The processes left in the temp HOME are killed at the end."
  (declare (indent 0))
  `(claude-manager-core-test-with
     (claude-manager-test-with-agents-stub
       (unwind-protect (progn ,@body)
         (claude-manager-remote-test--cleanup (getenv "HOME"))))))

(defmacro claude-manager-local-operations-test--bounded (secs &rest body)
  "Run BODY; fail after SECS real seconds instead of waiting any longer.
It makes a test of an operation that is still synchronous fail by itself."
  (declare (indent 1))
  `(with-timeout (,secs (ert-fail (format "blocked for more than %s real seconds"
                                          ,secs)))
     ,@body))

(defun claude-manager-local-operations-test--home ()
  (getenv "HOME"))

(defun claude-manager-local-operations-test--seed (&optional fixture)
  "Make a dead local session \"api\", tagged t1 t2, resuming the background conversation.
FIXTURE, if given, is the agents fixture the stub lists.  Return the session."
  (let* ((s (claude-manager-core-test-create "proj"))
         (id (claude-manager-session-id s)))
    (setf (claude-manager-session-claude-session-id s)
          claude-manager-test-bg-claude-id)
    (claude-manager-rename id "api")
    (claude-manager-set-tags id '("t1" "t2"))
    (claude-manager-core-test-die s)
    (when fixture
      (claude-manager-test-agents-install
       (claude-manager-local-operations-test--home) fixture))
    s))

(defvar claude-manager-local-operations-test--prompts nil
  "Prompts of the stubbed `y-or-n-p', newest first.")

(defvar claude-manager-local-operations-test--other-prompts nil
  "Names of the other question functions called, newest first.")

(defmacro claude-manager-local-operations-test--ui (answer &rest body)
  "Run BODY with `y-or-n-p' answering ANSWER, a form evaluated at each question.
Every other way of asking the user is recorded and answers nil.  What was asked
is in the variables above afterwards, newest first."
  (declare (indent 1))
  `(progn
     (setq claude-manager-local-operations-test--prompts nil
           claude-manager-local-operations-test--other-prompts nil)
     (cl-letf (((symbol-function 'y-or-n-p)
                (lambda (prompt &rest _)
                  (push prompt claude-manager-local-operations-test--prompts)
                  ,answer))
               ((symbol-function 'read-passwd)
                (lambda (&rest _)
                  (push 'read-passwd claude-manager-local-operations-test--other-prompts)
                  nil))
               ((symbol-function 'read-from-minibuffer)
                (lambda (&rest _)
                  (push 'read-from-minibuffer claude-manager-local-operations-test--other-prompts)
                  nil))
               ((symbol-function 'read-string)
                (lambda (&rest _)
                  (push 'read-string claude-manager-local-operations-test--other-prompts)
                  nil))
               ((symbol-function 'completing-read)
                (lambda (&rest _)
                  (push 'completing-read claude-manager-local-operations-test--other-prompts)
                  nil)))
       ,@body)))

(defun claude-manager-local-operations-test--asked ()
  "The questions `y-or-n-p' got in the last `--ui', oldest first."
  (reverse claude-manager-local-operations-test--prompts))

(defun claude-manager-local-operations-test--label (id)
  "Text of the State cell of the panel row of ID, redrawn first."
  (unless (claude-manager-panel-buffer) (claude-manager-panel-open))
  (claude-manager-panel-refresh)
  (nth 0 (claude-manager-core-test-row id)))

(defun claude-manager-local-operations-test--press (command id)
  "Call panel COMMAND with point on the row of session ID."
  (claude-manager-core-test-command-on-row id command))

(defun claude-manager-local-operations-test--wait-confirm (id)
  "Wait until the operation of ID paused in CONFIRM."
  (should (claude-manager-test-wait-until
           (lambda () (eq 'confirm (claude-manager-operation-step id))) 10)))

(defun claude-manager-local-operations-test--calls (command)
  "Calls of the stub whose first argument is COMMAND."
  (claude-manager-test-agents-calls-of
   (claude-manager-local-operations-test--home) command))

(defun claude-manager-local-operations-test--wait-calls (command n)
  "Wait until the stub logged N calls of COMMAND."
  (should (claude-manager-test-wait-until
           (lambda () (>= (length (claude-manager-local-operations-test--calls
                                   command))
                          n))
           10)))

(defun claude-manager-local-operations-test--stub-pids ()
  "Pids of the live processes of the temp HOME (the stub and what it runs)."
  (cl-remove-if-not
   #'claude-manager-remote-test-process-alive-p
   (claude-manager-remote-test--home-pids
    (claude-manager-local-operations-test--home))))

(defun claude-manager-local-operations-test--wait-gone (pids &optional secs)
  "Wait until none of PIDS is alive; non-nil if they all ended."
  (claude-manager-test-wait-until
   (lambda () (not (cl-some #'claude-manager-remote-test-process-alive-p pids)))
   (or secs 2)))

(defun claude-manager-local-operations-test--start (id)
  "Resume session ID with a recording callback; the operation must still be going.
Return the handle."
  (let ((h (claude-manager-test-start (claude-manager-resume id))))
    (should (null (plist-get h :calls)))
    h))

(defun claude-manager-local-operations-test--statuses (handle)
  (mapcar #'car (plist-get handle :calls)))

(defun claude-manager-local-operations-test--starts ()
  (length (claude-manager-core-test--starts)))

(defun claude-manager-local-operations-test--pump (&optional wait)
  (claude-manager-test-run-timers)
  (accept-process-output nil (or wait 0.005)))

(defun claude-manager-local-operations-test--drain ()
  "Let the helper processes the manager runs end and their callbacks run.
Returns once a few rounds in a row found no helper alive: a process that ended
between two rounds has its sentinel run in the next one, and the sentinel may
start the next process (the following poll), so one quiet round is not enough."
  (let ((deadline (+ (float-time) 5))
        (quiet 0))
    (while (and (< quiet 3) (< (float-time) deadline))
      (claude-manager-local-operations-test--pump (if (> quiet 0) 0 0.005))
      (if (claude-manager-test-live-helper-processes)
          (setq quiet 0)
        (cl-incf quiet)))))

(defun claude-manager-local-operations-test--advance (secs)
  "Move the fake clock SECS forward as time would pass.
Timer by timer: whatever process a timer starts is let to end, and what it
arms is armed from the due time of the timer, as it would be in real time.  No
process may hang meanwhile."
  (let ((target (+ (claude-manager-now) secs))
        (guard 0)
        next)
    (claude-manager-local-operations-test--drain)
    (while (and (setq next (car (car (claude-manager-test-fake-timers))))
                (<= next target)
                (< (cl-incf guard) 5000))
      (claude-manager-test-advance-clock (max 0 (- next (claude-manager-now))))
      (claude-manager-local-operations-test--drain))
    (claude-manager-test-advance-clock (max 0 (- target (claude-manager-now))))
    (claude-manager-local-operations-test--drain)))

(defun claude-manager-local-operations-test--should-launched (session)
  "Check that SESSION was launched a second time with the old conversation."
  (should (= 2 (claude-manager-local-operations-test--starts)))
  (let ((args (plist-get (cadr (claude-manager-core-test--starts)) :args)))
    (should (equal claude-manager-test-bg-claude-id
                   (cadr (member "--resume" args))))
    (should (equal "api" (cadr (member "--name" args)))))
  (should (equal '("t1" "t2") (claude-manager-session-tags session)))
  (should (eq 'idle (claude-manager-session-state session)))
  (should (equal "IDLE" (claude-manager-local-operations-test--label
                           (claude-manager-session-id session)))))

;;; T67 the call returns at once while `claude agents' is slow

(ert-deftest claude-manager-local-resume-with-a-slow-agents-returns-at-once-and-ends-through-the-callback ()
  "T67: `claude agents' takes 1 s: the call returns in < 50 ms, the row says RESUMING, the callback comes ok later and the session is launched."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed))
           (id (claude-manager-session-id s)))
      (claude-manager-test-agents-flag
       (claude-manager-local-operations-test--home) "agents-delay" "1")
      (let* ((t0 (float-time))
             (h (claude-manager-local-operations-test--bounded 5
                  (claude-manager-test-start (claude-manager-resume id))))
             (elapsed (- (float-time) t0)))
        (should (< elapsed 0.05))
        (should (null (plist-get h :calls)))
        (should (eq 'dead (claude-manager-session-state s)))
        (should (eq 'resuming (claude-manager-operation-step id)))
        (should (equal "RESUMING" (claude-manager-local-operations-test--label id)))
        (should (= 1 (claude-manager-local-operations-test--starts)))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))
        (should (= 1 (length (plist-get h :calls))))
        (claude-manager-local-operations-test--should-launched s)))))

;;; T68 a background session pauses the local resume

(ert-deftest claude-manager-a-local-background-session-pauses-the-resume-without-opening-the-minibuffer ()
  "T68: option ask: CONFIRM, the message names the local question, nothing is asked, no helper runs, nothing stopped."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-local-operations-test--ui nil
          (let ((h (claude-manager-test-start (claude-manager-resume id))))
            (claude-manager-local-operations-test--wait-confirm id)
            (should (equal "CONFIRM" (claude-manager-local-operations-test--label id)))
            (should (null (plist-get h :calls)))
            (should (cl-some
                     (lambda (m)
                       (string-match-p
                        (claude-manager-local-operations-test--pause-regexp
                         "api" claude-manager-local-operations-test--question)
                        m))
                     messages))
            (should (null claude-manager-local-operations-test--prompts))
            (should (null claude-manager-local-operations-test--other-prompts))
            (should (= 0 (minibuffer-depth)))
            (should (null (claude-manager-test-live-helper-processes)))
            (claude-manager-test-settle 0.2)
            (should (null claude-manager-local-operations-test--prompts))
            (should (null (claude-manager-local-operations-test--calls "stop")))
            (should (= 1 (claude-manager-local-operations-test--starts)))
            (should (eq 'dead (claude-manager-session-state s)))))))))

(ert-deftest claude-manager-r-on-a-paused-local-resume-asks-the-old-question-once-and-stops-then-launches-on-yes ()
  "T68: R asks the old local question once; yes stops the background session and launches; ok once."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (h nil))
      (claude-manager-local-operations-test--ui t
        (setq h (claude-manager-local-operations-test--start id))
        (claude-manager-local-operations-test--wait-confirm id)
        (should (null claude-manager-local-operations-test--prompts))
        (claude-manager-local-operations-test--press #'claude-manager-resume-session id)
        (should (equal (list claude-manager-local-operations-test--question)
                       (claude-manager-local-operations-test--asked)))
        (should (null claude-manager-local-operations-test--other-prompts))
        (should (eq 'ok (car (claude-manager-test-await-handle h)))))
      (should (= 1 (length (plist-get h :calls))))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-local-operations-test--calls "stop")))
      (should-not (claude-manager-test-agents-listed-p
                   (claude-manager-local-operations-test--home)
                   claude-manager-test-bg-short-id))
      (claude-manager-local-operations-test--should-launched s))))

(ert-deftest claude-manager-r-and-no-ends-the-local-resume-with-the-refusal-and-stops-nothing ()
  "T68: R and no: declined; the local refusal is in the callback and in a message; no stop; the background session stays; DEAD."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-local-operations-test--ui nil
          (let ((h (claude-manager-local-operations-test--start id)))
            (claude-manager-local-operations-test--wait-confirm id)
            (should (null claude-manager-local-operations-test--prompts))
            (claude-manager-local-operations-test--press
             #'claude-manager-resume-session id)
            (should (equal (list claude-manager-local-operations-test--question)
                           (claude-manager-local-operations-test--asked)))
            (let ((result (claude-manager-test-await-handle h)))
              (should (eq 'declined (nth 0 result)))
              (should (equal claude-manager-local-operations-test--refusal
                             (nth 2 result))))
            (should (member claude-manager-local-operations-test--refusal messages)))))
      (claude-manager-test-settle 0.2)
      (should (null (claude-manager-local-operations-test--calls "stop")))
      (should (claude-manager-test-agents-listed-p
               (claude-manager-local-operations-test--home)
               claude-manager-test-bg-short-id))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (should (eq 'dead (claude-manager-session-state s)))
      (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))

(ert-deftest claude-manager-k-on-a-paused-local-resume-declines-it-without-asking ()
  "T68: k on CONFIRM: no question; declined with the local refusal; the background session untouched; the expiry later does nothing."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (claude-manager-core--confirm-timeout 60)
           (h nil))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-local-operations-test--ui t
          (setq h (claude-manager-local-operations-test--start id))
          (claude-manager-local-operations-test--wait-confirm id)
          (claude-manager-local-operations-test--press
           #'claude-manager-kill-session id)
          (should (null claude-manager-local-operations-test--prompts))
          (should (null claude-manager-local-operations-test--other-prompts)))
        (let ((result (car (plist-get h :calls))))
          (should (eq 'declined (nth 0 result)))
          (should (equal claude-manager-local-operations-test--refusal (nth 2 result))))
        (should (member claude-manager-local-operations-test--refusal messages))
        (should (null (claude-manager-operation-step id)))
        (setq messages nil)
        (claude-manager-test-advance-clock 61)
        (claude-manager-test-settle 0.2)
        (should (null messages)))
      (should (= 1 (length (plist-get h :calls))))
      (should (null (claude-manager-local-operations-test--calls "stop")))
      (should (claude-manager-test-agents-listed-p
               (claude-manager-local-operations-test--home)
               claude-manager-test-bg-short-id))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))

;;; T69 a hung `claude agents' is cut at the agents timeout

(ert-deftest claude-manager-a-hung-local-agents-is-killed-at-the-agents-timeout-and-the-resume-goes-on-without-pausing ()
  "T69 (timeout 3 s): still RESUMING at 2.9 s; at 3 s the process is killed and the session is launched with no pause."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-core--agents-timeout 3)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-test-agents-flag
       (claude-manager-local-operations-test--home) "agents-hang")
      (claude-manager-local-operations-test--ui nil
        (let ((h (claude-manager-local-operations-test--bounded 5
                   (claude-manager-local-operations-test--start id))))
          (claude-manager-local-operations-test--wait-calls "agents" 1)
          (let ((pids (claude-manager-local-operations-test--stub-pids)))
            (should pids)
            (claude-manager-test-advance-clock 2.9)
            (claude-manager-test-settle 0.1)
            (should (null (plist-get h :calls)))
            (should (equal "RESUMING" (claude-manager-local-operations-test--label id)))
            (should (cl-some #'claude-manager-remote-test-process-alive-p pids))
            (claude-manager-test-advance-clock 0.2)
            (should (claude-manager-local-operations-test--wait-gone pids 2))
            (should (eq 'ok (car (claude-manager-test-await-handle h))))))
        (should (null claude-manager-local-operations-test--prompts))
        (should (= 1 (length (claude-manager-local-operations-test--calls "agents"))))
        (should (null (claude-manager-local-operations-test--calls "stop")))
        (claude-manager-local-operations-test--should-launched s)))))

;;; T70 what counts as no background session

(ert-deftest claude-manager-a-local-agents-query-that-fails-or-is-unreadable-gives-no-pause-and-the-resume-launches ()
  "T70: exit codes, an old claude without `agents' and output that is no JSON list: no pause, no question, launched."
  :tags '(:integration)
  (dolist (case '((:flag "agents-exit" :content "1")
                  (:flag "agents-exit" :content "3")
                  (:flag "agents-unsupported")
                  (:text "this is not json")
                  (:text "")
                  (:text "{\"id\":\"x\"}")))
    (ert-info ((format "%S" case) :prefix "case: ")
      (claude-manager-local-operations-test-with
        (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
               (id (claude-manager-session-id s))
               (home (claude-manager-local-operations-test--home)))
          (when (plist-get case :flag)
            (claude-manager-test-agents-flag home (plist-get case :flag)
                                             (plist-get case :content)))
          (when (plist-member case :text)
            (claude-manager-test-agents-write home (plist-get case :text)))
          (claude-manager-local-operations-test--ui t
            (let ((result (claude-manager-core-test-await-answering
                            (claude-manager-resume id))))
              (should (eq 'ok (nth 0 result)))
              (should (null (nth 2 result)))
              (should (= 0 (nth 3 result))))
            (should (null claude-manager-local-operations-test--prompts)))
          (should (null (claude-manager-local-operations-test--calls "stop")))
          (should (= 2 (claude-manager-local-operations-test--starts))))))))

(ert-deftest claude-manager-noise-on-the-stderr-of-local-agents-does-not-hide-the-background-session ()
  "T70: stderr noise: the background session is still detected, so the resume pauses and asks the old question."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-test-agents-flag
       (claude-manager-local-operations-test--home) "agents-stderr")
      (claude-manager-local-operations-test--ui t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 1 (nth 3 result))))
        (should (equal (list claude-manager-local-operations-test--question)
                       (claude-manager-local-operations-test--asked)))))))

(ert-deftest claude-manager-local-resume-queries-agents-without-all ()
  "T70: every `claude agents' call of the resume, the polls included, is `agents --json'."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-local-operations-test--ui t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))))
      (let ((calls (claude-manager-local-operations-test--calls "agents")))
        (should (>= (length calls) 2))
        (dolist (c calls) (should (equal '("agents" "--json") c)))))))

;;; T71 R and yes: stop, poll, launch

(ert-deftest claude-manager-yes-on-a-local-background-session-stops-it-polls-and-launches-with-the-old-name-and-tags ()
  "T71: agents, stop SHORT, agents (poll); the entry is gone before the host starts; --resume and --name; tags kept."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (home (claude-manager-local-operations-test--home))
           (listed-at-start nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-test-agents-listed-p
                           home claude-manager-test-bg-short-id)
                          listed-at-start))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-local-operations-probe)))
      (unwind-protect
          (claude-manager-local-operations-test--ui t
            (let ((result (claude-manager-core-test-await-answering
                            (claude-manager-resume id))))
              (should (eq 'ok (nth 0 result)))
              (should (= 1 (nth 3 result)))))
        (advice-remove 'claude-manager-host-start 'cm-test-local-operations-probe))
      (should (equal '(nil) listed-at-start))
      (let ((log (claude-manager-test-agents-log home)))
        (should (equal '("agents" "--json") (nth 0 log)))
        (should (equal (list "stop" claude-manager-test-bg-short-id) (nth 1 log)))
        (should (>= (length log) 3))
        (dolist (c (cddr log)) (should (equal '("agents" "--json") c))))
      (claude-manager-local-operations-test--should-launched s))))

;;; T72-T73 the stop that does not take

(ert-deftest claude-manager-a-local-stop-that-does-not-take-ends-with-the-failure-at-the-stop-wait-on-the-fake-clock ()
  "T72 (wait 10 s, poll 0.5 s): nothing at 9.9 s; the failure at 10 s; real time short; 2 to 21 polls; STOPPING meanwhile, DEAD after."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-core--background-stop-wait 10)
           (claude-manager-core--background-poll 0.5)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (home (claude-manager-local-operations-test--home)))
      (claude-manager-test-agents-flag home "stop-ignored")
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-local-operations-test--ui t
          (let ((h (claude-manager-local-operations-test--start id)))
            (claude-manager-local-operations-test--wait-confirm id)
            (let ((real-start (float-time)))
              (claude-manager-local-operations-test--bounded 20
                (claude-manager-local-operations-test--press
                 #'claude-manager-resume-session id)
                (should (eq 'stopping (claude-manager-operation-step id)))
                (should (equal "STOPPING"
                               (claude-manager-local-operations-test--label id)))
                (claude-manager-local-operations-test--advance 5)
                (should (equal "STOPPING"
                               (claude-manager-local-operations-test--label id)))
                (claude-manager-local-operations-test--advance 4.9)
                (should (null (plist-get h :calls)))
                (claude-manager-local-operations-test--advance 0.1))
              (let ((result (car (plist-get h :calls))))
                (should (eq 'error (nth 0 result)))
                (should (equal claude-manager-local-operations-test--failure
                               (nth 2 result))))
              (should (< (- (float-time) real-start) 5.0)))
            (should (member claude-manager-local-operations-test--failure messages))
            (should (= 1 (length (plist-get h :calls)))))))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-local-operations-test--calls "stop")))
      ;; One query before the pause, the rest are the polls.
      (let ((polls (1- (length (claude-manager-local-operations-test--calls "agents")))))
        (should (>= polls 2))
        (should (<= polls 21)))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (should (eq 'dead (claude-manager-session-state s)))
      (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))

(ert-deftest claude-manager-a-failing-local-agents-query-while-polling-counts-as-still-running ()
  "T73 (wait 2 s): the stop works but `agents' fails from then on: the failure comes at the stop wait, and nothing is launched."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-core--background-stop-wait 2)
           (claude-manager-core--background-poll 0.5)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (home (claude-manager-local-operations-test--home)))
      (claude-manager-local-operations-test--ui t
        (let ((h (claude-manager-local-operations-test--start id)))
          (claude-manager-local-operations-test--wait-confirm id)
          ;; The query that found the background session is over: from here
          ;; on it fails.
          (claude-manager-test-agents-flag home "agents-exit" "1")
          (claude-manager-local-operations-test--bounded 20
            (claude-manager-local-operations-test--press
             #'claude-manager-resume-session id)
            (claude-manager-local-operations-test--advance 1.9)
            (should (null (plist-get h :calls)))
            (claude-manager-local-operations-test--advance 0.1))
          (let ((result (car (plist-get h :calls))))
            (should (eq 'error (nth 0 result)))
            (should (equal claude-manager-local-operations-test--failure
                           (nth 2 result))))))
      (should (= 1 (length (claude-manager-local-operations-test--calls "stop"))))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))

;;; T74 a hung `claude stop'

(ert-deftest claude-manager-a-hung-local-stop-is-killed-at-the-agents-timeout-and-the-polling-goes-on-to-the-deadline ()
  "T74 (timeout 1 s, wait 3 s): the stop dies at 1 s, the polls go on, the failure comes by 4 s, no process is left."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-core--agents-timeout 1)
           (claude-manager-core--background-stop-wait 3)
           (claude-manager-core--background-poll 0.5)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (home (claude-manager-local-operations-test--home)))
      (claude-manager-test-agents-flag home "stop-hang")
      (claude-manager-local-operations-test--ui t
        (let ((h (claude-manager-local-operations-test--start id)))
          (claude-manager-local-operations-test--wait-confirm id)
          (claude-manager-local-operations-test--bounded 20
            (claude-manager-local-operations-test--press
             #'claude-manager-resume-session id)
            (claude-manager-local-operations-test--wait-calls "stop" 1)
            (let ((pids (claude-manager-local-operations-test--stub-pids)))
              (should pids)
              (claude-manager-test-advance-clock 0.9)
              (claude-manager-test-settle 0.1)
              (should (cl-some #'claude-manager-remote-test-process-alive-p pids))
              (should (null (plist-get h :calls)))
              (claude-manager-test-advance-clock 0.2)
              (should (claude-manager-local-operations-test--wait-gone pids 2)))
            ;; t = 1.1 s: the polls go on until the stop wait is over.
            (claude-manager-local-operations-test--advance 1.8)
            (should (null (plist-get h :calls)))
            (claude-manager-local-operations-test--advance 1.3))
          (let ((result (car (plist-get h :calls))))
            (should (eq 'error (nth 0 result)))
            (should (equal claude-manager-local-operations-test--failure
                           (nth 2 result))))
          (should (= 1 (length (plist-get h :calls))))))
      (should (null (claude-manager-local-operations-test--stub-pids)))
      (should (null (claude-manager-test-live-helper-processes)))
      (should (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))

;;; T75 the polls never overlap

(ert-deftest claude-manager-local-polls-never-overlap-and-a-hung-poll-is-killed-at-the-agents-timeout-before-the-next-starts ()
  "T75 (timeout 3 s, poll 0.5 s): with the poll hung, one call since the stop and at most one live agents process; at the timeout it is killed and the next poll starts."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-core--agents-timeout 3)
           (claude-manager-core--background-stop-wait 10)
           (claude-manager-core--background-poll 0.5)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s))
           (home (claude-manager-local-operations-test--home)))
      (claude-manager-local-operations-test--ui t
        (let ((h (claude-manager-local-operations-test--start id)))
          (claude-manager-local-operations-test--wait-confirm id)
          (should (= 1 (length (claude-manager-local-operations-test--calls "agents"))))
          ;; The query that found the background session is over: the polls hang.
          (claude-manager-test-agents-flag home "agents-hang")
          (claude-manager-local-operations-test--bounded 20
            (claude-manager-local-operations-test--press
             #'claude-manager-resume-session id)
            (claude-manager-local-operations-test--wait-calls "stop" 1)
            (claude-manager-local-operations-test--wait-calls "agents" 2)
            (let ((first-poll (claude-manager-local-operations-test--stub-pids)))
              (should first-poll)
              ;; Three poll intervals pass: still the one call and the one process.
              (claude-manager-test-advance-clock 0.5)
              (claude-manager-test-advance-clock 0.5)
              (claude-manager-test-advance-clock 0.5)
              (claude-manager-test-settle 0.2)
              (should (= 2 (length (claude-manager-local-operations-test--calls "agents"))))
              (should (<= (length (claude-manager-test-live-helper-processes)) 1))
              (should (null (plist-get h :calls)))
              ;; Past the timeout of that poll: it is killed and the next one starts.
              (claude-manager-test-advance-clock 3.0)
              (claude-manager-local-operations-test--wait-calls "agents" 3)
              (should (claude-manager-local-operations-test--wait-gone first-poll 2))
              (claude-manager-test-settle 0.2)
              (should (= 3 (length (claude-manager-local-operations-test--calls "agents"))))
              (should (<= (length (claude-manager-test-live-helper-processes)) 1))
              (should (null (plist-get h :calls)))))
          ;; Cancelling leaves nothing behind.
          (claude-manager-local-operations-test--press #'claude-manager-kill-session id)
          (should (equal '(cancelled) (claude-manager-local-operations-test--statuses h)))
          (should (claude-manager-test-wait-until
                   (lambda () (null (claude-manager-local-operations-test--stub-pids)))
                   2)))))))

;;; T76 k at every step

(defun claude-manager-local-operations-test--cancel-during (phase)
  "Resume a session, press k in PHASE (nc, query, stop or poll) and check the end."
  (let* ((claude-manager-core--agents-timeout 8)
         (claude-manager-core--background-stop-wait 10)
         (claude-manager-core--background-poll 0.5)
         (s (claude-manager-local-operations-test--seed
             (unless (eq phase 'query) "background-pretty")))
         (id (claude-manager-session-id s))
         (home (claude-manager-local-operations-test--home))
         (fake (and (eq phase 'nc) (claude-manager-test-make-fake-nc 'hang))))
    ;; After the seed, which needs the `nc' already checked.
    (when fake
      (setq exec-path (cons (plist-get fake :dir) exec-path)))
    (pcase phase
      ('query (claude-manager-test-agents-flag home "agents-hang"))
      ('stop (claude-manager-test-agents-flag home "stop-hang"))
      ('poll (claude-manager-test-agents-flag home "stop-ignored")))
    (claude-manager-core-test-capturing-messages messages
      (claude-manager-local-operations-test--ui t
        (let ((h (claude-manager-local-operations-test--start id)))
          (claude-manager-local-operations-test--bounded 30
            (pcase phase
              ('nc (claude-manager-test-fake-nc-wait-runs fake 1)
                   (should-not (claude-manager-local-operations-test--calls
                                "agents")))
              ('query (claude-manager-local-operations-test--wait-calls "agents" 1))
              (_ (claude-manager-local-operations-test--wait-confirm id)
                 (claude-manager-local-operations-test--press
                  #'claude-manager-resume-session id)
                 (claude-manager-local-operations-test--wait-calls "stop" 1)))
            (when (eq phase 'poll)
              (claude-manager-local-operations-test--advance 1.2)
              (should (null (claude-manager-test-live-helper-processes))))
            (should (null (plist-get h :calls)))
            (should (claude-manager-operation-step id))
            (let ((pids (claude-manager-local-operations-test--stub-pids))
                  (calls-before (length (claude-manager-test-agents-log home)))
                  (asked-before (length claude-manager-local-operations-test--prompts)))
              (when (memq phase '(nc query stop)) (should pids))
              (claude-manager-local-operations-test--press
               #'claude-manager-kill-session id)
              ;; Cancelling asks nothing.
              (should (= asked-before
                         (length claude-manager-local-operations-test--prompts)))
              (should (null claude-manager-local-operations-test--other-prompts))
              (let ((result (car (plist-get h :calls))))
                (should (eq 'cancelled (nth 0 result)))
                (should (equal claude-manager-local-operations-test--cancelled
                               (nth 2 result))))
              (should (member claude-manager-local-operations-test--cancelled messages))
              (should (claude-manager-local-operations-test--wait-gone pids 2))
              (should (null (claude-manager-local-operations-test--stub-pids)))
              (should (null (claude-manager-test-live-helper-processes)))
              (setq messages nil)
              (claude-manager-test-advance-clock 30)
              (claude-manager-test-settle 0.3)
              (should (= calls-before (length (claude-manager-test-agents-log home))))
              (should (null messages))
              (should (= 1 (length (plist-get h :calls))))))
          (should (= 1 (claude-manager-local-operations-test--starts)))
          (should (null (claude-manager-operation-step id)))
          (should (eq 'dead (claude-manager-session-state s)))
          (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))))

(ert-deftest claude-manager-k-during-the-local-agents-query-cancels-it-and-leaves-no-process ()
  "T76: k while `claude agents' runs: cancelled, the process gone, no launch, no more calls."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-local-operations-test--cancel-during 'query)))

(ert-deftest claude-manager-k-during-the-local-stop-cancels-it-and-leaves-no-process ()
  "T76: k while `claude stop' runs: cancelled, the process gone, no launch, no more calls."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-local-operations-test--cancel-during 'stop)))

(ert-deftest claude-manager-k-during-the-wait-between-local-polls-cancels-it-and-no-more-polls-come ()
  "T76: k between two polls: cancelled, no launch, no more calls however long the clock moves."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-local-operations-test--cancel-during 'poll)))

;;; T77 the stub switch

(ert-deftest claude-manager-the-agents-stub-delays-its-answer-with-agents-delay-and-ends-at-term ()
  "T77: with agents-delay the stub answers normally after that many seconds; TERM ends it and what it runs at once; without it, no delay."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((home (getenv "HOME"))
           (stub claude-manager-test-agents-stub)
           (json (claude-manager-test-agents-fixture "background-pretty")))
      (unwind-protect
          (progn
            (claude-manager-test-agents-write home json)
            ;; No switch: at once.
            (let* ((t0 (float-time))
                   (out (with-temp-buffer
                          (should (= 0 (call-process stub nil t nil "agents" "--json")))
                          (buffer-string)))
                   (fast (- (float-time) t0)))
              (should (< fast 0.3))
              (should (equal (string-trim json) (string-trim out))))
            ;; With the switch: the same answer, later.
            (claude-manager-test-agents-flag home "agents-delay" "0.6")
            (let* ((t0 (float-time))
                   (out (with-temp-buffer
                          (should (= 0 (call-process stub nil t nil "agents" "--json")))
                          (buffer-string)))
                   (slow (- (float-time) t0)))
              (should (>= slow 0.55))
              (should (< slow 3))
              (should (equal (string-trim json) (string-trim out))))
            ;; TERM ends it, the sleep too.
            (claude-manager-test-agents-flag home "agents-delay" "30")
            (let ((proc (make-process :name "cm-local-test-stub" :buffer nil
                                      :command (list stub "agents" "--json")
                                      :connection-type 'pipe :noquery t)))
              (should (claude-manager-test-wait-until
                       (lambda () (cl-some #'claude-manager-remote-test-process-alive-p
                                           (claude-manager-remote-test--home-pids home)))
                       2))
              (claude-manager-test-settle 0.2)
              (let ((pids (cl-remove-if-not
                           #'claude-manager-remote-test-process-alive-p
                           (claude-manager-remote-test--home-pids home))))
                (should pids)
                (signal-process proc 'TERM)
                (should (claude-manager-test-wait-for-process proc 2))
                (should (claude-manager-local-operations-test--wait-gone pids 2)))))
        (claude-manager-remote-test--cleanup home)))))

;;; T78s the option

(ert-deftest claude-manager-the-option-t-stops-a-local-background-session-without-pausing-or-asking ()
  "T78s: option t: no pause, no prompt, the background session is stopped, then launched; ok."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-resume-stop-running t)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-local-operations-test--ui nil
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should (null claude-manager-local-operations-test--prompts))
        (should (null claude-manager-local-operations-test--other-prompts)))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-local-operations-test--calls "stop")))
      (claude-manager-local-operations-test--should-launched s))))

(ert-deftest claude-manager-the-option-nil-refuses-a-local-background-session-without-pausing-or-asking ()
  "T78s: option nil: no pause, no prompt, declined with the local refusal, nothing stopped or launched."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-local-operations-test--ui t
          (let ((result (claude-manager-core-test-await-answering
                          (claude-manager-resume id))))
            (should (eq 'declined (nth 0 result)))
            (should (equal claude-manager-local-operations-test--refusal (nth 2 result)))
            (should (= 0 (nth 3 result))))
          (should (null claude-manager-local-operations-test--prompts))
          (should (null claude-manager-local-operations-test--other-prompts)))
        (should (member claude-manager-local-operations-test--refusal messages)))
      (should (null (claude-manager-local-operations-test--calls "stop")))
      (should (claude-manager-test-agents-listed-p
               (claude-manager-local-operations-test--home)
               claude-manager-test-bg-short-id))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (should (equal "DEAD" (claude-manager-local-operations-test--label id))))))

;;; The stub switch `stop-appends'

(ert-deftest claude-manager-agents-stub-stop-appends-to-the-named-file-and-still-removes-the-entry ()
  "T602: the switch adds its text to its file during `stop'."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-test-with-agents-stub
      (let ((file (expand-file-name "appended" home)))
        (claude-manager-test-agents-install home "background-pretty")
        (write-region "old\n" nil file nil 'silent)
        (claude-manager-test-agents-flag home "stop-appends"
                                         (concat file "\nnew one\nnew two\n"))
        (should (eql 0 (call-process "claude" nil nil nil "stop"
                                     claude-manager-test-bg-short-id)))
        (should (equal "old\nnew one\nnew two\n"
                       (with-temp-buffer (insert-file-contents file)
                                         (buffer-string))))
        (should-not (claude-manager-test-agents-listed-p
                     home claude-manager-test-bg-short-id))))))

;;; Following the continuation (6.2)
;;
;; The session has stored the id of conversation A; B is the background one.
;; "Registry" is the file, read after the due timers ran.

(defun claude-manager-local-operations-test--seed-chain ()
  "A dead local session \"api\", tagged t1 t2, whose stored conversation is A."
  (let* ((s (claude-manager-core-test-create "proj"))
         (id (claude-manager-session-id s)))
    (setf (claude-manager-session-claude-session-id s)
          (claude-manager-chain-test-id "A"))
    (claude-manager-rename id "api")
    (claude-manager-set-tags id '("t1" "t2"))
    (claude-manager-core-test-die s)
    s))

(defun claude-manager-local-operations-test--listed (&rest letters)
  "Have the stub list a background session of B, or of each of LETTERS."
  (claude-manager-test-agents-write
   (claude-manager-local-operations-test--home)
   (apply #'claude-manager-test-agents-list
          (mapcar (lambda (letter)
                    (claude-manager-test-agents-entry
                     "background" claude-manager-test-bg-short-id
                     (claude-manager-chain-test-id letter)))
                  (or letters '("B"))))))

(defun claude-manager-local-operations-test--stored-is (session letter)
  "Check that SESSION has stored conversation LETTER, in memory and on disk."
  (claude-manager-test-run-timers)
  (let ((expected (claude-manager-chain-test-id letter)))
    (should (equal expected (claude-manager-session-claude-session-id session)))
    (should (equal expected
                   (plist-get (claude-manager-core-test-saved-entry
                               (claude-manager-session-id session))
                              :claude-session-id)))))

(defun claude-manager-local-operations-test--resumed (n)
  "The conversation id given to --resume by launch number N (from 1)."
  (let ((starts (claude-manager-core-test--starts)))
    (should (= n (length starts)))
    (cadr (member "--resume" (plist-get (nth (1- n) starts) :args)))))

(defun claude-manager-local-operations-test--resume (id)
  "Resume ID to its end; return (STATUS SESSION ERR PAUSES)."
  (claude-manager-core-test-await-answering (claude-manager-resume id)))

(defun claude-manager-local-operations-test--stopped ()
  "The calls that should have stopped the background session."
  (list (list "stop" claude-manager-test-bg-short-id)))

(ert-deftest claude-manager-local-resume-asks-about-the-continuation-running-in-background ()
  "T660: A was continued in B, which is in background: CONFIRM, B's short id."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui nil
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'declined (nth 0 result)))
          (should (= 1 (nth 3 result))))
        (should (equal (list claude-manager-local-operations-test--question)
                       (claude-manager-local-operations-test--asked)))))))

(ert-deftest claude-manager-local-resume-stops-the-continuation-and-resumes-it-from-then-on ()
  "T661: yes: B stopped and resumed, name and tags kept, B stored and reused."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui t
        (should (eq 'ok (car (claude-manager-local-operations-test--resume id)))))
      (should (equal (claude-manager-local-operations-test--stopped)
                     (claude-manager-local-operations-test--calls "stop")))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-local-operations-test--resumed 2)))
      (should (equal "api" (cadr (member "--name"
                                         (plist-get (cadr (claude-manager-core-test--starts))
                                                    :args)))))
      (should (equal '("t1" "t2") (claude-manager-session-tags s)))
      (claude-manager-local-operations-test--stored-is s "B")
      (claude-manager-core-test-die s)
      (claude-manager-local-operations-test--ui nil
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should (null claude-manager-local-operations-test--prompts)))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-local-operations-test--resumed 3))))))

(ert-deftest claude-manager-local-resume-takes-a-finished-continuation-without-asking ()
  "T662: B has turns and is not listed: no question or stop, B resumed and stored."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (claude-manager-local-operations-test--ui t
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should (null claude-manager-local-operations-test--prompts)))
      (should (null (claude-manager-local-operations-test--calls "stop")))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-local-operations-test--resumed 2)))
      (claude-manager-local-operations-test--stored-is s "B"))))

(ert-deftest claude-manager-local-resume-stops-a-copy-without-turns-and-resumes-the-previous-conversation ()
  "T663: B is bare and listed, yes: B stopped, A resumed and stored."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s))
           (base (claude-manager-chain-test-base)))
      (claude-manager-chain-test-moved base "A" "B")
      (claude-manager-chain-test-copy base "B")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui t
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 1 (nth 3 result)))))
      (should (equal (claude-manager-local-operations-test--stopped)
                     (claude-manager-local-operations-test--calls "stop")))
      (should (equal (claude-manager-chain-test-id "A")
                     (claude-manager-local-operations-test--resumed 2)))
      (claude-manager-local-operations-test--stored-is s "A"))))

(ert-deftest claude-manager-local-resume-takes-a-first-turn-written-while-the-question-was-open ()
  "T664: B gets its first turn before the answer: B resumed."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s))
           (base (claude-manager-chain-test-base)))
      (claude-manager-chain-test-moved base "A" "B")
      (claude-manager-chain-test-copy base "B")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui
          (progn (claude-manager-chain-test-append
                  base "B" (claude-manager-chain-test-turn "B"))
                 t)
        (should (eq 'ok (car (claude-manager-local-operations-test--resume id)))))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-local-operations-test--resumed 2)))
      (claude-manager-local-operations-test--stored-is s "B"))))

(ert-deftest claude-manager-local-resume-takes-a-first-turn-written-while-stopping ()
  "T665: B gets its first turn during `claude stop': B resumed."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s))
           (base (claude-manager-chain-test-base)))
      (claude-manager-chain-test-moved base "A" "B")
      (claude-manager-chain-test-copy base "B")
      (claude-manager-local-operations-test--listed)
      (claude-manager-test-agents-flag
       (claude-manager-local-operations-test--home) "stop-appends"
       (concat (claude-manager-chain-test-file base "B") "\n"
               (claude-manager-chain-test-turn "B")))
      (claude-manager-local-operations-test--ui t
        (should (eq 'ok (car (claude-manager-local-operations-test--resume id)))))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-local-operations-test--resumed 2)))
      (claude-manager-local-operations-test--stored-is s "B"))))

(ert-deftest claude-manager-local-resume-stays-on-a-conversation-the-user-went-on-with ()
  "T666 (guard): turns in A after `continued-in': A resumed, B left running."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s))
           (base (claude-manager-chain-test-base)))
      (claude-manager-chain-test-walk base "AB")
      (claude-manager-chain-test-append
       base "A" (claude-manager-chain-test-turn "A"))
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui t
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should (null claude-manager-local-operations-test--prompts)))
      (should (null (claude-manager-local-operations-test--calls "stop")))
      (should (equal (claude-manager-chain-test-id "A")
                     (claude-manager-local-operations-test--resumed 2)))
      (should (claude-manager-test-agents-listed-p
               (claude-manager-local-operations-test--home)
               claude-manager-test-bg-short-id))
      (claude-manager-local-operations-test--stored-is s "A"))))

(ert-deftest claude-manager-local-resume-declined-on-a-continuation-changes-nothing-and-asks-again ()
  "T667: no: refusal, no stop or launch, DEAD, A stored; asked again next time."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui nil
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'declined (nth 0 result)))
          (should (equal claude-manager-local-operations-test--refusal
                         (nth 2 result))))
        (should (null (claude-manager-local-operations-test--calls "stop")))
        (should (= 1 (claude-manager-local-operations-test--starts)))
        (should (equal "DEAD" (claude-manager-local-operations-test--label id)))
        (claude-manager-local-operations-test--stored-is s "A")
        (should (eq 'declined
                    (car (claude-manager-local-operations-test--resume id))))
        (should (equal (list claude-manager-local-operations-test--question
                             claude-manager-local-operations-test--question)
                       (claude-manager-local-operations-test--asked)))))))

(ert-deftest claude-manager-local-resume-fails-and-keeps-the-stored-id-when-the-continuation-does-not-stop ()
  "T668 (wait 2 s): stop ignored: failure, no launch, A stored.
Waiting for A, which is not listed, would report success and launch."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-core--background-stop-wait 2)
           (s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (claude-manager-local-operations-test--listed)
      (claude-manager-test-agents-flag
       (claude-manager-local-operations-test--home) "stop-ignored")
      (claude-manager-local-operations-test--ui t
        (should (equal claude-manager-local-operations-test--failure
                       (claude-manager-core-test-late-error
                         (claude-manager-resume id)))))
      (should (= 1 (claude-manager-local-operations-test--starts)))
      (claude-manager-local-operations-test--stored-is s "A"))))

(ert-deftest claude-manager-local-resume-takes-the-stored-conversation-when-its-transcript-is-unreadable ()
  "T669 (guard): no transcript of A, or a directory in its place: A, no error."
  :tags '(:integration)
  (dolist (kind '(missing directory))
    (ert-info ((format "%s" kind))
      (claude-manager-local-operations-test-with
        (let* ((s (claude-manager-local-operations-test--seed-chain))
               (id (claude-manager-session-id s)))
          (when (eq kind 'directory)
            (make-directory (claude-manager-chain-test-file
                             (claude-manager-chain-test-base) "A")
                            t))
          (claude-manager-local-operations-test--ui t
            (let ((result (claude-manager-local-operations-test--resume id)))
              (should (eq 'ok (nth 0 result)))
              (should (null (nth 2 result)))
              (should (= 0 (nth 3 result)))))
          (should (equal (claude-manager-chain-test-id "A")
                         (claude-manager-local-operations-test--resumed 2)))
          (claude-manager-local-operations-test--stored-is s "A"))))))

(ert-deftest claude-manager-local-resume-stops-any-conversation-of-the-chain-and-takes-the-last ()
  "T670: A, B, C with B in background and turns in C: stop B, resume C."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "ABC")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui t
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 1 (nth 3 result)))))
      (should (equal (claude-manager-local-operations-test--stopped)
                     (claude-manager-local-operations-test--calls "stop")))
      (should (equal (claude-manager-chain-test-id "C")
                     (claude-manager-local-operations-test--resumed 2)))
      (claude-manager-local-operations-test--stored-is s "C"))))

(ert-deftest claude-manager-local-resume-keeps-the-stored-id-when-launching-the-continuation-fails ()
  "T671: the backend signals: error, A still stored."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s))
           (attempted nil)
           (refuse (lambda (_backend _id _dir args)
                     (push args attempted)
                     (error "The backend refused to start"))))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (advice-add 'claude-manager-host-start :before refuse
                  '((name . cm-test-chain-refuse)))
      (unwind-protect
          (claude-manager-local-operations-test--ui t
            (should (eq 'error
                        (car (claude-manager-local-operations-test--resume id)))))
        (advice-remove 'claude-manager-host-start 'cm-test-chain-refuse))
      (should (= 1 (length attempted)))
      (should (equal (claude-manager-chain-test-id "B")
                     (cadr (member "--resume" (car attempted)))))
      (claude-manager-local-operations-test--stored-is s "A"))))

(ert-deftest claude-manager-local-resume-with-stop-running-t-stops-the-continuation-without-asking ()
  "T672: option t: no question, stop, B resumed."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-resume-stop-running t)
           (s (claude-manager-local-operations-test--seed-chain))
           (id (claude-manager-session-id s)))
      (claude-manager-chain-test-walk (claude-manager-chain-test-base) "AB")
      (claude-manager-local-operations-test--listed)
      (claude-manager-local-operations-test--ui nil
        (let ((result (claude-manager-local-operations-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should (null claude-manager-local-operations-test--prompts)))
      (should (equal (claude-manager-local-operations-test--stopped)
                     (claude-manager-local-operations-test--calls "stop")))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-local-operations-test--resumed 2))))))

;;; The check of `nc' before creating or resuming (async-nc-check)
;;
;; The `nc' found by the harness is already checked.  These tests put a fake
;; one, not checked yet, first in `exec-path' (see
;; `claude-manager-test-make-fake-nc'); sessions that have to exist before are
;; made first.

(defun claude-manager-local-operations-test--create (dir)
  "Create a session in DIR with a recording callback; return the handle."
  (claude-manager-local-operations-test--bounded 10
    (claude-manager-test-start (claude-manager-create dir))))

(defun claude-manager-local-operations-test--result (handle)
  "Return (STATUS ERR) of the one call the callback of HANDLE got."
  (let ((calls (plist-get handle :calls)))
    (should (= 1 (length calls)))
    (list (nth 0 (car calls)) (nth 2 (car calls)))))

(defun claude-manager-local-operations-test--unusable (fake)
  "The error that refuses the fake nc FAKE."
  (claude-manager-test-nc-unusable-text (plist-get fake :nc)))

(defun claude-manager-local-operations-test--shown (text messages)
  "How many of MESSAGES are TEXT."
  (cl-count text messages :test #'equal))

(defun claude-manager-local-operations-test--no-session (id)
  "Check that nothing is left of the session ID that was being created."
  (claude-manager-test-run-timers)
  (should-not (claude-manager-session-get id))
  (should-not (claude-manager-operation-get id))
  (should-not (claude-manager-operation-step id))
  (claude-manager-panel-refresh)
  (should-not (claude-manager-core-test-row id))
  (should-not (claude-manager-core-test-saved-entry id)))

(defun claude-manager-local-operations-test--launched-ok (handle)
  "Drive HANDLE to its end and check that the session was launched."
  (claude-manager-test-await-handle handle)
  (should (equal '(ok nil)
                 (claude-manager-local-operations-test--result handle)))
  (let ((s (plist-get handle :value)))
    (should (eq 'idle (claude-manager-session-state s)))
    (should (claude-manager-host-live-p (claude-manager-session-handle s)))))

(ert-deftest claude-manager-creating-with-an-unchecked-nc-returns-while-nc-runs-and-launches-after ()
  "T9: STARTING, not saved, nothing launched until `nc' answers; checked once."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (let* ((other (claude-manager-session-id
                   (claude-manager-core-test-create "other")))
           (dir (claude-manager-core-test-mkdir "proj"))
           (dir2 (claude-manager-core-test-mkdir "second")))
      (claude-manager-panel-open)
      (claude-manager-test-with-fake-nc (fake 'gate)
        (let* ((h (claude-manager-local-operations-test--create dir))
               (s (plist-get h :value))
               (id (claude-manager-session-id s)))
          (claude-manager-test-fake-nc-wait-runs fake 1)
          (should (claude-manager-test-fake-nc-alive fake))
          (should-not (plist-get h :calls))
          (should (eq 'dead (claude-manager-session-state s)))
          (should (eq 'starting (claude-manager-operation-step id)))
          (should (equal "STARTING"
                         (claude-manager-local-operations-test--label id)))
          (should (= 1 (claude-manager-local-operations-test--starts)))
          ;; Saving for another reason leaves the new session out.
          (claude-manager-rename other "renamed")
          (claude-manager-test-run-timers)
          (should (equal "renamed"
                         (plist-get (claude-manager-core-test-saved-entry other)
                                    :name)))
          (should-not (claude-manager-core-test-saved-entry id))
          (claude-manager-test-fake-nc-open fake)
          (claude-manager-local-operations-test--launched-ok h)
          (should (eq s (nth 1 (car (plist-get h :calls)))))
          (should (equal (claude-manager-naming-tags dir)
                         (claude-manager-session-tags s)))
          (should (claude-manager-core-test-saved-entry id))
          (should (= 2 (claude-manager-local-operations-test--starts)))
          (should (equal '("-h") (claude-manager-test-fake-nc-runs fake))))
        ;; Known from now on: immediate.
        (let ((h (claude-manager-local-operations-test--create dir2)))
          (should (equal '(ok nil)
                         (claude-manager-local-operations-test--result h)))
          (should (= 3 (claude-manager-local-operations-test--starts)))
          (should (equal '("-h") (claude-manager-test-fake-nc-runs fake))))))))

(ert-deftest claude-manager-creating-with-an-nc-without-unix-sockets-fails-once-and-later-at-once ()
  "T10: error naming `nc' and nothing left; the next create refuses at once."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'no-unix)
        (let ((text (claude-manager-local-operations-test--unusable fake)))
          (claude-manager-core-test-capturing-messages messages
            (let* ((h (claude-manager-local-operations-test--create dir))
                   (id (claude-manager-session-id (plist-get h :value))))
              (claude-manager-test-await-handle h)
              (should (equal (list 'error text)
                             (claude-manager-local-operations-test--result h)))
              (should (= 1 (claude-manager-local-operations-test--shown
                            text messages)))
              (claude-manager-local-operations-test--no-session id)))
          (should-not (claude-manager-sessions))
          (should-not (file-exists-p claude-manager-registry-file))
          (should (= 0 (claude-manager-local-operations-test--starts)))
          (let* ((calls nil)
                 (err (should-error (claude-manager-create
                                     dir (lambda (&rest args) (push args calls)))
                                    :type 'user-error)))
            (should (equal text (error-message-string err)))
            (claude-manager-core-test-flush)
            (should-not calls))
          (should-not (claude-manager-sessions))
          (should (= 1 (length (claude-manager-test-fake-nc-runs fake))))
          (should (= 0 (claude-manager-local-operations-test--starts))))))))

(ert-deftest claude-manager-creating-with-a-hung-nc-fails-after-five-seconds-and-checks-again ()
  "T11: nothing at 4.9 s; then the error, no row, `nc' and its child ended; the
answer is not kept, so the next create asks again."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'hang)
        (let ((text (claude-manager-local-operations-test--unusable fake)))
          (claude-manager-core-test-capturing-messages messages
            (let* ((h (claude-manager-local-operations-test--create dir))
                   (id (claude-manager-session-id (plist-get h :value))))
              (claude-manager-test-fake-nc-wait-runs fake 1)
              (should (= 2 (length (claude-manager-test-fake-nc-alive fake))))
              (should (eq 'starting (claude-manager-operation-step id)))
              (claude-manager-test-advance-clock 4.9)
              (claude-manager-test-settle 0.1)
              (should-not (plist-get h :calls))
              (should (= 2 (length (claude-manager-test-fake-nc-alive fake))))
              (should (equal "STARTING"
                             (claude-manager-local-operations-test--label id)))
              (claude-manager-test-advance-clock 0.2)
              (claude-manager-test-settle 0.1)
              (should (equal (list 'error text)
                             (claude-manager-local-operations-test--result h)))
              (should (= 1 (claude-manager-local-operations-test--shown
                            text messages)))
              (should (claude-manager-test-wait-until
                       (lambda () (null (claude-manager-test-fake-nc-alive fake)))
                       2))
              (claude-manager-local-operations-test--no-session id)))
          (should-not (file-exists-p claude-manager-registry-file))
          (should (= 0 (claude-manager-local-operations-test--starts)))
          (claude-manager-test-fake-nc-set-mode fake 'unix)
          (claude-manager-local-operations-test--launched-ok
           (claude-manager-local-operations-test--create dir))
          (should (= 2 (length (claude-manager-test-fake-nc-runs fake))))
          (should (= 1 (claude-manager-local-operations-test--starts))))))))

(ert-deftest claude-manager-killing-a-session-while-nc-is-checked-cancels-it-and-keeps-no-answer ()
  "T12: k asks nothing; cancelled once, row and processes gone, never launched."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'hang)
        (claude-manager-core-test-capturing-messages messages
          (claude-manager-local-operations-test--ui t
            (let* ((h (claude-manager-local-operations-test--create dir))
                   (id (claude-manager-session-id (plist-get h :value))))
              (claude-manager-test-fake-nc-wait-runs fake 1)
              (claude-manager-local-operations-test--press
               #'claude-manager-kill-session id)
              (should-not claude-manager-local-operations-test--prompts)
              (should-not claude-manager-local-operations-test--other-prompts)
              (should (equal (list 'cancelled
                                   claude-manager-local-operations-test--cancelled)
                             (claude-manager-local-operations-test--result h)))
              (should (claude-manager-test-wait-until
                       (lambda () (null (claude-manager-test-fake-nc-alive fake)))
                       2))
              (claude-manager-local-operations-test--no-session id)
              (setq messages nil)
              (claude-manager-test-advance-clock 30)
              (claude-manager-test-settle 0.3)
              (should-not messages)
              (should (= 1 (length (plist-get h :calls))))
              (should (= 0 (claude-manager-local-operations-test--starts))))))
        (claude-manager-test-fake-nc-set-mode fake 'unix)
        (claude-manager-local-operations-test--launched-ok
         (claude-manager-local-operations-test--create dir))
        (should (= 2 (length (claude-manager-test-fake-nc-runs fake))))
        (should (= 1 (claude-manager-local-operations-test--starts)))))))

(ert-deftest claude-manager-a-restart-while-nc-is-checked-forgets-the-new-session-silently ()
  "T13: no session, row or saved entry; `nc' ended; no launch and no callback."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'hang)
        (let* ((h (claude-manager-local-operations-test--create dir))
               (id (claude-manager-session-id (plist-get h :value))))
          (claude-manager-test-fake-nc-wait-runs fake 1)
          ;; A new Emacs: nothing in memory, the registry is read from disk.
          (clrhash claude-manager--registry)
          (setq claude-manager-core--started nil)
          (claude-manager-core-test-capturing-messages messages
            (claude-manager-startup)
            (should (claude-manager-test-wait-until
                     (lambda () (null (claude-manager-test-fake-nc-alive fake)))
                     2))
            (claude-manager-local-operations-test--no-session id)
            (claude-manager-test-advance-clock 30)
            (claude-manager-test-settle 0.3)
            (should-not messages))
          (should-not (plist-get h :calls))
          (should-not (claude-manager-sessions))
          (should (= 0 (claude-manager-local-operations-test--starts))))))))

(ert-deftest claude-manager-a-launch-that-fails-after-the-nc-check-reaches-the-callback ()
  "T14: nothing signalled; the error is shown once, the row removed, nothing saved."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (setf (claude-manager-core-test-backend-fail claude-manager-backend) t)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'gate)
        (claude-manager-core-test-capturing-messages messages
          (let* ((h (claude-manager-local-operations-test--create dir))
                 (id (claude-manager-session-id (plist-get h :value))))
            (should-not (plist-get h :calls))
            (claude-manager-test-fake-nc-open fake)
            (claude-manager-test-await-handle h)
            (pcase-let ((`(,status ,err)
                         (claude-manager-local-operations-test--result h)))
              (should (eq 'error status))
              (should (string-match-p "\\`Cannot start claude: " err))
              (should (= 1 (claude-manager-local-operations-test--shown
                            err messages))))
            (claude-manager-local-operations-test--no-session id)))
        (should-not (claude-manager-sessions))
        (should-not (file-exists-p claude-manager-registry-file))))))

(ert-deftest claude-manager-resuming-with-an-unchecked-nc-checks-it-before-anything-else ()
  "T15: RESUMING with no `claude agents' call until `nc' answers; checked once."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed))
           (id (claude-manager-session-id s)))
      (claude-manager-test-with-fake-nc (fake 'gate)
        (let ((h (claude-manager-local-operations-test--bounded 10
                   (claude-manager-local-operations-test--start id))))
          (claude-manager-test-fake-nc-wait-runs fake 1)
          (claude-manager-test-settle 0.2)
          (should (eq 'resuming (claude-manager-operation-step id)))
          (should (equal "RESUMING"
                         (claude-manager-local-operations-test--label id)))
          (should (eq 'dead (claude-manager-session-state s)))
          (should-not (claude-manager-local-operations-test--calls "agents"))
          (should (= 1 (claude-manager-local-operations-test--starts)))
          (claude-manager-test-fake-nc-open fake)
          (claude-manager-test-await-handle h)
          (should (equal '(ok nil)
                         (claude-manager-local-operations-test--result h)))
          (should (claude-manager-local-operations-test--calls "agents"))
          (claude-manager-local-operations-test--should-launched s)
          (should (equal '("-h") (claude-manager-test-fake-nc-runs fake))))))))

(ert-deftest claude-manager-resuming-with-an-nc-without-unix-sockets-leaves-the-background-session-running ()
  "T16: even with the option to stop it, nothing is queried, stopped or launched."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((claude-manager-resume-stop-running t)
           (s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-panel-open)
      (claude-manager-test-with-fake-nc (fake 'no-unix)
        (let ((text (claude-manager-local-operations-test--unusable fake))
              (tooltip (lambda ()
                         (claude-manager-panel-refresh)
                         (get-text-property
                          0 'help-echo (nth 0 (claude-manager-core-test-row id))))))
          (claude-manager-core-test-capturing-messages messages
            (let ((h (claude-manager-test-start (claude-manager-resume id))))
              (claude-manager-test-await-handle h)
              (should (equal (list 'error text)
                             (claude-manager-local-operations-test--result h)))
              (should (= 1 (claude-manager-local-operations-test--shown
                            text messages)))))
          (claude-manager-test-settle 0.2)
          (should (eq 'dead (claude-manager-session-state s)))
          (should (equal "DEAD" (claude-manager-local-operations-test--label id)))
          (should (string-search text (funcall tooltip)))
          (let* ((calls nil)
                 (err (should-error (claude-manager-resume
                                     id (lambda (&rest args) (push args calls)))
                                    :type 'user-error)))
            (should (equal text (error-message-string err)))
            (claude-manager-core-test-flush)
            (should-not calls))
          (should (string-search text (funcall tooltip)))
          (should (= 1 (length (claude-manager-test-fake-nc-runs fake))))
          (should-not (claude-manager-local-operations-test--calls "agents"))
          (should-not (claude-manager-local-operations-test--calls "stop"))
          (should (claude-manager-test-agents-listed-p
                   (claude-manager-local-operations-test--home)
                   claude-manager-test-bg-short-id))
          (should (= 1 (claude-manager-local-operations-test--starts))))))))

(ert-deftest claude-manager-resuming-with-a-hung-nc-fails-after-five-seconds-and-works-later ()
  "T17a: still RESUMING at 4.9 s; then the error, DEAD, `nc' ended, no query."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed))
           (id (claude-manager-session-id s)))
      (claude-manager-test-with-fake-nc (fake 'hang)
        (let ((h (claude-manager-local-operations-test--bounded 10
                   (claude-manager-local-operations-test--start id))))
          (claude-manager-test-fake-nc-wait-runs fake 1)
          (claude-manager-test-advance-clock 4.9)
          (claude-manager-test-settle 0.1)
          (should-not (plist-get h :calls))
          (should (= 2 (length (claude-manager-test-fake-nc-alive fake))))
          (claude-manager-test-advance-clock 0.2)
          (claude-manager-test-settle 0.1)
          (should (equal (list 'error
                               (claude-manager-local-operations-test--unusable fake))
                         (claude-manager-local-operations-test--result h)))
          (should (claude-manager-test-wait-until
                   (lambda () (null (claude-manager-test-fake-nc-alive fake)))
                   2))
          (should (equal "DEAD" (claude-manager-local-operations-test--label id)))
          (should-not (claude-manager-local-operations-test--calls "agents"))
          (should (= 1 (claude-manager-local-operations-test--starts))))
        (claude-manager-test-fake-nc-set-mode fake 'unix)
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-test-await-handle h)
          (should (equal '(ok nil)
                         (claude-manager-local-operations-test--result h))))
        (claude-manager-local-operations-test--should-launched s)
        (should (= 2 (length (claude-manager-test-fake-nc-runs fake))))))))

(ert-deftest claude-manager-k-during-the-local-nc-check-cancels-it-and-leaves-no-process ()
  "T17b: k while `nc -h' runs: cancelled, the process gone, no query, no launch."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-local-operations-test--cancel-during 'nc)
    (should-not (claude-manager-local-operations-test--calls "agents"))))

(ert-deftest claude-manager-an-nc-that-changed-while-confirming-is-checked-before-launching ()
  "T18: a usable `nc' replaced during the pause: error after yes, nothing launched."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (let* ((s (claude-manager-local-operations-test--seed "background-pretty"))
           (id (claude-manager-session-id s)))
      (claude-manager-test-with-fake-nc (fake 'unix)
        (claude-manager-local-operations-test--ui t
          (let ((h (claude-manager-local-operations-test--start id)))
            (claude-manager-local-operations-test--wait-confirm id)
            (claude-manager-test-fake-nc-set-mode fake 'no-unix)
            (claude-manager-test-fake-nc-touch fake)
            (claude-manager-core-test-capturing-messages messages
              (claude-manager-local-operations-test--press
               #'claude-manager-resume-session id)
              (claude-manager-test-await-handle h)
              (let ((text (claude-manager-local-operations-test--unusable fake)))
                (should (equal (list 'error text)
                               (claude-manager-local-operations-test--result h)))
                (should (= 1 (claude-manager-local-operations-test--shown
                              text messages)))))))
        (should (= 1 (claude-manager-local-operations-test--starts)))
        (should (eq 'dead (claude-manager-session-state s)))
        (should (equal "DEAD" (claude-manager-local-operations-test--label id)))))))

(ert-deftest claude-manager-cancelling-one-of-two-creations-waiting-for-nc-leaves-the-other ()
  "T20: the first is cancelled once, the second ends ok once; one launch."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((one (claude-manager-core-test-mkdir "one"))
          (two (claude-manager-core-test-mkdir "two")))
      (claude-manager-test-with-fake-nc (fake 'gate)
        (let* ((h1 (claude-manager-local-operations-test--create one))
               (h2 (claude-manager-local-operations-test--create two))
               (id1 (claude-manager-session-id (plist-get h1 :value))))
          (claude-manager-test-fake-nc-wait-runs fake 2)
          (claude-manager-kill id1)
          (claude-manager-test-fake-nc-open fake)
          (claude-manager-local-operations-test--launched-ok h2)
          (claude-manager-test-settle 0.2)
          (should (equal (list 'cancelled
                               claude-manager-local-operations-test--cancelled)
                         (claude-manager-local-operations-test--result h1)))
          (claude-manager-local-operations-test--no-session id1)
          (should (= 1 (claude-manager-local-operations-test--starts))))))))

(ert-deftest claude-manager-an-answer-about-an-nc-that-changed-meanwhile-is-not-reused ()
  "T21: the launch goes on, and the next create asks the new program."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (let ((one (claude-manager-core-test-mkdir "one"))
          (two (claude-manager-core-test-mkdir "two")))
      (claude-manager-test-with-fake-nc (fake 'gate)
        (let ((h (claude-manager-local-operations-test--create one)))
          (claude-manager-test-fake-nc-wait-runs fake 1)
          (claude-manager-test-fake-nc-touch fake)
          (claude-manager-test-fake-nc-open fake)
          (claude-manager-local-operations-test--launched-ok h))
        (claude-manager-local-operations-test--launched-ok
         (claude-manager-local-operations-test--create two))
        (should (= 2 (length (claude-manager-test-fake-nc-runs fake))))))))

;;; A registry that cannot be written, and an `nc' killed by a signal

(defmacro claude-manager-local-operations-test--unwritable (warnings &rest body)
  "Run BODY with the registry failing to save, collecting warnings in WARNINGS.
Each element of WARNINGS is (TYPE MESSAGE)."
  (declare (indent 1))
  `(let ((,warnings nil))
     (cl-letf (((symbol-function 'claude-manager-registry-save)
                (lambda (&rest _) (error "disk full")))
               ((symbol-function 'display-warning)
                (lambda (type message &rest _)
                  (push (list type message) ,warnings))))
       ,@body)))

(defun claude-manager-local-operations-test--created-unsaved (handle warnings)
  "Check that the create of HANDLE succeeded and WARNINGS tells of the save."
  (let ((s (plist-get handle :value)))
    (should (equal (list (list 'ok s nil)) (plist-get handle :calls)))
    (let ((id (claude-manager-session-id s)))
      (should (eq s (claude-manager-session-get id)))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should-not (claude-manager-operation-get id))
      (should-not (claude-manager-operation-step id)))
    (should (member '(claude-manager
                      "Cannot save the session registry: disk full")
                    warnings))
    (should (= 1 (claude-manager-local-operations-test--starts)))))

(ert-deftest claude-manager-creating-with-a-known-nc-succeeds-and-warns-when-the-registry-cannot-be-saved ()
  "R1: Claude is running, so the create ends ok; the save failure is a warning."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-local-operations-test--unwritable warnings
        (let ((h (claude-manager-local-operations-test--create dir)))
          (claude-manager-local-operations-test--created-unsaved h warnings))))))

(ert-deftest claude-manager-creating-with-an-unchecked-nc-succeeds-and-warns-when-the-registry-cannot-be-saved ()
  "R1: the same after the check of `nc': the callback still hears ok, once."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'gate)
        (claude-manager-local-operations-test--unwritable warnings
          (let ((h (claude-manager-local-operations-test--create dir)))
            (should-not (plist-get h :calls))
            (claude-manager-test-fake-nc-open fake)
            (claude-manager-test-await-handle h)
            (claude-manager-local-operations-test--created-unsaved
             h warnings)))))))

(ert-deftest claude-manager-an-nc-killed-by-a-signal-after-printing-help-is-checked-again ()
  "R2: the create fails naming `nc', but no answer is kept about it."
  :tags '(:integration)
  (claude-manager-local-operations-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-fake-nc (fake 'killed)
        (let* ((h (claude-manager-local-operations-test--create dir))
               (id (claude-manager-session-id (plist-get h :value))))
          (claude-manager-test-await-handle h)
          (pcase-let ((`(,status ,err)
                       (claude-manager-local-operations-test--result h)))
            (should (eq 'error status))
            (should (string-match-p "\\_<nc\\_>" err)))
          (claude-manager-local-operations-test--no-session id))
        (should (= 0 (claude-manager-local-operations-test--starts)))
        (should (eq 'unknown (claude-manager-hooks-nc-status
                              (list :nc (plist-get fake :nc)))))
        (claude-manager-test-fake-nc-set-mode fake 'unix)
        (claude-manager-local-operations-test--launched-ok
         (claude-manager-local-operations-test--create dir))
        (should (= 2 (length (claude-manager-test-fake-nc-runs fake))))
        (should (= 1 (claude-manager-local-operations-test--starts)))))))

(provide 'claude-manager-local-operations-test)
;;; claude-manager-local-operations-test.el ends here
