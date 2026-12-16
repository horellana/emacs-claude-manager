;;; claude-manager-core-test.el --- Tests for the session lifecycle  -*- lexical-binding: t; -*-

;; T86-T92 and T100-T106 at the level of `claude-manager-core': create, kill,
;; forget, resume, rename, tags, startup, the title updater and the server.
;; They run against the fake host backend (a real subprocess, never `claude').
;;
;; This file also holds the harness shared with the commands and pipeline
;; tests (`claude-manager-core-test-with' and its helpers).
;;
;; Contract the harness relies on (see the report of the red phase):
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

(defun claude-manager-core-test-create (name)
  "Create a session in a new directory NAME inside the temp HOME."
  (claude-manager-create (claude-manager-core-test-mkdir name)))

(defconst claude-manager-core-test-uuid-regexp
  "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'")

(defconst claude-manager-core-test-transcript
  (expand-file-name "fixtures/transcripts/single-title.jsonl"
                    claude-manager-test-dir)
  "A transcript whose title is \"Unico titulo\".")

;; The commands and pipeline tests `require' this file for the harness above
;; while the Makefile also `-l'-loads it.  The harness may be evaluated twice;
;; the tests below must not be (ERT refuses to define a test twice).
(defvar claude-manager-core-test--tests-defined nil)

(unless claude-manager-core-test--tests-defined
(setq claude-manager-core-test--tests-defined t)

;;; T86 create

(ert-deftest claude-manager-create-registers-an-idle-session-with-computed-fields ()
  "T86: a created session has a fresh id, expanded dir, computed tags and no name."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-core-test-mkdir "proj")
    (let ((s (claude-manager-create "~/proj")))
      (should (string-match-p claude-manager-core-test-uuid-regexp
                              (claude-manager-session-id s)))
      (should (equal (expand-file-name "~/proj") (claude-manager-session-dir s)))
      (should (equal (claude-manager-naming-tags "~/proj")
                     (claude-manager-session-tags s)))
      (should-not (claude-manager-session-name s))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (equal 1000.0 (claude-manager-session-changed-at s)))
      (should (equal 1000.0 (claude-manager-session-created s)))
      (should (equal (claude-manager-session-id s)
                     (claude-manager-session-claude-session-id s)))
      (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
      (should (claude-manager-host-live-p (claude-manager-session-handle s))))))

(ert-deftest claude-manager-create-launches-claude-with-its-id-and-per-session-hooks ()
  "T86: the backend gets the session id, the directory and --session-id/--settings."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "work dir"))
           (s (claude-manager-create dir))
           (id (claude-manager-session-id s))
           (start (car (claude-manager-core-test--starts)))
           (rec (claude-manager-host-contract-recorded
                 claude-manager-backend (claude-manager-session-handle s))))
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (equal id (plist-get start :id)))
      (should (equal (expand-file-name dir) (expand-file-name (plist-get start :dir))))
      (should (equal (list "--session-id" id
                           "--settings"
                           (claude-manager-hooks-settings-json
                            id (claude-manager-hooks-socket)
                            (claude-manager-hooks-programs)))
                     (plist-get rec :args)))
      (should (equal (file-truename dir) (file-truename (plist-get rec :cwd)))))))

(ert-deftest claude-manager-create-gives-distinct-lowercase-v4-ids ()
  "T86: ids from successive creates are valid, lowercase v4 UUIDs and differ."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((ids (cl-loop for i below 5
                        collect (claude-manager-session-id
                                 (claude-manager-core-test-create
                                  (format "p%d" i))))))
      (dolist (id ids)
        (should (string-match-p claude-manager-core-test-uuid-regexp id)))
      (should (= 5 (length (delete-dups (copy-sequence ids))))))))

(ert-deftest claude-manager-create-persists-the-session-and-shows-its-row ()
  "T86: the new session is in the registry file and its row is named after the directory."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "cv-maker"))
           (id (claude-manager-session-id s)))
      (let ((entry (claude-manager-core-test-saved-entry id)))
        (should entry)
        (should (equal (claude-manager-session-dir s) (plist-get entry :dir)))
        (should (equal (claude-manager-session-tags s) (plist-get entry :tags))))
      (should (equal "cv-maker" (claude-manager-naming-effective-name s)))
      (claude-manager-core-test-flush)
      (let ((row (claude-manager-core-test-row id)))
        (should row)
        (should (equal "ESPERA" (nth 0 row)))
        (should (equal "cv-maker" (nth 1 row)))))))

;;; T87 create failures

(ert-deftest claude-manager-create-with-a-missing-directory-fails-and-leaves-nothing ()
  "T87: a directory that does not exist is a user-error; nothing is started or saved."
  :tags '(:integration)
  (claude-manager-core-test-with
    (should-error (claude-manager-create
                   (expand-file-name "no-such-dir" (getenv "HOME")))
                  :type 'user-error)
    (should-not (claude-manager-sessions))
    (should-not (file-exists-p claude-manager-registry-file))
    (should-not (claude-manager-core-test--starts))))

(ert-deftest claude-manager-create-when-the-backend-cannot-start-fails-and-leaves-nothing ()
  "T87: a backend start error becomes a user-error; nothing is registered or saved."
  :tags '(:integration)
  (claude-manager-core-test-with
    (setf (claude-manager-core-test-backend-fail claude-manager-backend) t)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (should-error (claude-manager-create dir) :type 'user-error)
      (should-not (claude-manager-sessions))
      (should-not (file-exists-p claude-manager-registry-file))
      (should-not (claude-manager-core-test--starts)))))

;;; T88 server

(ert-deftest claude-manager-create-starts-this-emacs-server-even-if-another-emacs-serves-the-socket ()
  "T88: only this Emacs's own server process counts, not a decoy on the same socket."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((started 0))
      (cl-letf (((symbol-function 'server-running-p) (lambda (&rest _) t))
                ((symbol-function 'server-start)
                 (lambda (&rest _) (cl-incf started) nil)))
        (should-not (and (processp server-process) (process-live-p server-process)))
        (claude-manager-core-test-capturing-messages msgs
          (claude-manager-core-test-create "proj")
          (should (= 1 started))
          (should (cl-some (lambda (m) (string-match-p "server\\|servidor" m))
                           msgs)))))))

(ert-deftest claude-manager-ensure-server-starts-a-server-once-and-says-so ()
  "T88: with no server in this Emacs it starts one and messages; a second call does nothing."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((calls 0))
      (advice-add 'server-start :before (lambda (&rest _) (cl-incf calls))
                  '((name . cm-count-server-start)))
      (unwind-protect
          (progn
            (claude-manager-core-test-capturing-messages first
              (claude-manager-ensure-server)
              (should (cl-some (lambda (m) (string-match-p "server\\|servidor" m))
                               first)))
            (should (process-live-p server-process))
            (should (= 1 calls))
            (claude-manager-core-test-capturing-messages second
              (claude-manager-ensure-server)
              (should-not second))
            (should (= 1 calls)))
        (advice-remove 'server-start 'cm-count-server-start)))))

;;; T89, T90 process end

(ert-deftest claude-manager-process-death-marks-dead-redraws-and-does-not-rewrite-the-registry ()
  "T89: a process that dies makes the session dead, redraws, and leaves the file as is."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-flush)
      (set-file-times claude-manager-registry-file
                      (time-subtract (current-time) 3600))
      (let ((before (claude-manager-core-test-file-signature)))
        (claude-manager-test-set-clock 2000.0)
        (claude-manager-core-test-die s)
        (claude-manager-core-test-flush)
        (should (eq 'dead (claude-manager-session-state s)))
        (should (equal 2000.0 (claude-manager-session-changed-at s)))
        (should (equal "MUERTA" (nth 0 (claude-manager-core-test-row id))))
        (should (equal before (claude-manager-core-test-file-signature)))))))

(ert-deftest claude-manager-session-end-keeps-the-session-alive-until-the-process-exits ()
  "T121: SessionEnd changes nothing; only the process exit marks dead, once, with its own time."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (dead-events 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (sess _event)
                  (when (eq 'dead (claude-manager-session-state sess))
                    (cl-incf dead-events))))
      (claude-manager-test-set-clock 2000.0)
      (claude-manager-core-test-hook s "session-end")
      (claude-manager-core-test-flush)
      (should (eq 'idle (claude-manager-session-state s)))
      (should (equal 1000.0 (claude-manager-session-changed-at s)))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should-not (equal "MUERTA" (nth 0 (claude-manager-core-test-row id))))
      (claude-manager-test-set-clock 3000.0)
      (claude-manager-host-contract-finish
       claude-manager-backend (claude-manager-session-handle s) 0)
      (should (claude-manager-test-wait-for-process
               (claude-manager-host-fake-handle-process
                (claude-manager-session-handle s))))
      (claude-manager-test-settle 0.3)
      (claude-manager-core-test-flush)
      (should (eq 'dead (claude-manager-session-state s)))
      (should (equal 3000.0 (claude-manager-session-changed-at s)))
      (should (= 1 dead-events))
      (should (equal "MUERTA" (nth 0 (claude-manager-core-test-row id)))))))

;;; T91 automatic title

(ert-deftest claude-manager-stop-reads-the-title-later-from-a-timer ()
  "T91: Stop without a manual name leaves the name alone at first; the title arrives from a timer."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-events-apply
       s (list :name "Stop" :session-id id
               :transcript-path claude-manager-core-test-transcript))
      (should (equal "proj" (claude-manager-naming-effective-name s)))
      (should-not (claude-manager-session-title s))
      (claude-manager-core-test-flush 4)
      (should (equal "Unico titulo" (claude-manager-session-title s)))
      (should (equal "Unico titulo" (claude-manager-naming-effective-name s)))
      (should (equal "Unico titulo"
                     (plist-get (claude-manager-core-test-saved-entry id) :title)))
      (should (equal "Unico titulo"
                     (nth 1 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-stop-payload-from-the-hook-channel-yields-the-title ()
  "T91: the transcript path travels from the hook payload to the title reader."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-hook-receive
       id (claude-manager-test-encode-payload
           `((hook_event_name . "Stop") (session_id . ,id)
             (transcript_path . ,claude-manager-core-test-transcript))))
      (should-not (claude-manager-session-title s))
      (claude-manager-core-test-flush 4)
      (should (equal "Unico titulo" (claude-manager-session-title s))))))

