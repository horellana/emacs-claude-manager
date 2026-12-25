;;; claude-manager-events.el --- Hook event receiver  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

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
(require 'claude-manager-hooks)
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
  "Update the tool, subagents and pending tasks of SESSION for EVENT.
Return non-nil if any changed.  A dead session ignores everything but its
process exit."
  (let ((name (plist-get event :name))
        (agent (plist-get event :agent-id))
        (tool (claude-manager-session-tool session))
        (agents (claude-manager-session-subagents session))
        (tasks (claude-manager-session-pending-tasks session)))
    (when (or (eq name 'process-exit)
              (not (eq (claude-manager-session-state session) 'dead)))
      (when (or (eq name 'process-exit) (plist-get event :claude-id-changed))
        (setq agents nil
              tasks nil))
      ;; A SubagentStop carries the number too, but it is not the turn's end.
      (when-let* (((member name '("Stop" "StopFailure")))
                  (n (plist-get event :pending-tasks)))
        (setq tasks (and (> n 0) n)))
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
                   (equal agents (claude-manager-session-subagents session))
                   (eql tasks (claude-manager-session-pending-tasks session)))
        (setf (claude-manager-session-tool session) tool
              (claude-manager-session-subagents session) agents
              (claude-manager-session-pending-tasks session) tasks)
        t))))

(defun claude-manager-events--next (session event visible)
  "Return the state of SESSION after EVENT, keeping track of who is asking.
The session stays in `needs-permission' while anybody is; behind that, its
state follows `claude-manager-state-next' (VISIBLE as there)."
  (let* ((name (plist-get event :name))
         (agent (plist-get event :agent-id))
         ;; A form does not say who opened it, so it is not taken for one of
         ;; the main conversation, whose turn may end before the answer.
         (asker (cond (agent)
                      ((member name '("Elicitation" "ElicitationResult")) 'form)
                      (t 'main)))
         (old (claude-manager-session-state session))
         (waiting (eq old 'needs-permission))
         (askers (and waiting
                      (not (plist-get event :claude-id-changed))
                      (or (claude-manager-session-askers session) '(unknown))))
         (behind (or (and waiting (claude-manager-session-behind session)) old))
         (next
          (cond
           ((eq old 'dead) (claude-manager-state-next old event))
           ((eq name 'work-resumed)
            (setq askers nil)
            (claude-manager-state-next old event))
           ((member name '("PermissionRequest" "Elicitation"))
            (cl-pushnew asker askers :test #'equal)
            'needs-permission)
           ;; The notification does not say who asks.
           ((and (equal name "Notification")
                 (member (plist-get event :notification-type)
                         claude-manager-state-dialog-notifications))
            (setq askers (or askers '(unknown)))
            'needs-permission)
           (t
            (pcase name
              ((or "Interrupt" 'process-exit 'resume) (setq askers nil))
              ;; While the title says idle a dialog is still open, and the
              ;; tool may be another one; the change of the mark tells.
              ((or "PreToolUse" "PostToolUse" "PostToolUseFailure"
                   "ElicitationResult")
               (unless (claude-manager-session-title-idle session)
                 (setq askers (remove 'unknown (remove asker askers)))))
              ((or "Stop" "StopFailure" "UserPromptSubmit")
               (setq askers (remq 'unknown (remq 'main askers))))
              ("SubagentStop" (setq askers (remove agent askers))))
            (setq behind (claude-manager-state-next behind event visible))
            (if askers 'needs-permission behind)))))
    (setf (claude-manager-session-askers session) askers
          (claude-manager-session-behind session) behind)
    next))

(defun claude-manager-events-apply (session event)
  "Apply EVENT (a plist, see `claude-manager-state') to SESSION.
On a real state change, stamp it, notify subscribers and schedule a redraw.
An EVENT with a non-nil `:claude-id-changed' notifies subscribers even
without a state change, as does any Stop or StopFailure.  A change of tool,
subagents or pending tasks only redraws.  A window size of the main
conversation is kept without notifying or redrawing."
  (let* ((old (claude-manager-session-state session))
         (visible
          (and (or (member (plist-get event :name) '("Stop" "StopFailure"))
                   (equal (plist-get event :notification-type) "idle_prompt"))
               (funcall claude-manager-events-visible-function session)))
         (new (claude-manager-events--next session event visible))
         (tracked (claude-manager-events--track session event)))
    ;; A subagent may run on a model with another window.
    (when-let* ((size (plist-get event :context-window-size)))
      (unless (or (plist-get event :agent-id)
                  (equal (plist-get event :name) "SubagentStop"))
        (setf (claude-manager-session-context-window session) size)))
    (unless (eq old new)
      (setf (claude-manager-session-state session) new
            (claude-manager-session-changed-at session) (claude-manager-now)))
    (when (member (plist-get event :name) '("Stop" "SubagentStop" "SessionEnd"))
      (claude-manager-worktrees-note-event session))
    (when (or (not (eq old new)) (plist-get event :claude-id-changed)
              ;; The turn ended all the same: its transcript is to be read.
              (member (plist-get event :name) '("Stop" "StopFailure")))
      (run-hook-wrapped 'claude-manager-session-event-functions
                        (lambda (fn)
                          (ignore-errors (funcall fn session event))
                          nil)))
    (when (or tracked (not (eq old new)))
      (claude-manager-events-schedule-redraw))))

(defconst claude-manager-events--max-line 16384
  "Most UTF-8 bytes of a channel line, its trailing newline included.")

(defconst claude-manager-events--max-text 4096
  "Most characters of an optional text field of an event.")

(defconst claude-manager-events--uuid-regexp
  "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{12\\}\\'"
  "Shape of an Emacs-side or Claude session id.")

(defconst claude-manager-events--nonce-regexp "\\`[0-9a-f]\\{8\\}\\'"
  "Shape of the nonce of a password request.")

(defun claude-manager-events--uuid-p (value)
  "Return non-nil if VALUE is a lowercase UUID string."
  (and (stringp value)
       (let ((case-fold-search nil))
         (string-match-p claude-manager-events--uuid-regexp value))))

(defun claude-manager-events--keys-p (table keys)
  "Return non-nil if hash TABLE has exactly the string KEYS."
  (and (hash-table-p table)
       (= (hash-table-count table) (length keys))
       (cl-every (lambda (key) (not (eq 'absent (gethash key table 'absent))))
                 keys)))

(defun claude-manager-events--optional-text (table key)
  "Return (TEXT) for optional string KEY of TABLE, or nil if it is invalid.
TEXT is nil when the key is absent or null."
  (let ((value (gethash key table nil)))
    (cond ((or (null value) (eq value :null)) (list nil))
          ((and (stringp value)
                (<= (length value) claude-manager-events--max-text))
           (list value)))))

(defun claude-manager-events--transcript-path (path)
  "Return PATH if it can name a transcript, else nil.
It must be an absolute, single-line path ending in `.jsonl'."
  (and path
       (let ((case-fold-search nil))
         (string-match-p "\\`/.*\\.jsonl\\'" path))
       path))

(defconst claude-manager-events--max-window 100000000
  "Largest context window size, in tokens, taken as plausible.")

(defun claude-manager-events--window-size (value)
  "Return VALUE if it can be a context window size, else nil."
  (and (integerp value)
       (<= 1 value claude-manager-events--max-window)
       value))

(defconst claude-manager-events--max-pending 10000
  "Largest number of pieces of background work taken as plausible.")

(defun claude-manager-events--pending-count (value)
  "Return VALUE if it can be a number of pieces of background work, else nil."
  (and (integerp value)
       (<= 0 value claude-manager-events--max-pending)
       value))

(defun claude-manager-events--decode-event (table)
  "Return the event plist of the hash TABLE of a message, or nil if invalid."
  (when (hash-table-p table)
    (let ((name (gethash "hook_event_name" table))
          (sid (gethash "session_id" table))
          (type (claude-manager-events--optional-text table "notification_type"))
          (reason (claude-manager-events--optional-text table "reason"))
          (path (claude-manager-events--optional-text table "transcript_path"))
          (tool (claude-manager-events--optional-text table "tool_name"))
          (agent (claude-manager-events--optional-text table "agent_id")))
      (and (stringp name)
           (member name claude-manager-hooks--events)
           (claude-manager-events--uuid-p sid)
           type reason path tool agent
           (list :name name :session-id sid
                 :notification-type (car type) :reason (car reason)
                 :transcript-path
                 (claude-manager-events--transcript-path (car path))
                 :tool-name (car tool)
                 :agent-id (car agent)
                 :context-window-size
                 (claude-manager-events--window-size
                  (gethash "context_window_size" table))
                 :pending-agents
                 (claude-manager-events--pending-count
                  (gethash "pending_agents" table))
                 :pending-tasks
                 (claude-manager-events--pending-count
                  (gethash "pending_tasks" table)))))))

(defun claude-manager-events-decode (line)
  "Decode and validate LINE, a message of the private event channel.
Return nil for anything invalid, else (:op event :emacs-id ID :event PLIST)
or (:op password :nonce NONCE).  LINE may end in a newline, which counts for
the limit of `claude-manager-events--max-line' bytes.  Pure and never
signals; JSON keys stay strings, so outside input interns no symbol."
  (ignore-errors
    (when (and (stringp line)
               (<= (+ (string-bytes (encode-coding-string line 'utf-8))
                      (if (string-suffix-p "\n" line) 0 1))
                   claude-manager-events--max-line))
      (let ((msg (json-parse-string line :object-type 'hash-table)))
        (when (and (hash-table-p msg) (eql (gethash "v" msg) 1))
          (pcase (gethash "op" msg)
            ("event"
             (let ((id (gethash "emacs_id" msg))
                   (event (gethash "event" msg)))
               (and (claude-manager-events--keys-p
                     msg '("v" "op" "emacs_id" "event"))
                    (claude-manager-events--uuid-p id)
                    (let ((plist (claude-manager-events--decode-event event)))
                      (and plist (list :op 'event :emacs-id id :event plist))))))
            ("password"
             (let ((nonce (gethash "nonce" msg)))
               (and (claude-manager-events--keys-p msg '("v" "op" "nonce"))
                    (stringp nonce)
                    (let ((case-fold-search nil))
                      (string-match-p claude-manager-events--nonce-regexp nonce))
                    (list :op 'password :nonce nonce))))))))))

(defun claude-manager-events-receive (emacs-id event)
  "Apply the decoded EVENT plist to the session with Emacs-side EMACS-ID.
Unknown sessions and invalid input are dropped.  Never signals; return nil."
  (ignore-errors
    (let ((session (and (stringp emacs-id) (claude-manager-session-get emacs-id))))
      (when (and session (consp event)
                 (stringp (plist-get event :name))
                 (stringp (plist-get event :session-id)))
        (unless (equal (claude-manager-session-claude-session-id session)
                       (plist-get event :session-id))
          (setf (claude-manager-session-claude-session-id session)
                (plist-get event :session-id)
                event (plist-put (copy-sequence event) :claude-id-changed t)))
        (claude-manager-events-apply session event))))
  nil)

(defun claude-manager-events-window-change (&optional _window-or-frame)
  "Mark visited `done' sessions as `idle'.
For `window-buffer-change-functions' and `window-selection-change-functions'."
  (ignore-errors
    (dolist (session (claude-manager-sessions))
      (when (and (memq (claude-manager-session-state session)
                       '(done needs-permission))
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
