;;; claude-manager-remote-core-test.el --- Remote sessions in core  -*- lexical-binding: t; -*-

;; T78-T111 (tasks 3.5 core side, 5.1, 5.2, 5.3 and 6.1 core side) at the
;; level of `claude-manager-create', `claude-manager-resume',
;; `claude-manager-kill' and the title reader, for sessions whose directory is
;; a TRAMP name `/ssh:testhost:PATH'.
;;
;; Everything runs against the fake remote of claude-manager-remote-test-helper
;; (test/bin/ssh-stub): the launch goes through the real eat backend
;; (terminal) with `claude-manager-ssh-program' pointing at the stub, and the
;; "remote" claude is the pipeline stub (see test/bin/claude-pipeline-stub).
;; The backend bound in `claude-manager-backend' (the spy of the core tests)
;; serves local sessions only.
;;
;; The E-level cases T87, T90, T91, T103 and T112-T118 are in
;; claude-manager-remote-pipeline-test.el, which uses the helpers below.
;;
;; What these tests rely on beyond the spec (the implementer follows it):
;; - the user is asked with `read-passwd' (what `password-read' calls) and
;;   `y-or-n-p'; both are stubbed here and the prompts recorded;
;; - the remote claude is run through the stub as in test/bin/remote/claude:
;;   control files in $HOME/pipe/ of the fake remote;
;; - the host of the password-cache key `claude-manager:HOST' is the bare host
;;   name (here `testhost'), without user or port.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'tramp)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-remote nil t)
(require 'claude-manager-commands nil t)

(defconst claude-manager-remote-core-test--host "testhost")

(defconst claude-manager-remote-core-test--password "Zq7-correct-pw"
  "The keychain password of the fake locked Mac.")

(defconst claude-manager-remote-core-test--password-key
  "claude-manager:testhost")

(defvar claude-manager-remote-core-test--password-prompts nil
  "Prompts given to the stubbed `read-passwd', newest first.")

(defvar claude-manager-remote-core-test--confirm-prompts nil
  "Prompts given to the stubbed `y-or-n-p', newest first.")

;;; Environment

(defun claude-manager-remote-core-test--quiesce ()
  "Kill every live session and wait until the manager has seen them die.
Their exit handlers schedule timers; letting those run here keeps them out of
the next test."
  (dolist (s (claude-manager-sessions))
    (when-let* ((h (claude-manager-session-handle s)))
      (ignore-errors (claude-manager-host-kill h))))
  (claude-manager-test-wait-until
   (lambda ()
     (cl-notany (lambda (s)
                  (and (claude-manager-session-handle s)
                       (claude-manager-host-live-p (claude-manager-session-handle s))))
                (claude-manager-sessions)))
   5)
  (claude-manager-test-settle 0.2)
  (claude-manager-core-test-flush 3)
  ;; Terminal buffers of dead sessions must not leak into the next test.
  (dolist (b (buffer-list))
    (when (string-prefix-p "*claude-manager:" (buffer-name b))
      (let ((kill-buffer-query-functions nil))
        (ignore-errors (kill-buffer b))))))

(defmacro claude-manager-remote-core-test-with (&rest body)
  "Run BODY (keywords of `claude-manager-remote-test-with' first) in a core
test environment plus a fake remote host.  Sessions still alive at the end are
killed and awaited before the environment is torn down."
  (declare (indent 0))
  (let (options)
    (while (keywordp (car body))
      (push (pop body) options)
      (push (pop body) options))
    `(claude-manager-core-test-with
       (claude-manager-remote-test-with
         ,@(nreverse options)
         (unwind-protect (progn ,@body)
           (ignore-errors (claude-manager-remote-core-test--quiesce)))))))

(defmacro claude-manager-remote-core-test-ui (password confirm &rest body)
  "Run BODY with `read-passwd' returning PASSWORD and `y-or-n-p' CONFIRM.
Both are forms evaluated at each question; the prompts are recorded."
  (declare (indent 2))
  `(let ((claude-manager-remote-core-test--password-prompts nil)
         (claude-manager-remote-core-test--confirm-prompts nil))
     (cl-letf (((symbol-function 'read-passwd)
                (lambda (prompt &rest _)
                  (push prompt claude-manager-remote-core-test--password-prompts)
                  ,password))
               ((symbol-function 'y-or-n-p)
                (lambda (prompt &rest _)
                  (push prompt claude-manager-remote-core-test--confirm-prompts)
                  ,confirm)))
       ,@body)))

(defmacro claude-manager-remote-core-test-with-locked-keychain (extra-env &rest body)
  "Like `claude-manager-remote-core-test-with' on a Mac whose keychain is locked.
EXTRA-ENV is a list of more stub environment entries.  The password cache is
empty before and after BODY."
  (declare (indent 1))
  `(claude-manager-remote-core-test-with
     :programs '("uname" "claude" "git" "security")
     :env (append '("SSH_STUB_UNAME=Darwin" "SSH_STUB_AUTH"
                    "SSH_STUB_KEYCHAIN=locked"
                    "SSH_STUB_KEYCHAIN_PASSWORD=Zq7-correct-pw")
                  ,extra-env)
     (let ((password-cache t)
           (password-cache-expiry 60))
       (password-cache-remove claude-manager-remote-core-test--password-key)
       (unwind-protect (progn ,@body)
         (password-cache-remove claude-manager-remote-core-test--password-key)))))

(defun claude-manager-remote-core-test-boot ()
  "Start the manager and open the panel."
  (claude-manager-startup)
  (claude-manager-panel-open))

;;; Paths

(defun claude-manager-remote-core-test-tramp (path &optional user port)
  "The TRAMP name of remote PATH on the fake host."
  (format "/ssh:%s%s%s:%s"
          (if user (concat user "@") "")
          claude-manager-remote-core-test--host
          (if port (format "#%s" port) "")
          path))

(defun claude-manager-remote-core-test-dir (name)
  "Create directory NAME in the remote HOME; return its local path."
  (let ((d (claude-manager-remote-test-file name)))
    (make-directory d t)
    d))

(defun claude-manager-remote-core-test-create (name)
  "Create a session in new remote directory NAME; return it."
  (claude-manager-create
   (claude-manager-remote-core-test-tramp
    (claude-manager-remote-core-test-dir name))))

(defun claude-manager-remote-core-test-seed (&rest specs)
  "Save dead remote sessions in the registry and start the manager.
Each of SPECS is a plist (:id :claude-id :dir :name :tags :title); the dir is
a local path of the fake remote.  Return the list of session ids."
  (claude-manager-registry-save
   (cl-loop
    for spec in specs
    for n from 0
    collect (make-claude-manager-session
             :id (plist-get spec :id)
             :claude-session-id (or (plist-get spec :claude-id)
                                    (plist-get spec :id))
             :dir (claude-manager-remote-core-test-tramp (plist-get spec :dir))
             :name (plist-get spec :name)
             :title (plist-get spec :title)
             :tags (or (plist-get spec :tags) '("seed"))
             :created (+ 1700000000.0 n) :state 'idle)))
  (claude-manager-remote-core-test-boot)
  (mapcar (lambda (s) (plist-get s :id)) specs))

;;; Stub log

(defun claude-manager-remote-core-test--launches ()
  (claude-manager-remote-test-launch-calls))

(defun claude-manager-remote-core-test-wait-launches (n &optional timeout)
  "Wait until N launch calls are logged; return them."
  (claude-manager-test-wait-until
   (lambda () (>= (length (claude-manager-remote-core-test--launches)) n))
   (or timeout 10))
  (claude-manager-remote-core-test--launches))

(defun claude-manager-remote-core-test--command (call)
  "The remote command (last word) of stub CALL."
  (car (last (plist-get call :argv))))

(defun claude-manager-remote-core-test--tail-calls ()
  "Stub calls of the asynchronous title reader."
  (cl-remove-if-not
   (lambda (c) (string-match-p "tail -c"
                               (claude-manager-remote-core-test--command c)))
   (claude-manager-remote-test-calls)))

(defun claude-manager-remote-core-test--socket-of (call)
  "The remote socket path given to -R in launch CALL."
  (let ((r (cadr (member "-R" (plist-get call :argv)))))
    (and r (car (split-string r ":")))))

(defun claude-manager-remote-core-test--call-for (id)
  "The launch call whose -R names a socket of session ID."
  (cl-find-if (lambda (c)
                (string-match-p (regexp-quote id)
                                (or (claude-manager-remote-core-test--socket-of c) "")))
              (claude-manager-remote-core-test--launches)))

(defun claude-manager-remote-core-test--visible-buffers ()
  (sort (cl-remove-if (lambda (n) (string-prefix-p " " n))
                      (mapcar #'buffer-name (buffer-list)))
        #'string<))

(defun claude-manager-remote-core-test--refused (thunk &optional max-calls)
  "Run THUNK, which must signal `user-error' and leave nothing behind.
At most MAX-CALLS (default 1: the preflight) stub calls may have been made.
Return the message."
  (let* ((buffers (claude-manager-remote-core-test--visible-buffers))
         (err (should-error (funcall thunk) :type 'user-error))
         (calls (claude-manager-remote-test-calls)))
    (should (null (claude-manager-remote-test-launch-calls)))
    (should (<= (length calls) (or max-calls 1)))
    (should-not (cl-some (lambda (c) (member "-R" (plist-get c :argv))) calls))
    (should (null (claude-manager-sessions)))
    (should-not (file-exists-p claude-manager-registry-file))
    (should (equal buffers (claude-manager-remote-core-test--visible-buffers)))
    (cadr err)))

;;; Pipeline stub control

(defun claude-manager-remote-core-test--ctl (name &optional sid)
  (claude-manager-remote-test-file
   (concat "pipe/" (and sid (concat sid "/")) name)))

(defun claude-manager-remote-core-test-wait-ctl (name &optional sid timeout)
  "Wait until control file NAME of the fake claude exists."
  (claude-manager-test-wait-until
   (lambda () (file-exists-p (claude-manager-remote-core-test--ctl name sid)))
   (or timeout 10)))

(defun claude-manager-remote-core-test-wait-ready (&optional sid timeout)
  (claude-manager-remote-core-test-wait-ctl "ready" sid timeout))

(defun claude-manager-remote-core-test-ctl-read (name &optional sid)
  "Trimmed contents of control file NAME, or nil."
  (let ((s (claude-manager-remote-test--read-file
            (claude-manager-remote-core-test--ctl name sid))))
    (and s (string-trim (decode-coding-string s 'utf-8)))))

(defun claude-manager-remote-core-test-touch (name &optional sid)
  (let ((f (claude-manager-remote-core-test--ctl name sid)))
    (make-directory (file-name-directory f) t)
    (write-region "" nil f nil 'silent)))

(defun claude-manager-remote-core-test-stub-args (&optional sid)
  "The argv the fake remote claude received."
  (mapcar (lambda (l) (decode-coding-string (base64-decode-string l) 'utf-8))
          (split-string
           (or (claude-manager-remote-test--read-file
                (claude-manager-remote-core-test--ctl "args" sid))
               "")
           "\n" t)))

(defun claude-manager-remote-core-test-pgid (&optional sid)
  (string-to-number (or (claude-manager-remote-core-test-ctl-read "pgid" sid) "0")))

(defun claude-manager-remote-core-test-finish-claude (&optional sid)
  "Release the four steps of the fake claude and make it exit normally."
  (dotimes (i 4)
    (claude-manager-remote-core-test-touch (format "go-%d" (1+ i)) sid)
    (should (claude-manager-remote-core-test-wait-ctl
             (format "done-%d" (1+ i)) sid)))
  (claude-manager-remote-core-test-touch "exit" sid))

(defun claude-manager-remote-core-test-reset-pipe ()
  "Remove the control files, so the next launch can be told apart."
  (let ((d (claude-manager-remote-test-file "pipe")))
    (when (file-directory-p d) (delete-directory d t))))

(defun claude-manager-remote-core-test-wait-group-gone (pgid &optional timeout)
  "Wait until no live process belongs to group PGID."
  (claude-manager-test-wait-until
   (lambda () (not (claude-manager-remote-test-group-alive-p pgid)))
   (or timeout 10)))

(defun claude-manager-remote-core-test-kill-remote-group (pgid)
  "Kill the remote group PGID outright, as a dying host would."
  (signal-process (- pgid) 9)
  (should (claude-manager-remote-core-test-wait-group-gone pgid)))

(defun claude-manager-remote-core-test-sockets ()
  "The remote socket files left in the remote cache directory."
  (let ((d (claude-manager-remote-test-file ".cache/claude-manager")))
    (and (file-directory-p d)
         (directory-files d nil "\\.sock\\'"))))

;;; Panel

(defun claude-manager-remote-core-test-label (id)
  (claude-manager-core-test-flush 1)
  (nth 0 (claude-manager-core-test-row id)))

(defun claude-manager-remote-core-test-wait-label (id label &optional timeout)
  (claude-manager-test-wait-until
   (lambda () (equal label (claude-manager-remote-core-test-label id)))
   (or timeout 5)))

;;; Panel commands

(defun claude-manager-remote-core-test-command-on-row (id command)
  "Call panel COMMAND with point on the row of session ID, in the panel buffer."
  (claude-manager-core-test-flush 2)
  (with-current-buffer (claude-manager-panel-buffer)
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
      (forward-line 1))
    (should (equal id (tabulated-list-get-id)))
    (funcall command)))

;;; Keychain stub log

(defun claude-manager-remote-core-test-keychain-log ()
  "Lines of the fake `security' log in the remote HOME."
  (split-string (or (claude-manager-remote-test-read ".stub-keychain/log") "")
                "\n" t))

;;; Events

(defun claude-manager-remote-core-test-event (session name &optional transcript)
  "Send hook event NAME (a string such as \"Stop\") for SESSION."
  (let ((id (claude-manager-session-id session)))
    (claude-manager-hook-receive
     id
     (claude-manager-test-encode-payload
      (append (list (cons 'hook_event_name name) (cons 'session_id id))
              (and transcript (list (cons 'transcript_path transcript))))))))

(defun claude-manager-remote-core-test-run-due-timers ()
  "Run the due timers, idle ones too, without waiting for any process."
  (claude-manager-test-run-timers)
  (dolist (tm (copy-sequence timer-idle-list))
    (when (memq tm timer-idle-list) (timer-event-handler tm))))

(defun claude-manager-remote-core-test-stop-title-reads ()
  "Terminate the stub processes of title reads, so a test does not wait for them."
  (dolist (c (claude-manager-remote-core-test--tail-calls))
    (ignore-errors (signal-process (plist-get c :pid) 'SIGTERM))))

;;; T78 unsupported methods

(ert-deftest claude-manager-create-refuses-a-remote-path-that-is-not-plain-ssh-without-touching-anything ()
  "T78: another method or several hops is a user-error; no ssh call, no session, no file, no buffer."
  :tags '(:integration)
  (dolist (path '("/scp:testhost:/tmp" "/ssh:a|ssh:b:/tmp" "/sudo::/tmp"))
    (claude-manager-remote-core-test-with
      (let ((msg (claude-manager-remote-core-test--refused
                  (lambda () (claude-manager-create path)))))
        (should (stringp msg))
        (should-not (string-empty-p msg))
        (should (null (claude-manager-remote-test-calls)))))))

;;; T79 preflight refusals

(defmacro claude-manager-remote-core-test--refusal (name doc opts regexp)
  "Define test NAME: create on a host set up by OPTS is refused naming REGEXP."
  (declare (indent 2))
  `(ert-deftest ,name ()
     ,doc
     :tags '(:integration)
     (claude-manager-remote-core-test-with ,@opts
       (let ((msg (claude-manager-remote-core-test--refused
                   (lambda ()
                     (claude-manager-create
                      (claude-manager-remote-core-test-tramp
                       (claude-manager-remote-core-test-dir "proj")))))))
         (should (string-match-p claude-manager-remote-core-test--host msg))
         (should (string-match-p ,regexp msg))))))

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-without-jq-naming-host-and-program
  "T79: jq missing: error naming host and jq; only the preflight ran."
  (:hide '("jq")) "jq")

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-whose-nc-has-no-unix-sockets
  "T79: nc without -U: error naming host and nc; only the preflight ran."
  (:programs '("uname" "claude" "git" "nc")) "\\<nc\\>")

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-that-answers-255
  "T79: ssh exits 255: error naming the host; no launch."
  (:env '("SSH_STUB_EXIT=255")) "")

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-where-claude-is-not-logged-in
  "T79: auth none: error naming the host and Claude; no launch."
  (:env '("SSH_STUB_AUTH")) "Claude")

(ert-deftest claude-manager-create-refuses-a-missing-remote-directory-naming-it ()
  "T79: a directory that does not exist is an error naming it; no launch, no row."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((msg (claude-manager-remote-core-test--refused
                (lambda ()
                  (claude-manager-create
                   (claude-manager-remote-core-test-tramp
                    (claude-manager-remote-test-file "no-such-dir")))))))
      (should (string-match-p "no-such-dir" msg)))))

;;; T80-T84 the launch

(ert-deftest claude-manager-create-runs-one-preflight-then-one-tty-launch-with-the-ssh-options ()
  "T80: one preflight, one launch: -tt, keepalive options, -R and the port and user of the path."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-create
               (claude-manager-remote-core-test-tramp dir "bob" 2222)))
           (id (claude-manager-session-id s))
           (launches (claude-manager-remote-core-test-wait-launches 1)))
      (should (= 1 (length launches)))
      (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
      (should-not (member "-tt" (plist-get
                                 (car (claude-manager-remote-test-calls)) :argv)))
      (let ((argv (plist-get (car launches) :argv)))
        (should (member "-tt" argv))
        (should (member "ExitOnForwardFailure=yes" argv))
        (should (member "ServerAliveInterval=15" argv))
        (should (member "ServerAliveCountMax=3" argv))
        (should (equal "2222" (cadr (member "-p" argv))))
        (should (equal "bob" (cadr (member "-l" argv))))
        (should (member claude-manager-remote-core-test--host argv))
        (should (string-match-p
                 (concat "\\`" (regexp-quote claude-manager-remote-test-home)
                         "/\\.cache/claude-manager/" (regexp-quote id)
                         "-[0-9a-f]\\{8\\}\\.sock:"
                         (regexp-quote (claude-manager-hooks-socket)) "\\'")
                 (cadr (member "-R" argv))))))))

(ert-deftest claude-manager-create-stores-the-physical-remote-path-as-the-tramp-dir ()
  "T81: the session dir and the registry dir are /ssh:HOST:PHYSICAL-PATH, links resolved."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((real (claude-manager-remote-core-test-dir "real"))
           (link (claude-manager-remote-test-file "link")))
      (make-symbolic-link real link)
      (let* ((s (claude-manager-create
                 (claude-manager-remote-core-test-tramp link)))
             (expected (claude-manager-remote-core-test-tramp
                        (file-truename real))))
        (should (equal expected (claude-manager-session-dir s)))
        (should (equal expected
                       (plist-get (claude-manager-core-test-saved-entry
                                   (claude-manager-session-id s))
                                  :dir)))))))

(ert-deftest claude-manager-create-runs-the-claude-found-on-the-login-path-with-id-and-settings ()
  "T82: claude exists only on the login PATH; it runs with --session-id ID and --settings JSON."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :programs '("uname" "git")
    :login-programs '("claude")
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((args (claude-manager-remote-core-test-stub-args)))
        (should (equal (list "--session-id" id "--settings")
                       (seq-take args 3)))
        (let ((json (json-parse-string (nth 3 args) :object-type 'alist)))
          (should (alist-get 'hooks json)))
        (should (string-match-p "--nc" (nth 3 args)))))))

(ert-deftest claude-manager-create-gives-the-remote-claude-the-configured-term ()
  "T83: the remote TERM is `claude-manager-remote-term'."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-create "proj")
    (should (claude-manager-remote-core-test-wait-ready))
    (should (equal claude-manager-remote-term
                   (claude-manager-remote-core-test-ctl-read "term")))
    ;; Design D9: the remote has no terminfo of eat, so COLORTERM says colors.
    (should (equal "truecolor"
                   (claude-manager-remote-core-test-ctl-read "colorterm")))))

(ert-deftest claude-manager-remote-sessions-never-open-a-tramp-connection ()
  "T84: create, kill and resume leave no TRAMP connection and never reach the real ssh."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (null (tramp-list-connections)))
      (claude-manager-kill id)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-resume id)
      (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (null (tramp-list-connections)))
      (claude-manager-kill id)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (null (tramp-list-connections)))
      (should-not (file-exists-p
                   (expand-file-name "ssh-guard.log" (getenv "HOME")))))))

;;; T85-T89 keychain password

(ert-deftest claude-manager-create-on-an-unlocked-keychain-never-asks-for-a-password ()
  "T85: Darwin with the keychain open: no password prompt; claude is authenticated."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :programs '("uname" "claude" "git" "security")
    :env '("SSH_STUB_UNAME=Darwin" "SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=open")
    (claude-manager-remote-core-test-ui "never-used" nil
      (claude-manager-remote-core-test-create "proj")
      (should (claude-manager-remote-core-test-wait-ready))
      (should (null claude-manager-remote-core-test--password-prompts))
      (should (equal "ok" (claude-manager-remote-core-test-ctl-read "auth"))))))

(ert-deftest claude-manager-create-on-a-locked-keychain-asks-once-hidden-and-verifies-over-stdin ()
  "T86: one hidden prompt naming the host; the password reaches security by stdin; session launched."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (let ((s (claude-manager-remote-core-test-create "proj")))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should (string-match-p claude-manager-remote-core-test--host
                                (car claude-manager-remote-core-test--password-prompts)))
        (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
        (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
        ;; The preflight and the verification are the two calls without a tty.
        (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
        (should (cl-some
                 (lambda (line)
                   (and (string-match-p " match " line)
                        (string-match-p
                         (format "stdin-bytes=%d "
                                 (string-bytes
                                  claude-manager-remote-core-test--password))
                         line)))
                 (claude-manager-remote-core-test-keychain-log)))))))

(ert-deftest claude-manager-create-with-a-wrong-keychain-password-fails-and-forgets-it ()
  "T88: user-error naming the host; no launch, row or registry; the password is not cached."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui "bad-pw-1" nil
      (let ((msg (claude-manager-remote-core-test--refused
                  (lambda ()
                    (claude-manager-create
                     (claude-manager-remote-core-test-tramp
                      (claude-manager-remote-core-test-dir "proj"))))
                  ;; The preflight and the verification are two calls.
                  2)))
        (should (string-match-p claude-manager-remote-core-test--host msg)))
      (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
      (should-not (password-in-cache-p
                   claude-manager-remote-core-test--password-key))
      ;; The wrong password did go over stdin, and did not unlock anything.
      (should (cl-some (lambda (l) (and (string-match-p "no-match" l)
                                        (string-match-p "stdin-bytes=8 " l)))
                       (claude-manager-remote-core-test-keychain-log))))))

(ert-deftest claude-manager-a-remembered-keychain-password-is-not-asked-again-by-create-or-resume ()
  "T89: two creates and a resume on the same locked host ask once in total; all launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (claude-manager-remote-core-test-boot)
      (let* ((a (claude-manager-remote-core-test-create "proj-a"))
             (b (claude-manager-remote-core-test-create "proj-b")))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))
        (claude-manager-kill (claude-manager-session-id a))
        (should (claude-manager-core-test-wait-state a 'dead 10))
        (claude-manager-resume (claude-manager-session-id a))
        (should (= 3 (length (claude-manager-remote-core-test-wait-launches 3))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should (claude-manager-host-live-p (claude-manager-session-handle a)))
        (should (claude-manager-host-live-p (claude-manager-session-handle b)))))))

(ert-deftest claude-manager-with-password-cache-off-the-keychain-password-is-never-remembered ()
  "With `password-cache' nil a locked-keychain create launches but caches nothing; the next create asks again."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((password-cache nil))
      (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
        (claude-manager-remote-core-test-create "proj-a")
        (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should-not (password-in-cache-p
                     claude-manager-remote-core-test--password-key))
        (claude-manager-remote-core-test-create "proj-b")
        (should (= 2 (length claude-manager-remote-core-test--password-prompts)))
        (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))))))

;;; T92-T96 how a remote session ends

(defun claude-manager-remote-core-test--cut-connection (session)
  "Make the stub of SESSION exit 255, leaving its remote side running."
  (let ((call (claude-manager-remote-core-test--call-for
               (claude-manager-session-id session))))
    (should call)
    (signal-process (plist-get call :pid) 'SIGUSR1)))

(ert-deftest claude-manager-a-session-whose-ssh-exits-255-is-dead-because-of-the-connection ()
  "T92: SIGUSR1 to the stub (exit 255): MUERTA with the connection mark in the row."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA"))
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "MUERTA (conexión)"
                     (claude-manager-remote-core-test-label id)))
      (should (eql 255 (claude-manager-host-exit-status
                        (claude-manager-session-handle s)))))))

(ert-deftest claude-manager-a-remote-claude-that-exits-normally-is-dead-without-the-connection-mark ()
  "T93: the remote claude exits 0: MUERTA, no mark."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-finish-claude)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id)))
      (should (eql 0 (claude-manager-host-exit-status
                      (claude-manager-session-handle s)))))))

(ert-deftest claude-manager-a-local-session-exiting-255-gets-no-connection-mark ()
  "T94: only remote sessions are marked: a local process exiting 255 is a plain MUERTA."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-host-contract-finish
       claude-manager-backend (claude-manager-session-handle s) 255)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id)))
      (should-not (claude-manager-session-lost-connection s)))))

