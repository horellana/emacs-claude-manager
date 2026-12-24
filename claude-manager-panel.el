;;; claude-manager-panel.el --- Session panel rendering  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A flat `tabulated-list-mode' buffer listing every session, most urgent
;; first.  Redraws keep the cursor on the same session id, and a one second
;; timer refreshes the elapsed-time column only while the panel is visible.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'claude-manager-model)
(require 'claude-manager-faces)
(require 'claude-manager-naming)
(require 'claude-manager-worktrees)

(defconst claude-manager-panel-buffer-name "*claude-manager*"
  "Name of the panel buffer.")

(defcustom claude-manager-panel-name-function #'claude-manager-naming-effective-name
  "Function taking a session and returning the text of its name column."
  :type 'function
  :group 'claude-manager)

(defvar claude-manager-panel--tick-timer nil
  "The single repeating timer updating the panel, or nil.")

(defconst claude-manager-panel--state-order
  '(needs-permission done working idle dead)
  "Session states from most to least needing attention.")

(defun claude-manager-panel-state-label (state)
  "Return the label shown for STATE."
  (pcase state
    ('needs-permission "PERMISSION")
    ('done "DONE")
    ('working "WORKING")
    ('idle "IDLE")
    ('dead "DEAD")
    (_ (format "%s" state))))

(defun claude-manager-panel-format-elapsed (seconds)
  "Return SECONDS as its largest whole unit, such as \"10s\" or \"2h\"."
  (let ((s (floor (max 0 seconds))))
    (cond ((< s 60) (format "%ds" s))
          ((< s 3600) (format "%dm" (/ s 60)))
          ((< s 86400) (format "%dh" (/ s 3600)))
          (t (format "%dd" (/ s 86400))))))

(defun claude-manager-panel-default-name (session)
  "Return the manual name of SESSION, else its title, else its directory name."
  (cl-flet ((non-empty (x) (and (stringp x) (not (string-empty-p x)) x)))
    (or (non-empty (claude-manager-session-name session))
        (non-empty (claude-manager-session-title session))
        (file-name-nondirectory
         (directory-file-name (or (claude-manager-session-dir session) ""))))))

(defconst claude-manager-panel--step-labels
  '((starting . "STARTING") (resuming . "RESUMING")
    (stopping . "STOPPING") (confirm . "CONFIRM"))
  "Label shown in place of the state while an operation is in this step.")

(defun claude-manager-panel--rank (session)
  "Return the position of SESSION in the order of attention."
  (or (cl-position (claude-manager-session-attention-state session)
                   claude-manager-panel--state-order)
      most-positive-fixnum))

(defun claude-manager-panel-sort (sessions)
  "Return SESSIONS ordered by attention, then oldest state change, then id."
  (sort (copy-sequence sessions)
        (lambda (a b)
          (let ((ra (claude-manager-panel--rank a))
                (rb (claude-manager-panel--rank b))
                (ta (or (claude-manager-session-changed-at a) 0))
                (tb (or (claude-manager-session-changed-at b) 0)))
            (cond ((/= ra rb) (< ra rb))
                  ((/= ta tb) (< ta tb))
                  (t (string< (claude-manager-session-id a)
                              (claude-manager-session-id b))))))))

(defun claude-manager-panel--host (dir)
  "Return the host column for DIR: \"local\", the ssh host, or \"?\".
Parsed by hand, so it works without `tramp-mode'."
  (cond ((not (stringp dir)) "?")
        ((string-match "\\`/ssh:\\(?:[^@:/]*@\\)?\\([^#:/]+\\)\\(?:#[0-9]*\\)?:" dir)
         (match-string 1 dir))
        ((string-match-p "\\`/[A-Za-z0-9_-]+:" dir) "?")
        (t "local")))

