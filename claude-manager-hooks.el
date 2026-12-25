;;; claude-manager-hooks.el --- Per-session hook settings for claude  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Builds the JSON passed to `claude --settings': one command hook per event
;; that drives the state machine, each running `bin/claude-manager-hook',
;; plus the environment variable that sets the wheel scroll speed.

;;; Code:

(require 'json)
(require 'subr-x)

(defconst claude-manager-hooks--events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd" "SubagentStart" "SubagentStop" "Elicitation"
    "ElicitationResult"))

(defconst claude-manager-hooks--tool-events
  '("PreToolUse" "PostToolUse" "PostToolUseFailure" "PermissionRequest"))

(defvar claude-manager-hooks-script
  (expand-file-name "bin/claude-manager-hook"
                    (file-name-directory
                     (or load-file-name buffer-file-name default-directory)))
  "Absolute path of the hook script.")

(defcustom claude-manager-scroll-speed 3
  "Lines Claude Code scrolls per wheel notch in full-screen sessions.
It applies to local and remote sessions, and takes effect when a session is
created or resumed.  nil sets nothing and leaves whatever you configured in
Claude Code.  Any other value that is not a positive integer is treated as
nil."
  :type '(choice (restricted-sexp :tag "Lines per notch"
                                  :match-alternatives
                                  ((lambda (v) (and (integerp v) (> v 0))))
                                  :value 3)
                 (const :tag "Do not set any" nil))
  :group 'claude-manager)

(defvar claude-manager-hooks--nc-cache nil
  "Alist ((NC . MTIME) . UNIX-P) of the definite answers of `nc -h'.")

(defun claude-manager-hooks-nc-status (programs)
  "Return what is known about the `nc' of PROGRAMS: `ok', `bad' or `unknown'.
An answer counts only for the same path and modification time."
  (let* ((nc (plist-get programs :nc))
         (hit (assoc (cons nc (file-attribute-modification-time
                               (file-attributes nc)))
                     claude-manager-hooks--nc-cache)))
    (cond ((null hit) 'unknown)
          ((cdr hit) 'ok)
          (t 'bad))))

(defun claude-manager-hooks-nc-record (nc mtime exit output)
  "Keep what `NC -h' says; return non-nil if NC supports Unix sockets (`-U').
MTIME is the modification time of NC read before it ran, EXIT its status, nil
if it was killed at the time limit, and OUTPUT its stdout and stderr.  Only a
definite answer is kept: it ran in time and either exited 0 or printed its help
\(OpenBSD nc exits non-zero then).  Anything else is asked again."
  (when (and exit (or (eql exit 0) (not (string-empty-p output))))
    ;; With its case: `-u' is UDP.
    (let* ((case-fold-search nil)
           (unix-p (and (string-match-p "-U\\(?:\\'\\|[^[:alnum:]_-]\\)" output)
                        t)))
      (push (cons (cons nc mtime) unix-p) claude-manager-hooks--nc-cache)
      unix-p)))

(defun claude-manager-hooks-nc-refuse (nc)
  "Signal the `user-error' that refuses NC, unable to use Unix sockets."
  (user-error "The program nc (%s) does not support Unix sockets (-U); install netcat-openbsd"
              nc))

(defun claude-manager-hooks-programs ()
  "Return a plist of the absolute paths of the programs the manager needs.
Keys are `:claude', `:jq', `:timeout' and `:nc'; they are looked up on every
call.  Signal one `user-error' naming every missing one, or naming `nc' when it
is already known not to connect to Unix sockets.  No process is started: see
`claude-manager-hooks-nc-status' for an `nc' not checked yet."
  (let (programs missing)
    (dolist (name '("claude" "jq" "timeout" "nc"))
      (let ((path (executable-find name)))
        (if path
            (setq programs (append programs
                                   (list (intern (concat ":" name)) path)))
          (push name missing))))
    (when missing
      (user-error "Programs not found in exec-path: %s"
                  (string-join (nreverse missing) ", ")))
    (when (eq (claude-manager-hooks-nc-status programs) 'bad)
      (claude-manager-hooks-nc-refuse (plist-get programs :nc)))
    programs))

(defun claude-manager-hooks-settings-json (emacs-id socket programs)
  "Return the `--settings' JSON for session EMACS-ID reporting to SOCKET.
PROGRAMS is a plist as returned by `claude-manager-hooks-programs'; the hook
script receives the paths of jq, timeout and nc from it."
  (claude-manager-hooks-settings-for-command
   (mapconcat #'shell-quote-argument
              (list claude-manager-hooks-script emacs-id socket
                    (plist-get programs :jq)
                    (plist-get programs :timeout)
                    (plist-get programs :nc))
              " ")))

(defun claude-manager-hooks-settings-for-command (command)
  "Return the `--settings' JSON that runs shell COMMAND on every event.
It also sets `claude-manager-scroll-speed' in `env', if it is a positive
integer."
  (let ((hooks (mapcar
                (lambda (event)
                  (cons (intern event)
                        (vector
                         (append (and (member event claude-manager-hooks--tool-events)
                                      '((matcher . "*")))
                                 `((hooks . [((type . "command")
                                              (command . ,command))]))))))
                claude-manager-hooks--events))
        (speed claude-manager-scroll-speed))
    (json-serialize
     `((hooks . ,hooks)
       ,@(and (integerp speed) (> speed 0)
              `((env . ((CLAUDE_CODE_SCROLL_SPEED
                         . ,(number-to-string speed))))))))))

(provide 'claude-manager-hooks)
;;; claude-manager-hooks.el ends here