(ert-deftest claude-manager-resuming-after-a-lost-connection-clears-the-mark-for-a-normal-exit ()
  "T95: lost connection, resume, normal exit: the second death has no mark."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "MUERTA (conexión)"
                     (claude-manager-remote-core-test-label id)))
      (claude-manager-remote-core-test-kill-remote-group
       (claude-manager-remote-core-test-pgid))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-resume id)
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA"))
      (claude-manager-remote-core-test-finish-claude)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-killing-a-remote-session-with-k-leaves-it-dead-without-the-mark ()
  "T96: k on a remote row and a yes: MUERTA, no connection mark."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui nil t
      (let* ((s (claude-manager-remote-core-test-create "proj"))
             (id (claude-manager-session-id s)))
        (should (claude-manager-remote-core-test-wait-ready))
        (claude-manager-remote-core-test-command-on-row
         id #'claude-manager-kill-session)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (should (equal "MUERTA" (claude-manager-remote-core-test-label id)))
        (should-not (claude-manager-session-lost-connection s))))))

;;; T97-T104 resume

(ert-deftest claude-manager-resume-after-a-cut-relaunches-the-conversation-on-the-same-host-keeping-name-and-tags ()
  "T97: --resume CLAUDE-ID, same host and physical cwd, --name, name and tags kept, ESPERA, a new nonce."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-create (claude-manager-remote-core-test-tramp dir)))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "api")
      (claude-manager-set-tags id '("t1" "t2"))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (claude-manager-remote-core-test-kill-remote-group
       (claude-manager-remote-core-test-pgid))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-resume id)
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((args (claude-manager-remote-core-test-stub-args))
            (launches (claude-manager-remote-core-test-wait-launches 2)))
        (should (equal id (cadr (member "--resume" args))))
        (should-not (member "--session-id" args))
        (should (equal "api" (cadr (member "--name" args))))
        (should (equal (file-truename dir)
                       (claude-manager-remote-core-test-ctl-read "cwd")))
        (should (member claude-manager-remote-core-test--host
                        (plist-get (nth 1 launches) :argv)))
        (should-not (equal (claude-manager-remote-core-test--socket-of (nth 0 launches))
                           (claude-manager-remote-core-test--socket-of (nth 1 launches)))))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA"))
      (should (equal "api" (nth 1 (claude-manager-core-test-row id))))
      (should (equal '("t1" "t2") (claude-manager-session-tags s)))
      (should (equal "t1 t2" (nth 2 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-resume-asks-once-naming-the-host-when-the-conversation-is-still-alive ()
  "T98: a live remote claude of the conversation: y-or-n-p asked once, mentioning the host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (claude-manager-remote-test-spawn-orphan id)
      (claude-manager-remote-core-test-ui nil nil
        (ignore-errors (claude-manager-resume id))
        (should (= 1 (length claude-manager-remote-core-test--confirm-prompts)))
        (should (string-match-p claude-manager-remote-core-test--host
                                (car claude-manager-remote-core-test--confirm-prompts)))))))

(ert-deftest claude-manager-resume-declined-leaves-the-remote-process-and-the-session-untouched ()
  "T99: answering no: user-error saying it is still active on the host; no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let ((pgid (claude-manager-remote-test-spawn-orphan id)))
        (claude-manager-remote-core-test-ui nil nil
          (let ((msg (cadr (should-error (claude-manager-resume id)
                                         :type 'user-error))))
            (should (string-match-p claude-manager-remote-core-test--host msg))
            (should (string-match-p "activa" msg))))
        (claude-manager-test-settle 0.3)
        (should (null (claude-manager-remote-test-launch-calls)))
        (should (claude-manager-remote-test-group-alive-p pgid))
        (should (eq 'dead (claude-manager-session-state
                           (claude-manager-session-get id))))
        (should (equal "MUERTA" (claude-manager-remote-core-test-label id)))))))

(ert-deftest claude-manager-resume-accepted-ends-the-remote-process-before-launching ()
  "T100: answering yes: the orphan's group is gone before the launch starts; ESPERA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let* ((pgid (claude-manager-remote-test-spawn-orphan id))
             (alive-at-launch nil)
             (probe (lambda (&rest _)
                      (push (claude-manager-remote-test-group-alive-p pgid)
                            alive-at-launch))))
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-orphan-probe)))
        (unwind-protect
            (claude-manager-remote-core-test-ui nil t
              (claude-manager-resume id))
          (advice-remove 'claude-manager-host-start 'cm-test-orphan-probe))
        (should (equal '(nil) alive-at-launch))
        (should-not (claude-manager-remote-test-group-alive-p pgid))
        (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
        (should (claude-manager-remote-core-test-wait-label id "ESPERA"))))))