(defcustom claude-manager-panel-context-thresholds '(70 . 90)
  "Context percentages (LOW . HIGH) from which the Ctx column is highlighted.
From LOW it uses `claude-manager-context-high', from HIGH
`claude-manager-context-critical'."
  :type '(cons (integer :tag "Low") (integer :tag "High"))
  :group 'claude-manager)

(defcustom claude-manager-panel-attention-delay 300
  "Seconds after which the Time column of a waiting session is highlighted.
It applies to the PERMISSION and DONE states."
  :type 'natnum
  :group 'claude-manager)

(defun claude-manager-panel--cell-face (column session text now)
  "Return the face of the cell of COLUMN for SESSION showing TEXT at NOW.
COLUMN is one of `state', `name', `tags', `elapsed', `tool', `subagents',
`context', `wt' and `host'.  The result is a face, a list of faces or nil.
A dead row is dimmed everywhere; then the special values `—', `…', blank and
`?' win over the rule of the column."
  (let ((state (claude-manager-session-state session))
        (step (claude-manager-operation-step (claude-manager-session-id session))))
    (cond
     ((and step (eq column 'state))
      (if (eq step 'confirm)
          'claude-manager-state-needs-permission
        'claude-manager-state-working))
     ((eq state 'dead)
      (cond ((not (eq column 'state)) 'claude-manager-dead-row)
            ((claude-manager-session-lost-connection session)
             'claude-manager-state-lost-connection)
            (t '(claude-manager-state-dead claude-manager-dead-row))))
     ((member text '("" "—" "…")) 'claude-manager-empty)
     ((equal text "?") 'claude-manager-unknown)
     (t
      (let ((waiting (memq state '(needs-permission done))))
        (pcase column
          ('state (pcase state
                    ('needs-permission 'claude-manager-state-needs-permission)
                    ('done 'claude-manager-state-done)
                    ('working 'claude-manager-state-working)
                    ('idle 'claude-manager-state-idle)))
          ('name (and waiting 'claude-manager-name-attention))
          ('tags 'claude-manager-tags)
          ('elapsed
           (if (and waiting
                    (>= (- now (or (claude-manager-session-changed-at session)
                                   now))
                        claude-manager-panel-attention-delay))
               'claude-manager-elapsed-overdue
             'claude-manager-elapsed))
          ('tool (if (eq state 'needs-permission)
                     'claude-manager-tool-permission
                   'claude-manager-tool))
          ('context
           (let ((pct (string-to-number text)))
             (cond ((>= pct (cdr claude-manager-panel-context-thresholds))
                    'claude-manager-context-critical)
                   ((>= pct (car claude-manager-panel-context-thresholds))
                    'claude-manager-context-high))))
          ('host (if (equal text "local")
                     'claude-manager-host-local
                   'claude-manager-host-remote))))))))

(defconst claude-manager-panel--state-help
  '((needs-permission . "Waiting for your answer to a permission or a form")
    (done . "Finished its turn and waits for your next instruction")
    (working . "Working")
    (idle . "Idle, with no turn in progress")
    (dead . "The session ended"))
  "Tooltip of the State column for each state.")

(defconst claude-manager-panel--step-help
  '((starting . "Starting the session")
    (resuming . "Resuming the session")
    (stopping . "Stopping what is still active of the conversation")
    (confirm . "Waiting for your answer: press R to answer or k to cancel"))
  "Tooltip of the State column for each step of an operation.")

(defun claude-manager-panel--pending-tasks (session)
  "Return the number of background tasks the row of SESSION shows, or nil.
Only DONE and IDLE show it, and not while an operation has a step."
  (let ((n (claude-manager-session-pending-tasks session)))
    (and n (> n 0)
         (memq (claude-manager-session-state session) '(done idle))
         (not (claude-manager-operation-step
               (claude-manager-session-id session)))
         n)))

(defun claude-manager-panel--state-help (session)
  "Return the tooltip of the State cell of SESSION.
The number of background tasks the row shows and the error of its last failed
operation, if any, follow the description."
  (let* ((id (claude-manager-session-id session))
         (step (claude-manager-operation-step id))
         (error-text (claude-manager-operation-error id))
         (tasks (claude-manager-panel--pending-tasks session))
         (base (cond
                (step (cdr (assq step claude-manager-panel--step-help)))
                ((and (eq (claude-manager-session-state session) 'dead)
                      (claude-manager-session-lost-connection session))
                 "The session ended because the connection to the host was lost")
                (t (cdr (assq (claude-manager-session-state session)
                              claude-manager-panel--state-help))))))
    (string-join
     (delq nil (list base
                     (and tasks
                          (format (if (= tasks 1)
                                      "%d background task is still running"
                                    "%d background tasks are still running")
                                  tasks))
                     error-text))
     "\n")))

(defun claude-manager-panel--cell (column session text now)
  "Return TEXT as the cell of COLUMN for SESSION at NOW, with face and tooltip.
TEXT is not modified.  The WT cell of a live session already carries the faces
and the tooltip of its parts, so it is returned as is."
  (let ((dead (eq (claude-manager-session-state session) 'dead)))
    (if (and (eq column 'wt) (not dead))
        text
      (let ((face (claude-manager-panel--cell-face column session text now))
            (help (pcase column
                    ('state (claude-manager-panel--state-help session))
                    ('context (if (string-suffix-p "%" text)
                                  (format "Context used: %s" text)
                                "Context used: no data yet")))))
        (propertize (if (eq column 'wt) (substring-no-properties text) text)
                    'face face 'help-echo help)))))

(defun claude-manager-panel--entries ()
  "Return the `tabulated-list-entries' for the current registry."
  (let ((now (claude-manager-now)))
    (mapcar
     (lambda (s)
       (list (claude-manager-session-id s)
             (vconcat
              (cl-mapcar
               (lambda (column text) (claude-manager-panel--cell column s text now))
              '(state name tags elapsed tool subagents context wt host)
              (list (cond
                     ((claude-manager-operation-step
                       (claude-manager-session-id s))
                      (cdr (assq (claude-manager-operation-step
                                  (claude-manager-session-id s))
                                 claude-manager-panel--step-labels)))
                     ((and (eq (claude-manager-session-state s) 'dead)
                           (claude-manager-session-lost-connection s))
                      "DEAD (connection)")
                     (t (let ((label (claude-manager-panel-state-label
                                      (claude-manager-session-state s))))
                          (if-let* ((n (claude-manager-panel--pending-tasks s)))
                              (format "%s +%d" label n)
                            label))))
                    (or (funcall claude-manager-panel-name-function s) "")
                    (string-join (claude-manager-session-tags s) " ")
                    (claude-manager-panel-format-elapsed
                     (- now (or (claude-manager-session-changed-at s) now)))
                    (or (and (memq (claude-manager-session-state s)
                                   '(working needs-permission))
                             (claude-manager-session-tool s))
                        "")
                    (if-let* ((n (claude-manager-session-subagents s)))
                        (number-to-string (length n))
                      "")
                    (if-let* ((c (claude-manager-session-context s)))
                        (format "%d%%" c)
                      "—")
                    (claude-manager-worktrees-cell s)
                    (claude-manager-panel--host
                     (claude-manager-session-dir s)))))))
     (claude-manager-panel-sort (claude-manager-sessions)))))

(defun claude-manager-panel--cancel-timer ()
  "Cancel the tick timer, if any."
  (when (timerp claude-manager-panel--tick-timer)
    (cancel-timer claude-manager-panel--tick-timer))
  (setq claude-manager-panel--tick-timer nil))

(defun claude-manager-panel--visible-p ()
  "Return non-nil if the panel buffer is shown in a window."
  (when-let* ((buf (claude-manager-panel-buffer)))
    (get-buffer-window buf 'visible)))

(defun claude-manager-panel--sync-timer ()
  "Run the tick timer exactly while the panel is visible."
  (cond ((not (claude-manager-panel--visible-p))
         (claude-manager-panel--cancel-timer))
        ((not (and (timerp claude-manager-panel--tick-timer)
                   (memq claude-manager-panel--tick-timer timer-list)))
         (claude-manager-panel--cancel-timer)
         (setq claude-manager-panel--tick-timer
               (run-with-timer 1 1 #'claude-manager-panel--tick)))))

(defun claude-manager-panel--tick ()
  "Update the elapsed-time column, or stop the timer if the panel is hidden."
  (if (claude-manager-panel--visible-p)
      (claude-manager-panel-refresh)
    (claude-manager-panel--cancel-timer)))

(defun claude-manager-panel--on-window-change (_window-or-frame)
  "Start the tick timer when the panel became visible; never create it."
  (claude-manager-panel--sync-timer))

(define-derived-mode claude-manager-panel-mode tabulated-list-mode "Claude"
  "Major mode listing the Claude Code sessions managed from Emacs."
  (setq tabulated-list-format [("State" 12 nil) ("Name" 30 nil)
                               ("Tags" 20 nil) ("Time" 6 nil)
                               ("Tool" 10 nil) ("Sub" 3 nil) ("Ctx" 4 nil)
                               ("WT" 8 nil) ("Host" 10 nil)]
        tabulated-list-padding 1
        tabulated-list-sort-key nil
        tabulated-list-entries #'claude-manager-panel--entries)
  (tabulated-list-init-header)
  (add-hook 'kill-buffer-hook #'claude-manager-panel--cancel-timer nil t)
  (add-hook 'window-buffer-change-functions
            #'claude-manager-panel--on-window-change nil t))

(defun claude-manager-panel-buffer ()
  "Return the live panel buffer, or nil."
  (when-let* ((buf (get-buffer claude-manager-panel-buffer-name)))
    (and (buffer-live-p buf) buf)))

(defun claude-manager-panel--insert-hint ()
  "Say that there are no sessions, naming the keys bound at this moment."
  (let ((hint (substitute-command-keys
               "\\<claude-manager-panel-mode-map>No sessions yet.\
 Press \\[claude-manager-create-session] to create one\
 or \\[claude-manager-dispatch] to see all the commands.")))
    ;; Appended, so the key names keep their own face.
    (add-face-text-property 0 (length hint) 'shadow t hint)
    (with-silent-modifications
      (insert hint))))

(defun claude-manager-panel--render ()
  "Redraw the panel buffer, keeping point on the same session.
With no sessions it shows a hint, on which point stays where it was."
  (when-let* ((buf (claude-manager-panel-buffer)))
    (with-current-buffer buf
      (let* ((windows (get-buffer-window-list buf nil t))
             (old-point (point))
             (old-window-points (mapcar #'window-point windows)))
        (tabulated-list-print t)
        (if (claude-manager-sessions)
            (dolist (win windows)
              (set-window-point win (point)))
          (claude-manager-panel--insert-hint)
          (goto-char (min old-point (point-max)))
          (cl-mapc (lambda (win pos)
                     (set-window-point win (min pos (point-max))))
                   windows old-window-points))))
    (claude-manager-panel--sync-timer)))

(defun claude-manager-panel-refresh ()
  "Redraw the panel if it exists; never create it."
  (claude-manager-panel--render))

(defun claude-manager-panel-open ()
  "Create or reuse the panel buffer, render it and return it."
  (let ((buf (get-buffer-create claude-manager-panel-buffer-name)))
    (with-current-buffer buf
      (unless (derived-mode-p 'claude-manager-panel-mode)
        (claude-manager-panel-mode)))
    (add-hook 'claude-manager-redraw-functions #'claude-manager-panel-refresh)
    (claude-manager-panel--render)
    buf))

(provide 'claude-manager-panel)
;;; claude-manager-panel.el ends here