(ert-deftest claude-manager-unreadable-transcript-keeps-the-directory-name ()
  "T91: a missing transcript or a reader error leaves the name, without errors."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-events-apply
       s (list :name "Stop" :session-id id
               :transcript-path (expand-file-name "missing.jsonl" (getenv "HOME"))))
      (claude-manager-core-test-flush 4)
      (should (equal "proj" (claude-manager-naming-effective-name s)))
      (claude-manager-events-apply s (list :name "UserPromptSubmit"))
      (cl-letf (((symbol-function 'claude-manager-naming-read-transcript)
                 (lambda (&rest _) (error "Transcript exploded"))))
        (claude-manager-events-apply
         s (list :name "Stop" :session-id id
                 :transcript-path claude-manager-core-test-transcript))
        (claude-manager-core-test-flush 4))
      (should (equal "proj" (claude-manager-naming-effective-name s)))
      (should-not (claude-manager-session-title s)))))

;; Context usage

(defconst claude-manager-core-test-usage-transcript
  (expand-file-name "fixtures/transcripts/usage-main.jsonl" claude-manager-test-dir)
  "A transcript whose last main usage is 50000 tokens (25% of 200k), title \"Titulo con uso\".")

(defconst claude-manager-core-test-synthetic-transcript
  (expand-file-name "fixtures/transcripts/usage-synthetic-last.jsonl"
                    claude-manager-test-dir))

(defun claude-manager-core-test--stop (session path &optional name)
  "Apply a Stop (or NAME) event for SESSION with transcript PATH, then flush."
  (claude-manager-events-apply
   session (list :name (or name "Stop")
                 :session-id (claude-manager-session-id session)
                 :transcript-path path))
  (claude-manager-core-test-flush 4))

(ert-deftest claude-manager-core-stop-updates-context-and-the-row ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should-not (claude-manager-session-context s))
      (claude-manager-core-test--stop s claude-manager-core-test-usage-transcript)
      (should (= 25 (claude-manager-session-context s)))
      (should (equal "25%" (nth 6 (claude-manager-core-test-row id))))
      (should (equal "Titulo con uso" (claude-manager-session-title s))))))

(ert-deftest claude-manager-core-stop-finds-the-context-behind-a-large-attachment-after-the-reply ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-test-write-transcript
                  (expand-file-name "att.jsonl" claude-manager-test-root)
                  (concat (claude-manager-test-main-line 50000)
                          (claude-manager-test-attachments 100000)))))
      (claude-manager-core-test--stop s path)
      (should (equal 25 (claude-manager-session-context s)))
      (should (equal "25%" (nth 6 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-core-tool-from-the-hook-shows-in-the-row-after-one-flush ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-hook s "pre-tool-use")
      (claude-manager-core-test-flush 1)
      (should (equal "TRABAJANDO" (nth 0 (claude-manager-core-test-row id))))
      (should (equal "Bash" (nth 4 (claude-manager-core-test-row id))))
      (claude-manager-core-test-hook s "stop")
      (claude-manager-core-test-flush 1)
      (should (equal "" (nth 4 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-core-stop-of-a-manually-named-session-updates-context-but-not-title ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "mio")
      (claude-manager-core-test--stop s claude-manager-core-test-usage-transcript)
      (should (= 25 (claude-manager-session-context s)))
      (should-not (claude-manager-session-title s))
      (should (equal "mio" (claude-manager-naming-effective-name s))))))

(ert-deftest claude-manager-core-unreadable-usage-keeps-the-last-context ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((s (claude-manager-core-test-create "proj")))
      (setf (claude-manager-session-context s) 40)
      ;; A transcript with no usage entries.
      (claude-manager-core-test--stop s claude-manager-core-test-transcript)
      (should (= 40 (claude-manager-session-context s)))
      ;; A missing transcript.
      (claude-manager-core-test--stop
       s (expand-file-name "missing.jsonl" (getenv "HOME")) "StopFailure")
      (should (= 40 (claude-manager-session-context s)))
      ;; A reader that blows up.
      (cl-letf (((symbol-function 'claude-manager-naming-read-transcript)
                 (lambda (&rest _) (error "Transcript exploded"))))
        (claude-manager-core-test--stop s claude-manager-core-test-usage-transcript))
      (should (= 40 (claude-manager-session-context s))))))

