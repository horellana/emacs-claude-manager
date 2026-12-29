;;; claude-manager-host-contract.el --- Contract tests for host backends  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; (claude-manager-host-contract-define NAME MAKE-BACKEND-FORM) defines the
;; integration tests every host backend must pass.  MAKE-BACKEND-FORM is
;; evaluated inside `claude-manager-test-with-env' for each test.
;;
;; A backend under test also implements three test-only generics below,
;; dispatched on the backend object, so the contract can drive it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)

(cl-defgeneric claude-manager-host-contract-recorded (backend handle)
  "Return (:cwd DIR :args LIST) the process behind HANDLE saw, or nil.
Waits up to a few seconds for the process to have recorded it.  DIR is
the process working directory, ARGS the arguments it received.")

(cl-defgeneric claude-manager-host-contract-finish (backend handle code)
  "Make the process behind HANDLE exit by itself with exit CODE.")

(cl-defgeneric claude-manager-host-contract-start-exiting (backend id dir args)
  "Like `claude-manager-host-start' but the process exits at once; return the handle.")

(cl-defgeneric claude-manager-host-contract-emit-title (backend handle title)
  "Make the terminal behind HANDLE report TITLE (the raw title string).
Titles emitted one after the other reach the registered functions in order.")

(defvar claude-manager-host-contract--started nil
  "Handles started by the running contract test, killed at the end.")

(defun claude-manager-host-contract--start (backend id dir args)
  "Start via BACKEND and remember the handle for cleanup."
  (let ((h (claude-manager-host-start backend id dir args)))
    (push h claude-manager-host-contract--started)
    h))

(defun claude-manager-host-contract--restart (backend previous id dir args)
  "Restart via BACKEND from PREVIOUS and remember the handle for cleanup."
  (let ((h (claude-manager-host-restart backend previous id dir args)))
    (push h claude-manager-host-contract--started)
    h))

(defun claude-manager-host-contract--workdir (&optional name)
  "Create and return a directory (with a space in its name) inside the temp HOME."
  (let ((d (expand-file-name (or name "work dir") (getenv "HOME"))))
    (make-directory d t)
    d))

(defun claude-manager-host-contract--counter (handle)
  "Register an on-exit counter on HANDLE; return a function giving the count."
  (let ((n 0) (seen nil))
    (claude-manager-host-on-exit
     handle (lambda (h) (push h seen) (setq n (1+ n))))
    (lambda () (list n seen))))

(defmacro claude-manager-host-contract--test (name suffix doc &rest body)
  "Define one contract test NAME/SUFFIX with BODY, with env and cleanup."
  (declare (indent 3))
  `(ert-deftest ,(intern (format "%s/%s" name suffix)) ()
     ,doc
     :tags '(:integration)
     (claude-manager-test-with-env
       (let ((claude-manager-host-contract--started nil)
             (kill-buffer-query-functions nil))
         ;; The generics must come from the production interface, not from
         ;; whatever a backend defined first.
         (should (featurep 'claude-manager-host))
         (unwind-protect (progn ,@body)
           (dolist (h claude-manager-host-contract--started)
             (ignore-errors (claude-manager-host-kill h))))))))

(defmacro claude-manager-host-contract-define (name make-backend-form)
  "Define the host contract tests for a backend, prefixed with NAME.
MAKE-BACKEND-FORM evaluates to a fresh backend object."
  (declare (indent 1))
  (let ((n (symbol-name name)))
    `(progn
       (claude-manager-host-contract--test ,n "start-gives-live-handle-and-buffer"
           "T4: a started session is live and has a live terminal buffer."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil)))
           (should (eq t (claude-manager-host-live-p h)))
           (should (buffer-live-p (claude-manager-host-buffer h)))))

       (claude-manager-host-contract--test ,n "process-runs-in-requested-directory"
           "T4: the process cwd is DIR."
         (let* ((backend ,make-backend-form)
                (dir (claude-manager-host-contract--workdir))
                (h (claude-manager-host-contract--start backend "id-1" dir nil))
                (rec (claude-manager-host-contract-recorded backend h)))
           (should rec)
           (should (equal (file-name-as-directory (file-truename dir))
                          (file-name-as-directory
                           (file-truename (plist-get rec :cwd)))))))

       (claude-manager-host-contract--test ,n "args-arrive-verbatim"
           "T4: spaces, quotes, JSON and non-ASCII arrive untouched, in order."
         (let* ((backend ,make-backend-form)
                (args (list "--session-id" "0a1b2c3d-0000-4000-8000-000000000001"
                            "--name" "two  words here"
                            "it's \"quoted\" $HOME `x` \\ ;"
                            "{\"hooks\":{\"Stop\":[{\"command\":\"a b\"}]}}"
                            "ñandú — 日本語 ✓"))
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) args))
                (rec (claude-manager-host-contract-recorded backend h)))
           (should rec)
           (should (equal args (plist-get rec :args)))))

       (claude-manager-host-contract--test ,n "kill-ends-process-and-runs-on-exit-once"
           "T5: kill makes live-p nil and on-exit runs exactly once, with the handle."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (claude-manager-host-contract--counter h)))
           (claude-manager-host-kill h)
           (should (claude-manager-test-wait-until
                    (lambda () (not (claude-manager-host-live-p h)))))
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))
           (should (eq h (car (cadr (funcall count)))))))

       (claude-manager-host-contract--test ,n "kill-twice-is-harmless"
           "T6: killing twice does not error and on-exit still runs once."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (claude-manager-host-contract--counter h)))
           (claude-manager-host-kill h)
           (claude-manager-host-kill h)
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-host-kill h)
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))))

       (claude-manager-host-contract--test ,n "kill-after-natural-exit-is-harmless"
           "T6: killing after the process already ended does not error nor re-run on-exit."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (claude-manager-host-contract--counter h)))
           (claude-manager-host-contract-finish backend h 0)
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-host-kill h)
           (claude-manager-host-kill h)
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))
           (should-not (claude-manager-host-live-p h))))

       (claude-manager-host-contract--test ,n "natural-exit-with-zero-code-runs-on-exit-once"
           "T7: a natural exit with code 0 runs on-exit once."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (claude-manager-host-contract--counter h)))
           (claude-manager-host-contract-finish backend h 0)
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))
           (should-not (claude-manager-host-live-p h))))

       (claude-manager-host-contract--test ,n "natural-exit-with-nonzero-code-runs-on-exit-once"
           "T7: a natural exit with a non-zero code runs on-exit once."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (claude-manager-host-contract--counter h)))
           (claude-manager-host-contract-finish backend h 3)
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))
           (should-not (claude-manager-host-live-p h))))

       (claude-manager-host-contract--test ,n "killing-terminal-buffer-ends-process"
           "T8: killing the terminal buffer ends the process; on-exit once; buffer nil."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (claude-manager-host-contract--counter h))
                (buf (claude-manager-host-buffer h)))
           (should (buffer-live-p buf))
           (kill-buffer buf)
           (should (claude-manager-test-wait-until
                    (lambda () (not (claude-manager-host-live-p h)))))
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))
           (should-not (claude-manager-host-buffer h))))

       (claude-manager-host-contract--test ,n "buffer-is-nil-after-process-dies"
           "T9: host-buffer returns nil once the process is dead."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil)))
           (should (claude-manager-host-buffer h))
           (claude-manager-host-contract-finish backend h 0)
           (should (claude-manager-test-wait-until
                    (lambda () (not (claude-manager-host-live-p h)))))
           (should (claude-manager-test-wait-until
                    (lambda () (null (claude-manager-host-buffer h)))))))

       (claude-manager-host-contract--test ,n "on-exit-registered-after-immediate-exit-runs-once"
           "T10: a process that exits at once still runs an on-exit registered right after start."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract-start-exiting
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (count (progn (push h claude-manager-host-contract--started)
                              (claude-manager-host-contract--counter h))))
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count))))))
           (claude-manager-test-settle)
           (should (= 1 (car (funcall count))))
           (should-not (claude-manager-host-live-p h))))

       (claude-manager-host-contract--test ,n "on-exit-registered-long-after-exit-runs-once"
           "T10: registering on-exit after the exit was long observed still runs it once."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil)))
           (claude-manager-host-contract-finish backend h 0)
           (should (claude-manager-test-wait-until
                    (lambda () (not (claude-manager-host-live-p h)))))
           (claude-manager-test-settle)
           (let ((count (claude-manager-host-contract--counter h)))
             (should (claude-manager-test-wait-until
                      (lambda () (= 1 (car (funcall count))))))
             (claude-manager-test-settle)
             (should (= 1 (car (funcall count)))))))

       (claude-manager-host-contract--test ,n "exit-status-is-nil-while-process-lives"
           "T16: exit-status is nil for a live process."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil)))
           (should (claude-manager-host-live-p h))
           (should (null (claude-manager-host-exit-status h)))))

       (claude-manager-host-contract--test ,n "exit-status-is-the-exact-exit-code"
           "T17: exit-status is exactly 0 after exit 0, and exactly 3 after exit 3."
         (let* ((backend ,make-backend-form)
                (dir (claude-manager-host-contract--workdir))
                (zero (claude-manager-host-contract--start backend "id-0" dir nil))
                (three (claude-manager-host-contract--start backend "id-3" dir nil)))
           (claude-manager-host-contract-finish backend zero 0)
           (claude-manager-host-contract-finish backend three 3)
           (should (claude-manager-test-wait-until
                    (lambda () (and (not (claude-manager-host-live-p zero))
                                    (not (claude-manager-host-live-p three))))))
           (claude-manager-test-settle)
           (should (eql 0 (claude-manager-host-exit-status zero)))
           (should (eql 3 (claude-manager-host-exit-status three)))))

       (claude-manager-host-contract--test ,n "exit-status-is-already-set-inside-on-exit-callbacks"
           "T18: inside an on-exit callback, exit-status already holds the code."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (seen 'unset))
           (claude-manager-host-on-exit
            h (lambda (hh) (setq seen (condition-case nil (claude-manager-host-exit-status hh) (error (quote error))))))
           (claude-manager-host-contract-finish backend h 3)
           (should (claude-manager-test-wait-until
                    (lambda () (not (eq seen 'unset)))))
           (should (eql 3 seen))))

       (claude-manager-host-contract--test ,n "exit-status-255-comes-back-exactly"
           "T19: exit code 255 is reported as exactly 255."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (seen 'unset))
           (claude-manager-host-on-exit
            h (lambda (hh) (setq seen (condition-case nil (claude-manager-host-exit-status hh) (error (quote error))))))
           (claude-manager-host-contract-finish backend h 255)
           (should (claude-manager-test-wait-until
                    (lambda () (not (eq seen 'unset)))))
           (should (eql 255 seen))
           (should (eql 255 (claude-manager-host-exit-status h)))))

       (claude-manager-host-contract--test ,n "exit-status-of-immediate-exit-is-zero-even-with-late-on-exit"
           "T20: an immediately exiting process reports 0, also when on-exit is registered late."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract-start-exiting
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (seen 'unset))
           (push h claude-manager-host-contract--started)
           (claude-manager-host-on-exit
            h (lambda (hh) (setq seen (condition-case nil (claude-manager-host-exit-status hh) (error (quote error))))))
           (should (claude-manager-test-wait-until
                    (lambda () (not (eq seen 'unset)))))
           (should (eql 0 seen))
           (should (eql 0 (claude-manager-host-exit-status h)))
           ;; Registered long after the exit: callback still sees 0.
           (let ((late 'unset))
             (claude-manager-host-on-exit
              h (lambda (hh) (setq late (condition-case nil (claude-manager-host-exit-status hh) (error (quote error))))))
             (should (claude-manager-test-wait-until
                      (lambda () (not (eq late 'unset)))))
             (should (eql 0 late)))))

       (claude-manager-host-contract--test ,n "two-starts-in-same-directory-are-independent"
           "T11: killing one session leaves the other alive and its on-exit unrun."
         (let* ((backend ,make-backend-form)
                (dir (claude-manager-host-contract--workdir))
                (a (claude-manager-host-contract--start backend "id-a" dir nil))
                (b (claude-manager-host-contract--start backend "id-b" dir nil))
                (count-a (claude-manager-host-contract--counter a))
                (count-b (claude-manager-host-contract--counter b)))
           (should-not (eq a b))
           (should-not (eq (claude-manager-host-buffer a)
                           (claude-manager-host-buffer b)))
           (claude-manager-host-kill a)
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall count-a))))))
           (claude-manager-test-settle)
           (should-not (claude-manager-host-live-p a))
           (should (claude-manager-host-live-p b))
           (should (buffer-live-p (claude-manager-host-buffer b)))
           (should (= 0 (car (funcall count-b))))))

       (claude-manager-host-contract--test ,n "on-title-functions-receive-each-raw-title-in-order"
           "T11: fns registered with on-title get every emitted title untouched, in order."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (got nil))
           (claude-manager-host-on-title h (lambda (title) (push title got)))
           (claude-manager-host-contract-emit-title backend h "A")
           (claude-manager-host-contract-emit-title backend h "B")
           (should (claude-manager-test-wait-until (lambda () (= 2 (length got)))))
           (claude-manager-test-settle)
           (should (equal '("A" "B") (reverse got)))))

       (claude-manager-host-contract--test ,n "on-title-reaches-every-registered-function"
           "T11: two functions registered on the same handle both get the title, with the mark."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (first nil) (second nil))
           (claude-manager-host-on-title h (lambda (title) (push title first)))
           (claude-manager-host-on-title h (lambda (title) (push title second)))
           (claude-manager-host-contract-emit-title backend h "✳ Fix parser")
           (should (claude-manager-test-wait-until
                    (lambda () (and first second))))
           (claude-manager-test-settle)
           (should (equal '("✳ Fix parser") first))
           (should (equal '("✳ Fix parser") second))))

       (claude-manager-host-contract--test ,n "on-title-is-never-called-by-a-handle-that-emits-nothing"
           "T12: a session whose terminal never sets a title never calls the functions."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (calls 0))
           (claude-manager-host-on-title h (lambda (_title) (cl-incf calls)))
           (claude-manager-test-settle 0.3)
           (should (= 0 calls))))

       (claude-manager-host-contract--test ,n "last-buffer-of-a-live-session-is-its-terminal-buffer"
           "reuse T1: last-buffer is the terminal buffer of a live session, nil once it was killed."
         (let* ((backend ,make-backend-form)
                (h (claude-manager-host-contract--start
                    backend "id-1" (claude-manager-host-contract--workdir) nil))
                (buf (claude-manager-host-buffer h)))
           (should (buffer-live-p buf))
           (should (eq buf (claude-manager-host-last-buffer h)))
           (claude-manager-host-kill h)
           (should (claude-manager-test-wait-until
                    (lambda () (null (claude-manager-host-last-buffer h)))))))

       (claude-manager-host-contract--test ,n "restart-after-exit-runs-a-new-independent-process"
           "reuse T2: a restart runs in its own directory with its own args, apart from the previous run."
         (let* ((backend ,make-backend-form)
                (dir-a (claude-manager-host-contract--workdir "dir a"))
                (dir-b (claude-manager-host-contract--workdir "dir b"))
                (args-b (list "--resume" "id-b" "two  words"))
                (old (claude-manager-host-contract--start
                      backend "id-1" dir-a (list "--session-id" "id-a")))
                (old-count (claude-manager-host-contract--counter old))
                (old-titles nil)
                (new-titles nil))
           (claude-manager-host-on-title old (lambda (title) (push title old-titles)))
           (should (claude-manager-host-contract-recorded backend old))
           (claude-manager-host-contract-finish backend old 3)
           (should (claude-manager-test-wait-until
                    (lambda () (= 1 (car (funcall old-count))))))
           (let* ((new (claude-manager-host-contract--restart
                        backend old "id-1" dir-b args-b))
                  (new-count (claude-manager-host-contract--counter new))
                  (rec (claude-manager-host-contract-recorded backend new)))
             (claude-manager-host-on-title new (lambda (title) (push title new-titles)))
             (should-not (eq old new))
             (should (claude-manager-host-live-p new))
             (should-not (claude-manager-host-live-p old))
             (should rec)
             (should (equal (file-truename dir-b)
                            (file-truename (plist-get rec :cwd))))
             (should (equal args-b (plist-get rec :args)))
             (should (eql 3 (claude-manager-host-exit-status old)))
             (should (= 1 (car (funcall old-count))))
             (claude-manager-host-contract-emit-title backend new "NEW")
             (should (claude-manager-test-wait-until (lambda () new-titles)))
             (claude-manager-test-settle)
             (should (equal '("NEW") new-titles))
             (should-not old-titles)
             (claude-manager-host-contract-finish backend new 0)
             (should (claude-manager-test-wait-until
                      (lambda () (= 1 (car (funcall new-count))))))
             (claude-manager-test-settle)
             (should (= 1 (car (funcall new-count))))
             (should (eq new (car (cadr (funcall new-count)))))
             (should (eql 0 (claude-manager-host-exit-status new)))
             (should (= 1 (car (funcall old-count))))))))))

(provide 'claude-manager-host-contract)
;;; claude-manager-host-contract.el ends here
