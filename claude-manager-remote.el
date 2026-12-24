;;; claude-manager-remote.el --- Claude sessions on hosts reached over ssh  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Everything specific to remote (ssh) sessions that is not the launch itself:
;; parsing of TRAMP-style directory names (strings only: no TRAMP connection is
;; ever opened), POSIX quoting for the remote shell, the one-call preflight of
;; a host, the `--settings' JSON of a remote session, the asynchronous read of
;; a remote transcript title and the one-shot hand-off of the keychain password.
;;
;; Remote commands are always run as `$SHELL -lc "/bin/sh -c SCRIPT"': the
;; login shell gives the PATH of an interactive login and `sh' gives a known
;; syntax whatever the user's shell is.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'claude-manager-hooks)
(require 'claude-manager-model)
(require 'claude-manager-naming)

(defcustom claude-manager-ssh-program "ssh"
  "Program run to reach remote hosts."
  :type 'string
  :group 'claude-manager)

(defcustom claude-manager-remote-term "xterm-256color"
  "Value of TERM for `claude' on a remote host.
The remote host does not have the terminfo entry of the local terminal."
  :type 'string
  :group 'claude-manager)

(defvar claude-manager-remote--connect-timeout 5
  "Seconds ssh waits for the connection (`ConnectTimeout').")

(defvar claude-manager-remote--preflight-timeout 10
  "Seconds a synchronous remote call may take in total.")

(defvar claude-manager-remote--title-timeout 15
  "Seconds after which an asynchronous transcript read is killed.")

(defvar claude-manager-remote--password-lifetime 120
  "Seconds a registered password waits to be collected before it is dropped.")

(defconst claude-manager-remote--id-regexp claude-manager-naming--uuid-regexp
  "Shape of a conversation id.")

;;; Parsing and quoting

(defun claude-manager-remote--check-word (what value regexp)
  "Signal a `user-error' unless string VALUE (a WHAT) matches REGEXP."
  (unless (and (stringp value) (string-match-p regexp value))
    (user-error "Invalid value for %s: %S" what value)))

(defun claude-manager-remote--parse (path)
  "Return nil when PATH is local, else its parts as a plist.
The plist is (:user :host :port :path).  Signal a `user-error' for a method
other than ssh and for multi-hop paths.  Nothing is started or connected."
  (when (and (stringp path) (tramp-tramp-file-p path))
    (let* ((vec (tramp-dissect-file-name path))
           (method (tramp-file-name-method vec))
           (hop (tramp-file-name-hop vec)))
      (when hop
        (user-error "Multi-hop paths are not supported: %s" path))
      (unless (equal method "ssh")
        (user-error "Unsupported remote method: %s (only ssh)" method))
      (let ((user (tramp-file-name-user vec))
            (host (tramp-file-name-host vec))
            (port (tramp-file-name-port vec)))
        (when (and user (string-empty-p user)) (setq user nil))
        (when (and port (string-empty-p (format "%s" port))) (setq port nil))
        (claude-manager-remote--check-endpoint user host port)
        (list :user user :host host
              :port (and port (format "%s" port))
              :path (tramp-file-name-localname vec))))))

(defun claude-manager-remote--check-endpoint (user host port)
  "Validate USER, HOST and PORT, so none can be taken for an ssh option."
  (claude-manager-remote--check-word "host" host
                                     "\\`[A-Za-z0-9][A-Za-z0-9._:%-]*\\'")
  (when user
    (claude-manager-remote--check-word "user" user
                                       "\\`[A-Za-z0-9_][A-Za-z0-9._-]*\\'"))
  (when port
    (claude-manager-remote--check-word "port" (format "%s" port)
                                       "\\`[0-9]+\\'")))

(defun claude-manager-remote--quote (string)
  "Return STRING quoted for a POSIX shell with single quotes."
  (concat "'" (replace-regexp-in-string "'" "'\\''" string t t) "'"))

