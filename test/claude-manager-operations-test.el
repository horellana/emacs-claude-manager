;;; claude-manager-operations-test.el --- Operations that do not block Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; non-blocking-session-ops, slice 1 (plan T7-T31 and T39b): the operation of
;; a session (RESUMING, CONFIRM, cancellation, errors after the command
;; returned) seen through `claude-manager-resume', `claude-manager-kill', the
;; panel commands and the callbacks, against the fake remote host of
;; test/bin/ssh-stub (real processes, so every test is :integration).
;;
;; The tests run on the fake clock and fake timers (inside the real-timer
;; environment of `claude-manager-remote-core-test-with'), so the expiry of a
;; pause and the timeout of an ssh call move with
;; `claude-manager-test-advance-clock'.  Real time passes only for the stub
;; processes.  "Does not block" is asserted as "the call returns while the stub
;; still runs": a timer that fires during the operation proves nothing, since
;; Emacs runs timers inside `accept-process-output'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-remote nil t)
(require 'claude-manager-commands nil t)

(defvar claude-manager-core--confirm-timeout)
(defvar claude-manager-remote--preflight-timeout)
(defvar claude-manager-resume-stop-running)
(defvar claude-manager-core--stop-script-wait)
(defvar claude-manager--registry)

;;; Texts that are contracts

(defconst claude-manager-operations-test--busy
  "This session already has an operation in progress")

(defconst claude-manager-operations-test--cancelled "Operation cancelled")

(defconst claude-manager-operations-test--expired
  "The confirmation expired; the session was not resumed")

(defconst claude-manager-operations-test--bg-question
  (concat "The conversation is still in the background ("
          claude-manager-test-bg-short-id
          ") on testhost. Stop it and resume it here? "))

(defconst claude-manager-operations-test--bg-refusal
  (concat "The conversation is still in the background on testhost: open it with \"claude attach "
          claude-manager-test-bg-short-id "\""))

(defun claude-manager-operations-test--pause-regexp (name question)
  "Regexp of the message that tells the user an operation of NAME waits.
QUESTION is the text of the question it will ask."
  (concat "\\`\"" (regexp-quote name) "\": "
          (regexp-quote (string-trim question))
          " +Press R in the panel to answer or k to cancel\\.\\'"))

;;; Environment and helpers

(defmacro claude-manager-operations-test-with (&rest body)
  "Run BODY on the fake remote host with fake timers.
The keywords of `claude-manager-remote-test-with' may come first."
  (declare (indent 0))
  (let (options)
    (while (keywordp (car body))
      (push (pop body) options)
      (push (pop body) options))
    `(claude-manager-remote-core-test-with ,@(nreverse options)
       (claude-manager-test-with-fake-timers ,@body))))

(defun claude-manager-operations-test--seed (&optional name)
  "Seed one dead remote session called NAME (default \"api\"); return its id."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :dir (claude-manager-remote-core-test-dir (or name "proj"))
           :name (or name "api")))
    id))

(defun claude-manager-operations-test--bg-seed (&optional fixture)
  "Seed a dead remote session whose conversation runs in background; return its id.
FIXTURE (default background-pretty) is what the fake remote lists."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :claude-id claude-manager-test-bg-claude-id
           :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
    (claude-manager-remote-test-agents-install (or fixture "background-pretty"))
    id))

(defun claude-manager-operations-test--session (id)
  (claude-manager-session-get id))

(defun claude-manager-operations-test--state (id)
  (claude-manager-session-state (claude-manager-session-get id)))

(defun claude-manager-operations-test--step (id)
  (claude-manager-operation-step id))

(defun claude-manager-operations-test--label (id)
  "Text of the State cell of the panel row of ID, redrawn first."
  (claude-manager-remote-core-test-label id))

