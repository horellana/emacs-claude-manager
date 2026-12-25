;;; claude-manager-model.el --- Session model and registry  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The session record, the in-memory registry keyed by Emacs-side id, an
;; injectable clock, and the hooks other modules use to react to changes.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(cl-defstruct (claude-manager-session
               (:constructor make-claude-manager-session))
  "A Claude Code session managed from Emacs.
LOST-CONNECTION is an in-memory mark, never persisted: non-nil when the
session died because its host connection dropped.  TOOL (the tool in use),
SUBAGENTS (the ids of the running ones), CONTEXT (percent of the context
window used), CONTEXT-WINDOW (size in tokens last reported by Claude Code)
and PENDING-TASKS (how many tasks other than subagents and workflows were
still running when the last turn ended) are in-memory too.  So are, for
PERMISSION, ASKERS (who is waiting: `main', a subagent id, `form' for a form
of an MCP server, or `unknown') and BEHIND (the state once nobody is), and
TITLE-IDLE, non-nil when the last status mark of the terminal title was the
idle one."
  id claude-session-id dir name title tags state changed-at handle created
  lost-connection tool subagents context context-window pending-tasks
  askers behind title-idle)

(defvar claude-manager--registry (make-hash-table :test 'equal)
  "Hash table from Emacs-side session id to `claude-manager-session'.")

(defvar claude-manager-clock-function #'float-time
  "Function of no arguments returning the current time as a float.
Tests rebind it to get a deterministic clock.")

(defvar claude-manager-run-at-time-function #'run-at-time
  "Function scheduling one-shot timers, with the signature of `run-at-time'.
Called as (FUNCTION SECS nil FN ARGS...).  Tests rebind it to a fake queue
that follows the fake clock.")

(defvar claude-manager-redraw-functions nil
  "Abnormal hook run when the panel should redraw.")

(defvar claude-manager-session-event-functions nil
  "Abnormal hook run with a SESSION and an EVENT.
Run when the event changes the session's state or its Claude session id, and
for every Stop or StopFailure.")

(defun claude-manager-now ()
  "Return the current time as a float, from `claude-manager-clock-function'."
  (funcall claude-manager-clock-function))

(defun claude-manager-run-at (secs fn &rest args)
  "Call FN with ARGS once, in SECS seconds; return the timer.
The timer comes from `claude-manager-run-at-time-function'."
  (apply claude-manager-run-at-time-function secs nil fn args))

(defun claude-manager-cancel-timer (timer)
  "Cancel TIMER, a real timer or one from a fake scheduler.  Nil is a no-op."
  (cond ((null timer) nil)
        ((timerp timer) (cancel-timer timer) nil)
        ((functionp timer) (funcall timer 'cancel) nil)))

(defun claude-manager-timer-pending-p (timer)
  "Return non-nil if TIMER is scheduled: not yet fired and not cancelled.
Nil for nil, and for a fake timer whose scheduler no longer exists."
  (cond ((null timer) nil)
        ((timerp timer) (and (memq timer timer-list) t))
        ((functionp timer) (funcall timer 'pending))))

(defun claude-manager-session-register (session)
  "Add SESSION to the registry, replacing any with the same id."
  (puthash (claude-manager-session-id session) session claude-manager--registry)
  session)

(defun claude-manager-session-get (id)
  "Return the registered session with Emacs-side ID, or nil."
  (gethash id claude-manager--registry))

(defun claude-manager-session-remove (id)
  "Remove the session with ID from the registry; do nothing if unknown."
  (remhash id claude-manager--registry))

(defun claude-manager-sessions ()
  "Return the list of registered sessions."
  (hash-table-values claude-manager--registry))

;;; Operations in progress

;; An operation (create, resume) is transient: it lives only here, never in the
;; registry file.  Three tables keyed by the Emacs-side id of the session hold
;; the operation record, the step the panel shows and the text of the last
;; error.  The step and the error need no record to be read or set.

(cl-defstruct (claude-manager-op (:constructor claude-manager-op--make))
  "The operation in progress on one session.
TYPE is `create' or `resume'.  PROCESS and TIMER are the process and the timer
of the current step.  PAUSE is nil, or the plist (:prompt :decline :continue)
of a paused operation.  CALLBACK is the one of the caller."
  type session process timer pause callback)

(defvar claude-manager--operations (make-hash-table :test 'equal)
  "Hash table from session id to its `claude-manager-op'.")

(defvar claude-manager--operation-steps (make-hash-table :test 'equal)
  "Hash table from session id to the step the panel shows in place of the state.")

(defvar claude-manager--operation-errors (make-hash-table :test 'equal)
  "Hash table from session id to the error text of its last failed operation.")

(defun claude-manager-operation-get (id)
  "Return the operation in progress on session ID, or nil."
  (gethash id claude-manager--operations))

(defun claude-manager-operation-put (id op)
  "Make OP the operation in progress on session ID."
  (puthash id op claude-manager--operations))

(defun claude-manager-operation-drop (id)
  "Forget the operation record of session ID; its step and error stay."
  (remhash id claude-manager--operations))

(defun claude-manager-operation-step (id)
  "Return the step of the operation of session ID, or nil.
It is `starting', `resuming', `stopping' or `confirm'."
  (gethash id claude-manager--operation-steps))

(defun claude-manager-operation-set-step (id step)
  "Set the visible STEP of session ID; nil clears it.  No record is needed."
  (if step
      (puthash id step claude-manager--operation-steps)
    (remhash id claude-manager--operation-steps)))

(defun claude-manager-session-attention-state (session)
  "Return the state of SESSION as far as the user's attention goes.
A session waiting for the answer to a question counts as `needs-permission'."
  (if (eq 'confirm (claude-manager-operation-step
                    (claude-manager-session-id session)))
      'needs-permission
    (claude-manager-session-state session)))

(defun claude-manager-operation-error (id)
  "Return the error text of the last failed operation of session ID, or nil."
  (gethash id claude-manager--operation-errors))

(defun claude-manager-operation-set-error (id text)
  "Keep TEXT as the error of session ID; nil forgets it."
  (if text
      (puthash id text claude-manager--operation-errors)
    (remhash id claude-manager--operation-errors)))

(defun claude-manager--random-bytes (n)
  "Return N random bytes as a list of integers.
Read from /dev/urandom; if unavailable, fall back to `random' seeded
from the system entropy (not cryptographic quality)."
  (or (ignore-errors
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (let ((coding-system-for-read 'no-conversion))
            (insert-file-contents-literally "/dev/urandom" nil 0 n))
          (and (= (buffer-size) n)
               (append (buffer-string) nil))))
      (progn (random t)
             (cl-loop repeat n collect (random 256)))))

(defun claude-manager-uuid ()
  "Return a new lowercase version-4 UUID string."
  (let ((b (claude-manager--random-bytes 16)))
    (setf (nth 6 b) (logior #x40 (logand (nth 6 b) #x0f))
          (nth 8 b) (logior #x80 (logand (nth 8 b) #x3f)))
    (let ((hex (mapconcat (lambda (x) (format "%02x" x)) b "")))
      (format "%s-%s-%s-%s-%s" (substring hex 0 8) (substring hex 8 12)
              (substring hex 12 16) (substring hex 16 20) (substring hex 20)))))

(provide 'claude-manager-model)
;;; claude-manager-model.el ends here
