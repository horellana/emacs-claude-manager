;;; claude-manager-commands.el --- Panel commands  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The interactive entry point, the commands bound in the panel and the
;; transient menu.  Each command that needs a session takes the id of the row
;; under point before it asks anything, so redraws while the user answers
;; cannot change its target.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'transient)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'claude-manager-naming)
(require 'claude-manager-panel)
(require 'claude-manager-worktrees)
(require 'claude-manager-core)

(defun claude-manager--read-directory ()
  "Ask for the directory where the new session starts.
Completion never opens a remote connection (`non-essential'): a TRAMP name
such as /ssh:HOST:PATH is only typed here, and whether it exists is checked
by `claude-manager-create' (locally, or by the remote preflight)."
  (let ((non-essential t))
    (read-directory-name "Claude session directory: " nil nil nil)))

(defun claude-manager--read-name (session)
  "Ask for a new manual name for SESSION; empty clears it."
  (read-string "Session name (empty for automatic): "
               (claude-manager-session-name session)))

(defun claude-manager--read-tags (session)
  "Ask for the new list of tags of SESSION."
  (split-string
   (read-string "Tags (separated by spaces): "
                (string-join (claude-manager-session-tags session) " "))
   " " t))

(defun claude-manager--confirm (prompt)
  "Return non-nil if the user answers yes to PROMPT."
  (y-or-n-p prompt))

(defun claude-manager--row-id ()
  "Return the id of the session on the current line, or signal `user-error'."
  (or (tabulated-list-get-id) (user-error "No session on this line")))

(defun claude-manager--row-session ()
  "Return the session on the current line, or signal `user-error'."
  (claude-manager-core--session (claude-manager--row-id)))

(defun claude-manager--terminal (session)
  "Return the live terminal buffer of SESSION, or nil."
  (when-let* ((handle (claude-manager-session-handle session)))
    (claude-manager-host-buffer handle)))

;;;###autoload
(defun claude-manager ()
  "Open the panel of Claude Code sessions."
  (interactive)
  (claude-manager-startup)
  (pop-to-buffer-same-window (claude-manager-panel-open)))

(defun claude-manager-refresh ()
  "Redraw the panel and recompute the worktrees of the live sessions."
  (interactive)
  (claude-manager-worktrees-refresh)
  (claude-manager-panel-refresh))

(defun claude-manager-visit ()
  "Show the terminal buffer of the session on this line, also a dead one."
  (interactive)
  (let ((buffer (when-let* ((handle (claude-manager-session-handle
                                     (claude-manager--row-session))))
                  (claude-manager-host-last-buffer handle))))
    (unless buffer
      (user-error "Session is dead; resume it with R"))
    (switch-to-buffer buffer)))

(defvar claude-manager--visited-waiting nil
  "Waiting sessions already shown by `claude-manager-next-waiting'.
A list of (ID . CHANGED-AT), so a session that changes state is new again.")

(defun claude-manager--waiting-key (session)
  "Return what identifies SESSION in its present state."
  (cons (claude-manager-session-id session)
        (claude-manager-session-changed-at session)))

(defun claude-manager--waiting-sessions ()
  "Return the sessions that need the user, in the order of the panel."
  (seq-filter (lambda (session)
                (memq (claude-manager-session-attention-state session)
                      '(needs-permission done)))
              (claude-manager-panel-sort (claude-manager-sessions))))

(defun claude-manager--current-p (session)
  "Return non-nil if the user is on SESSION: its row or its terminal."
  (if (derived-mode-p 'claude-manager-panel-mode)
      (equal (claude-manager-session-id session) (tabulated-list-get-id))
    (eq (current-buffer) (claude-manager--terminal session))))

(defun claude-manager--show-row (id)
  "Show the panel in the selected window, with point on the row of ID."
  (pop-to-buffer-same-window (claude-manager-panel-open))
  (goto-char (point-min))
  (while (not (or (eobp) (equal id (tabulated-list-get-id))))
    (forward-line 1)))

;;;###autoload
(defun claude-manager-next-waiting ()
  "Visit the next session that needs you, in the order of the panel.
Repeating it goes through all of them before returning to one already
visited.  A session without a terminal is shown as its row in the panel."
  (interactive)
  (claude-manager-startup)
  (let* ((waiting (claude-manager--waiting-sessions))
         (others (seq-remove #'claude-manager--current-p waiting))
         (keys (mapcar #'claude-manager--waiting-key waiting)))
    ;; Entries of sessions no longer waiting are dropped, so it stays small.
    (setq claude-manager--visited-waiting
          (seq-filter (lambda (key) (member key keys))
                      claude-manager--visited-waiting))
    (cond
     ((null waiting) (message "No Claude session needs you"))
     ;; On the row of the only one, the user is not in its terminal yet.
     ((and (null others)
           (not (and (derived-mode-p 'claude-manager-panel-mode)
                     (claude-manager--terminal (car waiting)))))
      (message "No other Claude session needs you"))
     (t
      (let* ((candidates (or others waiting))
             (next (or (seq-find
                        (lambda (session)
                          (not (member (claude-manager--waiting-key session)
                                       claude-manager--visited-waiting)))
                        candidates)
                       (progn (setq claude-manager--visited-waiting nil)
                              (car candidates))))
             (buffer (claude-manager--terminal next)))
        (push (claude-manager--waiting-key next) claude-manager--visited-waiting)
        (if buffer
            (switch-to-buffer buffer)
          (claude-manager--show-row (claude-manager-session-id next))))))))

(defun claude-manager-create-session ()
  "Start a new session in a directory read from the user."
  (interactive)
  (claude-manager-create (claude-manager--read-directory)))

(defun claude-manager-rename-session ()
  "Rename the session on this line; an empty name restores the automatic one."
  (interactive)
  (let* ((session (claude-manager--row-session))
         (id (claude-manager-session-id session)))
    (claude-manager-core-check-idle id)
    (claude-manager-rename id (claude-manager--read-name session))))

(defun claude-manager-edit-tags ()
  "Replace the tags of the session on this line."
  (interactive)
  (let* ((session (claude-manager--row-session))
         (id (claude-manager-session-id session)))
    (claude-manager-core-check-idle id)
    (claude-manager-set-tags id (claude-manager--read-tags session))))

(defun claude-manager-kill-session ()
  "Terminate the session on this line after confirming.
A row with an operation in progress has it cancelled instead, without asking."
  (interactive)
  (let* ((session (claude-manager--row-session))
         (id (claude-manager-session-id session)))
    (if (claude-manager-operation-get id)
        (claude-manager-core-cancel-operation id)
      (unless (claude-manager-core--live-p session)
        (user-error "Session is not running"))
      (when (and (claude-manager--confirm "Kill this Claude session? ")
                 ;; It may have ended while the question was open.
                 (claude-manager-core--live-p session))
        (claude-manager-kill id)))))

(defun claude-manager-forget-session ()
  "Forget the dead session on this line after confirming."
  (interactive)
  (let* ((session (claude-manager--row-session))
         (id (claude-manager-session-id session)))
    (claude-manager-core-check-idle id)
    (when (claude-manager-core--live-p session)
      (user-error "Session is still running; kill it first"))
    (when (claude-manager--confirm "Forget this Claude session? ")
      (claude-manager-forget id))))

(defun claude-manager-resume-session ()
  "Relaunch the dead session on this line.
On a row whose operation waits in CONFIRM, ask its question and go on."
  (interactive)
  (let ((id (claude-manager--row-id)))
    (if (eq 'confirm (claude-manager-operation-step id))
        (claude-manager-core-answer id)
      (claude-manager-resume id))))

(transient-define-prefix claude-manager-dispatch ()
  "Menu of the Claude session panel."
  [["Session"
    ("RET" "Open" claude-manager-visit)
    ("a" "Next waiting" claude-manager-next-waiting)
    ("c" "Create" claude-manager-create-session)
    ("R" "Resume" claude-manager-resume-session)
    ("k" "Kill" claude-manager-kill-session)
    ("x" "Forget" claude-manager-forget-session)]
   ["Edit"
    ("r" "Rename" claude-manager-rename-session)
    ("t" "Tags" claude-manager-edit-tags)
    ("g" "Refresh" claude-manager-refresh)]])

(let ((map claude-manager-panel-mode-map))
  (define-key map (kbd "RET") #'claude-manager-visit)
  (define-key map (kbd "a") #'claude-manager-next-waiting)
  (define-key map (kbd "c") #'claude-manager-create-session)
  (define-key map (kbd "r") #'claude-manager-rename-session)
  (define-key map (kbd "t") #'claude-manager-edit-tags)
  (define-key map (kbd "k") #'claude-manager-kill-session)
  (define-key map (kbd "x") #'claude-manager-forget-session)
  (define-key map (kbd "R") #'claude-manager-resume-session)
  (define-key map (kbd "g") #'claude-manager-refresh)
  (define-key map (kbd "n") #'next-line)
  (define-key map (kbd "p") #'previous-line)
  (define-key map (kbd "?") #'claude-manager-dispatch))

(provide 'claude-manager-commands)
;;; claude-manager-commands.el ends here
