;;; claude-manager-core-test-helper.el --- Harness for the core-level tests  -*- lexical-binding: t; -*-

;; The harness shared by the core, remote-core, commands, pipeline, remote-panel,
;; remote-pipeline and remote-ssh tests (`claude-manager-core-test-with' and its
;; helpers).  It lives here so that no test file has to load another one.
;;
;; Contract the harness relies on:
;;   `claude-manager-backend'       the host backend object, bound by the tests.
;;   `claude-manager-core--started' non-nil once `claude-manager-startup' ran;
;;                                  the tests rebind it to nil per test.


;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'server)
(require 'claude-manager-test-helper)
(require 'claude-manager-host-fake)
(require 'claude-manager-model nil t)
(require 'claude-manager-host nil t)
(require 'claude-manager-state nil t)
(require 'claude-manager-events nil t)
(require 'claude-manager-naming nil t)
(require 'claude-manager-registry nil t)
(require 'claude-manager-hooks nil t)
(require 'claude-manager-panel nil t)
(require 'claude-manager-core nil t)

(defvar claude-manager-backend nil)
(defvar claude-manager-core--started nil)
(defvar claude-manager-registry-file)
(defvar claude-manager-registry--top-extras)
(defvar claude-manager-registry--entry-extras)
(defvar claude-manager-events--redraw-timer)
(defvar claude-manager-panel--tick-timer)
(defvar claude-manager-panel-name-function)
(defvar claude-manager-redraw-functions)
(defvar claude-manager-session-event-functions)
(defvar claude-manager--registry)

;;; Spy backend: the fake backend that remembers what it was asked to start.

(cl-defstruct (claude-manager-core-test-backend
               (:include claude-manager-host-fake)
               (:constructor claude-manager-core-test-backend-create))
  "Fake backend recording its starts; FAIL makes starting signal an error."
  (starts nil) (handles nil) (fail nil))

(cl-defmethod claude-manager-host-start
  ((b claude-manager-core-test-backend) id dir args)
  (when (claude-manager-core-test-backend-fail b)
    (error "The backend refused to start"))
  (push (list :id id :dir dir :args args)
        (claude-manager-core-test-backend-starts b))
  (let ((handle (cl-call-next-method)))
    (push handle (claude-manager-core-test-backend-handles b))
    handle))

(defun claude-manager-core-test--starts ()
  "Return the starts of the current backend, oldest first."
  (reverse (claude-manager-core-test-backend-starts claude-manager-backend)))

(defun claude-manager-core-test--live-count ()
  "Return how many processes started by the current backend are alive."
  (cl-count-if #'claude-manager-host-live-p
               (claude-manager-core-test-backend-handles claude-manager-backend)))

;;; Harness

(defun claude-manager-core-test--cleanup (timers-before)
  "Stop everything a test started; TIMERS-BEFORE are timers to keep."
  (let ((handles (copy-sequence
                  (and (claude-manager-core-test-backend-p claude-manager-backend)
                       (claude-manager-core-test-backend-handles
                        claude-manager-backend)))))
    (dolist (s (claude-manager-sessions))
      (when-let* ((h (claude-manager-session-handle s))) (push h handles)))
    (dolist (h handles)
      (ignore-errors (claude-manager-host-kill h))
      (when (claude-manager-host-fake-handle-p h)
        (ignore-errors
          (delete-directory (claude-manager-host-fake-handle-record-dir h) t)))))
  (dolist (tm (append timer-list timer-idle-list))
    (unless (memq tm timers-before) (cancel-timer tm)))
  (when (processp server-process)
    (ignore-errors (delete-process server-process)))
  (when-let* ((b (get-buffer "*claude-manager*"))) (kill-buffer b)))

(defmacro claude-manager-core-test-with (&rest body)
  "Run BODY in a temp HOME with an empty registry, the spy backend and a clock at 1000.0.
Every global the production code may touch is rebound, so tests do not leak."
  (declare (indent 0))
  `(claude-manager-test-with-env
     (let* ((timers-before (append timer-list timer-idle-list))
            (claude-manager--registry (make-hash-table :test 'equal))
            (claude-manager-registry-file
             (expand-file-name "claude-manager/sessions.eld" user-emacs-directory))
            (claude-manager-registry--top-extras nil)
            (claude-manager-registry--entry-extras (make-hash-table :test 'equal))
            (claude-manager-backend (claude-manager-core-test-backend-create))
            (claude-manager-core--started nil)
            (claude-manager-redraw-functions nil)
            (claude-manager-session-event-functions nil)
            (claude-manager-panel-name-function claude-manager-panel-name-function)
            (window-buffer-change-functions window-buffer-change-functions)
            (window-selection-change-functions window-selection-change-functions)
            (claude-manager-events--redraw-timer nil)
            (claude-manager-panel--tick-timer nil)
            (server-socket-dir (claude-manager-test-make-socket-dir))
            (server-name "cmcore")
            (server-use-tcp nil)
            (server-process nil)
            (kill-buffer-query-functions nil))
       (unwind-protect
           (save-window-excursion
             (claude-manager-test-with-clock 1000.0 ,@body))
         (claude-manager-core-test--cleanup timers-before)))))

(defmacro claude-manager-core-test-capturing-messages (var &rest body)
  "Run BODY collecting every `message' text into VAR (newest first)."
  (declare (indent 1))
  (let ((adv (make-symbol "adv")))
    `(let* ((,var nil)
            (,adv (lambda (fmt &rest args)
                    (when (stringp fmt)
                      (push (apply #'format-message fmt args) ,var)))))
       (advice-add 'message :before ,adv)
       (unwind-protect (progn ,@body)
         (advice-remove 'message ,adv)))))

(defun claude-manager-core-test-flush (&optional rounds)
  "Run due timers (also idle ones) and process output, ROUNDS times (default 3)."
  (dotimes (_ (or rounds 3))
    (claude-manager-test-run-timers)
    (dolist (tm (copy-sequence timer-idle-list))
      (when (memq tm timer-idle-list) (timer-event-handler tm)))
    (accept-process-output nil 0.01)))

(defun claude-manager-core-test-mkdir (name)
  "Create directory NAME inside the temp HOME and return its path."
  (let ((d (expand-file-name name (getenv "HOME"))))
    (make-directory d t)
    d))

(defun claude-manager-core-test-hook (session fixture &optional claude-id)
  "Send hook FIXTURE for SESSION through the receiver, as the script would."
  (claude-manager-hook-receive
   (claude-manager-session-id session)
   (claude-manager-test-fixture-encoded
    fixture (or claude-id (claude-manager-session-id session)))))

(defun claude-manager-core-test-die (session)
  "Kill SESSION's process and wait until the manager sees it dead."
  (claude-manager-host-kill (claude-manager-session-handle session))
  (should (claude-manager-test-wait-until
           (lambda () (eq (claude-manager-session-state session) 'dead)))))

(defun claude-manager-core-test-wait-state (session state &optional timeout)
  "Wait until SESSION is in STATE; non-nil if it got there."
  (claude-manager-test-wait-until
   (lambda () (eq (claude-manager-session-state session) state)) timeout))

(defun claude-manager-core-test-saved ()
  "Return the :sessions entries of the registry file, or nil if there is none."
  (when (file-exists-p claude-manager-registry-file)
    (with-temp-buffer
      (insert-file-contents claude-manager-registry-file)
      (plist-get (read (current-buffer)) :sessions))))

(defun claude-manager-core-test-saved-entry (id)
  "Return the registry file entry of session ID, or nil."
  (cl-find id (claude-manager-core-test-saved)
           :key (lambda (e) (plist-get e :id)) :test #'equal))

(defun claude-manager-core-test-file-signature ()
  "Return (BYTES MTIME) of the registry file, or nil if it does not exist."
  (when (file-exists-p claude-manager-registry-file)
    (list (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally claude-manager-registry-file)
            (buffer-string))
          (file-attribute-modification-time
           (file-attributes claude-manager-registry-file)))))

(defun claude-manager-core-test-rows ()
  "Return the panel rows as a list of (ID . COLUMN-LIST)."
  (with-current-buffer (claude-manager-panel-buffer)
    (save-excursion
      (goto-char (point-min))
      (let (rows)
        (while (not (eobp))
          (when-let* ((id (tabulated-list-get-id)))
            (push (cons id (append (tabulated-list-get-entry) nil)) rows))
          (forward-line 1))
        (nreverse rows)))))

(defun claude-manager-core-test-row (id)
  "Return the column list of the panel row of session ID, or nil."
  (cdr (assoc id (claude-manager-core-test-rows))))

;;; Operations that end in a callback (non-blocking-session-ops)

(defun claude-manager-core-test-create (name)
  "Create a session in a new directory NAME inside the temp HOME; return it.
Await the operation and fail unless it ended `ok'.  While
`claude-manager-create' does not take a CALLBACK yet, it is called as it was."
  (let ((dir (claude-manager-core-test-mkdir name)))
    (if (let ((arity (func-arity 'claude-manager-create)))
          (and (numberp (cdr arity)) (< (cdr arity) 2)))
        (claude-manager-create dir)
      (let ((result (claude-manager-test-await (claude-manager-create dir))))
        (should (eq 'ok (nth 0 result)))
        (nth 1 result)))))

(defun claude-manager-core-test-command-on-row (id command)
  "Call panel COMMAND with point on the row of session ID, in the panel buffer.
The panel is opened if needed and drawn from the registry as it is."
  (unless (claude-manager-panel-buffer) (claude-manager-panel-open))
  (claude-manager-panel-refresh)
  (with-current-buffer (claude-manager-panel-buffer)
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
      (forward-line 1))
    (should (equal id (tabulated-list-get-id)))
    (funcall command)))

(defun claude-manager-core-test--await-answering (handle)
  "Drive HANDLE as `claude-manager-test-await-handle' does, answering the pauses.
Each time the step of the session in `:value' is `confirm', press R on its
row, which asks the question.  Return (STATUS SESSION ERR PAUSES)."
  (require 'claude-manager-commands)
  (let ((pauses 0))
    (append
     (claude-manager-test-await-handle
      handle
      :on-step (lambda (h)
                 (let ((session (plist-get h :value)))
                   (when (and (claude-manager-session-p session)
                              (eq 'confirm (claude-manager-operation-step
                                            (claude-manager-session-id session))))
                     (cl-incf pauses)
                     (claude-manager-core-test-command-on-row
                      (claude-manager-session-id session)
                      #'claude-manager-resume-session)))))
     (list pauses))))

(defmacro claude-manager-core-test-await-answering (form)
  "Run FORM, a call (FUNCTION ARG...) with a callback appended, to its end.
Whenever the operation pauses in CONFIRMAR, answer by pressing R on its row
\(the questions are answered by whatever stubs `y-or-n-p' and the like).
Return (STATUS SESSION ERR PAUSES), PAUSES being how many times it paused."
  (declare (indent 0))
  `(claude-manager-core-test--await-answering (claude-manager-test-start ,form)))

(defun claude-manager-core-test--late-error (starter status)
  "Call STARTER for a handle, answer its pauses and check how it ended.
See `claude-manager-core-test-late-error'."
  (claude-manager-core-test-capturing-messages messages
    (pcase-let ((`(,got ,_session ,err ,_pauses)
                 (claude-manager-core-test--await-answering (funcall starter))))
      (should (eq got (or status 'error)))
      (should (stringp err))
      (should (member err messages))
      err)))

(defmacro claude-manager-core-test-late-error (form &optional status)
  "Run FORM as `claude-manager-core-test-await-answering' does; check its end.
It must end with STATUS (default `error') and its error text must have been
shown with `message', exactly.  Return the text."
  (declare (indent 0))
  `(claude-manager-core-test--late-error
    (lambda () (claude-manager-test-start ,form)) ,status))

(defconst claude-manager-core-test-uuid-regexp
  "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'")

(defconst claude-manager-core-test-transcript
  (expand-file-name "fixtures/transcripts/single-title.jsonl"
                    claude-manager-test-dir)
  "A transcript whose title is \"Unico titulo\".")

;; The commands and pipeline tests `require' this file for the harness above
;; while the Makefile also `-l'-loads it.  The harness may be evaluated twice;

(defconst claude-manager-core-test-usage-transcript
  (expand-file-name "fixtures/transcripts/usage-main.jsonl" claude-manager-test-dir)
  "A transcript whose last main usage is 50000 tokens (25% of 200k), title \"Titulo con uso\".")

(provide 'claude-manager-core-test-helper)
;;; claude-manager-core-test-helper.el ends here
