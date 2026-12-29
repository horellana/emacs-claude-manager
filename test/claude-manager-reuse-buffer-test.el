;;; claude-manager-reuse-buffer-test.el --- One terminal buffer per session  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; reuse-terminal-buffer, the local sessions (plan T22-T30), on the eat backend
;; with test/bin/term-stub as `claude': resuming uses the buffer of the dead
;; session, forgetting kills it and RET shows it.  A buffer the user put to
;; another use is no longer the session's.  `claude agents' is the stub of
;; test/bin/claude-agents-stub where a resume has to pause.
;;
;; Every test is :integration (real subprocesses).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-commands nil t)

;;; Helpers

(defmacro claude-manager-reuse-buffer-test-with-agents (&rest body)
  "Run BODY on eat with the agents stub as the local `claude'."
  (declare (indent 0))
  `(claude-manager-core-test-with-eat
     (claude-manager-test-with-agents-stub
       (unwind-protect (progn ,@body)
         (claude-manager-remote-test--cleanup (getenv "HOME"))))))

(defmacro claude-manager-reuse-buffer-test-confirming (answer &rest body)
  "Run BODY with every yes-or-no question answered by ANSWER."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'claude-manager--confirm) (lambda (_) ,answer))
             ((symbol-function 'y-or-n-p) (lambda (&rest _) ,answer)))
     ,@body))

(defun claude-manager-reuse-buffer-test--session-buffers ()
  "The buffers named like a session."
  (cl-remove-if-not
   (lambda (b) (string-prefix-p "*claude-manager:" (buffer-name b)))
   (buffer-list)))

(defun claude-manager-reuse-buffer-test--dead (&optional name)
  "Create a session in NAME, print its conversation and let it end.
Return (SESSION . BUFFER)."
  (let* ((s (claude-manager-core-test-create (or name "proj")))
         (buffer (claude-manager-core-test-buffer s)))
    (claude-manager-core-test-print s "OLD-CONVERSATION\r\n")
    (claude-manager-core-test-end s)
    (claude-manager-core-test-flush)
    (should (buffer-live-p buffer))
    (cons s buffer)))

(defun claude-manager-reuse-buffer-test--resume (session)
  "Resume SESSION, which must end `ok'; return its new terminal buffer."
  (claude-manager-test-launched
    (claude-manager-resume (claude-manager-session-id session)))
  (claude-manager-core-test-buffer session))