(defun claude-manager-remote--parse-output (output)
  "Return the alist (KEY . VALUE) of the `key=value' lines of OUTPUT.
Lines that are not of that form are skipped.  When a key repeats, the last
one comes first, so `alist-get' finds it."
  (let (result)
    (dolist (line (split-string output "\n"))
      (when (string-match "\\`\\([A-Za-z0-9_]+\\)=" line)
        (push (cons (match-string 1 line) (substring line (match-end 0)))
              result)))
    result))

;;; Running ssh

(defun claude-manager-remote--ssh-args (remote)
  "Return the program and options that precede the command for REMOTE."
  (let ((user (plist-get remote :user))
        (host (plist-get remote :host))
        (port (plist-get remote :port)))
    (claude-manager-remote--check-endpoint
     user host (and port (format "%s" port)))
    (append (list claude-manager-ssh-program
                  "-o" "BatchMode=yes"
                  "-o" (format "ConnectTimeout=%d"
                               claude-manager-remote--connect-timeout))
            (and port (list "-p" (format "%s" port)))
            (and user (list "-l" user))
            (list host "--"))))

(defun claude-manager-remote--login-command (script)
  "Return the remote command line that runs sh SCRIPT under the login PATH."
  (format "$SHELL -lc %s"
          (claude-manager-remote--quote
           (format "exec /bin/sh -c %s" (claude-manager-remote--quote script)))))