(ert-deftest claude-manager-resume-gives-up-when-the-remote-process-ignores-term ()
  "T101: the orphan ignores TERM: an error after about 10 s (under 15), no launch, still MUERTA."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let ((pgid (claude-manager-remote-test-spawn-orphan id :ignore-term t))
            (start (float-time))
            (started nil))
        (advice-add 'claude-manager-host-start :before
                    (lambda (&rest _) (setq started t))
                    '((name . cm-test-start-probe)))
        (unwind-protect
            (claude-manager-remote-core-test-ui nil t
              (should-error (claude-manager-resume id)))
          (advice-remove 'claude-manager-host-start 'cm-test-start-probe))
        (let ((elapsed (- (float-time) start)))
          (should (>= elapsed 8.0))
          (should (< elapsed 15.0)))
        (should-not started)
        (should (null (claude-manager-remote-test-launch-calls)))
        (should (claude-manager-remote-test-group-alive-p pgid))
        (should (equal "MUERTA" (claude-manager-remote-core-test-label id)))))))

(ert-deftest claude-manager-resume-on-a-host-that-lost-nc-names-nc-and-stays-dead ()
  "T102: no nc with -U on the host: error naming nc, no launch, MUERTA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :programs '("uname" "claude" "git" "nc")
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let ((msg (cadr (should-error (claude-manager-resume id)
                                     :type 'user-error))))
        (should (string-match-p "\\<nc\\>" msg)))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (eq 'dead (claude-manager-session-state
                         (claude-manager-session-get id))))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-a-session-loaded-from-the-registry-resumes-on-its-host-with-its-name ()
  "T104: a registry session named api resumes with `R' on its host: --resume and --name api."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed
       (list :id id :dir dir :name "api" :tags '("proj")))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id)))
      (claude-manager-remote-core-test-command-on-row
       id #'claude-manager-resume-session)
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((args (claude-manager-remote-core-test-stub-args)))
        (should (equal id (cadr (member "--resume" args))))
        (should (equal "api" (cadr (member "--name" args)))))
      (should (member claude-manager-remote-core-test--host
                      (plist-get (car (claude-manager-remote-core-test-wait-launches 1))
                                 :argv)))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA"))
      (should (equal "api" (nth 1 (claude-manager-core-test-row id)))))))

