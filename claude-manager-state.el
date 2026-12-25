;;; claude-manager-state.el --- Session state machine  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A pure transition function.  The resulting state depends only on the
;; event, from any live state (design D4), so a lost event is corrected by the
;; next one.  SessionEnd never changes the state: only the exit of the
;; process (`process-exit') marks a session dead.  States: `needs-permission', `done', `working', `idle', `dead'.
;;
;; An event is a plist whose `:name' is a hook event name (a string, with
;; optional `:notification-type', `:reason' and `:pending-agents', the
;; subagents still running when a turn ends) or one of the pseudo-events
;; `visit', `resume', `work-resumed' (the terminal title says Claude went back
;; to work) and `process-exit'.

;;; Code:

(defconst claude-manager-state-dialog-notifications
  '("permission_prompt" "elicitation_dialog" "elicitation_url_dialog")
  "Notification types that say a dialog is waiting for the user.")

(defun claude-manager-state-next (state event &optional visible)
  "Return the state after EVENT happens to a session in STATE.
VISIBLE non-nil means the session's buffer is in the selected window,
which makes the end of a turn go straight to `idle' instead of `done'.  A
turn ends with a Stop or StopFailure with no subagents still running, or
with the `idle_prompt' notification of a session still in `working'."
  (let ((name (plist-get event :name)))
    (cond
     ((eq state 'dead) (if (eq name 'resume) 'idle state))
     ((member name '("UserPromptSubmit" "PreToolUse" "PostToolUse"
                     "PostToolUseFailure" "ElicitationResult"))
      'working)
     ((member name '("PermissionRequest" "Elicitation")) 'needs-permission)
     ((equal name "Notification")
      (let ((type (plist-get event :notification-type)))
        (cond ((member type claude-manager-state-dialog-notifications)
               'needs-permission)
              ;; The way out if the subagents end and Claude does not resume.
              ((and (equal type "idle_prompt") (eq state 'working))
               (if visible 'idle 'done))
              (t state))))
     ((member name '("Stop" "StopFailure"))
      ;; Claude goes on by itself when its subagents end.
      (cond ((> (or (plist-get event :pending-agents) 0) 0) 'working)
            (visible 'idle)
            (t 'done)))
     ((equal name "Interrupt") 'idle)
     ((eq name 'work-resumed) (if (eq state 'needs-permission) 'working state))
     ((eq name 'process-exit) 'dead)
     ((eq name 'visit) (if (eq state 'done) 'idle state))
     (t state))))

(provide 'claude-manager-state)
;;; claude-manager-state.el ends here
