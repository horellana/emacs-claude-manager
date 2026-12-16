;;; claude-manager-blocking-bench-test.el --- How long session commands block  -*- lexical-binding: t; -*-

;;; Commentary:

;; Baseline and after measurement of change non-blocking-session-ops.  Each
;; case times how long the call to create or resume takes to return: that is
;; the time the user waits without being able to type.  A timer firing during
;; the call proves nothing: Emacs runs timers inside `accept-process-output'
;; and `sleep-for'.
;;
;; The ssh stub and the local `claude agents' stub are wrapped by a script that
;; sleeps CM_BENCH_DELAY seconds before each call.  Launching Claude Code is
;; replaced by a no-op: it is asynchronous and not part of the wait.
;;
;; Run: guix shell -m manifest.scm -- emacs -Q --batch -L . -L test -l ert \
;;        -l test/claude-manager-blocking-bench-test.el \
;;        --eval "(ert-run-tests-batch-and-exit '(tag :bench))"
;; CM_BENCH_REPS (default 5) and CM_BENCH_DELAYS (default "0 2 5") tune it.
;; Each line of output starting with BENCH is one result.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-core nil t)
(require 'claude-manager-naming nil t)

(defun claude-manager-bench--reps ()
  (string-to-number (or (getenv "CM_BENCH_REPS") "5")))

(defun claude-manager-bench--delays ()
  (mapcar #'string-to-number
          (split-string (or (getenv "CM_BENCH_DELAYS") "0 2 5"))))

(defun claude-manager-bench--wrapper (dir name target)
  "Write in DIR an executable NAME that sleeps $CM_BENCH_DELAY, then runs TARGET."
  (let ((file (expand-file-name name dir)))
    (with-temp-file file
      (insert "#!/bin/sh\n"
              "sleep \"${CM_BENCH_DELAY:-0}\"\n"
              (format "exec %s \"$@\"\n" (shell-quote-argument target))))
    (set-file-modes file #o755)
    file))

(defvar claude-manager-bench--results nil
  "List of (CASE DELAY SECONDS), newest first.")

(defun claude-manager-bench--time (case delay thunk)
  "Run THUNK, record how long it took to return under CASE and DELAY."
  (let* ((start (float-time))
         (_ (funcall thunk))
         (secs (- (float-time) start)))
    (push (list case delay secs) claude-manager-bench--results)
    (message "BENCH %s delay=%d %.3f" case delay secs)
    secs))

(defun claude-manager-bench--report ()
  "Print the median and the worst case of each CASE and DELAY."
  (let ((groups (make-hash-table :test #'equal)) keys)
    (dolist (r (reverse claude-manager-bench--results))
      (let ((k (list (nth 0 r) (nth 1 r))))
        (unless (gethash k groups) (push k keys))
        (push (nth 2 r) (gethash k groups))))
    (dolist (k (nreverse keys))
      (let* ((xs (sort (copy-sequence (gethash k groups)) #'<))
             (n (length xs))
             (median (if (cl-oddp n) (nth (/ n 2) xs)
                       (/ (+ (nth (1- (/ n 2)) xs) (nth (/ n 2) xs)) 2.0))))
        (message "BENCH-SUMMARY | %s | %d s | %.2f | %.2f | %d |"
                 (nth 0 k) (nth 1 k) median (car (last xs)) n)))))

(defmacro claude-manager-bench--no-launch (&rest body)
  "Run BODY with the launch of Claude Code replaced by a no-op."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'claude-manager-core--remote-launch) #'ignore)
             ((symbol-function 'claude-manager-core--launch) #'ignore))
     ,@body))

(defmacro claude-manager-bench--remote (env &rest body)
  "Run BODY with a fake remote whose ssh sleeps CM_BENCH_DELAY before each call.
ENV is a list of more stub environment entries; the keychain is locked when
it holds SSH_STUB_KEYCHAIN=locked."
  (declare (indent 1))
  `(claude-manager-remote-core-test-with
     :programs '("uname" "claude" "git" "security")
     :env ,env
     (let ((claude-manager-ssh-program
            (claude-manager-bench--wrapper
             (claude-manager-test-make-socket-dir) "ssh"
             claude-manager-remote-test-stub)))
       (claude-manager-bench--no-launch ,@body))))

(defun claude-manager-bench--seed-remote (claude-id)
  "Seed one dead remote session of CLAUDE-ID in a fresh registry; return its id."
  (clrhash claude-manager--registry)
  (setq claude-manager-core--started nil)
  (car (claude-manager-remote-core-test-seed
        (list :id (claude-manager-uuid) :claude-id claude-id
              :dir (claude-manager-remote-core-test-dir "proj") :name "api"))))

(defun claude-manager-bench--each-delay (fn)
  "Call FN with each delay, CM_BENCH_REPS times, with CM_BENCH_DELAY set."
  (dolist (delay (claude-manager-bench--delays))
    (let ((process-environment
           (cons (format "CM_BENCH_DELAY=%d" delay) process-environment)))
      (dotimes (_ (claude-manager-bench--reps))
        (funcall fn delay)))))