(defun claude-manager-reuse-buffer-test--state (buffer)
  "What must not change in BUFFER."
  (list (claude-manager-core-test-text buffer)
        (buffer-local-value 'major-mode buffer)
        (buffer-name buffer)
        (let ((p (get-buffer-process buffer)))
          (and p (process-live-p p) p))))

(defun claude-manager-reuse-buffer-test--repurpose (buffer use)
  "Put BUFFER, a dead terminal, to another USE: `text-mode' or `program'."
  (with-current-buffer buffer
    (pcase use
      ('text-mode
       (let ((inhibit-read-only t))
         (text-mode)
         (goto-char (point-max))
         (insert "a note of the user")))
      ('program
       (make-process :name "cm-cat" :buffer buffer :command '("cat"))))))

;;; T22 one buffer, named after the session

(ert-deftest claude-manager-resuming-a-session-keeps-one-buffer-named-after-it ()
  "T22: resumed again and again, also after renaming the buffer or the session."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (buffer (claude-manager-core-test-buffer s))
           (titled "*claude-manager:proj* Fix parser"))
      (unwind-protect
          (progn
            (claude-manager-core-test-print s "\e]0;Fix parser\a")
            (should (equal titled (buffer-name buffer)))
            (dotimes (round 2)
              (ert-info ((format "resume %d" (1+ round)))
                (claude-manager-core-test-end s)
                (should (eq buffer (claude-manager-reuse-buffer-test--resume s)))
                (should (equal (list buffer)
                               (claude-manager-reuse-buffer-test--session-buffers)))
                (should (equal titled (buffer-name buffer)))))
            ;; The user renamed the buffer.
            (claude-manager-core-test-end s)
            (with-current-buffer buffer (rename-buffer "mine"))
            (should (eq buffer (claude-manager-reuse-buffer-test--resume s)))
            (should (equal titled (buffer-name buffer)))
            ;; The session is renamed while dead.
            (claude-manager-core-test-end s)
            (claude-manager-rename id "api")
            (should (equal titled (buffer-name buffer)))
            (should (eq buffer (claude-manager-reuse-buffer-test--resume s)))
            (should (equal "*claude-manager:proj* api" (buffer-name buffer)))
            (should (equal (list buffer)
                           (claude-manager-reuse-buffer-test--session-buffers))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

;;; T23 no buffer to reuse

(ert-deftest claude-manager-resuming-without-a-reusable-buffer-opens-a-new-one ()
  "T23: the dead buffer was killed, or holds a note of the user in another mode."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (dolist (case '(killed text-mode))
      (ert-info ((format "dead buffer: %s" case))
        (pcase-let ((`(,s . ,buffer)
                     (claude-manager-reuse-buffer-test--dead (symbol-name case))))
          (if (eq case 'killed)
              (kill-buffer buffer)
            (claude-manager-reuse-buffer-test--repurpose buffer 'text-mode))
          (let* ((before (and (buffer-live-p buffer)
                              (claude-manager-reuse-buffer-test--state buffer)))
                 (new (claude-manager-reuse-buffer-test--resume s)))
            (should-not (eq buffer new))
            (should (process-live-p (get-buffer-process new)))
            (when before
              (should (buffer-live-p buffer))
              (should (equal before
                             (claude-manager-reuse-buffer-test--state buffer))))))))))

;;; T24 the dead buffer until Claude Code is started

(defun claude-manager-reuse-buffer-test--seed-background ()
  "Make a dead session whose conversation runs in background.
Return (SESSION . BUFFER)."
  (let* ((s (claude-manager-core-test-create "proj"))
         (buffer (claude-manager-core-test-buffer s)))
    (setf (claude-manager-session-claude-session-id s)
          claude-manager-test-bg-claude-id)
    (claude-manager-core-test-print s "OLD-CONVERSATION\r\n")
    (claude-manager-core-test-end s)
    (claude-manager-core-test-flush)
    (claude-manager-test-agents-install (getenv "HOME") "background-pretty")
    (cons s buffer)))

(defun claude-manager-reuse-buffer-test--pause (id)
  "Start a resume of ID and wait until it pauses in CONFIRM; return the handle."
  (let ((h (claude-manager-test-start (claude-manager-resume id))))
    (should (claude-manager-test-wait-until
             (lambda () (eq 'confirm (claude-manager-operation-step id))) 10))
    h))

(defun claude-manager-reuse-buffer-test--should-resume-in (session buffer)
  "Resume SESSION with nothing in background; it must take over BUFFER."
  (ignore-errors (delete-file (expand-file-name "agents.json" (getenv "HOME"))))
  (should (eq buffer (claude-manager-reuse-buffer-test--resume session)))
  (should-not (string-search "OLD-CONVERSATION"
                             (claude-manager-core-test-text buffer))))

(ert-deftest claude-manager-the-dead-buffer-is-intact-while-a-resume-asks-and-when-it-is-declined ()
  "T24: unchanged in CONFIRM, after a no and after k; replaced only once a resume starts."
  :tags '(:integration)
  (claude-manager-reuse-buffer-test-with-agents
    (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--seed-background))
                 (id (claude-manager-session-id s))
                 (before (claude-manager-core-test-text buffer))
                 (intact (lambda ()
                           (should (buffer-live-p buffer))
                           (should (equal before
                                          (claude-manager-core-test-text buffer))))))
      (should (string-search "OLD-CONVERSATION" before))
      (should (string-search "\nProcess " before))
      (let ((h (claude-manager-reuse-buffer-test--pause id)))
        (funcall intact)
        (claude-manager-reuse-buffer-test-confirming nil
          (claude-manager-core-test-command-on-row
           id #'claude-manager-resume-session))
        (claude-manager-test-await-handle h)
        (should (eq 'declined (car (car (plist-get h :calls))))))
      (funcall intact)
      (let ((h (claude-manager-reuse-buffer-test--pause id)))
        (claude-manager-core-test-command-on-row id #'claude-manager-kill-session)
        (claude-manager-test-await-handle h)
        (should (eq 'declined (car (car (plist-get h :calls))))))
      (claude-manager-test-settle 0.2)
      (funcall intact)
      (claude-manager-reuse-buffer-test--should-resume-in s buffer))))

(ert-deftest claude-manager-the-dead-buffer-is-intact-after-a-resume-cancelled-or-failed-before-the-start ()
  "T24: unchanged after k during RESUMING and after an unusable nc; then reused."
  :tags '(:integration)
  (claude-manager-reuse-buffer-test-with-agents
    (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--seed-background))
                 (id (claude-manager-session-id s))
                 (before (claude-manager-core-test-text buffer))
                 (intact (lambda ()
                           (should (buffer-live-p buffer))
                           (should (equal before
                                          (claude-manager-core-test-text buffer))))))
      (claude-manager-test-agents-flag (getenv "HOME") "agents-delay" "1")
      (let ((h (claude-manager-test-start (claude-manager-resume id))))
        (should (eq 'resuming (claude-manager-operation-step id)))
        (funcall intact)
        (claude-manager-core-test-command-on-row id #'claude-manager-kill-session)
        (claude-manager-test-await-handle h)
        (should (eq 'cancelled (car (car (plist-get h :calls))))))
      (claude-manager-test-settle 0.2)
      (funcall intact)
      (delete-file (expand-file-name "agents-delay" (getenv "HOME")))
      (claude-manager-test-with-fake-nc (fake 'no-unix)
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-test-await-handle h)
          (should (eq 'error (car (car (plist-get h :calls)))))))
      (funcall intact)
      (claude-manager-reuse-buffer-test--should-resume-in s buffer))))

(ert-deftest claude-manager-ret-on-a-paused-resume-shows-the-dead-buffer-and-keeps-waiting ()
  "T24: the user looks at the previous run before answering."
  :tags '(:integration)
  (claude-manager-reuse-buffer-test-with-agents
    (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--seed-background))
                 (id (claude-manager-session-id s))
                 (before (claude-manager-core-test-text buffer)))
      (claude-manager-reuse-buffer-test--pause id)
      (claude-manager-core-test-command-on-row id #'claude-manager-visit)
      (should (eq buffer (window-buffer (selected-window))))
      (should (equal before (claude-manager-core-test-text buffer)))
      (should (eq 'confirm (claude-manager-operation-step id))))))

;;; T25 the process cannot be started

(ert-deftest claude-manager-a-resume-that-cannot-start-reports-it-and-keeps-the-buffer ()
  "T25: `make-process' signals for the terminal: error, DEAD, and the next resume uses the buffer."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--dead))
                 (id (claude-manager-session-id s))
                 (refused 0)
                 (refuse (lambda (make &rest args)
                           (if (equal "/usr/bin/env"
                                      (car (plist-get args :command)))
                               (progn (cl-incf refused)
                                      (error "No more processes"))
                             (apply make args)))))
      (unwind-protect
          (progn
            (advice-add 'make-process :around refuse)
            (pcase-let ((`(,status ,_ ,err)
                         (claude-manager-test-await (claude-manager-resume id))))
              (should (= 1 refused))
              (should (eq 'error status))
              (should (string-prefix-p "Cannot start claude: " err))))
        (advice-remove 'make-process refuse))
      (should (eq 'dead (claude-manager-session-state s)))
      (should (buffer-live-p buffer))
      ;; What it holds now is not specified.
      (should (eq buffer (claude-manager-reuse-buffer-test--resume s)))
      (should (process-live-p (get-buffer-process buffer))))))

;;; T26 the old handle

(ert-deftest claude-manager-the-old-handle-cannot-end-the-resumed-session ()
  "T26: killing the handle of the previous run changes nothing in the resumed session."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (pcase-let* ((`(,s . ,_) (claude-manager-reuse-buffer-test--dead))
                 (old (claude-manager-session-handle s))
                 (buffer (claude-manager-reuse-buffer-test--resume s)))
      (claude-manager-host-kill old)
      (claude-manager-test-settle 0.3)
      (claude-manager-core-test-flush)
      (should-not (eq 'dead (claude-manager-session-state s)))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (buffer-live-p buffer))
      (should (process-live-p (get-buffer-process buffer))))))

;;; T27, T28 forget

(defun claude-manager-reuse-buffer-test--forget (id)
  "Press x on the row of ID."
  (claude-manager-core-test-command-on-row id #'claude-manager-forget-session))

(defun claude-manager-reuse-buffer-test--should-be-forgotten (id)
  "Check that session ID is neither in the table nor in the file."
  (should-not (claude-manager-session-get id))
  (should-not (claude-manager-core-test-saved-entry id)))

(ert-deftest claude-manager-forgetting-a-dead-session-kills-its-buffer ()
  "T27: a no keeps session and buffer; a yes removes both, and no other buffer."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--dead))
                 (`(,other . ,other-buffer)
                  (claude-manager-reuse-buffer-test--dead "other"))
                 (id (claude-manager-session-id s)))
      (claude-manager-reuse-buffer-test-confirming nil
        (claude-manager-reuse-buffer-test--forget id))
      (should (claude-manager-session-get id))
      (should (buffer-live-p buffer))
      (claude-manager-reuse-buffer-test-confirming t
        (claude-manager-reuse-buffer-test--forget id))
      (claude-manager-reuse-buffer-test--should-be-forgotten id)
      (should-not (buffer-live-p buffer))
      (should (buffer-live-p other-buffer))
      (should (claude-manager-session-get (claude-manager-session-id other))))))

(ert-deftest claude-manager-forgetting-a-dead-session-leaves-a-buffer-put-to-another-use ()
  "T27: the session is deleted; a buffer in another mode or running another program is not touched."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (dolist (use '(text-mode program))
      (ert-info ((format "other use: %s" use))
        (pcase-let* ((`(,s . ,buffer)
                      (claude-manager-reuse-buffer-test--dead (symbol-name use)))
                     (id (claude-manager-session-id s)))
          (claude-manager-reuse-buffer-test--repurpose buffer use)
          (let ((before (claude-manager-reuse-buffer-test--state buffer)))
            (claude-manager-reuse-buffer-test-confirming t
              (claude-manager-reuse-buffer-test--forget id))
            (claude-manager-reuse-buffer-test--should-be-forgotten id)
            (should (buffer-live-p buffer))
            (should (equal before
                           (claude-manager-reuse-buffer-test--state buffer))))
          (kill-buffer buffer))))))

(ert-deftest claude-manager-forgetting-a-dead-session-without-a-buffer-works ()
  "T28: its buffer was killed, or it was loaded from the registry and never had one."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (let ((loaded (claude-manager-uuid)))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id loaded :claude-session-id loaded
              :dir (claude-manager-core-test-mkdir "loaded")
              :created 1.0 :state 'idle)))
      (claude-manager-startup)
      (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--dead))
                   (id (claude-manager-session-id s)))
        (kill-buffer buffer)
        (should-not (claude-manager-session-handle
                     (claude-manager-session-get loaded)))
        (dolist (each (list id loaded))
          (claude-manager-reuse-buffer-test-confirming t
            (claude-manager-reuse-buffer-test--forget each))
          (claude-manager-reuse-buffer-test--should-be-forgotten each))))))

;;; T29, T30 opening a dead row

(ert-deftest claude-manager-opening-a-dead-row-shows-its-buffer-without-resuming ()
  "T29: RET shows the dead terminal as it was and starts nothing."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (pcase-let* ((`(,s . ,buffer) (claude-manager-reuse-buffer-test--dead))
                 (id (claude-manager-session-id s))
                 (handle (claude-manager-session-handle s))
                 (before (claude-manager-core-test-text buffer))
                 (processes (process-list)))
      (claude-manager-core-test-command-on-row id #'claude-manager-visit)
      (should (eq buffer (window-buffer (selected-window))))
      (should (equal before (claude-manager-core-test-text buffer)))
      (should (eq 'dead (claude-manager-session-state s)))
      (should (eq handle (claude-manager-session-handle s)))
      (should-not (claude-manager-operation-get id))
      (should-not (cl-set-difference (process-list) processes)))))

(ert-deftest claude-manager-opening-a-dead-row-whose-buffer-has-another-use-says-how-to-resume ()
  "T30: the buffer is not the session's any more: the same message as without one."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (dolist (use '(text-mode program))
      (ert-info ((format "other use: %s" use))
        (pcase-let* ((`(,s . ,buffer)
                      (claude-manager-reuse-buffer-test--dead (symbol-name use)))
                     (id (claude-manager-session-id s)))
          (claude-manager-reuse-buffer-test--repurpose buffer use)
          (claude-manager-panel-open)
          (let* ((shown (window-buffer (selected-window)))
                 (processes (process-list))
                 (err (should-error (claude-manager-core-test-command-on-row
                                     id #'claude-manager-visit)
                                    :type 'user-error))
                 (case-fold-search nil))
            (should (string-match-p "dead" (error-message-string err)))
            (should (string-match-p "\\_<R\\_>" (error-message-string err)))
            (should (eq shown (window-buffer (selected-window))))
            (should-not (cl-set-difference (process-list) processes))
            (should-not (claude-manager-operation-get id)))
          (kill-buffer buffer))))))

(provide 'claude-manager-reuse-buffer-test)
;;; claude-manager-reuse-buffer-test.el ends here