(defun claude-manager-operations-test--help (id)
  "Tooltip of the State cell of the panel row of ID."
  (claude-manager-remote-core-test-label id)
  (get-text-property 0 'help-echo (nth 0 (claude-manager-core-test-row id))))

(defun claude-manager-operations-test--preflights ()
  "Stub calls that ran the preflight script (not the stop script, not a launch)."
  (cl-remove-if-not
   (lambda (c)
     (and (not (member "-tt" (plist-get c :argv)))
          (string-match-p "sockdir=ok"
                          (claude-manager-remote-core-test--command c))))
   (claude-manager-remote-test-calls)))

(defun claude-manager-operations-test--stop-calls ()
  "Calls of `claude stop' the fake host received."
  (cl-remove-if-not (lambda (c) (equal (car c) "stop"))
                    (claude-manager-remote-test-agents-log)))

(defun claude-manager-operations-test--wait-stub ()
  "Wait until the stub logged a call; return the pid of the first one."
  (should (claude-manager-test-wait-until
           (lambda () (claude-manager-remote-test-calls)) 10))
  (plist-get (car (claude-manager-remote-test-calls)) :pid))

(defun claude-manager-operations-test--wait-confirm (id)
  "Wait until the operation of ID paused in CONFIRM."
  (should (claude-manager-test-wait-until
           (lambda () (eq 'confirm (claude-manager-operation-step id))) 10)))

(defun claude-manager-operations-test--status (handle)
  "Statuses of the callback calls recorded in HANDLE."
  (mapcar #'car (plist-get handle :calls)))

(defvar claude-manager-operations-test--prompted nil
  "Names of the question functions called while prompts were forbidden.")

(defmacro claude-manager-operations-test--forbidding-prompts (&rest body)
  "Run BODY with every way of asking the user recording the call and answering nil."
  (declare (indent 0))
  `(let ((claude-manager-operations-test--prompted nil))
     (cl-letf (((symbol-function 'y-or-n-p)
                (lambda (&rest _) (push 'y-or-n-p claude-manager-operations-test--prompted) nil))
               ((symbol-function 'read-passwd)
                (lambda (&rest _) (push 'read-passwd claude-manager-operations-test--prompted) nil))
               ((symbol-function 'read-from-minibuffer)
                (lambda (&rest _) (push 'read-from-minibuffer claude-manager-operations-test--prompted) nil))
               ((symbol-function 'read-string)
                (lambda (&rest _) (push 'read-string claude-manager-operations-test--prompted) nil))
               ((symbol-function 'completing-read)
                (lambda (&rest _) (push 'completing-read claude-manager-operations-test--prompted) nil)))
       ,@body)))

(defun claude-manager-operations-test--should-one-launch ()
  "Wait for the launch record of the stub, then check that it stays one.
The stub writes its record some tens of ms after it starts."
  (claude-manager-remote-core-test-wait-launches 1 5)
  (claude-manager-test-settle 0.15)
  (should (= 1 (length (claude-manager-remote-test-launch-calls)))))

(defun claude-manager-operations-test--press (key id)
  "Press KEY (R, k, x, r or t) on the panel row of session ID."
  (claude-manager-remote-core-test-command-on-row
   id (lookup-key claude-manager-panel-mode-map (kbd key))))

;;; T7-T9 the row while the operation runs

(ert-deftest claude-manager-resume-shows-resuming-while-the-preflight-runs ()
  "T7: the host takes 1 s; the row says RESUMING and the state stays dead; then IDLE."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--seed)))
      (claude-manager-remote-test-set-delay 1)
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (should (equal "RESUMING" (claude-manager-operations-test--label id)))
        (should (eq 'resuming (claude-manager-operations-test--step id)))
        (should (eq 'dead (claude-manager-operations-test--state id)))
        (should (null (plist-get h :calls)))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))
        (should (null (claude-manager-operations-test--step id)))
        (should (equal "IDLE" (claude-manager-operations-test--label id)))))))

(ert-deftest claude-manager-a-registry-save-during-a-resume-never-writes-the-operation ()
  "T8: saving the registry while one session resumes leaves its entry as it was and holds no step."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let* ((a (claude-manager-uuid))
           (b (claude-manager-uuid)))
      (claude-manager-remote-core-test-seed
       (list :id a :dir (claude-manager-remote-core-test-dir "a") :name "a")
       (list :id b :dir (claude-manager-remote-core-test-dir "b") :name "b"))
      (let ((before (claude-manager-core-test-saved-entry a))
            (text (lambda ()
                    (with-temp-buffer
                      (insert-file-contents claude-manager-registry-file)
                      (buffer-string)))))
        (should before)
        (claude-manager-remote-test-set-delay 1)
        (let ((h (claude-manager-test-start (claude-manager-resume a))))
          (should (equal "RESUMING" (claude-manager-operations-test--label a)))
          (claude-manager-rename b "otro")
          (should (equal "otro" (plist-get (claude-manager-core-test-saved-entry b)
                                           :name)))
          (should (equal before (claude-manager-core-test-saved-entry a)))
          (dolist (needle '("RESUMING" "resuming" "confirm"))
            (should-not (string-search needle (funcall text))))
          (should (eq 'ok (car (claude-manager-test-await-handle h))))
          (claude-manager-core-test-flush 3)
          (dolist (needle '("RESUMING" "resuming" "confirm"))
            (should-not (string-search needle (funcall text)))))))))

(ert-deftest claude-manager-a-restart-in-the-middle-of-a-resume-finds-the-session-dead-and-resumable ()
  "T9: reloading the registry mid-operation shows DEAD without a label; a new resume ends ok."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--seed)))
      (claude-manager-remote-test-set-delay 1)
      (claude-manager-test-start (claude-manager-resume id))
      (should (equal "RESUMING" (claude-manager-operations-test--label id)))
      ;; A new Emacs: nothing in memory, the registry is read from disk.
      (clrhash claude-manager--registry)
      (setq claude-manager-core--started nil)
      (claude-manager-startup)
      (claude-manager-panel-refresh)
      (should (equal "DEAD" (claude-manager-operations-test--label id)))
      (should (null (claude-manager-operations-test--step id)))
      (should (eq 'dead (claude-manager-operations-test--state id)))
      (claude-manager-remote-test-set-delay nil)
      (should (eq 'ok (car (claude-manager-test-await (claude-manager-resume id)))))
      ;; The operation of the old Emacs ends too, and launches nothing.
      (should (claude-manager-test-wait-until
               (lambda () (null (claude-manager-test-live-helper-processes))) 5))
      (claude-manager-test-settle 0.2)
      (claude-manager-operations-test--should-one-launch))))

;;; T10-T11 one operation per session

(ert-deftest claude-manager-a-second-resume-while-one-runs-is-refused-and-starts-nothing ()
  "T10: synchronous user-error; the callback of the refused call never runs; one preflight; the first ends ok once."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--seed))
          (second nil))
      (claude-manager-remote-test-set-delay 1)
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (let ((err (should-error
                    (claude-manager-resume id (lambda (&rest a) (push a second)))
                    :type 'user-error)))
          (should (equal claude-manager-operations-test--busy (cadr err))))
        (should (equal '(ok) (progn (claude-manager-test-await-handle h)
                                    (claude-manager-operations-test--status h))))
        (claude-manager-test-settle 0.2)
        (should (null second))
        (should (= 1 (length (claude-manager-operations-test--preflights))))
        (claude-manager-operations-test--should-one-launch)))))

(ert-deftest claude-manager-pressing-r-on-a-row-that-is-resuming-is-refused-without-a-second-preflight ()
  "T11: R on a RESUMING row (not paused) is refused; one preflight in all."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--seed)))
      (claude-manager-remote-test-set-delay 1)
      (let ((h (claude-manager-test-start (claude-manager-resume id)))
            (refusals nil))
        (should (equal "RESUMING" (claude-manager-operations-test--label id)))
        (claude-manager-core-test-capturing-messages messages
          (condition-case err
              (claude-manager-operations-test--press "R" id)
            (user-error (push (cadr err) refusals)))
          (should (or (member claude-manager-operations-test--busy refusals)
                      (member claude-manager-operations-test--busy messages))))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))
        (should (= 1 (length (claude-manager-operations-test--preflights))))
        (claude-manager-operations-test--should-one-launch)))))

;;; T12-T14, T29, T31 cancelling

(defun claude-manager-operations-test--cancel-mid-step ()
  "Start a resume whose host takes 5 s, press k on its row; return (ID HANDLE PID MESSAGES).
Asserts what T12 asserts about the key itself: no question was asked."
  (let ((id (claude-manager-operations-test--seed)))
    (claude-manager-remote-test-set-delay 5)
    (let ((h (claude-manager-test-start (claude-manager-resume id)))
          (pid (claude-manager-operations-test--wait-stub)))
      (should (equal "RESUMING" (claude-manager-operations-test--label id)))
      (let (shown)
        (claude-manager-core-test-capturing-messages messages
          (claude-manager-remote-core-test-ui nil t
            (claude-manager-operations-test--press "k" id)
            (should (null claude-manager-remote-core-test--confirm-prompts)))
          (setq shown (copy-sequence messages)))
        (list id h pid shown)))))

(ert-deftest claude-manager-k-on-a-resuming-row-cancels-it-without-asking-and-leaves-no-process ()
  "T12: no question; callback cancelled once; \"Operation cancelled\"; stub and group gone; nothing launched; DEAD."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (pcase-let ((`(,id ,h ,pid ,messages)
                 (claude-manager-operations-test--cancel-mid-step)))
      (should (equal '(cancelled) (claude-manager-operations-test--status h)))
      (should (member claude-manager-operations-test--cancelled messages))
      (should (claude-manager-test-wait-until
               (lambda () (and (not (claude-manager-remote-test-process-alive-p pid))
                               (not (claude-manager-remote-test-group-alive-p pid))))
               2))
      (should (null (claude-manager-test-live-helper-processes)))
      (claude-manager-test-settle 0.2)
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (eq 'dead (claude-manager-operations-test--state id)))
      (should (null (claude-manager-operations-test--step id)))
      (should (equal "DEAD" (claude-manager-operations-test--label id))))))

(ert-deftest claude-manager-a-cancelled-operation-stays-quiet-when-its-timeout-would-have-come ()
  "T13: 30 s later the callback count is still one, no timeout message, no launch, no state change."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (pcase-let ((`(,id ,h ,_pid ,_messages)
                 (claude-manager-operations-test--cancel-mid-step)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-test-advance-clock 30)
        (claude-manager-test-settle 0.2)
        (should (equal '(cancelled) (claude-manager-operations-test--status h)))
        (should-not (cl-some (lambda (m) (string-match-p "respond" m)) messages)))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (eq 'dead (claude-manager-operations-test--state id)))
      (should (equal "DEAD" (claude-manager-operations-test--label id))))))

(ert-deftest claude-manager-a-new-operation-after-a-cancel-is-not-disturbed-by-the-cancelled-one ()
  "T14: cancel, start again before anything is pumped: the first is cancelled once, the second ends ok once, one launch."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (pcase-let ((`(,id ,h1 ,_pid ,_messages)
                 (claude-manager-operations-test--cancel-mid-step)))
      (claude-manager-remote-test-set-delay nil)
      (let ((h2 (claude-manager-test-start (claude-manager-resume id))))
        (should (equal '(ok) (progn (claude-manager-test-await-handle h2)
                                    (claude-manager-operations-test--status h2)))))
      (claude-manager-test-settle 0.3)
      (should (equal '(cancelled) (claude-manager-operations-test--status h1)))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
      (claude-manager-test-settle 0.2)
      (claude-manager-operations-test--should-one-launch))))

(ert-deftest claude-manager-cancelling-one-resume-leaves-another-session-to-finish ()
  "T29: two sessions resume together; k on A; B ends ok; one launch."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let* ((a (claude-manager-uuid))
           (b (claude-manager-uuid)))
      (claude-manager-remote-core-test-seed
       (list :id a :dir (claude-manager-remote-core-test-dir "a") :name "a")
       (list :id b :dir (claude-manager-remote-core-test-dir "b") :name "b"))
      (claude-manager-remote-test-set-delay 1)
      (let ((ha (claude-manager-test-start (claude-manager-resume a)))
            (hb (claude-manager-test-start (claude-manager-resume b))))
        (should (equal "RESUMING" (claude-manager-operations-test--label a)))
        (should (equal "RESUMING" (claude-manager-operations-test--label b)))
        (claude-manager-remote-core-test-ui nil t
          (claude-manager-operations-test--press "k" a))
        (should (equal '(cancelled) (claude-manager-operations-test--status ha)))
        (should (equal '(ok) (progn (claude-manager-test-await-handle hb)
                                    (claude-manager-operations-test--status hb))))
        (claude-manager-test-settle 0.3)
        (claude-manager-operations-test--should-one-launch)
        (should (eq 'dead (claude-manager-operations-test--state a)))
        (should (equal "DEAD" (claude-manager-operations-test--label a)))
        (should (equal "IDLE" (claude-manager-operations-test--label b)))))))

;;; T15-T16 errors after the command returned

(ert-deftest claude-manager-a-silent-host-ends-the-resume-with-an-error-after-ten-seconds ()
  "T15: the call returns; nothing at 9.9 s; at 10 s the error (callback, message, tooltip); DEAD; the stub is gone."
  :tags '(:integration)
  (claude-manager-operations-test-with :env '("SSH_STUB_SLEEP=30")
    (let ((id (claude-manager-operations-test--seed))
          (text "testhost did not respond within 10 s"))
      (claude-manager-core-test-capturing-messages messages
        (let ((h (claude-manager-test-start (claude-manager-resume id)))
              (pid (claude-manager-operations-test--wait-stub)))
          (should (null (plist-get h :calls)))
          (claude-manager-test-advance-clock 9.9)
          (should (null (plist-get h :calls)))
          (should (claude-manager-remote-test-process-alive-p pid))
          (claude-manager-test-advance-clock 0.2)
          (should (equal (list (list 'error (claude-manager-session-get id) text))
                         (plist-get h :calls)))
          (should (member text messages))
          (should (equal "DEAD" (claude-manager-operations-test--label id)))
          (should (string-match-p (regexp-quote text)
                                  (claude-manager-operations-test--help id)))
          (should (claude-manager-test-wait-until
                   (lambda () (not (claude-manager-remote-test-process-alive-p pid)))
                   2)))))))

(defun claude-manager-operations-test--fail-by-timeout (id)
  "Resume ID against a host that takes 5 s with a 1 s timeout; return the error text."
  (claude-manager-remote-test-set-delay 5)
  (let ((h (let ((claude-manager-remote--preflight-timeout 1))
             (claude-manager-test-start (claude-manager-resume id)))))
    (claude-manager-test-advance-clock 1.2)
    (pcase (car (plist-get h :calls))
      (`(error ,_session ,err) err)
      (other (ert-fail (format "the resume did not fail: %S" other))))))

(ert-deftest claude-manager-the-error-of-a-failed-resume-stays-in-the-tooltip-until-the-next-operation-succeeds ()
  "T16: it survives redraws and is gone once a later operation ends ok."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let* ((id (claude-manager-operations-test--seed))
           (text (claude-manager-operations-test--fail-by-timeout id)))
      (should (equal "testhost did not respond within 1 s" text))
      (should (string-match-p (regexp-quote text)
                              (claude-manager-operations-test--help id)))
      (claude-manager-core-test-flush 3)
      (claude-manager-panel-refresh)
      (claude-manager-test-advance-clock 5)
      (should (string-match-p (regexp-quote text)
                              (claude-manager-operations-test--help id)))
      (claude-manager-remote-test-set-delay nil)
      (should (eq 'ok (car (claude-manager-test-await (claude-manager-resume id)))))
      (should-not (string-match-p (regexp-quote text)
                                  (or (claude-manager-operations-test--help id) ""))))))

(ert-deftest claude-manager-the-error-of-a-failed-resume-is-not-kept-across-a-restart ()
  "T16: a reloaded registry shows the dead session without the error."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let* ((id (claude-manager-operations-test--seed))
           (text (claude-manager-operations-test--fail-by-timeout id)))
      (should (string-match-p (regexp-quote text)
                              (claude-manager-operations-test--help id)))
      (clrhash claude-manager--registry)
      (setq claude-manager-core--started nil)
      (claude-manager-startup)
      (claude-manager-panel-refresh)
      (should (equal "DEAD" (claude-manager-operations-test--label id)))
      (should-not (string-match-p (regexp-quote text)
                                  (or (claude-manager-operations-test--help id) ""))))))

;;; T17 preflight failures reach the callback with the old texts

(defmacro claude-manager-operations-test--each-host-failure (&rest rows)
  "One block per row (NAME OPTIONS PREPARE EXPECTED).
OPTIONS are the keywords of `claude-manager-remote-test-with'; PREPARE is a
form run with DIR bound to the remote directory of the session; EXPECTED is
a form giving the error text, with DIR and HOST bound."
  `(progn
     ,@(mapcar
        (lambda (row)
          (pcase-let ((`(,name ,options ,prepare ,expected) row))
            `(ert-info (,name)
               (claude-manager-operations-test-with ,@options
                 (let* ((id (claude-manager-operations-test--seed))
                        (dir (claude-manager-remote-core-test-dir "proj"))
                        (host "testhost"))
                   (ignore dir host)
                   ,prepare
                   (let ((err (claude-manager-core-test-late-error
                                (claude-manager-resume id))))
                     (should (equal ,expected err)))
                   (should (null (claude-manager-remote-test-launch-calls)))
                   (should (null (claude-manager-operations-test--step id)))
                   (should (eq 'dead (claude-manager-operations-test--state id)))
                   (should (equal "DEAD"
                                  (claude-manager-operations-test--label id))))))))
        rows)))

(ert-deftest claude-manager-preflight-failures-while-resuming-reach-the-callback-with-their-old-texts ()
  "T17: ssh 255, jq missing, nc without -U, a missing directory, no login: same text, message, no launch, DEAD."
  :tags '(:integration)
  (claude-manager-operations-test--each-host-failure
   ("ssh exits 255" (:env '("SSH_STUB_EXIT=255")) nil
    "Could not run ssh on testhost: ")
   ("jq missing" (:hide '("jq")) nil
    "Missing programs on testhost: jq")
   ("nc without -U" (:programs '("uname" "claude" "git" "nc")) nil
    "The nc of testhost does not support Unix sockets (-U)")
   ("missing directory" nil (delete-directory dir)
    (format "Directory %s does not exist on %s" dir host))
   ("claude not logged in" (:env '("SSH_STUB_AUTH")) nil
    "Claude Code is not logged in on testhost")))

;;; T18 what is detected at once stays synchronous

(ert-deftest claude-manager-errors-detected-before-starting-stay-synchronous-and-start-nothing ()
  "T18: no callback, no label, no ssh call, no new process, for each early error."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((live (claude-manager-remote-core-test-create "live"))
           (dead-no-conv (claude-manager-uuid))
           (dead-local (claude-manager-uuid))
           (dead-scp (claude-manager-uuid))
           (gone (expand-file-name "gone" (getenv "HOME")))
           (called nil)
           (cb (lambda (&rest args) (push args called))))
      (dolist (spec `((,dead-no-conv "/ssh:testhost:/tmp/x" nil)
                      (,dead-local ,gone t)
                      (,dead-scp "/scp:testhost:/tmp/x" t)))
        (claude-manager-session-register
         (make-claude-manager-session
          :id (nth 0 spec) :dir (nth 1 spec)
          :claude-session-id (and (nth 2 spec) (nth 0 spec))
          :state 'dead :changed-at 900.0)))
      (claude-manager-panel-refresh)
      (claude-manager-remote-core-test-wait-launches 1 5)
      (claude-manager-test-settle 0.15)
      (let ((calls (length (claude-manager-remote-test-calls)))
            (processes (process-list)))
        (cl-flet ((early (type text-regexp thunk)
                    (let ((err (should-error (funcall thunk) :type type)))
                      (should (string-match-p text-regexp (cadr err))))))
          (early 'user-error "not dead"
                 (lambda () (claude-manager-resume
                             (claude-manager-session-id live) cb)))
          (early 'user-error "Unknown session"
                 (lambda () (claude-manager-resume "no-such-session" cb)))
          (early 'user-error "no conversation"
                 (lambda () (claude-manager-resume dead-no-conv cb)))
          (early 'error "no longer exists"
                 (lambda () (claude-manager-resume dead-local cb)))
          (early 'user-error "scp"
                 (lambda () (claude-manager-resume dead-scp cb)))
          (early 'user-error "No such directory"
                 (lambda () (claude-manager-create
                             (expand-file-name "missing" (getenv "HOME")) cb)))
          (early 'user-error "scp"
                 (lambda () (claude-manager-create "/scp:testhost:/tmp" cb))))
        (claude-manager-test-settle 0.2)
        (should (null called))
        (should (= calls (length (claude-manager-remote-test-calls))))
        (should (equal processes (process-list)))
        (should (null (claude-manager-test-live-helper-processes)))
        (dolist (id (list dead-no-conv dead-local dead-scp
                          (claude-manager-session-id live)))
          (should (null (claude-manager-operations-test--step id))))
        (should (equal "IDLE" (claude-manager-operations-test--label
                                 (claude-manager-session-id live))))
        (dolist (id (list dead-no-conv dead-local dead-scp))
          (should (equal "DEAD" (claude-manager-operations-test--label id))))))))

;;; T19-T29 the pause

(ert-deftest claude-manager-a-background-session-pauses-the-resume-without-opening-the-minibuffer ()
  "T19: option ask: CONFIRM, the message names the question, nothing is asked, no helper process runs."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-operations-test--forbidding-prompts
          (let ((h (claude-manager-test-start (claude-manager-resume id))))
            (claude-manager-operations-test--wait-confirm id)
            (should (equal "CONFIRM" (claude-manager-operations-test--label id)))
            (should (null (plist-get h :calls)))
            (should (cl-some
                     (lambda (m)
                       (string-match-p
                        (claude-manager-operations-test--pause-regexp
                         "api" claude-manager-operations-test--bg-question)
                        m))
                     messages))
            (should (null claude-manager-operations-test--prompted))
            (should (= 0 (minibuffer-depth)))
            (should (null (claude-manager-test-live-helper-processes)))
            (claude-manager-test-settle 0.2)
            (should (null claude-manager-operations-test--prompted))
            (should (null (claude-manager-remote-test-launch-calls)))))))))

(ert-deftest claude-manager-r-on-a-paused-resume-asks-the-old-question-once-and-continues-on-yes ()
  "T20: the question is the old one; yes stops the background session then launches; ok once; one preflight."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let* ((id (claude-manager-operations-test--bg-seed))
           (listed-at-start nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-agents-listed-p
                           claude-manager-test-bg-short-id)
                          listed-at-start))))
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-operations-test--wait-confirm id)
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-operations-probe)))
        (unwind-protect
            (claude-manager-remote-core-test-ui nil t
              (claude-manager-operations-test--press "R" id)
              (should (equal (list claude-manager-operations-test--bg-question)
                             claude-manager-remote-core-test--confirm-prompts))
              (should (eq 'ok (car (claude-manager-test-await-handle h)))))
          (advice-remove 'claude-manager-host-start 'cm-test-operations-probe))
        (should (equal '(nil) listed-at-start))
        (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                       (claude-manager-operations-test--stop-calls)))
        (should (= 1 (length (claude-manager-operations-test--preflights))))
        (claude-manager-operations-test--should-one-launch)
        (should (equal "IDLE" (claude-manager-operations-test--label id)))))))

(ert-deftest claude-manager-r-and-no-ends-the-resume-with-the-old-refusal-text ()
  "T21: declined; the refusal is in the callback and in a message; nothing stopped; the background session stays; DEAD."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed)))
      (claude-manager-core-test-capturing-messages messages
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-operations-test--wait-confirm id)
          (claude-manager-remote-core-test-ui nil nil
            (claude-manager-operations-test--press "R" id)
            (should (equal (list claude-manager-operations-test--bg-question)
                           claude-manager-remote-core-test--confirm-prompts)))
          (let ((result (claude-manager-test-await-handle h)))
            (should (eq 'declined (nth 0 result)))
            (should (equal claude-manager-operations-test--bg-refusal
                           (nth 2 result))))
          (should (member claude-manager-operations-test--bg-refusal messages))))
      (claude-manager-test-settle 0.2)
      (should (null (claude-manager-operations-test--stop-calls)))
      (should (claude-manager-remote-test-agents-listed-p
               claude-manager-test-bg-short-id))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (equal "DEAD" (claude-manager-operations-test--label id))))))