;;; T105-T111 remote title

(defconst claude-manager-remote-core-test--transcript-name "transcript.jsonl")

(defun claude-manager-remote-core-test--put-transcript ()
  "Copy the one-title transcript into the remote HOME; return its remote path."
  (let ((dest (claude-manager-remote-test-file
               claude-manager-remote-core-test--transcript-name)))
    (copy-file claude-manager-core-test-transcript dest t)
    dest))

(defun claude-manager-remote-core-test--put-usage-transcript ()
  "Copy the usage transcript into the remote HOME; return its remote path."
  (let ((dest (claude-manager-remote-test-file "usage.jsonl")))
    (copy-file claude-manager-core-test-usage-transcript dest t)
    dest))

(ert-deftest claude-manager-stop-on-a-remote-session-reads-the-title-over-ssh-and-saves-it ()
  "T105: after a Stop the title read in the background becomes the name and is saved."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (equal "proj" (claude-manager-naming-effective-name s)))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (equal "Unico titulo" (claude-manager-session-title s)))
               10))
      (claude-manager-core-test-flush 2)
      (should (equal "Unico titulo" (claude-manager-naming-effective-name s)))
      (should (equal "Unico titulo" (nth 1 (claude-manager-core-test-row id))))
      (should (equal "Unico titulo"
                     (plist-get (claude-manager-core-test-saved-entry id) :title))))))

