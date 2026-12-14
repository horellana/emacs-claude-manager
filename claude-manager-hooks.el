;;; claude-manager-hooks.el --- Per-session hook settings for claude  -*- lexical-binding: t; -*-

;;; Commentary:

;; Builds the JSON passed to `claude --settings': one command hook per event
;; that drives the state machine, each running `bin/claude-manager-hook'.

;;; Code:

(require 'json)
(require 'server)

(defconst claude-manager-hooks--events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd"))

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

(defun claude-manager-hooks-settings-json (emacs-id socket)
  "Return the `--settings' JSON for session EMACS-ID reporting to SOCKET."
  (let* ((command (mapconcat #'shell-quote-argument
                             (list claude-manager-hooks-script emacs-id socket)
                             " "))
         (hooks (mapcar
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