(ert-deftest claude-manager-a-pause-without-an-answer-expires-and-cancels-the-resume ()
  "T22: 59.9 s still CONFIRM; at 60 s cancelled with the expiry text; DEAD; no stop, no launch, no question."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-operations-test--forbidding-prompts
          (let ((h (let ((claude-manager-core--confirm-timeout 60))
                     (prog1 (claude-manager-test-start (claude-manager-resume id))
                       (claude-manager-operations-test--wait-confirm id)))))
            (claude-manager-test-advance-clock 59.9)
            (should (equal "CONFIRM" (claude-manager-operations-test--label id)))
            (should (null (plist-get h :calls)))
            (claude-manager-test-advance-clock 0.2)
            (should (equal '(cancelled) (claude-manager-operations-test--status h)))
            (should (member claude-manager-operations-test--expired messages))
            (should (equal "DEAD" (claude-manager-operations-test--label id)))
            (should (null claude-manager-operations-test--prompted)))))
      (should (null (claude-manager-operations-test--stop-calls)))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (claude-manager-remote-test-agents-listed-p
               claude-manager-test-bg-short-id)))))

(ert-deftest claude-manager-r-after-the-expiry-starts-a-fresh-resume-that-pauses-again ()
  "T23: a new preflight call and CONFIRM again."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed))
          (claude-manager-core--confirm-timeout 60))
      (claude-manager-test-start (claude-manager-resume id))
      (claude-manager-operations-test--wait-confirm id)
      (should (= 1 (length (claude-manager-operations-test--preflights))))
      (claude-manager-test-advance-clock 61)
      (should (equal "DEAD" (claude-manager-operations-test--label id)))
      (claude-manager-operations-test--forbidding-prompts
        (claude-manager-operations-test--press "R" id)
        (claude-manager-operations-test--wait-confirm id)
        (should (equal "CONFIRM" (claude-manager-operations-test--label id)))
        (should (= 2 (length (claude-manager-operations-test--preflights))))
        (should (null claude-manager-operations-test--prompted))))))

