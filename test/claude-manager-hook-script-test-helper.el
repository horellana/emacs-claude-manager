;;; claude-manager-hook-script-test-helper.el --- Server and script helpers for hook tests  -*- lexical-binding: t; -*-

;; Helpers shared by claude-manager-hook-script-test.el and
;; claude-manager-hooks-test.el: a real Emacs server, a capturing receiver and
;; a runner for bin/claude-manager-hook.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'server)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defconst claude-manager-hook-test-script
  (expand-file-name "bin/claude-manager-hook"
                    (file-name-directory
                     (directory-file-name claude-manager-test-dir)))
  "Absolute path of the hook script under test.")

(defconst claude-manager-hook-test-id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
  "A valid Emacs session id (UUID).")

(defvar claude-manager-hook-test-captured nil
  "List of (EMACS-ID . DECODED-JSON) received, newest first.")

(defun claude-manager-hook-test--bytes (string)
  "Return STRING as unibyte UTF-8."
  (if (multibyte-string-p string) (encode-coding-string string 'utf-8) string))

(defmacro claude-manager-hook-test-with-server (socket-var &rest body)
  "Run BODY with a server of this Emacs on a short socket path bound to SOCKET-VAR.
Must run inside `claude-manager-test-with-env'."
  (declare (indent 1))
  `(let* ((server-socket-dir (claude-manager-test-make-socket-dir))
          (server-name "cmht")
          (server-use-tcp nil)
          (server-process nil)
          (,socket-var (expand-file-name server-name server-socket-dir)))
     (unwind-protect (progn (server-start) ,@body)
       (when (processp server-process)
         (ignore-errors (delete-process server-process))))))

(defmacro claude-manager-hook-test-capturing (&rest body)
  "Run BODY with `claude-manager-hook-receive' replaced by a capturing function."
  (declare (indent 0))
  `(let ((claude-manager-hook-test-captured nil))
     (cl-letf (((symbol-function 'claude-manager-hook-receive)
                (lambda (id b64)
                  (push (cons id (decode-coding-string
                                  (base64-decode-string b64) 'utf-8))
                        claude-manager-hook-test-captured)
                  nil)))
       ,@body)))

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

(defun claude-manager-hook-test-run-script (id socket stdin &optional env)
  "Run the hook script with ID and SOCKET feeding STDIN."
  (claude-manager-hook-test-run claude-manager-hook-test-script
                                (list id socket) stdin env))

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
  "Parse JSON text; return a sorted alist of the kept, non-null fields."
  (let ((al (json-parse-string json :object-type 'alist :null-object :null)))
    (sort (cl-remove-if (lambda (kv)
                          (or (eq (cdr kv) :null)
                              (not (member (symbol-name (car kv))
                                           claude-manager-hook-test--kept))))
                        al)
          (lambda (a b) (string< (symbol-name (car a)) (symbol-name (car b)))))))

(defun claude-manager-hook-test-wait-captured (&optional n)
  "Wait for N (default 1) captured events; return the list."
  (claude-manager-test-wait-until
   (lambda () (>= (length claude-manager-hook-test-captured) (or n 1))))
  claude-manager-hook-test-captured)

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
(provide 'claude-manager-hook-script-test-helper)
;;; claude-manager-hook-script-test-helper.el ends here
