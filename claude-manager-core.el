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

(defcustom claude-manager-resume-stop-running 'ask
  "What resuming does with a conversation that is still running.
It applies to a background session (local or remote) and to a live process of
the conversation on a remote host.  `ask' asks first; t stops it without
asking; nil never stops it and refuses the resume.  Any other value asks."
  :type '(choice (const :tag "Preguntar" ask)
                 (const :tag "Detener sin preguntar" t)
                 (const :tag "No detener nunca" nil))
  :group 'claude-manager)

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

(defvar claude-manager-core--title-delay 0.5
  "Seconds of idle time before a transcript is read for its title.")

(defvar claude-manager-core--ssh-connect-timeout 10
  "Seconds ssh waits to connect when it launches a remote session.")

(defvar claude-manager-core--kill-grace 12
  "Seconds after a kill during which a resume waits for the remote to end.
On the host the watcher of the killed session ends it within 10 seconds.")

(defvar claude-manager-core--agents-timeout 5
  "Seconds a local `claude agents' or `claude stop' may run.")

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
               (claude-manager-timer-pending-p claude-manager-core--save-timer))
    (setq claude-manager-core--save-timer
          (claude-manager-run-at 0 #'claude-manager-core--save-now))))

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
               (format "while kill -0 \"$p\" 2>/dev/null; do sleep %d & s=$!; wait \"$s\"; done; "
                       claude-manager-core--watcher-poll)
               (format "rm -f \"$sock\"; trap '' HUP; kill -HUP -$g; sleep %d; kill -KILL -$g ) &"
                       claude-manager-core--watcher-grace))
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

(defun claude-manager-core--end-orphan (remote pgid)
  "End the process group PGID on REMOTE: TERM, then wait.
Wait up to `claude-manager-core--end-orphan-wait' seconds and signal a
`user-error' if it is still there; the call is capped at
`claude-manager-core--remote-call-cap' seconds."
  (let* ((script (claude-manager-core--end-orphan-script pgid))
         (result (let ((claude-manager-remote--preflight-timeout
                          claude-manager-core--remote-call-cap))
                   (claude-manager-remote--run
                    remote (claude-manager-remote--login-command script)))))
    (unless (eql (nth 0 result) 0)
      (user-error "No se pudo terminar la conversación activa en %s"
                  (plist-get remote :host)))))

(defun claude-manager-core--run-claude (claude args)
  "Run CLAUDE with ARGS and return its stdout, or nil.
Give nil when it cannot start, exits other than 0 or runs longer than
`claude-manager-core--agents-timeout' seconds, in which case it is killed.
Stderr is kept apart from stdout."
  (let ((out (generate-new-buffer " *claude-manager-agents*"))
        (err (generate-new-buffer " *claude-manager-agents-err*"))
        proc)
    (unwind-protect
        (condition-case nil
            (let ((deadline (+ (float-time) claude-manager-core--agents-timeout)))
              (setq proc (make-process
                          :name "claude-manager-agents"
                          :buffer out :stderr err :sentinel #'ignore
                          :command (cons claude args)
                          :connection-type 'pipe :noquery t))
              (while (and (process-live-p proc) (< (float-time) deadline))
                (accept-process-output proc 0.1))
              (if (process-live-p proc)
                  (progn (kill-process proc) nil)
                (while (accept-process-output proc 0.05))
                (and (eql 0 (process-exit-status proc))
                     (with-current-buffer out (buffer-string)))))
          (error nil))
      (when (and proc (process-live-p proc)) (delete-process proc))
      (when-let* ((errproc (get-buffer-process err))) (delete-process errproc))
      (kill-buffer out)
      (kill-buffer err))))

(defun claude-manager-core--local-agents (claude)
  "Return the stdout of `CLAUDE agents --json', or nil if it fails or hangs."
  (claude-manager-core--run-claude claude '("agents" "--json")))

(defun claude-manager-core--local-background (claude claude-id)
  "Return the short id of the background session of CLAUDE-ID, or nil.
CLAUDE is the program to ask; nil also when the query fails."
  (when-let* ((json (claude-manager-core--local-agents claude)))
    (claude-manager-remote--background-id json claude-id)))

(defun claude-manager-core--stop-local-background (claude short-id claude-id)
  "Stop the background session SHORT-ID of CLAUDE-ID with CLAUDE and wait.
Wait up to `claude-manager-core--background-stop-wait' seconds for the list to
be readable and no longer hold it; a failed query counts as still running.
Signal a `user-error' if it stays."
  (claude-manager-core--run-claude claude (list "stop" short-id))
  (let ((deadline (+ (float-time) claude-manager-core--background-stop-wait)))
    (while (not (claude-manager-core--background-gone-p claude claude-id))
      (when (>= (float-time) deadline)
        (user-error "No se pudo detener la sesión en segundo plano %s"
                    short-id))
      (sleep-for claude-manager-core--background-poll))))

(defun claude-manager-core--background-gone-p (claude claude-id)
  "Return non-nil if CLAUDE lists agents and none is the background CLAUDE-ID."
  (when-let* ((json (claude-manager-core--local-agents claude)))
    (and (ignore-errors (vectorp (json-parse-string json)))
         (not (claude-manager-remote--background-id json claude-id)))))

(defun claude-manager-core--stop-background-script (claude jq timeout short-id claude-id)
  "Return the sh script that stops the background session SHORT-ID.
It runs CLAUDE stop under TIMEOUT `--stop-script-stop-timeout' seconds, then
waits up to `--stop-script-wait' seconds for JQ to confirm that the list of
`agents', each read under TIMEOUT `--stop-script-agents-timeout' seconds, no
longer holds a background session of CLAUDE-ID.  A failed or unreadable list
counts as still running.  Exit 0 if gone, else 1.  The whole script runs under
TIMEOUT `--stop-script-cap' seconds (all `claude-manager-core' variables), so
it ends by itself, with a status other than 0, before the ssh cap.  The inner
timeouts use `--foreground' so they stay in the process group the outer one
terminates, and no hung `claude' outlives the script."
  (let* ((q #'claude-manager-remote--quote)
         (inner
          (concat
           (format "%s --foreground %d %s stop %s </dev/null >/dev/null 2>&1\n"
                   (funcall q timeout) claude-manager-core--stop-script-stop-timeout
                   (funcall q claude) (funcall q short-id))
           (format (concat "i=0\n"
                           "while [ $i -lt %d ]; do\n"
                           "  l=$(%s --foreground %d %s agents --json </dev/null 2>/dev/null) &&\n"
                           "    printf '%%s' \"$l\" | %s -e --arg s %s"
                           " 'type == \"array\" and"
                           " (any(.[]; .kind == \"background\" and .sessionId == $s) | not)'"
                           " >/dev/null 2>&1 && exit 0\n"
                           "  sleep 0.2; i=$((i + 1))\n"
                           "done\n"
                           "exit 1")
                   (* claude-manager-core--stop-script-wait 5)
                   (funcall q timeout) claude-manager-core--stop-script-agents-timeout
                   (funcall q claude) (funcall q jq) (funcall q claude-id)))))
    (format "exec %s %d sh -c %s" (funcall q timeout)
            claude-manager-core--stop-script-cap (funcall q inner))))

(defun claude-manager-core--stop-remote-background (remote pre short-id claude-id)
  "Stop the background session SHORT-ID of CLAUDE-ID on REMOTE.
PRE is its preflight.  One ssh call, capped at
`claude-manager-core--remote-call-cap' seconds; signal a `user-error' if the
session is still there."
  (let* ((script (claude-manager-core--stop-background-script
                  (plist-get pre :claude) (plist-get pre :jq)
                  (plist-get pre :timeout) short-id claude-id))
         (result (let ((claude-manager-remote--preflight-timeout
                          claude-manager-core--remote-call-cap))
                   (claude-manager-remote--run
                    remote (claude-manager-remote--login-command script)))))
    (unless (eql (nth 0 result) 0)
      (user-error "No se pudo detener la sesión en segundo plano %s en %s"
                  short-id (plist-get remote :host)))))

(defun claude-manager-core--confirm-stop (prompt decline)
  "Return if the running conversation may be stopped; else signal DECLINE.
Follow `claude-manager-resume-stop-running': t returns, nil refuses, and `ask'
or any other value asks PROMPT with `y-or-n-p'.  Refusing is a `user-error'
with the text DECLINE."
  (cond ((eq claude-manager-resume-stop-running t))
        ((null claude-manager-resume-stop-running)
         (user-error "%s" decline))
        ((y-or-n-p prompt))
        (t (user-error "%s" decline))))

(defun claude-manager-core--confirm-background (short-id host)
  "Confirm stopping the background session SHORT-ID, on HOST if non-nil.
Signal a `user-error' if the user, or the option, declines."
  (let ((where (if host (format " en %s" host) "")))
    (claude-manager-core--confirm-stop
     (format "La conversación sigue en segundo plano (%s)%s. ¿Detenerla y retomarla aquí? "
             short-id where)
     (format "La conversación sigue en segundo plano%s: ábrela con «claude attach %s»"
             where short-id))))

(defun claude-manager-core--confirm-orphan (host)
  "Confirm ending the live process of the conversation on HOST.
Signal a `user-error' if the user, or the option, declines."
  (claude-manager-core--confirm-stop
   (format "La conversación sigue activa en %s. ¿Terminarla y retomarla aquí? "
           host)
   (format "La conversación sigue activa en %s" host)))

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
A background session or live process of the conversation on the host is ended
first, if the user agrees."
  (let* ((remote (claude-manager-remote--parse
                  (claude-manager-session-dir session)))
         (host (plist-get remote :host))
         (pre (claude-manager-core--await-remote-end
               session remote claude-id
               (claude-manager-remote--preflight remote claude-id t (claude-manager-session-id session))))
         (password (claude-manager-core--keychain-password remote pre))
         (pgid (plist-get pre :orphan))
         (background (plist-get pre :background)))
    (when background
      (claude-manager-core--confirm-background background host)
      (claude-manager-core--stop-remote-background
       remote pre background claude-id))
    (when pgid
      (claude-manager-core--confirm-orphan host)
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

(defun claude-manager-core--end-local-background (claude-id)
  "Stop the local background session of CLAUDE-ID, if the user agrees.
Do nothing when the conversation does not run in background."
  (let* ((claude (plist-get (claude-manager-hooks-programs) :claude))
         (short-id (claude-manager-core--local-background claude claude-id)))
    (when short-id
      (claude-manager-core--confirm-background short-id nil)
      (claude-manager-core--stop-local-background claude short-id claude-id))))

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
      (claude-manager-core--end-local-background claude-id)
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