(ert-deftest claude-manager-an-answered-pause-leaves-no-expiry-behind ()
  "T24: after yes and the launch, the timeout and one more second pass: still live, one callback, no message."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed))
          (claude-manager-core--confirm-timeout 60))
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-operations-test--wait-confirm id)
        (claude-manager-remote-core-test-ui nil t
          (claude-manager-operations-test--press "R" id))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))
        (claude-manager-core-test-capturing-messages messages
          (claude-manager-test-advance-clock 61)
          (claude-manager-test-settle 0.2)
          (should (null messages)))
        (should (equal '(ok) (claude-manager-operations-test--status h)))
        (should (claude-manager-core--live-p (claude-manager-session-get id)))
        (should (eq 'idle (claude-manager-operations-test--state id)))))))

(ert-deftest claude-manager-r-cancels-the-expiry-before-it-asks ()
  "T25: a question that takes longer than the timeout does not cancel the operation."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed))
          (claude-manager-core--confirm-timeout 60))
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-operations-test--wait-confirm id)
        (cl-letf (((symbol-function 'y-or-n-p)
                   (lambda (&rest _)
                     (claude-manager-test-advance-clock 61)
                     t)))
          (claude-manager-operations-test--press "R" id))
        (should (equal '(ok) (progn (claude-manager-test-await-handle h)
                                    (claude-manager-operations-test--status h))))
        (claude-manager-operations-test--should-one-launch)))))