(defun claude-manager-remote-core-test--title-fails (path extra-env)
  "Stop a fresh remote session with transcript PATH under EXTRA-ENV; check it fails softly."
  (claude-manager-remote-core-test-boot)
  (let* ((s (claude-manager-remote-core-test-create "proj"))
         (id (claude-manager-session-id s)))
    (should (claude-manager-remote-core-test-wait-ready))
    (let ((process-environment (append extra-env process-environment)))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (let ((c (car (claude-manager-remote-core-test--tail-calls))))
                   (and c (plist-get c :exit))))
               10))
      (claude-manager-test-settle 0.3)
      (claude-manager-core-test-flush 3))
    (should-not (claude-manager-session-title s))
    (should (equal "proj" (claude-manager-naming-effective-name s)))
    (should (equal "proj" (nth 1 (claude-manager-core-test-row id))))))

(ert-deftest claude-manager-a-missing-remote-transcript-keeps-the-directory-name ()
  "T106: tail fails on a missing file: no title, the directory name stays, the panel renders."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test--title-fails
     (claude-manager-remote-test-file "no-such-transcript.jsonl") nil)))

(ert-deftest claude-manager-an-ssh-failure-while-reading-the-title-keeps-the-directory-name ()
  "T106: ssh answers 255: no title, the directory name stays, the panel renders."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test--title-fails
     (claude-manager-remote-core-test--put-transcript)
     '("SSH_STUB_EXIT=255"))))

(ert-deftest claude-manager-scheduling-a-remote-title-read-never-waits-for-ssh ()
  "T107: with a stub that sleeps 5 s, receiving a Stop and running the due timers take under 50 ms each."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      ;; Warm up the paths of the receiver before measuring.
      (claude-manager-remote-core-test-event s "UserPromptSubmit")
      (claude-manager-remote-core-test-run-due-timers)
      (let ((process-environment (cons "SSH_STUB_SLEEP=5" process-environment)))
        (unwind-protect
            (let ((t0 (float-time)) receive timers)
              (claude-manager-remote-core-test-event s "Stop" path)
              (setq receive (- (float-time) t0)
                    t0 (float-time))
              (claude-manager-remote-core-test-run-due-timers)
              (setq timers (- (float-time) t0))
              (should (< receive 0.05))
              (should (< timers 0.05))
              ;; The read did start, or the measurement means nothing.
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-remote-core-test--tail-calls))
                       5)))
          (claude-manager-remote-core-test-stop-title-reads))))))