(defun claude-manager-remote--kill-group (proc)
  "Kill the process group of PROC, so the children of a shell go too."
  (when-let* (((process-live-p proc))
              (pid (process-id proc)))
    (ignore-errors (signal-process (- pid) 'SIGKILL)))
  (when (process-live-p proc) (delete-process proc)))

(defun claude-manager-remote--run-async (remote command input timeout callback)
  "Run COMMAND on REMOTE through ssh, or locally with `sh -c' if REMOTE is nil.
INPUT, when non-nil, is sent on stdin.  Return the process at once.
CALLBACK is called exactly once with (EXIT STDOUT STDERR), where EXIT is nil
when the call took more than TIMEOUT seconds and the process (with its
children) was killed.  Calling the function in the process property
`claude-manager-abort' ends the call at once, as a timeout does.  An invalid
REMOTE signals a `user-error' before anything is started."
  (let* ((argv (if remote
                   (append (claude-manager-remote--ssh-args remote)
                           (list command))
                 (list "sh" "-c" command)))
         (out (generate-new-buffer " *claude-manager-remote*"))
         (err (generate-new-buffer " *claude-manager-remote-err*"))
         (coding 'utf-8)
         (done nil) (timer nil) (proc nil) (errproc nil))
    (cl-labels
        ((finish (exit)
           (unless done
             (setq done t)
             (claude-manager-cancel-timer timer)
             (let ((stdout (with-current-buffer out (buffer-string)))
                   (stderr (with-current-buffer err (buffer-string))))
               (claude-manager-remote--kill-group proc)
               (when (process-live-p errproc) (delete-process errproc))
               (kill-buffer out)
               (kill-buffer err)
               (funcall callback exit stdout stderr))))
         (check ()
           (unless (or (process-live-p proc) (process-live-p errproc))
             (finish (process-exit-status proc)))))
      (condition-case failure
          (setq proc (make-process
                      :name "claude-manager-ssh"
                      :buffer out :stderr err
                      :command argv
                      :connection-type 'pipe :noquery t
                      :coding (cons coding coding)
                      :sentinel (lambda (_proc _event) (check))))
        (error (kill-buffer out) (kill-buffer err)
               (signal (car failure) (cdr failure))))
      (process-put proc 'claude-manager-abort (lambda () (finish nil)))
      (setq errproc (get-buffer-process err))
      (when errproc
        (set-process-query-on-exit-flag errproc nil)
        (set-process-sentinel errproc (lambda (_proc _event) (check))))
      (setq timer (claude-manager-run-at timeout (lambda () (finish nil))))
      (ignore-errors
        (when input (process-send-string proc input))
        (process-send-eof proc))
      proc)))

;;; Preflight

(defconst claude-manager-remote--background-id-regexp
  "\\`[A-Za-z0-9][A-Za-z0-9_-]\\{0,63\\}\\'"
  "Short ids of background sessions that are safe to pass to `claude stop'.")

(defun claude-manager-remote--background-id (json claude-id)
  "Return the short id of the background session of CLAUDE-ID in JSON, or nil.
JSON is the text printed by `claude agents --json'.  The first entry of kind
\"background\" whose sessionId is CLAUDE-ID counts, whatever its state.  An id
that does not match `claude-manager-remote--background-id-regexp' is logged and
dropped; anything unreadable gives nil without signaling."
  (ignore-errors
    (let ((list (json-parse-string json :object-type 'alist :array-type 'list
                                   :null-object nil :false-object nil)))
      (catch 'found
        (dolist (entry list)
          (when (and (consp entry)
                     (equal (alist-get 'kind entry) "background")
                     (equal (alist-get 'sessionId entry) claude-id))
            (let ((id (alist-get 'id entry)))
              (if (and (stringp id)
                       (string-match-p claude-manager-remote--background-id-regexp
                                       id))
                  (throw 'found id)
                (message "claude-manager: invalid background session id: %S" id)
                (throw 'found nil)))))))))

(defun claude-manager-remote--background-in-chain (json chain)
  "Return (SHORT-ID . CLAUDE-ID) of a background session of CHAIN in JSON.
CHAIN is a list of conversation ids; the last one in background counts.  Nil
when none is, as `claude-manager-remote--background-id' reads JSON."
  (cl-some (lambda (claude-id)
             (when-let* ((short (claude-manager-remote--background-id
                                 json claude-id)))
               (cons short claude-id)))
           (reverse chain)))

(defconst claude-manager-remote--chain-function
  (mapconcat
   #'identity
   (list
    ;; The sh twin of `claude-manager-naming-conversation-chain'; $1 is the
    ;; stored id and $2 jq.
    "claude_manager_chain() {"
    "  chain=$1; target=$1; cur=$1; n=0"
    "  base=${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    "  while :; do"
    "    r="
    "    for f in \"$base\"/projects/*/\"$cur\".jsonl; do"
    "      [ -f \"$f\" ] && [ -r \"$f\" ] || continue"
    (format "      r=$(tail -c %d \"$f\" 2>/dev/null | \"$2\" -Rnr '"
            claude-manager-naming--tail-bytes)
    "        def uuid: type == \"string\" and length == 36 and"
    "          test(\"^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$\");"
    "        reduce (inputs | fromjson? | objects) as $e ({t: \"0\", n: \"\"};"
    "          if $e.type == \"user\" or $e.type == \"assistant\" then {t: \"1\", n: \"\"}"
    "          elif $e.type == \"continued-in\" and ($e.continuedInSessionId | uuid)"
    "          then .n = $e.continuedInSessionId else . end)"
    "        | .t + \" \" + .n' 2>/dev/null)"
    "      break"
    "    done"
    "    case $r in 1*) target=$cur ;; esac"
    "    cur=${r#* }"
    (format "    [ -n \"$cur\" ] && [ $n -lt %d ] || break"
            claude-manager-naming--chain-hops)
    "    case \" $chain \" in *\" $cur \"*) break ;; esac"
    "    chain=\"$chain $cur\"; n=$((n + 1))"
    "  done"
    "}")
   "\n")
  "The sh function that sets `chain' and `target' from the id $1, with jq $2.")

(defconst claude-manager-remote--preflight-script
  (mapconcat
   #'identity
   (list
    claude-manager-remote--chain-function
    "case $dir in"
     "  '') dir=$HOME ;;"
     "  '~') dir=$HOME ;;"
     "  '~/'*) dir=$HOME/${dir#??} ;;"
     "esac"
     "os=$(uname -s 2>/dev/null)"
     "echo \"os=$os\""
     "for p in claude jq timeout nc security; do"
     "  v=$(command -v \"$p\" 2>/dev/null)"
     "  case $v in /*) echo \"$p=$v\" ;; esac"
     "done"
     "if [ -n \"$(command -v nc 2>/dev/null)\" ]; then"
     "  nc -h 2>&1 </dev/null | grep -q '\\[-[A-Za-z0-9]*U' && echo ncunix=1"
     "fi"
     "real=$(cd \"$dir\" 2>/dev/null && pwd -P)"
     "case $real in /*) echo \"dir=$real\" ;; esac"
     "echo \"home=$HOME\""
     "if [ \"$resume\" = 0 ] && [ -n \"$real\" ]; then"
     "  top=$(git -C \"$real\" rev-parse --show-toplevel 2>/dev/null)"
     "  case $top in /*) echo \"toplevel=$top\" ;; esac"
     "fi"
     "chain=$id; a="
     "if [ \"$resume\" = 1 ]; then"
     "  c=$(command -v claude 2>/dev/null); j=$(command -v jq 2>/dev/null)"
     "  t=$(command -v timeout 2>/dev/null)"
     "  claude_manager_chain \"$id\" \"$j\""
     "  for i in $chain; do echo \"chain=$i\"; done"
     "  echo \"target=$target\""
     "  if [ -n \"$c\" ] && [ -n \"$j\" ] && [ -n \"$t\" ]; then"
     "    a=$(\"$t\" 5 \"$c\" agents --json </dev/null 2>/dev/null | \"$j\" -c . 2>/dev/null)"
     "    case $a in ?*) echo \"agents=$a\" ;; esac"
     "  fi"
     "fi"
     "sd=$HOME/.cache/claude-manager"
     "if [ ! -d \"$sd\" ]; then"
     "  mkdir -p \"$HOME/.cache\" 2>/dev/null && mkdir -m 700 \"$sd\" 2>/dev/null"
     "fi"
     "if [ -d \"$sd\" ] && [ -O \"$sd\" ] && chmod 700 \"$sd\" 2>/dev/null; then"
     "  echo sockdir=ok"
     "  if command -v pgrep >/dev/null 2>&1; then"
     "    re=$(printf %s \"$chain\" | tr ' ' '|')"
     "    pids=$(pgrep -f \"(^| )--(resume|session-id) ($re)( |\\$)\" 2>/dev/null)"
     "    if [ -z \"$pids\" ]; then"
     "      rm -f \"$sd/$sid\"-*.sock 2>/dev/null"
     "    elif [ \"$resume\" = 1 ]; then"
     ;; A background session is not an orphan: it is asked about apart.
     "      bg=$(printf '%s\\n' \"$a\" |"
     "        \"$j\" -r '.[]? | objects | select(.kind == \"background\") | .pid | numbers' 2>/dev/null |"
     "        tr '\\n' ' ')"
     "      for pid in $pids; do"
     "        case \" $bg\" in *\" $pid \"*) continue ;; esac"
     "        case \" $(ps -ww -o args= -p \"$pid\" 2>/dev/null) \" in"
     "          *' --bg-pty-host '*) continue ;;"
     "        esac"
     "        g=$(ps -o pgid= -p \"$pid\" 2>/dev/null | tr -d ' ')"
     "        case $g in ''|*[!0-9]*) ;; *) echo \"orphan=$g\"; break ;; esac"
     "      done"
     "    fi"
     "  fi"
     "else"
     "  echo sockdir=bad"
     "fi"
     "if [ \"$os\" = Darwin ] && command -v security >/dev/null 2>&1; then"
     "  security unlock-keychain </dev/null >/dev/null 2>&1"
     "fi"
     "auth=none"
     "if command -v claude >/dev/null 2>&1; then"
     "  if claude auth status </dev/null 2>/dev/null |"
     "       grep -Eq '\"loggedIn\"[[:space:]]*:[[:space:]]*true'; then"
     "    auth=ok"
     "  elif [ \"$os\" = Darwin ]; then"
     "    auth=locked"
     "  fi"
     "fi"
     "echo \"auth=$auth\""
     "exit 0")
   "\n")
  "Body of the preflight `sh' script; DIR, ID and RESUME are set before it.")

(defun claude-manager-remote--absolute (value)
  "Return VALUE when it is an absolute path on one line, else nil."
  (and (stringp value) (string-prefix-p "/" value)
       (not (string-match-p "[\n\r]" value))
       value))

(defun claude-manager-remote--preflight (remote emacs-id resume sock-id callback)
  "Check REMOTE in one ssh call; give CALLBACK what the launch needs.
Return the process at once.  CALLBACK is called once with (PLIST ERR): PLIST is
the plist the launch needs and ERR nil, or PLIST nil and ERR the text of the
error, which names the host when anything is missing or it does not answer.
EMACS-ID is the conversation id; SOCK-ID, default EMACS-ID, names the
sockets to clean up.  RESUME non-nil also looks for a live
orphan of the conversation; nil also asks for the git toplevel.  See the
header of the unit tests for the plist returned.  An invalid id or host
signals a `user-error' before anything is started."
  (claude-manager-remote--check-word "id" emacs-id
                                     claude-manager-remote--id-regexp)
  (claude-manager-remote--check-word "id" (or sock-id emacs-id)
                                     claude-manager-remote--id-regexp)
  (let* ((host (plist-get remote :host))
         (dir (or (plist-get remote :path) ""))
         (timeout claude-manager-remote--preflight-timeout)
         (script (concat (format "dir=%s; id=%s; sid=%s; resume=%d\n"
                                 (claude-manager-remote--quote dir)
                                 (claude-manager-remote--quote emacs-id)
                                 (claude-manager-remote--quote (or sock-id emacs-id))
                                 (if resume 1 0))
                         claude-manager-remote--preflight-script)))
    (claude-manager-remote--run-async
     remote (claude-manager-remote--login-command script) nil timeout
     (lambda (exit stdout stderr)
       (apply callback
              (condition-case err
                  (progn
                    (cond
                     ((null exit)
                      (user-error "%s did not respond within %d s" host timeout))
                     ((/= exit 0)
                      (user-error "Could not run ssh on %s: %s" host
                                  (string-trim stderr))))
                    (list (claude-manager-remote--preflight-plist
                           host dir (claude-manager-remote--parse-output stdout)
                           resume emacs-id)
                          nil))
                (user-error (list nil (cadr err)))))))))

(defun claude-manager-remote--chain (alist claude-id)
  "Return (:chain IDS :target ID) from the parsed preflight ALIST.
The `chain' lines must be conversation ids starting with CLAUDE-ID and the
`target' line one of them; else CLAUDE-ID alone is both."
  (let ((chain (nreverse (cl-loop for (key . value) in alist
                                  when (equal key "chain") collect value)))
        (target (alist-get "target" alist nil nil #'equal)))
    (if (and (equal (car chain) claude-id)
             (cl-every (lambda (id)
                         (string-match-p claude-manager-remote--id-regexp id))
                       chain)
             (member target chain))
        (list :chain chain :target target)
      (list :chain (list claude-id) :target claude-id))))

(defun claude-manager-remote--preflight-plist (host dir alist resume claude-id)
  "Validate the parsed preflight ALIST of HOST and DIR; return the plist.
RESUME is as in `claude-manager-remote--preflight'; CLAUDE-ID is the
conversation whose continuations `:chain' and `:target' give, and whose
background session `:background' and `:background-claude-id' report."
  (let* ((get (lambda (key) (alist-get key alist nil nil #'equal)))
         (os (funcall get "os"))
         (darwin (equal os "Darwin"))
         (names (append '("claude" "jq" "timeout" "nc")
                        (and darwin '("security"))))
         (missing (cl-remove-if
                   (lambda (name)
                     (claude-manager-remote--absolute (funcall get name)))
                   names))
         (real (claude-manager-remote--absolute (funcall get "dir")))
         (home (claude-manager-remote--absolute (funcall get "home")))
         (auth (funcall get "auth"))
         (chain (and resume (claude-manager-remote--chain alist claude-id)))
         (background (and resume
                          (claude-manager-remote--background-in-chain
                           (funcall get "agents") (plist-get chain :chain)))))
    (unless (and os (string-match-p "\\`[A-Za-z0-9._-]+\\'" os) home)
      (user-error "Invalid response from %s" host))
    (when missing
      (user-error "Missing programs on %s: %s" host
                  (string-join missing ", ")))
    (unless (equal (funcall get "ncunix") "1")
      (user-error "The nc of %s does not support Unix sockets (-U)" host))
    (unless real
      (user-error "Directory %s does not exist on %s" dir host))
    (unless (equal (funcall get "sockdir") "ok")
      (user-error "The socket directory ~/.cache/claude-manager of %s is not usable (does it belong to another user?)"
                  host))
    (when (equal auth "none")
      (user-error "Claude Code is not logged in on %s" host))
    (unless (member auth '("ok" "locked"))
      (user-error "Invalid response from %s" host))
    (list :os os
          :claude (funcall get "claude") :jq (funcall get "jq")
          :timeout (funcall get "timeout")
          :nc (funcall get "nc")
          :security (and darwin (funcall get "security"))
          :home home :dir real
          :toplevel (and (not resume)
                         (claude-manager-remote--absolute
                          (funcall get "toplevel")))
          :auth (if (equal auth "ok") 'ok 'locked)
          :orphan (let ((pgid (funcall get "orphan")))
                    (and resume pgid (string-match-p "\\`[0-9]+\\'" pgid)
                         (string-to-number pgid)))
          :chain (plist-get chain :chain)
          :target (plist-get chain :target)
          :background (car background)
          :background-claude-id (cdr background))))

;;; Remote settings

(defvar claude-manager-remote--script-text nil
  "Cached text of the hook script embedded in remote settings.")

(defun claude-manager-remote--script ()
  "Return the text of the hook script."
  (or claude-manager-remote--script-text
      (setq claude-manager-remote--script-text
            (with-temp-buffer
              (let ((coding-system-for-read 'utf-8))
                (insert-file-contents claude-manager-hooks-script))
              (buffer-string)))))

(defun claude-manager-remote--settings (emacs-id socket preflight)
  "Return the `--settings' JSON of remote session EMACS-ID reporting to SOCKET.
PREFLIGHT is the plist of `claude-manager-remote--preflight': its jq,
timeout and nc paths are given to the embedded hook script."
  (claude-manager-hooks-settings-for-command
   (concat "sh -c "
           (claude-manager-remote--quote (claude-manager-remote--script))
           " claude-manager-hook "
           (mapconcat #'claude-manager-remote--quote
                      (list emacs-id socket) " ")
           " "
           (mapconcat (lambda (key)
                        (claude-manager-remote--quote (plist-get preflight key)))
                      '(:jq :timeout :nc) " "))))

;;; Keychain password

(defvar claude-manager-remote--passwords (make-hash-table :test #'equal)
  "Nonce -> password (or nil), waiting to be collected once by a remote.")

(defun claude-manager-remote-register-password (nonce password)
  "Register NONCE as waiting for PASSWORD (a string, or nil for none)."
  (puthash nonce password claude-manager-remote--passwords)
  (claude-manager-run-at claude-manager-remote--password-lifetime
                         (lambda ()
                           (remhash nonce claude-manager-remote--passwords))))

(defun claude-manager-remote-take-password (nonce)
  "Return the password of registered NONCE as a string, once.
Return nil for an unknown NONCE, one without password or already collected."
  (let ((password (gethash nonce claude-manager-remote--passwords)))
    (remhash nonce claude-manager-remote--passwords)
    (and (stringp password) password)))

(defun claude-manager-remote--verify-password (remote password callback)
  "Check in the background that PASSWORD unlocks the keychain of REMOTE.
Return the process at once.  CALLBACK is called once with (OK), OK non-nil when
`claude auth status' reports `loggedIn' after the unlock.  PASSWORD goes to
`security unlock-keychain' on stdin (never in argv).  A host that does not
answer within `claude-manager-remote--preflight-timeout' seconds gives nil."
  (let ((script (concat "security unlock-keychain >/dev/null 2>&1\n"
                        "claude auth status </dev/null 2>/dev/null\n"
                        "exit 0")))
    (claude-manager-remote--run-async
     remote (claude-manager-remote--login-command script)
     (concat password "\n") claude-manager-remote--preflight-timeout
     (lambda (exit stdout _stderr)
       (funcall callback
                (and (eql exit 0)
                     (string-match-p "\"loggedIn\"[[:space:]]*:[[:space:]]*true"
                                     stdout)
                     t))))))

;;; Transcript title and usage

(defun claude-manager-remote--transcript-from-output (output)
  "Return (:title TITLE :usage USAGE) from OUTPUT, the tail of a transcript."
  (claude-manager-naming-parse-tail output))

(defun claude-manager-remote--filter-command (transcript-path)
  "Return the remote command that filters the transcript TRANSCRIPT-PATH.
The last 200 `assistant' lines and the last `ai-title' line of the final
window of the file; the filtering happens on the remote host.  The title
goes last: when the output fills the window, the parser drops its first
line, which must then be the oldest assistant line and not the title."
  (let ((tail (format "tail -c %d %s" claude-manager-naming--tail-bytes
                      (claude-manager-remote--quote transcript-path))))
    (concat tail " | LC_ALL=C grep -a '\"type\":\"assistant\"' | tail -n 200; "
            tail " | LC_ALL=C grep -a '\"type\":\"ai-title\"' | tail -n 1")))

(defun claude-manager-remote--read-transcript (remote transcript-path callback)
  "Read the tail of TRANSCRIPT-PATH on REMOTE without blocking.
Start `tail' over ssh and return at once.  CALLBACK is called exactly once
with (:title TITLE :usage USAGE) as `claude-manager-naming-read-transcript'
gives it, or nil (ssh failure, missing file, or the process killed after 15
seconds)."
  (let* ((done nil) (timer nil)
         (buf (generate-new-buffer " *claude-manager-transcript*"))
         (finish
          (lambda (proc exit)
            (unless done
              (setq done t)
              (claude-manager-cancel-timer timer)
              (let ((result (and (eql exit 0)
                                 (ignore-errors
                                   (claude-manager-remote--transcript-from-output
                                    (with-current-buffer buf (buffer-string)))))))
                (when (process-live-p proc) (delete-process proc))
                (kill-buffer buf)
                (funcall callback result)))))
         (proc (make-process
                :name "claude-manager-transcript"
                :buffer buf
                :command (append
                          (claude-manager-remote--ssh-args remote)
                          (list (claude-manager-remote--filter-command
                                 transcript-path)))
                :connection-type 'pipe :noquery t :stderr nil
                :coding 'no-conversion
                :sentinel (lambda (p _event)
                            (unless (process-live-p p)
                              (funcall finish p (process-exit-status p)))))))
    (setq timer (claude-manager-run-at claude-manager-remote--title-timeout
                                (lambda () (funcall finish proc nil))))
    proc))

(provide 'claude-manager-remote)
;;; claude-manager-remote.el ends here