(ert-deftest claude-manager-c-g-in-the-question-keeps-the-pause-with-a-fresh-expiry ()
  "T25: after a quit the row is still CONFIRM, its expiry counts from the quit, and a second R answers."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed))
          (claude-manager-core--confirm-timeout 60))
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-operations-test--wait-confirm id)
        (claude-manager-test-advance-clock 30)
        (cl-letf (((symbol-function 'y-or-n-p)
                   (lambda (&rest _) (signal 'quit nil))))
          (condition-case nil
              (claude-manager-operations-test--press "R" id)
            (quit nil)))
        (should (eq 'confirm (claude-manager-operations-test--step id)))
        (should (null (plist-get h :calls)))
        ;; 70 s after the start: the first expiry would have passed at 60 s.
        (claude-manager-test-advance-clock 40)
        (should (eq 'confirm (claude-manager-operations-test--step id)))
        (should (null (plist-get h :calls)))
        (claude-manager-remote-core-test-ui nil t
          (claude-manager-operations-test--press "R" id)
          (should (= 1 (length claude-manager-remote-core-test--confirm-prompts))))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))))))

(ert-deftest claude-manager-the-option-t-resumes-without-pausing-or-asking ()
  "T26: option t: no pause, no prompt, the background session is stopped, then launch; ok."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((claude-manager-resume-stop-running t)
          (id (claude-manager-operations-test--bg-seed)))
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should (null claude-manager-remote-core-test--confirm-prompts)))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-operations-test--stop-calls)))
      (claude-manager-operations-test--should-one-launch))))

