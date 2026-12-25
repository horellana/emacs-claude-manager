;;; claude-manager-core-test.el --- Tests for the session lifecycle  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T86-T92 and T100-T106 at the level of `claude-manager-core': create, kill,
;; forget, resume, rename, tags, startup, the title updater and the private event channel.
;; They run against the fake host backend (a real subprocess, never `claude').
;; The harness is in claude-manager-core-test-helper.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'server)
(require 'claude-manager-test-helper)
(require 'claude-manager-hook-script-test-helper)
(require 'claude-manager-channel-test-helper)
(require 'claude-manager-host-fake)
(require 'claude-manager-model nil t)
(require 'claude-manager-host nil t)
(require 'claude-manager-state nil t)
(require 'claude-manager-events nil t)
(require 'claude-manager-naming nil t)
(require 'claude-manager-registry nil t)
(require 'claude-manager-hooks nil t)
(require 'claude-manager-channel nil t)
(require 'claude-manager-panel nil t)
(require 'claude-manager-core nil t)
(require 'claude-manager-core-test-helper)

;;; T86 create

(ert-deftest claude-manager-create-registers-an-idle-session-with-computed-fields ()
  "T86: a created session has a fresh id, expanded dir, computed tags and no name."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-core-test-mkdir "proj")
    (let ((s (claude-manager-test-launched (claude-manager-create "~/proj"))))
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

(ert-deftest claude-manager-create-launches-with-settings-pointing-at-the-channel-socket ()
  "T83: the backend gets the id, the directory and --settings naming the channel socket."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "work dir"))
           (s (claude-manager-test-launched (claude-manager-create dir)))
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
                            id (claude-manager-channel-socket)
                            (claude-manager-hooks-programs)))
                     (plist-get rec :args)))
      (let ((socket (claude-manager-channel-socket)))
        (should (stringp socket))
        (should (equal (file-name-as-directory (claude-manager-channel-directory))
                       (file-name-directory socket)))
        (should (eq ?s (aref (file-attribute-modes (file-attributes socket)) 0))))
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
        (should (equal "IDLE" (nth 0 row)))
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
  "T87, T8 (async-nc-check): with `nc' already checked, a backend start error is a
user-error at once; the callback is not called and nothing is left."
  :tags '(:integration)
  (claude-manager-core-test-with
    (setf (claude-manager-core-test-backend-fail claude-manager-backend) t)
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (calls nil)
           (ids nil)
           (probe (lambda (_backend id &rest _) (push id ids))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-core-failing-start)))
      (unwind-protect
          (should-error (claude-manager-create
                         dir (lambda (&rest args) (push args calls)))
                        :type 'user-error)
        (advice-remove 'claude-manager-host-start 'cm-test-core-failing-start))
      (claude-manager-core-test-flush)
      (should-not calls)
      (should (= 1 (length ids)))
      (should-not (claude-manager-operation-get (car ids)))
      (should-not (claude-manager-operation-step (car ids)))
      (should-not (claude-manager-sessions))
      (should-not (file-exists-p claude-manager-registry-file))
      (should-not (claude-manager-core-test--starts)))))

(ert-deftest claude-manager-create-with-a-checked-nc-is-finished-when-it-returns ()
  "T7 (async-nc-check): IDLE, live, saved and the callback already called once."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (h (claude-manager-test-start (claude-manager-create dir)))
           (s (plist-get h :value)))
      (should (equal (list (list 'ok s nil)) (plist-get h :calls)))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (claude-manager-core-test-saved-entry (claude-manager-session-id s)))
      (should-not (claude-manager-operation-step (claude-manager-session-id s)))
      (should-not (claude-manager-test-live-helper-processes)))))

(ert-deftest claude-manager-an-unusable-nc-does-not-hide-the-errors-found-before-it ()
  "T19 (async-nc-check): missing directory, live session, no conversation and
directory gone are still reported at once, without calling back."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((live (claude-manager-core-test-create "live"))
          (blank (claude-manager-core-test-create "blank"))
          (gone (claude-manager-core-test-create "gone"))
          (calls nil))
      (claude-manager-core-test-die blank)
      (setf (claude-manager-session-claude-session-id blank) nil)
      (claude-manager-core-test-die gone)
      (delete-directory (claude-manager-session-dir gone) t)
      (claude-manager-test-with-fake-nc (fake 'no-unix)
        (claude-manager-test-record-nc (plist-get fake :nc) 0 "usage: nc [-h]")
        (let ((callback (lambda (&rest args) (push args calls))))
          (cl-loop
           for (type text thunk)
           in (list
               (list 'user-error "No such directory"
                     (lambda ()
                       (claude-manager-create
                        (expand-file-name "no-such-dir" (getenv "HOME"))
                        callback)))
               (list 'user-error "not dead"
                     (lambda ()
                       (claude-manager-resume (claude-manager-session-id live)
                                              callback)))
               (list 'user-error "no conversation"
                     (lambda ()
                       (claude-manager-resume (claude-manager-session-id blank)
                                              callback)))
               (list 'error "no longer exists"
                     (lambda ()
                       (claude-manager-resume (claude-manager-session-id gone)
                                              callback))))
           do (ert-info (text)
                (let ((err (should-error (funcall thunk) :type type)))
                  (should (string-search text (error-message-string err)))))))
        (claude-manager-core-test-flush)
        (should-not calls)
        (should-not (claude-manager-test-fake-nc-runs fake))))))

;;; The channel instead of the Emacs server

(defun claude-manager-core-test--stop-command (args)
  "The command of the Stop hook in the --settings JSON found in ARGS."
  (let* ((json (cadr (member "--settings" args)))
         (parsed (json-parse-string json :object-type 'alist :array-type 'list)))
    (alist-get 'command
               (car (alist-get 'hooks
                               (car (alist-get 'Stop (alist-get 'hooks parsed))))))))

(defun claude-manager-core-test--server-address ()
  "A server.el address that nothing in a session's launch may contain."
  (expand-file-name server-name server-socket-dir))

(ert-deftest claude-manager-create-and-resume-settings-never-contain-the-emacs-server-address-or-emacsclient ()
  "T84: no launch argument names emacsclient, -eval or the address of the Emacs server."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((server-socket-dir (claude-manager-test-make-socket-dir))
           (server-name "cmsrvaddr")
           (s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-test-await (claude-manager-resume id))
      (should (= 2 (length (claude-manager-core-test--starts))))
      (dolist (start (claude-manager-core-test--starts))
        (let ((text (mapconcat #'identity (plist-get start :args) "\n")))
          (should (string-match-p "--settings" text))
          (should-not (string-match-p "emacsclient" text))
          (should-not (string-match-p "-eval" text))
          (should-not (string-match-p (regexp-quote server-name) text))
          (should-not (string-match-p
                       (regexp-quote (claude-manager-core-test--server-address))
                       text)))))))

(ert-deftest claude-manager-creating-a-session-never-starts-the-emacs-server ()
  "T85: create neither calls server-start nor leaves a server process, nor says it started one."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((server-socket-dir (claude-manager-test-make-socket-dir))
          (server-name "cmnoserver")
          (server-process nil)
          (calls 0))
      (advice-add 'server-start :before (lambda (&rest _) (cl-incf calls))
                  '((name . cm-count-server-start)))
      (unwind-protect
          (claude-manager-core-test-capturing-messages msgs
            (claude-manager-core-test-create "proj")
            (should (= 0 calls))
            (should-not (and (processp server-process)
                             (process-live-p server-process)))
            (should-not (cl-some (lambda (m) (string-match-p "server\\|servidor" m))
                                 msgs)))
        (advice-remove 'server-start 'cm-count-server-start)))))

(ert-deftest claude-manager-without-emacsclient-a-local-session-launches-and-its-events-update-the-panel ()
  "T86: with no emacsclient and no server, create works and a real hook run reaches the panel."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (claude-manager-test-with-hidden-programs '("emacsclient" "base64")
      (let* ((server-process nil)
             (s (claude-manager-core-test-create "proj"))
             (id (claude-manager-session-id s))
             (cmd (claude-manager-core-test--stop-command
                   (plist-get (car (claude-manager-core-test--starts)) :args)))
             (res (claude-manager-hook-test-run
                   "sh" (list "-c" cmd)
                   (claude-manager-test-fixture "user-prompt-submit" id))))
        (should (eql 0 (plist-get res :code)))
        (should (claude-manager-core-test-wait-state s 'working 5))
        (claude-manager-core-test-flush)
        (should (equal "WORKING" (nth 0 (claude-manager-core-test-row id))))
        (should-not (and (processp server-process) (process-live-p server-process)))))))

(ert-deftest claude-manager-create-with-a-foreign-channel-directory-refuses-naming-it-and-launches-nothing ()
  "T90: a channel directory open to group or others is a user-error naming it; nothing starts."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((chan (directory-file-name (claude-manager-channel-directory)))
          (dir (claude-manager-core-test-mkdir "proj")))
      (make-directory chan t)
      (set-file-modes chan #o755)
      (let ((err (should-error (claude-manager-create dir) :type 'user-error)))
        (should (string-search chan (error-message-string err))))
      (claude-manager-core-test-flush)
      (should-not (claude-manager-core-test--starts))
      (should-not (claude-manager-sessions))
      (should-not (file-exists-p claude-manager-registry-file))
      (should-not (claude-manager-channel-socket))
      (should-not (claude-manager-channel-test-socket-files chan)))))

(ert-deftest claude-manager-create-removes-an-abandoned-socket-and-launches ()
  "T91: a socket nobody listens on in the channel directory is deleted by create."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((chan (directory-file-name (claude-manager-channel-directory)))
           (stale (expand-file-name "00112233aabbccdd.sock" chan)))
      (make-directory chan t)
      (set-file-modes chan #o700)
      (claude-manager-channel-test-make-stale-socket stale)
      (should (file-exists-p stale))
      (let ((s (claude-manager-core-test-create "proj")))
        (should (claude-manager-host-live-p (claude-manager-session-handle s)))
        (should-not (file-exists-p stale))
        (should (file-exists-p (claude-manager-channel-socket)))))))

(ert-deftest claude-manager-the-channel-is-opened-by-the-first-create-not-by-startup ()
  "T94: startup opens no socket; the first create does, and later ones reuse it."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (should-not (claude-manager-channel-socket))
    (should-not (claude-manager-channel-test-socket-files
                 (claude-manager-channel-directory)))
    (claude-manager-core-test-create "one")
    (let ((socket (claude-manager-channel-socket)))
      (should (stringp socket))
      (should (file-exists-p socket))
      (claude-manager-core-test-create "two")
      (should (equal socket (claude-manager-channel-socket)))
      (should (= 1 (length (claude-manager-channel-test-socket-files
                            (claude-manager-channel-directory))))))))

(ert-deftest claude-manager-a-local-create-does-not-need-base64 ()
  "T95: with base64 invisible a local session still launches."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-hidden-programs '("base64")
      (let ((s (claude-manager-core-test-create "proj")))
        (should (claude-manager-host-live-p (claude-manager-session-handle s)))))))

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
        (should (equal "DEAD" (nth 0 (claude-manager-core-test-row id))))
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
      (should-not (equal "DEAD" (nth 0 (claude-manager-core-test-row id))))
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
      (should (equal "DEAD" (nth 0 (claude-manager-core-test-row id)))))))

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
      (claude-manager-test-deliver
       (claude-manager-test-event-line
        id `((hook_event_name . "Stop") (session_id . ,id)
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

;; Transcript path of an event

(defun claude-manager-core-test--deliver (session name &optional path)
  "Deliver event NAME for SESSION as a channel line, with transcript PATH."
  (let ((id (claude-manager-session-id session)))
    (claude-manager-test-deliver
     (claude-manager-test-event-line
      id `((hook_event_name . ,name) (session_id . ,id)
           ,@(and path `((transcript_path . ,path))))))))

(defun claude-manager-core-test--working-session ()
  "Create a working session with a known title and context 40."
  (let ((s (claude-manager-core-test-create "proj")))
    (claude-manager-core-test--deliver s "UserPromptSubmit")
    (claude-manager-core-test-flush 4)
    (setf (claude-manager-session-title s) "Known title"
          (claude-manager-session-context s) 40)
    (should (eq 'working (claude-manager-session-state s)))
    s))

(ert-deftest claude-manager-stop-with-an-unusable-transcript-path-reads-nothing ()
  "A relative path, even to a titled file, or a file of another kind."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((claude-manager-events-visible-function (lambda (_s) nil))
           (s (claude-manager-core-test--working-session))
           (calls 0)
           (orig (symbol-function 'claude-manager-naming-read-transcript)))
      (claude-manager-test-write-transcript
       (expand-file-name "notes.jsonl" default-directory)
       (claude-manager-test-title-line "Relative title"))
      (cl-letf (((symbol-function 'claude-manager-naming-read-transcript)
                 (lambda (&rest args) (cl-incf calls) (apply orig args))))
        (dolist (path '("notes.jsonl" "/etc/passwd"))
          (ert-info (path)
            (claude-manager-core-test--deliver s "UserPromptSubmit")
            (setq calls 0)
            (claude-manager-core-test--deliver s "Stop" path)
            (claude-manager-core-test-flush 4)
            (should (eq 'done (claude-manager-session-state s)))
            (should (= 0 calls))
            (should (equal "Known title" (claude-manager-session-title s)))
            (should (= 40 (claude-manager-session-context s)))))
        ;; The counter does count: a usable path is read once.
        (claude-manager-core-test--deliver s "UserPromptSubmit")
        (setq calls 0)
        (claude-manager-core-test--deliver
         s "Stop" claude-manager-core-test-usage-transcript)
        (claude-manager-core-test-flush 4)
        (should (= 1 calls))
        (should (equal "Titulo con uso" (claude-manager-session-title s)))))))

(ert-deftest claude-manager-stop-with-a-remote-looking-transcript-path-calls-no-handler ()
  "The session is done and keeps its title and context."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((claude-manager-events-visible-function (lambda (_s) nil))
           (s (claude-manager-core-test--working-session))
           (operations nil)
           (handler (lambda (operation &rest _)
                      (push operation operations)
                      (error "File name handler called for %s" operation))))
      (let ((file-name-handler-alist
             (cons (cons "\\`/ssh:" handler) file-name-handler-alist)))
        (claude-manager-core-test--deliver s "Stop" "/ssh:host:/tmp/t.jsonl")
        (claude-manager-core-test-flush 4))
      (should (eq 'done (claude-manager-session-state s)))
      (should-not operations)
      (should (equal "Known title" (claude-manager-session-title s)))
      (should (= 40 (claude-manager-session-context s))))))

;; Context usage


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
      (should (= 5 (claude-manager-session-context s)))
      (should (equal "5%" (nth 6 (claude-manager-core-test-row id))))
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
      (should (equal 5 (claude-manager-session-context s)))
      (should (equal "5%" (nth 6 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-core-tool-from-the-hook-shows-in-the-row-after-one-flush ()
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-hook s "pre-tool-use")
      (claude-manager-core-test-flush 1)
      (should (equal "WORKING" (nth 0 (claude-manager-core-test-row id))))
      (should (equal "Bash" (nth 4 (claude-manager-core-test-row id))))
      (claude-manager-core-test-hook s "stop")
      (claude-manager-core-test-flush 1)
      (should (equal "" (nth 4 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-core-stop-of-a-manually-named-session-updates-context-and-stores-the-title-but-keeps-the-name ()
  "T22: the transcript title is kept even with a manual name; the name shown stays the manual one."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "mio")
      (claude-manager-core-test--stop s claude-manager-core-test-usage-transcript)
      (should (= 5 (claude-manager-session-context s)))
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (equal "Titulo con uso"
                     (plist-get (claude-manager-core-test-saved-entry id) :title)))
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
      (should (= 5 (claude-manager-session-context s))))))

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
      (should (= 5 (claude-manager-session-context s))))))

;;; Window size reported by Claude Code (C14-C19)

(defun claude-manager-core-test--sized (session name size &optional path &rest more)
  "Deliver event NAME for SESSION as a channel line, with window SIZE and PATH.
SIZE and PATH may be nil.  MORE are extra alist entries of the payload.  Then
flush."
  (let ((id (claude-manager-session-id session)))
    (claude-manager-test-deliver
     (claude-manager-test-event-line
      id (append `((hook_event_name . ,name) (session_id . ,id))
                 (and size
                      `((context_window . ((context_window_size . ,size)))))
                 (and path `((transcript_path . ,path)))
                 more))))
  (claude-manager-core-test-flush 4))

(defmacro claude-manager-core-test-with-session (var &rest body)
  "Run BODY with the panel open and VAR bound to a new session."
  (declare (indent 1))
  `(claude-manager-core-test-with
     (claude-manager-startup)
     (claude-manager-panel-open)
     (let ((,var (claude-manager-core-test-create "proj")))
       ,@body)))

(defun claude-manager-core-test--should-show (session percent)
  "Check that SESSION holds PERCENT of context and that its row shows it."
  (should (eql percent (claude-manager-session-context session)))
  (should (equal (format "%d%%" percent)
                 (nth 6 (claude-manager-core-test-row
                         (claude-manager-session-id session))))))

(ert-deftest claude-manager-core-stop-measures-the-context-against-the-reported-window ()
  "C14: the reported size wins over the default."
  :tags '(:integration)
  (let ((claude-manager-context-window-default 200000))
    (claude-manager-core-test-with-session s
      (claude-manager-core-test--sized
       s "Stop" 1000000 claude-manager-core-test-usage-transcript)
      (claude-manager-core-test--should-show s 5))))

(ert-deftest claude-manager-core-the-reported-window-wins-over-the-configured-one-for-the-model ()
  "C15."
  :tags '(:integration)
  (let ((claude-manager-context-windows '(("claude-opus" . 200000))))
    (claude-manager-core-test-with-session s
      (claude-manager-core-test--sized
       s "Stop" 1000000 claude-manager-core-test-usage-transcript)
      (claude-manager-core-test--should-show s 5))))

(ert-deftest claude-manager-core-a-small-reported-window-wins-over-the-default ()
  "C16."
  :tags '(:integration)
  (claude-manager-core-test-with-session s
    (claude-manager-core-test--sized
     s "Stop" 200000 claude-manager-core-test-usage-transcript)
    (claude-manager-core-test--should-show s 25)))

(ert-deftest claude-manager-core-a-turn-that-ends-without-a-window-uses-the-last-reported-one ()
  "C17: StopFailure carries no size."
  :tags '(:integration)
  (let ((claude-manager-context-window-default 200000))
    (claude-manager-core-test-with-session s
      (claude-manager-core-test--sized s "PreToolUse" 1000000)
      (claude-manager-core-test--sized
       s "StopFailure" nil claude-manager-core-test-usage-transcript)
      (claude-manager-core-test--should-show s 5))))

(ert-deftest claude-manager-core-a-subagent-window-does-not-change-the-percentage ()
  "C18: a subagent may run on a model with another window."
  :tags '(:integration)
  (let ((claude-manager-context-window-default 200000))
    (claude-manager-core-test-with-session s
      (claude-manager-core-test--sized s "PreToolUse" 1000000)
      (dolist (name '("PostToolUse" "SubagentStop"))
        (claude-manager-core-test--sized s name 200000 nil '(agent_id . "a1")))
      (claude-manager-core-test--sized
       s "Stop" nil claude-manager-core-test-usage-transcript)
      (claude-manager-core-test--should-show s 5))))

(ert-deftest claude-manager-core-a-window-without-readable-usage-keeps-the-last-context ()
  "C19: the transcript is missing."
  :tags '(:integration)
  (claude-manager-core-test-with-session s
    (setf (claude-manager-session-context s) 40)
    (claude-manager-core-test--sized
     s "Stop" 1000000 (expand-file-name "missing.jsonl" (getenv "HOME")))
    (should (= 40 (claude-manager-session-context s)))))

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
           (s (claude-manager-test-launched (claude-manager-create dir)))
           (id (claude-manager-session-id s))
           (claude-id "c1a0de00-0000-4000-8000-000000000002")
           (old (claude-manager-session-handle s)))
      (claude-manager-rename id "diseño-estados")
      (claude-manager-set-tags id '("guix" "urgente"))
      (claude-manager-core-test-hook s "user-prompt-submit" claude-id)
      (should (equal claude-id (claude-manager-session-claude-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-test-set-clock 2000.0)
      (claude-manager-test-await (claude-manager-resume id))
      (let ((start (cadr (claude-manager-core-test--starts))))
        (should (= 2 (length (claude-manager-core-test--starts))))
        (should (equal id (plist-get start :id)))
        (should (equal (expand-file-name dir)
                       (expand-file-name (plist-get start :dir))))
        (should (equal (list "--resume" claude-id
                             "--settings" (claude-manager-hooks-settings-json
                                           id (claude-manager-channel-socket)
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
      (claude-manager-test-await (claude-manager-resume id))
      (let ((args (plist-get (cadr (claude-manager-core-test--starts)) :args)))
        (should (equal (list "--resume" (claude-manager-session-claude-session-id s)
                             "--settings" (claude-manager-hooks-settings-json
                                           id (claude-manager-channel-socket)
                                           (claude-manager-hooks-programs)))
                       args))
        (should-not (member "--name" args))))))

(ert-deftest claude-manager-resume-works-on-a-session-loaded-from-disk ()
  "T101: after a restart (registry loaded by startup) a dead session can be resumed."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab")
           (claude-id "c1a0de00-0000-4000-8000-000000000002"))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id id :claude-session-id claude-id :dir dir :name "diseño-estados"
              :title nil :tags '("urgente") :created 5.0 :state 'idle)))
      (claude-manager-startup)
      (let ((s (claude-manager-session-get id)))
        (should s)
        (should (eq 'dead (claude-manager-session-state s)))
        (claude-manager-test-await (claude-manager-resume id))
        (should (equal (list "--resume" claude-id
                             "--settings" (claude-manager-hooks-settings-json
                                           id (claude-manager-channel-socket)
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
      (claude-manager-test-await (claude-manager-resume id))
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
           (s (claude-manager-test-launched (claude-manager-create dir)))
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
                                        :claude-session-id "c1a0de00-0000-4000-8000-00000000000a"
                                        :dir "/tmp/a" :tags '("a") :created 1.0
                                        :state 'working)
           (make-claude-manager-session :id "1a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
                                        :claude-session-id "c1a0de00-0000-4000-8000-00000000000b"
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
                                        :claude-session-id "c1a0de00-0000-4000-8000-00000000000a"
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

(ert-deftest claude-manager-startup-keeps-the-name-function-and-wires-the-window-handlers ()
  "T105: startup keeps the chosen name function and visits are detected."
  (claude-manager-core-test-with
    (setq claude-manager-panel-name-function #'claude-manager-panel-default-name)
    (claude-manager-startup)
    (should (eq #'claude-manager-panel-default-name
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
           (claude-id "c1a0de00-0000-4000-8000-000000000002"))
      (claude-manager-core-test-hook s "user-prompt-submit" claude-id)
      (claude-manager-core-test-flush)
      (should (equal claude-id (claude-manager-session-claude-session-id s)))
      (should (equal claude-id
                     (plist-get (claude-manager-core-test-saved-entry id)
                                :claude-session-id))))))

;;; Fix 2: event-triggered saves are deferred (T123-T126)

(defun claude-manager-core-test--claude-id (n)
  (format "c1a0de00-0000-4000-8000-%012d" n))

(ert-deftest claude-manager-a-new-claude-id-is-saved-from-a-timer-not-inside-the-hook ()
  "T123: receiving an event neither writes the file nor calls registry-save; a timer does."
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

(ert-deftest claude-manager-id-changes-share-one-pending-deferred-save-until-it-runs ()
  "T81: two id-changing hooks leave one deferred save on the scheduler; it writes once; a later hook schedules another."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-core-test-with
      (claude-manager-startup)
      (let* ((s (claude-manager-core-test-create "proj"))
             (saves 0))
        (claude-manager-core-test-flush)
        (advice-add 'claude-manager-registry-save :before
                    (lambda (&rest _) (cl-incf saves))
                    '((name . cm-test-save-spy-81)))
        (unwind-protect
            (let ((save-timers
                   (lambda ()
                     (cl-remove-if-not
                      (lambda (e) (eq (cadr e) #'claude-manager-core--save-now))
                      (claude-manager-test-fake-timers)))))
              (should (null (funcall save-timers)))
              (claude-manager-core-test-hook
               s "user-prompt-submit" (claude-manager-core-test--claude-id 201))
              (claude-manager-core-test-hook
               s "user-prompt-submit" (claude-manager-core-test--claude-id 202))
              (should (= 1 (length (funcall save-timers))))
              (should (= 0 saves))
              (claude-manager-core-test-flush)
              (should (= 1 saves))
              (should (null (funcall save-timers)))
              (claude-manager-core-test-hook
               s "user-prompt-submit" (claude-manager-core-test--claude-id 203))
              (should (= 1 (length (funcall save-timers))))
              (claude-manager-core-test-flush)
              (should (= 2 saves)))
          (advice-remove 'claude-manager-registry-save 'cm-test-save-spy-81))))))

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

(ert-deftest claude-manager-resume-without-nc-refuses-naming-nc-and-the-session-stays-dead ()
  "T88: a missing nc is a user-error naming it; nothing is launched or rewritten."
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
        (claude-manager-test-with-hidden-programs '("nc")
          (let ((err (should-error (claude-manager-resume id) :type 'user-error)))
            (should (string-match-p "\\_<nc\\_>" (error-message-string err)))))
        (claude-manager-core-test-flush)
        (should (eq 'dead (claude-manager-session-state s)))
        (should (equal changed-at (claude-manager-session-changed-at s)))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (= 0 (claude-manager-core-test--live-count)))
        (should (equal signature (claude-manager-core-test-file-signature)))))))

(ert-deftest claude-manager-resume-works-once-nc-is-back ()
  "T89: after the refusal, with nc visible again, resume launches the session."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (visible exec-path))
      (claude-manager-core-test-die s)
      (setq exec-path (claude-manager-test-exec-path-without '("nc")))
      (should-error (claude-manager-resume id) :type 'user-error)
      (should (eq 'dead (claude-manager-session-state s)))
      (setq exec-path visible)
      (claude-manager-test-await (claude-manager-resume id))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (= 2 (length (claude-manager-core-test--starts))))
      (should (= 1 (claude-manager-core-test--live-count))))))

(ert-deftest claude-manager-hook-command-uses-the-programs-found-first-on-exec-path ()
  "T92: the launched command is script, id, channel socket, then the exact jq, timeout and nc paths."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((front (claude-manager-test-link-programs
                   (expand-file-name "progs x" (getenv "HOME"))))
           (exec-path (cons front exec-path))
           (s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (args (plist-get (car (claude-manager-core-test--starts)) :args))
           (command (claude-manager-core-test--stop-command args)))
      (should (equal (mapconcat
                      #'shell-quote-argument
                      (list claude-manager-hooks-script id
                            (claude-manager-channel-socket)
                            (expand-file-name "jq" front)
                            (expand-file-name "timeout" front)
                            (expand-file-name "nc" front))
                      " ")
                     command)))))

(ert-deftest claude-manager-dependencies-are-checked-on-every-launch-not-cached ()
  "T93: a program that disappears after a good create blocks the next one; it works again when back."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-core-test-create "one")
    (should (= 1 (length (claude-manager-core-test--starts))))
    (let ((dir (claude-manager-core-test-mkdir "two")))
      (dolist (name '("timeout" "nc"))
        (claude-manager-test-with-hidden-programs (list name)
          (let ((err (should-error (claude-manager-create dir) :type 'user-error)))
            (should (string-match-p (concat "\\_<" name "\\_>")
                                    (error-message-string err))))))
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 1 (length (claude-manager-sessions))))
      (claude-manager-test-launched (claude-manager-create dir))
      (should (= 2 (length (claude-manager-core-test--starts))))
      (should (= 2 (length (claude-manager-sessions)))))))

;;; Background sessions, local (resume-background-session S1)
;;
;; The local resume asks `claude agents --json' and runs `claude stop' as
;; asynchronous processes, and a background session pauses it in CONFIRM
;; until R answers (non-blocking-session-ops S3).  The tests go through
;; `claude-manager-resume', on the fake clock; the agents stub runs for real.

(require 'claude-manager-remote-test-helper)

(defvar claude-manager-core--agents-timeout)
(defvar claude-manager-core--background-stop-wait)
(defvar claude-manager-core--background-poll)

(defconst claude-manager-core-test--bg-question
  (concat "The conversation is still in the background (" claude-manager-test-bg-short-id "). Stop it and resume it here? "))
(defconst claude-manager-core-test--bg-refusal
  (concat "The conversation is still in the background: open it with \"claude attach " claude-manager-test-bg-short-id "\""))
(defconst claude-manager-core-test--bg-failure
  (concat "Could not stop the background session " claude-manager-test-bg-short-id))

(defvar claude-manager-core-test--prompts nil
  "Prompts given to the stubbed `y-or-n-p', oldest first once the body ends.")

(defmacro claude-manager-core-test--answering (answer &rest body)
  "Run BODY with `y-or-n-p' returning ANSWER, recording prompts.
ANSWER is a form evaluated at each question.  The prompts are in
`claude-manager-core-test--prompts' (oldest first) afterwards."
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

(defun claude-manager-core-test--resumed (id)
  "Resume session ID, answering its pauses with R; return (STATUS ERR PAUSES MESSAGES).
MESSAGES are the texts shown with `message' meanwhile."
  (claude-manager-core-test-capturing-messages messages
    (pcase-let ((`(,status ,_session ,err ,pauses)
                 (claude-manager-core-test-await-answering
                   (claude-manager-resume id))))
      (list status err pauses (copy-sequence messages)))))

(ert-deftest claude-manager-resume-asks-claude-agents-for-the-active-sessions-without-all ()
  "T27: the local query is `claude agents --json', nothing else, also while polling."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running t)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (pcase-let ((`(,status ,_err ,pauses ,_messages)
                     (claude-manager-core-test--resumed
                      (claude-manager-session-id s))))
          (should (eq 'ok status))
          (should (= 0 pauses)))
        (let ((queries (claude-manager-test-agents-calls-of home "agents")))
          (should (>= (length queries) 2))
          (dolist (q queries) (should (equal '("agents" "--json") q))))
        (should (equal '("agents" "--json")
                       (car (claude-manager-test-agents-log home))))))))

(ert-deftest claude-manager-resume-does-not-pause-when-claude-agents-fails ()
  "T28: exit 1 (an old claude without `agents') means no background session: resumed."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-test-agents-flag home "agents-unsupported")
        (claude-manager-core-test--answering t
          (pcase-let ((`(,status ,err ,pauses ,_messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'ok status))
            (should-not err)
            (should (= 0 pauses))))
        (should-not claude-manager-core-test--prompts)
        (should (= 2 (length (claude-manager-core-test--starts))))))))

(ert-deftest claude-manager-resume-gives-up-on-a-hung-claude-agents-at-the-agents-timeout ()
  "T29 (timeout 1 s, fake clock): a hanging `claude agents' is killed at 1 s, leaves no process and the session is resumed."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (id (claude-manager-session-id s))
             (home (getenv "HOME"))
             (claude-manager-core--agents-timeout 1))
        (unwind-protect
            (progn
              (claude-manager-test-agents-flag home "agents-hang")
              (let ((h (claude-manager-test-start (claude-manager-resume id))))
                (should (claude-manager-test-wait-until
                         (lambda () (claude-manager-test-agents-calls-of home "agents"))
                         10))
                (let ((pids (cl-remove-if-not
                             #'claude-manager-remote-test-process-alive-p
                             (claude-manager-remote-test--home-pids home))))
                  (should pids)
                  (claude-manager-test-advance-clock 0.9)
                  (claude-manager-test-settle 0.1)
                  (should-not (plist-get h :calls))
                  (claude-manager-test-advance-clock 0.2)
                  (should (claude-manager-test-wait-until
                           (lambda ()
                             (not (cl-some #'claude-manager-remote-test-process-alive-p
                                           pids)))
                           2)))
                (should (eq 'ok (car (claude-manager-test-await-handle h))))
                (should (= 2 (length (claude-manager-core-test--starts))))))
          (claude-manager-remote-test--cleanup home))))))

(ert-deftest claude-manager-resume-keeps-the-stderr-of-claude-agents-out-of-the-json ()
  "T30: noise on stderr does not break the detection: the resume pauses."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-test-agents-flag home "agents-stderr")
        (claude-manager-core-test--answering t
          (pcase-let ((`(,status ,_err ,pauses ,_messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'ok status))
            (should (= 1 pauses))))
        (should (equal (list claude-manager-core-test--bg-question)
                       claude-manager-core-test--prompts))))))

(ert-deftest claude-manager-resume-without-claude-on-the-path-is-a-user-error-and-asks-nothing ()
  "T31: a missing claude is refused at once, naming it: nothing is queried or launched."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-test-with-hidden-programs '("claude")
          (let ((err (should-error (claude-manager-resume
                                    (claude-manager-session-id s))
                                  :type 'user-error)))
            (should (string-match-p "claude" (error-message-string err)))))
        (should-not (claude-manager-test-agents-log home))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-returns-once-the-background-session-is-gone ()
  "T32: yes: `claude stop ID' makes it disappear and the resume goes on."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering t
          (pcase-let ((`(,status ,_err ,pauses ,_messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'ok status))
            (should (= 1 pauses))))
        (should (member (list "stop" claude-manager-test-bg-short-id)
                        (claude-manager-test-agents-log home)))
        (should-not (claude-manager-test-agents-listed-p
                     home claude-manager-test-bg-short-id))))))

(ert-deftest claude-manager-resume-with-a-background-session-that-stays-fails-after-the-stop-wait ()
  "T33 (wait 1 s, poll 0.1 s, fake clock): stop ignored: the failure text, shown and given to the callback; nothing launched."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (claude-manager-core--background-stop-wait 1)
             (claude-manager-core--background-poll 0.1))
        (claude-manager-test-agents-flag home "stop-ignored")
        (claude-manager-core-test--answering t
          (should (equal claude-manager-core-test--bg-failure
                         (claude-manager-core-test-late-error
                           (claude-manager-resume (claude-manager-session-id s))))))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-a-hung-stop-is-capped-and-fails-after-the-stop-wait ()
  "T34 (timeout 1 s, wait 1 s, fake clock): `claude stop' hangs and the session stays: the failure text and no process left."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (id (claude-manager-session-id s))
             (home (getenv "HOME"))
             (claude-manager-core--agents-timeout 1)
             (claude-manager-core--background-stop-wait 1)
             (claude-manager-core--background-poll 0.1))
        (unwind-protect
            (progn
              (claude-manager-test-agents-flag home "stop-hang")
              (claude-manager-core-test--answering t
                (let ((h (claude-manager-test-start (claude-manager-resume id))))
                  (should-not (plist-get h :calls))
                  (should (claude-manager-test-wait-until
                           (lambda () (eq 'confirm (claude-manager-operation-step id)))
                           10))
                  (claude-manager-core-test-command-on-row
                   id #'claude-manager-resume-session)
                  (should (claude-manager-test-wait-until
                           (lambda () (claude-manager-test-agents-calls-of home "stop"))
                           10))
                  (claude-manager-test-advance-clock 1.1)
                  (let ((result (claude-manager-test-await-handle h)))
                    (should (eq 'error (nth 0 result)))
                    (should (equal claude-manager-core-test--bg-failure (nth 2 result))))))
              (claude-manager-test-settle 0.3)
              (should-not (claude-manager-test-live-helper-processes))
              (should-not (claude-manager-remote-test--home-pids home))
              (should (= 1 (length (claude-manager-core-test--starts)))))
          (claude-manager-remote-test--cleanup home))))))

(ert-deftest claude-manager-a-failing-agents-query-while-waiting-for-the-stop-counts-as-still-running ()
  "T25L (wait 1 s, poll 0.1 s): the stop works but `agents' fails from then on: the failure text."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (claude-manager-core--background-stop-wait 1)
             (claude-manager-core--background-poll 0.1))
        ;; The question is answered after the query that found the session:
        ;; from then on `agents' fails.
        (claude-manager-core-test--answering
            (progn (claude-manager-test-agents-flag home "agents-exit" "1") t)
          (should (equal claude-manager-core-test--bg-failure
                         (claude-manager-core-test-late-error
                           (claude-manager-resume (claude-manager-session-id s))))))
        (should (= 1 (length (claude-manager-core-test--starts))))))))

(ert-deftest claude-manager-resume-asks-once-when-the-conversation-runs-in-background ()
  "T35: a single pause, a single prompt with the short id."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session)))
        (claude-manager-core-test--answering t
          (pcase-let ((`(,status ,_err ,pauses ,_messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'ok status))
            (should (= 1 pauses))))
        (should (equal (list claude-manager-core-test--bg-question)
                       claude-manager-core-test--prompts))))))

(ert-deftest claude-manager-resume-declined-leaves-the-background-session-running-and-the-session-dead ()
  "T36: no: declined with the refusal text, nothing launched or stopped."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering nil
          (should (equal claude-manager-core-test--bg-refusal
                         (claude-manager-core-test-late-error
                           (claude-manager-resume (claude-manager-session-id s))
                           'declined))))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should-not (claude-manager-test-agents-calls-of home "stop"))
        (should (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id))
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
                      (push (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id)
                            listed-at-start))))
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-bg-probe)))
        (unwind-protect
            (claude-manager-core-test--answering t
              (pcase-let ((`(,status ,_err ,pauses ,_messages)
                           (claude-manager-core-test--resumed
                            (claude-manager-session-id s))))
                (should (eq 'ok status))
                (should (= 1 pauses))))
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
  "T38 (wait 1 s, poll 0.1 s): yes, the stop does not take: the failure text, still dead."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (claude-manager-core--background-stop-wait 1)
             (claude-manager-core--background-poll 0.1))
        (claude-manager-test-agents-flag home "stop-ignored")
        (claude-manager-core-test--answering t
          (should (equal claude-manager-core-test--bg-failure
                         (claude-manager-core-test-late-error
                           (claude-manager-resume (claude-manager-session-id s))))))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-does-not-ask-when-only-other-conversations-run-in-background ()
  "T39 (guard): no pause, no prompt, the session is resumed as usual."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let ((s (claude-manager-core-test--bg-session)))
        (claude-manager-test-agents-install (getenv "HOME") "only-others")
        (claude-manager-core-test--answering t
          (pcase-let ((`(,status ,_err ,pauses ,_messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'ok status))
            (should (= 0 pauses))))
        (should-not claude-manager-core-test--prompts)
        (should (= 2 (length (claude-manager-core-test--starts))))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-does-not-ask-when-claude-cannot-list-sessions ()
  "T40 (guard): the default test claude has no `agents': no pause, no prompt, resumed."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-die s)
      (claude-manager-core-test--answering t
        (pcase-let ((`(,status ,_err ,pauses ,_messages)
                     (claude-manager-core-test--resumed
                      (claude-manager-session-id s))))
          (should (eq 'ok status))
          (should (= 0 pauses))))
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
  "T53: option t: no pause, no prompt, stopped before the host starts, --resume, idle."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running t)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME"))
             (listed-at-start nil)
             (probe (lambda (&rest _)
                      (push (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id)
                            listed-at-start))))
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-bg-always-probe)))
        (unwind-protect
            (claude-manager-core-test--answering nil
              (pcase-let ((`(,status ,_err ,pauses ,_messages)
                           (claude-manager-core-test--resumed
                            (claude-manager-session-id s))))
                (should (eq 'ok status))
                (should (= 0 pauses))))
          (advice-remove 'claude-manager-host-start 'cm-test-bg-always-probe))
        (should-not claude-manager-core-test--prompts)
        (should (member (list "stop" claude-manager-test-bg-short-id)
                        (claude-manager-test-agents-log home)))
        (should (equal '(nil) listed-at-start))
        (should (equal claude-manager-test-bg-claude-id
                       (cadr (member "--resume"
                                     (plist-get (cadr (claude-manager-core-test--starts))
                                                :args)))))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-a-background-session-without-asking ()
  "T54: option nil: declined with the refusal text, no pause, no prompt, nothing stopped or launched."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running nil)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering t
          (pcase-let ((`(,status ,err ,pauses ,messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'declined status))
            (should (equal claude-manager-core-test--bg-refusal err))
            (should (member claude-manager-core-test--bg-refusal messages))
            (should (= 0 pauses))))
        (should-not claude-manager-core-test--prompts)
        (should-not (claude-manager-test-agents-calls-of home "stop"))
        (should (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id))
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-stop-running-t-still-fails-when-the-background-session-does-not-stop ()
  "T55 (wait 1 s, poll 0.1 s): option t, stop ignored: no pause, no prompt, the failure text, nothing launched."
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
          (pcase-let ((`(,status ,err ,pauses ,messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'error status))
            (should (equal claude-manager-core-test--bg-failure err))
            (should (member claude-manager-core-test--bg-failure messages))
            (should (= 0 pauses))))
        (should-not claude-manager-core-test--prompts)
        (should (= 1 (length (claude-manager-core-test--starts))))
        (should (eq 'dead (claude-manager-session-state s)))))))

(ert-deftest claude-manager-resume-with-an-unknown-stop-running-value-asks-like-ask ()
  "T56 (guard): any value other than t and nil pauses and asks; no declines, nothing stops."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-test-with-agents-stub
      (let* ((claude-manager-resume-stop-running 'always)
             (s (claude-manager-core-test--bg-session))
             (home (getenv "HOME")))
        (claude-manager-core-test--answering nil
          (pcase-let ((`(,status ,err ,pauses ,_messages)
                       (claude-manager-core-test--resumed
                        (claude-manager-session-id s))))
            (should (eq 'declined status))
            (should (equal claude-manager-core-test--bg-refusal err))
            (should (= 1 pauses))))
        (should (equal (list claude-manager-core-test--bg-question)
                       claude-manager-core-test--prompts))
        (should-not (claude-manager-test-agents-calls-of home "stop"))))))

;;; descriptive-session-names: title from the terminal, buffer name

(defun claude-manager-core-test--emit (session title)
  "Make the terminal of SESSION's current process report TITLE."
  (claude-manager-host-fake-emit-title (claude-manager-session-handle session) title))

(defun claude-manager-core-test--bufname (session)
  "Name of the terminal buffer of SESSION, or nil."
  (when-let* ((h (claude-manager-session-handle session))
              (b (claude-manager-host-buffer h)))
    (buffer-name b)))

(defun claude-manager-core-test--session-buffers (prefix)
  "Live buffers whose name starts with PREFIX."
  (cl-remove-if-not (lambda (b) (string-prefix-p prefix (buffer-name b)))
                    (buffer-list)))

(defmacro claude-manager-core-test--counting (vars &rest body)
  "Run BODY counting registry saves, buffer renames and redraws.
VARS is (SAVES RENAMES REDRAWS), symbols bound to the running counts."
  (declare (indent 1))
  (pcase-let ((`(,saves ,renames ,redraws) vars))
    `(let* ((,saves 0) (,renames 0) (,redraws 0)
           (redraw-fn (lambda (&rest _) (cl-incf ,redraws))))
       (advice-add 'claude-manager-registry-save :before
                   (lambda (&rest _) (cl-incf ,saves))
                   '((name . cm-test-title-save-spy)))
       (advice-add 'rename-buffer :before
                   (lambda (&rest _) (cl-incf ,renames))
                   '((name . cm-test-title-rename-spy)))
       (add-hook 'claude-manager-redraw-functions redraw-fn)
       (unwind-protect (progn ,@body)
         (remove-hook 'claude-manager-redraw-functions redraw-fn)
         (advice-remove 'rename-buffer 'cm-test-title-rename-spy)
         (advice-remove 'claude-manager-registry-save 'cm-test-title-save-spy)))))

(defmacro claude-manager-core-test--never-asking (&rest body)
  "Run BODY failing the test if anything asks the user for input."
  `(cl-letf (((symbol-function 'read-string)
              (lambda (&rest a) (ert-fail (format "read-string %S" a))))
             ((symbol-function 'y-or-n-p)
              (lambda (&rest a) (ert-fail (format "y-or-n-p %S" a))))
             ((symbol-function 'yes-or-no-p)
              (lambda (&rest a) (ert-fail (format "yes-or-no-p %S" a))))
             ((symbol-function 'completing-read)
              (lambda (&rest a) (ert-fail (format "completing-read %S" a))))
             ((symbol-function 'read-from-minibuffer)
              (lambda (&rest a) (ert-fail (format "read-from-minibuffer %S" a)))))
     ,@body))

(ert-deftest claude-manager-terminal-title-becomes-the-name-before-the-turn-ends ()
  "T16: a title emitted while WORKING is the name at once and in the panel after a flush; no Stop."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-hook s "user-prompt-submit")
      (claude-manager-core-test-flush)
      (should (eq 'working (claude-manager-session-state s)))
      (claude-manager-core-test--emit s "◑ Lentitud del CI en synapse")
      (should (equal "Lentitud del CI en synapse" (claude-manager-session-title s)))
      (should (equal "Lentitud del CI en synapse"
                     (claude-manager-naming-effective-name s)))
      (claude-manager-core-test-flush)
      (should (equal "Lentitud del CI en synapse"
                     (nth 1 (claude-manager-core-test-row id))))
      (should (equal "WORKING" (nth 0 (claude-manager-core-test-row id))))
      (should (eq 'working (claude-manager-session-state s))))))

(ert-deftest claude-manager-terminal-title-is-saved-in-the-registry ()
  "T17: after a flush the saved entry carries the cleaned title."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test--emit s "✳ Lentitud del CI en synapse")
      (claude-manager-core-test-flush)
      (should (equal "Lentitud del CI en synapse"
                     (plist-get (claude-manager-core-test-saved-entry id) :title))))))

(ert-deftest claude-manager-spinner-marks-cost-no-save-no-rename-and-no-redraw ()
  "T18: only the mark changes: nothing is written, renamed or redrawn, and the registry was written once overall."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-flush)
      (claude-manager-core-test--counting (saves renames redraws)
        (claude-manager-core-test--emit s "◑ Lentitud del CI en synapse")
        (claude-manager-core-test-flush)
        (should (= 1 saves))
        (let ((renames-after-first renames) (redraws-after-first redraws))
          (should (>= redraws-after-first 1))
          (dolist (title '("◐ Lentitud del CI en synapse" "✳ Lentitud del CI en synapse"
                           "◑ Lentitud del CI en synapse" "◒ Lentitud del CI en synapse"
                           "✳ Lentitud del CI en synapse"))
            (claude-manager-core-test--emit s title))
          (claude-manager-core-test-flush)
          (should (= 1 saves))
          (should (= renames-after-first renames))
          (should (= redraws-after-first redraws))))
      (should (equal "Lentitud del CI en synapse" (claude-manager-session-title s)))
      (should (equal "*claude-manager:proj* Lentitud del CI en synapse"
                     (claude-manager-core-test--bufname s)))
      (should (equal "Lentitud del CI en synapse"
                     (nth 1 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-a-new-terminal-title-never-writes-the-registry-inside-the-handler ()
  "T19: the registry is written by a timer, not while the title is delivered."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (before (claude-manager-core-test-file-signature)))
      (should before)
      (claude-manager-core-test-flush)
      (claude-manager-core-test--counting (saves _renames _redraws)
        (claude-manager-core-test--emit s "✳ Fix parser")
        (should (= 0 saves))
        (should (equal before (claude-manager-core-test-file-signature)))
        (should (equal "Fix parser" (claude-manager-session-title s)))
        (claude-manager-core-test-flush)
        (should (= 1 saves)))
      (should-not (equal before (claude-manager-core-test-file-signature))))))

(ert-deftest claude-manager-an-empty-terminal-title-keeps-the-previous-name ()
  "T20: empty, mark-only and mark-with-space titles change nothing: no save, no rename."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (claude-manager-core-test-flush)
      (claude-manager-core-test--counting (saves renames _redraws)
        (dolist (title '("" "✳ " "✳" "   "))
          (claude-manager-core-test--emit s title))
        (claude-manager-core-test-flush)
        (should (= 0 saves))
        (should (= 0 renames)))
      (should (equal "Fix parser" (claude-manager-session-title s)))
      (should (equal "Fix parser" (claude-manager-naming-effective-name s)))
      (should (equal "*claude-manager:proj* Fix parser"
                     (claude-manager-core-test--bufname s)))
      (should (equal "Fix parser" (nth 1 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-a-terminal-title-never-replaces-the-manual-name-but-is-kept ()
  "T21: with a manual name, name, row and buffer stay; the title is stored and saved."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "diseño-estados")
      (claude-manager-core-test--emit s "✳ Fix parser")
      (claude-manager-core-test--emit s "✳ Otro")
      (claude-manager-core-test-flush)
      (should (equal "diseño-estados" (claude-manager-naming-effective-name s)))
      (should (equal "diseño-estados" (nth 1 (claude-manager-core-test-row id))))
      (should (equal "*claude-manager:proj* diseño-estados"
                     (claude-manager-core-test--bufname s)))
      (should (equal "Otro" (claude-manager-session-title s)))
      (should (equal "Otro" (plist-get (claude-manager-core-test-saved-entry id) :title)))
      (should (equal "diseño-estados"
                     (plist-get (claude-manager-core-test-saved-entry id) :name))))))

(ert-deftest claude-manager-clearing-the-manual-name-falls-back-to-the-title-that-arrived-from-the-terminal ()
  "T23: a title that came while a manual name was set shows once the name is cleared."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "diseño-estados")
      (claude-manager-core-test--emit s "✳ Fix parser")
      (claude-manager-rename id "")
      (claude-manager-core-test-flush)
      (should (equal "Fix parser" (claude-manager-naming-effective-name s)))
      (should (equal "Fix parser" (nth 1 (claude-manager-core-test-row id))))
      (should (equal "*claude-manager:proj* Fix parser"
                     (claude-manager-core-test--bufname s))))))

(ert-deftest claude-manager-clearing-the-manual-name-falls-back-to-the-title-that-arrived-from-the-transcript ()
  "T24: the same through a Stop transcript read while the manual name was set."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "diseño-estados")
      (claude-manager-core-test--stop s claude-manager-core-test-transcript)
      (claude-manager-rename id "")
      (should (equal "Unico titulo" (claude-manager-naming-effective-name s)))
      (should (equal "*claude-manager:proj* Unico titulo"
                     (claude-manager-core-test--bufname s))))))

(ert-deftest claude-manager-the-buffer-follows-the-manual-name-and-then-the-title ()
  "T25: rename sets the buffer name, clearing it returns to the title; same buffer, same process."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "cv-maker"))
           (id (claude-manager-session-id s))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (should (equal "*claude-manager:cv-maker* Fix parser" (buffer-name buf)))
      (claude-manager-rename id "diseño-estados")
      (should (equal "*claude-manager:cv-maker* diseño-estados" (buffer-name buf)))
      (claude-manager-rename id "")
      (should (equal "*claude-manager:cv-maker* Fix parser" (buffer-name buf)))
      (should (eq buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (process-live-p (get-buffer-process buf))))))

(ert-deftest claude-manager-the-buffer-follows-the-title-the-terminal-reports ()
  "T26: the title of the terminal renames the buffer, which stays the same live one."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (should (equal "*claude-manager:proj* Fix parser"
                     (claude-manager-core-test--bufname s)))
      (should (eq buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (should (claude-manager-host-live-p (claude-manager-session-handle s))))))

(ert-deftest claude-manager-two-sessions-with-the-same-title-get-distinct-buffers-without-asking ()
  "T28: both names start with the same prefix, differ, and nothing is asked."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-core-test--never-asking
     (let* ((a (claude-manager-core-test-create "proj"))
            (b (claude-manager-core-test-create "proj")))
       (claude-manager-core-test--emit a "✳ Fix parser")
       (claude-manager-core-test--emit b "✳ Fix parser")
       (let ((name-a (claude-manager-core-test--bufname a))
             (name-b (claude-manager-core-test--bufname b)))
         (should (equal "*claude-manager:proj* Fix parser" name-a))
         (should (string-prefix-p "*claude-manager:proj* Fix parser" name-b))
         (should-not (equal name-a name-b))
         ;; Repeating the title and syncing again does not move the name.
         (claude-manager-core-test--emit b "◑ Fix parser")
         (claude-manager-rename (claude-manager-session-id b) "")
         (claude-manager-core-test-flush)
         (should (equal name-b (claude-manager-core-test--bufname b)))
         (should (equal name-a (claude-manager-core-test--bufname a))))))))

(ert-deftest claude-manager-an-unrelated-buffer-with-the-wanted-name-is-left-alone ()
  "T29: a plain buffer already called like the session wants keeps its name, text and mode."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (plain (generate-new-buffer "*claude-manager:proj* Fix parser")))
      (unwind-protect
          (progn
            (with-current-buffer plain
              (text-mode)
              (insert "mis notas"))
            (claude-manager-core-test--emit s "✳ Fix parser")
            (should (buffer-live-p plain))
            (should (equal "*claude-manager:proj* Fix parser" (buffer-name plain)))
            (with-current-buffer plain
              (should (eq 'text-mode major-mode))
              (should (equal "mis notas" (buffer-string))))
            (let ((name (claude-manager-core-test--bufname s)))
              (should (string-prefix-p "*claude-manager:proj* Fix parser" name))
              (should-not (equal "*claude-manager:proj* Fix parser" name))))
        (kill-buffer plain)))))

(ert-deftest claude-manager-a-buffer-the-user-renamed-is-named-after-the-session-at-the-next-change ()
  "T30: the next new title renames it again, whatever the user called it."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (with-current-buffer buf (rename-buffer "mine"))
      (claude-manager-core-test--emit s "✳ Otro tema")
      (should (equal "*claude-manager:proj* Otro tema" (buffer-name buf)))
      (with-current-buffer buf (rename-buffer "mine"))
      (claude-manager-rename (claude-manager-session-id s) "manual")
      (should (equal "*claude-manager:proj* manual" (buffer-name buf))))))

(ert-deftest claude-manager-repeating-the-same-title-leaves-a-buffer-the-user-renamed ()
  "T30: with no change of name there is no rename, so the user's name stays."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (with-current-buffer buf (rename-buffer "mine"))
      (claude-manager-core-test--emit s "◑ Fix parser")
      (claude-manager-core-test--emit s "✳ Fix parser")
      (claude-manager-core-test-flush)
      (should (equal "mine" (buffer-name buf))))))

(ert-deftest claude-manager-rename-with-a-long-multiline-name-gives-a-one-line-limited-buffer-name ()
  "T31: newlines never reach the buffer name and it stays within the limit."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (name (concat "uno\ndos\n" (make-string 80 ?x)))
           (prefix "*claude-manager:proj* "))
      (claude-manager-rename (claude-manager-session-id s) name)
      (let ((buffer-name (claude-manager-core-test--bufname s)))
        (should (string-prefix-p prefix buffer-name))
        (should-not (string-match-p "[\n\r]" buffer-name))
        (should (<= (length buffer-name) (+ (length prefix) 60)))
        (should (string-prefix-p (concat prefix "uno dos ") buffer-name))))))

(ert-deftest claude-manager-resuming-names-the-buffer-after-the-stored-title-at-once ()
  "T32: before any new title, the resumed buffer already carries the stored one."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id id :claude-session-id "c1a0de00-0000-4000-8000-000000000002"
              :dir dir :title "Fix parser" :tags '("proj") :created 5.0
              :state 'idle)))
      (claude-manager-startup)
      (claude-manager-test-await (claude-manager-resume id))
      (let ((s (claude-manager-session-get id)))
        (should (equal "*claude-manager:proj* Fix parser"
                       (claude-manager-core-test--bufname s)))))))

(ert-deftest claude-manager-resuming-with-a-manual-name-names-the-buffer-after-it ()
  "T33: the manual name wins over the stored title for the resumed buffer."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((dir (claude-manager-core-test-mkdir "proj"))
           (id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id id :claude-session-id "c1a0de00-0000-4000-8000-000000000002"
              :dir dir :name "diseño-estados" :title "Fix parser"
              :tags '("proj") :created 5.0 :state 'idle)))
      (claude-manager-startup)
      (claude-manager-test-await (claude-manager-resume id))
      (should (equal "*claude-manager:proj* diseño-estados"
                     (claude-manager-core-test--bufname
                      (claude-manager-session-get id)))))))

(ert-deftest claude-manager-a-new-session-without-a-name-has-the-bare-buffer-name ()
  "T34: *claude-manager:proj*, with no trailing space."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((s (claude-manager-core-test-create "proj")))
      (should (equal "*claude-manager:proj*" (claude-manager-core-test--bufname s))))))

(ert-deftest claude-manager-a-late-title-for-a-forgotten-session-is-dropped ()
  "T38: after kill and forget, a title from the old handle changes and creates nothing."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (handle (claude-manager-session-handle s)))
      (claude-manager-core-test-die s)
      (claude-manager-forget id)
      (claude-manager-core-test-flush)
      (claude-manager-core-test--counting (saves renames _redraws)
        (claude-manager-host-fake-emit-title handle "✳ Fix parser")
        (claude-manager-core-test-flush)
        (should (= 0 saves))
        (should (= 0 renames)))
      (should-not (claude-manager-session-title s))
      (should-not (claude-manager-session-get id))
      (should-not (claude-manager-core-test--session-buffers "*claude-manager:proj*")))))

(ert-deftest claude-manager-a-late-title-for-a-dead-session-changes-nothing ()
  "T39: a dead (still listed) session ignores a title from its old handle."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (handle (claude-manager-session-handle s)))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (claude-manager-core-test--counting (saves renames _redraws)
        (claude-manager-host-fake-emit-title handle "✳ Fix parser")
        (claude-manager-core-test-flush)
        (should (= 0 saves))
        (should (= 0 renames)))
      (should-not (claude-manager-session-title s))
      (should (equal "proj" (claude-manager-naming-effective-name s)))
      (should-not (plist-get (claude-manager-core-test-saved-entry id) :title))
      (should-not (claude-manager-core-test--session-buffers "*claude-manager:proj*")))))

(ert-deftest claude-manager-a-title-from-the-handle-of-an-earlier-run-is-ignored-after-resume ()
  "T40: after resume only the new handle's titles apply."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (old (claude-manager-session-handle s)))
      (claude-manager-core-test--emit s "✳ Uno")
      (claude-manager-core-test-die s)
      (claude-manager-test-await (claude-manager-resume id))
      (should-not (eq old (claude-manager-session-handle s)))
      (claude-manager-host-fake-emit-title old "✳ Viejo")
      (claude-manager-core-test-flush)
      (should (equal "Uno" (claude-manager-session-title s)))
      (should (equal "*claude-manager:proj* Uno" (claude-manager-core-test--bufname s)))
      (claude-manager-core-test--emit s "✳ Nuevo")
      (should (equal "Nuevo" (claude-manager-session-title s)))
      (should (equal "*claude-manager:proj* Nuevo" (claude-manager-core-test--bufname s))))))

(ert-deftest claude-manager-a-title-after-the-user-killed-the-terminal-buffer-signals-nothing-and-creates-no-buffer ()
  "T41: with the buffer killed, a title right away and another once dead do no harm."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (kill-buffer buf)
      (claude-manager-core-test--emit s "✳ Fix parser")
      (should (claude-manager-core-test-wait-state s 'dead))
      (claude-manager-core-test--emit s "✳ Otro")
      (claude-manager-core-test-flush)
      (should-not (claude-manager-core-test--session-buffers "*claude-manager:proj*"))
      (should-not (buffer-live-p buf)))))

(ert-deftest claude-manager-renaming-a-dead-session-saves-the-name-and-creates-no-buffer ()
  "T42: there is no buffer to rename: no error, no new buffer, and the name is kept."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-rename id "diseño-estados")
      (claude-manager-core-test-flush)
      (should (equal "diseño-estados"
                     (plist-get (claude-manager-core-test-saved-entry id) :name)))
      (should (equal "diseño-estados" (claude-manager-naming-effective-name s)))
      (should-not (claude-manager-core-test--session-buffers "*claude-manager:proj*")))))

;;; Pending background work (show-pending-background-work)

(defmacro claude-manager-core-test-with-working-session (var &rest body)
  "Run BODY with VAR bound to a WORKING session the user is not looking at."
  (declare (indent 1))
  `(let ((claude-manager-events-visible-function (lambda (_s) nil)))
     (claude-manager-core-test-with-session ,var
       (claude-manager-core-test--sized ,var "UserPromptSubmit" nil)
       (should (eq 'working (claude-manager-session-state ,var)))
       ,@body)))

(defun claude-manager-core-test--hook-and-flush (session fixture)
  "Deliver hook FIXTURE for SESSION, then flush."
  (claude-manager-core-test-hook session fixture)
  (claude-manager-core-test-flush 4))

(defun claude-manager-core-test--state-cell (session)
  "Return the State cell of the row of SESSION."
  (nth 0 (claude-manager-core-test-row (claude-manager-session-id session))))

(defun claude-manager-core-test--should-read (session label)
  "Check that the State cell of the row of SESSION reads LABEL."
  (should (equal label (substring-no-properties
                        (claude-manager-core-test--state-cell session)))))

(defun claude-manager-core-test--visit ()
  "Do what a visit does when the user looks at every session."
  (let ((claude-manager-events-visible-function (lambda (_s) t)))
    (claude-manager-events-window-change))
  (claude-manager-core-test-flush 4))

(ert-deftest claude-manager-core-a-turn-with-a-subagent-running-updates-title-and-context ()
  "B10: the row stays WORKING and shows what that turn says."
  :tags '(:integration)
  (let ((claude-manager-context-window-default 200000))
    (claude-manager-core-test-with-working-session s
      (claude-manager-core-test--sized
       s "Stop" 1000000 claude-manager-core-test-usage-transcript
       '(pending_agents . 1) '(pending_tasks . 0))
      (claude-manager-core-test--should-read s "WORKING")
      (claude-manager-core-test--should-show s 5)
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (equal "Titulo con uso"
                     (substring-no-properties
                      (nth 1 (claude-manager-core-test-row
                              (claude-manager-session-id s)))))))))

(ert-deftest claude-manager-core-a-turn-with-a-command-running-shows-the-mark-and-its-tooltip ()
  "B15."
  :tags '(:integration)
  (claude-manager-core-test-with-working-session s
    (claude-manager-core-test--hook-and-flush s "stop-with-shell")
    (claude-manager-core-test--should-read s "DONE +1")
    (should (equal (concat "Finished its turn and waits for your next instruction\n"
                           "1 background task is still running")
                   (get-text-property
                    0 'help-echo (claude-manager-core-test--state-cell s))))))

(ert-deftest claude-manager-core-looking-at-a-session-keeps-the-mark ()
  "B16: a visit gives IDLE +1."
  :tags '(:integration)
  (claude-manager-core-test-with-working-session s
    (claude-manager-core-test--hook-and-flush s "stop-with-shell")
    (claude-manager-core-test--should-read s "DONE +1")
    (claude-manager-core-test--visit)
    (claude-manager-core-test--should-read s "IDLE +1")))

(ert-deftest claude-manager-core-a-turn-ending-in-view-with-a-command-running-is-idle-with-the-mark ()
  "B16: at once."
  :tags '(:integration)
  (claude-manager-core-test-with-working-session s
    (let ((claude-manager-events-visible-function (lambda (_s) t)))
      (claude-manager-core-test--hook-and-flush s "stop-with-shell"))
    (claude-manager-core-test--should-read s "IDLE +1")))

(ert-deftest claude-manager-core-the-mark-goes-away-with-the-turn-after-the-command-ends ()
  "B17."
  :tags '(:integration)
  (claude-manager-core-test-with-working-session s
    (claude-manager-core-test--hook-and-flush s "stop-with-shell")
    (claude-manager-core-test--should-read s "DONE +1")
    (claude-manager-core-test--sized s "UserPromptSubmit" nil)
    (claude-manager-core-test--should-read s "WORKING")
    (claude-manager-core-test--hook-and-flush s "stop")
    (claude-manager-core-test--should-read s "DONE")))

(ert-deftest claude-manager-core-a-turn-with-a-subagent-and-a-command-is-working-without-a-number ()
  "B20."
  :tags '(:integration)
  (claude-manager-core-test-with-working-session s
    (claude-manager-core-test--sized
     s "Stop" nil nil '(pending_agents . 1) '(pending_tasks . 1))
    (claude-manager-core-test--should-read s "WORKING")))

(ert-deftest claude-manager-core-what-is-pending-shows-once-the-waiting-subagent-ends ()
  "B28: behind the dialog of a subagent the turn ends; its end reveals it."
  :tags '(:integration)
  (pcase-dolist (`(,agents ,tasks ,label) '((1 0 "WORKING")
                                            (0 0 "DONE")
                                            (0 1 "DONE +1")))
    (ert-info ((format "agents %d, tasks %d" agents tasks))
      (claude-manager-core-test-with-working-session s
        (claude-manager-core-test--sized
         s "PermissionRequest" nil nil '(agent_id . "a1"))
        (claude-manager-core-test--sized
         s "Stop" nil nil
         (cons 'pending_agents agents) (cons 'pending_tasks tasks))
        (claude-manager-core-test--should-read s "PERMISSION")
        (claude-manager-core-test--sized
         s "SubagentStop" nil nil '(agent_id . "a1"))
        (claude-manager-core-test--should-read s label)))))

;;; claude-manager-core-test.el ends here

;;; descriptive-session-names: handler robustness and transcript cleaning

(defun claude-manager-core-test--title-transcript (title)
  "Write a transcript holding one `ai-title' TITLE; return its path."
  (claude-manager-test-write-transcript
   (expand-file-name (format "title-%d.jsonl" (random 1000000))
                     claude-manager-test-root)
   (claude-manager-test-title-line title)))

(ert-deftest claude-manager-a-failing-buffer-rename-does-not-escape-the-title-handler-and-warns ()
  "F1a: an error while applying a title never reaches the terminal's process filter."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (handle (claude-manager-session-handle s))
           (warnings nil))
      (advice-add 'rename-buffer :before
                  (lambda (&rest _) (error "Rename exploded"))
                  '((name . cm-test-failing-rename)))
      (unwind-protect
          (cl-letf (((symbol-function 'display-warning)
                     (lambda (type &rest args) (push (cons type args) warnings))))
            (should (condition-case err
                        (progn (claude-manager-host-fake-emit-title handle "✳ Fix parser")
                               t)
                      (error (ert-fail (format "escaped: %S" err)))))
            (claude-manager-core-test-flush))
        (advice-remove 'rename-buffer 'cm-test-failing-rename))
      (should (cl-some (lambda (w)
                         (let ((type (car w)))
                           (or (eq type 'claude-manager)
                               (and (consp type) (eq (car type) 'claude-manager)))))
                       warnings)))))

(ert-deftest claude-manager-titles-keep-applying-after-the-handler-hit-an-error ()
  "F1b: once the failure is gone, the next title is applied and renames the buffer."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (handle (claude-manager-session-handle s)))
      (advice-add 'rename-buffer :before
                  (lambda (&rest _) (error "Rename exploded"))
                  '((name . cm-test-failing-rename)))
      (unwind-protect
          (cl-letf (((symbol-function 'display-warning) #'ignore))
            (ignore-errors
              (claude-manager-host-fake-emit-title handle "✳ Primero")))
        (advice-remove 'rename-buffer 'cm-test-failing-rename))
      (claude-manager-core-test--emit s "✳ Segundo")
      (claude-manager-core-test-flush)
      (should (equal "Segundo" (claude-manager-session-title s)))
      (should (equal "*claude-manager:proj* Segundo"
                     (claude-manager-core-test--bufname s))))))

(ert-deftest claude-manager-transcript-title-is-cleaned-of-control-and-bidi-characters ()
  "F2a: a Stop stores the transcript title without control or bidi characters."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (path (claude-manager-core-test--title-transcript
                  (concat "Fix" (string #x202e) " parser" (string ?\e)))))
      (claude-manager-core-test--stop s path)
      (should (equal "Fix parser" (claude-manager-session-title s))))))

(ert-deftest claude-manager-transcript-title-equal-to-the-cleaned-terminal-title-changes-nothing ()
  "F2b: no save and no rename when the transcript only repeats the applied title."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (path (claude-manager-core-test--title-transcript "Fix parser")))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (claude-manager-core-test-flush)
      (claude-manager-core-test--counting (saves renames _redraws)
        (claude-manager-core-test--stop s path)
        (should (= 0 saves))
        (should (= 0 renames)))
      (should (equal "Fix parser" (claude-manager-session-title s))))))

(ert-deftest claude-manager-transcript-title-that-cleans-to-nothing-keeps-the-previous-title ()
  "F2c: a title made only of control characters does not erase the current one."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (path (claude-manager-core-test--title-transcript
                  (concat (string 1 2 #x202e ?\e)))))
      (claude-manager-core-test--emit s "✳ Fix parser")
      (claude-manager-core-test-flush)
      (claude-manager-core-test--stop s path)
      (should (equal "Fix parser" (claude-manager-session-title s))))))

;;; Wheel scroll speed (session-scroll-speed T4, T6)

(defvar claude-manager-scroll-speed)

(defun claude-manager-core-test--settings (args)
  "The parsed --settings JSON found in the launch ARGS."
  (json-parse-string (cadr (member "--settings" args))
                     :object-type 'alist :array-type 'list))

(defun claude-manager-core-test--speed (args)
  "The scroll speed in the --settings JSON of the launch ARGS, or nil."
  (alist-get 'CLAUDE_CODE_SCROLL_SPEED
             (alist-get 'env (claude-manager-core-test--settings args))))

(ert-deftest claude-manager-create-and-resume-pass-the-scroll-speed-current-at-each-launch ()
  "T4: create passes the value of then; resume passes the value changed since."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((claude-manager-scroll-speed 3)
           (s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (setq claude-manager-scroll-speed 5)
      (claude-manager-test-launched (claude-manager-resume id))
      (let ((starts (claude-manager-core-test--starts)))
        (should (= 2 (length starts)))
        (should (equal "3" (claude-manager-core-test--speed
                            (plist-get (nth 0 starts) :args))))
        (should (equal "5" (claude-manager-core-test--speed
                            (plist-get (nth 1 starts) :args))))
        (should (member "--resume" (plist-get (nth 1 starts) :args)))))))

(ert-deftest claude-manager-create-launches-without-a-scroll-speed-when-the-value-is-invalid ()
  "T6: an invalid value does not stop the launch; hooks are passed, env is not."
  :tags '(:integration)
  (claude-manager-core-test-with
    ;; Positive control: a valid value reaches the launch.
    (let ((claude-manager-scroll-speed 5))
      (claude-manager-core-test-create "valid"))
    (should (equal "5" (claude-manager-core-test--speed
                        (plist-get (car (claude-manager-core-test--starts))
                                   :args))))
    (let* ((claude-manager-scroll-speed "3")
           (s (claude-manager-core-test-create "invalid"))
           (starts (claude-manager-core-test--starts))
           (parsed (claude-manager-core-test--settings
                    (plist-get (nth 1 starts) :args))))
      (should (= 2 (length starts)))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (alist-get 'hooks parsed))
      (should-not (assq 'env parsed)))))
