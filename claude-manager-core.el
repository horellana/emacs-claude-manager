;;; claude-manager-core.el --- Session lifecycle  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Creates, resumes, kills, forgets and edits sessions, and wires the
;; modules together at startup.  Talks to the terminal only through the host
;; backend in `claude-manager-backend'.
;;
;; A session whose directory is a TRAMP name (`file-remote-p' on the string,
;; which never connects) runs `claude' on that host through ssh: see
;; `claude-manager-core--create-remote'.  TRAMP is never used to reach it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'password-cache)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'claude-manager-state)
(require 'claude-manager-events)
(require 'claude-manager-naming)
(require 'claude-manager-registry)
(require 'claude-manager-hooks)
(require 'claude-manager-channel)
(require 'claude-manager-panel)
(require 'claude-manager-remote)

(defcustom claude-manager-resume-stop-running 'ask
  "What resuming does with a conversation that is still running.
It applies to a background session (local or remote) and to a live process of
the conversation on a remote host.  `ask' asks first; t stops it without
asking; nil never stops it and refuses the resume.  Any other value asks."
  :type '(choice (const :tag "Ask" ask)
                 (const :tag "Stop without asking" t)
                 (const :tag "Never stop" nil))
  :group 'claude-manager)

(defvar claude-manager-backend nil
  "The host backend object; nil means the default one, made on first use.")

(defvar claude-manager-default-backend-function nil
  "Function making the default host backend.
Called with no arguments, or with the keywords `:program', the command to run
instead of claude (remote sessions run ssh), and `:label', the name of the
terminal buffer in place of the directory name.  The default adapter sets
it when it is loaded, if it is nil.")

(defvar claude-manager-core--started nil
  "Non-nil once `claude-manager-startup' has run.")

(defvar claude-manager-core--save-timer nil
  "The pending deferred registry save timer, or nil.")

(defvar claude-manager-core--title-delay 0.5
  "Seconds of idle time before a transcript is read for its title.")

(defvar claude-manager-core--ssh-connect-timeout 10
  "Seconds ssh waits to connect when it launches a remote session.")

(defvar claude-manager-core--password-prompt-timeout 30
  "Seconds a launch waits for the host to ask for the keychain password.")

(defvar claude-manager-core--kill-grace 12
  "Seconds after a kill during which a resume waits for the remote to end.
On the host the watcher of the killed session ends it within 10 seconds.")

(defvar claude-manager-core--agents-timeout 5
  "Seconds a local `claude agents' or `claude stop' may run.")

(defvar claude-manager-core--nc-timeout 5
  "Seconds the check of the local `nc' may run.")

(defvar claude-manager-core--background-stop-wait 10
  "Seconds to wait for a stopped background session to leave the list.")

(defvar claude-manager-core--background-poll 0.5
  "Seconds between two local checks of the list of background sessions.")

(defvar claude-manager-core--remote-call-cap 15
  "Seconds the ssh call of a stop or an end of a remote group may take.")

(defvar claude-manager-core--stop-script-cap 14
  "Seconds the whole stop script of a remote background session may run.
It stays under `claude-manager-core--remote-call-cap'.")

(defvar claude-manager-core--stop-script-stop-timeout 5
  "Seconds the `claude stop' of the stop script may run.")

(defvar claude-manager-core--stop-script-agents-timeout 3
  "Seconds each `claude agents' of the stop script may run.")

(defvar claude-manager-core--stop-script-wait 10
  "Seconds the stop script waits for the session to leave the list.")

(defvar claude-manager-core--end-orphan-wait 10
  "Seconds the end-orphan script waits for the group to end.")

(defvar claude-manager-core--watcher-poll 5
  "Seconds between two checks of the watcher of a remote session.")

(defvar claude-manager-core--watcher-grace 5
  "Seconds the watcher waits between HUP and KILL of the group.")

(defvar claude-manager-core--confirm-timeout 300
  "Seconds a paused operation waits for the answer before it is cancelled.
It is read when the pause starts.")

(defvar claude-manager-core--killed-at (make-hash-table :test #'equal)
  "Id of a remote session -> `claude-manager-now' at which the user killed it.")

(defvar claude-manager-core--title-reads (make-hash-table :test #'equal)
  "Ids of the sessions with a remote title read in flight.")

(defun claude-manager-core--backend ()
  "Return the host backend, making the default one if there is none yet."
  (or claude-manager-backend
      (progn
        (unless claude-manager-default-backend-function
          (require 'claude-manager-host-eat))
        (setq claude-manager-backend
              (funcall claude-manager-default-backend-function)))))

(defun claude-manager-core--remote-backend (label)
  "Return a host backend that runs `claude-manager-ssh-program'.
LABEL names its terminal buffer."
  (unless claude-manager-default-backend-function
    (require 'claude-manager-host-eat))
  (funcall claude-manager-default-backend-function
           :program claude-manager-ssh-program :label label))

(defun claude-manager-core--remote-p (session)
  "Return non-nil if SESSION runs on a remote host."
  (and (file-remote-p (or (claude-manager-session-dir session) "")) t))

(defun claude-manager-core--session (id)
  "Return the session with ID, or signal a `user-error'."
  (or (claude-manager-session-get id)
      (user-error "Unknown session")))

(defun claude-manager-core--live-p (session)
  "Return non-nil if the process of SESSION is running."
  (let ((handle (claude-manager-session-handle session)))
    (and handle (claude-manager-host-live-p handle))))

(defun claude-manager-core--provisional-p (session)
  "Return non-nil if SESSION is still being created, so it is not saved."
  (let ((op (claude-manager-operation-get (claude-manager-session-id session))))
    (and op (eq (claude-manager-op-type op) 'create))))

(defun claude-manager-core--save ()
  "Write every session to the registry file, but those still being created."
  (claude-manager-registry-save
   (cl-remove-if #'claude-manager-core--provisional-p
                 (claude-manager-sessions))))

(defun claude-manager-core--save-now ()
  "Write the registry as it is now; a failure is only a warning."
  (setq claude-manager-core--save-timer nil)
  (condition-case err
      (claude-manager-core--save)
    (error (display-warning 'claude-manager
                            (format "Cannot save the session registry: %s"
                                    (error-message-string err))
                            :warning))))

(defun claude-manager-core--schedule-save ()
  "Save the registry from a timer; do nothing if one is already pending."
  (unless (and claude-manager-core--save-timer
               (claude-manager-timer-pending-p claude-manager-core--save-timer))
    (setq claude-manager-core--save-timer
          (claude-manager-run-at 0 #'claude-manager-core--save-now))))

(defun claude-manager-core--manual-name-p (session)
  "Return non-nil if the user gave SESSION a name."
  (let ((name (claude-manager-session-name session)))
    (and (stringp name) (not (string-empty-p name)))))

(defun claude-manager-core--on-exit (session handle)
  "Follow the end of HANDLE, the process of SESSION.
A remote session whose ssh exited 255 lost its connection; one that exited 3
failed to unlock the keychain, so the password it used is forgotten."
  ;; The handle of an earlier run must not end the current one.
  (when (eq handle (claude-manager-session-handle session))
    (when (claude-manager-core--remote-p session)
      (let ((status (claude-manager-host-exit-status handle)))
        (setf (claude-manager-session-lost-connection session)
              (eql status 255))
        (when (eql status 3)
          (claude-manager-core--forget-password
           (ignore-errors
             (plist-get (claude-manager-remote--parse
                         (claude-manager-session-dir session))
                        :host))))))
    (claude-manager-events-apply session (list :name 'process-exit))))

(defun claude-manager-core--place (session)
  "Return the place that names the buffer of SESSION.
Host and directory name for a remote session, else the directory name."
  (let ((remote (and (claude-manager-core--remote-p session)
                     (ignore-errors
                       (claude-manager-remote--parse
                        (claude-manager-session-dir session))))))
    (if remote
        (format "%s:%s" (plist-get remote :host)
                (claude-manager-naming--leaf (plist-get remote :path)))
      (claude-manager-naming--leaf (or (claude-manager-session-dir session) "")))))

(defun claude-manager-core--sync-buffer-name (session)
  "Name the terminal buffer of SESSION after its manual name or title.
Do nothing when it has no live buffer or the buffer already has the name."
  (let ((buf (let ((handle (claude-manager-session-handle session)))
               (and handle (claude-manager-host-buffer handle)))))
    (when (buffer-live-p buf)
      (let* ((name (claude-manager-session-name session))
             (title (claude-manager-session-title session))
             (part (cond ((claude-manager-core--manual-name-p session) name)
                         ((and (stringp title) (not (string-empty-p title)))
                          title)))
             (wanted (generate-new-buffer-name
                      (claude-manager-naming-buffer-name
                       (claude-manager-core--place session) part)
                      (buffer-name buf))))
        (unless (equal wanted (buffer-name buf))
          (with-current-buffer buf (rename-buffer wanted)))))))

(defun claude-manager-core--set-title (session title)
  "Keep TITLE, a clean string or nil, as the title of SESSION if it is new.
The registry save and the redraw are deferred."
  (when (and title (not (equal title (claude-manager-session-title session))))
    (setf (claude-manager-session-title session) title)
    (claude-manager-core--schedule-save)
    (claude-manager-events-schedule-redraw)
    (claude-manager-core--sync-buffer-name session)))

(defun claude-manager-core--follow-mark (session title)
  "Tell SESSION that work resumed when the mark of TITLE says so."
  (pcase (claude-manager-naming-title-mark title)
    ('idle (setf (claude-manager-session-title-idle session) t))
    ;; Only a change from the idle mark counts: hooks and titles travel apart,
    ;; so a working mark can arrive after the dialog it preceded has opened.
    ('working
     (when (claude-manager-session-title-idle session)
       (setf (claude-manager-session-title-idle session) nil)
       (claude-manager-events-apply session (list :name 'work-resumed))))))

(defun claude-manager-core--on-title (session handle title)
  "Follow TITLE, the raw terminal title of HANDLE, the process of SESSION.
Ignored when SESSION is gone or HANDLE is not its current, live process."
  (when (and (eq session (claude-manager-session-get
                          (claude-manager-session-id session)))
             (eq handle (claude-manager-session-handle session))
             (claude-manager-host-live-p handle))
    (condition-case err
        (progn
          (claude-manager-core--follow-mark session title)
          (claude-manager-core--set-title
           session (claude-manager-naming-clean-title title)))
      (error
       (display-warning
        'claude-manager
        (format "Title update of session %s failed: %s"
                (claude-manager-session-id session)
                (error-message-string err))
        :warning)))))

(defun claude-manager-core--start (session backend dir args)
  "Start SESSION's process with BACKEND in DIR with ARGS and wire its exit.
A session started before is restarted, so its terminal buffer is reused.
Signal `user-error' if it cannot start."
  (let* ((id (claude-manager-session-id session))
         (previous (claude-manager-session-handle session))
         (handle (condition-case err
                     (if previous
                         (claude-manager-host-restart
                          backend previous id dir args)
                       (claude-manager-host-start backend id dir args))
                   (error (user-error "Cannot start claude: %s"
                                      (error-message-string err))))))
    (setf (claude-manager-session-handle session) handle
          (claude-manager-session-title-idle session) nil)
    (claude-manager-host-on-exit
     handle (lambda (_) (claude-manager-core--on-exit session handle)))
    (claude-manager-host-on-title
     handle (lambda (title) (claude-manager-core--on-title session handle title)))
    (claude-manager-core--sync-buffer-name session)
    handle))

(defun claude-manager-core--launch (session programs args &optional extra)
  "Start SESSION's process with ARGS, the hook settings, then EXTRA.
PROGRAMS is the plist of `claude-manager-hooks-programs'.
Wire its exit; signal `user-error' if it cannot start."
  (let ((id (claude-manager-session-id session)))
    (claude-manager-core--start
     session (claude-manager-core--backend) (claude-manager-session-dir session)
     (append args (list "--settings"
                        (claude-manager-hooks-settings-json
                         id (claude-manager-channel-ensure) programs))
             extra))))

;;; Operations

;; Creating and resuming a session are chains of steps with callbacks
;; (see `claude-manager-op').  Each step runs through `--op-run', which does
;; nothing when its operation is no longer the current one of the session, so
;; the late callback of a cancelled operation is harmless.  A decision of the
;; user pauses the operation (`--op-ask'); R on its row answers it.

(defconst claude-manager-core--busy-text
  "This session already has an operation in progress")

(defconst claude-manager-core--cancelled-text "Operation cancelled")

(defconst claude-manager-core--expired-text
  "The confirmation expired; the session was not resumed")

(defun claude-manager-core-check-idle (id)
  "Signal a `user-error' if session ID has an operation in progress."
  (when (claude-manager-operation-get id)
    (user-error "%s" claude-manager-core--busy-text)))

(defun claude-manager-core--op-id (op)
  "Return the id of the session of OP."
  (claude-manager-session-id (claude-manager-op-session op)))

(defun claude-manager-core--op-current-p (op)
  "Return non-nil if OP is the operation in progress on its session."
  (eq op (claude-manager-operation-get (claude-manager-core--op-id op))))

(defun claude-manager-core--op-set-step (op step)
  "Show STEP for OP in the panel."
  (when (claude-manager-core--op-current-p op)
    (claude-manager-operation-set-step (claude-manager-core--op-id op) step)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-core--abort-process (proc)
  "End the process PROC of a step, with its children, without calling back."
  (when proc
    (if-let* ((abort (process-get proc 'claude-manager-abort)))
        (funcall abort)
      (claude-manager-remote--kill-group proc))))

(defun claude-manager-core--op-begin (session type step callback)
  "Start an operation of TYPE on SESSION showing STEP; return it.
CALLBACK is that of the caller.  Signal a `user-error' if there is one already."
  (let ((id (claude-manager-session-id session)))
    (claude-manager-core-check-idle id)
    (let ((op (claude-manager-op--make :type type :session session
                                       :callback callback)))
      (claude-manager-operation-put id op)
      (claude-manager-operation-set-error id nil)
      (claude-manager-operation-set-step id step)
      (claude-manager-events-schedule-redraw)
      op)))

(defun claude-manager-core--op-release (op)
  "Make OP no longer current: stop its timer and process, clear its step.
Return non-nil if it was the current one."
  (when (claude-manager-core--op-current-p op)
    (let ((id (claude-manager-core--op-id op))
          (proc (claude-manager-op-process op)))
      (claude-manager-operation-drop id)
      (claude-manager-operation-set-step id nil)
      (claude-manager-cancel-timer (claude-manager-op-timer op))
      (setf (claude-manager-op-timer op) nil
            (claude-manager-op-process op) nil
            (claude-manager-op-pause op) nil)
      (claude-manager-core--abort-process proc)
      t)))

(defun claude-manager-core--op-finish (op status &optional err after-release)
  "End OP with STATUS (`ok', `error', `cancelled' or `declined') and ERR.
Do nothing if OP is not the current one.  AFTER-RELEASE, a function, runs once
the operation is gone and before the caller hears of it.  An ERR is shown with
`message'; the error of a failed operation stays in the tooltip of its row.  A
session whose creation did not end `ok' is removed."
  (when (claude-manager-core--op-release op)
    (let ((session (claude-manager-op-session op))
          (id (claude-manager-core--op-id op)))
      (if (and (eq (claude-manager-op-type op) 'create)
               (not (eq status 'ok)))
          ;; Its row goes away, and with it the place the error would show.
          (claude-manager-session-remove id)
        (when (eq status 'error)
          (claude-manager-operation-set-error id err)))
      (when after-release (funcall after-release))
      (claude-manager-events-schedule-redraw)
      (when err (message "%s" err))
      (when-let* ((callback (claude-manager-op-callback op)))
        (funcall callback status session err)))))

(defun claude-manager-core--op-run (op fn)
  "Call FN for a step of OP if OP is current; an error ends OP with `error'."
  (when (claude-manager-core--op-current-p op)
    (condition-case err
        (funcall fn)
      (error (claude-manager-core--op-finish
              op 'error (error-message-string err))))))

(defun claude-manager-core--op-start (op fn)
  "Call FN, the first step of OP; if it signals, forget OP and signal again."
  (condition-case err
      (funcall fn)
    (error
     (when (claude-manager-core--op-release op)
       (when (eq (claude-manager-op-type op) 'create)
         (claude-manager-session-remove (claude-manager-core--op-id op)))
       (claude-manager-events-schedule-redraw))
     (signal (car err) (cdr err)))))

(defun claude-manager-core--op-preflight (op remote claude-id resume sock-id then)
  "Run the preflight of REMOTE for OP and call THEN with its plist.
An error of the preflight ends OP.  CLAUDE-ID, RESUME and SOCK-ID are as in
`claude-manager-remote--preflight'."
  (setf (claude-manager-op-process op)
        (claude-manager-remote--preflight
         remote claude-id resume sock-id
         (lambda (pre err)
           (setf (claude-manager-op-process op) nil)
           (claude-manager-core--op-run
            op (lambda ()
                 (if err
                     (claude-manager-core--op-finish op 'error err)
                   (funcall then pre))))))))

(defun claude-manager-core--op-arm-expiry (op)
  "Cancel OP when `claude-manager-core--confirm-timeout' seconds pass."
  (setf (claude-manager-op-timer op)
        (claude-manager-run-at
         claude-manager-core--confirm-timeout
         (lambda ()
           (setf (claude-manager-op-timer op) nil)
           (claude-manager-core--op-finish
            op 'cancelled claude-manager-core--expired-text)))))

(defun claude-manager-core--op-working-step (op)
  "Return the step OP shows while it works: STARTING or RESUMING."
  (if (eq (claude-manager-op-type op) 'create) 'starting 'resuming))

(defun claude-manager-core--op-pause (op question decline continue &optional ask)
  "Pause OP in CONFIRM until the user answers QUESTION with R on its row.
Without ASK, the question is asked with `y-or-n-p': yes calls CONTINUE, no ends
OP `declined' with the text DECLINE.  With ASK, a function that reads the
answer (a hidden password), CONTINUE is called with what it returns."
  (setf (claude-manager-op-pause op)
        (list :question question :decline decline :continue continue :ask ask))
  (claude-manager-core--op-set-step op 'confirm)
  (claude-manager-core--op-arm-expiry op)
  (message "%s" (format "\"%s\": %s Press R in the panel to answer or k to cancel."
                        (claude-manager-naming-effective-name
                         (claude-manager-op-session op))
                        (string-trim question))))

(defun claude-manager-core--op-ask (op question decline continue)
  "Decide whether OP may go on, following `claude-manager-resume-stop-running'.
t calls CONTINUE; nil ends OP `declined' with the text DECLINE; any other value
pauses OP in CONFIRM until the user answers QUESTION with R on its row, which
then calls CONTINUE, or ends OP `declined' with DECLINE."
  (cond
   ((eq claude-manager-resume-stop-running t) (funcall continue))
   ((null claude-manager-resume-stop-running)
    (claude-manager-core--op-finish op 'declined decline))
   (t (claude-manager-core--op-pause op question decline continue))))

(defun claude-manager-core-answer (id)
  "Ask the question the paused operation of session ID waits for; go on.
The expiry is cancelled while the question is open and armed again if the user
quits it, so the pause stays.  The operation leaves CONFIRM as soon as the
answer is accepted.  Signal a `user-error' if ID is not paused."
  (let* ((op (claude-manager-operation-get id))
         (pause (and op (claude-manager-op-pause op))))
    (unless pause (user-error "%s" claude-manager-core--busy-text))
    (claude-manager-cancel-timer (claude-manager-op-timer op))
    (setf (claude-manager-op-timer op) nil)
    (let* ((ask (plist-get pause :ask))
           (answer (condition-case nil
                       (if ask
                           (funcall ask)
                         (y-or-n-p (plist-get pause :question)))
                     (quit (when (claude-manager-core--op-current-p op)
                             (claude-manager-core--op-arm-expiry op))
                           (signal 'quit nil)))))
      (when (claude-manager-core--op-current-p op)
        (setf (claude-manager-op-pause op) nil)
        (if (or ask answer)
            (progn (claude-manager-core--op-set-step
                    op (claude-manager-core--op-working-step op))
                   (claude-manager-core--op-run
                    op (if ask
                           (lambda () (funcall (plist-get pause :continue) answer))
                         (plist-get pause :continue))))
          (claude-manager-core--op-finish op 'declined
                                          (plist-get pause :decline)))))))

(defun claude-manager-core-cancel-operation (id)
  "Cancel the operation in progress on session ID; return nil if there is none.
A paused one ends `declined' with its refusal text; any other, `cancelled'.
Its process and timer are stopped."
  (when-let* ((op (claude-manager-operation-get id)))
    (if-let* ((pause (claude-manager-op-pause op)))
        (claude-manager-core--op-finish op 'declined (plist-get pause :decline))
      (claude-manager-core--op-finish op 'cancelled
                                      claude-manager-core--cancelled-text))
    t))

(defun claude-manager-core--drop-operations ()
  "Forget every operation, stopping its work; used when the manager restarts.
Each is released before its process is aborted, so no callback acts."
  (let (ops)
    (maphash (lambda (_id op) (push op ops)) claude-manager--operations)
    (mapc #'claude-manager-core--op-release ops))
  (clrhash claude-manager--operations)
  (clrhash claude-manager--operation-steps)
  (clrhash claude-manager--operation-errors))

;;; Remote sessions

(defun claude-manager-core--password-key (host)
  "Return the `password-cache' key of the keychain password of HOST."
  (format "claude-manager:%s" host))

(defun claude-manager-core--forget-password (host)
  "Drop the cached keychain password of HOST, if any."
  (when host
    (password-cache-remove (claude-manager-core--password-key host))))

(defun claude-manager-core--op-keychain (op remote pre then)
  "Call THEN with the verified keychain password of REMOTE for OP, or nil.
PRE is the preflight plist: THEN gets nil at once when the keychain is not
locked.  A remembered password is verified in the background; otherwise OP
pauses in CONFIRM and R asks it, hidden.  The password is cached only once it
works; a wrong one is forgotten and ends OP with an error naming the host."
  (if (not (eq (plist-get pre :auth) 'locked))
      (funcall then nil)
    (let* ((host (plist-get remote :host))
           (key (claude-manager-core--password-key host))
           (prompt (format "Keychain password for %s: " host))
           (cached (password-read-from-cache key)))
      (cl-labels
          ((fail ()
             (password-cache-remove key)
             (claude-manager-core--op-finish
              op 'error
              (format "Could not unlock the keychain of %s with that password"
                      host)))
           (verify (password)
             ;; Typed in a terminal, a control character would edit or
             ;; interrupt instead of being part of the password.
             (if (or (not (stringp password)) (string-empty-p password)
                     (string-match-p "[\x00-\x1f\x7f]" password))
                 (fail)
               (setf (claude-manager-op-process op)
                     (claude-manager-remote--verify-password
                      remote password
                      (lambda (ok)
                        (setf (claude-manager-op-process op) nil)
                        (claude-manager-core--op-run
                         op (lambda ()
                              (if (not ok)
                                  (fail)
                                ;; The cache wipes its string when it forgets it.
                                (password-cache-add key (copy-sequence password))
                                (funcall then password))))))))))
        (if cached
            (verify (copy-sequence cached))
          (claude-manager-core--op-pause
           op prompt (format "The keychain of %s was not unlocked" host) #'verify
           (lambda ()
             (let ((password (password-read prompt key)))
               (and (stringp password) (copy-sequence password))))))))))

(defun claude-manager-core--remote-name (remote path)
  "Return the TRAMP name of PATH on REMOTE, the plist of `--parse'."
  (format "/ssh:%s%s%s:%s"
          (if (plist-get remote :user) (concat (plist-get remote :user) "@") "")
          (plist-get remote :host)
          (if (plist-get remote :port) (concat "#" (plist-get remote :port)) "")
          path))

(defun claude-manager-core--remote-tags (dir toplevel)
  "Return the tags of a remote session in DIR inside git TOPLEVEL (or nil).
The same rule as `claude-manager-naming-tags', without touching the host."
  (if (and toplevel (not (equal toplevel dir)))
      (list (claude-manager-naming--leaf toplevel)
            (claude-manager-naming--leaf dir))
    (list (claude-manager-naming--leaf (or toplevel dir)))))

(defun claude-manager-core--socket-suffix ()
  "Return 8 random hexadecimal characters."
  (mapconcat (lambda (b) (format "%02x" b))
             (claude-manager--random-bytes 4) ""))

(defun claude-manager-core--remote-script (socket pre dir args password)
  "Return the `sh' script that runs claude with ARGS in DIR on the host.
SOCKET is the forwarded socket and PRE the preflight plist.  PASSWORD
non-nil means that the keychain password will be typed in the terminal
when `security' asks for it; its value is not part of the script."
  (let ((q #'claude-manager-remote--quote)
        (security (plist-get pre :security)))
    (string-join
     (delq
      nil
      (list
       (format "sock=%s" (funcall q socket))
       ;; sh may not lead its group nor be a child of the ssh server (a login
       ;; shell that does not exec): watch the parent of the group leader.
       "g=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')"
       "case $g in ''|*[!0-9]*) g=$$ ;; esac"
       "p=$(ps -o ppid= -p \"$g\" 2>/dev/null | tr -d ' ')"
       "case $p in ''|*[!0-9]*) p=$PPID ;; esac"
       ;; The watcher: when the ssh server process is gone, end the group.
       (concat "( trap 'kill $s 2>/dev/null; exit 0' TERM; "
               (format "while kill -0 \"$p\" 2>/dev/null; do sleep %d & s=$!; wait \"$s\"; done; "
                       claude-manager-core--watcher-poll)
               (format "rm -f \"$sock\"; trap '' HUP; kill -HUP -$g; sleep %d; kill -KILL -$g ) &"
                       claude-manager-core--watcher-grace))
       "w=$!"
       "trap 'kill \"$w\" 2>/dev/null; rm -f \"$sock\"' EXIT"
       ;; Over -tt, macOS `security' reads the password from the terminal and
       ;; ignores stdin: with nothing to type, run it without the controlling
       ;; terminal (perl ships with macOS; without perl it runs as is).
       (and security (not password)
            (concat "nt() { if command -v perl >/dev/null 2>&1; then "
                    "perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' \"$@\"; "
                    "else \"$@\"; fi; }"))
       (cond
        ((null security) nil)
        ((null password)
         (format "nt %s unlock-keychain </dev/null >/dev/null 2>&1"
                 (funcall q security)))
        (t
         (string-join
          (list
           ;; Nothing that reaches the terminal before `security' asks is shown.
           "stty -echo"
           (format "%s unlock-keychain; e=$?" (funcall q security))
           "stty echo"
           (format "[ \"$e\" = 0 ] && %s auth status </dev/null 2>/dev/null | grep -Eq %s || { echo 'claude-manager: keychain-unlock-failed'; exit 3; }"
                   (funcall q (plist-get pre :claude))
                   (funcall q "\"loggedIn\"[[:space:]]*:[[:space:]]*true")))
          "\n")))
       (format "cd %s && TERM=%s COLORTERM=truecolor %s %s"
               (funcall q dir) (funcall q claude-manager-remote-term)
               (funcall q (plist-get pre :claude))
               (mapconcat q args " "))))
     "\n")))

(defun claude-manager-core--remote-launch (session remote pre args extra password)
  "Start remote SESSION through ssh and wire its exit.
REMOTE is the plist of `claude-manager-remote--parse', PRE that of the
preflight, ARGS the arguments of claude before `--settings' and EXTRA those
after.  PASSWORD, when non-nil, is typed in the terminal once, if the host
asks for it."
  (let* ((channel (claude-manager-channel-ensure))
         (id (claude-manager-session-id session))
         (socket (format "%s/.cache/claude-manager/%s-%s.sock"
                         (plist-get pre :home) id
                         (claude-manager-core--socket-suffix)))
         (settings (claude-manager-remote--settings id socket pre))
         (script (claude-manager-core--remote-script
                  socket pre (plist-get pre :dir)
                  (append args (list "--settings" settings) extra)
                  password))
         (user (plist-get remote :user))
         (port (plist-get remote :port)))
    (let ((handle
           (claude-manager-core--start
            session
            (claude-manager-core--remote-backend
             (format "%s:%s" (plist-get remote :host)
                     (file-name-nondirectory
                      (directory-file-name (plist-get pre :dir)))))
            (expand-file-name "~/")
            (append (list "-tt"
                          "-o" "ExitOnForwardFailure=yes"
                          "-o" "ServerAliveInterval=15"
                          "-o" "ServerAliveCountMax=3"
                          "-o" (format "ConnectTimeout=%d"
                                       claude-manager-core--ssh-connect-timeout)
                          "-R" (concat socket ":" channel))
                    (and port (list "-p" port))
                    (and user (list "-l" user))
                    (list (plist-get remote :host) "--"
                          (claude-manager-remote--login-command script))))))
      ;; Armed before Emacs reads anything, so the prompt cannot be missed.
      (when password
        (claude-manager-host-answer-prompt
         handle "password to unlock [^\r\n]*: \\'" password
         claude-manager-core--password-prompt-timeout))
      handle)))

(defun claude-manager-core--create-remote-launch (op remote pre)
  "Launch the session of OP, a creation on REMOTE whose preflight gave PRE."
  (claude-manager-core--op-keychain
   op remote pre
   (lambda (password)
     (let* ((session (claude-manager-op-session op))
            (id (claude-manager-session-id session))
            (real (plist-get pre :dir))
            (now (claude-manager-now)))
       (setf (claude-manager-session-dir session)
             (claude-manager-core--remote-name remote real)
             (claude-manager-session-tags session)
             (claude-manager-core--remote-tags real (plist-get pre :toplevel))
             (claude-manager-session-state session) 'idle
             (claude-manager-session-changed-at session) now
             (claude-manager-session-created session) now)
       (claude-manager-core--remote-launch
        session remote pre (list "--session-id" id) nil password)
       (claude-manager-core--op-finish op 'ok nil #'claude-manager-core--save)))))

(defun claude-manager-core--create-remote (path callback)
  "Start a new session in the remote directory PATH; return it at once.
The session is in the registry in memory, as dead, until the preflight is
done; it is saved when Claude Code is launched and removed if that fails.
CALLBACK is that of the caller."
  (let* ((remote (claude-manager-remote--parse path))
         (id (claude-manager-uuid))
         (now (claude-manager-now))
         (session (make-claude-manager-session
                   :id id :claude-session-id id :dir path
                   :state 'dead :changed-at now :created now)))
    (claude-manager-session-register session)
    (let ((op (claude-manager-core--op-begin session 'create 'starting callback)))
      (claude-manager-core--op-start
       op (lambda ()
            (claude-manager-core--op-preflight
             op remote id nil nil
             (lambda (pre)
               (claude-manager-core--create-remote-launch op remote pre))))))
    session))

(defun claude-manager-core--end-orphan-script (pgid)
  "Return the shell script that ends the process group PGID.
It sends TERM, waits up to `claude-manager-core--end-orphan-wait' seconds and
exits 1 if the group is still there.  The negative pid is given without `--':
dash rejects that form."
  (format (concat "kill -TERM -%d 2>/dev/null\n"
                  "i=0\n"
                  "while kill -0 -%d 2>/dev/null && [ $i -lt %d ]; do\n"
                  "  sleep 0.2; i=$((i + 1))\n"
                  "done\n"
                  "if kill -0 -%d 2>/dev/null; then exit 1; fi\n"
                  "exit 0")
          pgid pgid (* claude-manager-core--end-orphan-wait 5) pgid))

(defun claude-manager-core--op-remote-call (op remote script failure then)
  "Run SCRIPT on REMOTE in the background as a step of OP, showing STOPPING.
The ssh call is capped at `claude-manager-core--remote-call-cap' seconds.  When
it ends with 0, call THEN with its stdout; otherwise OP ends with an error, the
text FAILURE."
  (claude-manager-core--op-set-step op 'stopping)
  (setf (claude-manager-op-process op)
        (claude-manager-remote--run-async
         remote (claude-manager-remote--login-command script) nil
         claude-manager-core--remote-call-cap
         (lambda (exit stdout _stderr)
           (setf (claude-manager-op-process op) nil)
           (claude-manager-core--op-run
            op (lambda ()
                 (if (eql exit 0)
                     (funcall then stdout)
                   (claude-manager-core--op-finish op 'error failure))))))))

(defun claude-manager-core--end-orphan (op remote pgid then)
  "End the process group PGID on REMOTE for OP: TERM, then wait; call THEN.
The script waits up to `claude-manager-core--end-orphan-wait' seconds; OP ends
with an error if the group is still there or the call is not done in
`claude-manager-core--remote-call-cap' seconds."
  (claude-manager-core--op-remote-call
   op remote (claude-manager-core--end-orphan-script pgid)
   (format "Could not end the active conversation on %s"
           (plist-get remote :host))
   (lambda (_stdout) (funcall then))))

(defun claude-manager-core--stop-background-script
    (claude jq timeout short-id claude-id root-id)
  "Return the sh script that stops the background session SHORT-ID.
It runs CLAUDE stop under TIMEOUT `--stop-script-stop-timeout' seconds, then
waits up to `--stop-script-wait' seconds for JQ to confirm that the list of
`agents', each read under TIMEOUT `--stop-script-agents-timeout' seconds, no
longer holds a background session of CLAUDE-ID.  A failed or unreadable list
counts as still running.  Exit 0 if gone, else 1.  Once it is gone, print
`target=ID', the conversation to resume of the chain that starts at ROOT-ID,
read then because the stopped session may have had its first turn meanwhile.
The whole script runs under
TIMEOUT `--stop-script-cap' seconds (all `claude-manager-core' variables), so
it ends by itself, with a status other than 0, before the ssh cap.  The inner
timeouts use `--foreground' so they stay in the process group the outer one
terminates, and no hung `claude' outlives the script."
  (let* ((q #'claude-manager-remote--quote)
         (inner
          (concat
           claude-manager-remote--chain-function "\n"
           (format "%s --foreground %d %s stop %s </dev/null >/dev/null 2>&1\n"
                   (funcall q timeout) claude-manager-core--stop-script-stop-timeout
                   (funcall q claude) (funcall q short-id))
           (format (concat "i=0\n"
                           "while [ $i -lt %d ]; do\n"
                           "  l=$(%s --foreground %d %s agents --json </dev/null 2>/dev/null) &&\n"
                           "    printf '%%s' \"$l\" | %s -e --arg s %s"
                           " 'type == \"array\" and"
                           " (any(.[]; .kind == \"background\" and .sessionId == $s) | not)'"
                           " >/dev/null 2>&1 &&\n"
                           "    { claude_manager_chain %s %s; echo \"target=$target\"; exit 0; }\n"
                           "  sleep 0.2; i=$((i + 1))\n"
                           "done\n"
                           "exit 1")
                   (* claude-manager-core--stop-script-wait 5)
                   (funcall q timeout) claude-manager-core--stop-script-agents-timeout
                   (funcall q claude) (funcall q jq) (funcall q claude-id)
                   (funcall q root-id) (funcall q jq)))))
    (format "exec %s %d sh -c %s" (funcall q timeout)
            claude-manager-core--stop-script-cap (funcall q inner))))

(defun claude-manager-core--stop-remote-background (op remote pre root-id then)
  "Stop the background session on REMOTE for OP, then call THEN.
PRE is its preflight and ROOT-ID the stored conversation.  THEN gets the
conversation to resume, the one of PRE when the script names none.  One ssh
call, capped at `claude-manager-core--remote-call-cap' seconds; OP ends with an
error if the session is still there."
  (let ((short-id (plist-get pre :background)))
    (claude-manager-core--op-remote-call
     op remote
     (claude-manager-core--stop-background-script
      (plist-get pre :claude) (plist-get pre :jq) (plist-get pre :timeout)
      short-id (plist-get pre :background-claude-id) root-id)
     (format "Could not stop the background session %s on %s"
             short-id (plist-get remote :host))
     (lambda (stdout)
       (let ((target (alist-get "target"
                                (claude-manager-remote--parse-output stdout)
                                nil nil #'equal)))
         (funcall then
                  (if (and target
                           (string-match-p claude-manager-remote--id-regexp target))
                      target
                    (plist-get pre :target))))))))

(defun claude-manager-core--background-texts (short-id host)
  "Return (QUESTION . REFUSAL) for background session SHORT-ID, on HOST or nil."
  (let ((where (if host (format " on %s" host) "")))
    (cons (format "The conversation is still in the background (%s)%s. Stop it and resume it here? "
                  short-id where)
          (format "The conversation is still in the background%s: open it with \"claude attach %s\""
                  where short-id))))

(defun claude-manager-core--orphan-texts (host)
  "Return (QUESTION . REFUSAL) for the live process of the conversation on HOST."
  (cons (format "The conversation is still active on %s. End it and resume it here? "
                host)
        (format "The conversation is still active on %s" host)))

(defun claude-manager-core--await-remote-end (op remote claude-id pre then)
  "Call THEN with PRE, asked again until the killed session of OP has ended.
Killing the local ssh does not end the process on the host at once: its
watcher does within seconds.  The preflight is repeated every second, on
REMOTE for conversation CLAUDE-ID, until the grace period after the kill is
over; PRE then still names the orphan."
  (let* ((session (claude-manager-op-session op))
         (id (claude-manager-session-id session))
         (killed (gethash id claude-manager-core--killed-at)))
    (if (and (plist-get pre :orphan) killed
             (< (claude-manager-now) (+ killed claude-manager-core--kill-grace)))
        (setf (claude-manager-op-timer op)
              (claude-manager-run-at
               1 (lambda ()
                   (setf (claude-manager-op-timer op) nil)
                   (claude-manager-core--op-run
                    op (lambda ()
                         (claude-manager-core--op-preflight
                          op remote claude-id t id
                          (lambda (pre)
                            (claude-manager-core--await-remote-end
                             op remote claude-id pre then))))))))
      (funcall then pre))))

(defun claude-manager-core--resumed (op claude-id)
  "End OP, a resume whose launch of conversation CLAUDE-ID succeeded."
  (let ((session (claude-manager-op-session op)))
    (unless (equal claude-id (claude-manager-session-claude-session-id session))
      (setf (claude-manager-session-claude-session-id session) claude-id)
      (claude-manager-core--schedule-save))
    (setf (claude-manager-session-lost-connection session) nil)
    (claude-manager-events-apply session (list :name 'resume))
    (claude-manager-core--op-finish op 'ok)))

(defun claude-manager-core--resume-remote-launch (op remote claude-id pre)
  "Relaunch the session of OP on REMOTE, continuing conversation CLAUDE-ID.
PRE is its preflight, which says in which conversation CLAUDE-ID went on.  The
keychain is unlocked first; a background session or live process of the
conversation on the host is ended next, if the user agrees."
  (claude-manager-core--op-keychain
   op remote pre
   (lambda (password)
     (let* ((session (claude-manager-op-session op))
            (host (plist-get remote :host))
            (pgid (plist-get pre :orphan))
            (background (plist-get pre :background))
            (target (plist-get pre :target)))
       (cl-labels
           ((launch ()
              (claude-manager-core--op-set-step op 'resuming)
              (claude-manager-core--remote-launch
               session remote pre (list "--resume" target)
               (and (claude-manager-core--manual-name-p session)
                    (list "--name" (claude-manager-session-name session)))
               password)
              (claude-manager-core--resumed op target))
            (end-orphan ()
              (if pgid
                  (pcase-let ((`(,question . ,decline)
                               (claude-manager-core--orphan-texts host)))
                    (claude-manager-core--op-ask
                     op question decline
                     (lambda ()
                       (claude-manager-core--end-orphan
                        op remote pgid #'launch))))
                (launch)))
            (stop-background ()
              (if background
                  (pcase-let ((`(,question . ,decline)
                               (claude-manager-core--background-texts background host)))
                    (claude-manager-core--op-ask
                     op question decline
                     (lambda ()
                       (claude-manager-core--stop-remote-background
                        op remote pre claude-id
                        (lambda (stopped)
                          (setq target stopped)
                          (end-orphan))))))
                (end-orphan))))
         (stop-background))))))

(defun claude-manager-core--resume-remote (session claude-id callback)
  "Relaunch the remote SESSION, continuing conversation CLAUDE-ID; return at once.
CALLBACK is that of the caller."
  (let* ((remote (claude-manager-remote--parse
                  (claude-manager-session-dir session)))
         (op (claude-manager-core--op-begin session 'resume 'resuming callback)))
    (claude-manager-core--op-start
     op (lambda ()
          (claude-manager-core--op-preflight
           op remote claude-id t (claude-manager-session-id session)
           (lambda (pre)
             (claude-manager-core--await-remote-end
              op remote claude-id pre
              (lambda (pre)
                (claude-manager-core--resume-remote-launch
                 op remote claude-id pre)))))))))

(defun claude-manager-create (dir &optional callback)
  "Start a new Claude session in directory DIR and return it.
DIR may be a TRAMP name `/ssh:HOST:PATH': claude then runs on that host, the
session is returned at once, still being created, and the work goes on without
blocking Emacs.  A local session is returned already launched, unless its `nc'
has not been checked yet: then it too is returned while still being created.
CALLBACK, if given, is called once with (STATUS SESSION ERR), STATUS being
`ok', `error', `cancelled' or `declined' and ERR the text of the error or nil.
Whatever can be detected at once signals a `user-error'."
  (if (file-remote-p dir)
      (claude-manager-core--create-remote dir callback)
    (claude-manager-core--create-local dir callback)))

(defun claude-manager-core--create-local (dir callback)
  "Start a new Claude session in the local directory DIR and return it.
While its `nc' is being checked the session is in the registry in memory, as
dead; it is saved when Claude Code is launched and removed if that fails.
CALLBACK is that of the caller."
  (let ((dir (directory-file-name (expand-file-name dir))))
    (unless (file-directory-p dir)
      (user-error "No such directory: %s" dir))
    (let* ((programs (claude-manager-hooks-programs))
           (id (claude-manager-uuid))
           (now (claude-manager-now))
           (session (make-claude-manager-session
                     :id id :claude-session-id id :dir dir
                     :tags (claude-manager-naming-tags dir)
                     :state 'dead :changed-at now :created now)))
      (claude-manager-session-register session)
      (let ((op (claude-manager-core--op-begin session 'create 'starting callback)))
        (claude-manager-core--op-start
         op (lambda ()
              (claude-manager-core--op-check-nc
               op programs
               (lambda ()
                 (let ((now (claude-manager-now)))
                   (setf (claude-manager-session-state session) 'idle
                         (claude-manager-session-changed-at session) now
                         (claude-manager-session-created session) now))
                 (claude-manager-core--launch
                  session programs (list "--session-id" id))
                 ;; Claude is running: a failed save only warns.
                 (claude-manager-core--op-finish
                  op 'ok nil #'claude-manager-core--save-now))))))
      session)))

(defun claude-manager-core--run-local-async (argv timeout callback)
  "Run the program ARGV in the background, with no stdin and stderr dropped.
Return the process at once; it is the only one started.  CALLBACK is called
exactly once with (EXIT STDOUT), EXIT being nil when a signal ended it or it
took more than TIMEOUT seconds and was killed, with its children.  Calling the
function in the process property `claude-manager-abort' ends the call at once,
as a timeout does."
  (let* ((out (generate-new-buffer " *claude-manager-local*"))
         (done nil) (timer nil) (proc nil))
    (cl-labels
        ((finish (exit)
           (unless done
             (setq done t)
             (claude-manager-cancel-timer timer)
             (let ((stdout (with-current-buffer out (buffer-string))))
               (claude-manager-remote--kill-group proc)
               (kill-buffer out)
               (funcall callback exit stdout)))))
      (condition-case failure
          (setq proc (make-process
                      :name "claude-manager-local"
                      :buffer out
                      :command (append (list "sh" "-c" "exec \"$@\" 2>/dev/null </dev/null" "sh")
                              argv)
                      :connection-type 'pipe :noquery t
                      :coding 'utf-8
                      :sentinel (lambda (p _event)
                                  (unless (process-live-p p)
                                    ;; A signal is no exit: its number is not
                                    ;; a status.
                                    (finish (and (eq (process-status p) 'exit)
                                                 (process-exit-status p)))))))
        (error (kill-buffer out) (signal (car failure) (cdr failure))))
      (process-put proc 'claude-manager-abort (lambda () (finish nil)))
      (setq timer (claude-manager-run-at timeout (lambda () (finish nil))))
      proc)))

(defun claude-manager-core--op-local-call (op claude args then)
  "Run CLAUDE with ARGS in the background as a step of OP, capped.
The call ends at `claude-manager-core--agents-timeout' seconds.  THEN is called
with the exit status (nil if it was killed at the cap) and the stdout, as a step
of OP; it does nothing if OP is no longer current."
  (setf (claude-manager-op-process op)
        (claude-manager-core--run-local-async
         (cons claude args) claude-manager-core--agents-timeout
         (lambda (exit stdout)
           (setf (claude-manager-op-process op) nil)
           (claude-manager-core--op-run
            op (lambda () (funcall then exit stdout)))))))

(defun claude-manager-core--op-check-nc (op programs then)
  "Call THEN once the `nc' of PROGRAMS is known to support Unix sockets.
With a known one THEN is called at once.  Otherwise `nc -h' runs in the
background as a step of OP, for `claude-manager-core--nc-timeout' seconds at
most, and an unusable one ends OP with an error."
  (if (eq (claude-manager-hooks-nc-status programs) 'ok)
      (funcall then)
    (let* ((nc (plist-get programs :nc))
           ;; Read before it runs: a program replaced meanwhile is asked again.
           (mtime (file-attribute-modification-time (file-attributes nc))))
      (setf (claude-manager-op-process op)
            (claude-manager-core--run-local-async
             ;; OpenBSD nc prints its help on stderr.
             (list "sh" "-c" "exec \"$0\" -h 2>&1" nc)
             claude-manager-core--nc-timeout
             (lambda (exit output)
               (setf (claude-manager-op-process op) nil)
               (let ((usable (claude-manager-hooks-nc-record
                              nc mtime exit output)))
                 (claude-manager-core--op-run
                  op (lambda ()
                       (if usable
                           (funcall then)
                         (claude-manager-hooks-nc-refuse nc)))))))))))

(defun claude-manager-core--await-local-gone (op claude short-id claude-id deadline then)
  "Poll `agents' of CLAUDE for OP until CLAUDE-ID is no longer in background.
SHORT-ID is the one being stopped.
Call THEN once it is gone.  One query at a time, a poll interval apart on the
injected clock; a failed or unreadable query counts as still running.  OP ends
with an error when DEADLINE passes, the short id being in the text."
  (claude-manager-core--op-local-call
   op claude '("agents" "--json")
   (lambda (exit stdout)
     (cond
      ((and (eql exit 0)
            (ignore-errors (vectorp (json-parse-string stdout)))
            (not (claude-manager-remote--background-id stdout claude-id)))
       (funcall then))
      ((>= (claude-manager-now) deadline)
       (claude-manager-core--op-finish
        op 'error
        (format "Could not stop the background session %s"
                short-id)))
      (t (setf (claude-manager-op-timer op)
               (claude-manager-run-at
                claude-manager-core--background-poll
                (lambda ()
                  (setf (claude-manager-op-timer op) nil)
                  (claude-manager-core--op-run
                   op (lambda ()
                        (claude-manager-core--await-local-gone
                         op claude short-id claude-id deadline then)))))))))))

(defun claude-manager-core--stop-local-async (op claude short-id claude-id then)
  "Stop the background session SHORT-ID of CLAUDE-ID with CLAUDE for OP.
Call THEN once it is gone."
  (claude-manager-core--op-set-step op 'stopping)
  (claude-manager-core--op-local-call
   op claude (list "stop" short-id)
   (lambda (_exit _stdout)
     (claude-manager-core--await-local-gone
      op claude short-id claude-id
      (+ (claude-manager-now) claude-manager-core--background-stop-wait)
      then))))

(defun claude-manager-core--resume-local-launch (op claude-id)
  "Relaunch the local session of OP, continuing conversation CLAUDE-ID.
CLAUDE-ID becomes the conversation of the session."
  (let ((session (claude-manager-op-session op))
        ;; Again: a confirmation may have taken minutes.
        (programs (claude-manager-hooks-programs)))
    (claude-manager-core--op-set-step op 'resuming)
    (claude-manager-core--op-check-nc
     op programs
     (lambda ()
       (claude-manager-core--launch
        session programs
        (list "--resume" claude-id)
        (and (claude-manager-core--manual-name-p session)
             (list "--name" (claude-manager-session-name session))))
       (claude-manager-core--resumed op claude-id)))))

(defun claude-manager-core--resume-local (session claude-id callback)
  "Relaunch the local SESSION, continuing conversation CLAUDE-ID; return at once.
`nc' is checked before anything else.  What is resumed is the conversation
CLAUDE-ID went on in, if it did.  A background session of any of them is
stopped first, if the user agrees.
CALLBACK is that of the caller."
  (let* ((programs (claude-manager-hooks-programs))
         (claude (plist-get programs :claude))
         (op (claude-manager-core--op-begin session 'resume 'resuming callback)))
    (claude-manager-core--op-start
     op (lambda ()
          (claude-manager-core--op-check-nc
           op programs
           (lambda ()
             (claude-manager-core--op-local-call
              op claude '("agents" "--json")
              (lambda (exit stdout)
                (let* ((chain (claude-manager-naming-conversation-chain claude-id))
                       (background (and (eql exit 0)
                                        (claude-manager-remote--background-in-chain
                                         stdout (plist-get chain :chain)))))
                  (if (not background)
                      (claude-manager-core--resume-local-launch
                       op (plist-get chain :target))
                    (pcase-let ((`(,question . ,decline)
                                 (claude-manager-core--background-texts
                                  (car background) nil)))
                      (claude-manager-core--op-ask
                       op question decline
                       (lambda ()
                         (claude-manager-core--stop-local-async
                          op claude (car background) (cdr background)
                          (lambda ()
                            ;; Read again: the copy may have had its first turn.
                            (claude-manager-core--resume-local-launch
                             op (plist-get
                                 (claude-manager-naming-conversation-chain
                                  claude-id)
                                 :target)))))))))))))))))

(defun claude-manager-resume (id &optional callback)
  "Relaunch the dead session with ID, continuing its conversation.
Return the session.  It resumes without blocking Emacs: the row shows the
operation until CALLBACK is called once with (STATUS SESSION ERR), as in
`claude-manager-create'.  Whatever can be detected at once signals a
`user-error', also when the session has an operation in progress."
  (let* ((session (claude-manager-core--session id))
         (claude-id (claude-manager-session-claude-session-id session)))
    (claude-manager-core-check-idle id)
    (unless (eq 'dead (claude-manager-session-state session))
      (user-error "Session is not dead"))
    (unless claude-id
      (user-error "Session has no conversation to resume"))
    (if (claude-manager-core--remote-p session)
        (claude-manager-core--resume-remote session claude-id callback)
      (unless (file-directory-p (or (claude-manager-session-dir session) ""))
        (error "Directory no longer exists: %s" (claude-manager-session-dir session)))
      (claude-manager-core--resume-local session claude-id callback))
    session))

(defun claude-manager-kill (id &optional callback)
  "Terminate the process of the live session with ID, or cancel its operation.
CALLBACK, if given, is called with (ok SESSION nil) once it is done; the
callback of the cancelled operation hears `cancelled', or `declined' if it was
paused."
  (let ((session (claude-manager-core--session id)))
    (cond
     ((claude-manager-core-cancel-operation id))
     ((not (claude-manager-core--live-p session))
      (user-error "Session is not running"))
     (t
      (when (claude-manager-core--remote-p session)
        (puthash id (claude-manager-now) claude-manager-core--killed-at))
      (claude-manager-host-kill (claude-manager-session-handle session))))
    (when callback (funcall callback 'ok session nil))))

(defun claude-manager-forget (id)
  "Remove the dead session with ID from the registry and the disk."
  (let ((session (claude-manager-core--session id)))
    (when (claude-manager-core--live-p session)
      (user-error "Session is still running; kill it first"))
    ;; Its dead terminal goes with it.
    (when-let* ((handle (claude-manager-session-handle session)))
      (claude-manager-host-kill handle))
    (claude-manager-session-remove id)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-rename (id name)
  "Give the session with ID the manual NAME; an empty NAME clears it."
  (let ((session (claude-manager-core--session id)))
    (setf (claude-manager-session-name session)
          (and (stringp name) (not (string-empty-p name)) name))
    (claude-manager-core--save)
    (claude-manager-core--sync-buffer-name session)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-set-tags (id tags)
  "Replace the tags of the session with ID by the list TAGS."
  (let ((session (claude-manager-core--session id)))
    (setf (claude-manager-session-tags session) tags)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-core--apply-transcript (session transcript)
  "Keep what TRANSCRIPT, a plist (:title :usage), says about SESSION.
The title is kept if it is new, also when SESSION has a manual name; the context
percentage if it could be computed.  Do nothing if SESSION is no longer
registered."
  (when (and transcript
             (eq session (claude-manager-session-get
                          (claude-manager-session-id session))))
    (let ((title (plist-get transcript :title))
          (context (claude-manager-naming-context-percent
                    (plist-get transcript :usage)
                    (claude-manager-session-context-window session))))
      (claude-manager-core--set-title
       session (and (stringp title) (claude-manager-naming-clean-title title)))
      (when (and context
                 (not (equal context (claude-manager-session-context session))))
        (setf (claude-manager-session-context session) context)
        (claude-manager-events-schedule-redraw)))))

(defun claude-manager-core--read-remote-transcript (session path)
  "Read the transcript PATH of SESSION on its host, without waiting.
At most one read per session is in flight; failures leave the session as is."
  (let ((id (claude-manager-session-id session))
        (remote (ignore-errors
                  (claude-manager-remote--parse
                   (claude-manager-session-dir session)))))
    (when (and remote (not (gethash id claude-manager-core--title-reads)))
      (puthash id t claude-manager-core--title-reads)
      (condition-case nil
          (claude-manager-remote--read-transcript
           remote path
           (lambda (transcript)
             (remhash id claude-manager-core--title-reads)
             (claude-manager-core--apply-transcript session transcript)))
        (error (remhash id claude-manager-core--title-reads))))))

(defun claude-manager-core--update-transcript (session path)
  "Read transcript PATH of SESSION and keep its title and context."
  (when (eq session (claude-manager-session-get
                     (claude-manager-session-id session)))
    (if (claude-manager-core--remote-p session)
        (claude-manager-core--read-remote-transcript session path)
      (claude-manager-core--apply-transcript
       session (ignore-errors (claude-manager-naming-read-transcript path))))))

(defun claude-manager-core--on-event (session event)
  "Follow EVENT of SESSION: persist a new Claude id, schedule a transcript read."
  (let ((path (plist-get event :transcript-path)))
    (when (plist-get event :claude-id-changed)
      (claude-manager-core--schedule-save))
    (when (and (member (plist-get event :name) '("Stop" "StopFailure"))
               (stringp path))
      (run-with-idle-timer claude-manager-core--title-delay nil
                           #'claude-manager-core--update-transcript
                           session path))))

(defun claude-manager-startup ()
  "Load the registry and wire the modules together; do it only once."
  (unless claude-manager-core--started
    (setq claude-manager-core--started t)
    (claude-manager-core--drop-operations)
    (dolist (s (claude-manager-registry-load))
      (claude-manager-session-register s))
    (add-hook 'claude-manager-session-event-functions #'claude-manager-core--on-event)
    (claude-manager-events-install)))

(provide 'claude-manager-core)
;;; claude-manager-core.el ends here