(ert-deftest claude-manager-the-option-nil-refuses-without-pausing-or-asking ()
  "T26: option nil: no pause, no prompt, declined with the refusal text, nothing stopped."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((claude-manager-resume-stop-running nil)
          (id (claude-manager-operations-test--bg-seed)))
      (claude-manager-remote-core-test-ui nil t
        (claude-manager-core-test-capturing-messages messages
          (let ((result (claude-manager-core-test-await-answering
                          (claude-manager-resume id))))
            (should (eq 'declined (nth 0 result)))
            (should (equal claude-manager-operations-test--bg-refusal (nth 2 result)))
            (should (= 0 (nth 3 result)))
            (should (member claude-manager-operations-test--bg-refusal messages))))
        (should (null claude-manager-remote-core-test--confirm-prompts)))
      (should (null (claude-manager-operations-test--stop-calls)))
      (should (claude-manager-remote-test-agents-listed-p
               claude-manager-test-bg-short-id))
      (should (equal "DEAD" (claude-manager-operations-test--label id))))))

(ert-deftest claude-manager-an-unknown-option-value-pauses-like-ask ()
  "T27: the value `always' pauses in CONFIRM and asks nothing by itself."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((claude-manager-resume-stop-running 'always)
          (id (claude-manager-operations-test--bg-seed)))
      (claude-manager-operations-test--forbidding-prompts
        (claude-manager-test-start (claude-manager-resume id))
        (claude-manager-operations-test--wait-confirm id)
        (should (equal "CONFIRM" (claude-manager-operations-test--label id)))
        (should (null claude-manager-operations-test--prompted))
        (should (null (claude-manager-operations-test--stop-calls)))))))

