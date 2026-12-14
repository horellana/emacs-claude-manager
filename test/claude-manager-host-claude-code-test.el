;;; claude-manager-host-claude-code-test.el --- Tests for the claude-code.el backend  -*- lexical-binding: t; -*-

;; T71: the shared host contract.  T72-T74: argv, instance name and switches.
;; The program is test/bin/claude-code-stub, never the real `claude'.  The
;; backend is built with (claude-manager-host-claude-code-create :program PATH).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-host-contract)
(require 'claude-manager-host-claude-code nil t)
(require 'claude-code nil t)

(defvar claude-code-program-switches)

(defconst claude-manager-host-claude-code-test-stub
  (expand-file-name "claude-code-stub" claude-manager-test-bin-dir))

(defun claude-manager-host-claude-code-test--make ()
  "Return a backend pointed at the stub."
  (claude-manager-host-claude-code-create
   :program claude-manager-host-claude-code-test-stub))

(defun claude-manager-host-claude-code-test--rec-dir (handle)
  "Return the stub record directory of HANDLE's process, or nil."
  (when-let* ((buf (claude-manager-host-buffer handle))
              (proc (get-buffer-process buf)))
    (expand-file-name (format "stub-rec/%d" (process-id proc))
                      (getenv "HOME"))))

;;; Contract support (test-only generics), defined once the backend exists.

(when (featurep 'claude-manager-host-claude-code)
  (cl-defmethod claude-manager-host-contract-recorded
    ((_b claude-manager-host-claude-code) handle)
    (let ((rec (claude-manager-host-claude-code-test--rec-dir handle)))
      (when (and rec
                 (claude-manager-test-wait-until
                  (lambda () (and (file-exists-p (expand-file-name "cwd" rec))
                                  (file-exists-p (expand-file-name "args" rec))))))
        (list :cwd (string-trim-right
                    (with-temp-buffer
                      (insert-file-contents (expand-file-name "cwd" rec))
                      (buffer-string)))
              :args (with-temp-buffer
                      (insert-file-contents-literally (expand-file-name "args" rec))
                      (mapcar (lambda (l)
                                (decode-coding-string (base64-decode-string l) 'utf-8))
                              (split-string (buffer-string) "\n" t)))))))

  (cl-defmethod claude-manager-host-contract-finish
    ((_b claude-manager-host-claude-code) handle code)
    (let ((rec (claude-manager-host-claude-code-test--rec-dir handle)))
      (should rec)
      (should (claude-manager-test-wait-until
               (lambda () (file-directory-p rec))))
      (let ((tmp (expand-file-name "exit.tmp" rec)))
        (with-temp-file tmp (insert (number-to-string code)))
        (rename-file tmp (expand-file-name "exit" rec) t))))

  (cl-defmethod claude-manager-host-contract-start-exiting
    ((b claude-manager-host-claude-code) id dir args)
    (let ((process-environment (cons "CM_STUB_IMMEDIATE=0" process-environment)))
      (claude-manager-host-start b id dir args))))

(claude-manager-host-contract-define claude-manager-host-claude-code
  (claude-manager-host-claude-code-test--make))

;;; T72-T74 helpers

(defun claude-manager-host-claude-code-test--start (backend id dir args)
  "Start via BACKEND, remember the handle for cleanup."
  (claude-manager-host-contract--start backend id dir args))

(defmacro claude-manager-host-claude-code-test--deftest (name doc &rest body)
  "Define an integration test NAME with DOC running BODY in a temp env."
  (declare (indent 2))
  `(ert-deftest ,name ()
     ,doc
     :tags '(:integration)
     (claude-manager-test-with-env
       (let ((claude-manager-host-contract--started nil)
             (kill-buffer-query-functions nil))
         (should (featurep 'claude-manager-host))
         (unwind-protect (progn ,@body)
           (dolist (h claude-manager-host-contract--started)
             (ignore-errors (claude-manager-host-kill h))))))))

;;; T72

(claude-manager-host-claude-code-test--deftest
    claude-manager-host-claude-code-new-session-gets-session-id-and-settings-only
    "T72: a new session's argv is exactly --session-id ID --settings JSON, in DIR."
  (let* ((backend (claude-manager-host-claude-code-test--make))
         (dir (claude-manager-host-contract--workdir))
         (id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab")
         (json "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"a 'b'\"}]}]}}")
         (args (list "--session-id" id "--settings" json))
         (h (claude-manager-host-claude-code-test--start backend id dir args))
         (rec (claude-manager-host-contract-recorded backend h)))
    (should rec)
    (should (equal args (plist-get rec :args)))
    (should-not (member "--resume" (plist-get rec :args)))
    (should-not (member "--name" (plist-get rec :args)))
    (should (equal (file-name-as-directory (file-truename dir))
                   (file-name-as-directory (file-truename (plist-get rec :cwd)))))))

(claude-manager-host-claude-code-test--deftest
    claude-manager-host-claude-code-resumed-session-gets-resume-and-no-session-id
    "T72: a resumed session's argv is --resume ID --settings JSON, without --session-id."
  (let* ((backend (claude-manager-host-claude-code-test--make))
         (dir (claude-manager-host-contract--workdir))
         (args (list "--resume" "c1aude00-0000-4000-8000-000000000002"
                     "--settings" "{\"hooks\":{}}"))
         (h (claude-manager-host-claude-code-test--start
             backend "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab" dir args))
         (rec (claude-manager-host-contract-recorded backend h)))
    (should rec)
    (should (equal args (plist-get rec :args)))
    (should-not (member "--session-id" (plist-get rec :args)))))

(claude-manager-host-claude-code-test--deftest
    claude-manager-host-claude-code-name-is-passed-only-when-given
    "T72: --name N reaches the program when given and never otherwise."
  (let* ((backend (claude-manager-host-claude-code-test--make))
         (dir (claude-manager-host-contract--workdir))
         (named (list "--session-id" "id-n" "--settings" "{}" "--name" "My  session"))
         (plain (list "--session-id" "id-p" "--settings" "{}"))
         (hn (claude-manager-host-claude-code-test--start backend "id-n" dir named))
         (rn (claude-manager-host-contract-recorded backend hn))
         (dir2 (claude-manager-host-contract--workdir "other dir"))
         (hp (claude-manager-host-claude-code-test--start backend "id-p" dir2 plain))
         (rp (claude-manager-host-contract-recorded backend hp)))
    (should (equal named (plist-get rn :args)))
    (should (equal plain (plist-get rp :args)))
    (should-not (member "--name" (plist-get rp :args)))))

;;; T73

(claude-manager-host-claude-code-test--deftest
    claude-manager-host-claude-code-back-to-back-starts-keep-their-own-argv-and-leave-switches-alone
    "T73: each start sees only its own id; the user's switches are neither passed nor changed."
  (require 'claude-code)
  (let* ((claude-code-program-switches (list "--user-switch" "x y"))
         (before (copy-sequence claude-code-program-switches))
         (backend (claude-manager-host-claude-code-test--make))
         (id-a "aaaaaaaa-0000-4000-8000-00000000000a")
         (id-b "bbbbbbbb-0000-4000-8000-00000000000b")
         (args-a (list "--session-id" id-a "--settings" "{\"a\":1}"))
         (args-b (list "--resume" id-b "--settings" "{\"b\":2}" "--name" "B"))
         (ha (claude-manager-host-claude-code-test--start
              backend id-a (claude-manager-host-contract--workdir "dir a") args-a))
         (hb (claude-manager-host-claude-code-test--start
              backend id-b (claude-manager-host-contract--workdir "dir b") args-b))
         (ra (claude-manager-host-contract-recorded backend ha))
         (rb (claude-manager-host-contract-recorded backend hb)))
    (should (equal args-a (plist-get ra :args)))
    (should (equal args-b (plist-get rb :args)))
    (should-not (member id-b (plist-get ra :args)))
    (should-not (member id-a (plist-get rb :args)))
    (should (equal before claude-code-program-switches))))

(claude-manager-host-claude-code-test--deftest
    claude-manager-host-claude-code-global-switches-are-untouched-by-starts
    "T73: the global value of claude-code-program-switches is the same before and after."
  (require 'claude-code)
  (let ((global-before (default-toplevel-value 'claude-code-program-switches)))
    (set-default-toplevel-value 'claude-code-program-switches
                                (list "--user-switch"))
    (unwind-protect
        (let* ((backend (claude-manager-host-claude-code-test--make))
               (h (claude-manager-host-claude-code-test--start
                   backend "id-1" (claude-manager-host-contract--workdir)
                   (list "--session-id" "id-1" "--settings" "{}")))
               (rec (claude-manager-host-contract-recorded backend h)))
          (should (equal (list "--session-id" "id-1" "--settings" "{}")
                         (plist-get rec :args)))
          (should (equal (list "--user-switch")
                         (default-toplevel-value 'claude-code-program-switches))))
      (set-default-toplevel-value 'claude-code-program-switches global-before))))

;;; T74

(claude-manager-host-claude-code-test--deftest
    claude-manager-host-claude-code-two-sessions-in-one-directory-never-prompt
    "T74: a second session in the same DIR starts without reading from the minibuffer."
  (require 'claude-code)
  (let* ((prompted nil)
         (backend (claude-manager-host-claude-code-test--make))
         (dir (claude-manager-host-contract--workdir))
         (id-a "aaaaaaaa-0000-4000-8000-00000000000a")
         (id-b "bbbbbbbb-0000-4000-8000-00000000000b"))
    (cl-letf (((symbol-function 'read-string)
               (lambda (&rest _) (setq prompted t) (format "prompted-%d" (random 100000))))
              ((symbol-function 'completing-read)
               (lambda (&rest _) (setq prompted t) (format "prompted-%d" (random 100000))))
              ((symbol-function 'read-from-minibuffer)
               (lambda (&rest _) (setq prompted t) (format "prompted-%d" (random 100000))))
              ((symbol-function 'y-or-n-p) (lambda (&rest _) (setq prompted t) t))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) (setq prompted t) t)))
      (let* ((ha (claude-manager-host-claude-code-test--start
                  backend id-a dir (list "--session-id" id-a)))
             (hb (claude-manager-host-claude-code-test--start
                  backend id-b dir (list "--session-id" id-b))))
        (should-not prompted)
        (should (claude-manager-host-live-p ha))
        (should (claude-manager-host-live-p hb))
        (should-not (eq (claude-manager-host-buffer ha)
                        (claude-manager-host-buffer hb)))
        (should (string-search id-a (buffer-name (claude-manager-host-buffer ha))))
        (should (string-search id-b (buffer-name (claude-manager-host-buffer hb))))))))

;;; claude-manager-host-claude-code-test.el ends here
