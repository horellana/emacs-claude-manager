;;; claude-manager-events-test.el --- Tests for the hook event receiver  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-model nil t)
(require 'claude-manager-host nil t)
(require 'claude-manager-events nil t)
(require 'claude-manager-hooks nil t)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-remote-test-helper)

(defvar claude-manager-worktrees-runner-function)
(defvar claude-manager-events-visible-function)
(defvar claude-manager-redraw-functions)
(defvar claude-manager-session-event-functions)
(defvar claude-manager--registry)

(defvar claude-manager-events-test--baseline nil
  "Timers that existed before the test body ran.")

(defmacro claude-manager-events-test--with-env (&rest body)
  "Run BODY with an empty registry, no hooks, clock at 100.0 and timer cleanup."
  (declare (indent 0))
  `(let ((claude-manager--registry (make-hash-table :test 'equal))
         (claude-manager-redraw-functions nil)
         (claude-manager-session-event-functions nil)
         (claude-manager-events-test--baseline (copy-sequence timer-list)))
     (claude-manager-test-with-clock 100.0
       (unwind-protect (progn ,@body)
         (dolist (tm (copy-sequence timer-list))
           (unless (memq tm claude-manager-events-test--baseline)
             (cancel-timer tm)))))))

(defun claude-manager-events-test--new-timers ()
  "Timers pending now that did not exist before the body: real ones and fake ones."
  (append (cl-remove-if (lambda (tm) (memq tm claude-manager-events-test--baseline))
                        timer-list)
          (claude-manager-test-fake-timers)))

(defconst claude-manager-events-test--old-id "0a0a0a0a-0000-4000-8000-0000000000a1"
  "Conversation id of the sessions the tests register.")
(defconst claude-manager-events-test--new-id "0b0b0b0b-0000-4000-8000-0000000000b2")
(defconst claude-manager-events-test--after-clear-id "0c0c0c0c-0000-4000-8000-0000000000c3")
(defconst claude-manager-events-test--eid "11111111-2222-4333-8444-555555555555"
  "A valid Emacs-side id for the pure decoding tests.")

(defun claude-manager-events-test--session (state &optional handle)
  "Register and return a session in STATE."
  (claude-manager-session-register
   (make-claude-manager-session
    :id (claude-manager-uuid)
    :claude-session-id claude-manager-events-test--old-id
    :state state :changed-at 1.0 :handle handle)))

(defun claude-manager-events-test--json (object)
  "OBJECT (alist, vector, string...) as JSON text."
  (claude-manager-test--text (json-serialize object)))

(defun claude-manager-events-test--event (name &rest more)
  "A valid event alist for hook NAME, with the alist entries MORE appended."
  (append `((hook_event_name . ,name)
            (session_id . ,claude-manager-events-test--old-id))
          more))

(defun claude-manager-events-test--envelope (event &rest more)
  "Wire line of the event alist EVENT, with the envelope entries MORE appended."
  (concat (claude-manager-events-test--json
           (append `((v . 1) (op . "event")
                     (emacs_id . ,claude-manager-events-test--eid)
                     (event . ,event))
                   more))
          "\n"))

(defun claude-manager-events-test--raw-envelope (event-json)
  "Wire line whose event is the JSON text EVENT-JSON, written by hand."
  (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":%s}\n"
          claude-manager-events-test--eid event-json))

(defun claude-manager-events-test--password-line (nonce)
  (concat (claude-manager-events-test--json
           `((v . 1) (op . "password") (nonce . ,nonce)))
          "\n"))

(defun claude-manager-events-test--decoded-event (line)
  "The event plist `claude-manager-events-decode' gives for LINE, or nil."
  (let ((msg (claude-manager-events-decode line)))
    (and (eq (plist-get msg :op) 'event) (plist-get msg :event))))

(defun claude-manager-events-test--send (session name &rest fields)
  "Send hook event NAME with FIELDS (a plist) for SESSION."
  (let ((alist `((hook_event_name . ,name)
                 (session_id . ,(or (plist-get fields :session-id)
                                    (claude-manager-session-claude-session-id session))))))
    (when (plist-get fields :notification-type)
      (push (cons 'notification_type (plist-get fields :notification-type)) alist))
    (when (plist-get fields :reason)
      (push (cons 'reason (plist-get fields :reason)) alist))
    (when (plist-get fields :tool-name)
      (push (cons 'tool_name (plist-get fields :tool-name)) alist))
    (when (plist-get fields :agent-id)
      (push (cons 'agent_id (plist-get fields :agent-id)) alist))
    (when (plist-get fields :pending-agents)
      (push (cons 'pending_agents (plist-get fields :pending-agents)) alist))
    (when (plist-get fields :pending-tasks)
      (push (cons 'pending_tasks (plist-get fields :pending-tasks)) alist))
    (claude-manager-test-deliver
     (claude-manager-test-event-line (claude-manager-session-id session) alist))))

(defun claude-manager-events-test--send-fixture (session fixture &optional event-name extra)
  "Send FIXTURE for SESSION, optionally rewriting EVENT-NAME and merging EXTRA."
  (let ((alist (json-parse-string
                (claude-manager-test-fixture
                 fixture (claude-manager-session-claude-session-id session))
                :object-type 'alist)))
    (when event-name
      (setf (alist-get 'hook_event_name alist) event-name))
    (dolist (kv extra) (setf (alist-get (car kv) alist) (cdr kv)))
    (claude-manager-test-deliver
     (claude-manager-test-event-line (claude-manager-session-id session) alist))))

;;; changed-at (T25)

(ert-deftest claude-manager-events-changed-at-is-set-when-state-changes ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-test-set-clock 123.5)
      (claude-manager-events-test--send s "UserPromptSubmit")
      (should (eq 'working (claude-manager-session-state s)))
      (should (= 123.5 (claude-manager-session-changed-at s))))))

(ert-deftest claude-manager-events-changed-at-stays-when-state-is-the-same ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-test-set-clock 200.0)
      (claude-manager-events-test--send s "PreToolUse")
      (should (eq 'working (claude-manager-session-state s)))
      (should (= 1.0 (claude-manager-session-changed-at s))))))

(ert-deftest claude-manager-events-repeated-permission-notification-keeps-changed-at ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-test-set-clock 150.0)
      (claude-manager-events-test--send s "PermissionRequest")
      (claude-manager-test-set-clock 160.0)
      (claude-manager-events-test--send s "Notification"
                                        :notification-type "permission_prompt")
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (= 150.0 (claude-manager-session-changed-at s))))))

;;; Fixtures (T26)

(ert-deftest claude-manager-events-each-hook-fixture-moves-the-session ()
  (claude-manager-events-test--with-env
    (dolist (case '(("user-prompt-submit" idle working)
                    ("pre-tool-use" idle working)
                    ("post-tool-use" needs-permission working)
                    ("permission-request" working needs-permission)
                    ("notification-permission-prompt" working needs-permission)
                    ("stop" working done)
                    ("interrupt-stop" working idle)
                    ("interrupt-permission-denied" needs-permission idle)
                    ("session-end" working working)
                    ("session-start" working working)))
      (let ((s (claude-manager-events-test--session (nth 1 case))))
        (should-not (claude-manager-events-test--send-fixture s (nth 0 case)))
        (should (equal (list (nth 0 case) (nth 2 case))
                       (list (nth 0 case) (claude-manager-session-state s))))))))

(ert-deftest claude-manager-events-synthesized-failure-and-idle-prompt-events ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-fixture s "stop" "StopFailure")
      (should (eq 'done (claude-manager-session-state s))))
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send-fixture s "post-tool-use" "PostToolUseFailure")
      (should (eq 'working (claude-manager-session-state s))))
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-fixture
       s "notification-permission-prompt" nil '((notification_type . "idle_prompt")))
      (should (eq 'done (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-non-ascii-payload-is-decoded-as-utf-8 ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send-fixture
       s "user-prompt-submit" nil '((transcript_path . "/tmp/ñandú/日本.jsonl")))
      (should (eq 'working (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-claude-session-id-follows-the-payload ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "UserPromptSubmit"
                                        :session-id claude-manager-events-test--new-id)
      (should (equal claude-manager-events-test--new-id
                     (claude-manager-session-claude-session-id s))))))

(ert-deftest claude-manager-events-session-end-for-clear-keeps-row-alive-and-next-event-updates-id ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SessionEnd" :reason "clear")
      (should (eq 'working (claude-manager-session-state s)))
      (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
      (claude-manager-events-test--send s "UserPromptSubmit"
                                        :session-id claude-manager-events-test--after-clear-id)
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal claude-manager-events-test--after-clear-id
                     (claude-manager-session-claude-session-id s))))))

(ert-deftest claude-manager-events-session-end-on-exit-leaves-the-session-untouched-and-it-keeps-working ()
  "T120: SessionEnd does not kill, stamp, notify or unregister; a later Stop still applies."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working))
          (calls 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (claude-manager-test-set-clock 250.0)
      (claude-manager-events-test--send s "SessionEnd" :reason "prompt_input_exit")
      (should (eq 'working (claude-manager-session-state s)))
      (should (= 1.0 (claude-manager-session-changed-at s)))
      (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
      (should (memq s (claude-manager-sessions)))
      (should (= 0 calls))
      (claude-manager-test-set-clock 260.0)
      (claude-manager-events-test--send s "Stop")
      (should (eq 'done (claude-manager-session-state s)))
      (should (= 260.0 (claude-manager-session-changed-at s)))
      (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
      (should (= 1 calls)))))

(ert-deftest claude-manager-events-dead-session-ignores-hook-events ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'dead)))
      (claude-manager-test-set-clock 300.0)
      (claude-manager-events-test--send s "UserPromptSubmit")
      (should (eq 'dead (claude-manager-session-state s)))
      (should (= 1.0 (claude-manager-session-changed-at s))))))

;;; Applying decoded messages (T19-T23)

(ert-deftest claude-manager-events-receive-never-signals-and-returns-nil-for-any-input ()
  (claude-manager-events-test--with-env
    (let* ((s (claude-manager-events-test--session 'idle))
           (calls 0)
           (good (claude-manager-events-test--decoded-event
                  (claude-manager-test-fixture-line
                   "user-prompt-submit" claude-manager-events-test--eid))))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (dolist (id (list nil 42 'sym "" (list "x") "nope"
                        (claude-manager-session-id s)))
        (dolist (event (list nil 42 "garbage" 'sym '(:name) '(1 2 3) good))
          (unless (and (equal id (claude-manager-session-id s)) (equal event good))
            (should-not (condition-case err
                            (claude-manager-events-receive id event)
                          (error (list 'signaled id event err)))))))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (= 0 calls))
      (should (equal claude-manager-events-test--old-id
                     (claude-manager-session-claude-session-id s))))))

(ert-deftest claude-manager-events-receive-applies-a-decoded-event-and-returns-nil ()
  (claude-manager-events-test--with-env
    (let* ((s (claude-manager-events-test--session 'idle))
           (event (claude-manager-events-test--decoded-event
                   (claude-manager-test-fixture-line
                    "user-prompt-submit" (claude-manager-session-id s)
                    claude-manager-events-test--new-id))))
      (should event)
      (should-not (claude-manager-events-receive (claude-manager-session-id s) event))
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal claude-manager-events-test--new-id
                     (claude-manager-session-claude-session-id s))))))

(ert-deftest claude-manager-events-an-event-for-an-unknown-emacs-id-changes-no-session ()
  (claude-manager-events-test--with-env
    (let ((a (claude-manager-events-test--session 'idle))
          (b (claude-manager-events-test--session 'done))
          (calls 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (should-not (claude-manager-test-deliver
                   (claude-manager-test-fixture-line
                    "user-prompt-submit" "99999999-8888-4777-8666-555555555555")))
      (should (eq 'idle (claude-manager-session-state a)))
      (should (eq 'done (claude-manager-session-state b)))
      (should (= 0 calls))
      (should (equal claude-manager-events-test--old-id
                     (claude-manager-session-claude-session-id a))))))

(ert-deftest claude-manager-events-an-invalid-session-id-leaves-the-resumable-conversation-unchanged ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)) (calls 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (dolist (bad '("x" "" "c1aude00-0000-4000-8000-000000000001"))
        (should-not (claude-manager-events-test--send
                     s "UserPromptSubmit" :session-id bad))
        (should (eq 'idle (claude-manager-session-state s)))
        (should (= 1.0 (claude-manager-session-changed-at s)))
        (should (equal claude-manager-events-test--old-id
                       (claude-manager-session-claude-session-id s))))
      (should (= 0 calls)))))

(ert-deftest claude-manager-events-an-unknown-hook-event-name-leaves-the-session-state-unchanged ()
  (claude-manager-events-test--with-env
    (dolist (case '(("Bogus" idle) ("stop" working) ("process-exit" working)
                    ("resume" dead) ("visit" done) ("" idle)))
      (ert-info ((car case))
        (let ((s (claude-manager-events-test--session (cadr case))) (calls 0))
          (add-hook 'claude-manager-session-event-functions
                    (lambda (&rest _) (cl-incf calls)))
          (should-not (claude-manager-events-test--send s (car case)))
          (should (eq (cadr case) (claude-manager-session-state s)))
          (should (= 1.0 (claude-manager-session-changed-at s)))
          (should (= 0 calls))
          (remove-hook 'claude-manager-session-event-functions
                       (car claude-manager-session-event-functions)))))))

(ert-deftest claude-manager-events-version-2-or-an-extra-envelope-field-changes-no-session ()
  (claude-manager-events-test--with-env
    (let* ((s (claude-manager-events-test--session 'idle))
           (id (claude-manager-session-id s))
           (event `((hook_event_name . "UserPromptSubmit")
                    (session_id . ,claude-manager-events-test--old-id)))
           (calls 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (dolist (line (list
                     (concat (claude-manager-events-test--json
                              `((v . 2) (op . "event") (emacs_id . ,id) (event . ,event)))
                             "\n")
                     (concat (claude-manager-events-test--json
                              `((v . 1) (op . "event") (emacs_id . ,id) (event . ,event)
                                (extra . "x")))
                             "\n")))
        (should-not (claude-manager-test-deliver line))
        (should (eq 'idle (claude-manager-session-state s))))
      ;; Control: the same message with version 1 and no extra field applies.
      (claude-manager-test-deliver
       (concat (claude-manager-events-test--json
                `((v . 1) (op . "event") (emacs_id . ,id) (event . ,event)))
               "\n"))
      (should (eq 'working (claude-manager-session-state s)))
      (should (= 1 calls)))))

;;; Decoding (T1-T18): pure, no session is touched

(ert-deftest claude-manager-events-decode-returns-the-event-plist-of-a-valid-message ()
  (let* ((msg (claude-manager-events-decode
               (claude-manager-events-test--envelope
                (claude-manager-events-test--event
                 "PreToolUse" '(tool_name . "Bash") '(agent_id . "a1")
                 '(notification_type . "idle_prompt") '(reason . "r")
                 '(transcript_path . "/tmp/t.jsonl")))))
         (ev (plist-get msg :event)))
    (should (eq 'event (plist-get msg :op)))
    (should (equal claude-manager-events-test--eid (plist-get msg :emacs-id)))
    (should (= 6 (length msg)))
    (should (= 20 (length ev)))
    (should-not (plist-get ev :pending-agents))
    (should-not (plist-get ev :pending-tasks))
    (should (equal "PreToolUse" (plist-get ev :name)))
    (should (equal claude-manager-events-test--old-id (plist-get ev :session-id)))
    (should (equal "idle_prompt" (plist-get ev :notification-type)))
    (should (equal "r" (plist-get ev :reason)))
    (should (equal "/tmp/t.jsonl" (plist-get ev :transcript-path)))
    (should (equal "Bash" (plist-get ev :tool-name)))
    (should (equal "a1" (plist-get ev :agent-id)))
    (should-not (plist-get ev :context-window-size))))

(ert-deftest claude-manager-events-decode-leaves-absent-optional-fields-nil ()
  (let ((ev (claude-manager-events-test--decoded-event
             (claude-manager-events-test--envelope
              (claude-manager-events-test--event "Stop")))))
    (should (equal "Stop" (plist-get ev :name)))
    (dolist (key '(:notification-type :reason :transcript-path :tool-name :agent-id
                   :context-window-size :pending-agents :pending-tasks))
      (should (plist-member ev key))
      (should-not (plist-get ev key)))))

(ert-deftest claude-manager-events-decode-accepts-the-line-with-or-without-its-newline ()
  (let ((line (claude-manager-events-test--envelope
               (claude-manager-events-test--event "Stop"))))
    (should (string-suffix-p "\n" line))
    (should (claude-manager-events-test--decoded-event line))
    (should (claude-manager-events-test--decoded-event (string-remove-suffix "\n" line)))))

(ert-deftest claude-manager-events-decode-accepts-every-registered-hook-event-name ()
  (should claude-manager-hooks--events)
  (dolist (name claude-manager-hooks--events)
    (ert-info (name)
      (should (equal name (plist-get
                           (claude-manager-events-test--decoded-event
                            (claude-manager-events-test--envelope
                             (claude-manager-events-test--event name)))
                           :name))))))

(ert-deftest claude-manager-events-decode-accepts-the-line-the-fixtures-produce ()
  (dolist (f '("user-prompt-submit" "pre-tool-use" "permission-request" "stop"
               "session-end" "subagent-start" "notification-permission-prompt"))
    (ert-info (f)
      (let ((msg (claude-manager-events-decode
                  (claude-manager-test-fixture-line f claude-manager-events-test--eid))))
        (should (eq 'event (plist-get msg :op)))
        (should (equal claude-manager-events-test--eid (plist-get msg :emacs-id)))
        (should (equal claude-manager-test-fixture-session-id
                       (plist-get (plist-get msg :event) :session-id)))))))

(ert-deftest claude-manager-events-decode-drops-an-unknown-version ()
  (let ((event (claude-manager-events-test--event "Stop")))
    (dolist (v (list "2" "0" "\"1\"" "1.0" "true" "null" "[1]" "-1" "1e0"))
      (ert-info (v)
        (should-not (claude-manager-events-decode
                     (format "{\"v\":%s,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":%s}\n"
                             v claude-manager-events-test--eid
                             (claude-manager-events-test--json event))))
        (should-not (claude-manager-events-decode
                     (format "{\"v\":%s,\"op\":\"password\",\"nonce\":\"0a1b2c3d\"}\n" v)))))
    (should-not (claude-manager-events-decode
                 (format "{\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":%s}\n"
                         claude-manager-events-test--eid
                         (claude-manager-events-test--json event))))
    (should-not (claude-manager-events-decode
                 "{\"op\":\"password\",\"nonce\":\"0a1b2c3d\"}\n"))))

(ert-deftest claude-manager-events-decode-drops-an-envelope-with-an-unknown-or-missing-field ()
  (let ((event (claude-manager-events-test--event "Stop"))
        (eid claude-manager-events-test--eid))
    (dolist (line
             (list
              ;; event: an extra field, or a missing one
              (claude-manager-events-test--envelope event '(extra . 1))
              (claude-manager-events-test--envelope event '(nonce . "0a1b2c3d"))
              (claude-manager-events-test--json
               `((v . 1) (op . "event") (event . ,event)))
              (claude-manager-events-test--json
               `((v . 1) (op . "event") (emacs_id . ,eid)))
              ;; password: an extra field, or a missing one
              (claude-manager-events-test--json
               '((v . 1) (op . "password") (nonce . "0a1b2c3d") (extra . 1)))
              (claude-manager-events-test--json
               `((v . 1) (op . "password") (nonce . "0a1b2c3d") (emacs_id . ,eid)))
              (claude-manager-events-test--json
               `((v . 1) (op . "password") (nonce . "0a1b2c3d") (event . ,event)))
              (claude-manager-events-test--json
               '((v . 1) (op . "password")))))
      (ert-info (line)
        (should-not (claude-manager-events-decode line))
        (should-not (claude-manager-events-decode (concat line "\n")))))
    ;; Controls: the exact key sets are accepted.
    (should (claude-manager-events-decode (claude-manager-events-test--envelope event)))
    (should (claude-manager-events-decode
             (claude-manager-events-test--password-line "0a1b2c3d")))))

(ert-deftest claude-manager-events-decode-drops-an-unknown-operation ()
  (let ((event (claude-manager-events-test--event "Stop")))
    (dolist (op '("eval" "" "Event" "events" 7 :null :false))
      (ert-info ((format "%S" op))
        (should-not (claude-manager-events-decode
                     (concat (claude-manager-events-test--json
                              `((v . 1) (op . ,op)
                                (emacs_id . ,claude-manager-events-test--eid)
                                (event . ,event)))
                             "\n")))))
    (should-not (claude-manager-events-decode
                 (concat (claude-manager-events-test--json
                          `((v . 1) (emacs_id . ,claude-manager-events-test--eid)
                            (event . ,event)))
                         "\n")))))

(ert-deftest claude-manager-events-decode-drops-non-json-and-non-object-lines-without-signaling ()
  (dolist (line (list "!!!not json!!!" "this is not json" "{\"v\":" "" "\n" " \n"
                      "(kill-emacs)" "(kill-emacs)\n" "-eval (kill-emacs) \n"
                      "-eval (kill-emacs) " "[]" "[]\n" "\"just a string\"" "42" "null"
                      "true" "{\"v\":1,}" "{'v':1}" "][" "{" "}"
                      (format "[%s]" (claude-manager-events-test--json
                                      (claude-manager-events-test--event "Stop")))))
    (ert-info ((format "%S" line))
      (should-not (condition-case err
                      (claude-manager-events-decode line)
                    (error (list 'signaled line err)))))))

(ert-deftest claude-manager-events-decode-drops-deeply-nested-json-without-signaling ()
  ;; Bare nested values are not objects: dropped.
  (dolist (line (list (make-string 12000 ?\[)
                      (concat (make-string 12000 ?\[) "\n")
                      (apply #'concat (make-list 3000 "{\"a\":"))))
    (should (< (string-bytes line) 16384))
    (should-not (condition-case err
                    (claude-manager-events-decode line)
                  (error (list 'signaled err)))))
  ;; The deepest nesting that fits the cap, inside an unknown field of the
  ;; event: no signal; the message is either dropped or accepted with the
  ;; nested field ignored.
  (let ((line (claude-manager-events-test--raw-envelope
               (concat "{\"hook_event_name\":\"Stop\",\"session_id\":\""
                       claude-manager-events-test--old-id
                       "\",\"x\":" (make-string 7900 ?\[)
                       (make-string 7900 ?\]) "}"))))
    (should (< (string-bytes line) 16384))
    (let ((msg (condition-case err
                   (claude-manager-events-decode line)
                 (error (ert-fail (list 'signaled err))))))
      (should (or (null msg)
                  (equal "Stop" (plist-get (plist-get msg :event) :name)))))))

(ert-deftest claude-manager-events-decode-drops-an-over-cap-deeply-nested-line-without-signaling ()
  "The size cap drops a 12000-level line (over 16 KiB) before it is parsed."
  (let ((line (concat (make-string 12000 ?\[) (make-string 12000 ?\]))))
    (should (> (string-bytes line) 16384))
    (should-not (condition-case err
                    (claude-manager-events-decode line)
                  (error (list 'signaled err))))))

(defun claude-manager-events-test--line-of-bytes (n &optional multibyte)
  "A valid event line of exactly N UTF-8 bytes, its trailing newline included.
The size is made up with an unknown field of the event, which is ignored.  With
MULTIBYTE the padding is made of 3-byte characters (plus ASCII for the rest)."
  (let* ((base (claude-manager-events-test--raw-envelope
                (format "{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"pad\":\"\"}"
                        claude-manager-events-test--old-id)))
         (room (- n (claude-manager-test-utf8-bytes base)))
         (pad (if multibyte
                  (concat (make-string (/ room 3) ?日) (make-string (% room 3) ?x))
                (make-string room ?x))))
    (should (>= room 0))
    (let ((line (replace-regexp-in-string "\"pad\":\"\"" (concat "\"pad\":\"" pad "\"")
                                          base t t)))
      (should (= n (claude-manager-test-utf8-bytes line)))
      line)))

(ert-deftest claude-manager-events-decode-drops-a-line-well-over-the-size-limit ()
  (should (claude-manager-events-test--decoded-event
           (claude-manager-events-test--line-of-bytes 2000)))
  (should-not (claude-manager-events-decode
               (claude-manager-events-test--line-of-bytes 32768)))
  (should-not (claude-manager-events-decode
               (string-remove-suffix
                "\n" (claude-manager-events-test--line-of-bytes 32768)))))

(ert-deftest claude-manager-events-decode-accepts-a-line-at-the-limit-and-drops-one-byte-more ()
  "The 16 KiB limit is 16384 UTF-8 bytes, the newline included."
  (dolist (multibyte '(nil t))
    (ert-info ((format "multibyte padding: %s" multibyte))
      (let ((at-limit (claude-manager-events-test--line-of-bytes 16384 multibyte))
            (over (claude-manager-events-test--line-of-bytes 16385 multibyte))
            (under (claude-manager-events-test--line-of-bytes 16383 multibyte)))
        ;; With the newline on the line.
        (should (claude-manager-events-test--decoded-event at-limit))
        (should (claude-manager-events-test--decoded-event under))
        (should-not (claude-manager-events-decode over))
        ;; Without it: the newline still counts.
        (should (claude-manager-events-test--decoded-event
                 (string-remove-suffix "\n" at-limit)))
        (should-not (claude-manager-events-decode (string-remove-suffix "\n" over)))))))

(ert-deftest claude-manager-events-decode-counts-bytes-not-characters-for-the-limit ()
  ;; 6000 three-byte characters are 18000 bytes: over the limit, though they
  ;; are far fewer than 16384 characters.
  (let ((line (claude-manager-events-test--raw-envelope
               (format "{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"pad\":\"%s\"}"
                       claude-manager-events-test--old-id (make-string 6000 ?日)))))
    (should (< (length line) 16384))
    (should-not (claude-manager-events-decode line))))

(ert-deftest claude-manager-events-decode-ignores-unknown-fields-inside-the-event ()
  (let* ((plain (claude-manager-events-test--decoded-event
                 (claude-manager-events-test--envelope
                  (claude-manager-events-test--event "PreToolUse" '(tool_name . "Bash")))))
         (rich (claude-manager-events-test--decoded-event
                (claude-manager-events-test--envelope
                 (claude-manager-events-test--event
                  "PreToolUse" '(tool_name . "Bash") '(cwd . "/x") '(prompt_id . "p")
                  '(tool_input . ((command . "ls") (nested . [1 2 3])))
                  '(effort . ((level . "medium"))) '(permission_mode . "default"))))))
    (should plain)
    (should (equal plain rich))))

(ert-deftest claude-manager-events-decode-drops-a-non-uuid-session-id ()
  (let ((uuid claude-manager-events-test--old-id))
    (dolist (bad (list "x" "" "c1aude00-0000-4000-8000-000000000001"
                       (concat uuid "\n") (concat uuid "x") (concat " " uuid)
                       (concat uuid " ") (substring uuid 1) (upcase "zzzzzzzz-0000-4000-8000-000000000001")
                       7 :false t))
      (ert-info ((format "%S" bad))
        (should-not (claude-manager-events-decode
                     (claude-manager-events-test--envelope
                      `((hook_event_name . "Stop") (session_id . ,bad)))))))
    (should-not (claude-manager-events-decode
                 (claude-manager-events-test--envelope
                  '((hook_event_name . "Stop")))))
    (should (claude-manager-events-decode
             (claude-manager-events-test--envelope
              `((hook_event_name . "Stop") (session_id . ,uuid)))))))

(ert-deftest claude-manager-events-decode-drops-a-non-uuid-emacs-id ()
  (let ((event (claude-manager-events-test--event "Stop"))
        (uuid claude-manager-events-test--eid))
    (dolist (bad (list "x" "" "no-such-session" "c1aude00-0000-4000-8000-000000000001"
                       (concat uuid "\n") (concat uuid "x") (concat " " uuid) 7 :false))
      (ert-info ((format "%S" bad))
        (should-not (claude-manager-events-decode
                     (concat (claude-manager-events-test--json
                              `((v . 1) (op . "event") (emacs_id . ,bad) (event . ,event)))
                             "\n")))))))

(ert-deftest claude-manager-events-decode-drops-an-unregistered-hook-event-name ()
  (dolist (bad (list "Bogus" "stop" "STOP" "process-exit" "resume" "visit" ""
                     "Stop " "Stop\n" 7 :false))
    (ert-info ((format "%S" bad))
      (should-not (claude-manager-events-decode
                   (claude-manager-events-test--envelope
                    `((hook_event_name . ,bad)
                      (session_id . ,claude-manager-events-test--old-id)))))))
  (should-not (claude-manager-events-decode
               (claude-manager-events-test--envelope
                `((session_id . ,claude-manager-events-test--old-id))))))

(ert-deftest claude-manager-events-decode-accepts-optional-text-up-to-4096-characters-and-drops-longer ()
  (dolist (field '(notification_type reason transcript_path tool_name agent_id))
    (dolist (fill '(?x ?ñ))
      (ert-info ((format "%s filled with %c" field fill))
        ;; A transcript path also has a shape, so the one at the limit has it,
        ;; and over the limit both a well formed and a plain one are tried.
        (let* ((pathp (eq field 'transcript_path))
               (path (lambda (length)
                       (concat "/" (make-string (- length 7) fill) ".jsonl")))
               (ok (if pathp (funcall path 4096) (make-string 4096 fill)))
               (longs (cons (make-string 4097 fill)
                            (and pathp (list (funcall path 4097)))))
               (ev (claude-manager-events-test--decoded-event
                    (claude-manager-events-test--envelope
                     (claude-manager-events-test--event "Stop" (cons field ok))))))
          (should (= 4096 (length ok)))
          (should ev)
          (should (equal ok (plist-get
                             ev (pcase field
                                  ('notification_type :notification-type)
                                  ('reason :reason)
                                  ('transcript_path :transcript-path)
                                  ('tool_name :tool-name)
                                  ('agent_id :agent-id)))))
          (dolist (long longs)
            (should (= 4097 (length long)))
            (should-not (claude-manager-events-decode
                         (claude-manager-events-test--envelope
                          (claude-manager-events-test--event "Stop" (cons field long)))))))))))

(defun claude-manager-events-test--stop-with-path (path)
  "The decoded event of a `Stop' line whose transcript path is PATH."
  (claude-manager-events-test--decoded-event
   (claude-manager-events-test--envelope
    (claude-manager-events-test--event
     "Stop" '(reason . "r") (cons 'transcript_path path)))))

(ert-deftest claude-manager-events-decode-ignores-an-unusable-transcript-path-and-keeps-the-event ()
  "Only an absolute, single-line `.jsonl' path is kept."
  (let ((case-fold-search t))           ; the rule sets its own case sensitivity
    (dolist (path '("" "notes.jsonl" "./t.jsonl" "~/t.jsonl" "/etc/passwd"
                    "/tmp/t.json" "/tmp/tjsonl" "/tmp/t.jsonl.gz" "/tmp/t.JSONL"
                    "/tmp/t.jsonl\n" "/tmp/a\nb.jsonl" "\n/tmp/t.jsonl"
                    "x\n/tmp/t.jsonl"))
      (ert-info ((format "%S" path))
        (let ((ev (claude-manager-events-test--stop-with-path path)))
          (should ev)
          (should (equal "Stop" (plist-get ev :name)))
          (should (equal claude-manager-events-test--old-id
                         (plist-get ev :session-id)))
          (should (equal "r" (plist-get ev :reason)))
          (should-not (plist-get ev :transcript-path)))))))

(ert-deftest claude-manager-events-decode-keeps-an-unusual-but-valid-transcript-path-unchanged ()
  (dolist (path '("/home/u/my projects/a b.jsonl"
                  "/tmp/it's \"quoted\" $(true).jsonl"
                  "/ssh:h:/x.jsonl"))
    (ert-info ((format "%S" path))
      (should (equal path (plist-get (claude-manager-events-test--stop-with-path path)
                                     :transcript-path))))))

(ert-deftest claude-manager-events-decode-drops-an-event-whose-optional-field-is-not-text ()
  (dolist (field '(notification_type reason transcript_path tool_name agent_id))
    (dolist (bad (list 7 1.5 '((a . 1)) [1] [] t :false))
      (ert-info ((format "%s = %S" field bad))
        (should-not (claude-manager-events-decode
                     (claude-manager-events-test--envelope
                      (claude-manager-events-test--event "Stop" (cons field bad)))))))
    ;; null counts as absent: the event is accepted with the field nil.
    (ert-info ((format "%s = null" field))
      (let ((ev (claude-manager-events-test--decoded-event
                 (claude-manager-events-test--envelope
                  (claude-manager-events-test--event "Stop" (cons field :null))))))
        (should (equal "Stop" (plist-get ev :name)))
        (should-not (plist-get ev (intern (concat ":" (string-replace
                                                       "_" "-" (symbol-name field))))))))))

(ert-deftest claude-manager-events-decode-returns-lisp-in-text-fields-as-text-without-evaluating ()
  (let ((killed nil)
        (texts '("(setq claude-manager-events-test--pwned t)"
                 "#1=(a . #1#)" "(kill-emacs)" "-eval (kill-emacs) "
                 "#.(setq claude-manager-events-test--pwned t)")))
    (cl-letf (((symbol-function 'kill-emacs) (lambda (&rest _) (setq killed t))))
      (dolist (text texts)
        (ert-info (text)
          (let ((ev (claude-manager-events-test--decoded-event
                     (claude-manager-events-test--envelope
                      (claude-manager-events-test--event
                       "Notification" (cons 'reason text) (cons 'tool_name text))))))
            (should (equal text (plist-get ev :reason)))
            (should (equal text (plist-get ev :tool-name))))))
      ;; The same text as the whole line is just invalid input.
      (dolist (text texts)
        (should-not (claude-manager-events-decode (concat text "\n")))))
    (should-not killed)
    (should-not (boundp 'claude-manager-events-test--pwned))))

(ert-deftest claude-manager-events-decode-returns-the-nonce-of-a-password-message-and-drops-a-malformed-nonce ()
  (dolist (line (list (claude-manager-events-test--password-line "0a1b2c3d")
                      (string-remove-suffix
                       "\n" (claude-manager-events-test--password-line "0a1b2c3d"))))
    (let ((msg (claude-manager-events-decode line)))
      (should (eq 'password (plist-get msg :op)))
      (should (equal "0a1b2c3d" (plist-get msg :nonce)))
      (should (= 4 (length msg)))))
  (dolist (bad (list "0a1b2c3" "0a1b2c3d4" "zzzzzzzz" "" "0a1b2c3d\n" " 0a1b2c3d"
                     "0a1b2c3d " "0a1b 2c3" 12345678 :false :null))
    (ert-info ((format "%S" bad))
      (should-not (claude-manager-events-decode
                   (claude-manager-events-test--password-line bad))))))

(ert-deftest claude-manager-events-decode-never-yields-an-unvalidated-duplicate-value ()
  (let* ((good claude-manager-events-test--old-id)
         (bad "x")
         (eid claude-manager-events-test--eid)
         (lines
          (list
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"session_id\":\"%s\"}}\n" eid bad good)
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"session_id\":\"%s\"}}\n" eid good bad)
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"x\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\"}}\n" eid good)
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"emacs_id\":\"x\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\"}}\n" eid good)
           (format "{\"v\":2,\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\"}}\n" eid good)
           (format "{\"v\":1,\"v\":2,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\"}}\n" eid good)
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Bogus\",\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"reason\":%s,\"reason\":\"ok\"}}\n" eid good "7"))))
    (dolist (line lines)
      (ert-info (line)
        (let ((msg (claude-manager-events-decode line)))
          (when msg
            (let ((ev (plist-get msg :event)))
              (should (equal eid (plist-get msg :emacs-id)))
              (should (equal good (plist-get ev :session-id)))
              (should (member (plist-get ev :name) claude-manager-hooks--events))
              (should (or (null (plist-get ev :reason))
                          (stringp (plist-get ev :reason)))))))))))

(ert-deftest claude-manager-events-decode-interns-no-symbol-for-unknown-keys ()
  "Keys of an outside sender must not grow the obarray: they stay strings."
  (let* ((salt (format "%s%s" (random) (float-time)))
         (outer (concat "cmkout" (md5 (concat "o" salt))))
         (inner (concat "cmkin" (md5 (concat "i" salt))))
         (pw (concat "cmkpw" (md5 (concat "p" salt)))))
    (should-not (intern-soft outer))
    (should-not (intern-soft inner))
    (should-not (intern-soft pw))
    ;; Unknown key in the envelope: the message is dropped, symbols or not.
    (should-not (claude-manager-events-decode
                 (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"%s\":1,\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\"}}\n"
                         claude-manager-events-test--eid outer
                         claude-manager-events-test--old-id)))
    ;; Unknown key inside the event: ignored, and the event is accepted.
    (should (claude-manager-events-decode
             (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"%s\":{\"%s\":1}}}\n"
                     claude-manager-events-test--eid claude-manager-events-test--old-id
                     inner (concat inner "x"))))
    ;; Unknown key in a password message.
    (should-not (claude-manager-events-decode
                 (format "{\"v\":1,\"op\":\"password\",\"nonce\":\"0a1b2c3d\",\"%s\":1}\n" pw)))
    (should-not (intern-soft outer))
    (should-not (intern-soft inner))
    (should-not (intern-soft (concat inner "x")))
    (should-not (intern-soft pw))))

(ert-deftest claude-manager-events-decode-preserves-non-ascii-text ()
  (let ((ev (claude-manager-events-test--decoded-event
             (claude-manager-events-test--envelope
              (claude-manager-events-test--event
               "UserPromptSubmit"
               '(transcript_path . "/tmp/ñandú/日本.jsonl")
               '(reason . "añejo 日本語 😀 ß"))))))
    (should (equal "/tmp/ñandú/日本.jsonl" (plist-get ev :transcript-path)))
    (should (equal "añejo 日本語 😀 ß" (plist-get ev :reason)))))

;;; Context window size (C6-C13)

(defconst claude-manager-events-test--invalid-sizes
  '("0" "-1" "100000001" "1000000000000000000000000000000" "1.5" "1000000.0"
    "\"1000000\"" "true" "false" "null" "[]" "{}")
  "JSON texts that are not an acceptable window size.")

(defun claude-manager-events-test--sized-event (name size)
  "JSON text of event NAME whose `context_window_size' is the JSON text SIZE."
  (format "{\"hook_event_name\":\"%s\",\"session_id\":\"%s\",\"context_window_size\":%s}"
          name claude-manager-events-test--old-id size))

(defun claude-manager-events-test--send-sized (session name size &rest more)
  "Deliver event NAME for SESSION with window SIZE (a number or nil).
MORE are extra alist entries of the payload; `session_id' among them replaces
the conversation id of SESSION."
  (claude-manager-test-deliver
   (claude-manager-test-event-line
    (claude-manager-session-id session)
    (append `((hook_event_name . ,name))
            more
            (unless (assq 'session_id more)
              `((session_id . ,(claude-manager-session-claude-session-id session))))
            (and size `((context_window . ((context_window_size . ,size)))))))))

(ert-deftest claude-manager-events-decode-keeps-a-plausible-window-size ()
  "C6: a positive integer of a plausible size is kept."
  (dolist (size '(1 200000 1000000 100000000))
    (ert-info ((number-to-string size))
      (let ((ev (claude-manager-events-test--decoded-event
                 (claude-manager-events-test--raw-envelope
                  (claude-manager-events-test--sized-event
                   "Stop" (number-to-string size))))))
        (should (eql size (plist-get ev :context-window-size)))))))

(ert-deftest claude-manager-events-decode-ignores-an-invalid-window-size-and-keeps-the-event ()
  "C7: any other value counts as absent and the event still applies."
  (dolist (size claude-manager-events-test--invalid-sizes)
    (ert-info (size)
      (let ((ev (claude-manager-events-test--decoded-event
                 (claude-manager-events-test--raw-envelope
                  (claude-manager-events-test--sized-event "Stop" size)))))
        (should ev)
        (should (equal "Stop" (plist-get ev :name)))
        (should-not (plist-get ev :context-window-size))))))

(ert-deftest claude-manager-events-a-main-conversation-event-gives-the-session-its-window-size ()
  "C8: tool, permission and stop events set the size and move the state as usual."
  (claude-manager-events-test--with-env
    (dolist (case '(("PreToolUse" idle working)
                    ("PostToolUse" idle working)
                    ("PostToolUseFailure" idle working)
                    ("PermissionRequest" working needs-permission)
                    ("Stop" working done)))
      (ert-info ((car case))
        (let ((s (claude-manager-events-test--session (nth 1 case))))
          (claude-manager-events-test--send-sized s (car case) 1000000)
          (should (eql 1000000 (claude-manager-session-context-window s)))
          (should (eq (nth 2 case) (claude-manager-session-state s))))))))

(ert-deftest claude-manager-events-an-invalid-window-size-keeps-the-one-the-session-had ()
  "C9: the session moves to DONE and keeps its size."
  (claude-manager-events-test--with-env
    (dolist (size claude-manager-events-test--invalid-sizes)
      (ert-info (size)
        (let ((s (claude-manager-events-test--session 'working)))
          (claude-manager-events-test--send-sized s "PreToolUse" 200000)
          (claude-manager-test-deliver
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":%s}\n"
                   (claude-manager-session-id s)
                   (claude-manager-events-test--sized-event "Stop" size)))
          (should (eq 'done (claude-manager-session-state s)))
          (should (eql 200000 (claude-manager-session-context-window s))))))))

(ert-deftest claude-manager-events-the-last-reported-window-size-stays-until-a-new-one ()
  "C10: a new size replaces the old one; events without a size keep it."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-sized s "PreToolUse" 200000)
      (should (eql 200000 (claude-manager-session-context-window s)))
      (claude-manager-events-test--send-sized s "PreToolUse" 1000000)
      (should (eql 1000000 (claude-manager-session-context-window s)))
      (claude-manager-events-test--send-sized s "UserPromptSubmit" nil)
      (should (eql 1000000 (claude-manager-session-context-window s)))
      (claude-manager-events-test--send-sized s "StopFailure" nil)
      (should (eql 1000000 (claude-manager-session-context-window s))))))

(ert-deftest claude-manager-events-a-subagent-does-not-change-the-window-size ()
  "C11: events with an agent id, and SubagentStop, leave the size alone."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-sized s "PreToolUse" 1000000)
      (dolist (name '("PreToolUse" "PostToolUse" "PostToolUseFailure"
                      "PermissionRequest" "SubagentStop"))
        (ert-info (name)
          (claude-manager-events-test--send-sized s name 200000
                                                  '(agent_id . "a1"))
          (should (eql 1000000 (claude-manager-session-context-window s)))))
      (ert-info ("SubagentStop without an agent id")
        (claude-manager-events-test--send-sized s "SubagentStop" 200000)
        (should (eql 1000000 (claude-manager-session-context-window s)))))))

(ert-deftest claude-manager-events-a-new-conversation-keeps-the-window-size-until-it-reports-one ()
  "C12: a new conversation id does not clear the size."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-sized s "PreToolUse" 1000000)
      (claude-manager-events-test--send-sized
       s "UserPromptSubmit" nil
       (cons 'session_id claude-manager-events-test--new-id))
      (should (equal claude-manager-events-test--new-id
                     (claude-manager-session-claude-session-id s)))
      (should (eql 1000000 (claude-manager-session-context-window s)))
      (claude-manager-events-test--send-sized
       s "PreToolUse" 200000
       (cons 'session_id claude-manager-events-test--after-clear-id))
      (should (eql 200000 (claude-manager-session-context-window s))))))

(ert-deftest claude-manager-events-a-new-window-size-alone-notifies-and-redraws-nothing ()
  "C13: an event that only brings another size changes nothing visible."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working))
          (calls 0))
      (setf (claude-manager-session-tool s) "Bash")
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (claude-manager-test-set-clock 200.0)
      (claude-manager-events-test--send-sized s "PreToolUse" 1000000
                                              '(tool_name . "Bash"))
      (should (eql 1000000 (claude-manager-session-context-window s)))
      (should-not (claude-manager-events-test--new-timers))
      (should (= 0 calls))
      (should (= 1.0 (claude-manager-session-changed-at s))))))

;;; Subscribers (T29)

(ert-deftest claude-manager-events-subscribers-receive-session-and-event ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)) seen)
      (add-hook 'claude-manager-session-event-functions
                (lambda (session event) (push (cons session event) seen)))
      (claude-manager-events-test--send s "UserPromptSubmit")
      (should (= 1 (length seen)))
      (should (eq s (car (car seen))))
      (should (equal "UserPromptSubmit" (plist-get (cdr (car seen)) :name))))))

(ert-deftest claude-manager-events-raising-subscriber-does-not-escape-or-stop-the-update ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)) (redraws 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (error "Subscriber blew up")))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (should-not (condition-case err
                      (claude-manager-events-test--send s "UserPromptSubmit")
                    (error (list 'signaled err))))
      (should (eq 'working (claude-manager-session-state s)))
      (should (= 100.0 (claude-manager-session-changed-at s)))
      (claude-manager-test-run-timers)
      (should (= 1 redraws)))))

;;; Redraw scheduling (T30-T32)

(ert-deftest claude-manager-events-redraw-is-deferred-until-timers-run ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)) (redraws 0))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (claude-manager-events-test--send s "UserPromptSubmit")
      (should (= 0 redraws))
      (claude-manager-test-run-timers)
      (should (= 1 redraws))
      (claude-manager-test-run-timers)
      (should (= 1 redraws)))))

(ert-deftest claude-manager-events-many-events-coalesce-into-one-redraw ()
  (claude-manager-events-test--with-env
    (let ((sessions (cl-loop repeat 5 collect (claude-manager-events-test--session 'idle)))
          (redraws 0))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (dotimes (i 100)
        (claude-manager-events-test--send
         (nth (mod i 5) sessions) (if (cl-evenp i) "PreToolUse" "PermissionRequest")))
      (should (= 1 (length (claude-manager-events-test--new-timers))))
      (claude-manager-test-run-timers)
      (should (= 1 redraws))
      (claude-manager-events-test--send (car sessions) "Stop")
      (should (= 1 (length (claude-manager-events-test--new-timers))))
      (claude-manager-test-run-timers)
      (should (= 2 redraws)))))

(ert-deftest claude-manager-events-schedule-redraw-coalesces-direct-calls ()
  (claude-manager-events-test--with-env
    (let ((redraws 0))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (dotimes (_ 10) (claude-manager-events-schedule-redraw))
      (should (= 1 (length (claude-manager-events-test--new-timers))))
      (claude-manager-test-run-timers)
      (should (= 1 redraws)))))

(ert-deftest claude-manager-events-redraw-without-subscribers-is-harmless ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "UserPromptSubmit")
      (should-not (condition-case err (progn (claude-manager-test-run-timers) nil)
                    (error err))))))

;;; Pseudo-events

(ert-deftest claude-manager-events-apply-process-exit-kills-and-redraws ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)) (redraws 0) seen)
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (add-hook 'claude-manager-session-event-functions
                (lambda (session event) (push (list session event) seen)))
      (claude-manager-test-set-clock 400.0)
      (claude-manager-events-apply s (list :name 'process-exit))
      (should (eq 'dead (claude-manager-session-state s)))
      (should (= 400.0 (claude-manager-session-changed-at s)))
      (should (equal claude-manager-events-test--old-id
                     (claude-manager-session-claude-session-id s)))
      (should (= 1 (length seen)))
      (claude-manager-test-run-timers)
      (should (= 1 redraws)))))

(ert-deftest claude-manager-events-apply-resume-revives-dead-session ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'dead)))
      (claude-manager-test-set-clock 500.0)
      (claude-manager-events-apply s (list :name 'resume))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (= 500.0 (claude-manager-session-changed-at s))))))

;;; Event decoding: tool name and agent id

(ert-deftest claude-manager-events-old-payload-without-new-fields-still-drives-state ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (should-not (condition-case err
                      (claude-manager-events-test--send s "PreToolUse")
                    (error (list 'signaled err))))
      (should (eq 'working (claude-manager-session-state s)))
      (should-not (claude-manager-session-tool s))
      (claude-manager-events-test--send s "SubagentStart")
      (should (eq 'working (claude-manager-session-state s)))
      (should-not (claude-manager-session-subagents s)))))

;;; Tool

(defun claude-manager-events-test--tool-after (state &rest sends)
  "Return the tool of a new session in STATE after applying each of SENDS."
  (let ((s (claude-manager-events-test--session state)))
    (dolist (args sends)
      (apply #'claude-manager-events-test--send s args))
    (claude-manager-session-tool s)))

(ert-deftest claude-manager-events-pre-tool-use-sets-the-tool ()
  (claude-manager-events-test--with-env
    (should (equal "Bash" (claude-manager-events-test--tool-after
                           'idle '("PreToolUse" :tool-name "Bash"))))))

(ert-deftest claude-manager-events-later-pre-tool-use-replaces-the-tool ()
  (claude-manager-events-test--with-env
    (should (equal "Grep" (claude-manager-events-test--tool-after
                           'idle '("PreToolUse" :tool-name "Read")
                           '("PreToolUse" :tool-name "Grep"))))))

(ert-deftest claude-manager-events-permission-request-keeps-the-tool ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Edit")
      (claude-manager-events-test--send s "PermissionRequest" :tool-name "Edit")
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (equal "Edit" (claude-manager-session-tool s))))
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Edit")
      (claude-manager-events-test--send s "PermissionRequest")
      (should (equal "Edit" (claude-manager-session-tool s))))
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Edit")
      (claude-manager-events-test--send s "Notification"
                                        :notification-type "permission_prompt")
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (equal "Edit" (claude-manager-session-tool s))))))

(ert-deftest claude-manager-events-permission-request-sets-tool-when-none-was-seen ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "PermissionRequest" :tool-name "Write")
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (equal "Write" (claude-manager-session-tool s))))))

(ert-deftest claude-manager-events-post-tool-use-does-not-clear-the-tool ()
  (claude-manager-events-test--with-env
    (dolist (name '("PostToolUse" "PostToolUseFailure"))
      (ert-info (name)
        (should (equal "Bash" (claude-manager-events-test--tool-after
                               'idle '("PreToolUse" :tool-name "Bash")
                               (list name))))))))

(ert-deftest claude-manager-events-end-of-turn-events-clear-the-tool ()
  (claude-manager-events-test--with-env
    (dolist (name '("UserPromptSubmit" "Stop" "StopFailure" "Interrupt" "SessionEnd"))
      (ert-info (name)
        (should-not (claude-manager-events-test--tool-after
                     'idle '("PreToolUse" :tool-name "Bash") (list name)))))))

(ert-deftest claude-manager-events-process-exit-clears-the-tool ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Bash")
      (should (equal "Bash" (claude-manager-session-tool s)))
      (claude-manager-events-apply s '(:name process-exit))
      (should-not (claude-manager-session-tool s))
      (should (eq 'dead (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-subagent-tool-use-is-shown-as-the-tool ()
  (claude-manager-events-test--with-env
    (should (equal "Grep" (claude-manager-events-test--tool-after
                           'idle '("PreToolUse" :tool-name "Grep" :agent-id "a1"))))))

;;; Subagents

(defun claude-manager-events-test--subagents-after (&rest sends)
  (let ((s (claude-manager-events-test--session 'working)))
    (dolist (args sends)
      (apply #'claude-manager-events-test--send s args))
    (claude-manager-session-subagents s)))

(ert-deftest claude-manager-events-two-subagent-starts-count-two ()
  (claude-manager-events-test--with-env
    (let ((subs (claude-manager-events-test--subagents-after
                 '("SubagentStart" :agent-id "a1") '("SubagentStart" :agent-id "a2"))))
      (should (= 2 (length subs)))
      (should (member "a1" subs))
      (should (member "a2" subs)))))

(ert-deftest claude-manager-events-subagent-stop-removes-its-id ()
  (claude-manager-events-test--with-env
    (should (equal '("a2")
                   (claude-manager-events-test--subagents-after
                    '("SubagentStart" :agent-id "a1") '("SubagentStart" :agent-id "a2")
                    '("SubagentStop" :agent-id "a1"))))))

(ert-deftest claude-manager-events-stop-keeps-running-subagents ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Bash")
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (claude-manager-events-test--send s "Stop")
      (should (equal '("a1") (claude-manager-session-subagents s)))
      (should-not (claude-manager-session-tool s)))))

(ert-deftest claude-manager-events-subagent-stop-without-start-leaves-none ()
  (claude-manager-events-test--with-env
    (should-not (claude-manager-events-test--subagents-after
                 '("SubagentStop" :agent-id "a1")))))

(ert-deftest claude-manager-events-duplicate-subagent-start-counts-once ()
  (claude-manager-events-test--with-env
    (should (= 1 (length (claude-manager-events-test--subagents-after
                          '("SubagentStart" :agent-id "a1")
                          '("SubagentStart" :agent-id "a1")))))
    (should-not (claude-manager-events-test--subagents-after
                 '("SubagentStart" :agent-id "a1") '("SubagentStart" :agent-id "a1")
                 '("SubagentStop" :agent-id "a1")))))

(ert-deftest claude-manager-events-subagent-event-without-agent-id-is-ignored ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (dolist (name '("SubagentStart" "SubagentStop"))
        (claude-manager-events-test--send s name)
        (dolist (bad '("7" "null" "[\"a1\"]" "{\"x\":1}"))
          (claude-manager-test-deliver
           (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":{\"hook_event_name\":\"%s\",\"session_id\":\"%s\",\"agent_id\":%s}}\n"
                   (claude-manager-session-id s) name
                   claude-manager-events-test--old-id bad))))
      (should (equal '("a1") (claude-manager-session-subagents s))))
    (should-not (claude-manager-events-test--subagents-after
                 '("SubagentStart")))))

(ert-deftest claude-manager-events-process-exit-empties-subagents ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (claude-manager-events-apply s '(:name process-exit))
      (should-not (claude-manager-session-subagents s))
      (should (eq 'dead (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-new-claude-session-id-empties-subagents ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (claude-manager-events-test--send s "Notification"
                                        :session-id claude-manager-events-test--new-id)
      (should (equal claude-manager-events-test--new-id
                     (claude-manager-session-claude-session-id s)))
      (should-not (claude-manager-session-subagents s)))))

(ert-deftest claude-manager-events-subagent-start-with-new-claude-id-keeps-only-the-new-agent ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (should (equal '("a1") (claude-manager-session-subagents s)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "b1"
                                        :session-id claude-manager-events-test--new-id)
      (should (equal '("b1") (claude-manager-session-subagents s))))))

(ert-deftest claude-manager-events-on-a-dead-session-change-neither-tool-nor-subagents ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'dead)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Bash")
      (should-not (claude-manager-session-subagents s))
      (should-not (claude-manager-session-tool s))
      (should (eq 'dead (claude-manager-session-state s))))))

;;; Redraw on tool and subagent changes

(ert-deftest claude-manager-events-new-tool-in-same-state-redraws-without-notifying ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)) (redraws 0) (calls 0))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Read")
      (claude-manager-test-run-timers)
      (add-hook 'claude-manager-session-event-functions (lambda (&rest _) (cl-incf calls)))
      (setq redraws 0)
      (claude-manager-test-set-clock 300.0)
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Grep")
      (should (equal "Grep" (claude-manager-session-tool s)))
      (should (= 0 redraws))
      (claude-manager-test-run-timers)
      (should (= 1 redraws))
      (should (= 0 calls))
      (should (= 1.0 (claude-manager-session-changed-at s))))))

(ert-deftest claude-manager-events-subagent-change-redraws-without-notifying ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)) (redraws 0) (calls 0))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (add-hook 'claude-manager-session-event-functions (lambda (&rest _) (cl-incf calls)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (should (= 0 redraws))
      (claude-manager-test-run-timers)
      (should (= 1 redraws))
      (claude-manager-events-test--send s "SubagentStop" :agent-id "a1")
      (should (= 1 redraws))
      (claude-manager-test-run-timers)
      (should (= 2 redraws))
      (should (= 0 calls)))))

(ert-deftest claude-manager-events-unchanged-fields-and-state-schedule-no-redraw ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Bash")
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (claude-manager-test-run-timers)
      (should-not (claude-manager-events-test--new-timers))
      (claude-manager-events-test--send s "PreToolUse" :tool-name "Bash")
      (should-not (claude-manager-events-test--new-timers))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (should-not (claude-manager-events-test--new-timers)))))

;;; Interleaving (T33)

(ert-deftest claude-manager-events-interleaved-bursts-keep-each-session-on-its-own-path ()
  (claude-manager-events-test--with-env
    (let* ((sessions (cl-loop repeat 4 collect (claude-manager-events-test--session 'idle)))
           (seqs '((("UserPromptSubmit") ("PermissionRequest") ("PostToolUse") ("Stop"))
                   (("UserPromptSubmit") ("PreToolUse") ("PermissionRequest")
                    ("Interrupt" :reason "permission_denied"))
                   (("UserPromptSubmit") ("Stop") ("SessionEnd" :reason "prompt_input_exit")
                    ("UserPromptSubmit"))
                   (("UserPromptSubmit") ("PreToolUse")
                    ("Notification" :notification-type "permission_prompt")
                    ("PostToolUse"))))
           (expected '(done idle working working)))
      (dotimes (step 4)
        (cl-loop for s in sessions for seq in seqs
                 do (apply #'claude-manager-events-test--send s (nth step seq))))
      (should (equal expected (mapcar #'claude-manager-session-state sessions))))))

;;; Visibility and visit (T34)

(cl-defstruct (claude-manager-events-test-handle
               (:constructor claude-manager-events-test-handle--create))
  buffer)

(cl-defmethod claude-manager-host-buffer ((h claude-manager-events-test-handle))
  (let ((b (claude-manager-events-test-handle-buffer h)))
    (and (buffer-live-p b) b)))

(defmacro claude-manager-events-test--with-buffers (vars &rest body)
  "Bind VARS to fresh buffers, keep the selected window's layout, clean up."
  (declare (indent 1))
  `(let ,(mapcar (lambda (v) `(,v (generate-new-buffer " *cm-events-test*"))) vars)
     (save-window-excursion
       (unwind-protect (progn ,@body)
         ,@(mapcar (lambda (v) `(kill-buffer ,v)) vars)))))

(ert-deftest claude-manager-events-window-change-marks-visited-done-session-idle ()
  (claude-manager-events-test--with-env
    (claude-manager-events-test--with-buffers (shown other)
      (let ((visited (claude-manager-events-test--session
                      'done (claude-manager-events-test-handle--create :buffer shown)))
            (elsewhere (claude-manager-events-test--session
                        'done (claude-manager-events-test-handle--create :buffer other)))
            (busy (claude-manager-events-test--session
                   'working (claude-manager-events-test-handle--create :buffer shown)))
            (waiting (claude-manager-events-test--session
                      'idle (claude-manager-events-test-handle--create :buffer shown))))
        (set-window-buffer (selected-window) shown)
        (should-not (condition-case err
                        (progn (claude-manager-events-window-change (selected-window)) nil)
                      (error err)))
        (should (eq 'idle (claude-manager-session-state visited)))
        (should (eq 'done (claude-manager-session-state elsewhere)))
        (should (eq 'working (claude-manager-session-state busy)))
        (should (eq 'idle (claude-manager-session-state waiting)))))))

(ert-deftest claude-manager-events-window-change-accepts-a-frame ()
  (claude-manager-events-test--with-env
    (claude-manager-events-test--with-buffers (shown)
      (let ((s (claude-manager-events-test--session
                'done (claude-manager-events-test-handle--create :buffer shown))))
        (set-window-buffer (selected-window) shown)
        (claude-manager-events-window-change (selected-frame))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-events-window-change-ignores-sessions-without-a-buffer ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'done)))
      (should-not (condition-case err
                      (progn (claude-manager-events-window-change (selected-window)) nil)
                    (error err)))
      (should (eq 'done (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-window-change-sets-changed-at-and-schedules-redraw ()
  (claude-manager-events-test--with-env
    (claude-manager-events-test--with-buffers (shown)
      (let ((s (claude-manager-events-test--session
                'done (claude-manager-events-test-handle--create :buffer shown)))
            (redraws 0))
        (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
        (set-window-buffer (selected-window) shown)
        (claude-manager-test-set-clock 700.0)
        (claude-manager-events-window-change (selected-window))
        (should (= 700.0 (claude-manager-session-changed-at s)))
        (claude-manager-test-run-timers)
        (should (= 1 redraws))))))

(ert-deftest claude-manager-events-stop-while-buffer-is-selected-goes-straight-to-idle ()
  (claude-manager-events-test--with-env
    (claude-manager-events-test--with-buffers (shown)
      (let ((s (claude-manager-events-test--session
                'working (claude-manager-events-test-handle--create :buffer shown))))
        (set-window-buffer (selected-window) shown)
        (claude-manager-events-test--send s "Stop")
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-events-stop-while-buffer-is-not-selected-means-done ()
  (claude-manager-events-test--with-env
    (claude-manager-events-test--with-buffers (shown other)
      (let ((s (claude-manager-events-test--session
                'working (claude-manager-events-test-handle--create :buffer other))))
        (set-window-buffer (selected-window) shown)
        (claude-manager-events-test--send s "Stop")
        (should (eq 'done (claude-manager-session-state s)))))))

(ert-deftest claude-manager-events-visibility-function-is-consulted-for-stop ()
  (claude-manager-events-test--with-env
    (let* ((s (claude-manager-events-test--session 'working)) (asked nil)
          (claude-manager-events-visible-function
           (lambda (session) (push session asked) t)))
      (claude-manager-events-test--send s "Stop")
      (should (eq 'idle (claude-manager-session-state s)))
      (should (memq s asked)))
    (let ((s (claude-manager-events-test--session 'working))
          (claude-manager-events-visible-function (lambda (_s) nil)))
      (claude-manager-events-test--send s "Stop")
      (should (eq 'done (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-install-and-uninstall-toggle-the-global-handlers ()
  (let ((buf-saved (default-value 'window-buffer-change-functions))
        (sel-saved (default-value 'window-selection-change-functions)))
    (unwind-protect
        (progn
          (claude-manager-events-uninstall)
          (claude-manager-events-install)
          (should (memq 'claude-manager-events-window-change
                        (default-value 'window-buffer-change-functions)))
          (should (memq 'claude-manager-events-window-change
                        (default-value 'window-selection-change-functions)))
          (claude-manager-events-uninstall)
          (should-not (memq 'claude-manager-events-window-change
                            (default-value 'window-buffer-change-functions)))
          (should-not (memq 'claude-manager-events-window-change
                            (default-value 'window-selection-change-functions))))
      (set-default 'window-buffer-change-functions buf-saved)
      (set-default 'window-selection-change-functions sel-saved))))

;;; Worktrees (T198-T202)

(defun claude-manager-events-test--session-in (dir state)
  "Register a session in STATE whose directory is DIR."
  (let ((s (claude-manager-events-test--session state)))
    (setf (claude-manager-session-dir s) dir)
    s))

(defun claude-manager-events-test--commanded-processes ()
  "Live processes that run a command (the stderr pipes of a process have none)."
  (cl-remove-if-not (lambda (p) (and (process-live-p p) (process-command p)))
                    (process-list)))

(ert-deftest claude-manager-events-stop-starts-no-process-inside-the-hook-and-one-when-timers-run ()
  "T198: delivering an event starts no new process; due timers start exactly one (the resolve)."
  :tags '(:integration)
  (claude-manager-worktrees-test-with-env
    (claude-manager-events-test--with-env
      (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
             (s (claude-manager-events-test--session-in repo 'working))
             (before (process-list)))
        (should-not (claude-manager-events-test--send s "Stop"))
        (should (equal before (process-list)))
        (claude-manager-test-run-timers)
        (let ((started (cl-set-difference (claude-manager-events-test--commanded-processes)
                                          before)))
          (should (= 1 (length started))))
        (claude-manager-test-wait-until
         (lambda () (null (claude-manager-events-test--commanded-processes))) 5)))))

(ert-deftest claude-manager-events-only-end-of-turn-events-mark-the-repo-for-recomputation ()
  "T199: Stop, SubagentStop and SessionEnd arm the scheduler; the other events do not."
  (claude-manager-worktrees-test-with-runner
    (let ((dir (claude-manager-test-make-socket-dir)))
      (dolist (case '(("Stop" working t) ("Stop" done t) ("SubagentStop" working t)
                      ("SessionEnd" working t)
                      ("UserPromptSubmit" idle nil) ("PreToolUse" idle nil)
                      ("SubagentStart" working nil) ("Notification" working nil)))
        (ert-info ((format "%s on %s" (nth 0 case) (nth 1 case)))
          (claude-manager-events-test--with-env
            (claude-manager-worktrees-test-with-runner
              (let ((s (claude-manager-events-test--session-in dir (nth 1 case))))
                (pcase (nth 0 case)
                  ("SessionEnd" (claude-manager-events-test--send
                                 s "SessionEnd" :reason "prompt_input_exit"))
                  ((or "SubagentStop" "SubagentStart")
                   (claude-manager-events-test--send s (nth 0 case) :agent-id "a1"))
                  ("Notification" (claude-manager-events-test--send
                                   s "Notification" :notification-type "idle_prompt"))
                  (name (claude-manager-events-test--send s name)))
                (should (eq (nth 2 case)
                            (and (claude-manager-worktrees-test-schedule-timers) t)))
                (should (null (claude-manager-worktrees-test-calls)))))))))))

(ert-deftest claude-manager-events-a-burst-of-stops-leaves-at-most-one-scheduler-timer ()
  "T200: 50 Stops of one session do not pile up timers."
  (claude-manager-events-test--with-env
    (claude-manager-worktrees-test-with-runner
      (let ((s (claude-manager-events-test--session-in
                (claude-manager-test-make-socket-dir) 'working)))
        (dotimes (_ 50) (claude-manager-events-test--send s "Stop"))
        (should (= 1 (length (claude-manager-worktrees-test-schedule-timers))))))))

(ert-deftest claude-manager-events-a-failing-runner-does-not-disturb-the-hook-or-the-panel ()
  "T201: the runner signals an error: the hook returns nil, the panel renders, the next event retries."
  (claude-manager-events-test--with-env
    (claude-manager-worktrees-test-with-runner
      (let* ((calls 0)
             (claude-manager-worktrees-runner-function
              (lambda (&rest _) (cl-incf calls) (error "boom")))
             (s (claude-manager-events-test--session-in
                 (claude-manager-test-make-socket-dir) 'working)))
        (should-not (claude-manager-events-test--send s "Stop"))
        (claude-manager-test-run-timers)
        (should (= 1 calls))
        (should (equal "?" (claude-manager-worktrees-cell s)))
        (claude-manager-panel-open)
        (claude-manager-panel-refresh)
        (should (equal "?" (nth 7 (cdr (assoc (claude-manager-session-id s)
                                              (claude-manager-worktrees-test-rows))))))
        (should-not (claude-manager-events-test--send s "SubagentStop" :agent-id "a1"))
        (claude-manager-test-run-timers)
        (should (= 2 calls))))))

;;; Benchmark (T35)

(ert-deftest claude-manager-events-receive-latency-stays-under-budget ()
  :tags '(:bench)
  (claude-manager-events-test--with-env
    (let* ((sessions (cl-loop repeat 20 collect (claude-manager-events-test--session 'idle)))
           (fixtures '("user-prompt-submit" "pre-tool-use" "permission-request"
                       "post-tool-use" "notification-permission-prompt" "stop"
                       "interrupt-stop" "session-start"))
           (payloads
            (cl-loop for i below 1000
                     for s = (nth (mod i 20) sessions)
                     collect (claude-manager-test-fixture-line
                              (nth (mod i (length fixtures)) fixtures)
                              (claude-manager-session-id s)
                              (claude-manager-session-claude-session-id s))))
           (times nil))
      (dolist (p payloads)
        (let ((t0 (float-time)))
          (claude-manager-test-deliver p)
          (push (- (float-time) t0) times)))
      (let* ((sorted (sort times #'<))
             (n (length sorted))
             (p50 (nth (floor (* n 0.50)) sorted))
             (p99 (nth (floor (* n 0.99)) sorted))
             (mx (car (last sorted))))
        (message "event delivery latency over %d events: p50=%.3f ms p99=%.3f ms max=%.3f ms"
                 n (* 1000 p50) (* 1000 p99) (* 1000 mx))
        (should (= 1000 n))
        (should (< p99 0.05))))))

(ert-deftest claude-manager-events-receive-latency-with-worktrees-stays-under-budget ()
  "T202: Stop, SubagentStop and SessionEnd on sessions with directories keep p99 under 50 ms."
  :tags '(:bench)
  (claude-manager-events-test--with-env
    (claude-manager-worktrees-test-with-runner
      (let* ((dirs (cl-loop repeat 20 collect (claude-manager-test-make-socket-dir)))
             (sessions (cl-loop for d in dirs
                                collect (claude-manager-events-test--session-in d 'idle)))
             (names '("Stop" "SubagentStop" "SessionEnd"))
             (payloads
              (cl-loop for i below 1000
                       for s = (nth (mod i 20) sessions)
                       for name = (nth (mod i 3) names)
                       collect (claude-manager-test-event-line
                                (claude-manager-session-id s)
                                `((hook_event_name . ,name)
                                  (session_id . ,(claude-manager-session-claude-session-id s))
                                  ,@(and (equal name "SubagentStop") '((agent_id . "a1")))
                                  ,@(and (equal name "SessionEnd")
                                         '((reason . "prompt_input_exit")))))))
             (times nil))
        (dolist (p payloads)
          (let ((t0 (float-time)))
            (claude-manager-test-deliver p)
            (push (- (float-time) t0) times)))
        (let* ((sorted (sort times #'<))
               (n (length sorted))
               (p50 (nth (floor (* n 0.50)) sorted))
               (p99 (nth (floor (* n 0.99)) sorted))
               (mx (car (last sorted))))
          (message "event delivery latency with worktrees over %d events: p50=%.3f ms p99=%.3f ms max=%.3f ms"
                   n (* 1000 p50) (* 1000 p99) (* 1000 mx))
          (should (= 1000 n))
          (should (null (claude-manager-worktrees-test-calls)))
          (should (< p99 0.05)))))))

;;; Askers of a permission (clear-permission-on-approval)
;;
;; An event without `agent_id' comes from the main conversation.

(defun claude-manager-events-test--ask (session &optional agent)
  "Send a PermissionRequest of AGENT, or of the main conversation, for SESSION."
  (claude-manager-events-test--send session "PermissionRequest" :agent-id agent))

(defun claude-manager-events-test--state-after (session name &rest fields)
  "Send event NAME with FIELDS for SESSION and return the state it leaves."
  (apply #'claude-manager-events-test--send session name fields)
  (claude-manager-session-state session))

(defun claude-manager-events-test--prompted (session)
  "Send the permission notification, which names no asker, for SESSION."
  (claude-manager-events-test--send session "Notification"
                                    :notification-type "permission_prompt"))

(ert-deftest claude-manager-events-a-subagent-working-leaves-the-main-permission-waiting ()
  "P1: nothing a subagent does answers the dialog of the main conversation."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s)
      (dolist (name '("SubagentStart" "PreToolUse" "PostToolUse"
                      "PostToolUseFailure" "SubagentStop"))
        (ert-info (name)
          (should (eq 'needs-permission
                      (claude-manager-events-test--state-after
                       s name :agent-id "a2")))))
      (should (eq 'working (claude-manager-events-test--state-after s "PostToolUse"))))))

(ert-deftest claude-manager-events-a-turn-ending-while-a-subagent-waits-is-done-once-it-ends ()
  "P2: Stop and StopFailure keep PERMISSION; the waiting subagent ending gives DONE."
  (dolist (stop '("Stop" "StopFailure"))
    (ert-info (stop)
      (claude-manager-events-test--with-env
        (let ((s (claude-manager-events-test--session 'working)))
          (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
          (claude-manager-test-set-clock 150.0)
          (claude-manager-events-test--ask s "a1")
          (claude-manager-test-set-clock 160.0)
          (should (eq 'needs-permission
                      (claude-manager-events-test--state-after s stop)))
          (should (= 150.0 (claude-manager-session-changed-at s)))
          (claude-manager-test-set-clock 200.0)
          (should (eq 'done (claude-manager-events-test--state-after
                             s "SubagentStop" :agent-id "a1")))
          (should (= 200.0 (claude-manager-session-changed-at s)))
          (should-not (member "a1" (claude-manager-session-subagents s))))))))

(ert-deftest claude-manager-events-two-waiting-subagents-keep-permission-until-both-are-answered ()
  "P3: in either order of answering."
  (dolist (order '(("a1" "a2") ("a2" "a1")))
    (ert-info ((format "answered in the order %S" order))
      (claude-manager-events-test--with-env
        (let ((s (claude-manager-events-test--session 'working)))
          (claude-manager-events-test--ask s "a1")
          (claude-manager-events-test--ask s "a2")
          (should (eq 'needs-permission
                      (claude-manager-events-test--state-after
                       s "PostToolUse" :agent-id (nth 0 order))))
          (should (eq 'working
                      (claude-manager-events-test--state-after
                       s "PostToolUse" :agent-id (nth 1 order)))))))))

(ert-deftest claude-manager-events-a-new-prompt-leaves-the-dialog-of-a-subagent-waiting ()
  "P4"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after s "UserPromptSubmit")))
      (should (eq 'working (claude-manager-events-test--state-after
                            s "PostToolUse" :agent-id "a1"))))))

(ert-deftest claude-manager-events-the-main-conversation-answering-does-not-answer-its-subagent ()
  "P5: PostToolUse, Stop and UserPromptSubmit of the main conversation."
  (dolist (name '("PostToolUse" "Stop" "UserPromptSubmit"))
    (ert-info (name)
      (claude-manager-events-test--with-env
        (let ((s (claude-manager-events-test--session 'working)))
          (claude-manager-events-test--ask s)
          (claude-manager-events-test--ask s "a1")
          (should (eq 'needs-permission
                      (claude-manager-events-test--state-after s name)))
          (should (eq 'working (claude-manager-events-test--state-after
                                s "PostToolUse" :agent-id "a1"))))))))

(ert-deftest claude-manager-events-an-interrupt-forgets-every-waiting-dialog ()
  "P6"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s)
      (claude-manager-events-test--ask s "a1")
      (should (eq 'idle (claude-manager-events-test--state-after
                         s "Interrupt" :reason "permission_denied")))
      (claude-manager-events-test--ask s)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eq 'working (claude-manager-events-test--state-after s "PostToolUse"))))))

(ert-deftest claude-manager-events-the-end-of-the-process-forgets-every-waiting-dialog ()
  "P7: also one that arrives late, while the session is dead."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (claude-manager-events-apply s (list :name 'process-exit))
      (should (eq 'dead (claude-manager-session-state s)))
      (claude-manager-events-test--ask s "a2")
      (should (eq 'dead (claude-manager-session-state s)))
      (claude-manager-events-apply s (list :name 'resume))
      (should (eq 'idle (claude-manager-session-state s)))
      (claude-manager-events-test--ask s)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eq 'working (claude-manager-events-test--state-after s "PostToolUse"))))))

(ert-deftest claude-manager-events-a-new-conversation-forgets-every-waiting-dialog ()
  "P8: the first event with another conversation id starts with nobody asking."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (should (eq 'working
                  (claude-manager-events-test--state-after
                   s "UserPromptSubmit"
                   :session-id claude-manager-events-test--new-id)))))
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after
                   s "PermissionRequest" :agent-id "b1"
                   :session-id claude-manager-events-test--new-id)))
      (should (eq 'working (claude-manager-events-test--state-after
                            s "PostToolUse" :agent-id "b1")))))
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (should (eq 'done
                  (claude-manager-events-test--state-after
                   s "Notification" :notification-type "idle_prompt"
                   :session-id claude-manager-events-test--new-id))))))

(ert-deftest claude-manager-events-a-permission-notification-adds-no-asker-to-a-known-one ()
  "P9: the notification carries no `agent_id', even when a subagent asked."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-test-set-clock 150.0)
      (claude-manager-events-test--ask s "a1")
      (claude-manager-test-set-clock 160.0)
      (claude-manager-events-test--prompted s)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (= 150.0 (claude-manager-session-changed-at s)))
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after s "PostToolUse")))
      (should (eq 'working (claude-manager-events-test--state-after
                            s "PostToolUse" :agent-id "a1"))))))

(ert-deftest claude-manager-events-a-permission-nobody-is-known-to-ask-for-ends-as-before ()
  "P10: only the notification arrived."
  (dolist (case '(("PreToolUse" nil working)
                  ("PostToolUse" nil working)
                  ("PostToolUseFailure" nil working)
                  ("UserPromptSubmit" nil working)
                  ("PreToolUse" "a2" working)
                  ("Stop" nil done)
                  ("Interrupt" nil idle)))
    (pcase-let ((`(,name ,agent ,state) case))
      (ert-info ((format "%s of %s" name (or agent "the main conversation")))
        (claude-manager-events-test--with-env
          (let ((s (claude-manager-events-test--session 'working)))
            (claude-manager-events-test--prompted s)
            (should (eq 'needs-permission (claude-manager-session-state s)))
            (should (eq state (claude-manager-events-test--state-after
                               s name :agent-id agent)))))))))

(ert-deftest claude-manager-events-a-subagent-ending-leaves-a-permission-nobody-is-known-to-ask-for ()
  "The dialog may be of the main conversation, so it is not hidden."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--prompted s)
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after
                   s "SubagentStop" :agent-id "a2"))))))

(ert-deftest claude-manager-events-the-main-conversation-working-removes-only-the-unknown-asker ()
  "P11"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--prompted s)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (claude-manager-events-test--ask s "a1")
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after s "PostToolUse")))
      (should (eq 'working (claude-manager-events-test--state-after
                            s "PostToolUse" :agent-id "a1"))))))

(ert-deftest claude-manager-events-a-turn-ending-in-view-while-a-subagent-waits-is-then-idle ()
  "P13"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (let ((claude-manager-events-visible-function (lambda (_) t)))
        (should (eq 'needs-permission
                    (claude-manager-events-test--state-after s "Stop"))))
      (should (eq 'idle (claude-manager-events-test--state-after
                         s "SubagentStop" :agent-id "a1"))))))

(ert-deftest claude-manager-events-visiting-while-a-subagent-waits-counts-the-finished-turn-as-seen ()
  "P14: without the visit the session ends DONE."
  (dolist (case '((t idle) (nil done)))
    (pcase-let ((`(,visit ,state) case))
      (ert-info ((format "visited: %s" visit))
        (claude-manager-events-test--with-env
          (let ((s (claude-manager-events-test--session 'working))
                (claude-manager-events-visible-function (lambda (_) nil)))
            (claude-manager-events-test--ask s "a1")
            (claude-manager-events-test--send s "Stop")
            (when visit
              (let ((claude-manager-events-visible-function (lambda (_) t)))
                (claude-manager-events-window-change)))
            (should (eq 'needs-permission (claude-manager-session-state s)))
            (should (eq state (claude-manager-events-test--state-after
                               s "SubagentStop" :agent-id "a1")))))))))

(ert-deftest claude-manager-events-visiting-a-waiting-session-mid-turn-changes-nothing ()
  "P15"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (claude-manager-test-run-timers)
      (should-not (claude-manager-events-test--new-timers))
      (let ((claude-manager-events-visible-function (lambda (_) t)))
        (claude-manager-events-window-change))
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should-not (claude-manager-events-test--new-timers))
      (should (eq 'working (claude-manager-events-test--state-after
                            s "SubagentStop" :agent-id "a1"))))))

(ert-deftest claude-manager-events-a-subagent-that-asked-and-ended-leaves-the-session-as-it-was ()
  "P16"
  (dolist (state '(done idle))
    (ert-info ((symbol-name state))
      (claude-manager-events-test--with-env
        (let ((s (claude-manager-events-test--session state)))
          (claude-manager-events-test--ask s "a1")
          (should (eq 'needs-permission (claude-manager-session-state s)))
          (should (eq state (claude-manager-events-test--state-after
                             s "SubagentStop" :agent-id "a1"))))))))

(ert-deftest claude-manager-events-work-after-a-finished-turn-is-shown-once-nobody-waits ()
  "P17"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (claude-manager-events-test--send s "Stop")
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after
                   s "PostToolUse" :agent-id "a2")))
      (should (eq 'working (claude-manager-events-test--state-after
                            s "SubagentStop" :agent-id "a1"))))))

(ert-deftest claude-manager-events-asking-twice-is-answered-once ()
  "P18"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (claude-manager-events-test--ask s "a1")
      (should (eq 'working (claude-manager-events-test--state-after
                            s "PostToolUse" :agent-id "a1"))))))

(ert-deftest claude-manager-events-answering-one-of-two-dialogs-changes-nothing-to-see ()
  "P19: PERMISSION is timed from the first one."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working))
          (calls 0))
      (claude-manager-test-set-clock 150.0)
      (claude-manager-events-test--ask s "a1")
      (claude-manager-test-set-clock 160.0)
      (claude-manager-events-test--ask s "a2")
      (claude-manager-test-run-timers)
      (should-not (claude-manager-events-test--new-timers))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (claude-manager-test-set-clock 170.0)
      (should (eq 'needs-permission
                  (claude-manager-events-test--state-after
                   s "PostToolUse" :agent-id "a1")))
      (should (= 150.0 (claude-manager-session-changed-at s)))
      (should (= 0 calls))
      (should-not (claude-manager-events-test--new-timers)))))

;;; The window size while a dialog waits (both changes together)

(ert-deftest claude-manager-events-a-permission-request-gives-the-session-its-window-size ()
  "X3: one event both asks for permission and reports the size."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-sized s "PermissionRequest" 1000000)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eql 1000000 (claude-manager-session-context-window s))))))

(ert-deftest claude-manager-events-an-invalid-window-size-does-not-lose-the-turn-that-ended ()
  "X4: the waiting subagent ending still gives DONE."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--ask s "a1")
      (claude-manager-test-deliver
       (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":\"%s\",\"event\":%s}\n"
               (claude-manager-session-id s)
               (claude-manager-events-test--sized-event "Stop" "\"x\"")))
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eq 'done (claude-manager-events-test--state-after
                         s "SubagentStop" :agent-id "a1"))))))

(ert-deftest claude-manager-events-a-new-conversation-clears-who-waits-and-keeps-the-window-size ()
  "X5"
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send-sized s "PreToolUse" 1000000)
      (claude-manager-events-test--ask s "a1")
      (claude-manager-events-test--send-sized
       s "UserPromptSubmit" nil
       (cons 'session_id claude-manager-events-test--new-id))
      (should (eq 'working (claude-manager-session-state s)))
      (should (eql 1000000 (claude-manager-session-context-window s))))))

;;; Pending background work (show-pending-background-work)

(defun claude-manager-events-test--counted-stop (name agents tasks)
  "JSON text of event NAME with the JSON texts AGENTS and TASKS as its numbers."
  (format (concat "{\"hook_event_name\":\"%s\",\"session_id\":\"%s\","
                  "\"pending_agents\":%s,\"pending_tasks\":%s}")
          name claude-manager-events-test--old-id agents tasks))

(defun claude-manager-events-test--decoded-counts (agents tasks)
  "Decode a Stop with the JSON texts AGENTS and TASKS as its numbers."
  (claude-manager-events-test--decoded-event
   (claude-manager-events-test--raw-envelope
    (claude-manager-events-test--counted-stop "Stop" agents tasks))))

(defun claude-manager-events-test--idle-prompt (session)
  "Send the notification that Claude Code has been idle for SESSION."
  (claude-manager-events-test--send session "Notification"
                                    :notification-type "idle_prompt"))

(defun claude-manager-events-test--should-have-no-mark (session)
  "Check that SESSION shows no pending task: the slot is nil or 0."
  (should (memql (claude-manager-session-pending-tasks session) '(nil 0))))

(ert-deftest claude-manager-events-decode-keeps-a-plausible-number-of-pending-work ()
  "B7: 0, 1 and 10000, for each of the two numbers."
  (dolist (n '(0 1 10000))
    (ert-info ((number-to-string n))
      (let ((ev (claude-manager-events-test--decoded-counts
                 (number-to-string n) "2")))
        (should (eql n (plist-get ev :pending-agents)))
        (should (eql 2 (plist-get ev :pending-tasks))))
      (let ((ev (claude-manager-events-test--decoded-counts
                 "2" (number-to-string n))))
        (should (eql 2 (plist-get ev :pending-agents)))
        (should (eql n (plist-get ev :pending-tasks)))))))

(ert-deftest claude-manager-events-decode-ignores-an-invalid-number-of-pending-work-and-keeps-the-event ()
  "B8: the invalid number counts as absent; the other one is kept."
  (dolist (bad '("-1" "10001" "100000000000000000000000000000" "1.5" "1.0"
                 "\"1\"" "true" "false" "null" "[]" "{}"))
    (ert-info ((format "pending_agents %s" bad))
      (let ((ev (claude-manager-events-test--decoded-counts bad "2")))
        (should (equal "Stop" (plist-get ev :name)))
        (should (plist-member ev :pending-agents))
        (should-not (plist-get ev :pending-agents))
        (should (eql 2 (plist-get ev :pending-tasks)))))
    (ert-info ((format "pending_tasks %s" bad))
      (let ((ev (claude-manager-events-test--decoded-counts "2" bad)))
        (should (equal "Stop" (plist-get ev :name)))
        (should (plist-member ev :pending-tasks))
        (should-not (plist-get ev :pending-tasks))
        (should (eql 2 (plist-get ev :pending-agents)))))))

(ert-deftest claude-manager-events-a-turn-ending-with-a-subagent-running-stays-working ()
  "B9: also when the user is looking; the time of the state does not change."
  (dolist (stop '("Stop" "StopFailure"))
    (dolist (visible '(nil t))
      (ert-info ((format "%s, visible: %s" stop visible))
        (claude-manager-events-test--with-env
          (let ((s (claude-manager-events-test--session 'working))
                (claude-manager-events-visible-function (lambda (_) visible)))
            (claude-manager-test-set-clock 200.0)
            (should (eq 'working (claude-manager-events-test--state-after
                                  s stop :pending-agents 1)))
            (should (= 1.0 (claude-manager-session-changed-at s)))))))))

(ert-deftest claude-manager-events-a-turn-with-a-subagent-is-done-only-when-claude-code-finishes ()
  "B11: the measured sequence, with `SubagentStop' of agents never started."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle))
          (claude-manager-events-visible-function (lambda (_) nil))
          (states nil))
      (dolist (event '(("UserPromptSubmit")
                       ("PreToolUse" :tool-name "Agent")
                       ("PostToolUse" :tool-name "Agent")
                       ("SubagentStart" :agent-id "a1")
                       ("Stop" :pending-agents 1 :pending-tasks 0)
                       ("PreToolUse" :tool-name "Bash" :agent-id "a1")
                       ("SubagentStop" :agent-id "x1"
                        :pending-agents 1 :pending-tasks 0)
                       ("PostToolUse" :tool-name "Bash" :agent-id "a1")
                       ("SubagentStop" :agent-id "a1"
                        :pending-agents 1 :pending-tasks 0)
                       ("UserPromptSubmit")
                       ("Stop" :pending-agents 0 :pending-tasks 0)
                       ("SubagentStop" :agent-id "x2"
                        :pending-agents 0 :pending-tasks 0)))
        (push (apply #'claude-manager-events-test--state-after s event) states))
      (should (equal (append (make-list 10 'working) '(done done))
                     (nreverse states))))))

(ert-deftest claude-manager-events-an-idle-claude-code-ends-the-turn-its-subagents-left-working ()
  "B12: DONE, or IDLE when the user is looking."
  (dolist (case '((nil done) (t idle)))
    (pcase-let ((`(,visible ,state) case))
      (ert-info ((format "visible: %s" visible))
        (claude-manager-events-test--with-env
          (let ((s (claude-manager-events-test--session 'working))
                (claude-manager-events-visible-function (lambda (_) visible)))
            (should (eq 'working (claude-manager-events-test--state-after
                                  s "Stop" :pending-agents 1)))
            (should (eq 'working (claude-manager-events-test--state-after
                                  s "SubagentStop" :agent-id "a1")))
            (claude-manager-events-test--idle-prompt s)
            (should (eq state (claude-manager-session-state s)))))))))

(ert-deftest claude-manager-events-an-idle-claude-code-changes-no-state-but-working ()
  "B13: guard."
  (dolist (visible '(nil t))
    (dolist (state '(done idle dead needs-permission))
      (ert-info ((format "%s, visible: %s" state visible))
        (claude-manager-events-test--with-env
          (let ((s (claude-manager-events-test--session
                    (if (eq state 'needs-permission) 'working state)))
                (claude-manager-events-visible-function (lambda (_) visible)))
            (when (eq state 'needs-permission)
              (claude-manager-test-set-clock 1.0)
              (claude-manager-events-test--ask s))
            (claude-manager-test-set-clock 200.0)
            (claude-manager-events-test--idle-prompt s)
            (should (eq state (claude-manager-session-state s)))
            (should (= 1.0 (claude-manager-session-changed-at s)))))))))

(ert-deftest claude-manager-events-every-end-of-turn-notifies-subscribers-once ()
  "B14: also without a change of state."
  (dolist (stop '("Stop" "StopFailure"))
    (dolist (case '((working working nil 1)
                    (done done nil nil)
                    (idle idle t nil)
                    (working done nil nil)))
      (pcase-let ((`(,from ,to ,visible ,agents) case))
        (ert-info ((format "%s from %s to %s" stop from to))
          (claude-manager-events-test--with-env
            (let ((s (claude-manager-events-test--session from))
                  (claude-manager-events-visible-function (lambda (_) visible))
                  (calls 0))
              (add-hook 'claude-manager-session-event-functions
                        (lambda (&rest _) (cl-incf calls)))
              (claude-manager-events-test--send s stop :pending-agents agents)
              (should (eq to (claude-manager-session-state s)))
              (should (= 1 calls)))))))))

(ert-deftest claude-manager-events-a-turn-that-reports-no-pending-work-ends-as-before ()
  "B18: without the numbers, or with invalid ones, DONE or IDLE and no mark."
  (dolist (numbers '(nil
                     (:pending-agents "1" :pending-tasks "1")
                     (:pending-agents -1 :pending-tasks -1)
                     (:pending-agents 1.5 :pending-tasks 10001)))
    (dolist (case '((nil done) (t idle)))
      (pcase-let ((`(,visible ,state) case))
        (ert-info ((format "numbers %S, visible: %s" numbers visible))
          (claude-manager-events-test--with-env
            (let ((s (claude-manager-events-test--session 'working))
                  (claude-manager-events-visible-function (lambda (_) visible)))
              (apply #'claude-manager-events-test--send s "Stop" numbers)
              (should (eq state (claude-manager-session-state s)))
              (claude-manager-events-test--should-have-no-mark s))))))))

(ert-deftest claude-manager-events-the-number-of-pending-tasks-stays-until-a-turn-replaces-it ()
  "B19: a Stop without the number, and a SubagentStop with one, keep it."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working))
          (claude-manager-events-visible-function (lambda (_) nil)))
      (claude-manager-events-test--send s "Stop" :pending-tasks 2)
      (should (eql 2 (claude-manager-session-pending-tasks s)))
      (claude-manager-events-test--send s "Stop")
      (should (eql 2 (claude-manager-session-pending-tasks s)))
      (claude-manager-events-test--send s "StopFailure" :pending-tasks 3)
      (should (eql 3 (claude-manager-session-pending-tasks s)))
      (claude-manager-events-test--send s "SubagentStop"
                                        :agent-id "a1" :pending-tasks 9)
      (should (eql 3 (claude-manager-session-pending-tasks s))))))

(ert-deftest claude-manager-events-the-end-of-the-process-clears-the-pending-tasks ()
  "B21: the resumed session starts without them."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "Stop" :pending-tasks 1)
      (should (eql 1 (claude-manager-session-pending-tasks s)))
      (claude-manager-events-apply s (list :name 'process-exit))
      (should-not (claude-manager-session-pending-tasks s))
      (claude-manager-events-apply s (list :name 'resume))
      (should-not (claude-manager-session-pending-tasks s)))))

(ert-deftest claude-manager-events-a-new-conversation-clears-the-pending-tasks ()
  "B21: unless the event that brings it reports its own."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "Stop" :pending-tasks 1)
      (should (eql 1 (claude-manager-session-pending-tasks s)))
      (claude-manager-events-test--send
       s "UserPromptSubmit" :session-id claude-manager-events-test--new-id)
      (should-not (claude-manager-session-pending-tasks s))))
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "Stop" :pending-tasks 1)
      (claude-manager-events-test--send
       s "Stop" :pending-tasks 2
       :session-id claude-manager-events-test--new-id)
      (should (eql 2 (claude-manager-session-pending-tasks s))))))

(ert-deftest claude-manager-events-a-late-stop-on-a-dead-session-leaves-no-pending-tasks ()
  "B22."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'dead)))
      (claude-manager-events-test--send s "Stop" :pending-tasks 1)
      (claude-manager-events-apply s (list :name 'resume))
      (should (eq 'idle (claude-manager-session-state s)))
      (should-not (claude-manager-session-pending-tasks s)))))

(ert-deftest claude-manager-events-a-new-number-of-pending-tasks-redraws-once ()
  "B23: the same number again redraws nothing."
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle))
          (claude-manager-events-visible-function (lambda (_) t))
          (redraws 0))
      (add-hook 'claude-manager-redraw-functions (lambda (&rest _) (cl-incf redraws)))
      (claude-manager-events-test--send s "Stop" :pending-tasks 1)
      (claude-manager-test-run-timers)
      (should (eq 'idle (claude-manager-session-state s)))
      (should (= 1 redraws))
      (claude-manager-events-test--send s "Stop" :pending-tasks 1)
      (claude-manager-test-run-timers)
      (should (= 1 redraws)))))

(provide 'claude-manager-events-test)
;;; claude-manager-events-test.el ends here