(ert-deftest claude-manager-k-on-a-paused-resume-declines-it-without-asking ()
  "T28: no question; declined with the refusal text; the background session untouched; the expiry does nothing later."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--bg-seed))
          (claude-manager-core--confirm-timeout 60))
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-operations-test--wait-confirm id)
        (claude-manager-core-test-capturing-messages messages
          (claude-manager-remote-core-test-ui nil t
            (claude-manager-operations-test--press "k" id)
            (should (null claude-manager-remote-core-test--confirm-prompts)))
          (let ((result (car (plist-get h :calls))))
            (should (eq 'declined (nth 0 result)))
            (should (equal claude-manager-operations-test--bg-refusal
                           (nth 2 result))))
          (should (member claude-manager-operations-test--bg-refusal messages))
          (should (null (claude-manager-operations-test--step id)))
          (setq messages nil)
          (claude-manager-test-advance-clock 61)
          (claude-manager-test-settle 0.2)
          (should (null messages)))
        (should (= 1 (length (plist-get h :calls))))
        (should (null (claude-manager-operations-test--stop-calls)))
        (should (claude-manager-remote-test-agents-listed-p
                 claude-manager-test-bg-short-id))
        (should (equal "DEAD" (claude-manager-operations-test--label id)))))))

;;; T30-T31 `claude-manager-kill' with a callback

(ert-deftest claude-manager-kill-calls-its-callback-before-returning-when-the-session-is-live ()
  "T30: ok at once; the session dies."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (calls nil))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-kill id (lambda (&rest args) (push args calls)))
      (should (equal (list (list 'ok s nil)) calls))
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "DEAD" (claude-manager-operations-test--label id))))))

(ert-deftest claude-manager-kill-cancels-the-operation-of-a-session-and-answers-ok ()
  "T31: the resume ends cancelled once; the callback of the kill gets ok once."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--seed))
          (killed nil))
      (claude-manager-remote-test-set-delay 5)
      (let ((h (claude-manager-test-start (claude-manager-resume id)))
            (pid (claude-manager-operations-test--wait-stub)))
        (claude-manager-kill id (lambda (&rest args) (push args killed)))
        (claude-manager-test-settle 0.2)
        (should (equal '(cancelled) (claude-manager-operations-test--status h)))
        (should (equal '(ok) (mapcar #'car killed)))
        (should (claude-manager-test-wait-until
                 (lambda () (not (claude-manager-remote-test-process-alive-p pid)))
                 2))
        (should (null (claude-manager-remote-test-launch-calls)))
        (should (equal "DEAD" (claude-manager-operations-test--label id)))))))

;;; T39b rows with an operation cannot be forgotten, renamed or retagged

(ert-deftest claude-manager-x-r-and-t-on-a-row-with-an-operation-are-refused-before-asking ()
  "T39b: user-error with the operation-in-progress text; nothing asked, removed or saved."
  :tags '(:integration)
  (claude-manager-operations-test-with
    (let ((id (claude-manager-operations-test--seed)))
      (claude-manager-remote-test-set-delay 1)
      (let ((h (claude-manager-test-start (claude-manager-resume id)))
            (before (claude-manager-core-test-file-signature)))
        (should (equal "RESUMING" (claude-manager-operations-test--label id)))
        (claude-manager-operations-test--forbidding-prompts
          (dolist (key '("x" "r" "t"))
            (ert-info (key)
              (let ((err (should-error (claude-manager-operations-test--press key id)
                                       :type 'user-error)))
                (should (equal claude-manager-operations-test--busy (cadr err))))))
          (should (null claude-manager-operations-test--prompted)))
        (should (claude-manager-session-get id))
        (should (equal "api" (claude-manager-session-name
                              (claude-manager-session-get id))))
        (should (equal before (claude-manager-core-test-file-signature)))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))))))

(provide 'claude-manager-operations-test)
;;; claude-manager-operations-test.el ends here