(ert-deftest claude-manager-core-new-session-has-no-context-and-shows-a-dash ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should-not (claude-manager-session-context s))
      (claude-manager-core-test-flush)
      (should (equal "—" (nth 6 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-core-context-is-not-restored-from-the-registry ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id id :claude-session-id id :dir dir :tags '("proj")
              :created 5.0 :state 'idle :context 40)))
      (claude-manager-startup)
      (claude-manager-panel-open)
      (should-not (claude-manager-session-context (claude-manager-session-get id)))
      (should (equal "—" (nth 6 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-core-stop-failure-skips-synthetic-usage-entries ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test--stop
       s claude-manager-core-test-synthetic-transcript "StopFailure")
      (should (= 25 (claude-manager-session-context s))))))

(ert-deftest claude-manager-core-stop-reads-the-transcript-once-for-title-and-context ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((s (claude-manager-core-test-create "proj"))
          (calls 0)
          (orig (symbol-function 'claude-manager-naming-read-transcript)))
      (cl-letf (((symbol-function 'claude-manager-naming-read-transcript)
                 (lambda (&rest args) (cl-incf calls) (apply orig args))))
        (claude-manager-core-test--stop s claude-manager-core-test-usage-transcript))
      (should (= 1 calls))
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (= 25 (claude-manager-session-context s))))))

;;; T92 rename

(ert-deftest claude-manager-rename-persists-and-survives-a-later-title ()
  "T92: a manual name is saved and a later Stop with a title does not replace it."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "diseño-estados")
      (should (equal "diseño-estados" (claude-manager-session-name s)))
      (should (equal "diseño-estados"
                     (plist-get (claude-manager-core-test-saved-entry id) :name)))
      (claude-manager-events-apply
       s (list :name "Stop" :session-id id
               :transcript-path claude-manager-core-test-transcript))
      (claude-manager-core-test-flush 4)
      (should (equal "diseño-estados" (claude-manager-naming-effective-name s)))
      (should (equal "diseño-estados" (nth 1 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-rename-to-the-empty-string-returns-to-the-automatic-name ()
  "T92: renaming with an empty string clears the manual name, in memory and on disk."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (setf (claude-manager-session-title s) "Fix parser")
      (claude-manager-rename id "diseño-estados")
      (should (equal "diseño-estados" (claude-manager-naming-effective-name s)))
      (claude-manager-rename id "")
      (should (equal "Fix parser" (claude-manager-naming-effective-name s)))
      (should (string-empty-p
               (or (plist-get (claude-manager-core-test-saved-entry id) :name) ""))))))

;;; Tags (T94 at API level)

(ert-deftest claude-manager-set-tags-replaces-them-and-persists ()
  "T94: the tags become exactly the given list, saved and shown in the row."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-set-tags id '("guix" "urgente"))
      (should (equal '("guix" "urgente") (claude-manager-session-tags s)))
      (should (equal '("guix" "urgente")
                     (plist-get (claude-manager-core-test-saved-entry id) :tags)))
      (claude-manager-core-test-flush)
      (should (equal "guix urgente" (nth 2 (claude-manager-core-test-row id)))))))

;;; T95-T98 kill and forget at API level

(ert-deftest claude-manager-kill-terminates-the-process-and-the-session-becomes-dead ()
  "T95: kill ends the process; the state goes dead through the on-exit."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (h (claude-manager-session-handle s)))
      (claude-manager-kill (claude-manager-session-id s))
      (should (claude-manager-core-test-wait-state s 'dead))
      (should-not (claude-manager-host-live-p h)))))

(ert-deftest claude-manager-kill-of-a-dead-session-is-a-user-error ()
  "T96: there is nothing to kill in a dead session."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-die s)
      (should-error (claude-manager-kill (claude-manager-session-id s))
                    :type 'user-error)
      (should (eq 'dead (claude-manager-session-state s))))))

(ert-deftest claude-manager-forget-removes-a-dead-session-from-the-table-and-the-file ()
  "T97: forgetting a dead session drops it from memory and from disk."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((keep (claude-manager-core-test-create "keep"))
           (s (claude-manager-core-test-create "gone"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-forget id)
      (should-not (claude-manager-session-get id))
      (should-not (claude-manager-core-test-saved-entry id))
      (should (claude-manager-core-test-saved-entry
               (claude-manager-session-id keep))))))

(ert-deftest claude-manager-forget-refuses-a-live-session-and-leaves-its-process ()
  "T98: a live session cannot be forgotten; its process keeps running."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should-error (claude-manager-forget id) :type 'user-error)
      (should (claude-manager-session-get id))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (claude-manager-core-test-saved-entry id)))))

(ert-deftest claude-manager-late-event-for-a-forgotten-session-is-dropped ()
  "T99: an event that arrives after the session was forgotten changes nothing."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (calls 0))
      (claude-manager-core-test-die s)
      (claude-manager-forget id)
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf calls)))
      (should-not (claude-manager-core-test-hook s "user-prompt-submit"))
      (claude-manager-core-test-flush)
      (should-not (claude-manager-session-get id))
      (should-not (claude-manager-sessions))
      (should-not (claude-manager-core-test-saved-entry id))
      (should (= 0 calls)))))

;;; T100-T104 resume