(ert-deftest claude-manager-two-stops-during-a-slow-title-read-start-a-single-ssh-tail ()
  "T108: a second Stop while the first read is still running starts no second tail."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((process-environment (cons "SSH_STUB_SLEEP=5" process-environment)))
        (unwind-protect
            (progn
              (claude-manager-remote-core-test-event s "Stop" path)
              (claude-manager-remote-core-test-run-due-timers)
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-remote-core-test--tail-calls))
                       5))
              (claude-manager-remote-core-test-event s "UserPromptSubmit")
              (claude-manager-remote-core-test-event s "Stop" path)
              (claude-manager-remote-core-test-run-due-timers)
              (claude-manager-test-settle 0.5)
              (should (= 1 (length (claude-manager-remote-core-test--tail-calls)))))
          (claude-manager-remote-core-test-stop-title-reads))))))

(ert-deftest claude-manager-a-manually-named-remote-session-reads-the-transcript-once-for-context-only ()
  "T67: with a manual name, a Stop still reads the tail once (context), but the name stays."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-usage-transcript)))
      (claude-manager-rename (claude-manager-session-id s) "mio")
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (claude-manager-session-context s))
               10))
      (claude-manager-test-settle 0.5)
      (should (= 1 (length (claude-manager-remote-core-test--tail-calls))))
      (should (= 25 (claude-manager-session-context s)))
      (should-not (claude-manager-session-title s))
      (should (equal "mio" (claude-manager-naming-effective-name s))))))

(ert-deftest claude-manager-stop-on-a-remote-session-updates-context-and-title-with-one-tail ()
  "T66: one ssh tail yields both the context and the title; the row shows the percentage."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-remote-core-test--put-usage-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (claude-manager-session-context s))
               10))
      (claude-manager-core-test-flush 3)
      (claude-manager-test-settle 0.3)
      (should (= 25 (claude-manager-session-context s)))
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (equal "25%" (nth 6 (claude-manager-core-test-row id))))
      (should (= 1 (length (claude-manager-remote-core-test--tail-calls)))))))

(ert-deftest claude-manager-stop-on-a-remote-session-finds-the-context-behind-large-attachments ()
  "A Stop reads title and context with one ssh call although attachments follow the reply."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-test-write-transcript
                  (claude-manager-remote-test-file "att.jsonl")
                  (concat (claude-manager-test-title-line "Remoto")
                          (claude-manager-test-main-line 50000)
                          (claude-manager-test-attachments 100000)
                          (claude-manager-test-attachments 20000)))))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (claude-manager-session-context s))
               10))
      (claude-manager-core-test-flush 3)
      (claude-manager-test-settle 0.3)
      (should (equal 25 (claude-manager-session-context s)))
      (should (equal "25%" (nth 6 (claude-manager-core-test-row id))))
      (should (= 1 (length (claude-manager-remote-core-test--tail-calls)))))))

(ert-deftest claude-manager-an-ssh-failure-while-reading-usage-keeps-the-last-context ()
  "T68: ssh answers 255: the context stays at 40 and the row renders."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-remote-core-test--put-usage-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (setf (claude-manager-session-context s) 40)
      (let ((process-environment (cons "SSH_STUB_EXIT=255" process-environment)))
        (claude-manager-remote-core-test-event s "Stop" path)
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (let ((c (car (claude-manager-remote-core-test--tail-calls))))
                     (and c (plist-get c :exit))))
                 10))
        (claude-manager-test-settle 0.3)
        (claude-manager-core-test-flush 3))
      (should (= 40 (claude-manager-session-context s)))
      (should (equal "40%" (nth 6 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-events-other-than-stop-cause-no-ssh-call-on-a-remote-session ()
  "T110: prompts, permission and tool events leave the stub log unchanged."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-test-settle 0.3)
      (let ((before (length (claude-manager-remote-test-calls))))
        (dolist (fixture '("user-prompt-submit" "permission-request"
                           "post-tool-use" "user-prompt-submit"))
          (claude-manager-core-test-hook s fixture))
        (claude-manager-core-test-flush 3)
        (claude-manager-test-settle 0.5)
        (should (= before (length (claude-manager-remote-test-calls))))))))

