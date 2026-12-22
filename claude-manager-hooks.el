;;; claude-manager-hooks.el --- Per-session hook settings for claude  -*- lexical-binding: t; -*-

;;; Commentary:

;; Builds the JSON passed to `claude --settings': one command hook per event
;; that drives the state machine, each running `bin/claude-manager-hook'.
;; The same JSON asks for the drawing mode in `claude-manager-tui'.

;;; Code:

(require 'json)
(require 'subr-x)

(defcustom claude-manager-tui "fullscreen"
  "Drawing mode asked of claude, as the `tui' key of its `--settings'.
It applies to local and remote sessions.  With nil no mode is asked for and
each machine's own Claude Code configuration decides it.  A change affects
only the sessions launched or resumed afterwards."
  :type '(choice (string :tag "Mode")
                 (const :tag "Do not set it" nil))
  :group 'claude-manager)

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

(defvar claude-manager-hooks--nc-cache nil
  "Alist ((NC . MTIME) . UNIX-P) of the `nc -h' probes already made.")

(defun claude-manager-hooks--nc-unix-p (nc timeout)
  "Return non-nil if the program NC mentions `-U' (Unix sockets) in `-h'.
This is the package's only synchronous wait (design D8): create and resume
must refuse an unusable `nc' before launching anything.  It is made at most
once per binary (path and modification time, yes or no) and capped at 5 s by
the program TIMEOUT."
  (let* ((key (cons nc (file-attribute-modification-time
                        (file-attributes nc))))
         (hit (assoc key claude-manager-hooks--nc-cache)))
    (if hit
        (cdr hit)
      (with-temp-buffer
        (let* ((status (condition-case nil
                           (call-process timeout nil t nil "5" "sh" "-c"
                                         "exec \"$0\" -h 2>&1" nc)
                         (error nil)))
               (unix-p (progn (goto-char (point-min))
                              (and (re-search-forward "-U\\_>" nil t) t))))
          ;; Only a definite answer is kept: the probe ran, did not time out
          ;; (124) and either exited 0 or printed its help (OpenBSD nc exits
          ;; non-zero then).  A failure without output is asked again.
          (when (and (integerp status) (/= status 124)
                     (or (eql status 0) (> (buffer-size) 0)))
            (push (cons key unix-p) claude-manager-hooks--nc-cache))
          unix-p)))))

(defun claude-manager-hooks-programs ()
  "Return a plist of the absolute paths of the programs the manager needs.
Keys are `:claude', `:jq', `:timeout' and `:nc'; they are looked up on every
call.  Signal one `user-error' naming every missing one, or naming `nc' when it
cannot connect to Unix sockets (its `-h' does not mention `-U')."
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
    (unless (claude-manager-hooks--nc-unix-p (plist-get programs :nc)
                                           (plist-get programs :timeout))
      (user-error "The program nc (%s) does not support Unix sockets (-U); install netcat-openbsd"
                  (plist-get programs :nc)))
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
It also carries `claude-manager-tui' when that is non-nil."
  (let ((hooks (mapcar
                (lambda (event)
                  (cons (intern event)
                        (vector
                         (append (and (member event claude-manager-hooks--tool-events)
                                      '((matcher . "*")))
                                 `((hooks . [((type . "command")
                                              (command . ,command))]))))))
                claude-manager-hooks--events)))
    (json-serialize `((hooks . ,hooks)
                      ,@(and claude-manager-tui
                             `((tui . ,claude-manager-tui)))))))

(provide 'claude-manager-hooks)
;;; claude-manager-hooks.el ends here