(ert-deftest claude-manager-resume-relaunches-the-conversation-keeping-name-and-tags ()
  "T100: resume starts --resume CLAUDE-ID --settings JSON --name NAME in the same dir."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (s (claude-manager-create dir))
           (id (claude-manager-session-id s))
           (claude-id "c1aude00-0000-4000-8000-000000000002")
           (old (claude-manager-session-handle s)))
      (claude-manager-rename id "diseño-estados")
      (claude-manager-set-tags id '("guix" "urgente"))
      (claude-manager-core-test-hook s "user-prompt-submit" claude-id)
      (should (equal claude-id (claude-manager-session-claude-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-test-set-clock 2000.0)
      (claude-manager-resume id)
      (let ((start (cadr (claude-manager-core-test--starts))))
        (should (= 2 (length (claude-manager-core-test--starts))))
        (should (equal id (plist-get start :id)))
        (should (equal (expand-file-name dir)
                       (expand-file-name (plist-get start :dir))))
        (should (equal (list "--resume" claude-id
                             "--settings" (claude-manager-hooks-settings-json
                                           id (claude-manager-hooks-socket)
                                           (claude-manager-hooks-programs))
                             "--name" "diseño-estados")
                       (plist-get start :args))))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (equal 2000.0 (claude-manager-session-changed-at s)))
      (should (equal "diseño-estados" (claude-manager-naming-effective-name s)))
      (should (equal '("guix" "urgente") (claude-manager-session-tags s)))
      (should-not (eq old (claude-manager-session-handle s)))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      ;; The new run has its own on-exit wiring.
      (claude-manager-core-test-die s)
      (should (eq 'dead (claude-manager-session-state s))))))

(ert-deftest claude-manager-resume-without-a-manual-name-passes-no-name ()
  "T100: --name is only passed when the user gave a manual name."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-resume id)
      (let ((args (plist-get (cadr (claude-manager-core-test--starts)) :args)))
        (should (equal (list "--resume" (claude-manager-session-claude-session-id s)
                             "--settings" (claude-manager-hooks-settings-json
                                           id (claude-manager-hooks-socket)
                                           (claude-manager-hooks-programs)))
                       args))
        (should-not (member "--name" args))))))

(ert-deftest claude-manager-resume-works-on-a-session-loaded-from-disk ()
  "T101: after a restart (registry loaded by startup) a dead session can be resumed."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab")
           (claude-id "c1aude00-0000-4000-8000-000000000002"))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id id :claude-session-id claude-id :dir dir :name "diseño-estados"
              :title nil :tags '("urgente") :created 5.0 :state 'idle)))
      (claude-manager-startup)
      (let ((s (claude-manager-session-get id)))
        (should s)
        (should (eq 'dead (claude-manager-session-state s)))
        (claude-manager-resume id)
        (should (equal (list "--resume" claude-id
                             "--settings" (claude-manager-hooks-settings-json
                                           id (claude-manager-hooks-socket)
                                           (claude-manager-hooks-programs))
                             "--name" "diseño-estados")
                       (plist-get (car (claude-manager-core-test--starts)) :args)))
        (should (equal (expand-file-name dir)
                       (expand-file-name
                        (plist-get (car (claude-manager-core-test--starts)) :dir))))
        (should (eq 'idle (claude-manager-session-state s)))
        (should (equal '("urgente") (claude-manager-session-tags s)))
        (should (claude-manager-host-live-p (claude-manager-session-handle s)))))))

(ert-deftest claude-manager-resume-refuses-a-live-session-and-starts-no-second-process ()
  "T102: resuming a live session is a user-error and launches nothing."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((s (claude-manager-core-test-create "proj")))
      (should-error (claude-manager-resume (claude-manager-session-id s))
                    :type 'user-error)
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 1 (claude-manager-core-test--live-count))))))

(ert-deftest claude-manager-resume-after-session-end-never-leaves-two-live-processes ()
  "T122: SessionEnd leaves the session live, so resume refuses; after the process ends resume works."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (old (claude-manager-session-handle s)))
      (claude-manager-core-test-hook s "session-end")
      (should-error (claude-manager-resume id) :type 'user-error)
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 1 (claude-manager-core-test--live-count)))
      (should (claude-manager-host-live-p old))
      (claude-manager-core-test-die s)
      (claude-manager-resume id)
      (should (= 2 (length (claude-manager-core-test--starts))))
      (should (= 1 (claude-manager-core-test--live-count)))
      (should (eq 'idle (claude-manager-session-state s)))
      (let ((new (claude-manager-session-handle s)))
        (should-not (eq old new))
        (should (claude-manager-host-live-p new))
        (claude-manager-test-settle 0.5)
        ;; The old handle's late on-exit must not mark the new run dead.
        (should (eq 'idle (claude-manager-session-state s)))
        (should (claude-manager-host-live-p new))
        (should (= 1 (claude-manager-core-test--live-count)))))))

(ert-deftest claude-manager-resume-with-the-directory-removed-fails-and-stays-dead ()
  "T104: a launch directory that no longer exists is an error and the session stays dead."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (s (claude-manager-create dir))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (delete-directory dir t)
      (should-error (claude-manager-resume id))
      (should (eq 'dead (claude-manager-session-state s)))
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 0 (claude-manager-core-test--live-count))))))

;;; T105 startup and registry loading