(ert-deftest claude-manager-emacs-keeps-running-timers-while-a-remote-title-read-is-slow ()
  "T111: the largest gap of a 10 ms timer stays under 100 ms during a 5 s title read."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((process-environment (cons "SSH_STUB_SLEEP=5" process-environment))
            (max-gap 0.0) (last nil) (timer nil))
        (unwind-protect
            (progn
              (claude-manager-remote-core-test-event s "Stop" path)
              (claude-manager-remote-core-test-run-due-timers)
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-remote-core-test--tail-calls))
                       5))
              (setq last (float-time))
              (setq timer (run-with-timer
                           0.01 0.01
                           (lambda ()
                             (let ((now (float-time)))
                               (setq max-gap (max max-gap (- now last)) last now)))))
              (let ((pid (plist-get (car (claude-manager-remote-core-test--tail-calls))
                                    :pid)))
                (while (claude-manager-remote-test-process-alive-p pid)
                  (accept-process-output nil 0.01)))
              (cancel-timer timer))
          (when timer (cancel-timer timer))
          (claude-manager-remote-core-test-stop-title-reads))
        (message "claude-manager T111: largest 10 ms-timer gap %.1f ms"
                 (* 1000 max-gap))
        (should (< max-gap 0.1))))))

;;; Terminal buffer name of remote sessions

(defun claude-manager-remote-core-test--buffer-name (session)
  "Name of the terminal buffer of SESSION, or nil."
  (when-let* ((h (claude-manager-session-handle session))
              (b (claude-manager-host-buffer h)))
    (buffer-name b)))

(ert-deftest claude-manager-remote-session-buffer-is-named-after-the-host-and-the-directory ()
  "T32: a session in /ssh:testhost:.../proj has the buffer *claude-manager:testhost:proj*."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj*"
                     (claude-manager-remote-core-test--buffer-name s))))))

(ert-deftest claude-manager-remote-session-buffer-name-leaves-out-the-user-and-the-port ()
  "T32: with user and port in the path, the buffer name still carries the bare host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-create
               (claude-manager-remote-core-test-tramp dir "bob" 2222))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj*"
                     (claude-manager-remote-core-test--buffer-name s))))))

(ert-deftest claude-manager-resuming-a-killed-remote-session-reuses-the-buffer-name ()
  "T33: kill (which kills the buffer) and resume give *claude-manager:testhost:proj* again."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-kill id)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-resume id)
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj*"
                     (claude-manager-remote-core-test--buffer-name s))))))

;;; Background sessions on the host (resume-background-session S1, T42-T50)

(defconst claude-manager-remote-core-test--bg-question
  "La conversación sigue en segundo plano (51fa75a2) en testhost. ¿Detenerla y retomarla aquí? ")
(defconst claude-manager-remote-core-test--bg-refusal
  "La conversación sigue en segundo plano en testhost: ábrela con «claude attach 51fa75a2»")
(defconst claude-manager-remote-core-test--bg-failure
  "No se pudo detener la sesión en segundo plano 51fa75a2 en testhost")

(defun claude-manager-remote-core-test--bg-seed (&optional fixture)
  "Seed a dead remote session of the background conversation; return its id.
FIXTURE (default background-pretty) is what the fake remote lists."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :claude-id claude-manager-test-bg-claude-id
           :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
    (when fixture (claude-manager-remote-test-agents-install fixture))
    id))

(defun claude-manager-remote-core-test--stop-calls ()
  (cl-remove-if-not (lambda (c) (equal (car c) "stop"))
                    (claude-manager-remote-test-agents-log)))

(defun claude-manager-remote-core-test--user-error (id)
  "Resume ID, which must signal `user-error'; return its message."
  (cadr (should-error (claude-manager-resume id) :type 'user-error)))

(ert-deftest claude-manager-resume-asks-once-naming-the-host-when-the-conversation-runs-in-background ()
  "T42: one prompt with the short id and the host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil nil
        (ignore-errors (claude-manager-resume id))
        (should (equal (list claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts))))))

(ert-deftest claude-manager-resume-declined-leaves-the-remote-background-session-and-the-session-untouched ()
  "T43: no: the refusal user-error naming the host; no launch, no stop; MUERTA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--bg-refusal
                       (claude-manager-remote-core-test--user-error id))))
      (claude-manager-test-settle 0.3)
      (should-not (claude-manager-remote-test-launch-calls))
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should (claude-manager-remote-test-agents-listed-p "51fa75a2"))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-accepted-stops-the-remote-background-session-before-launching ()
  "T44: yes: gone at launch, two calls without tty and one launch, --resume, ESPERA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (listed-at-start nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-agents-listed-p "51fa75a2")
                          listed-at-start))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-remote-bg-probe)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil t
            (claude-manager-resume id))
        (advice-remove 'claude-manager-host-start 'cm-test-remote-bg-probe))
      (should (equal '(nil) listed-at-start))
      (should (equal '(("stop" "51fa75a2"))
                     (claude-manager-remote-core-test--stop-calls)))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
      (should (= 1 (length (claude-manager-remote-test-launch-calls))))
      (should (equal claude-manager-test-bg-claude-id
                     (cadr (member "--resume"
                                   (claude-manager-remote-core-test-stub-args)))))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA")))))

(ert-deftest claude-manager-resume-gives-up-when-the-remote-background-session-does-not-stop ()
  "T45: stop ignored: the failure user-error naming the host after 8-15 s; no launch."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-test-agents-flag "stop-ignored")
      (let ((start (float-time)))
        (claude-manager-remote-core-test-ui nil t
          (should (equal claude-manager-remote-core-test--bg-failure
                         (claude-manager-remote-core-test--user-error id))))
        (let ((elapsed (- (float-time) start)))
          (should (>= elapsed 8.0))
          (should (< elapsed 15.0))))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-makes-no-extra-ssh-call-when-only-other-conversations-run-in-background ()
  "T46 (guard): no prompt; one call without tty (the preflight) and one launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "only-others")))
      (claude-manager-remote-core-test-ui nil t
        (claude-manager-resume id)
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
      (should (= 1 (length (claude-manager-remote-test-launch-calls))))
      (should-not (claude-manager-remote-core-test--stop-calls)))))

(ert-deftest claude-manager-resume-proceeds-as-before-when-the-host-cannot-list-background-sessions ()
  "T47 (guard): unsupported `agents' or unreadable JSON: no prompt, one preflight call."
  :tags '(:integration)
  (dolist (breakage (list (lambda () (claude-manager-remote-test-agents-flag
                                      "agents-unsupported"))
                          (lambda () (claude-manager-remote-test-agents-write
                                      "unreadable {not json"))))
    (claude-manager-remote-core-test-with
      (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
        (funcall breakage)
        (claude-manager-remote-core-test-ui nil t
          (claude-manager-resume id)
          (should-not claude-manager-remote-core-test--confirm-prompts))
        (should (claude-manager-remote-core-test-wait-ready))
        (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
        (should (= 1 (length (claude-manager-remote-test-launch-calls))))
        (should (claude-manager-remote-core-test-wait-label id "ESPERA"))))))

(ert-deftest claude-manager-resume-handles-the-background-session-before-the-orphan ()
  "T48: both present, yes to both: two prompts (background first), both ended, launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-test-spawn-orphan
                  claude-manager-test-bg-claude-id)))
      (claude-manager-remote-core-test-ui nil t
        (claude-manager-resume id)
        (let ((prompts (reverse claude-manager-remote-core-test--confirm-prompts)))
          (should (= 2 (length prompts)))
          (should (equal claude-manager-remote-core-test--bg-question
                         (car prompts)))
          (should (string-match-p "activa" (cadr prompts)))))
      (should-not (claude-manager-remote-test-agents-listed-p "51fa75a2"))
      (should-not (claude-manager-remote-test-group-alive-p pgid))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1)))))))

