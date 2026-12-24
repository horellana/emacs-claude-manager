;;; claude-manager-state-test.el --- Tests for the session state machine  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-state nil t)

(defconst claude-manager-state-test--live '(needs-permission done working idle))
(defconst claude-manager-state-test--all
  '(needs-permission done working idle dead))

(defun claude-manager-state-test--hook (name &rest plist)
  "Event plist for hook event NAME with extra PLIST."
  (append (list :name name) plist))

(defun claude-manager-state-test--pseudo (sym)
  "Event plist for pseudo-event SYM."
  (list :name sym))

(defun claude-manager-state-test--next (state event &optional visible)
  (claude-manager-state-next state event visible))

;;; Individual transitions

(ert-deftest claude-manager-state-prompt-submit-makes-idle-session-work ()
  (should (eq 'working (claude-manager-state-test--next
                        'idle (claude-manager-state-test--hook "UserPromptSubmit")))))

(ert-deftest claude-manager-state-tool-events-make-session-work ()
  (dolist (name '("PreToolUse" "PostToolUse" "PostToolUseFailure"))
    (dolist (state claude-manager-state-test--live)
      (should (eq 'working (claude-manager-state-test--next
                            state (claude-manager-state-test--hook name)))))))

(ert-deftest claude-manager-state-approved-permission-returns-to-working ()
  (should (eq 'working (claude-manager-state-test--next
                        'needs-permission
                        (claude-manager-state-test--hook "PostToolUse")))))

(ert-deftest claude-manager-state-permission-request-needs-permission ()
  (should (eq 'needs-permission
              (claude-manager-state-test--next
               'working (claude-manager-state-test--hook "PermissionRequest")))))

(ert-deftest claude-manager-state-permission-notification-needs-permission ()
  (let ((ev (claude-manager-state-test--hook
             "Notification" :notification-type "permission_prompt")))
    (should (eq 'needs-permission (claude-manager-state-test--next 'working ev)))
    (should (eq 'needs-permission
                (claude-manager-state-test--next 'needs-permission ev)))))

(ert-deftest claude-manager-state-other-notifications-change-nothing ()
  (dolist (ev (list (claude-manager-state-test--hook
                     "Notification" :notification-type "something_new")
                    (claude-manager-state-test--hook "Notification")))
    (dolist (state claude-manager-state-test--all)
      (should (eq state (claude-manager-state-test--next state ev))))))

(ert-deftest claude-manager-state-denied-permission-interrupt-goes-idle ()
  (should (eq 'idle (claude-manager-state-test--next
                     'needs-permission
                     (claude-manager-state-test--hook
                      "Interrupt" :reason "permission_denied")))))

(ert-deftest claude-manager-state-interrupt-goes-idle-whatever-the-reason ()
  (dolist (reason '("stop" "some_unknown_reason" nil))
    (should (eq 'idle (claude-manager-state-test--next
                       'working
                       (claude-manager-state-test--hook "Interrupt" :reason reason))))))

(ert-deftest claude-manager-state-stop-and-stop-failure-mean-done ()
  (dolist (name '("Stop" "StopFailure"))
    (should (eq 'done (claude-manager-state-test--next
                       'working (claude-manager-state-test--hook name))))))

(ert-deftest claude-manager-state-stop-while-visible-goes-straight-to-idle ()
  (dolist (name '("Stop" "StopFailure"))
    (should (eq 'idle (claude-manager-state-test--next
                       'working (claude-manager-state-test--hook name) t)))))

(ert-deftest claude-manager-state-visit-only-affects-done-sessions ()
  (let ((ev (claude-manager-state-test--pseudo 'visit)))
    (should (eq 'idle (claude-manager-state-test--next 'done ev)))
    (dolist (state '(needs-permission working idle dead))
      (should (eq state (claude-manager-state-test--next state ev))))))

(ert-deftest claude-manager-state-session-end-never-changes-a-live-state ()
  (dolist (reason '("prompt_input_exit" "clear" "resume" "logout" "other" "zzz" nil))
    (dolist (state claude-manager-state-test--live)
      (ert-info ((format "%s %S" state reason))
        (should (eq state (claude-manager-state-test--next
                           state (claude-manager-state-test--hook
                                  "SessionEnd" :reason reason))))))))

(ert-deftest claude-manager-state-process-exit-kills-every-live-state ()
  (dolist (state claude-manager-state-test--live)
    (should (eq 'dead (claude-manager-state-test--next
                       state (claude-manager-state-test--pseudo 'process-exit))))))

(ert-deftest claude-manager-state-session-end-for-clear-keeps-the-state ()
  (dolist (state claude-manager-state-test--live)
    (should (eq state (claude-manager-state-test--next
                       state (claude-manager-state-test--hook
                              "SessionEnd" :reason "clear"))))))

(ert-deftest claude-manager-state-dead-session-ignores-everything-but-resume ()
  (dolist (ev (list (claude-manager-state-test--hook "UserPromptSubmit")
                    (claude-manager-state-test--hook "PreToolUse")
                    (claude-manager-state-test--hook "PermissionRequest")
                    (claude-manager-state-test--hook "Stop")
                    (claude-manager-state-test--hook "Interrupt" :reason "stop")
                    (claude-manager-state-test--hook "SessionEnd")
                    (claude-manager-state-test--pseudo 'visit)
                    (claude-manager-state-test--pseudo 'process-exit)))
    (should (eq 'dead (claude-manager-state-test--next 'dead ev)))
    (should (eq 'dead (claude-manager-state-test--next 'dead ev t)))))

(ert-deftest claude-manager-state-resume-revives-only-dead-sessions ()
  (let ((ev (claude-manager-state-test--pseudo 'resume)))
    (should (eq 'idle (claude-manager-state-test--next 'dead ev)))
    (dolist (state claude-manager-state-test--live)
      (should (eq state (claude-manager-state-test--next state ev))))))

(ert-deftest claude-manager-state-unknown-events-change-nothing ()
  (dolist (name '("SessionStart" "SubagentStop" "SomethingInvented" ""))
    (dolist (state claude-manager-state-test--all)
      (should (eq state (claude-manager-state-test--next
                         state (claude-manager-state-test--hook name)))))))

;;; Full table

(ert-deftest claude-manager-state-full-transition-table ()
  (let* ((h #'claude-manager-state-test--hook)
         (p #'claude-manager-state-test--pseudo)
         ;; (LABEL EVENT . RESULTS) with RESULTS for
         ;; needs-permission done working idle dead.
         (table
          `(("UserPromptSubmit" ,(funcall h "UserPromptSubmit")
             working working working working dead)
            ("PreToolUse" ,(funcall h "PreToolUse")
             working working working working dead)
            ("PostToolUse" ,(funcall h "PostToolUse")
             working working working working dead)
            ("PostToolUseFailure" ,(funcall h "PostToolUseFailure")
             working working working working dead)
            ("PermissionRequest" ,(funcall h "PermissionRequest")
             needs-permission needs-permission needs-permission needs-permission dead)
            ("Notification permission_prompt"
             ,(funcall h "Notification" :notification-type "permission_prompt")
             needs-permission needs-permission needs-permission needs-permission dead)
            ("Notification idle_prompt"
             ,(funcall h "Notification" :notification-type "idle_prompt")
             needs-permission done done idle dead)
            ("Notification no type" ,(funcall h "Notification")
             needs-permission done working idle dead)
            ("Stop" ,(funcall h "Stop") done done done done dead)
            ("StopFailure" ,(funcall h "StopFailure") done done done done dead)
            ("Stop with agents" ,(funcall h "Stop" :pending-agents 1)
             working working working working dead)
            ("StopFailure with agents" ,(funcall h "StopFailure" :pending-agents 1)
             working working working working dead)
            ("Stop with no agents" ,(funcall h "Stop" :pending-agents 0)
             done done done done dead)
            ("StopFailure with no agents"
             ,(funcall h "StopFailure" :pending-agents 0)
             done done done done dead)
            ("Stop with tasks only" ,(funcall h "Stop" :pending-tasks 1)
             done done done done dead)
            ("StopFailure with tasks only"
             ,(funcall h "StopFailure" :pending-tasks 1)
             done done done done dead)
            ("Interrupt permission_denied"
             ,(funcall h "Interrupt" :reason "permission_denied")
             idle idle idle idle dead)
            ("Interrupt stop" ,(funcall h "Interrupt" :reason "stop")
             idle idle idle idle dead)
            ("Interrupt unknown" ,(funcall h "Interrupt" :reason "zzz")
             idle idle idle idle dead)
            ("SessionEnd exit" ,(funcall h "SessionEnd" :reason "prompt_input_exit")
             needs-permission done working idle dead)
            ("SessionEnd clear" ,(funcall h "SessionEnd" :reason "clear")
             needs-permission done working idle dead)
            ("SessionEnd resume" ,(funcall h "SessionEnd" :reason "resume")
             needs-permission done working idle dead)
            ("SessionEnd no reason" ,(funcall h "SessionEnd")
             needs-permission done working idle dead)
            ("visit" ,(funcall p 'visit)
             needs-permission idle working idle dead)
            ("process-exit" ,(funcall p 'process-exit)
             dead dead dead dead dead)
            ("resume" ,(funcall p 'resume)
             needs-permission done working idle idle)
            ("SessionStart" ,(funcall h "SessionStart")
             needs-permission done working idle dead)
            ("SubagentStop" ,(funcall h "SubagentStop")
             needs-permission done working idle dead)
            ("invented" ,(funcall h "Invented")
             needs-permission done working idle dead)
            ("Elicitation" ,(funcall h "Elicitation")
             needs-permission needs-permission needs-permission needs-permission dead)
            ("Notification elicitation_dialog"
             ,(funcall h "Notification" :notification-type "elicitation_dialog")
             needs-permission needs-permission needs-permission needs-permission dead)
            ("Notification elicitation_url_dialog"
             ,(funcall h "Notification" :notification-type "elicitation_url_dialog")
             needs-permission needs-permission needs-permission needs-permission dead)
            ("ElicitationResult" ,(funcall h "ElicitationResult")
             working working working working dead)
            ("Notification elicitation_response"
             ,(funcall h "Notification" :notification-type "elicitation_response")
             needs-permission done working idle dead)
            ("Notification elicitation_complete"
             ,(funcall h "Notification" :notification-type "elicitation_complete")
             needs-permission done working idle dead))))
    (dolist (row table)
      (cl-loop for state in claude-manager-state-test--all
               for expected in (cddr row)
               do (should (equal (list (car row) state expected)
                                 (list (car row) state
                                       (claude-manager-state-test--next
                                        state (cadr row)))))))))

(ert-deftest claude-manager-state-visibility-only-matters-for-stop-events ()
  (dolist (ev (list (claude-manager-state-test--hook "UserPromptSubmit")
                    (claude-manager-state-test--hook "PermissionRequest")
                    (claude-manager-state-test--hook "SessionEnd" :reason "x")))
    (dolist (state claude-manager-state-test--all)
      (should (eq (claude-manager-state-test--next state ev nil)
                  (claude-manager-state-test--next state ev t))))))

(ert-deftest claude-manager-state-next-is-pure ()
  (let ((ev (claude-manager-state-test--hook "Stop" :reason "x")))
    (let ((copy (copy-sequence ev)))
      (claude-manager-state-next 'working ev nil)
      (should (equal copy ev)))))

(ert-deftest claude-manager-state-subagent-events-never-change-the-state ()
  (dolist (name '("SubagentStart" "SubagentStop"))
    (dolist (state claude-manager-state-test--all)
      (should (eq state (claude-manager-state-test--next
                         state (claude-manager-state-test--hook
                                name :agent-id "a1")))))))

(provide 'claude-manager-state-test)
;;; claude-manager-state-test.el ends here