(ert-deftest claude-manager-startup-loads-the-registry-with-every-session-dead ()
  "T105: startup reads the file once; sessions come back dead."
  (claude-manager-core-test-with
    (claude-manager-registry-save
     (list (make-claude-manager-session :id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
                                        :claude-session-id "c1aude00-0000-4000-8000-00000000000a"
                                        :dir "/tmp/a" :tags '("a") :created 1.0
                                        :state 'working)
           (make-claude-manager-session :id "1a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
                                        :claude-session-id "c1aude00-0000-4000-8000-00000000000b"
                                        :dir "/tmp/b" :tags '("b") :created 2.0
                                        :state 'idle)))
    (claude-manager-startup)
    (should (= 2 (length (claude-manager-sessions))))
    (should (cl-every (lambda (s) (eq 'dead (claude-manager-session-state s)))
                      (claude-manager-sessions)))))

(ert-deftest claude-manager-startup-twice-loads-once-and-installs-things-once ()
  "T105: startup is idempotent."
  (claude-manager-core-test-with
    (claude-manager-registry-save
     (list (make-claude-manager-session :id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
                                        :claude-session-id "c1aude00-0000-4000-8000-00000000000a"
                                        :dir "/tmp/a" :tags '("a") :created 1.0
                                        :state 'idle)))
    (claude-manager-startup)
    (let ((subscribers (length claude-manager-session-event-functions)))
      (should (>= subscribers 1))
      (claude-manager-session-remove "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab")
      (claude-manager-startup)
      (should-not (claude-manager-sessions))
      (should (= subscribers (length claude-manager-session-event-functions)))
      (should (= 1 (cl-count #'claude-manager-events-window-change
                             window-buffer-change-functions)))
      (should (= 1 (cl-count #'claude-manager-events-window-change
                             window-selection-change-functions))))))

(ert-deftest claude-manager-startup-wires-the-name-function-and-the-window-handlers ()
  "T105: after startup the panel shows effective names and visits are detected."
  (claude-manager-core-test-with
    (setq claude-manager-panel-name-function #'claude-manager-panel-default-name)
    (claude-manager-startup)
    (should (eq #'claude-manager-naming-effective-name
                claude-manager-panel-name-function))
    (should (memq #'claude-manager-events-window-change
                  window-buffer-change-functions))
    (should (memq #'claude-manager-events-window-change
                  window-selection-change-functions))))

(ert-deftest claude-manager-startup-with-a-corrupt-registry-gives-no-sessions-and-moves-the-file ()
  "T105: a corrupt registry yields an empty set, a message and a quarantined copy."
  (claude-manager-core-test-with
    (make-directory (file-name-directory claude-manager-registry-file) t)
    (with-temp-file claude-manager-registry-file (insert "((( not a registry"))
    (let ((warnings nil))
      (cl-letf (((symbol-function 'display-warning)
                 (lambda (_type msg &rest _) (push msg warnings))))
        (claude-manager-core-test-capturing-messages msgs
          (claude-manager-startup)
          (setq warnings (append warnings msgs))))
      (should-not (claude-manager-sessions))
      (should-not (file-exists-p claude-manager-registry-file))
      (let ((bad (file-expand-wildcards (concat claude-manager-registry-file ".bad-*"))))
        (should (= 1 (length bad)))
        (should (equal "((( not a registry"
                       (with-temp-buffer (insert-file-contents (car bad))
                                         (buffer-string)))))
      (should (cl-some (lambda (m) (string-match-p "sessions\\.eld\\.bad-" m))
                       warnings)))))

;;; T106 persistence discipline

(ert-deftest claude-manager-create-rename-tags-and-forget-each-write-the-registry ()
  "T106: every persistent change reaches the file."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (sig (claude-manager-core-test-file-signature)))
      (should sig)
      (claude-manager-rename id "uno")
      (should (equal "uno" (plist-get (claude-manager-core-test-saved-entry id) :name)))
      (should-not (equal sig (claude-manager-core-test-file-signature)))
      (setq sig (claude-manager-core-test-file-signature))
      (claude-manager-set-tags id '("t1"))
      (should (equal '("t1") (plist-get (claude-manager-core-test-saved-entry id) :tags)))
      (should-not (equal sig (claude-manager-core-test-file-signature)))
      (claude-manager-core-test-die s)
      (claude-manager-forget id)
      (should-not (claude-manager-core-test-saved-entry id)))))

(ert-deftest claude-manager-state-events-do-not-touch-the-registry-file ()
  "T106: 100 state events leave the file byte- and mtime-identical."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((s (claude-manager-core-test-create "proj")))
      (set-file-times claude-manager-registry-file
                      (time-subtract (current-time) 3600))
      (let ((before (claude-manager-core-test-file-signature)))
        (dotimes (i 100)
          (claude-manager-core-test-hook
           s (nth (mod i 4) '("user-prompt-submit" "permission-request"
                              "post-tool-use" "interrupt-stop"))))
        (claude-manager-core-test-flush)
        (should (equal before (claude-manager-core-test-file-signature)))))))

(ert-deftest claude-manager-a-new-claude-session-id-is-persisted ()
  "T106: when the conversation id changes (for example after /clear) the file follows."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (claude-id "c1aude00-0000-4000-8000-000000000002"))
      (claude-manager-core-test-hook s "user-prompt-submit" claude-id)
      (claude-manager-core-test-flush)
      (should (equal claude-id (claude-manager-session-claude-session-id s)))
      (should (equal claude-id
                     (plist-get (claude-manager-core-test-saved-entry id)
                                :claude-session-id))))))

;;; Fix 2: event-triggered saves are deferred (T123-T126)

(defun claude-manager-core-test--claude-id (n)
  (format "c1aude00-0000-4000-8000-%012d" n))

(ert-deftest claude-manager-a-new-claude-id-is-saved-from-a-timer-not-inside-the-hook ()
  "T123: hook-receive neither writes the file nor calls registry-save; a timer does."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (new-id (claude-manager-core-test--claude-id 7))
           (saves 0)
           (before (claude-manager-core-test-file-signature)))
      (should before)
      (advice-add 'claude-manager-registry-save :before
                  (lambda (&rest _) (cl-incf saves))
                  '((name . cm-test-save-spy)))
      (unwind-protect
          (progn
            (claude-manager-core-test-hook s "user-prompt-submit" new-id)
            (should (= 0 saves))
            (should (equal before (claude-manager-core-test-file-signature)))
            (should (equal new-id (claude-manager-session-claude-session-id s)))
            (claude-manager-core-test-flush)
            (should (>= saves 1)))
        (advice-remove 'claude-manager-registry-save 'cm-test-save-spy))
      (should (equal new-id
                     (plist-get (claude-manager-core-test-saved-entry id)
                                :claude-session-id))))))

(ert-deftest claude-manager-a-pending-id-save-does-not-resurrect-a-forgotten-session ()
  "T124: the deferred save writes the sessions as they are then, not as they were."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((a (claude-manager-core-test-create "a"))
           (b (claude-manager-core-test-create "b"))
           (new-id (claude-manager-core-test--claude-id 8)))
      (claude-manager-core-test-die b)
      (claude-manager-core-test-hook a "user-prompt-submit" new-id)
      (claude-manager-forget (claude-manager-session-id b))
      (claude-manager-core-test-flush)
      (let ((entries (claude-manager-core-test-saved)))
        (should (= 1 (length entries)))
        (should (equal (claude-manager-session-id a)
                       (plist-get (car entries) :id)))
        (should (equal new-id (plist-get (car entries) :claude-session-id)))
        (should-not (claude-manager-core-test-saved-entry
                     (claude-manager-session-id b)))))))

(ert-deftest claude-manager-a-new-claude-id-is-saved-even-when-the-state-does-not-change ()
  "T125: a PreToolUse on a working session with a new id still reaches the file."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (new-id (claude-manager-core-test--claude-id 9)))
      (claude-manager-core-test-hook s "user-prompt-submit")
      (claude-manager-core-test-flush)
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal id (plist-get (claude-manager-core-test-saved-entry id)
                                   :claude-session-id)))
      (claude-manager-core-test-hook s "pre-tool-use" new-id)
      (should (eq 'working (claude-manager-session-state s)))
      (claude-manager-core-test-flush)
      (should (equal new-id
                     (plist-get (claude-manager-core-test-saved-entry id)
                                :claude-session-id))))))

(ert-deftest claude-manager-twenty-events-with-new-ids-leave-the-last-id-on-disk ()
  "T126: a burst of different ids ends with the newest one in the file."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (dotimes (i 20)
        (claude-manager-core-test-hook
         s (nth (mod i 3) '("user-prompt-submit" "pre-tool-use" "post-tool-use"))
         (claude-manager-core-test--claude-id (+ 100 i))))
      (claude-manager-core-test-flush)
      (should (equal (claude-manager-core-test--claude-id 119)
                     (claude-manager-session-claude-session-id s)))
      (should (equal (claude-manager-core-test--claude-id 119)
                     (plist-get (claude-manager-core-test-saved-entry id)
                                :claude-session-id))))))

;;; Fix 3: dependencies checked before launching (T135-T139)

