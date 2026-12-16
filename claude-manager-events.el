;;; claude-manager-events.el --- Hook event receiver  -*- lexical-binding: t; -*-

;;; Commentary:

;; Entry point of the hook channel (design D5).  The receiver validates the
;; payload, updates the session in memory and schedules one coalesced redraw.
;; It does no I/O and never redraws inside the hook.  The end of a turn, of a
;; subagent or of a session only marks the repo of the worktrees column.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'claude-manager-state)
(require 'claude-manager-worktrees)

(defun claude-manager-events--default-visible (session)
  "Return non-nil if SESSION's buffer is in the selected window."
  (let ((handle (claude-manager-session-handle session)))
    (and handle
         (eq (claude-manager-host-buffer handle)
             (window-buffer (selected-window))))))

(defvar claude-manager-events-visible-function
  #'claude-manager-events--default-visible
  "Function of a session returning non-nil if the user is looking at it.")

(defvar claude-manager-events--redraw-timer nil
  "The pending redraw timer, or nil.")

(defun claude-manager-events--redraw ()
  "Run `claude-manager-redraw-functions', containing subscriber errors."
  (setq claude-manager-events--redraw-timer nil)
  (run-hook-wrapped 'claude-manager-redraw-functions
                    (lambda (fn) (ignore-errors (funcall fn)) nil)))

(defun claude-manager-events-schedule-redraw ()
  "Schedule one redraw; do nothing if one is already pending."
  (unless (and claude-manager-events--redraw-timer
               (claude-manager-timer-pending-p claude-manager-events--redraw-timer))
    (setq claude-manager-events--redraw-timer
          (claude-manager-run-at 0 #'claude-manager-events--redraw))))

(defun claude-manager-events--track (session event)
  "Update the tool and subagents of SESSION for EVENT.
Return non-nil if either changed.  A dead session ignores everything but its
process exit."
  (let ((name (plist-get event :name))
        (agent (plist-get event :agent-id))
        (tool (claude-manager-session-tool session))
        (agents (claude-manager-session-subagents session)))
    (when (or (eq name 'process-exit)
              (not (eq (claude-manager-session-state session) 'dead)))
      (when (or (eq name 'process-exit) (plist-get event :claude-id-changed))
        (setq agents nil))
      (cond
       ((member name '("UserPromptSubmit" "Stop" "StopFailure" "Interrupt"
                       "SessionEnd" process-exit))
        (setq tool nil))
       ((member name '("PreToolUse" "PermissionRequest"))
        (setq tool (or (plist-get event :tool-name) tool)))
       ((and (equal name "SubagentStart") agent)
        (setq agents (cl-adjoin agent agents :test #'equal)))
       ((and (equal name "SubagentStop") agent)
        (setq agents (remove agent agents))))
      (unless (and (equal tool (claude-manager-session-tool session))
                   (equal agents (claude-manager-session-subagents session)))
        (setf (claude-manager-session-tool session) tool
              (claude-manager-session-subagents session) agents)
        t))))

(defun claude-manager-events-apply (session event)
  "Apply EVENT (a plist, see `claude-manager-state') to SESSION.
On a real state change, stamp it, notify subscribers and schedule a redraw.
An EVENT with a non-nil `:claude-id-changed' notifies subscribers even
without a state change.  A change of tool or subagents only redraws."
  (let* ((old (claude-manager-session-state session))
         (visible (and (member (plist-get event :name) '("Stop" "StopFailure"))
                       (funcall claude-manager-events-visible-function session)))
         (new (claude-manager-state-next old event visible))
         (tracked (claude-manager-events--track session event)))
    (unless (eq old new)
      (setf (claude-manager-session-state session) new
            (claude-manager-session-changed-at session) (claude-manager-now)))
    (when (member (plist-get event :name) '("Stop" "SubagentStop" "SessionEnd"))
      (claude-manager-worktrees-note-event session))
    (when (or (not (eq old new)) (plist-get event :claude-id-changed))
      (run-hook-wrapped 'claude-manager-session-event-functions
                        (lambda (fn)
                          (ignore-errors (funcall fn session event))
                          nil)))
    (when (or tracked (not (eq old new)))
      (claude-manager-events-schedule-redraw))))

(defun claude-manager-events--parse (base64)
  "Decode BASE64 into an event plist with the Claude session id, or nil.
Return nil for anything but a JSON object whose `hook_event_name' and
`session_id' are strings."
  (let* ((obj (json-parse-string
               (decode-coding-string (base64-decode-string base64) 'utf-8)
               :object-type 'alist))
         (name (alist-get 'hook_event_name obj))
         (sid (alist-get 'session_id obj))
         (type (alist-get 'notification_type obj))
         (reason (alist-get 'reason obj))
         (path (alist-get 'transcript_path obj))
         (tool (alist-get 'tool_name obj))
         (agent (alist-get 'agent_id obj)))
    (and (stringp name) (stringp sid)
         (list :name name :session-id sid
               :notification-type (and (stringp type) type)
               :reason (and (stringp reason) reason)
               :transcript-path (and (stringp path) path)
               :tool-name (and (stringp tool) tool)
               :agent-id (and (stringp agent) agent)))))

(defun claude-manager-hook-receive (id base64)
  "Handle a hook event for the session with Emacs-side ID.
BASE64 is the base64 of the UTF-8 JSON payload.  Invalid input is
dropped.  Never signals; always return nil."
  (ignore-errors
    (let ((session (and (stringp id) (claude-manager-session-get id)))
          (event (and (stringp base64) (claude-manager-events--parse base64))))
      (when (and session event)
        (unless (equal (claude-manager-session-claude-session-id session)
                       (plist-get event :session-id))
          (setf (claude-manager-session-claude-session-id session)
                (plist-get event :session-id)
                event (plist-put event :claude-id-changed t)))
        (claude-manager-events-apply session event))))
  nil)

(defun claude-manager-events-window-change (&optional _window-or-frame)
  "Mark visited `done' sessions as `idle'.
For `window-buffer-change-functions' and `window-selection-change-functions'."
  (ignore-errors
    (dolist (session (claude-manager-sessions))
      (when (and (eq (claude-manager-session-state session) 'done)
                 (funcall claude-manager-events-visible-function session))
        (claude-manager-events-apply session (list :name 'visit))))))

(defun claude-manager-events-install ()
  "Watch window changes to detect visits to `done' sessions."
  (add-hook 'window-buffer-change-functions #'claude-manager-events-window-change)
  (add-hook 'window-selection-change-functions #'claude-manager-events-window-change))

(defun claude-manager-events-uninstall ()
  "Stop watching window changes."
  (remove-hook 'window-buffer-change-functions #'claude-manager-events-window-change)
  (remove-hook 'window-selection-change-functions #'claude-manager-events-window-change))

(provide 'claude-manager-events)
;;; claude-manager-events.el ends here
