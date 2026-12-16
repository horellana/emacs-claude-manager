;;; claude-manager-model.el --- Session model and registry  -*- lexical-binding: t; -*-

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
SUBAGENTS (the ids of the running ones) and CONTEXT (percent of the context
window used) are in-memory too."
  id claude-session-id dir name title tags state changed-at handle created
  lost-connection tool subagents context)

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
Run when the event changes the session's state or its Claude session id.")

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