(ert-deftest claude-manager-create-without-jq-refuses-and-leaves-nothing ()
  "T135: a missing jq is a user-error naming it; no process, session, file or row."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((dir (claude-manager-core-test-mkdir "proj")))
      (claude-manager-test-with-hidden-programs '("jq")
        (let ((err (should-error (claude-manager-create dir) :type 'user-error)))
          (should (string-match-p "jq" (error-message-string err)))))
      (claude-manager-core-test-flush)
      (should-not (claude-manager-core-test--starts))
      (should (= 0 (claude-manager-core-test--live-count)))
      (should-not (claude-manager-sessions))
      (should-not (file-exists-p claude-manager-registry-file))
      (should-not (claude-manager-core-test-rows)))))

(ert-deftest claude-manager-resume-without-emacsclient-refuses-and-the-session-stays-dead ()
  "T136: a missing emacsclient is a user-error naming it; nothing is launched or rewritten."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (set-file-times claude-manager-registry-file
                      (time-subtract (current-time) 3600))
      (let ((changed-at (claude-manager-session-changed-at s))
            (signature (claude-manager-core-test-file-signature)))
        (claude-manager-test-set-clock 5000.0)
        (claude-manager-test-with-hidden-programs '("emacsclient")
          (let ((err (should-error (claude-manager-resume id) :type 'user-error)))
            (should (string-match-p "emacsclient" (error-message-string err)))))
        (claude-manager-core-test-flush)
        (should (eq 'dead (claude-manager-session-state s)))
        (should (equal changed-at (claude-manager-session-changed-at s)))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (= 0 (claude-manager-core-test--live-count)))
        (should (equal signature (claude-manager-core-test-file-signature)))))))

(ert-deftest claude-manager-resume-works-once-the-missing-program-is-back ()
  "T137: after the refusal, with emacsclient visible again, resume launches the session."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (visible exec-path))
      (claude-manager-core-test-die s)
      (setq exec-path (claude-manager-test-exec-path-without '("emacsclient")))
      (should-error (claude-manager-resume id) :type 'user-error)
      (should (eq 'dead (claude-manager-session-state s)))
      (setq exec-path visible)
      (claude-manager-resume id)
      (should (eq 'idle (claude-manager-session-state s)))
      (should (= 2 (length (claude-manager-core-test--starts))))
      (should (= 1 (claude-manager-core-test--live-count))))))

(ert-deftest claude-manager-hook-command-uses-the-programs-found-first-on-exec-path ()
  "T138: the launched --settings command is script, id, socket, then those four exact paths."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((front (claude-manager-test-link-programs
                   (expand-file-name "progs x" (getenv "HOME"))))
           (exec-path (cons front exec-path))
           (s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (args (plist-get (car (claude-manager-core-test--starts)) :args))
           (json (cadr (member "--settings" args)))
           (parsed (json-parse-string json :object-type 'alist :array-type 'list))
           (command (alist-get 'command
                               (car (alist-get 'hooks
                                               (car (alist-get 'Stop (alist-get 'hooks parsed))))))))
      (should (equal (mapconcat
                      #'shell-quote-argument
                      (list claude-manager-hooks-script id
                            (claude-manager-hooks-socket)
                            (expand-file-name "jq" front)
                            (expand-file-name "emacsclient" front)
                            (expand-file-name "base64" front)
                            (expand-file-name "timeout" front))
                      " ")
                     command)))))

(ert-deftest claude-manager-dependencies-are-checked-on-every-launch-not-cached ()
  "T139: a program that disappears after a good create blocks the next one; it works again when back."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-core-test-create "one")
    (should (= 1 (length (claude-manager-core-test--starts))))
    (let ((dir (claude-manager-core-test-mkdir "two")))
      (claude-manager-test-with-hidden-programs '("timeout")
        (let ((err (should-error (claude-manager-create dir) :type 'user-error)))
          (should (string-match-p "timeout" (error-message-string err)))))
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 1 (length (claude-manager-sessions))))
      (claude-manager-create dir)
      (should (= 2 (length (claude-manager-core-test--starts))))
      (should (= 2 (length (claude-manager-sessions)))))))

;;; Background sessions, local (resume-background-session S1)

(require 'claude-manager-remote-test-helper)

(defvar claude-manager-core--background-stop-wait)
(defvar claude-manager-core--background-poll)
(declare-function claude-manager-core--local-agents "claude-manager-core")
(declare-function claude-manager-core--local-background "claude-manager-core")
(declare-function claude-manager-core--stop-local-background "claude-manager-core")

(defconst claude-manager-core-test--bg-question
  "La conversación sigue en segundo plano (51fa75a2). ¿Detenerla y retomarla aquí? ")
(defconst claude-manager-core-test--bg-refusal
  "La conversación sigue en segundo plano: ábrela con «claude attach 51fa75a2»")
(defconst claude-manager-core-test--bg-failure
  "No se pudo detener la sesión en segundo plano 51fa75a2")

(defun claude-manager-core-test--local-claude ()
  "The `claude' the code under test finds first (the agents stub inside the macro)."
  (executable-find "claude"))

(defvar claude-manager-core-test--prompts nil
  "Prompts given to the stubbed `y-or-n-p', oldest first once the body ends.")

(defmacro claude-manager-core-test--answering (answer &rest body)
  "Run BODY with `y-or-n-p' returning ANSWER, recording prompts.
They are in `claude-manager-core-test--prompts' (oldest first) afterwards."
  (declare (indent 1))
  `(progn
     (setq claude-manager-core-test--prompts nil)
     (unwind-protect
         (cl-letf (((symbol-function 'y-or-n-p)
                    (lambda (prompt &rest _)
                      (push prompt claude-manager-core-test--prompts)
                      ,answer)))
           ,@body)
       (setq claude-manager-core-test--prompts
             (nreverse claude-manager-core-test--prompts)))))

(defun claude-manager-core-test--bg-session ()
  "A dead named, tagged session whose conversation runs in background.
Needs the agents stub installed by the caller."
  (let* ((s (claude-manager-core-test-create "proj"))
         (id (claude-manager-session-id s)))
    (setf (claude-manager-session-claude-session-id s)
          claude-manager-test-bg-claude-id)
    (claude-manager-rename id "nombre-bg")
    (claude-manager-set-tags id '("t1" "t2"))
    (claude-manager-core-test-die s)
    (claude-manager-test-agents-install (getenv "HOME") "background-pretty")
    s))

(ert-deftest claude-manager-core-asks-claude-agents-for-the-active-sessions-without-all ()
  "T27: the local query returns the stdout of `claude agents --json', nothing else."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (claude-manager-test-agents-install home "background-pretty")
        (let ((out (claude-manager-core--local-agents
                    (claude-manager-core-test--local-claude))))
          (should (equal (string-trim out)
                         (string-trim (claude-manager-test-agents-fixture
                                       "background-pretty"))))
          (should (equal "51fa75a2"
                         (claude-manager-core--local-background
                          (claude-manager-core-test--local-claude)
                          claude-manager-test-bg-claude-id))))
        ;; One query for `--local-agents', one for `--local-background'.
        (should (equal '(("agents" "--json") ("agents" "--json"))
                       (claude-manager-test-agents-log home)))))))

(ert-deftest claude-manager-core-local-agents-query-gives-nil-when-claude-fails ()
  "T28: exit 1 (an old claude without `agents') means no background session."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (claude-manager-test-agents-install home "background-pretty")
        (claude-manager-test-agents-flag home "agents-unsupported")
        (should-not (claude-manager-core--local-agents
                     (claude-manager-core-test--local-claude)))
        (should-not (claude-manager-core--local-background
                     (claude-manager-core-test--local-claude)
                     claude-manager-test-bg-claude-id))))))

(ert-deftest claude-manager-core-local-agents-query-gives-up-on-a-hung-claude-after-five-seconds ()
  "T29: a hanging `claude agents' gives nil in about 5 s and leaves no process."
  :tags '(:integration :slow)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (unwind-protect
            (progn
              (claude-manager-test-agents-flag home "agents-hang")
              (let* ((start (float-time))
                     (out (claude-manager-core--local-agents
                           (claude-manager-core-test--local-claude)))
                     (elapsed (- (float-time) start)))
                (should-not out)
                (should (>= elapsed 4.5))
                (should (< elapsed 7))
                (claude-manager-test-settle 0.5)
                (should-not (cl-remove-if-not
                             #'claude-manager-remote-test-process-alive-p
                             (claude-manager-remote-test--home-pids home)))))
          (claude-manager-remote-test--cleanup home))))))

