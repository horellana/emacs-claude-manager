;;; claude-manager-hook-script-test-helper.el --- Server and script helpers for hook tests  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Helpers for claude-manager-hook-script-test.el: a raw listener on a Unix
;; socket that records what the script sends, and a runner for
;; bin/claude-manager-hook.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defconst claude-manager-hook-test-script
  (expand-file-name "bin/claude-manager-hook"
                    (file-name-directory
                     (directory-file-name claude-manager-test-dir)))
  "Absolute path of the hook script under test.")

(defconst claude-manager-hook-test-id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
  "A valid Emacs session id (UUID).")

(defvar claude-manager-hook-test-lines nil
  "Lines (unibyte, with their trailing newline) the recorder received, oldest first.")

(defvar claude-manager-hook-test--clients nil
  "Connections the recorder accepted and has not closed.")

(defun claude-manager-hook-test--bytes (string)
  "Return STRING as unibyte UTF-8."
  (if (multibyte-string-p string) (encode-coding-string string 'utf-8) string))

(defun claude-manager-hook-test--record (proc string)
  "Filter of the recorder: accumulate STRING for PROC; at the first newline
record the line and close the connection."
  (let ((acc (concat (or (process-get proc 'cm-acc) "") string)))
    (if-let* ((nl (string-search "\n" acc)))
        (progn
          (setq claude-manager-hook-test-lines
                (append claude-manager-hook-test-lines
                        (list (substring acc 0 (1+ nl)))))
          (process-put proc 'cm-acc nil)
          (delete-process proc))
      (process-put proc 'cm-acc acc))))

(defun claude-manager-hook-test--start-recorder (socket)
  "Listen on the Unix SOCKET; return the listener process."
  (setq claude-manager-hook-test--clients nil)
  (make-network-process
   :name "cm-recorder" :server t :family 'local :service socket :noquery t
   :coding 'no-conversion :filter #'claude-manager-hook-test--record
   :sentinel #'ignore
   :log (lambda (_server client _msg)
          (set-process-coding-system client 'no-conversion 'no-conversion)
          (set-process-query-on-exit-flag client nil)
          (push client claude-manager-hook-test--clients))))

(defun claude-manager-hook-test--stop-recorder (listener)
  "Close LISTENER and every connection it accepted."
  (dolist (c claude-manager-hook-test--clients) (ignore-errors (delete-process c)))
  (ignore-errors (delete-process listener)))

(defmacro claude-manager-hook-test-with-recorder (socket-var &rest body)
  "Run BODY with a raw listener on a short socket path bound to SOCKET-VAR.
The listener records the bytes of each connection up to and including the
first newline in `claude-manager-hook-test-lines' (oldest first) and then
closes that connection.  Must run inside `claude-manager-test-with-env'."
  (declare (indent 1))
  (let ((listener (make-symbol "listener")))
    `(let* ((claude-manager-hook-test-lines nil)
            (,socket-var (expand-file-name
                          "rec" (claude-manager-test-make-socket-dir)))
            (,listener (claude-manager-hook-test--start-recorder ,socket-var)))
       (unwind-protect (progn ,@body)
         (claude-manager-hook-test--stop-recorder ,listener)))))

(defun claude-manager-hook-test-wait-lines (&optional n timeout)
  "Wait (bounded by TIMEOUT, default 5 s) for N (default 1) recorded lines.
Return the list of lines."
  (claude-manager-test-wait-until
   (lambda () (>= (length claude-manager-hook-test-lines) (or n 1)))
   timeout)
  claude-manager-hook-test-lines)

(defun claude-manager-hook-test-line-text (line)
  "Return the recorded unibyte LINE decoded as UTF-8 text."
  (decode-coding-string line 'utf-8))

(defun claude-manager-hook-test-line-json (line)
  "Parse the recorded LINE as a JSON object with symbol keys."
  (json-parse-string (claude-manager-hook-test-line-text line)
                     :object-type 'alist :null-object :null))

(defun claude-manager-hook-test-programs ()
  "Return the real (JQ TIMEOUT NC) paths, as `executable-find' gives them."
  (mapcar (lambda (n) (or (executable-find n) (error "Test setup: no %s" n)))
          '("jq" "timeout" "nc")))

(defun claude-manager-hook-test-run (program args stdin &optional env)
  "Run PROGRAM with ARGS feeding STDIN, synchronously (Emacs cannot serve meanwhile).
ENV is a list of VAR=VALUE strings put in front of `process-environment'.
Return (:code N :out S :err S :elapsed SECONDS)."
  (let* ((in (make-temp-file (expand-file-name "in-" claude-manager-test-root)))
         (errf (make-temp-file (expand-file-name "err-" claude-manager-test-root)))
         (out (generate-new-buffer " *hook-out*"))
         (process-environment (append env process-environment))
         (start (float-time))
         code)
    (let ((coding-system-for-write 'no-conversion))
      (write-region (claude-manager-hook-test--bytes stdin) nil in nil 'silent))
    (unwind-protect
        (progn
          (setq code (apply #'call-process program in (list out errf) nil args))
          (list :code code
                :out (with-current-buffer out (buffer-string))
                :err (with-temp-buffer
                       (insert-file-contents-literally errf) (buffer-string))
                :elapsed (- (float-time) start)))
      (kill-buffer out))))

(defun claude-manager-hook-test-run-script (id socket stdin &optional env programs)
  "Run the hook script as ID SOCKET JQ TIMEOUT NC feeding STDIN.
PROGRAMS (JQ TIMEOUT NC) defaults to the real ones."
  (claude-manager-hook-test-run
   claude-manager-hook-test-script
   (append (list id socket) (or programs (claude-manager-hook-test-programs)))
   stdin env))

(defun claude-manager-hook-test-should-be-silent (result)
  "Assert RESULT (from `-run') is exit 0, no output, within 1 s."
  (should (eql 0 (plist-get result :code)))
  (should (equal "" (plist-get result :out)))
  (should (equal "" (plist-get result :err)))
  (should (< (plist-get result :elapsed) 1.0)))

(defconst claude-manager-hook-test--kept
  '("hook_event_name" "session_id" "notification_type" "reason" "transcript_path"
    "tool_name" "agent_id"))

(defun claude-manager-hook-test-slim (json)
  "Parse JSON text; return a sorted alist of the kept, non-null fields.
A numeric context_window.context_window_size is included flat, and so are the
counts of a `background_tasks' list."
  (let* ((al (json-parse-string json :object-type 'alist :null-object :null))
         (window (alist-get 'context_window al))
         (size (and (consp window) (alist-get 'context_window_size window))))
    (sort (append
           (cl-remove-if (lambda (kv)
                           (or (eq (cdr kv) :null)
                               (not (member (symbol-name (car kv))
                                            claude-manager-hook-test--kept))))
                         al)
           (and (numberp size) `((context_window_size . ,size)))
           (claude-manager-test-pending-counts al))
          (lambda (a b) (string< (symbol-name (car a)) (symbol-name (car b)))))))

(defun claude-manager-hook-test-read-fixture-bytes (name)
  "Return the raw bytes of fixture file NAME (with extension)."
  (with-temp-buffer
    (insert-file-contents-literally
     (expand-file-name name claude-manager-test-fixtures-dir))
    (buffer-string)))

(defun claude-manager-hook-test-stale-socket (path)
  "Leave a socket file at PATH that nothing listens on."
  (let ((p (make-network-process :name "stale" :server t :family 'local
                                 :service path :noquery t)))
    (delete-process p)
    (should (file-exists-p path))))

;;; Job directories of background sessions (CLAUDE_JOB_DIR)

(defconst claude-manager-hook-test-job-state
  (concat "{\"sessionId\":\"22222222-3333-4444-8555-666666666666\","
          "\"resumeSessionId\":\"22222222-3333-4444-8555-666666666666\","
          "\"daemonShort\":\"22222222\",\"template\":\"bg\"}")
  "A `state.json' of a background session that is not a fork.")

(defconst claude-manager-hook-test-fork-state
  (concat (substring claude-manager-hook-test-job-state 0 -1)
          ",\"forkParentSessionId\":\"11111111-2222-4333-8444-555555555555\"}")
  "A `state.json' of a fork.")

(defconst claude-manager-hook-test-agent-state
  (concat "{\"sessionId\":\"44444444-5555-4666-8777-888888888888\","
          "\"resumeSessionId\":\"44444444-5555-4666-8777-888888888888\","
          "\"daemonShort\":\"44444444\",\"template\":\"claude\"}")
  "A `state.json' of an agent launched from the agent view.")

(defconst claude-manager-hook-test-returned-state
  (concat (substring claude-manager-hook-test-job-state 0 -1)
          ",\"interactiveLineage\":true}")
  "A `state.json' of a session back from the agent view.")

(defun claude-manager-hook-test-job-dir (name &optional state)
  "Make the job directory NAME under the test root and return its path.
STATE is the text of its `state.json'; with nil the directory has none."
  (let ((dir (expand-file-name name claude-manager-test-root)))
    (make-directory dir t)
    (when state
      (write-region state nil (expand-file-name "state.json" dir) nil 'silent))
    dir))

(provide 'claude-manager-hook-script-test-helper)
;;; claude-manager-hook-script-test-helper.el ends here
