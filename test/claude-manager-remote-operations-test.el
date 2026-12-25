;;; claude-manager-remote-operations-test.el --- Remote operations that do not block Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; non-blocking-session-ops, slice 2 (plan T40-T66c): creating and resuming
;; remote sessions end to end without waiting for the host.  The provisional
;; row of a creation, the keychain password asked by R on a paused row and
;; verified asynchronously, the stop of a background session and the end of an
;; orphan as asynchronous ssh calls capped on the injected clock, the wait for
;; a killed session to end on timers, and what a restart does to an operation.
;;
;; Everything runs against the fake remote host of test/bin/ssh-stub (real
;; processes, so every test is :integration), on fake timers inside the
;; real-timer environment of `claude-manager-remote-core-test-with' (see
;; `claude-manager-remote-core-test-with').  A fake timer that fires while
;; the test pumps real processes proves nothing, so "does not block" is
;; asserted as "the call returns in < 50 ms while the stub takes 1 s" and the
;; timeouts are asserted by moving the fake clock with
;; `claude-manager-test-advance-clock'.
;;
;; A test that pressed a key on a row whose operation would block when it is
;; still synchronous runs under `--bounded', so it fails by itself instead of
;; waiting for the real caps.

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
(defvar claude-manager-core--kill-grace)
(defvar claude-manager-core--watcher-poll)
(defvar claude-manager-core--watcher-grace)
(defvar claude-manager-core--stop-script-cap)
(defvar claude-manager-core--stop-script-stop-timeout)
(defvar claude-manager-core--stop-script-wait)
(defvar claude-manager-core--end-orphan-wait)
(defvar claude-manager-resume-stop-running)
(defvar claude-manager--registry)

;;; Texts that are contracts

(defconst claude-manager-remote-operations-test--cancelled "Operation cancelled")

(defconst claude-manager-remote-operations-test--unlock-failed
  "Could not unlock the keychain of testhost with that password")

(defconst claude-manager-remote-operations-test--password-prompt
  "Keychain password for testhost: ")

(defconst claude-manager-remote-operations-test--bg-question
  (concat "The conversation is still in the background ("
          claude-manager-test-bg-short-id
          ") on testhost. Stop it and resume it here? "))

(defconst claude-manager-remote-operations-test--bg-failure
  (concat "Could not stop the background session "
          claude-manager-test-bg-short-id " on testhost"))

(defconst claude-manager-remote-operations-test--orphan-question
  "The conversation is still active on testhost. End it and resume it here? ")

(defconst claude-manager-remote-operations-test--orphan-refusal
  "The conversation is still active on testhost")

(defconst claude-manager-remote-operations-test--orphan-failure
  "Could not end the active conversation on testhost")

(defun claude-manager-remote-operations-test--pause-regexp (name question)
  "Regexp of the message that tells the user an operation of NAME waits.
QUESTION is the text of the question it will ask."
  (concat "\\`\"" (regexp-quote name) "\": "
          (regexp-quote (string-trim question))
          " +Press R in the panel to answer or k to cancel\\.\\'"))

;;; Environment and helpers