(ert-deftest claude-manager-core-local-agents-query-keeps-stderr-out-of-the-json ()
  "T30: noise on stderr does not break the detection."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (claude-manager-test-agents-install home "background-pretty")
        (claude-manager-test-agents-flag home "agents-stderr")
        (let ((out (claude-manager-core--local-agents
                    (claude-manager-core-test--local-claude))))
          (should-not (string-match-p "noisy" out))
          (should (equal "51fa75a2"
                         (claude-manager-core--local-background
                          (claude-manager-core-test--local-claude)
                          claude-manager-test-bg-claude-id))))))))

(ert-deftest claude-manager-core-local-agents-query-gives-nil-when-claude-cannot-start ()
  "T31: a program that does not exist is no error and no background session."
  (claude-manager-core-test-with
    (should-not (claude-manager-core--local-agents "/nonexistent/dir/claude"))))

(ert-deftest claude-manager-core-stopping-a-local-background-session-returns-once-it-is-gone ()
  "T32: `claude stop ID' makes it disappear: no error."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (claude-manager-test-agents-install home "background-pretty")
        (claude-manager-core--stop-local-background
         (claude-manager-core-test--local-claude)
         "51fa75a2" claude-manager-test-bg-claude-id)
        (should (member '("stop" "51fa75a2")
                        (claude-manager-test-agents-log home)))
        (should-not (claude-manager-test-agents-listed-p home "51fa75a2"))))))

(ert-deftest claude-manager-core-stopping-a-local-background-session-that-stays-gives-the-failure-error-after-ten-seconds ()
  "T33: stop ignored: the exact failure user-error after about 10 s."
  :tags '(:integration :slow)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (claude-manager-test-agents-install home "background-pretty")
        (claude-manager-test-agents-flag home "stop-ignored")
        (let* ((start (float-time))
               (err (should-error
                     (claude-manager-core--stop-local-background
                      (claude-manager-core-test--local-claude)
                      "51fa75a2" claude-manager-test-bg-claude-id)
                     :type 'user-error))
               (elapsed (- (float-time) start)))
          (should (equal claude-manager-core-test--bg-failure (cadr err)))
          (should (>= elapsed 9))
          (should (< elapsed 12)))))))

(ert-deftest claude-manager-core-stopping-a-local-background-session-is-capped-when-stop-hangs ()
  "T34: `claude stop' hangs and the session stays: a user-error in under 17 s."
  :tags '(:integration :slow)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME")))
        (unwind-protect
            (progn
              (claude-manager-test-agents-install home "background-pretty")
              (claude-manager-test-agents-flag home "stop-hang")
              (let* ((start (float-time))
                     (err (should-error
                           (claude-manager-core--stop-local-background
                            (claude-manager-core-test--local-claude)
                            "51fa75a2" claude-manager-test-bg-claude-id)
                           :type 'user-error)))
                (should (equal claude-manager-core-test--bg-failure (cadr err)))
                (should (< (- (float-time) start) 17))))
          (claude-manager-remote-test--cleanup home))))))

(ert-deftest claude-manager-core-a-failing-agents-query-while-waiting-for-the-stop-counts-as-still-running ()
  "T25L: the entry is gone but `agents' fails: the failure user-error."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((home (getenv "HOME"))
            (claude-manager-core--background-stop-wait 1)
            (claude-manager-core--background-poll 0.1))
        (claude-manager-test-agents-write home "[]")
        (claude-manager-test-agents-flag home "agents-exit" "1")
        (let ((err (should-error
                    (claude-manager-core--stop-local-background
                     (claude-manager-core-test--local-claude)
                     "51fa75a2" claude-manager-test-bg-claude-id)
                    :type 'user-error)))
          (should (equal claude-manager-core-test--bg-failure (cadr err))))))))

(ert-deftest claude-manager-resume-asks-once-when-the-conversation-runs-in-background ()
  "T35: a single prompt with the short id."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session)))
        (claude-manager-core-test--answering t
          (claude-manager-resume (claude-manager-session-id s)))
        (should (equal (list claude-manager-core-test--bg-question)
                       claude-manager-core-test--prompts))))))