(ert-deftest claude-manager-bench-remote-blocking ()
  "Remote create and resume: how long the call blocks."
  :tags '(:bench)
  (setq claude-manager-bench--results nil)
  ;; Create, resume with nothing alive, background, orphan, kill grace.
  (claude-manager-bench--remote nil
    (claude-manager-remote-core-test-ui nil t
      (claude-manager-bench--each-delay
       (lambda (delay)
         (claude-manager-bench--time
          "crear remoto" delay
          (lambda () (claude-manager-remote-core-test-create "new")))
         (let ((id (claude-manager-bench--seed-remote (claude-manager-uuid))))
           (claude-manager-bench--time
            "retomar remoto, nada vivo" delay
            (lambda () (claude-manager-resume id))))
         (let ((id (claude-manager-bench--seed-remote
                    claude-manager-test-bg-claude-id)))
           (claude-manager-remote-test-agents-install "background-pretty")
           (claude-manager-bench--time
            "retomar remoto, segundo plano" delay
            (lambda () (claude-manager-resume id))))
         (let* ((claude-id (claude-manager-uuid))
                (id (claude-manager-bench--seed-remote claude-id)))
           (claude-manager-remote-test-spawn-orphan claude-id)
           (claude-manager-bench--time
            "retomar remoto, huérfano" delay
            (lambda () (claude-manager-resume id))))
         (let* ((claude-id (claude-manager-uuid))
                (id (claude-manager-bench--seed-remote claude-id)))
           (claude-manager-remote-test-spawn-orphan claude-id)
           (puthash id (float-time) claude-manager-core--killed-at)
           (claude-manager-bench--time
            "retomar remoto, en la gracia" delay
            (lambda () (claude-manager-resume id))))))))
  ;; Verify the keychain password.
  (claude-manager-bench--remote
      '("SSH_STUB_UNAME=Darwin" "SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=locked"
        "SSH_STUB_KEYCHAIN_PASSWORD=Zq7-correct-pw")
    (let ((password-cache t) (password-cache-expiry 60))
      (claude-manager-remote-core-test-ui "Zq7-correct-pw" t
        (claude-manager-bench--each-delay
         (lambda (delay)
           (password-cache-remove claude-manager-remote-core-test--password-key)
           (claude-manager-bench--time
            "crear remoto, llavero bloqueado" delay
            (lambda () (claude-manager-remote-core-test-create "mac")))))
        (password-cache-remove claude-manager-remote-core-test--password-key))))
  (claude-manager-bench--report))

(ert-deftest claude-manager-bench-local-blocking ()
  "Local resume: how long the call blocks; local transcript read."
  :tags '(:bench)
  (setq claude-manager-bench--results nil)
  (claude-manager-core-test-with
    (claude-manager-test-with-real-timers
      (let* ((home (getenv "HOME"))
             (stub-dir (claude-manager-test-make-socket-dir))
             (_ (claude-manager-bench--wrapper stub-dir "claude"
                                               claude-manager-test-agents-stub))
             (exec-path (cons stub-dir exec-path))
             (process-environment
              (cons (concat "PATH=" stub-dir ":" (getenv "PATH"))
                    process-environment))
             (dir (make-temp-file "cm-bench-proj" t)))
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
          (claude-manager-bench--no-launch
            (claude-manager-bench--each-delay
             (lambda (delay)
               (dolist (bg '(nil t))
                 (clrhash claude-manager--registry)
                 (setq claude-manager-core--started nil)
                 (let ((id (claude-manager-uuid)))
                   (claude-manager-registry-save
                    (list (make-claude-manager-session
                           :id id :claude-session-id claude-manager-test-bg-claude-id
                           :dir dir :tags '("bench") :created 1700000000.0
                           :state 'idle)))
                   (claude-manager-startup)
                   (if bg
                       (claude-manager-test-agents-install home "background-pretty")
                     (claude-manager-test-agents-write home "[]"))
                   (claude-manager-bench--time
                    (if bg "retomar local, segundo plano" "retomar local, nada vivo")
                    delay
                    (lambda () (claude-manager-resume id))))))))))
      ;; Local transcript of 2 MiB: no stub delay applies.
      (let ((file (make-temp-file "cm-bench-transcript" nil ".jsonl"))
            (line (with-temp-buffer
                    (insert-file-contents
                     (expand-file-name "fixtures/transcripts/usage-main.jsonl"
                                       claude-manager-test-dir))
                    (buffer-string))))
        (with-temp-file file
          (while (< (buffer-size) (* 2 1024 1024)) (insert line)))
        (dotimes (_ (claude-manager-bench--reps))
          (claude-manager-bench--time
           "leer transcript local 2 MiB" 0
           (lambda () (should (claude-manager-naming-read-transcript file)))))
        (delete-file file))))
  (claude-manager-bench--report))

(provide 'claude-manager-blocking-bench-test)
;;; claude-manager-blocking-bench-test.el ends here
