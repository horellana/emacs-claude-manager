;;; claude-manager-remote-core-test-helper.el --- Harness for the remote core tests  -*- lexical-binding: t; -*-

;; The fake-remote harness shared by the remote-core, remote-pipeline and
;; remote-ssh tests: `claude-manager-remote-core-test-with' and its helpers.
;; It lives here so that no test file has to load another one.


;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'tramp)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)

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
         (claude-manager-test-with-real-timers
           (unwind-protect (progn ,@body)
             (ignore-errors (claude-manager-remote-core-test--quiesce))))))))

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

(defun claude-manager-remote-core-test-create-at (path)
  "Create a session in the TRAMP name PATH; await it and return the session.
A pause (the keychain password of a locked host) is answered by pressing R on
the row, so the stubbed `read-passwd' of `claude-manager-remote-core-test-ui'
gives the password.  Fail unless the operation ends `ok'."
  (let ((result (claude-manager-core-test-await-answering
                  (claude-manager-create path))))
    (should (eq 'ok (nth 0 result)))
    (nth 1 result)))

(defun claude-manager-remote-core-test-create (name)
  "Create a session in new remote directory NAME; await it and return it.
Fail unless the operation ends `ok'."
  (claude-manager-remote-core-test-create-at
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
  "Run THUNK, which must signal `user-error' at once and leave nothing behind.
At most MAX-CALLS (default 1: the preflight) stub calls may have been made.
Return the message."
  (let* ((buffers (claude-manager-remote-core-test--visible-buffers))
         (err (should-error (funcall thunk) :type 'user-error)))
    (claude-manager-remote-core-test--left-nothing buffers max-calls)
    (cadr err)))

(defun claude-manager-remote-core-test--left-nothing (buffers max-calls)
  "Check that a refused operation left nothing behind.
BUFFERS are the visible buffers before it; at most MAX-CALLS (default 1) stub
calls were made, none a launch, and no session, file or buffer remains."
  (let ((calls (claude-manager-remote-test-calls)))
    (should (null (claude-manager-remote-test-launch-calls)))
    (should (<= (length calls) (or max-calls 1)))
    (should-not (cl-some (lambda (c) (member "-R" (plist-get c :argv))) calls))
    (should (null (claude-manager-sessions)))
    (should-not (file-exists-p claude-manager-registry-file))
    (should (equal buffers (claude-manager-remote-core-test--visible-buffers)))))

(defmacro claude-manager-remote-core-test--refused-late (form &optional max-calls)
  "Run FORM, a call (FUNCTION ARG...), which must end in an error after it returned.
The error text was shown, and it left nothing behind, as in `--refused'.
Return the text."
  (declare (indent 0))
  `(let* ((buffers (claude-manager-remote-core-test--visible-buffers))
          (err (claude-manager-core-test-late-error ,form)))
     (claude-manager-remote-core-test--left-nothing buffers ,max-calls)
     err))

;;; Fake timers and operations (non-blocking-session-ops, S2)

(defmacro claude-manager-remote-core-test-with-async (&rest body)
  "Like `claude-manager-remote-core-test-with', on fake timers.
The keywords of `claude-manager-remote-test-with' may come first.  Real
processes still run in real time; the expiry of a pause and the timeouts of
the ssh calls move with `claude-manager-test-advance-clock'."
  (declare (indent 0))
  (let (options)
    (while (keywordp (car body))
      (push (pop body) options)
      (push (pop body) options))
    `(claude-manager-remote-core-test-with ,@(nreverse options)
       (claude-manager-test-with-fake-timers ,@body))))

(defmacro claude-manager-remote-core-test-with-async-locked-keychain (extra-env &rest body)
  "Like `claude-manager-remote-core-test-with-locked-keychain', on fake timers."
  (declare (indent 1))
  `(claude-manager-remote-core-test-with-locked-keychain ,extra-env
     (claude-manager-test-with-fake-timers ,@body)))

(defvar claude-manager-remote-core-test--prompted nil
  "Names of the question functions called while prompts were forbidden.")

(defmacro claude-manager-remote-core-test-forbidding-prompts (&rest body)
  "Run BODY with every way of asking the user recording the call and answering nil.
The names of the functions called are in `claude-manager-remote-core-test--prompted'."
  (declare (indent 0))
  `(let ((claude-manager-remote-core-test--prompted nil))
     (cl-letf (((symbol-function 'y-or-n-p)
                (lambda (&rest _) (push 'y-or-n-p claude-manager-remote-core-test--prompted) nil))
               ((symbol-function 'read-passwd)
                (lambda (&rest _) (push 'read-passwd claude-manager-remote-core-test--prompted) nil))
               ((symbol-function 'read-from-minibuffer)
                (lambda (&rest _) (push 'read-from-minibuffer claude-manager-remote-core-test--prompted) nil))
               ((symbol-function 'read-string)
                (lambda (&rest _) (push 'read-string claude-manager-remote-core-test--prompted) nil))
               ((symbol-function 'completing-read)
                (lambda (&rest _) (push 'completing-read claude-manager-remote-core-test--prompted) nil)))
       ,@body)))

(defun claude-manager-remote-core-test-step (id)
  "The visible step of the operation of session ID."
  (claude-manager-operation-step id))

(defun claude-manager-remote-core-test-help (id)
  "Tooltip of the Estado cell of the panel row of ID, redrawn first."
  (claude-manager-remote-core-test-label id)
  (get-text-property 0 'help-echo (nth 0 (claude-manager-core-test-row id))))

(defun claude-manager-remote-core-test-wait-confirm (id &optional timeout)
  "Wait until the operation of ID waits in CONFIRMAR; fail if it ends or does not.
Return when it does."
  (claude-manager-test-wait-until
   (lambda () (or (eq 'confirm (claude-manager-operation-step id))
                  (null (claude-manager-operation-get id))))
   (or timeout 5))
  (should (eq 'confirm (claude-manager-operation-step id))))

(defun claude-manager-remote-core-test-press (key id)
  "Press KEY (R, k, x, r or t) on the panel row of session ID."
  (claude-manager-remote-core-test-command-on-row
   id (lookup-key claude-manager-panel-mode-map (kbd key))))

(defun claude-manager-remote-core-test-preflights ()
  "Stub calls that ran the preflight script (not a stop, not a launch)."
  (cl-remove-if-not
   (lambda (c)
     (and (not (member "-tt" (plist-get c :argv)))
          (string-match-p "sockdir=ok"
                          (claude-manager-remote-core-test--command c))))
   (claude-manager-remote-test-calls)))

(defun claude-manager-remote-core-test-should-one-launch ()
  "Wait for the launch record of the stub, then check that it stays one.
The stub writes its record some tens of ms after it starts."
  (claude-manager-remote-core-test-wait-launches 1 5)
  (claude-manager-test-settle 0.15)
  (should (= 1 (length (claude-manager-remote-test-launch-calls)))))

(defun claude-manager-remote-core-test-last-call-pid ()
  "Pid of the stub of the last ssh call logged."
  (plist-get (car (last (claude-manager-remote-test-calls))) :pid))

(defun claude-manager-remote-core-test-wait-call-count (n &optional timeout)
  "Wait until the stub logged N calls (launches included); non-nil if it did."
  (claude-manager-test-wait-until
   (lambda () (>= (length (claude-manager-remote-test-calls)) n))
   (or timeout 10)))

(defun claude-manager-remote-core-test-wait-gone (pid &optional timeout)
  "Wait until process PID and its group are gone; non-nil if they went."
  (claude-manager-test-wait-until
   (lambda () (and (not (claude-manager-remote-test-process-alive-p pid))
                   (not (claude-manager-remote-test-group-alive-p pid))))
   (or timeout 3)))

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

(provide 'claude-manager-remote-core-test-helper)
;;; claude-manager-remote-core-test-helper.el ends here