(ert-deftest claude-manager-resume-declined-leaves-the-background-session-running-and-the-session-dead ()
  "T36: no: the refusal user-error, nothing launched or stopped."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering nil
          (let ((err (should-error (claude-manager-resume
                                    (claude-manager-session-id s))
                                  :type 'user-error)))
            (should (equal claude-manager-core-test--bg-refusal (cadr err)))))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should-not (claude-manager-test-agents-calls-of home "stop"))
        (should (claude-manager-test-agents-listed-p home "51fa75a2"))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-accepted-stops-the-background-session-before-launching ()
  "T37: yes: the entry is gone when the host starts; --resume, name, tags, idle."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (listed-at-start nil)
             (probe (lambda (&rest _)
                      (push (claude-manager-test-agents-listed-p home "51fa75a2")
                            listed-at-start))))
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-bg-probe)))
        (unwind-protect
            (claude-manager-core-test--answering t
              (claude-manager-resume (claude-manager-session-id s)))
          (advice-remove 'claude-manager-host-start 'cm-test-bg-probe))
        (should (equal '(nil) listed-at-start))
        (should (= 2 (length (claude-manager-core-test--starts))))
        (let ((args (plist-get (cadr (claude-manager-core-test--starts)) :args)))
          (should (equal claude-manager-test-bg-claude-id
                         (cadr (member "--resume" args))))
          (should (equal "nombre-bg" (cadr (member "--name" args)))))
        (should (equal '("t1" "t2") (claude-manager-session-tags s)))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-accepted-but-not-stopped-fails-and-launches-nothing ()
  "T38: yes, the stop does not take: the failure user-error, still dead."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (claude-manager-core--background-stop-wait 1)
             (claude-manager-core--background-poll 0.1))
        (claude-manager-test-agents-flag home "stop-ignored")
        (claude-manager-core-test--answering t
          (let ((err (should-error (claude-manager-resume
                                    (claude-manager-session-id s))
                                  :type 'user-error)))
            (should (equal claude-manager-core-test--bg-failure (cadr err)))))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-does-not-ask-when-only-other-conversations-run-in-background ()
  "T39 (guard): no prompt, the session is resumed as usual."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((s (claude-manager-core-test--bg-session)))
        (claude-manager-test-agents-install (getenv "HOME") "only-others")
        (claude-manager-core-test--answering t
          (claude-manager-resume (claude-manager-session-id s)))
        (should-not claude-manager-core-test--prompts)
        (should (= 2 (length (claude-manager-core-test--starts))))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-does-not-ask-when-claude-cannot-list-sessions ()
  "T40 (guard): the default test claude has no `agents': no prompt, resumed."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-die s)
      (claude-manager-core-test--answering t
        (claude-manager-resume (claude-manager-session-id s)))
      (should-not claude-manager-core-test--prompts)
      (should (= 2 (length (claude-manager-core-test--starts))))
      (should (eq 'idle (claude-manager-session-state s))))))

(ert-deftest claude-manager-resume-of-a-live-session-never-queries-background-sessions ()
  "T41: a live session is refused as before and `claude agents' is not run."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test-create "proj"))
             (home (getenv "HOME")))
        (claude-manager-test-agents-install home "background-pretty")
        (let ((err (should-error (claude-manager-resume
                                  (claude-manager-session-id s))
                                :type 'user-error)))
          (should (string-match-p "not dead" (cadr err))))
        (should-not (claude-manager-test-agents-log home))))))

;;; Option `claude-manager-resume-stop-running' (resume-background-session 5.1)

(defvar claude-manager-resume-stop-running)
(declare-function claude-manager-core--confirm-stop "claude-manager-core")

(ert-deftest claude-manager-resume-stop-running-defaults-to-ask ()
  "T51: the standard value of the option is `ask'."
  (let ((standard (get 'claude-manager-resume-stop-running 'standard-value)))
    (should standard)
    (should (eq 'ask (eval (car standard) t)))))

(ert-deftest claude-manager-resume-stop-running-is-a-customizable-choice-of-ask-t-and-nil ()
  "T52: a user option of the claude-manager group offering exactly ask, t, nil."
  (should (custom-variable-p 'claude-manager-resume-stop-running))
  (should (member '(claude-manager-resume-stop-running custom-variable)
                  (get 'claude-manager 'custom-group)))
  (let* ((type (get 'claude-manager-resume-stop-running 'custom-type))
         (values (mapcar #'car (mapcar #'last (cdr type)))))
    (should (eq 'choice (car type)))
    (should (= 3 (length values)))
    (should-not (cl-set-exclusive-or values '(ask t nil) :test #'equal))
    (should (cl-every (lambda (c) (eq 'const (car c))) (cdr type)))))

(ert-deftest claude-manager-resume-with-stop-running-t-stops-the-background-session-without-asking ()
  "T53: option t: no prompt, stopped before the host starts, --resume, idle."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running t)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (listed-at-start nil)
             (probe (lambda (&rest _)
                      (push (claude-manager-test-agents-listed-p home "51fa75a2")
                            listed-at-start))))
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-bg-always-probe)))
        (unwind-protect
            (claude-manager-core-test--answering nil
              (claude-manager-resume (claude-manager-session-id s)))
          (advice-remove 'claude-manager-host-start 'cm-test-bg-always-probe))
        (should-not claude-manager-core-test--prompts)
        (should (member '("stop" "51fa75a2")
                        (claude-manager-test-agents-log home)))
        (should (equal '(nil) listed-at-start))
        (should (equal claude-manager-test-bg-claude-id
                       (cadr (member "--resume"
                                     (plist-get (cadr (claude-manager-core-test--starts))
                                                :args)))))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-a-background-session-without-asking ()
  "T54: option nil: the refusal user-error, no prompt, nothing stopped or launched."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running nil)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering t
          (let ((err (should-error (claude-manager-resume
                                    (claude-manager-session-id s))
                                  :type 'user-error)))
            (should (equal claude-manager-core-test--bg-refusal (cadr err)))))
        (should-not claude-manager-core-test--prompts)
        (should-not (claude-manager-test-agents-calls-of home "stop"))
        (should (claude-manager-test-agents-listed-p home "51fa75a2"))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-stop-running-t-still-fails-when-the-background-session-does-not-stop ()
  "T55: option t, stop ignored: no prompt, the failure user-error, nothing launched."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running t)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (claude-manager-core--background-stop-wait 1)
             (claude-manager-core--background-poll 0.1))
        (claude-manager-test-agents-flag home "stop-ignored")
        (claude-manager-core-test--answering nil
          (let ((err (should-error (claude-manager-resume
                                    (claude-manager-session-id s))
                                  :type 'user-error)))
            (should (equal claude-manager-core-test--bg-failure (cadr err)))))
        (should-not claude-manager-core-test--prompts)
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-an-unknown-stop-running-value-asks-like-ask ()
  "T56 (guard): any value other than t and nil asks; no declines, nothing stops."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running 'always)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering nil
          (let ((err (should-error (claude-manager-resume
                                    (claude-manager-session-id s))
                                  :type 'user-error)))
            (should (equal claude-manager-core-test--bg-refusal (cadr err)))))
        (should (equal (list claude-manager-core-test--bg-question)
                       claude-manager-core-test--prompts))
        (should-not (claude-manager-test-agents-calls-of home "stop"))))))

(ert-deftest claude-manager-confirm-stop-with-nil-signals-the-decline-text-verbatim ()
  "T67: the decline is not a format string: `%' in it survives; nothing is asked."
  (let ((claude-manager-resume-stop-running nil)
        (decline "Sigue al 100% en %s y %d"))
    (claude-manager-core-test--answering t
      (let ((err (should-error
                  (claude-manager-core--confirm-stop "¿Detener? " decline)
                  :type 'user-error)))
        (should (equal decline (cadr err)))))
    (should-not claude-manager-core-test--prompts)))

) ; unless claude-manager-core-test--tests-defined

(provide 'claude-manager-core-test)
;;; claude-manager-core-test.el ends here