(defmacro claude-manager-remote-operations-test--bounded (secs &rest body)
  "Run BODY; fail after SECS real seconds instead of waiting any longer."
  (declare (indent 1))
  `(with-timeout (,secs (ert-fail (format "blocked for more than %s real seconds"
                                          ,secs)))
     ,@body))

(defun claude-manager-remote-operations-test--path (&optional name)
  "TRAMP name of a new remote directory NAME (default \"proj\")."
  (claude-manager-remote-core-test-tramp
   (claude-manager-remote-core-test-dir (or name "proj"))))

(defun claude-manager-remote-operations-test--seed (&optional name)
  "Seed one dead remote session called NAME (default \"api\"); return its id."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :dir (claude-manager-remote-core-test-dir "proj")
           :name (or name "api")))
    id))

(defun claude-manager-remote-operations-test--bg-seed ()
  "Seed a dead remote session whose conversation runs in background; return its id."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :claude-id claude-manager-test-bg-claude-id
           :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
    (claude-manager-remote-test-agents-install "background-pretty")
    id))

(defun claude-manager-remote-operations-test--orphan-seed (&rest options)
  "Seed a dead remote session and spawn a live remote process of its conversation.
OPTIONS are those of `claude-manager-remote-test-spawn-orphan'.  Return
\(ID . PGID)."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
    (cons id (apply #'claude-manager-remote-test-spawn-orphan id options))))

(defun claude-manager-remote-operations-test--label (id)
  (claude-manager-remote-core-test-label id))

(defun claude-manager-remote-operations-test--status (handle)
  "Statuses of the callback calls recorded in HANDLE."
  (mapcar #'car (plist-get handle :calls)))

(defun claude-manager-remote-operations-test--stop-calls ()
  "Calls of `claude stop' the fake host received."
  (cl-remove-if-not (lambda (c) (equal (car c) "stop"))
                    (claude-manager-remote-test-agents-log)))

(defun claude-manager-remote-operations-test--wait-stub ()
  "Wait until the stub logged a call; return the pid of the first one."
  (should (claude-manager-test-wait-until
           (lambda () (claude-manager-remote-test-calls)) 10))
  (plist-get (car (claude-manager-remote-test-calls)) :pid))

(defun claude-manager-remote-operations-test--registry-text ()
  (with-temp-buffer
    (insert-file-contents claude-manager-registry-file)
    (buffer-string)))

(defun claude-manager-remote-operations-test--recheck-pending-p ()
  "Non-nil if a fake timer is due in about one second: the next re-check."
  (cl-some (lambda (tm) (< 0.9 (- (car tm) (claude-manager-now)) 1.1))
           (claude-manager-test-fake-timers)))

(defun claude-manager-remote-operations-test--wait-recheck ()
  "Wait until the preflight in flight answered and armed the next re-check."
  (should (claude-manager-test-wait-until
           #'claude-manager-remote-operations-test--recheck-pending-p 10)))

(defun claude-manager-remote-operations-test--kill-and-spawn-orphan ()
  "Create a session, kill it through `claude-manager-kill', spawn an orphan of it.
Return (SESSION . PGID-OF-THE-ORPHAN) once the session is dead."
  (let* ((s (claude-manager-remote-core-test-create "proj"))
         (id (claude-manager-session-id s)))
    (should (claude-manager-remote-core-test-wait-ready))
    (claude-manager-kill id)
    (should (claude-manager-core-test-wait-state s 'dead 10))
    (cons s (claude-manager-remote-test-spawn-orphan
             (claude-manager-session-claude-session-id s)))))

;;; T40-T41 the provisional row of a creation

(ert-deftest claude-manager-create-returns-the-provisional-session-at-once-and-saves-it-only-when-launched ()
  "T40: not live and not in the file, row STARTING; then ok with the same session, IDLE, the physical dir in the file."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((real (claude-manager-remote-core-test-dir "real"))
           (link (claude-manager-remote-test-file "link")))
      (make-symbolic-link real link)
      (claude-manager-remote-test-set-delay 1)
      (let* ((h (claude-manager-test-start
                  (claude-manager-create (claude-manager-remote-core-test-tramp link))))
             (s (plist-get h :value))
             (id (claude-manager-session-id s)))
        (should (claude-manager-session-p s))
        (should-not (claude-manager-core--live-p s))
        (should (null (plist-get h :calls)))
        (should (null (claude-manager-core-test-saved-entry id)))
        (should (equal "STARTING" (claude-manager-remote-operations-test--label id)))
        (let ((result (claude-manager-test-await-handle h)))
          (should (eq 'ok (nth 0 result)))
          (should (eq s (nth 1 result))))
        (should (eq s (claude-manager-session-get id)))
        (should (equal "IDLE" (claude-manager-remote-operations-test--label id)))
        (should (equal (claude-manager-remote-core-test-tramp (file-truename real))
                       (plist-get (claude-manager-core-test-saved-entry id) :dir)))))))

(ert-deftest claude-manager-a-registry-save-during-an-in-flight-create-does-not-hold-the-provisional-session ()
  "T41: renaming another session while a creation runs writes the file without the new id."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((other (claude-manager-remote-operations-test--seed "otra")))
      (claude-manager-remote-test-set-delay 1)
      (let* ((h (claude-manager-test-start
                  (claude-manager-create (claude-manager-remote-operations-test--path))))
             (id (claude-manager-session-id (plist-get h :value))))
        (should (equal "STARTING" (claude-manager-remote-operations-test--label id)))
        (claude-manager-rename other "nueva")
        (should (equal "nueva" (plist-get (claude-manager-core-test-saved-entry other)
                                          :name)))
        (should-not (string-search id (claude-manager-remote-operations-test--registry-text)))
        (should (null (claude-manager-core-test-saved-entry id)))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))
        (should (claude-manager-core-test-saved-entry id))))))

;;; T42 a failed creation leaves nothing

(defun claude-manager-remote-operations-test--check-failed-create (path expected)
  "Create at PATH, which must end `error' with the text EXPECTED and leave nothing."
  (let* ((buffers (claude-manager-remote-core-test--visible-buffers))
         (h (claude-manager-test-start (claude-manager-create path)))
         (s (plist-get h :value))
         (id (claude-manager-session-id s)))
    (claude-manager-core-test-capturing-messages messages
      (pcase-let ((`(,status ,session ,err) (claude-manager-test-await-handle h)))
        (should (eq 'error status))
        (should (eq s session))
        (should (equal expected err))
        (should (member expected messages))))
    (claude-manager-core-test-flush 2)
    (should (null (claude-manager-session-get id)))
    (should (null (claude-manager-core-test-row id)))
    (should (null (claude-manager-sessions)))
    (should-not (file-exists-p claude-manager-registry-file))
    (should (null (claude-manager-remote-test-launch-calls)))
    (should (equal buffers (claude-manager-remote-core-test--visible-buffers)))))

(defmacro claude-manager-remote-operations-test--each-failing-create (&rest rows)
  "One block per row (NAME OPTIONS PATH-FORM EXPECTED-FORM), evaluated in the fake host."
  `(progn
     ,@(mapcar
        (lambda (row)
          (pcase-let ((`(,name ,options ,path ,expected) row))
            `(ert-info (,name)
               (claude-manager-remote-core-test-with ,@options
                 (claude-manager-remote-core-test-boot)
                 (claude-manager-remote-operations-test--check-failed-create
                  ,path ,expected)))))
        rows)))

(ert-deftest claude-manager-a-failed-create-ends-with-the-old-text-and-leaves-no-row-session-file-or-launch ()
  "T42: jq, nc, ssh 255, no login, missing directory: error, message, row and session gone, nothing saved."
  :tags '(:integration)
  (claude-manager-remote-operations-test--each-failing-create
   ("jq missing" (:hide '("jq"))
    (claude-manager-remote-operations-test--path)
    "Missing programs on testhost: jq")
   ("nc without -U" (:programs '("uname" "claude" "git" "nc"))
    (claude-manager-remote-operations-test--path)
    "The nc of testhost does not support Unix sockets (-U)")
   ("ssh exits 255" (:env '("SSH_STUB_EXIT=255"))
    (claude-manager-remote-operations-test--path)
    "Could not run ssh on testhost: ")
   ("claude not logged in" (:env '("SSH_STUB_AUTH"))
    (claude-manager-remote-operations-test--path)
    "Claude Code is not logged in on testhost")
   ("missing directory" nil
    (claude-manager-remote-core-test-tramp
     (claude-manager-remote-test-file "no-such-dir"))
    (format "Directory %s does not exist on testhost"
            (claude-manager-remote-test-file "no-such-dir")))))

(ert-deftest claude-manager-a-failed-create-leaves-no-error-behind-for-its-id ()
  "T66c: the error table has no entry for the session that was removed."
  :tags '(:integration)
  (claude-manager-remote-core-test-with :hide '("jq")
    (claude-manager-remote-core-test-boot)
    (let* ((h (claude-manager-test-start
                (claude-manager-create (claude-manager-remote-operations-test--path))))
           (id (claude-manager-session-id (plist-get h :value))))
      (should (eq 'error (car (claude-manager-test-await-handle h))))
      (should (null (claude-manager-session-get id)))
      (should (null (claude-manager-operation-error id))))))

;;; T43 cancelling a creation

(ert-deftest claude-manager-k-on-a-starting-row-cancels-the-create-and-leaves-nothing ()
  "T43: cancelled, \"Operation cancelled\", row gone, nothing saved, stub and group gone, no helper process."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-test-set-delay 5)
    (let* ((h (claude-manager-test-start
                (claude-manager-create (claude-manager-remote-operations-test--path))))
           (id (claude-manager-session-id (plist-get h :value)))
           (pid (claude-manager-remote-operations-test--wait-stub)))
      (should (equal "STARTING" (claude-manager-remote-operations-test--label id)))
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-remote-core-test-ui nil t
          (claude-manager-remote-core-test-press "k" id)
          (should (null claude-manager-remote-core-test--confirm-prompts)))
        (should (member claude-manager-remote-operations-test--cancelled messages)))
      (should (equal (list 'cancelled (plist-get h :value)
                           claude-manager-remote-operations-test--cancelled)
                     (car (plist-get h :calls))))
      (should (= 1 (length (plist-get h :calls))))
      (claude-manager-core-test-flush 2)
      (should (null (claude-manager-session-get id)))
      (should (null (claude-manager-core-test-row id)))
      (should-not (file-exists-p claude-manager-registry-file))
      (should (claude-manager-remote-core-test-wait-gone pid 2))
      (should (null (claude-manager-test-live-helper-processes)))
      (claude-manager-test-settle 0.2)
      (should (null (claude-manager-remote-test-launch-calls))))))

;;; T44-T45 a slow host does not block the command

(ert-deftest claude-manager-create-on-a-slow-host-returns-at-once-and-ends-through-the-callback ()
  "T44: the host takes 1 s; the call returns in < 50 ms; ok later."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let ((path (claude-manager-remote-operations-test--path)))
      ;; Warm up what the first call loads (TRAMP name parsing, the first row).
      (claude-manager-remote--parse path)
      (claude-manager-remote-test-set-delay 1)
      (let* ((t0 (float-time))
             (h (claude-manager-test-start (claude-manager-create path)))
             (elapsed (- (float-time) t0)))
        (should (< elapsed 0.05))
        (should (null (plist-get h :calls)))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))))))

(ert-deftest claude-manager-resume-on-a-slow-host-returns-at-once-and-ends-through-the-callback ()
  "T45: the host takes 1 s; the call returns in < 50 ms; the operation ends later through the callback."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote--parse
       (claude-manager-session-dir (claude-manager-session-get id)))
      (claude-manager-remote-test-set-delay 1)
      (let* ((t0 (float-time))
             (h (claude-manager-test-start (claude-manager-resume id)))
             (elapsed (- (float-time) t0)))
        (should (< elapsed 0.05))
        (should (null (plist-get h :calls)))
        (should (eq 'ok (car (claude-manager-test-await-handle h))))))))

;;; T46-T54 the keychain

(ert-deftest claude-manager-a-locked-keychain-pauses-the-resume-and-r-asks-the-password-hidden ()
  "T46: CONFIRM, no password asked while paused; R asks once, hidden; verification; launch; password cached."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id)
          (should (equal "CONFIRM" (claude-manager-remote-operations-test--label id)))
          (should (null (plist-get h :calls)))
          (claude-manager-test-settle 0.2)
          (should (null claude-manager-remote-core-test--password-prompts))
          (should (= 1 (length (claude-manager-remote-test-calls))))
          (claude-manager-remote-core-test-press "R" id)
          (should (equal (list claude-manager-remote-operations-test--password-prompt)
                         claude-manager-remote-core-test--password-prompts))
          (should (eq 'ok (car (claude-manager-test-await-handle h))))
          (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
          (claude-manager-remote-core-test-should-one-launch)
          (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
          (should (password-in-cache-p
                   claude-manager-remote-core-test--password-key))
          (should (equal "IDLE" (claude-manager-remote-operations-test--label id))))))))

(ert-deftest claude-manager-a-locked-keychain-pauses-the-create-in-its-provisional-row ()
  "T47: STARTING becomes CONFIRM, nothing saved; after R the session launches and is saved."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (claude-manager-core-test-capturing-messages messages
        (let* ((h (claude-manager-test-start
                    (claude-manager-create
                     (claude-manager-remote-operations-test--path))))
               (s (plist-get h :value))
               (id (claude-manager-session-id s)))
          (claude-manager-remote-core-test-wait-confirm id)
          (should (equal "CONFIRM" (claude-manager-remote-operations-test--label id)))
          (should (null (claude-manager-core-test-saved-entry id)))
          (should (cl-some
                   (lambda (m)
                     (string-match-p
                      (claude-manager-remote-operations-test--pause-regexp
                       (claude-manager-naming-effective-name s)
                       claude-manager-remote-operations-test--password-prompt)
                      m))
                   messages))
          (should (null claude-manager-remote-core-test--password-prompts))
          (claude-manager-remote-core-test-press "R" id)
          (should (equal (list claude-manager-remote-operations-test--password-prompt)
                         claude-manager-remote-core-test--password-prompts))
          (let ((result (claude-manager-test-await-handle h)))
            (should (eq 'ok (nth 0 result)))
            (should (eq s (nth 1 result))))
          (should (claude-manager-core-test-saved-entry id))
          (claude-manager-remote-core-test-should-one-launch))))))

(defconst claude-manager-remote-operations-test--keychain-refusal
  "The keychain of testhost was not unlocked")

(ert-deftest claude-manager-k-on-a-keychain-pause-declines-the-resume-with-the-keychain-text ()
  "S3 pin (D11.8): k on the CONFIRM row of a locked keychain: declined with the keychain text in the callback and in a message; no password asked, no verify call, nothing cached, no launch; DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
        (claude-manager-core-test-capturing-messages messages
          (let ((h (claude-manager-test-start (claude-manager-resume id))))
            (claude-manager-remote-core-test-wait-confirm id)
            (let ((calls-before (length (claude-manager-remote-test-calls))))
              (claude-manager-remote-core-test-press "k" id)
              (let ((result (car (plist-get h :calls))))
                (should (eq 'declined (nth 0 result)))
                (should (equal claude-manager-remote-operations-test--keychain-refusal
                               (nth 2 result))))
              (should (member claude-manager-remote-operations-test--keychain-refusal
                              messages))
              (claude-manager-test-settle 0.3)
              (should (= calls-before (length (claude-manager-remote-test-calls)))))
            (should (= 1 (length (plist-get h :calls))))
            (should (null claude-manager-remote-core-test--password-prompts))
            (should (null claude-manager-remote-core-test--confirm-prompts))
            (should-not (password-in-cache-p
                         claude-manager-remote-core-test--password-key))
            (should (null (claude-manager-remote-test-launch-calls)))
            (should (null (claude-manager-operation-step id)))
            (should (equal "DEAD" (claude-manager-remote-operations-test--label id)))))))))

(ert-deftest claude-manager-k-on-a-keychain-pause-declines-the-create-and-leaves-no-row-or-file-entry ()
  "S3 pin (D11.8): the same for a create: declined with the keychain text, the provisional row and its registry entry gone."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (claude-manager-core-test-capturing-messages messages
        (let* ((h (claude-manager-test-start
                    (claude-manager-create
                     (claude-manager-remote-operations-test--path))))
               (id (claude-manager-session-id (plist-get h :value))))
          (claude-manager-remote-core-test-wait-confirm id)
          (let ((calls-before (length (claude-manager-remote-test-calls))))
            (claude-manager-remote-core-test-press "k" id)
            (let ((result (car (plist-get h :calls))))
              (should (eq 'declined (nth 0 result)))
              (should (equal claude-manager-remote-operations-test--keychain-refusal
                             (nth 2 result))))
            (should (member claude-manager-remote-operations-test--keychain-refusal
                            messages))
            (claude-manager-test-settle 0.3)
            (should (= calls-before (length (claude-manager-remote-test-calls)))))
          (should (= 1 (length (plist-get h :calls))))
          (should (null claude-manager-remote-core-test--password-prompts))
          (should-not (password-in-cache-p
                       claude-manager-remote-core-test--password-key))
          (should (null (claude-manager-remote-test-launch-calls)))
          (should (null (claude-manager-session-get id)))
          (should (null (claude-manager-core-test-saved-entry id)))
          (claude-manager-remote-operations-test--label id)
          (should (null (claude-manager-core-test-row id))))))))

(defun claude-manager-remote-operations-test--await-collecting (handle)
  "Drive HANDLE, pressing R on a CONFIRM row; return (RESULT COMMANDS).
COMMANDS are the argv, flattened, of every process alive at any step."
  (let ((commands nil))
    (let ((result
           (claude-manager-test-await-handle
            handle :on-step
            (lambda (h)
              (dolist (p (process-list))
                (when (process-live-p p) (push (process-command p) commands)))
              (let ((s (plist-get h :value)))
                (when (and (claude-manager-session-p s)
                           (eq 'confirm (claude-manager-operation-step
                                         (claude-manager-session-id s))))
                  (claude-manager-core-test-command-on-row
                   (claude-manager-session-id s)
                   #'claude-manager-resume-session)))))))
      (list result (apply #'append commands)))))

(ert-deftest claude-manager-the-keychain-password-appears-in-no-argv-message-error-or-tooltip ()
  "T48: it goes over stdin only; the keychain log shows the match; it is in no argv, process command, message or tooltip."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let* ((id (claude-manager-remote-operations-test--seed))
           (pw claude-manager-remote-core-test--password)
           (needles (list pw (json-encode-string pw)
                          (substring (json-encode-string pw) 1 -1))))
      (claude-manager-remote-core-test-ui pw nil
        (claude-manager-core-test-capturing-messages messages
          (let ((h (claude-manager-test-start (claude-manager-resume id))))
            (claude-manager-remote-core-test-wait-confirm id)
            ;; The verification stays in flight long enough to be seen.
            (claude-manager-remote-test-set-delay 0.6)
            (pcase-let ((`((,status ,_session ,err) ,commands)
                         (claude-manager-remote-operations-test--await-collecting h)))
              (should (eq 'ok status))
              (should (null err))
              (should (cl-some (lambda (c) (string-match-p "unlock-keychain" c))
                               commands))
              (dolist (needle needles)
                (dolist (c commands)
                  (should-not (string-search needle c)))
                (dolist (call (claude-manager-remote-test-calls))
                  (dolist (arg (plist-get call :argv))
                    (should-not (string-search needle arg))))
                (dolist (m messages)
                  (should-not (string-search needle m)))
                (when-let* ((b (get-buffer "*Messages*")))
                  (with-current-buffer b
                    (should-not (string-search needle (buffer-string)))))
                (should-not (string-search
                             needle
                             (or (claude-manager-remote-core-test-help id) ""))))))))
      (should (cl-some
               (lambda (line)
                 (and (string-match-p " match " line)
                      (string-match-p (format "stdin-bytes=%d " (string-bytes pw))
                                      line)))
               (claude-manager-remote-core-test-keychain-log))))))

(ert-deftest claude-manager-r-with-the-password-returns-while-the-verification-runs ()
  "T49: the verification takes 1 s; R returns in < 50 ms; the operation ends later."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed))
          (elapsed nil))
      (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id)
          (claude-manager-remote-test-set-delay 1)
          (claude-manager-core-test-command-on-row
           id (lambda ()
                (let ((t0 (float-time)))
                  (claude-manager-resume-session)
                  (setq elapsed (- (float-time) t0)))))
          (should (< elapsed 0.05))
          (should (null (plist-get h :calls)))
          (should (eq 'ok (car (claude-manager-test-await-handle h)))))))))

(ert-deftest claude-manager-a-wrong-keychain-password-fails-the-resume-and-caches-nothing ()
  "T50: the unlock error after one pause and one question; nothing cached; the session stays DEAD; the password is in no tooltip."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-core-test-ui "bad-pw-1" nil
        (claude-manager-core-test-capturing-messages messages
          (pcase-let ((`(,status ,_session ,err ,pauses)
                       (claude-manager-core-test-await-answering
                         (claude-manager-resume id))))
            (should (eq 'error status))
            (should (equal claude-manager-remote-operations-test--unlock-failed err))
            (should (member err messages))
            (should (= 1 pauses))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts))))
      (should-not (password-in-cache-p claude-manager-remote-core-test--password-key))
      (should (cl-some (lambda (l) (and (string-match-p "no-match" l)
                                        (string-match-p "stdin-bytes=8 " l)))
                       (claude-manager-remote-core-test-keychain-log)))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (equal "DEAD" (claude-manager-remote-operations-test--label id)))
      (should-not (string-search "bad-pw-1"
                                 (or (claude-manager-remote-core-test-help id) ""))))))

(ert-deftest claude-manager-a-wrong-keychain-password-fails-the-create-and-leaves-no-row-or-file ()
  "T50: the same error; the provisional row and session are gone; nothing saved."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui "bad-pw-1" nil
      (let* ((h (claude-manager-test-start
                  (claude-manager-create
                   (claude-manager-remote-operations-test--path))))
             (id (claude-manager-session-id (plist-get h :value))))
        (pcase-let ((`(,status ,_session ,err ,pauses)
                     (claude-manager-core-test--await-answering h)))
          (should (eq 'error status))
          (should (equal claude-manager-remote-operations-test--unlock-failed err))
          (should (= 1 pauses)))
        (claude-manager-core-test-flush 2)
        (should (null (claude-manager-session-get id)))
        (should (null (claude-manager-core-test-row id)))
        (should-not (file-exists-p claude-manager-registry-file))
        (should (null (claude-manager-remote-test-launch-calls)))
        (should-not (password-in-cache-p
                     claude-manager-remote-core-test--password-key))))))

(ert-deftest claude-manager-a-keychain-password-with-control-characters-fails-without-a-verification-call ()
  "A terminal would take them as editing or interrupt keys: the unlock error, only the preflight reaches the host, nothing cached."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (dolist (char '(0 ?\t ?\n ?\r ?\e 3 4 127))
        (ert-info ((format "character %d" char))
          (let ((calls (length (claude-manager-remote-test-calls))))
            (claude-manager-remote-core-test-ui (string ?a ?b char ?c) nil
              (pcase-let ((`(,status ,_session ,err ,pauses)
                           (claude-manager-core-test-await-answering
                             (claude-manager-resume id))))
                (should (eq 'error status))
                (should (equal claude-manager-remote-operations-test--unlock-failed
                               err))
                (should (= 1 pauses))))
            (claude-manager-test-settle 0.2)
            (should (= (1+ calls) (length (claude-manager-remote-test-calls))))
            (should-not (password-in-cache-p
                         claude-manager-remote-core-test--password-key))
            (should (equal "DEAD"
                           (claude-manager-remote-operations-test--label id))))))
      (should (null (claude-manager-remote-test-launch-calls))))))

(ert-deftest claude-manager-a-keychain-password-with-non-ascii-characters-is-accepted ()
  "Non-ASCII text is not a control character: the session launches authenticated."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain
      '("SSH_STUB_KEYCHAIN_PASSWORD=contrase\u00f1a \"\u65e5\u672c\" $1")
    (claude-manager-remote-core-test-ui
        "contrase\u00f1a \"\u65e5\u672c\" $1" nil
      (claude-manager-remote-core-test-create "proj")
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "ok" (claude-manager-remote-core-test-ctl-read "auth"))))))

(ert-deftest claude-manager-an-empty-keychain-password-fails-without-a-verification-call ()
  "T51: the unlock error after the pause; only the preflight reached the host; no password bytes in the keychain log."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-core-test-ui "" nil
        (pcase-let ((`(,status ,_session ,err ,pauses)
                     (claude-manager-core-test-await-answering
                       (claude-manager-resume id))))
          (should (eq 'error status))
          (should (equal claude-manager-remote-operations-test--unlock-failed err))
          (should (= 1 pauses))))
      (claude-manager-test-settle 0.2)
      (should (= 1 (length (claude-manager-remote-test-calls))))
      ;; The preflight of the host unlocks with an empty stdin; nothing else did.
      (should-not (cl-some (lambda (l) (string-match-p "stdin-bytes=[1-9]" l))
                           (claude-manager-remote-core-test-keychain-log)))
      (should-not (password-in-cache-p claude-manager-remote-core-test--password-key))
      (should (equal "DEAD" (claude-manager-remote-operations-test--label id))))))

(ert-deftest claude-manager-a-remembered-keychain-password-skips-the-pause-in-create-and-resume ()
  "T52: no pause and no question for a create and a resume; both launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (password-cache-add claude-manager-remote-core-test--password-key
                          (copy-sequence claude-manager-remote-core-test--password))
      (claude-manager-remote-core-test-ui "must-not-be-asked" nil
        (let ((created (claude-manager-core-test-await-answering
                         (claude-manager-create
                          (claude-manager-remote-operations-test--path "new")))))
          (should (eq 'ok (nth 0 created)))
          (should (= 0 (nth 3 created))))
        (let ((resumed (claude-manager-core-test-await-answering
                         (claude-manager-resume id))))
          (should (eq 'ok (nth 0 resumed)))
          (should (= 0 (nth 3 resumed))))
        (should (null claude-manager-remote-core-test--password-prompts)))
      (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2)))))))

(ert-deftest claude-manager-a-remembered-keychain-password-that-no-longer-works-ends-late-and-is-forgotten ()
  "T53: no pause, no question; the unlock error; the cache entry is removed."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (password-cache-add claude-manager-remote-core-test--password-key
                          (copy-sequence "stale-password"))
      (claude-manager-remote-core-test-ui "must-not-be-asked" nil
        (pcase-let ((`(,status ,_session ,err ,pauses)
                     (claude-manager-core-test-await-answering
                       (claude-manager-resume id))))
          (should (eq 'error status))
          (should (equal claude-manager-remote-operations-test--unlock-failed err))
          (should (= 0 pauses)))
        (should (null claude-manager-remote-core-test--password-prompts)))
      (should-not (password-in-cache-p claude-manager-remote-core-test--password-key))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (equal "DEAD" (claude-manager-remote-operations-test--label id))))))

(ert-deftest claude-manager-k-during-the-password-verification-cancels-it-and-caches-nothing ()
  "T54: cancelled; nothing cached; the verification stub is gone; no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id)
          (claude-manager-remote-test-set-delay 5)
          (claude-manager-remote-core-test-press "R" id)
          (should (claude-manager-remote-core-test-wait-call-count 2))
          (let ((pid (claude-manager-remote-core-test-last-call-pid)))
            (claude-manager-remote-core-test-press "k" id)
            (should (equal '(cancelled)
                           (claude-manager-remote-operations-test--status h)))
            (should (claude-manager-remote-core-test-wait-gone pid 2))
            (should (null (claude-manager-test-live-helper-processes)))
            (claude-manager-test-settle 0.3)
            (should-not (password-in-cache-p
                         claude-manager-remote-core-test--password-key))
            (should (null (claude-manager-remote-test-launch-calls)))
            (should (equal "DEAD"
                           (claude-manager-remote-operations-test--label id)))))))))

;;; T55-T56 stopping a background session and ending an orphan

(ert-deftest claude-manager-the-row-says-stopping-while-the-background-session-is-stopped ()
  "T55: R and yes: STOPPING while the stop ssh runs; one stop call, then the launch; the preflight is not repeated."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-operations-test--bg-seed))
           (h (claude-manager-test-start (claude-manager-resume id))))
      (claude-manager-remote-core-test-wait-confirm id)
      (claude-manager-remote-test-set-delay 1)
      (claude-manager-remote-operations-test--bounded 6
        (claude-manager-remote-core-test-ui nil t
          (claude-manager-remote-core-test-press "R" id)))
      (should (null (plist-get h :calls)))
      (should (eq 'stopping (claude-manager-remote-core-test-step id)))
      (should (equal "STOPPING" (claude-manager-remote-operations-test--label id)))
      (should (eq 'ok (car (claude-manager-test-await-handle h))))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-remote-operations-test--stop-calls)))
      (should (= 1 (length (claude-manager-remote-core-test-preflights))))
      ;; The calls without a terminal: the preflight and the stop.
      (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
      (claude-manager-remote-core-test-should-one-launch))))

(ert-deftest claude-manager-a-background-session-and-an-orphan-pause-twice-and-a-no-to-the-orphan-declines ()
  "T56: background first; yes then no: declined with the orphan refusal, the background stopped, the orphan alive, no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-operations-test--bg-seed))
           (pgid (claude-manager-remote-test-spawn-orphan
                  claude-manager-test-bg-claude-id)))
      (claude-manager-remote-core-test-ui
          nil (and (string-match-p "background" prompt) t)
        (pcase-let ((`(,status ,_session ,err ,pauses)
                     (claude-manager-core-test-await-answering
                       (claude-manager-resume id))))
          (should (eq 'declined status))
          (should (equal claude-manager-remote-operations-test--orphan-refusal err))
          (should (= 2 pauses)))
        (should (equal (list claude-manager-remote-operations-test--bg-question
                             claude-manager-remote-operations-test--orphan-question)
                       (reverse claude-manager-remote-core-test--confirm-prompts))))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-remote-operations-test--stop-calls)))
      (should-not (claude-manager-remote-test-agents-listed-p
                   claude-manager-test-bg-short-id))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (equal "DEAD" (claude-manager-remote-operations-test--label id))))))

;;; T57-T58 the ssh calls of a stop and of an end of orphan are capped on the fake clock

(ert-deftest claude-manager-the-remote-stop-is-cut-at-the-call-cap-on-the-fake-clock ()
  "T57: the stop hangs; nothing at 14.9 s; at 15 s the stop error; the stub is gone."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    ;; The script outlasts the 15 s cap of the call.
    (let ((claude-manager-core--stop-script-cap 60)
          (claude-manager-core--stop-script-stop-timeout 60)
          (claude-manager-core--stop-script-wait 60)
          (id (claude-manager-remote-operations-test--bg-seed)))
      (claude-manager-remote-test-agents-flag "stop-hang")
      (claude-manager-core-test-capturing-messages messages
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id)
          (claude-manager-remote-operations-test--bounded 8
            (claude-manager-remote-core-test-ui nil t
              (claude-manager-remote-core-test-press "R" id)))
          (should (claude-manager-remote-core-test-wait-call-count 2))
          (let ((pid (claude-manager-remote-core-test-last-call-pid)))
            (claude-manager-test-advance-clock 14.9)
            (should (null (plist-get h :calls)))
            (should (claude-manager-remote-test-process-alive-p pid))
            (claude-manager-test-advance-clock 0.2)
            (should (equal (list 'error claude-manager-remote-operations-test--bg-failure)
                           (list (nth 0 (car (plist-get h :calls)))
                                 (nth 2 (car (plist-get h :calls))))))
            (should (member claude-manager-remote-operations-test--bg-failure messages))
            (should (claude-manager-remote-core-test-wait-gone pid 2))
            (should (null (claude-manager-remote-test-launch-calls)))))))))

(ert-deftest claude-manager-the-end-of-an-orphan-is-cut-at-the-call-cap-on-the-fake-clock ()
  "T58: the orphan ignores TERM and the script waits 60 s; nothing at 14.9 s; at 15 s the end-orphan error."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((claude-manager-core--end-orphan-wait 60))
      (pcase-let ((`(,id . ,_pgid)
                   (claude-manager-remote-operations-test--orphan-seed
                    :ignore-term t)))
        (claude-manager-core-test-capturing-messages messages
          (let ((h (claude-manager-test-start (claude-manager-resume id))))
            (claude-manager-remote-core-test-wait-confirm id)
            (claude-manager-remote-operations-test--bounded 8
              (claude-manager-remote-core-test-ui nil t
                (claude-manager-remote-core-test-press "R" id)))
            (should (claude-manager-remote-core-test-wait-call-count 2))
            (let ((pid (claude-manager-remote-core-test-last-call-pid)))
              (should (eq 'stopping (claude-manager-remote-core-test-step id)))
              (claude-manager-test-advance-clock 14.9)
              (should (null (plist-get h :calls)))
              (should (claude-manager-remote-test-process-alive-p pid))
              (claude-manager-test-advance-clock 0.2)
              (should (equal (list 'error
                                   claude-manager-remote-operations-test--orphan-failure)
                             (list (nth 0 (car (plist-get h :calls)))
                                   (nth 2 (car (plist-get h :calls))))))
              (should (member claude-manager-remote-operations-test--orphan-failure
                              messages))
              (should (claude-manager-remote-core-test-wait-gone pid 2))
              (should (null (claude-manager-remote-test-launch-calls))))))))))

;;; T59-T60 what the scripts of the host decide

(ert-deftest claude-manager-a-stop-that-does-not-take-ends-with-the-old-error-and-no-launch ()
  "T59 (stop wait 1 s): the failure text in [0.8, 3) s; no launch; DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((claude-manager-core--stop-script-wait 1)
          (id (claude-manager-remote-operations-test--bg-seed)))
      (claude-manager-remote-test-agents-flag "stop-ignored")
      (claude-manager-remote-operations-test--bounded 15
        (let ((start (float-time)))
          (claude-manager-remote-core-test-ui nil t
            (pcase-let ((`(,status ,_session ,err ,pauses)
                         (claude-manager-core-test-await-answering
                           (claude-manager-resume id))))
              (should (eq 'error status))
              (should (equal claude-manager-remote-operations-test--bg-failure err))
              (should (= 1 pauses))))
          (let ((elapsed (- (float-time) start)))
            (should (>= elapsed 0.8))
            (should (< elapsed 3.0)))))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (equal "DEAD" (claude-manager-remote-operations-test--label id))))))

(ert-deftest claude-manager-an-orphan-that-ignores-term-ends-with-the-old-error-and-no-launch ()
  "T60 (end-orphan wait 1 s): the failure text in [0.8, 3) s; the group stays; no launch; DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((claude-manager-core--end-orphan-wait 1))
      (pcase-let ((`(,id . ,pgid)
                   (claude-manager-remote-operations-test--orphan-seed
                    :ignore-term t)))
        (claude-manager-remote-operations-test--bounded 15
          (let ((start (float-time)))
            (claude-manager-remote-core-test-ui nil t
              (pcase-let ((`(,status ,_session ,err ,pauses)
                           (claude-manager-core-test-await-answering
                             (claude-manager-resume id))))
                (should (eq 'error status))
                (should (equal claude-manager-remote-operations-test--orphan-failure
                               err))
                (should (= 1 pauses))))
            (let ((elapsed (- (float-time) start)))
              (should (>= elapsed 0.8))
              (should (< elapsed 3.0)))))
        (should (null (claude-manager-remote-test-launch-calls)))
        (should (claude-manager-remote-test-group-alive-p pgid))
        (should (equal "DEAD" (claude-manager-remote-operations-test--label id)))))))

;;; T61 k during the stop and during the end of the orphan

(ert-deftest claude-manager-k-during-the-remote-stop-cancels-it-and-leaves-no-process ()
  "T61: the stop hangs; k: cancelled; the ssh stub is gone; no launch; 20 s later nothing more is said."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    ;; Short script, so that a synchronous stop ends by itself.
    (let ((claude-manager-core--stop-script-cap 4)
          (id (claude-manager-remote-operations-test--bg-seed)))
      (claude-manager-remote-test-agents-flag "stop-hang")
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-remote-core-test-wait-confirm id)
        (claude-manager-remote-operations-test--bounded 10
          (claude-manager-remote-core-test-ui nil t
            (claude-manager-remote-core-test-press "R" id))
          (should (claude-manager-remote-core-test-wait-call-count 2))
          (let ((pid (claude-manager-remote-core-test-last-call-pid)))
            (claude-manager-remote-core-test-press "k" id)
            (should (equal '(cancelled)
                           (claude-manager-remote-operations-test--status h)))
            (should (claude-manager-remote-core-test-wait-gone pid 2))
            (should (null (claude-manager-test-live-helper-processes)))
            (should (null (claude-manager-remote-test-launch-calls)))
            (claude-manager-core-test-capturing-messages messages
              (claude-manager-test-advance-clock 20)
              (claude-manager-test-settle 0.2)
              (should (null messages)))
            (should (= 1 (length (plist-get h :calls))))))))))

(ert-deftest claude-manager-k-during-the-end-of-the-orphan-cancels-it-and-leaves-no-process ()
  "T61: the orphan ignores TERM; k while the end-orphan ssh runs: cancelled; the stub is gone; no launch; 20 s later nothing more."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((claude-manager-core--end-orphan-wait 60))
      (pcase-let ((`(,id . ,_pgid)
                   (claude-manager-remote-operations-test--orphan-seed
                    :ignore-term t)))
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id)
          (claude-manager-remote-operations-test--bounded 10
            (claude-manager-remote-core-test-ui nil t
              (claude-manager-remote-core-test-press "R" id))
            (should (claude-manager-remote-core-test-wait-call-count 2))
            (let ((pid (claude-manager-remote-core-test-last-call-pid)))
              (claude-manager-remote-core-test-press "k" id)
              (should (equal '(cancelled)
                             (claude-manager-remote-operations-test--status h)))
              (should (claude-manager-remote-core-test-wait-gone pid 2))
              (should (null (claude-manager-test-live-helper-processes)))
              (should (null (claude-manager-remote-test-launch-calls)))
              (claude-manager-core-test-capturing-messages messages
                (claude-manager-test-advance-clock 20)
                (claude-manager-test-settle 0.2)
                (should (null messages)))
              (should (= 1 (length (plist-get h :calls)))))))))))

;;; T62-T65 waiting for a killed session to end, on timers and the injected clock

(ert-deftest claude-manager-resume-rechecks-every-second-within-the-kill-grace-until-the-orphan-ends ()
  "T62: one preflight; still one at +0.9 s; two at +1 s; once the orphan is gone the launch comes at the next re-check without a pause."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    ;; Short watchers: the group of the killed session is gone within ~2 s, so
    ;; the spawned orphan is the only thing the wait is for.
    (let* ((claude-manager-core--watcher-poll 1)
           (claude-manager-core--watcher-grace 1)
           (s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((pgid (claude-manager-remote-core-test-pgid)))
        (claude-manager-kill id)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (should (claude-manager-remote-core-test-wait-group-gone pgid)))
      (let* ((orphan (claude-manager-remote-test-spawn-orphan
                      (claude-manager-session-claude-session-id s)))
             (base (length (claude-manager-remote-core-test-preflights)))
             (h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-remote-operations-test--wait-recheck)
        (should (= (+ base 1) (length (claude-manager-remote-core-test-preflights))))
        (claude-manager-test-advance-clock 0.9)
        (should (= (+ base 1) (length (claude-manager-remote-core-test-preflights))))
        (claude-manager-test-advance-clock 0.2)
        (should (claude-manager-test-wait-until
                 (lambda () (>= (length (claude-manager-remote-core-test-preflights))
                                (+ base 2)))
                 5))
        (claude-manager-remote-operations-test--wait-recheck)
        (should (= (+ base 2) (length (claude-manager-remote-core-test-preflights))))
        (should (null (plist-get h :calls)))
        (claude-manager-remote-core-test-kill-remote-group orphan)
        (pcase-let ((`(,status ,_session ,_err ,pauses)
                     (claude-manager-core-test--await-answering h)))
          (should (eq 'ok status))
          (should (= 0 pauses)))
        (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))))))

(ert-deftest claude-manager-the-rechecks-stop-at-the-grace-and-an-orphan-that-stays-pauses-the-resume ()
  "T63: the re-checks stop with the grace (none after 12 s); then CONFIRM."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (pcase-let ((`(,s . ,_pgid)
                 (claude-manager-remote-operations-test--kill-and-spawn-orphan)))
      (let* ((id (claude-manager-session-id s))
             (t0 (claude-manager-now))
             (base (length (claude-manager-remote-core-test-preflights)))
             (h (claude-manager-test-start (claude-manager-resume id)))
             (rounds 0))
        (while (and (< rounds 20)
                    (not (eq 'confirm (claude-manager-remote-core-test-step id))))
          (cl-incf rounds)
          (claude-manager-test-wait-until
           (lambda () (or (eq 'confirm (claude-manager-remote-core-test-step id))
                          (claude-manager-remote-operations-test--recheck-pending-p)))
           5)
          (unless (eq 'confirm (claude-manager-remote-core-test-step id))
            (claude-manager-test-advance-clock 1.0)))
        (should (eq 'confirm (claude-manager-remote-core-test-step id)))
        (should (<= 12 (- (claude-manager-now) t0) 14))
        (let ((count (- (length (claude-manager-remote-core-test-preflights)) base)))
          (should (<= 12 count 14))
          (claude-manager-test-advance-clock 60)
          (claude-manager-test-settle 0.3)
          (should (= count (- (length (claude-manager-remote-core-test-preflights))
                              base))))
        (should (eq 'confirm (claude-manager-remote-core-test-step id)))
        (should (equal "CONFIRM" (claude-manager-remote-operations-test--label id)))
        (should (null (plist-get h :calls)))
        ;; The only launch is that of the session before it was killed.
        (should (= 1 (length (claude-manager-remote-test-launch-calls))))))))

(ert-deftest claude-manager-an-orphan-that-stays-after-the-grace-declines-the-resume-when-the-option-is-nil ()
  "T63: option nil: no pause; declined with the orphan refusal; the re-checks stop with the grace."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (pcase-let ((`(,s . ,_pgid)
                 (claude-manager-remote-operations-test--kill-and-spawn-orphan)))
      (let* ((claude-manager-resume-stop-running nil)
             (id (claude-manager-session-id s))
             (base (length (claude-manager-remote-core-test-preflights))))
        (pcase-let ((`(,status ,_session ,err ,pauses)
                     (claude-manager-core-test-await-answering
                       (claude-manager-resume id)
                       :real-cap 30)))
          (should (eq 'declined status))
          (should (equal claude-manager-remote-operations-test--orphan-refusal err))
          (should (= 0 pauses)))
        (let ((count (- (length (claude-manager-remote-core-test-preflights)) base)))
          (should (<= 12 count 14))
          (claude-manager-test-advance-clock 60)
          (claude-manager-test-settle 0.3)
          (should (= count (- (length (claude-manager-remote-core-test-preflights))
                              base))))
        (should (equal "DEAD" (claude-manager-remote-operations-test--label id)))))))

(ert-deftest claude-manager-the-kill-grace-follows-the-injected-clock ()
  "T64: kill, 13 s later on the fake clock, resume: one preflight, then the pause; no re-check."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (pcase-let ((`(,s . ,_pgid)
                 (claude-manager-remote-operations-test--kill-and-spawn-orphan)))
      (let ((id (claude-manager-session-id s)))
        (claude-manager-test-advance-clock 13)
        (let* ((base (length (claude-manager-remote-core-test-preflights)))
               (h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id 5)
          (claude-manager-test-advance-clock 3)
          (claude-manager-test-settle 0.3)
          (should (= 1 (- (length (claude-manager-remote-core-test-preflights)) base)))
          (should (eq 'confirm (claude-manager-remote-core-test-step id)))
          (should (null (plist-get h :calls))))))))

(ert-deftest claude-manager-k-during-the-grace-wait-stops-the-rechecks ()
  "T65: cancelled; the clock moves on and no preflight is made."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (pcase-let ((`(,s . ,_pgid)
                 (claude-manager-remote-operations-test--kill-and-spawn-orphan)))
      (let* ((id (claude-manager-session-id s))
             (h (claude-manager-test-start (claude-manager-resume id))))
        (claude-manager-remote-operations-test--wait-recheck)
        (let ((count (length (claude-manager-remote-core-test-preflights))))
          (claude-manager-remote-core-test-press "k" id)
          (should (equal '(cancelled)
                         (claude-manager-remote-operations-test--status h)))
          (claude-manager-test-advance-clock 5)
          (claude-manager-test-settle 0.3)
          (should (= count (length (claude-manager-remote-core-test-preflights))))
          (should (= 1 (length (claude-manager-remote-test-launch-calls))))
          (should (equal "DEAD" (claude-manager-remote-operations-test--label id))))))))

;;; T66 a backend that cannot start

(defmacro claude-manager-remote-operations-test--with-failing-backend (&rest body)
  "Run BODY with every start of a terminal signaling an error."
  (declare (indent 0))
  `(progn
     (advice-add 'claude-manager-host-start :around
                 (lambda (&rest _) (error "boom"))
                 '((name . cm-test-failing-start)))
     (unwind-protect (progn ,@body)
       (advice-remove 'claude-manager-host-start 'cm-test-failing-start))))

(ert-deftest claude-manager-a-backend-that-cannot-start-ends-the-create-late-and-leaves-no-row ()
  "T66: \"Cannot start claude: boom\" through the callback and a message; no row, no session, no file."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-operations-test--with-failing-backend
      (claude-manager-remote-operations-test--check-failed-create
       (claude-manager-remote-operations-test--path)
       "Cannot start claude: boom"))))

(ert-deftest claude-manager-a-backend-that-cannot-start-ends-the-resume-late-and-leaves-it-dead ()
  "T66: the same text through the callback; the session stays DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-operations-test--with-failing-backend
        (should (equal "Cannot start claude: boom"
                       (claude-manager-core-test-late-error
                         (claude-manager-resume id)))))
      (should (eq 'dead (claude-manager-session-state
                         (claude-manager-session-get id))))
      (should (null (claude-manager-operation-step id)))
      (should (equal "DEAD" (claude-manager-remote-operations-test--label id))))))

;;; T66b a restart in the middle of operations

(ert-deftest claude-manager-a-restart-during-a-create-and-a-resume-calls-no-callback-and-says-nothing ()
  "T66b: no callback, no message, the provisional session not saved, no launch, no live helper process."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((resuming (claude-manager-remote-operations-test--seed)))
      (claude-manager-remote-test-set-delay 1)
      (let* ((hr (claude-manager-test-start (claude-manager-resume resuming)))
             (hc (claude-manager-test-start
                   (claude-manager-create
                    (claude-manager-remote-operations-test--path "nueva"))))
             (created (claude-manager-session-id (plist-get hc :value))))
        (should (claude-manager-remote-core-test-wait-call-count 2))
        (should (equal "STARTING" (claude-manager-remote-operations-test--label created)))
        (should (equal "RESUMING" (claude-manager-remote-operations-test--label resuming)))
        ;; A new Emacs: nothing in memory, the registry is read from disk.
        (clrhash claude-manager--registry)
        (setq claude-manager-core--started nil)
        (claude-manager-core-test-capturing-messages messages
          (claude-manager-startup)
          (claude-manager-test-advance-clock 30)
          (claude-manager-test-settle 0.5)
          (should (null messages)))
        (should (null (plist-get hr :calls)))
        (should (null (plist-get hc :calls)))
        (should (null (claude-manager-test-live-helper-processes)))
        (should (null (claude-manager-remote-test-launch-calls)))
        (should-not (string-search created
                                   (claude-manager-remote-operations-test--registry-text)))
        (should (null (claude-manager-session-get created)))
        (should (null (claude-manager-operation-step resuming)))
        (should (eq 'dead (claude-manager-session-state
                           (claude-manager-session-get resuming))))))))

;;; T87-T88 text that holds `%' is never used as a format string

(ert-deftest claude-manager-a-late-error-that-holds-percent-signs-is-reported-verbatim ()
  "T87: a missing remote dir called `100%s %d': `err' names it and the shown message equals `err'."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((dir (claude-manager-remote-test-file "100%s %d"))
           (id (claude-manager-uuid)))
      (claude-manager-remote-core-test-seed
       (list :id id :dir dir :name "api"))
      (should-not (file-exists-p dir))
      (let ((err (claude-manager-core-test-late-error
                   (claude-manager-resume id))))
        (should (string-search dir err))
        (should (string-match-p "does not exist" err)))
      (should (eq 'dead (claude-manager-session-state
                         (claude-manager-session-get id))))
      (should (null (claude-manager-remote-test-launch-calls))))))

(ert-deftest claude-manager-a-session-name-with-percent-signs-appears-verbatim-in-the-pause-message ()
  "T88: the pause message of a session renamed `100% listo %s' is exactly the D11.8 text."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running 'ask)
           (id (claude-manager-remote-operations-test--bg-seed))
           (name "100% listo %s"))
      (claude-manager-rename id name)
      (should (equal name (claude-manager-naming-effective-name
                           (claude-manager-session-get id))))
      (claude-manager-core-test-capturing-messages messages
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (should (claude-manager-test-wait-until
                   (lambda () (eq 'confirm (claude-manager-operation-step id)))
                   10))
          (should (cl-some
                   (lambda (m)
                     (string-match-p
                      (claude-manager-remote-operations-test--pause-regexp
                       name claude-manager-remote-operations-test--bg-question)
                      m))
                   messages))
          ;; Leave nothing running: k on CONFIRM declines the operation (D11.3).
          (claude-manager-kill id)
          (claude-manager-test-settle 0.1)
          (should (equal '(declined) (claude-manager-remote-operations-test--status h))))))))

(provide 'claude-manager-remote-operations-test)
;;; claude-manager-remote-operations-test.el ends here
