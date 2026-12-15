;;; claude-manager-core.el --- Session lifecycle  -*- lexical-binding: t; -*-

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
(require 'server)
(require 'password-cache)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'claude-manager-state)
(require 'claude-manager-events)
(require 'claude-manager-naming)
(require 'claude-manager-registry)
(require 'claude-manager-hooks)
(require 'claude-manager-panel)
(require 'claude-manager-remote)

(defvar claude-manager-backend nil
  "The host backend object; nil means the default one, made on first use.")

(defvar claude-manager-default-backend-function nil
  "Function making the default host backend.
Called with no arguments, or with the keywords `:program', the command to run
instead of claude (remote sessions run ssh), and `:label', the name of the
terminal buffer in place of the directory name.  The default adapter sets
it when it is loaded.")

(defvar claude-manager-core--started nil
  "Non-nil once `claude-manager-startup' has run.")

(defvar claude-manager-core--save-timer nil
  "The pending deferred registry save timer, or nil.")

(defconst claude-manager-core--title-delay 0.5
  "Seconds of idle time before a transcript is read for its title.")

(defconst claude-manager-core--ssh-connect-timeout 10
  "Seconds ssh waits to connect when it launches a remote session.")

(defconst claude-manager-core--kill-grace 12
  "Seconds after a kill during which a resume waits for the remote to end.
On the host the watcher of the killed session ends it within 10 seconds.")

(defvar claude-manager-core--killed-at (make-hash-table :test #'equal)
  "Id of a remote session -> `float-time' at which the user killed it.")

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

(defun claude-manager-core--save ()
  "Write every session to the registry file."
  (claude-manager-registry-save (claude-manager-sessions)))

(defun claude-manager-core--save-now ()
  "Write the registry as it is now, for the deferred save timer."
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
               (memq claude-manager-core--save-timer timer-list))
    (setq claude-manager-core--save-timer
          (run-with-timer 0 nil #'claude-manager-core--save-now))))

(defun claude-manager-core--manual-name-p (session)
  "Return non-nil if the user gave SESSION a name."
  (let ((name (claude-manager-session-name session)))
    (and (stringp name) (not (string-empty-p name)))))

(defun claude-manager-ensure-server ()
  "Make sure this Emacs runs a server, saying so when it starts one."
  (unless (process-live-p server-process)
    (server-start)
    (message "Started the Emacs server (servidor) for Claude hooks")))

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

(defun claude-manager-core--start (session backend dir args)
  "Start SESSION's process with BACKEND in DIR with ARGS and wire its exit.
Signal `user-error' if it cannot start."
  (let* ((id (claude-manager-session-id session))
         (handle (condition-case err
                     (claude-manager-host-start backend id dir args)
                   (error (user-error "Cannot start claude: %s"
                                      (error-message-string err))))))
    (setf (claude-manager-session-handle session) handle)
    (claude-manager-host-on-exit
     handle (lambda (_) (claude-manager-core--on-exit session handle)))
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
                         id (claude-manager-hooks-socket) programs))
             extra))))

;;; Remote sessions

(defun claude-manager-core--password-key (host)
  "Return the `password-cache' key of the keychain password of HOST."
  (format "claude-manager:%s" host))

(defun claude-manager-core--forget-password (host)
  "Drop the cached keychain password of HOST, if any."
  (when host
    (password-cache-remove (claude-manager-core--password-key host))))

(defun claude-manager-core--keychain-password (remote pre)
  "Return the verified keychain password of REMOTE when PRE says it is locked.
Return nil when it is not.  The password is cached only once it works; a
wrong one is forgotten and signals a `user-error' naming the host."
  (when (eq (plist-get pre :auth) 'locked)
    (let* ((host (plist-get remote :host))
           (key (claude-manager-core--password-key host))
           (password (password-read
                      (format "Contraseña del llavero de %s: " host) key)))
      (cond
       ((and (stringp password) (not (string-empty-p password))
             (claude-manager-remote--verify-password remote password))
        ;; The cache wipes its string when it forgets it: give it a copy.
        (password-cache-add key (copy-sequence password))
        password)
       (t
        (password-cache-remove key)
        (user-error "No se pudo desbloquear el llavero de %s con esa contraseña"
                    host))))))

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

(defun claude-manager-core--nonce ()
  "Return 8 random hexadecimal characters."
  (mapconcat (lambda (b) (format "%02x" b))
             (claude-manager--random-bytes 4) ""))

(defun claude-manager-core--remote-script (socket pre dir args nonce password)
  "Return the `sh' script that runs claude with ARGS in DIR on the host.
SOCKET is the forwarded socket, PRE the preflight plist and NONCE names the
password that PASSWORD (non-nil: one is waiting) is fetched by."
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
               "while kill -0 \"$p\" 2>/dev/null; do sleep 5 & s=$!; wait \"$s\"; done; "
               "rm -f \"$sock\"; trap '' HUP; kill -HUP -$g; sleep 5; kill -KILL -$g ) &")
       "w=$!"
       "trap 'kill \"$w\" 2>/dev/null; rm -f \"$sock\"' EXIT"
       ;; Over -tt, macOS `security' reads the password from the terminal and
       ;; ignores stdin: run it without the controlling terminal (perl ships
       ;; with macOS; without perl it runs as is).
       (and security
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
           (format "b=$(printf '%%s\\n' %s | %s 10 %s -U \"$sock\" | sed -n %s)"
                   (funcall q (format "-eval (claude-manager-remote-password&_\"%s\") "
                                      nonce))
                   (funcall q (plist-get pre :timeout))
                   (funcall q (plist-get pre :nc))
                   (funcall q "s|^-print \"\\([A-Za-z0-9+/=]*\\)\".*$|\\1|p"))
           (format "d=$(printf '%%s' \"$b\" | %s -d 2>/dev/null || printf '%%s' \"$b\" | %s -D)"
                   (funcall q (plist-get pre :base64))
                   (funcall q (plist-get pre :base64)))
           (format "printf '%%s\\n' \"$d\" | nt %s unlock-keychain >/dev/null 2>&1"
                   (funcall q security))
           "unset b d"
           (format "%s auth status </dev/null 2>/dev/null | grep -Eq %s || { echo 'claude-manager: keychain-unlock-failed'; exit 3; }"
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
after.  PASSWORD, when non-nil, is handed to the remote once, by nonce."
  (let* ((id (claude-manager-session-id session))
         (nonce (claude-manager-core--nonce))
         (socket (format "%s/.cache/claude-manager/%s-%s.sock"
                         (plist-get pre :home) id nonce))
         (settings (claude-manager-remote--settings id socket pre))
         (script (claude-manager-core--remote-script
                  socket pre (plist-get pre :dir)
                  (append args (list "--settings" settings) extra)
                  nonce password))
         (user (plist-get remote :user))
         (port (plist-get remote :port)))
    (claude-manager-ensure-server)
    (when password
      (claude-manager-remote-register-password nonce password))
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
                   "-R" (concat socket ":" (claude-manager-hooks-socket)))
             (and port (list "-p" port))
             (and user (list "-l" user))
             (list (plist-get remote :host) "--"
                   (claude-manager-remote--login-command script))))))

(defun claude-manager-core--create-remote (path)
  "Start a new session in the remote directory PATH and return it."
  (let* ((remote (claude-manager-remote--parse path))
         (id (claude-manager-uuid))
         (pre (claude-manager-remote--preflight remote id))
         (password (claude-manager-core--keychain-password remote pre))
         (real (plist-get pre :dir))
         (now (claude-manager-now))
         (session (make-claude-manager-session
                   :id id :claude-session-id id
                   :dir (claude-manager-core--remote-name remote real)
                   :tags (claude-manager-core--remote-tags
                          real (plist-get pre :toplevel))
                   :state 'idle :changed-at now :created now)))
    (claude-manager-core--remote-launch
     session remote pre (list "--session-id" id) nil password)
    (claude-manager-session-register session)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)
    session))

(defun claude-manager-core--end-orphan-script (pgid)
  "Return the shell script that ends the process group PGID.
It sends TERM, waits up to 10 seconds and exits 1 if the group is still
there.  The negative pid is given without `--': dash rejects that form."
  (format (concat "kill -TERM -%d 2>/dev/null\n"
                  "i=0\n"
                  "while kill -0 -%d 2>/dev/null && [ $i -lt 50 ]; do\n"
                  "  sleep 0.2; i=$((i + 1))\n"
                  "done\n"
                  "if kill -0 -%d 2>/dev/null; then exit 1; fi\n"
                  "exit 0")
          pgid pgid pgid))

(defun claude-manager-core--end-orphan (remote pgid)
  "End the process group PGID on REMOTE: TERM, then wait up to 10 seconds.
Signal a `user-error' if it is still there; the call is capped at 15 seconds."
  (let* ((script (claude-manager-core--end-orphan-script pgid))
         (result (let ((claude-manager-remote--preflight-timeout 15))
                   (claude-manager-remote--run
                    remote (claude-manager-remote--login-command script)))))
    (unless (eql (nth 0 result) 0)
      (user-error "No se pudo terminar la conversación activa en %s"
                  (plist-get remote :host)))))

(defun claude-manager-core--await-remote-end (session remote claude-id pre)
  "Return PRE, asked again until the killed SESSION has ended on REMOTE.
Killing the local ssh does not end the process on the host at once: its
watcher does within seconds.  The conversation is CLAUDE-ID.  Give up when
the grace period after the kill is over; PRE then still names the orphan."
  (let ((killed (gethash (claude-manager-session-id session)
                         claude-manager-core--killed-at)))
    (while (and (plist-get pre :orphan) killed
                (< (float-time) (+ killed claude-manager-core--kill-grace)))
      (sleep-for 1)
      (setq pre (claude-manager-remote--preflight remote claude-id t (claude-manager-session-id session))))
    pre))

(defun claude-manager-core--resume-remote (session claude-id)
  "Relaunch the remote SESSION, continuing conversation CLAUDE-ID.
A live process of the conversation on the host is ended first, if the user
agrees."
  (let* ((remote (claude-manager-remote--parse
                  (claude-manager-session-dir session)))
         (host (plist-get remote :host))
         (pre (claude-manager-core--await-remote-end
               session remote claude-id
               (claude-manager-remote--preflight remote claude-id t (claude-manager-session-id session))))
         (password (claude-manager-core--keychain-password remote pre))
         (pgid (plist-get pre :orphan)))
    (when pgid
      (unless (y-or-n-p (format "La conversación sigue activa en %s. ¿Terminarla y retomarla aquí? "
                                host))
        (user-error "La conversación sigue activa en %s" host))
      (claude-manager-core--end-orphan remote pgid))
    (claude-manager-core--remote-launch
     session remote pre (list "--resume" claude-id)
     (and (claude-manager-core--manual-name-p session)
          (list "--name" (claude-manager-session-name session)))
     password)))

(defun claude-manager-create (dir)
  "Start a new Claude session in directory DIR and return it.
DIR may be a TRAMP name `/ssh:HOST:PATH': claude then runs on that host."
  (if (file-remote-p dir)
      (claude-manager-core--create-remote dir)
    (claude-manager-core--create-local dir)))

(defun claude-manager-core--create-local (dir)
  "Start a new Claude session in the local directory DIR and return it."
  (let ((dir (directory-file-name (expand-file-name dir))))
    (unless (file-directory-p dir)
      (user-error "No such directory: %s" dir))
    (let* ((programs (claude-manager-hooks-programs))
           (id (claude-manager-uuid))
           (now (claude-manager-now))
           (session (make-claude-manager-session
                     :id id :claude-session-id id :dir dir
                     :tags (claude-manager-naming-tags dir)
                     :state 'idle :changed-at now :created now)))
      (claude-manager-ensure-server)
      (claude-manager-core--launch session programs (list "--session-id" id))
      (claude-manager-session-register session)
      (claude-manager-core--save)
      (claude-manager-events-schedule-redraw)
      session)))

(defun claude-manager-resume (id)
  "Relaunch the dead session with ID, continuing its conversation."
  (let* ((session (claude-manager-core--session id))
         (claude-id (claude-manager-session-claude-session-id session)))
    (unless (eq 'dead (claude-manager-session-state session))
      (user-error "Session is not dead"))
    (unless claude-id
      (user-error "Session has no conversation to resume"))
    (if (claude-manager-core--remote-p session)
        (claude-manager-core--resume-remote session claude-id)
      (unless (file-directory-p (or (claude-manager-session-dir session) ""))
        (error "Directory no longer exists: %s" (claude-manager-session-dir session)))
      (claude-manager-core--launch
       session (claude-manager-hooks-programs)
       (list "--resume" claude-id)
       (and (claude-manager-core--manual-name-p session)
            (list "--name" (claude-manager-session-name session)))))
    (setf (claude-manager-session-lost-connection session) nil)
    (claude-manager-events-apply session (list :name 'resume))
    session))

(defun claude-manager-kill (id)
  "Terminate the process of the live session with ID."
  (let ((session (claude-manager-core--session id)))
    (unless (claude-manager-core--live-p session)
      (user-error "Session is not running"))
    (when (claude-manager-core--remote-p session)
      (puthash id (float-time) claude-manager-core--killed-at))
    (claude-manager-host-kill (claude-manager-session-handle session))))

(defun claude-manager-forget (id)
  "Remove the dead session with ID from the registry and the disk."
  (let ((session (claude-manager-core--session id)))
    (when (claude-manager-core--live-p session)
      (user-error "Session is still running; kill it first"))
    (claude-manager-session-remove id)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-rename (id name)
  "Give the session with ID the manual NAME; an empty NAME clears it."
  (let ((session (claude-manager-core--session id)))
    (setf (claude-manager-session-name session)
          (and (stringp name) (not (string-empty-p name)) name))
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-set-tags (id tags)
  "Replace the tags of the session with ID by the list TAGS."
  (let ((session (claude-manager-core--session id)))
    (setf (claude-manager-session-tags session) tags)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-core--apply-transcript (session transcript)
  "Keep what TRANSCRIPT, a plist (:title :usage), says about SESSION.
The title is kept if it is new and SESSION has no manual name; the context
percentage if it could be computed.  Do nothing if SESSION is no longer
registered."
  (when (and transcript
             (eq session (claude-manager-session-get
                          (claude-manager-session-id session))))
    (let ((title (plist-get transcript :title))
          (context (claude-manager-naming-context-percent
                    (plist-get transcript :usage))))
      (when (and title
                 (not (claude-manager-core--manual-name-p session))
                 (not (equal title (claude-manager-session-title session))))
        (setf (claude-manager-session-title session) title)
        (claude-manager-core--save)
        (claude-manager-events-schedule-redraw))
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
    (dolist (s (claude-manager-registry-load))
      (claude-manager-session-register s))
    (setq claude-manager-panel-name-function #'claude-manager-naming-effective-name)
    (add-hook 'claude-manager-session-event-functions #'claude-manager-core--on-event)
    (claude-manager-events-install)))

(provide 'claude-manager-core)
;;; claude-manager-core.el ends here
