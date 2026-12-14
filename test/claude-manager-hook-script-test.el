;;; claude-manager-hook-script-test.el --- Tests for bin/claude-manager-hook  -*- lexical-binding: t; -*-

;; T64-T70: the real script, run against a real Emacs server (this test Emacs).
;; The helpers at the top are shared with claude-manager-hooks-test.el.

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
  '("hook_event_name" "session_id" "notification_type" "reason" "transcript_path"))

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

;;; T64

(ert-deftest claude-manager-hook-script-delivers-every-fixture-slimmed-to-this-emacs ()
  "T64: each real payload reaches the receiver with its EMACS-ID and only the kept fields."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (let ((names (directory-files claude-manager-test-fixtures-dir nil "\\.json\\'")))
        (should (>= (length names) 10))
        (dolist (name names)
          (ert-info (name)
            (claude-manager-hook-test-capturing
              (let* ((raw (claude-manager-hook-test-read-fixture-bytes name))
                     (res (claude-manager-hook-test-run-script
                           claude-manager-hook-test-id socket raw)))
                (claude-manager-hook-test-should-be-silent res)
                (should (claude-manager-hook-test-wait-captured))
                (should (= 1 (length claude-manager-hook-test-captured)))
                (let ((got (car claude-manager-hook-test-captured)))
                  (should (equal claude-manager-hook-test-id (car got)))
                  (should (equal (claude-manager-hook-test-slim
                                  (decode-coding-string raw 'utf-8))
                                 (claude-manager-hook-test-slim (cdr got)))))))))))))

;;; T65

