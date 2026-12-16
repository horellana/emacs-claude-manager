;;; claude-manager-events-test.el --- Tests for the hook event receiver  -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-model nil t)
(require 'claude-manager-host nil t)
(require 'claude-manager-events nil t)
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

(defun claude-manager-events-test--session (state &optional handle)
  "Register and return a session in STATE."
  (claude-manager-session-register
   (make-claude-manager-session
    :id (claude-manager-uuid) :claude-session-id "old-claude-id"
    :state state :changed-at 1.0 :handle handle)))

(defun claude-manager-events-test--b64 (string)
  (base64-encode-string (encode-coding-string string 'utf-8) t))

(defun claude-manager-events-test--send (session name &rest fields)
  "Send hook event NAME with FIELDS (alist-style plist of strings) for SESSION."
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
    (claude-manager-hook-receive
     (claude-manager-session-id session)
     (claude-manager-test-encode-payload alist))))

(defun claude-manager-events-test--send-fixture (session fixture &optional event-name extra)
  "Send FIXTURE for SESSION, optionally rewriting EVENT-NAME and merging EXTRA."
  (let ((alist (json-parse-string
                (claude-manager-test-fixture
                 fixture (claude-manager-session-claude-session-id session))
                :object-type 'alist)))
    (when event-name
      (setf (alist-get 'hook_event_name alist) event-name))
    (dolist (kv extra) (setf (alist-get (car kv) alist) (cdr kv)))
    (claude-manager-hook-receive (claude-manager-session-id session)
                                 (claude-manager-test-encode-payload alist))))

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
      (should (eq 'working (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-non-ascii-payload-is-decoded-as-utf-8 ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send-fixture
       s "user-prompt-submit" nil '((transcript_path . "/tmp/ñandú/日本.jsonl")))
      (should (eq 'working (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-claude-session-id-follows-the-payload ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (claude-manager-events-test--send s "UserPromptSubmit" :session-id "new-id-1")
      (should (equal "new-id-1" (claude-manager-session-claude-session-id s))))))

(ert-deftest claude-manager-events-session-end-for-clear-keeps-row-alive-and-next-event-updates-id ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SessionEnd" :reason "clear")
      (should (eq 'working (claude-manager-session-state s)))
      (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
      (claude-manager-events-test--send s "UserPromptSubmit"
                                        :session-id "after-clear-id")
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal "after-clear-id"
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

;;; Input validation (T27, T28)

(ert-deftest claude-manager-events-malformed-input-is-dropped-without-signaling ()
  (claude-manager-events-test--with-env
    (let* ((s (claude-manager-events-test--session 'idle))
           (calls 0)
           (b #'claude-manager-events-test--b64)
           (inputs (list "!!!not base64!!!"
                         (funcall b "this is not json")
                         (funcall b "{\"hook_event_name\":")
                         ""
                         (funcall b "[]")
                         (funcall b "[{\"hook_event_name\":\"Stop\",\"session_id\":\"x\"}]")
                         (funcall b "\"just a string\"")
                         (funcall b "42")
                         (funcall b "null")
                         (funcall b "{\"session_id\":\"x\"}")
                         (funcall b "{\"hook_event_name\":\"UserPromptSubmit\"}")
                         (funcall b "{\"hook_event_name\":7,\"session_id\":\"x\"}")
                         (funcall b "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":7}")
                         (funcall b "{\"hook_event_name\":null,\"session_id\":\"x\"}")
                         (funcall b "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":null}")
                         nil 42 'sym)))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (dolist (input inputs)
        (should-not (condition-case err
                        (claude-manager-hook-receive (claude-manager-session-id s) input)
                      (error (list 'signaled input err))))
        (should (eq 'idle (claude-manager-session-state s)))
        (should (= 1.0 (claude-manager-session-changed-at s)))
        (should (equal "old-claude-id" (claude-manager-session-claude-session-id s))))
      (should (= 0 calls)))))

(ert-deftest claude-manager-events-non-string-emacs-id-is-dropped-without-signaling ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (dolist (id (list nil 42 'sym "" (list "x")))
        (should-not (condition-case err
                        (claude-manager-hook-receive
                         id (claude-manager-test-fixture-encoded
                             "user-prompt-submit"))
                      (error (list 'signaled id err)))))
      (should (eq 'idle (claude-manager-session-state s))))))

(ert-deftest claude-manager-events-unknown-emacs-id-is-dropped-and-others-untouched ()
  (claude-manager-events-test--with-env
    (let ((a (claude-manager-events-test--session 'idle))
          (b (claude-manager-events-test--session 'done))
          (calls 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (should-not (claude-manager-hook-receive
                   "no-such-session"
                   (claude-manager-test-fixture-encoded "user-prompt-submit")))
      (should (eq 'idle (claude-manager-session-state a)))
      (should (eq 'done (claude-manager-session-state b)))
      (should (= 0 calls)))))

(ert-deftest claude-manager-events-receive-always-returns-nil ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'idle)))
      (should (null (claude-manager-events-test--send s "UserPromptSubmit")))
      (should (null (claude-manager-hook-receive "nope" "garbage"))))))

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
      (should (equal "old-claude-id" (claude-manager-session-claude-session-id s)))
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

;;; Event parsing: tool name and agent id

(ert-deftest claude-manager-events-parse-exposes-tool-name-and-agent-id ()
  (let ((ev (claude-manager-events--parse
             (claude-manager-events-test--b64
              "{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"x\",\"tool_name\":\"Bash\",\"agent_id\":\"a1\"}"))))
    (should (equal "PreToolUse" (plist-get ev :name)))
    (should (equal "x" (plist-get ev :session-id)))
    (should (equal "Bash" (plist-get ev :tool-name)))
    (should (equal "a1" (plist-get ev :agent-id)))))

(ert-deftest claude-manager-events-parse-ignores-non-string-tool-name-and-agent-id ()
  (dolist (value '("7" "{\"a\":1}" "[\"x\"]" "null" "true"))
    (ert-info (value)
      (let ((ev (claude-manager-events--parse
                 (claude-manager-events-test--b64
                  (format "{\"hook_event_name\":\"Stop\",\"session_id\":\"x\",\"tool_name\":%s,\"agent_id\":%s}"
                          value value)))))
        (should (equal "Stop" (plist-get ev :name)))
        (should (equal "x" (plist-get ev :session-id)))
        (should-not (plist-get ev :tool-name))
        (should-not (plist-get ev :agent-id))))))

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
          (claude-manager-hook-receive
           (claude-manager-session-id s)
           (claude-manager-events-test--b64
            (format "{\"hook_event_name\":\"%s\",\"session_id\":\"old-claude-id\",\"agent_id\":%s}"
                    name bad)))))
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
      (claude-manager-events-test--send s "Notification" :session-id "new-id")
      (should (equal "new-id" (claude-manager-session-claude-session-id s)))
      (should-not (claude-manager-session-subagents s)))))

(ert-deftest claude-manager-events-subagent-start-with-new-claude-id-keeps-only-the-new-agent ()
  (claude-manager-events-test--with-env
    (let ((s (claude-manager-events-test--session 'working)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "a1")
      (should (equal '("a1") (claude-manager-session-subagents s)))
      (claude-manager-events-test--send s "SubagentStart" :agent-id "b1"
                                        :session-id "new-id")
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
  "T198: hook-receive returns with no new process; due timers start exactly one (the resolve)."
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
                     collect (cons (claude-manager-session-id s)
                                   (claude-manager-test-fixture-encoded
                                    (nth (mod i (length fixtures)) fixtures)
                                    (claude-manager-session-claude-session-id s)))))
           (times nil))
      (dolist (p payloads)
        (let ((t0 (float-time)))
          (claude-manager-hook-receive (car p) (cdr p))
          (push (- (float-time) t0) times)))
      (let* ((sorted (sort times #'<))
             (n (length sorted))
             (p50 (nth (floor (* n 0.50)) sorted))
             (p99 (nth (floor (* n 0.99)) sorted))
             (mx (car (last sorted))))
        (message "hook-receive latency over %d events: p50=%.3f ms p99=%.3f ms max=%.3f ms"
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
                       collect (cons (claude-manager-session-id s)
                                     (claude-manager-test-encode-payload
                                      `((hook_event_name . ,name)
                                        (session_id . ,(claude-manager-session-claude-session-id s))
                                        ,@(and (equal name "SubagentStop") '((agent_id . "a1")))
                                        ,@(and (equal name "SessionEnd")
                                               '((reason . "prompt_input_exit"))))))))
             (times nil))
        (dolist (p payloads)
          (let ((t0 (float-time)))
            (claude-manager-hook-receive (car p) (cdr p))
            (push (- (float-time) t0) times)))
        (let* ((sorted (sort times #'<))
               (n (length sorted))
               (p50 (nth (floor (* n 0.50)) sorted))
               (p99 (nth (floor (* n 0.99)) sorted))
               (mx (car (last sorted))))
          (message "hook-receive latency with worktrees over %d events: p50=%.3f ms p99=%.3f ms max=%.3f ms"
                   n (* 1000 p50) (* 1000 p99) (* 1000 mx))
          (should (= 1000 n))
          (should (null (claude-manager-worktrees-test-calls)))
          (should (< p99 0.05)))))))

(provide 'claude-manager-events-test)
;;; claude-manager-events-test.el ends here