(ert-deftest claude-manager-resume-stops-the-background-session-then-honours-a-no-to-the-orphan ()
  "T49: yes to the background, no to the orphan: orphan user-error, stopped, no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-test-spawn-orphan
                  claude-manager-test-bg-claude-id)))
      (claude-manager-remote-core-test-ui
          nil (and (string-match-p "segundo plano" prompt) t)
        (let ((msg (claude-manager-remote-core-test--user-error id)))
          (should (string-match-p "testhost" msg))
          (should (string-match-p "activa" msg))
          (should-not (string-match-p "segundo plano" msg))))
      (should (equal '(("stop" "51fa75a2"))
                     (claude-manager-remote-core-test--stop-calls)))
      (should-not (claude-manager-remote-test-agents-listed-p "51fa75a2"))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-gives-up-within-seventeen-seconds-when-the-remote-stop-hangs ()
  "T50: `claude stop' hangs on the host: the failure user-error, no launch."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-test-agents-flag "stop-hang")
      (let ((start (float-time)))
        (claude-manager-remote-core-test-ui nil t
          (should (equal claude-manager-remote-core-test--bg-failure
                         (claude-manager-remote-core-test--user-error id))))
        (should (< (- (float-time) start) 17.0)))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

;;; Option `claude-manager-resume-stop-running' on the host (5.1, T57-T66)

(defvar claude-manager-resume-stop-running)

(defconst claude-manager-remote-core-test--orphan-question
  "La conversación sigue activa en testhost. ¿Terminarla y retomarla aquí? ")
(defconst claude-manager-remote-core-test--orphan-refusal
  "La conversación sigue activa en testhost")
(defconst claude-manager-remote-core-test--orphan-failure
  "No se pudo terminar la conversación activa en testhost")

(defun claude-manager-remote-core-test--orphan-of-bg ()
  "Spawn a remote orphan of the background conversation; return its pgid."
  (claude-manager-remote-test-spawn-orphan claude-manager-test-bg-claude-id))

(ert-deftest claude-manager-resume-with-stop-running-t-stops-the-remote-background-session-without-asking ()
  "T57: option t: no prompt; stopped before launching; two calls without tty; ESPERA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (listed-at-start nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-agents-listed-p "51fa75a2")
                          listed-at-start))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-remote-always-probe)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil nil
            (claude-manager-resume id)
            (should-not claude-manager-remote-core-test--confirm-prompts))
        (advice-remove 'claude-manager-host-start 'cm-test-remote-always-probe))
      (should (equal '(nil) listed-at-start))
      (should (equal '(("stop" "51fa75a2"))
                     (claude-manager-remote-core-test--stop-calls)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
      (should (= 1 (length (claude-manager-remote-test-launch-calls))))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA")))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-a-remote-background-session-without-asking ()
  "T58: option nil: the refusal user-error, no prompt, no stop, no launch; MUERTA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil t
        (should (equal claude-manager-remote-core-test--bg-refusal
                       (claude-manager-remote-core-test--user-error id)))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (claude-manager-test-settle 0.3)
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
      (should (claude-manager-remote-test-agents-listed-p "51fa75a2"))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-background-session-does-not-stop ()
  "T59: option t, stop ignored: no prompt, the failure user-error, no launch."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-test-agents-flag "stop-ignored")
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--bg-failure
                       (claude-manager-remote-core-test--user-error id)))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-an-unknown-stop-running-value-asks-about-a-remote-background-session ()
  "T60 (guard): `always' asks; no declines; nothing stops or launches."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running 'always)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--bg-refusal
                       (claude-manager-remote-core-test--user-error id)))
        (should (equal (list claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts)))
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should-not (claude-manager-remote-test-launch-calls)))))

(ert-deftest claude-manager-resume-with-stop-running-t-ends-the-remote-orphan-without-asking ()
  "T61: option t: no prompt; the orphan's group is gone at launch; one launch; ESPERA."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-core-test--orphan-of-bg))
           (alive-at-launch nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-group-alive-p pgid)
                          alive-at-launch))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-orphan-always-probe)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil nil
            (claude-manager-resume id)
            (should-not claude-manager-remote-core-test--confirm-prompts))
        (advice-remove 'claude-manager-host-start 'cm-test-orphan-always-probe))
      (should (equal '(nil) alive-at-launch))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
      (should (claude-manager-remote-core-test-wait-label id "ESPERA")))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-a-remote-orphan-without-asking ()
  "T62: option nil: the orphan refusal user-error, no prompt, group alive, no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil t
        (should (equal claude-manager-remote-core-test--orphan-refusal
                       (claude-manager-remote-core-test--user-error id)))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (claude-manager-test-settle 0.3)
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-orphan-ignores-term ()
  "T63: option t, orphan ignores TERM: no prompt, the failure user-error in 8-15 s."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-test-spawn-orphan
                  claude-manager-test-bg-claude-id :ignore-term t))
           (start (float-time)))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--orphan-failure
                       (claude-manager-remote-core-test--user-error id)))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (let ((elapsed (- (float-time) start)))
        (should (>= elapsed 8.0))
        (should (< elapsed 15.0)))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should (equal "MUERTA" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-an-unknown-stop-running-value-asks-about-a-remote-orphan ()
  "T64 (guard): `always' asks; no declines; the group stays alive; no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running 'always)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--orphan-refusal
                       (claude-manager-remote-core-test--user-error id)))
        (should (equal (list claude-manager-remote-core-test--orphan-question)
                       claude-manager-remote-core-test--confirm-prompts)))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls)))))

(ert-deftest claude-manager-resume-with-stop-running-t-handles-background-and-orphan-without-asking ()
  "T65: option t, both present: no prompt, both ended, one launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil nil
        (claude-manager-resume id)
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should-not (claude-manager-remote-test-agents-listed-p "51fa75a2"))
      (should-not (claude-manager-remote-test-group-alive-p pgid))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1)))))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-the-background-session-first-when-both-are-present ()
  "T66: option nil, both present: the background refusal; nothing stopped or launched."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil t
        (should (equal claude-manager-remote-core-test--bg-refusal
                       (claude-manager-remote-core-test--user-error id)))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls)))))

(provide 'claude-manager-remote-core-test)
;;; claude-manager-remote-core-test.el ends here