(ert-deftest claude-manager-hook-script-delivers-hostile-field-values-verbatim-without-executing-them ()
  "T65: quotes, backslashes, parens, newlines, $(...), backticks, Lisp and non-ASCII stay data."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (let* ((victim (expand-file-name "X" claude-manager-test-root))
             (nasty (concat "a\"b\\c)d\n$(touch " victim ")`touch " victim "`"
                            "(setq claude-manager-test-pwned t) ñandú 日本語 ✓"))
             (payload (json-serialize
                       `((hook_event_name . "Notification")
                         (session_id . ,nasty)
                         (notification_type . ,nasty)
                         (reason . ,nasty)
                         (transcript_path . ,nasty))))
             (default-directory claude-manager-test-root))
        (makunbound 'claude-manager-test-pwned)
        (claude-manager-hook-test-capturing
          (let ((res (claude-manager-hook-test-run-script
                      claude-manager-hook-test-id socket payload)))
            (claude-manager-hook-test-should-be-silent res)
            (should (claude-manager-hook-test-wait-captured))
            (claude-manager-test-settle 0.2)
            (let ((got (json-parse-string
                        (cdr (car claude-manager-hook-test-captured))
                        :object-type 'alist)))
              (dolist (k '(session_id notification_type reason transcript_path))
                (should (equal nasty (alist-get k got)))))))
        (should-not (file-exists-p victim))
        (should-not (boundp 'claude-manager-test-pwned))))))

;;; T66

(ert-deftest claude-manager-hook-script-delivers-slim-fields-of-huge-payloads ()
  "T66: a 1 MiB tool_response and a 512 KiB tool_input do not stop delivery."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (dolist (case `(("PostToolUse" tool_response ,(make-string (* 1024 1024) ?x))
                      ("PreToolUse" tool_input
                       ((command . ,(make-string (* 512 1024) ?y))))))
        (ert-info ((car case))
          (claude-manager-hook-test-capturing
            (let* ((payload (json-serialize
                             `((hook_event_name . ,(car case))
                               (session_id . "s-1")
                               (transcript_path . "/t/s-1.jsonl")
                               (,(nth 1 case) . ,(nth 2 case)))))
                   (res (claude-manager-hook-test-run-script
                         claude-manager-hook-test-id socket payload)))
              (claude-manager-hook-test-should-be-silent res)
              (should (claude-manager-hook-test-wait-captured))
              (let ((got (json-parse-string
                          (cdr (car claude-manager-hook-test-captured))
                          :object-type 'alist)))
                (should (equal (car case) (alist-get 'hook_event_name got)))
                (should (equal "s-1" (alist-get 'session_id got)))
                (should (equal "/t/s-1.jsonl" (alist-get 'transcript_path got)))
                (should-not (assq 'tool_response got))
                (should-not (assq 'tool_input got))))))))))

;;; T67 / T68

(ert-deftest claude-manager-hook-script-is-silent-and-fast-without-a-socket ()
  "T67: no server: exit 0, no output, under 1 s, and no socket file is created."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((socket (expand-file-name "none" (claude-manager-test-make-socket-dir)))
           (res (claude-manager-hook-test-run-script
                 claude-manager-hook-test-id socket
                 (claude-manager-test-fixture "stop"))))
      (claude-manager-hook-test-should-be-silent res)
      (should-not (file-exists-p socket)))))

(ert-deftest claude-manager-hook-script-is-silent-and-fast-with-a-stale-socket ()
  "T68: a socket file nobody listens on behaves like no socket."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((socket (expand-file-name "stale" (claude-manager-test-make-socket-dir))))
      (claude-manager-hook-test-stale-socket socket)
      (claude-manager-hook-test-should-be-silent
       (claude-manager-hook-test-run-script
        claude-manager-hook-test-id socket (claude-manager-test-fixture "stop"))))))

;;; T69

(ert-deftest claude-manager-hook-script-returns-fast-while-emacs-is-busy-and-event-arrives-later ()
  "T69: Emacs cannot serve during the call; the script still returns under 1 s, event comes after."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (claude-manager-hook-test-capturing
        (let ((res (claude-manager-hook-test-run-script
                    claude-manager-hook-test-id socket
                    (claude-manager-test-fixture "stop"))))
          (claude-manager-hook-test-should-be-silent res)
          (should (null claude-manager-hook-test-captured))
          (should (claude-manager-hook-test-wait-captured))
          (should (equal claude-manager-hook-test-id
                         (car (car claude-manager-hook-test-captured)))))))))

;;; T70

(ert-deftest claude-manager-hook-script-ignores-empty-stdin-silently ()
  "T70: empty stdin: exit 0, silent, nothing delivered."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (claude-manager-hook-test-capturing
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-test-run-script claude-manager-hook-test-id socket ""))
        (claude-manager-test-settle 0.3)
        (should (null claude-manager-hook-test-captured))))))

(ert-deftest claude-manager-hook-script-ignores-an-invalid-emacs-id-silently ()
  "T70: an EMACS-ID that is not a UUID: exit 0, silent, nothing delivered."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (claude-manager-hook-test-capturing
        (dolist (bad '("not-a-uuid" "" "(kill-emacs)" "\"))(kill-emacs"
                      "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab\""))
          (ert-info (bad)
            (claude-manager-hook-test-should-be-silent
             (claude-manager-hook-test-run-script
              bad socket (claude-manager-test-fixture "stop")))))
        (claude-manager-test-settle 0.3)
        (should (null claude-manager-hook-test-captured))))))

(ert-deftest claude-manager-hook-script-is-silent-when-emacsclient-is-absent ()
  "T70: PATH without emacsclient: exit 0 and silent."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((client (executable-find "emacsclient"))
           (src (file-name-directory client))
           (bindir (make-temp-file (expand-file-name "path-" claude-manager-test-root) t))
           (socket (expand-file-name "none" (claude-manager-test-make-socket-dir))))
      (should client)
      (dolist (f (directory-files src nil "\\`[^.]"))
        (unless (member f '("emacsclient"))
          (make-symbolic-link (expand-file-name f src) (expand-file-name f bindir))))
      (should-not (file-exists-p (expand-file-name "emacsclient" bindir)))
      (claude-manager-hook-test-should-be-silent
       (claude-manager-hook-test-run-script
        claude-manager-hook-test-id socket (claude-manager-test-fixture "stop")
        (list (concat "PATH=" bindir)))))))

;;; T132 / T133: six-argument mode (resolved program paths, no PATH lookup)

(defun claude-manager-hook-test--program-paths ()
  "Return the real (JQ EMACSCLIENT BASE64 TIMEOUT) paths, as `executable-find' gives them."
  (mapcar (lambda (n) (or (executable-find n) (error "Test setup: no %s" n)))
          '("jq" "emacsclient" "base64" "timeout")))

(defun claude-manager-hook-test--path-dir (names)
  "Make a directory holding a symlink to each real program in NAMES; return it."
  (let ((dir (make-temp-file (expand-file-name "path-" claude-manager-test-root) t)))
    (dolist (n names)
      (make-symbolic-link (or (executable-find n) (error "Test setup: no %s" n))
                          (expand-file-name n dir)))
    dir))

(defun claude-manager-hook-test-run-script-with-programs (id socket programs stdin path)
  "Run the script in six-argument mode with PROGRAMS, PATH being the whole PATH.
PROGRAMS is a list (JQ EMACSCLIENT BASE64 TIMEOUT).  Like `-run', but the
inherited PATH entries are removed first so PATH really is PATH."
  (let ((env (list (concat "PATH=" path))))
    (let ((process-environment
           (cl-remove-if (lambda (e) (string-prefix-p "PATH=" e))
                         process-environment)))
      (claude-manager-hook-test-run claude-manager-hook-test-script
                                    (append (list id socket) programs)
                                    stdin env))))

(ert-deftest claude-manager-hook-script-with-six-arguments-uses-exactly-the-given-programs ()
  "T132: decoy jq/emacsclient/base64/timeout on PATH are never run; the real ones deliver."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (let* ((marker (expand-file-name "decoy-ran" claude-manager-test-root))
             (decoys (make-temp-file
                      (expand-file-name "decoys-" claude-manager-test-root) t))
             (path (claude-manager-hook-test--path-dir '("tr"))))
        (dolist (n '("jq" "emacsclient" "base64" "timeout"))
          (let ((f (expand-file-name n decoys)))
            (with-temp-file f
              (insert (format "#!/bin/sh\n: > %s\nexit 1\n"
                              (shell-quote-argument marker))))
            (set-file-modes f #o755)))
        (claude-manager-hook-test-capturing
          (let* ((raw (claude-manager-test-fixture "stop"))
                 (res (claude-manager-hook-test-run-script-with-programs
                       claude-manager-hook-test-id socket
                       (claude-manager-hook-test--program-paths) raw
                       (concat decoys ":" path))))
            (claude-manager-hook-test-should-be-silent res)
            (should (claude-manager-hook-test-wait-captured))
            (claude-manager-test-settle 0.2)
            (should (= 1 (length claude-manager-hook-test-captured)))
            (let ((got (car claude-manager-hook-test-captured)))
              (should (equal claude-manager-hook-test-id (car got)))
              (should (equal (claude-manager-hook-test-slim raw)
                             (claude-manager-hook-test-slim (cdr got)))))))
        (should-not (file-exists-p marker))))))

(ert-deftest claude-manager-hook-script-with-six-arguments-gives-up-silently-when-a-program-is-unusable ()
  "T133: any of the four paths missing or not executable: exit 0, silent, fast, nothing delivered.
Checked with a PATH holding only `tr' and with a PATH holding the real programs,
which would deliver if the script fell back to looking them up."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-server socket
      (let* ((real (claude-manager-hook-test--program-paths))
             (plain (expand-file-name "not-executable" claude-manager-test-root))
             (paths (list (claude-manager-hook-test--path-dir '("tr"))
                          (claude-manager-hook-test--path-dir
                           '("tr" "jq" "emacsclient" "base64" "timeout")))))
        (with-temp-file plain (insert "#!/bin/sh\nexit 0\n"))
        (set-file-modes plain #o644)
        (claude-manager-hook-test-capturing
          (dotimes (pos 4)
            (dolist (bad (list (expand-file-name "no-such-program" claude-manager-test-root)
                               plain))
              (dolist (path paths)
                (ert-info ((format "position %d, %s, PATH %s" pos
                                   (file-name-nondirectory bad) path))
                  (let ((programs (copy-sequence real)))
                    (setf (nth pos programs) bad)
                    (claude-manager-hook-test-should-be-silent
                     (claude-manager-hook-test-run-script-with-programs
                      claude-manager-hook-test-id socket programs
                      (claude-manager-test-fixture "stop") path)))))))
          (claude-manager-test-settle 0.4)
          (should (null claude-manager-hook-test-captured)))))))

(provide 'claude-manager-hook-script-test)
;;; claude-manager-hook-script-test.el ends here
