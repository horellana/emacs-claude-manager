;;; claude-manager-hooks.el --- Per-session hook settings for claude  -*- lexical-binding: t; -*-

;;; Commentary:

;; Builds the JSON passed to `claude --settings': one command hook per event
;; that drives the state machine, each running `bin/claude-manager-hook'.

;;; Code:

(require 'json)
(require 'subr-x)
(require 'server)

(defconst claude-manager-hooks--events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd" "SubagentStart" "SubagentStop"))

(defconst claude-manager-hooks--tool-events
  '("PreToolUse" "PostToolUse" "PostToolUseFailure" "PermissionRequest"))

(defvar claude-manager-hooks-script
  (expand-file-name "bin/claude-manager-hook"
                    (file-name-directory
                     (or load-file-name buffer-file-name default-directory)))
  "Absolute path of the hook script.")

(defun claude-manager-hooks-socket ()
  "Return the socket path of this Emacs's server."
  (expand-file-name server-name server-socket-dir))

(defun claude-manager-hooks-programs ()
  "Return a plist of the absolute paths of the programs the manager needs.
Keys are `:claude', `:jq', `:emacsclient', `:base64' and `:timeout'; they are
looked up on every call.  Signal one `user-error' naming every missing one."
  (let (programs missing)
    (dolist (name '("claude" "jq" "emacsclient" "base64" "timeout"))
      (let ((path (executable-find name)))
        (if path
            (setq programs (append programs
                                   (list (intern (concat ":" name)) path)))
          (push name missing))))
    (when missing
      (user-error "Programs not found in exec-path: %s"
                  (string-join (nreverse missing) ", ")))
    programs))

(defun claude-manager-hooks-settings-json (emacs-id socket programs)
  "Return the `--settings' JSON for session EMACS-ID reporting to SOCKET.
PROGRAMS is a plist as returned by `claude-manager-hooks-programs'; the hook
script receives the paths of jq, emacsclient, base64 and timeout from it."
  (claude-manager-hooks-settings-for-command
   (mapconcat #'shell-quote-argument
              (list claude-manager-hooks-script emacs-id socket
                    (plist-get programs :jq)
                    (plist-get programs :emacsclient)
                    (plist-get programs :base64)
                    (plist-get programs :timeout))
              " ")))

(defun claude-manager-hooks-settings-for-command (command)
  "Return the `--settings' JSON that runs shell COMMAND on every event."
  (let ((hooks (mapcar
                (lambda (event)
                  (cons (intern event)
                        (vector
                         (append (and (member event claude-manager-hooks--tool-events)
                                      '((matcher . "*")))
                                 `((hooks . [((type . "command")
                                              (command . ,command))]))))))
                claude-manager-hooks--events)))
    (json-serialize `((hooks . ,hooks)))))

(provide 'claude-manager-hooks)
;;; claude-manager-hooks.el ends here
