;;; claude-manager-remote-preflight-test.el --- Integration tests of claude-manager-remote.el  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T38 (quote round trip), T41-T60 (preflight and password verification),
;; T13-T20 of resume-background-session (:background of the preflight),
;; T63 (remote hook command), T65-T70 (asynchronous title read), all against
;; the fake remote of claude-manager-remote-test-helper.el (test/bin/ssh-stub).
;;
;; The interface of claude-manager-remote.el these tests pin down is
;; documented at the top of claude-manager-remote-test.el.  Remember: REMOTE
;; is a plist (:user :host :port :path); these tests build it by hand with
;; host "testhost" so they do not depend on `--parse'.
;;
;; Test-only conventions:
;; - Programs hidden or exposed on the fake remote come from
;;   `claude-manager-remote-test-with' (:hide, :programs, :login-programs).
;; - Stub processes are recognised by SSH_STUB_LOG in their environment.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-remote nil t)

(defvar claude-manager-remote--title-timeout)
(defvar claude-manager-run-at-time-function)

(defconst claude-manager-remote-preflight-test--id
  "11111111-2222-3333-4444-555555555555")

(defconst claude-manager-remote-preflight-test--darwin-programs
  '("uname" "claude" "git" "security"))

(defconst claude-manager-remote-preflight-test--no-auth "SSH_STUB_AUTH"
  "A bare variable name in :env unsets it: the fake claude is logged out.")

(defun claude-manager-remote-preflight-test--remote (&optional path)
  "REMOTE plist for the fake host, with PATH (default the remote HOME)."
  (list :user nil :host "testhost" :port nil
        :path (or path claude-manager-remote-test-home)))

(defun claude-manager-remote-preflight-test--preflight (&optional path resume id)
  "Run the asynchronous preflight and wait for its callback, in real time.
Return the plist it gives; signal a `user-error' with its text if it fails."
  (let* ((calls nil)
         (proc (claude-manager-remote--preflight
                (claude-manager-remote-preflight-test--remote path)
                (or id claude-manager-remote-preflight-test--id)
                resume nil
                (lambda (&rest args) (push args calls)))))
    (should (processp proc))
    (should (claude-manager-test-wait-until (lambda () calls) 30))
    (claude-manager-test-settle 0.02)
    (should (= 1 (length calls)))
    (pcase (car calls)
      (`(,plist ,err)
       (if err (user-error "%s" err) plist)))))

(defun claude-manager-remote-preflight-test--error (&optional path resume)
  "Run a preflight expected to fail; return the `user-error' message."
  (cadr (should-error (claude-manager-remote-preflight-test--preflight path resume)
                      :type 'user-error)))

(defun claude-manager-remote-preflight-test--stub-pids ()
  "Pids of live processes started with this test's SSH_STUB_LOG."
  (let ((needle (concat "SSH_STUB_LOG=" claude-manager-remote-test-log "\0"))
        pids)
    (dolist (pid (list-system-processes))
      (let ((env (claude-manager-remote-test--read-file
                  (format "/proc/%d/environ" pid))))
        (when (and env (not (= pid (emacs-pid)))
                   (string-match-p (regexp-quote needle) (concat env "\0"))
                   (claude-manager-remote-test-process-alive-p pid))
          (push pid pids))))
    pids))

(defun claude-manager-remote-preflight-test--socket-dir ()
  (claude-manager-remote-test-file ".cache/claude-manager"))

(defun claude-manager-remote-preflight-test--spawn-session-id-orphan (id)
  "Start a detached fake claude with `--session-id ID'; return its pgid."
  (let ((process-environment
         (cons (concat "HOME=" claude-manager-remote-test-home)
               process-environment)))
    (call-process "sh" nil nil nil "-c"
                  "setsid \"$@\" </dev/null >/dev/null 2>&1 &"
                  "spawn" "sh" "-c" "while :; do sleep 0.2; done"
                  "claude" "--session-id" id))
  (let ((deadline (+ (float-time) 3)) pgid)
    (while (and (not pgid) (< (float-time) deadline))
      (dolist (pid (list-system-processes))
        (let ((cl (claude-manager-remote-test--cmdline pid)))
          (when (and cl (equal (last cl 3) (list "claude" "--session-id" id))
                     (equal (car cl) "sh"))
            (setq pgid (alist-get 'pgrp (process-attributes pid))))))
      (unless pgid (sleep-for 0.02)))
    (unless pgid (error "Orphan for %s did not start" id))
    (push pgid claude-manager-remote-test--orphans)
    pgid))

;;; Quoting (3.2)

(ert-deftest claude-manager-remote-quote-survives-a-posix-shell-round-trip ()
  :tags '(:integration)
  (let* ((words (list "" "con espacios" "it's" "dos \"comillas\"" "$HOME $(x)"
                      "`back`" "back\\slash" "line1\nline2" "café 日本"
                      "-leading" "*" "~" "~/x" "a;b&c|d"))
         (script (concat "printf '%s\\000' "
                         (mapconcat #'claude-manager-remote--quote words " ")))
         (out (let ((coding-system-for-read 'utf-8)
                    (coding-system-for-write 'utf-8))
                (with-temp-buffer
                  (call-process "sh" nil t nil "-c"
                                (encode-coding-string script 'utf-8))
                  (buffer-string)))))
    (should (equal (butlast (split-string out "\0")) words))))

;;; Preflight (3.4)

(ert-deftest claude-manager-remote-preflight-reports-programs-dir-home-and-auth-in-one-ssh-call ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--preflight)))
      (should (equal (plist-get r :os) "Linux"))
      (should (equal (plist-get r :claude)
                     (expand-file-name "claude" claude-manager-remote-test-bin)))
      (dolist (key '(:jq :timeout :nc))
        (should (file-name-absolute-p (plist-get r key)))
        (should (file-executable-p (plist-get r key))))
      (should-not (plist-member r :base64))
      (should (equal (file-name-nondirectory (plist-get r :jq)) "jq"))
      (should (equal (file-name-nondirectory (plist-get r :nc)) "nc"))
      (should (equal (file-truename (plist-get r :dir))
                     (file-truename claude-manager-remote-test-home)))
      (should (equal (file-truename (plist-get r :home))
                     (file-truename claude-manager-remote-test-home)))
      (should (eq (plist-get r :auth) 'ok))
      (should (null (plist-get r :security))))
    (let ((calls (claude-manager-remote-test-calls)))
      (should (= 1 (length calls)))
      (let ((argv (plist-get (car calls) :argv)))
        (should (member "BatchMode=yes" argv))
        (should (cl-some (lambda (a) (string-prefix-p "ConnectTimeout=" a)) argv))
        (should (member "testhost" argv))
        (should-not (member "-tt" argv))))))

(ert-deftest claude-manager-remote-preflight-names-host-and-jq-when-jq-is-missing ()
  :tags '(:integration)
  (claude-manager-remote-test-with :hide '("jq")
    (let ((msg (claude-manager-remote-preflight-test--error)))
      (should (string-match-p "testhost" msg))
      (should (string-match-p "jq" msg)))))

(ert-deftest claude-manager-remote-preflight-passes-a-host-without-base64 ()
  :tags '(:integration)
  (claude-manager-remote-test-with :hide '("base64")
    (let ((r (claude-manager-remote-preflight-test--preflight)))
      (should (eq (plist-get r :auth) 'ok))
      (should (file-executable-p (plist-get r :jq)))
      (should (file-executable-p (plist-get r :timeout)))
      (should (file-executable-p (plist-get r :nc)))
      (should-not (plist-member r :base64)))))

(ert-deftest claude-manager-remote-preflight-names-every-missing-program ()
  :tags '(:integration)
  (dolist (name '("timeout" "nc"))
    (claude-manager-remote-test-with :hide (list name)
      (let ((msg (claude-manager-remote-preflight-test--error)))
        (should (string-match-p "testhost" msg))
        (should (string-match-p (regexp-quote name) msg)))))
  (claude-manager-remote-test-with :programs '("uname" "git")
    (let ((msg (claude-manager-remote-preflight-test--error)))
      (should (string-match-p "claude" msg)))))

(ert-deftest claude-manager-remote-preflight-names-all-missing-programs-in-one-error ()
  :tags '(:integration)
  (claude-manager-remote-test-with :hide '("jq" "timeout" "base64")
    (let ((msg (claude-manager-remote-preflight-test--error)))
      (should (string-match-p "jq" msg))
      (should (string-match-p "timeout" msg))
      (should-not (string-match-p "base64" msg)))))

(ert-deftest claude-manager-remote-preflight-rejects-an-nc-without-unix-socket-support ()
  :tags '(:integration)
  (claude-manager-remote-test-with :programs '("uname" "claude" "git" "nc")
    (let ((msg (claude-manager-remote-preflight-test--error)))
      (should (string-match-p "testhost" msg))
      (should (string-match-p "nc" msg)))))

(ert-deftest claude-manager-remote-preflight-finds-claude-that-is-only-on-the-login-path ()
  :tags '(:integration)
  (claude-manager-remote-test-with :programs '("uname" "git")
                                   :login-programs '("claude")
                                   :env '("SSH_STUB_MOTD=Bienvenido = al host")
    (let ((r (claude-manager-remote-preflight-test--preflight)))
      (should (equal (plist-get r :claude)
                     (expand-file-name "claude"
                                       claude-manager-remote-test-login-bin))))))

(ert-deftest claude-manager-remote-preflight-gives-up-on-a-silent-host-within-ten-seconds ()
  :tags '(:integration :slow)
  (claude-manager-remote-test-with :env '("SSH_STUB_SLEEP=30")
    (let* ((start (float-time))
           (msg (claude-manager-remote-preflight-test--error))
           (elapsed (- (float-time) start)))
      (should (string-match-p "testhost" msg))
      (should (< elapsed 10.5))
      (claude-manager-test-settle 0.5)
      (should-not (claude-manager-remote-preflight-test--stub-pids)))))

(ert-deftest claude-manager-remote-preflight-fails-fast-naming-the-host-when-ssh-exits-255 ()
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_EXIT=255")
    (let* ((start (float-time))
           (msg (claude-manager-remote-preflight-test--error)))
      (should (string-match-p "testhost" msg))
      (should (< (- (float-time) start) 5)))))

(ert-deftest claude-manager-remote-preflight-names-a-missing-directory ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((dir (claude-manager-remote-test-file "no-existe"))
           (msg (claude-manager-remote-preflight-test--error dir)))
      (should (string-match-p (regexp-quote dir) msg)))))

(ert-deftest claude-manager-remote-preflight-rejects-a-regular-file-as-directory ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((file (claude-manager-remote-test-file "archivo.txt")))
      (write-region "x" nil file nil 'silent)
      (let ((msg (claude-manager-remote-preflight-test--error file)))
        (should (string-match-p (regexp-quote file) msg))))))

(ert-deftest claude-manager-remote-preflight-returns-directories-with-special-characters-exactly ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((dir (claude-manager-remote-test-file "pro yecto's $x \"q\""))
           (real (claude-manager-remote-test-file "real dir")))
      (make-directory dir t)
      (make-directory real t)
      (make-symbolic-link real (claude-manager-remote-test-file "enlace"))
      (should (equal (plist-get (claude-manager-remote-preflight-test--preflight dir)
                                :dir)
                     (file-truename dir)))
      (should (equal (plist-get (claude-manager-remote-preflight-test--preflight
                                 (claude-manager-remote-test-file "enlace"))
                                :dir)
                     (file-truename real))))))

(ert-deftest claude-manager-remote-preflight-returns-the-git-toplevel-or-nothing ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((repo (claude-manager-remote-test-make-repo "mi repo" '("lisp")))
           (outside (claude-manager-remote-test-file "fuera")))
      (make-directory outside t)
      (should (equal (plist-get (claude-manager-remote-preflight-test--preflight
                                 (expand-file-name "lisp" repo))
                                :toplevel)
                     (file-truename repo)))
      (should (null (plist-get (claude-manager-remote-preflight-test--preflight
                                outside)
                               :toplevel))))))

(ert-deftest claude-manager-remote-preflight-creates-the-socket-directory-private ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((dir (claude-manager-remote-preflight-test--socket-dir)))
      (should-not (file-exists-p dir))
      (claude-manager-remote-preflight-test--preflight)
      (should (file-directory-p dir))
      (should (= (file-modes dir) #o700)))))

(ert-deftest claude-manager-remote-preflight-tightens-an-existing-socket-directory ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((dir (claude-manager-remote-preflight-test--socket-dir)))
      (make-directory dir t)
      (set-file-modes dir #o755)
      (claude-manager-remote-preflight-test--preflight)
      (should (= (file-modes dir) #o700)))))

(ert-deftest claude-manager-remote-preflight-removes-stale-sockets-of-the-conversation-only ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((dir (claude-manager-remote-preflight-test--socket-dir))
           (id claude-manager-remote-preflight-test--id)
           (mine (expand-file-name (concat id "-aaaaaaaa.sock") dir))
           (mine2 (expand-file-name (concat id "-bbbbbbbb.sock") dir))
           (other (expand-file-name "99999999-2222-3333-4444-555555555555-cccccccc.sock"
                                    dir)))
      (make-directory dir t)
      (dolist (f (list mine mine2 other)) (write-region "" nil f nil 'silent))
      (claude-manager-remote-preflight-test--preflight nil t)
      (should-not (file-exists-p mine))
      (should-not (file-exists-p mine2))
      (should (file-exists-p other)))))

(ert-deftest claude-manager-remote-preflight-reports-a-live-orphan-of-the-conversation ()
  :tags '(:integration)
  (let ((id claude-manager-remote-preflight-test--id))
    (claude-manager-remote-test-with
      (let ((pgid (claude-manager-remote-test-spawn-orphan id)))
        (should (eql (plist-get (claude-manager-remote-preflight-test--preflight
                                 nil t)
                                :orphan)
                     pgid))))
    (claude-manager-remote-test-with
      (let ((pgid (claude-manager-remote-preflight-test--spawn-session-id-orphan id)))
        (should (eql (plist-get (claude-manager-remote-preflight-test--preflight
                                 nil t)
                                :orphan)
                     pgid))))))

(ert-deftest claude-manager-remote-preflight-reports-no-orphan-when-none-is-alive ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (null (plist-get (claude-manager-remote-preflight-test--preflight nil t)
                             :orphan)))))

(ert-deftest claude-manager-remote-preflight-does-not-confuse-ids-sharing-a-prefix ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-spawn-orphan
     (concat claude-manager-remote-preflight-test--id "-otra"))
    (should (null (plist-get (claude-manager-remote-preflight-test--preflight nil t)
                             :orphan)))))

(ert-deftest claude-manager-remote-preflight-keeps-the-socket-of-a-live-session ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((id claude-manager-remote-preflight-test--id)
           (dir (claude-manager-remote-preflight-test--socket-dir))
           (sock (expand-file-name (concat id "-aaaaaaaa.sock") dir)))
      (make-directory dir t)
      (write-region "" nil sock nil 'silent)
      (claude-manager-remote-test-spawn-orphan id)
      (claude-manager-remote-preflight-test--preflight nil t)
      (should (file-exists-p sock)))))

(ert-deftest claude-manager-remote-preflight-says-claude-is-not-logged-in-when-auth-is-none ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    :env (list claude-manager-remote-preflight-test--no-auth)
    (should (equal (claude-manager-remote-preflight-test--error)
                   "Claude Code is not logged in on testhost"))))

(ert-deftest claude-manager-remote-preflight-decides-auth-by-logged-in-not-by-exit-code ()
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_AUTH_EXIT=1")
    (should (eq (plist-get (claude-manager-remote-preflight-test--preflight)
                           :auth)
                'ok)))
  (claude-manager-remote-test-with
    :env (list claude-manager-remote-preflight-test--no-auth
               "SSH_STUB_AUTH_EXIT=0")
    (should (equal (claude-manager-remote-preflight-test--error)
                   "Claude Code is not logged in on testhost"))))

(ert-deftest claude-manager-remote-preflight-unlocks-the-open-keychain-on-darwin-before-checking-auth ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-remote-preflight-test--darwin-programs
    :env (list "SSH_STUB_UNAME=Darwin" "SSH_STUB_KEYCHAIN=open"
               "SSH_STUB_SECURITY_EXIT=1"
               claude-manager-remote-preflight-test--no-auth)
    (let ((r (claude-manager-remote-preflight-test--preflight)))
      (should (eq (plist-get r :auth) 'ok))
      (should (equal (plist-get r :os) "Darwin"))
      (should (equal (file-name-nondirectory (plist-get r :security)) "security")))
    (let ((log (claude-manager-remote-test-read ".stub-keychain/log")))
      (should (string-match-p "stdin-bytes=0 open" log)))
    (should (= 1 (length (claude-manager-remote-test-calls))))))

(ert-deftest claude-manager-remote-preflight-returns-locked-when-the-darwin-keychain-stays-locked ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-remote-preflight-test--darwin-programs
    :env (list "SSH_STUB_UNAME=Darwin" "SSH_STUB_KEYCHAIN=locked"
               "SSH_STUB_KEYCHAIN_PASSWORD=secreto"
               claude-manager-remote-preflight-test--no-auth)
    (should (eq (plist-get (claude-manager-remote-preflight-test--preflight)
                           :auth)
                'locked))))

(ert-deftest claude-manager-remote-preflight-names-security-when-darwin-lacks-it ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    :env '("SSH_STUB_UNAME=Darwin")
    (let ((msg (claude-manager-remote-preflight-test--error)))
      (should (string-match-p "testhost" msg))
      (should (string-match-p "security" msg)))))

(ert-deftest claude-manager-remote-preflight-never-calls-security-on-linux ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-remote-preflight-test--darwin-programs
    :env '("SSH_STUB_KEYCHAIN=open")
    (claude-manager-remote-preflight-test--preflight)
    (should-not (file-exists-p (claude-manager-remote-test-file
                                ".stub-keychain/log")))))

;;; Password verification (3.5)

(defun claude-manager-remote-preflight-test--locked-env (password)
  "Stub environment of a locked macOS keychain whose password is PASSWORD."
  (list "SSH_STUB_UNAME=Darwin" "SSH_STUB_KEYCHAIN=locked"
        (concat "SSH_STUB_KEYCHAIN_PASSWORD="
                (encode-coding-string password 'utf-8))
        claude-manager-remote-preflight-test--no-auth))

(defun claude-manager-remote-preflight-test--verify (password)
  "Verify PASSWORD against the fake host, in real time; return what the callback got.
The callback must run exactly once; its arguments come back as a list."
  (let* ((calls nil)
         (proc (claude-manager-remote--verify-password
                (claude-manager-remote-preflight-test--remote) password
                (lambda (&rest args) (push args calls)))))
    (ignore proc)
    (should (claude-manager-test-wait-until (lambda () calls) 30))
    (claude-manager-test-settle 0.05)
    (should (= 1 (length calls)))
    (car calls)))

(ert-deftest claude-manager-remote-verify-password-accepts-the-right-password-sent-on-stdin ()
  "The callback gets (t); the password reached security by stdin and is in no argv."
  :tags '(:integration)
  (dolist (pw '("secreto" "p'a$s \"w\" \\ ord ñ日"))
    (claude-manager-remote-test-with
      :programs claude-manager-remote-preflight-test--darwin-programs
      :env (claude-manager-remote-preflight-test--locked-env pw)
      (should (equal '(t) (claude-manager-remote-preflight-test--verify pw)))
      ;; The fake security saw exactly the password's bytes and matched.
      (should (string-match-p
               (format "stdin-bytes=%d match" (string-bytes pw))
               (claude-manager-remote-test-read ".stub-keychain/log")))
      (dolist (call (claude-manager-remote-test-calls))
        (should-not (cl-some (lambda (a) (string-match-p (regexp-quote pw) a))
                             (plist-get call :argv)))))))

(ert-deftest claude-manager-remote-verify-password-rejects-a-wrong-password ()
  "The callback gets (nil)."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-remote-preflight-test--darwin-programs
    :env (claude-manager-remote-preflight-test--locked-env "secreto")
    (should (equal '(nil) (claude-manager-remote-preflight-test--verify "equivocada")))
    (should (string-match-p "no-match"
                            (claude-manager-remote-test-read
                             ".stub-keychain/log")))))

(ert-deftest claude-manager-remote-verify-password-returns-at-once-and-answers-later ()
  "The call returns in < 50 ms while the host takes 1 s; the callback runs once, with (t)."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-remote-preflight-test--darwin-programs
    :env (claude-manager-remote-preflight-test--locked-env "secreto")
    (claude-manager-remote-test-set-delay 1)
    (let* ((calls nil)
           (t0 (float-time))
           (_ (claude-manager-remote--verify-password
               (claude-manager-remote-preflight-test--remote) "secreto"
               (lambda (&rest args) (push args calls))))
           (elapsed (- (float-time) t0)))
      (should (< elapsed 0.05))
      (should (null calls))
      (should (claude-manager-test-wait-until (lambda () calls) 10))
      (claude-manager-test-settle 0.1)
      (should (equal '((t)) calls)))))

(ert-deftest claude-manager-remote-verify-password-gives-up-on-a-silent-host-at-the-timeout-on-the-fake-clock ()
  "T39: no answer at 9.9 s; at 10 s the callback gets (nil), once; the stub is gone."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-remote-preflight-test--darwin-programs
    :env '("SSH_STUB_SLEEP=30")
    (claude-manager-test-with-clock 1000.0
      (let* ((calls nil)
             (_ (claude-manager-remote--verify-password
                 (claude-manager-remote-preflight-test--remote) "secreto"
                 (lambda (&rest args) (push args calls))))
             (pid (progn
                    (should (claude-manager-test-wait-until
                             (lambda () (claude-manager-remote-test-calls)) 5))
                    (plist-get (car (claude-manager-remote-test-calls)) :pid))))
        (should (claude-manager-remote-test-process-alive-p pid))
        (claude-manager-test-advance-clock 9.9)
        (should (null calls))
        (should (claude-manager-remote-test-process-alive-p pid))
        (claude-manager-test-advance-clock 0.2)
        (should (equal '((nil)) calls))
        (should (claude-manager-test-wait-until
                 (lambda () (not (claude-manager-remote-test-process-alive-p pid)))
                 2))
        (claude-manager-test-settle 0.1)
        (should (= 1 (length calls)))
        (should-not (claude-manager-remote-preflight-test--stub-pids))))))

;;; Remote hook command (4.2)

(defun claude-manager-remote-preflight-test--command (preflight)
  "First hook command of the remote settings JSON built from PREFLIGHT."
  (let* ((json (claude-manager-remote--settings
                claude-manager-remote-preflight-test--id
                "/r/.cache/s o'.sock" preflight))
         (obj (json-parse-string json :object-type 'alist :array-type 'list))
         (entry (cadr (car (alist-get 'hooks obj)))))
    (alist-get 'command (car (alist-get 'hooks entry)))))

(ert-deftest claude-manager-remote-hook-command-runs-the-embedded-script-with-given-programs ()
  :tags '(:integration)
  (let* ((rec-dir (claude-manager-test-make-socket-dir))
         (rec (expand-file-name "argv" rec-dir))
         (preflight (list :os "Linux" :claude "/r/c l/claude"
                          :jq "/o p/it's/jq"
                          :timeout "/o p/it's/timeout" :nc "/o p/it's/nc"
                          :home "/r" :dir "/r/p" :auth 'ok))
         (command (claude-manager-remote-preflight-test--command preflight))
         (script-file (expand-file-name
                       "../bin/claude-manager-hook" claude-manager-test-dir)))
    (with-temp-file (expand-file-name "sh" rec-dir)
      (insert "#!/bin/sh\n: > \"$REC\"\nfor a in \"$@\"; do printf '%s\\000' \"$a\" >> \"$REC\"; done\n"))
    (set-file-modes (expand-file-name "sh" rec-dir) #o755)
    (let ((process-environment (append (list (concat "PATH=" rec-dir)
                                             (concat "REC=" rec))
                                       process-environment)))
      (should (eql 0 (call-process "/bin/sh" nil nil nil "-c" command))))
    (let* ((raw (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert-file-contents-literally rec)
                  (decode-coding-string (buffer-string) 'utf-8)))
           (argv (butlast (split-string raw "\0")))
           (script (with-temp-buffer
                     (insert-file-contents script-file)
                     (buffer-string))))
      (should (equal (car argv) "-c"))
      (should (equal (nth 1 argv) script))
      (should (equal (nthcdr 2 argv)
                     (list "claude-manager-hook"
                           claude-manager-remote-preflight-test--id
                           "/r/.cache/s o'.sock"
                           "/o p/it's/jq" "/o p/it's/timeout"
                           "/o p/it's/nc"))))))

;;; Asynchronous title read (6.1)

(defun claude-manager-remote-preflight-test--read-title (path &optional timeout)
  "Run `--read-transcript' on remote PATH; wait up to TIMEOUT s for the callback.
Return the list of callback invocations, each a one-element list (TITLE)."
  (let (results)
    (claude-manager-remote--read-transcript
     (claude-manager-remote-preflight-test--remote "/")
     path
     (lambda (r) (push (list (plist-get r :title)) results)))
    (claude-manager-test-wait-until (lambda () results) (or timeout 10))
    (claude-manager-test-settle 0.3)
    results))

(defun claude-manager-remote-preflight-test--install-transcript (fixture &optional name)
  "Copy transcript FIXTURE into the remote HOME as NAME; return its path."
  (let ((dest (claude-manager-remote-test-file (or name "t.jsonl"))))
    (make-directory (file-name-directory dest) t)
    (copy-file (expand-file-name (concat "fixtures/transcripts/" fixture)
                                 claude-manager-test-dir)
               dest t)
    dest))

(ert-deftest claude-manager-remote-read-transcript-title-returns-the-title-of-a-transcript ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--read-title
              (claude-manager-remote-preflight-test--install-transcript
               "single-title.jsonl"))))
      (should (= 1 (length r)))
      (should (stringp (caar r))))))

(ert-deftest claude-manager-remote-read-transcript-title-returns-the-last-title ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (equal (claude-manager-remote-preflight-test--read-title
                    (claude-manager-remote-preflight-test--install-transcript
                     "several-titles.jsonl"))
                   '(("Titulo final"))))))

(ert-deftest claude-manager-remote-read-transcript-title-decodes-non-ascii-titles ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (equal (claude-manager-remote-preflight-test--read-title
                    (claude-manager-remote-preflight-test--install-transcript
                     "non-ascii-title.jsonl"))
                   '(("Diseño de estados 日本"))))))

(ert-deftest claude-manager-remote-read-transcript-title-calls-back-with-nil-when-there-is-no-title ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (equal (claude-manager-remote-preflight-test--read-title
                    (claude-manager-remote-preflight-test--install-transcript
                     "no-title.jsonl"))
                   '((nil))))))

(ert-deftest claude-manager-remote-read-transcript-title-calls-back-with-nil-when-the-file-is-missing ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (equal (claude-manager-remote-preflight-test--read-title
                    (claude-manager-remote-test-file "no-existe.jsonl"))
                   '((nil))))))

(ert-deftest claude-manager-remote-read-transcript-title-calls-back-with-nil-when-ssh-fails ()
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_EXIT=255")
    (should (equal (claude-manager-remote-preflight-test--read-title
                    (claude-manager-remote-preflight-test--install-transcript
                     "single-title.jsonl"))
                   '((nil))))))

(ert-deftest claude-manager-remote-read-transcript-title-returns-without-waiting-for-a-slow-host ()
  "T79: the call returns at once; the title timeout, moved on the fake clock, ends the read."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (claude-manager-remote-test-with :env '("SSH_STUB_SLEEP=5")
        (let* (results
               (path (claude-manager-remote-preflight-test--install-transcript
                      "single-title.jsonl"))
               (start (float-time)))
          (claude-manager-remote--read-transcript
           (claude-manager-remote-preflight-test--remote "/") path
           (lambda (r) (push (list (plist-get r :title)) results)))
          (should (< (- (float-time) start) 0.05))
          (should (null results))
          (should (claude-manager-test-wait-until
                   (lambda () (claude-manager-remote-preflight-test--stub-pids)) 3))
          (claude-manager-test-advance-clock claude-manager-remote--title-timeout)
          (should (claude-manager-test-wait-until (lambda () results) 2))
          (should (equal results '((nil))))
          (should (claude-manager-test-wait-until
                   (lambda () (null (claude-manager-remote-preflight-test--stub-pids)))
                   2))
          (should (< (- (float-time) start) 2)))))))

(ert-deftest claude-manager-remote-read-transcript-title-is-cut-at-the-title-timeout-on-the-fake-clock ()
  "T77: a stub that sleeps 25 s is killed at the title timeout, not before; one callback with nil."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (claude-manager-remote-test-with :env '("SSH_STUB_SLEEP=25")
        (let* (results
               (calls 0)
               (path (claude-manager-remote-preflight-test--install-transcript
                      "single-title.jsonl"))
               (start (float-time)))
          (claude-manager-remote--read-transcript
           (claude-manager-remote-preflight-test--remote "/") path
           (lambda (r) (cl-incf calls) (push (list (plist-get r :title)) results)))
          (should (claude-manager-test-wait-until
                   (lambda () (claude-manager-remote-preflight-test--stub-pids)) 3))
          (claude-manager-test-advance-clock
           (- claude-manager-remote--title-timeout 0.1))
          (claude-manager-test-settle 0.2)
          (should (null results))
          (should (claude-manager-remote-preflight-test--stub-pids))
          (claude-manager-test-advance-clock 0.1)
          (should (claude-manager-test-wait-until (lambda () results) 2))
          (should (equal results '((nil))))
          (should (= 1 calls))
          (should (claude-manager-test-wait-until
                   (lambda () (null (claude-manager-remote-preflight-test--stub-pids)))
                   2))
          (claude-manager-test-advance-clock 30)
          (claude-manager-test-settle 0.2)
          (should (= 1 calls))
          (should (< (- (float-time) start) 3)))))))

(ert-deftest claude-manager-remote-read-transcript-title-leaves-no-fake-timer-after-a-normal-answer ()
  "T78: once ssh answers, the timeout timer is cancelled and never calls back again."
  :tags '(:integration)
  (with-timeout (30 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (claude-manager-remote-test-with
        (let* (results
               (path (claude-manager-remote-preflight-test--install-transcript
                      "single-title.jsonl")))
          (claude-manager-remote--read-transcript
           (claude-manager-remote-preflight-test--remote "/") path
           (lambda (r) (push (list (plist-get r :title)) results)))
          (should (claude-manager-test-wait-until (lambda () results) 5))
          (should (null (claude-manager-test-fake-timers)))
          (claude-manager-test-advance-clock
           (1+ claude-manager-remote--title-timeout))
          (claude-manager-test-settle 0.2)
          (should (= 1 (length results)))
          (should (stringp (caar results))))))))

(ert-deftest claude-manager-remote-read-transcript-title-kills-an-unresponsive-ssh-and-calls-back-once-with-nil ()
  :tags '(:integration :slow)
  (should (eq #'run-at-time claude-manager-run-at-time-function))
  (claude-manager-remote-test-with :env '("SSH_STUB_SLEEP=25")
    (let* (results
           (path (claude-manager-remote-preflight-test--install-transcript
                  "single-title.jsonl"))
           (start (float-time)))
      (claude-manager-remote--read-transcript
       (claude-manager-remote-preflight-test--remote "/") path
       (lambda (r) (push (list (plist-get r :title)) results)))
      (should (claude-manager-test-wait-until (lambda () results) 20))
      (should (< (- (float-time) start) 16))
      (claude-manager-test-settle 1.0)
      (should (equal results '((nil))))
      (should-not (claude-manager-remote-preflight-test--stub-pids)))))

(ert-deftest claude-manager-remote-read-transcript-title-handles-odd-paths-in-batch-mode-without-tramp ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((path (claude-manager-remote-preflight-test--install-transcript
                 "several-titles.jsonl" "dir con 'comilla/t r.jsonl")))
      (should (equal (claude-manager-remote-preflight-test--read-title path)
                     '(("Titulo final"))))
      (let ((argv (plist-get (car (last (claude-manager-remote-test-calls)))
                             :argv)))
        (should (member "BatchMode=yes" argv))
        (should (member "testhost" argv)))
      (should (null (tramp-list-connections))))))

(defun claude-manager-remote-preflight-test--write-big-transcript (path first last)
  "Write a transcript over 2 MiB to PATH with title FIRST at the top, LAST at the end.
Either may be nil.  The body is attachment lines, generated here."
  (with-temp-file path
    (when first
      (insert (format "{\"type\":\"ai-title\",\"aiTitle\":\"%s\"}\n" first)))
    (dotimes (_ 22)
      (insert (claude-manager-test-attachment-line 100000)))
    (when last
      (insert (format "{\"type\":\"ai-title\",\"aiTitle\":\"%s\"}\n" last)))))

(ert-deftest claude-manager-remote-read-transcript-title-finds-a-title-in-the-tail-of-a-big-transcript ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((path (claude-manager-remote-test-file "big.jsonl")))
      (claude-manager-remote-preflight-test--write-big-transcript
       path "Viejo" "Nuevo")
      (should (equal (claude-manager-remote-preflight-test--read-title path)
                     '(("Nuevo")))))))

(ert-deftest claude-manager-remote-read-transcript-title-reads-only-the-last-2-mib-of-a-big-transcript ()
  "A title only at the top of a transcript over 2 MiB, and a usage only there, are not found."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((path (claude-manager-remote-test-file "big.jsonl")))
      (claude-manager-remote-preflight-test--write-big-transcript
       path "Solo al principio" nil)
      (should (> (file-attribute-size (file-attributes path))
                 claude-manager-test-transcript-window))
      (should (equal (claude-manager-remote-preflight-test--read-title path)
                     '((nil)))))
    (let ((path (claude-manager-remote-test-file "big-usage.jsonl")))
      (claude-manager-test-write-transcript
       path (concat (claude-manager-test-main-line 1000)
                    (claude-manager-test-attachments 2200000)))
      (should (> (file-attribute-size (file-attributes path))
                 claude-manager-test-transcript-window))
      (let ((r (claude-manager-remote-preflight-test--read-usage path)))
        (should (= 1 (car r)))
        (should-not (cdr r))))))

(defun claude-manager-remote-preflight-test--read-usage (path)
  "Run `--read-transcript' on remote PATH; return (CALLS . USAGE-PLIST-or-nil)."
  (let (results)
    (claude-manager-remote--read-transcript
     (claude-manager-remote-preflight-test--remote "/") path
     (lambda (r) (push (list (plist-get r :usage)) results)))
    (claude-manager-test-wait-until (lambda () results) 10)
    (claude-manager-test-settle 0.3)
    (cons (length results) (car (car results)))))

(ert-deftest claude-manager-remote-read-transcript-returns-the-last-main-usage ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--read-usage
              (claude-manager-remote-preflight-test--install-transcript
               "usage-sidechain-last.jsonl"))))
      (should (= 1 (car r)))
      (should (= 50000 (plist-get (cdr r) :tokens))))))

(ert-deftest claude-manager-remote-read-transcript-gives-no-usage-for-a-missing-file-or-failing-ssh ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--read-usage
              (claude-manager-remote-test-file "no-existe.jsonl"))))
      (should (= 1 (car r)))
      (should-not (cdr r))))
  (claude-manager-remote-test-with :env '("SSH_STUB_EXIT=255")
    (let ((r (claude-manager-remote-preflight-test--read-usage
              (claude-manager-remote-preflight-test--install-transcript
               "usage-main.jsonl"))))
      (should (= 1 (car r)))
      (should-not (cdr r)))))

;;; Transcript window of 2 MiB, filtered on the host (add-panel-columns, D5)

(defun claude-manager-remote-preflight-test--read-all (path)
  "Run `--read-transcript' on PATH; return (CALLS . PLIST-of-the-first-callback)."
  (let (results)
    (claude-manager-remote--read-transcript
     (claude-manager-remote-preflight-test--remote "/") path
     (lambda (r) (push (list r) results)))
    (claude-manager-test-wait-until (lambda () results) 20)
    (claude-manager-test-settle 0.3)
    (cons (length results) (car (car results)))))

(defun claude-manager-remote-preflight-test--tokens (r)
  (plist-get (plist-get (cdr r) :usage) :tokens))

(defun claude-manager-remote-preflight-test--put (name text)
  "Write TEXT as transcript NAME in the remote HOME; return its path."
  (claude-manager-test-write-transcript (claude-manager-remote-test-file name) text))

(defconst claude-manager-remote-preflight-test--behind-attachments
  (concat (claude-manager-test-title-line "Remoto")
          (claude-manager-test-main-line 50000))
  "Title and main usage that a later large attachment pushes past 64 KiB.")

(ert-deftest claude-manager-remote-read-transcript-finds-title-and-usage-behind-large-attachments ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--read-all
              (claude-manager-remote-preflight-test--put
               "att.jsonl"
               (concat claude-manager-remote-preflight-test--behind-attachments
                       (claude-manager-test-attachments 100000)
                       (claude-manager-test-attachments 20000))))))
      (should (= 1 (car r)))
      (should (equal 50000 (claude-manager-remote-preflight-test--tokens r)))
      (should (equal "Remoto" (plist-get (cdr r) :title))))))

(ert-deftest claude-manager-remote-read-transcript-ignores-the-line-cut-by-the-window-start ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (dolist (offset '(0 1 2))
      (let ((r (claude-manager-remote-preflight-test--read-all
                (claude-manager-remote-preflight-test--put
                 "straddle.jsonl"
                 (claude-manager-test-straddling-transcript
                  999 offset
                  (concat (claude-manager-test-main-line 111)
                          (claude-manager-test-title-line "Tras el corte")))))))
        (should (= 1 (car r)))
        (should (equal 111 (claude-manager-remote-preflight-test--tokens r)))
        (should (equal "Tras el corte" (plist-get (cdr r) :title)))))))

(ert-deftest claude-manager-remote-read-transcript-keeps-the-newest-usage-of-many-assistant-lines ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--read-all
              (claude-manager-remote-preflight-test--put
               "many.jsonl"
               (concat (mapconcat #'claude-manager-test-main-line
                                  (number-sequence 1 250) "")
                       (claude-manager-test-title-line "Muchas")
                       (claude-manager-test-attachments 100000))))))
      (should (equal 250 (claude-manager-remote-preflight-test--tokens r)))
      (should (equal "Muchas" (plist-get (cdr r) :title))))))

(ert-deftest claude-manager-remote-read-transcript-finds-the-title-before-more-assistant-lines-than-the-usage-bound ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-remote-preflight-test--read-all
              (claude-manager-remote-preflight-test--put
               "title-first.jsonl"
               (concat (claude-manager-test-title-line "Primero")
                       (mapconcat #'claude-manager-test-main-line
                                  (number-sequence 1 250) "")
                       (claude-manager-test-attachments 100000))))))
      (should (equal "Primero" (plist-get (cdr r) :title)))
      (should (equal 250 (claude-manager-remote-preflight-test--tokens r))))))

(ert-deftest claude-manager-remote-read-transcript-makes-one-ssh-call-with-the-two-filter-pipelines ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((path (claude-manager-remote-preflight-test--put
                  "dir con 'comilla/t r.jsonl"
                  claude-manager-remote-preflight-test--behind-attachments))
           (_ (claude-manager-remote-preflight-test--read-all path))
           (calls (claude-manager-remote-test-calls))
           (command (car (last (plist-get (car calls) :argv))))
           (quoted (claude-manager-remote--quote path)))
      (should (= 1 (length calls)))
      (should (string-match-p
               (regexp-quote
                (format "tail -c 2097152 %s | LC_ALL=C grep -a '\"type\":\"ai-title\"' | tail -n 1"
                        quoted))
               command))
      (should (string-match-p
               (regexp-quote
                (format "tail -c 2097152 %s | LC_ALL=C grep -a '\"type\":\"assistant\"' | tail -n 200"
                        quoted))
               command)))))

(ert-deftest claude-manager-remote-read-transcript-keeps-the-title-when-the-filtered-output-reaches-2-mib ()
  "200 large main lines (over 2 MiB together) must not push the title out."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((pad (concat "{\"pad\":\"" (make-string 12000 ?x) "\","))
           (big (lambda (n)
                  (concat pad (substring (claude-manager-test-main-line n) 1))))
           (r (claude-manager-remote-preflight-test--read-all
               (claude-manager-remote-preflight-test--put
                "big-filtered.jsonl"
                (concat (mapconcat big (number-sequence 1 250) "")
                        (claude-manager-test-title-line "Con salida grande"))))))
      (should (= 1 (car r)))
      (should (equal "Con salida grande" (plist-get (cdr r) :title)))
      (should (equal 250 (claude-manager-remote-preflight-test--tokens r))))))

;;; Background sessions (resume-background-session S0, T13-T20)

(defun claude-manager-remote-preflight-test--bg (&optional resume)
  "Preflight of the background conversation (RESUME as in `--preflight')."
  (claude-manager-remote-preflight-test--preflight
   nil resume claude-manager-test-bg-claude-id))

(defun claude-manager-remote-preflight-test--without-background (plist)
  (cl-loop for (k v) on plist by #'cddr
           unless (memq k '(:background :background-claude-id))
           append (list k v)))

(defun claude-manager-remote-preflight-test--agents-calls ()
  (claude-manager-test-agents-calls-of claude-manager-remote-test-home "agents"))

(ert-deftest claude-manager-remote-preflight-reports-the-background-session-of-the-conversation-on-resume ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((baseline (claude-manager-remote-preflight-test--bg t)))
      (claude-manager-remote-test-agents-write
       (claude-manager-test-agents-list
        (claude-manager-test-agents-entry "background" claude-manager-test-bg-short-id
                                          claude-manager-test-bg-claude-id)))
      (let ((r (claude-manager-remote-preflight-test--bg t)))
        (should (equal claude-manager-test-bg-short-id (plist-get r :background)))
        (should (equal (claude-manager-remote-preflight-test--without-background
                        baseline)
                       (claude-manager-remote-preflight-test--without-background
                        r)))))))

(ert-deftest claude-manager-remote-preflight-reports-no-background-for-other-conversations ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-install "only-others")
    (let ((r (claude-manager-remote-preflight-test--bg t)))
      (should (plist-member r :background))
      (should-not (plist-get r :background)))))

(ert-deftest claude-manager-remote-preflight-ignores-a-claude-without-the-agents-command ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-install "background-pretty")
    (claude-manager-remote-test-agents-flag "agents-unsupported")
    (let ((r (claude-manager-remote-preflight-test--bg t)))
      (should (plist-member r :background))
      (should-not (plist-get r :background))
      (should (eq 'ok (plist-get r :auth))))))

(ert-deftest claude-manager-remote-preflight-ignores-agents-output-that-is-not-json ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-write "Sorry, this is not JSON\nat all\n")
    (let ((r (claude-manager-remote-preflight-test--bg t)))
      (should (plist-member r :background))
      (should-not (plist-get r :background))
      (should (eq 'ok (plist-get r :auth))))))

(ert-deftest claude-manager-remote-preflight-detects-pretty-printed-agents-output ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-install "background-pretty")
    (should (equal claude-manager-test-bg-short-id
                   (plist-get (claude-manager-remote-preflight-test--bg t)
                              :background)))))

(ert-deftest claude-manager-remote-preflight-does-not-query-agents-when-not-resuming ()
  "Guard: it passes before the feature exists."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-install "background-pretty")
    (let ((r (claude-manager-remote-preflight-test--bg nil)))
      (should-not (plist-get r :background))
      (should-not (claude-manager-remote-preflight-test--agents-calls)))))

(ert-deftest claude-manager-remote-preflight-drops-a-background-id-that-is-unsafe-for-a-shell ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-write
     (claude-manager-test-agents-list
      (claude-manager-test-agents-entry "background" "a;b"
                                        claude-manager-test-bg-claude-id)))
    (let ((r (claude-manager-remote-preflight-test--bg t)))
      (should (plist-member r :background))
      (should-not (plist-get r :background)))))

(ert-deftest claude-manager-remote-preflight-gives-up-on-a-hung-agents-query-without-failing ()
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-agents-install "background-pretty")
    (claude-manager-remote-test-agents-flag "agents-hang")
    (let* ((start (float-time))
           (r (claude-manager-remote-preflight-test--bg t))
           (elapsed (- (float-time) start)))
      (should (plist-member r :background))
      (should-not (plist-get r :background))
      (should (eq 'ok (plist-get r :auth)))
      (should (< elapsed 10)))))

;;; The preflight does not wait (non-blocking-session-ops, T36-T38)

(defvar claude-manager-remote--preflight-timeout)

(ert-deftest claude-manager-remote-preflight-returns-its-process-at-once-and-gives-the-same-plist-later ()
  "T36: the host takes 1 s; the call returns in under 50 ms; the callback gets what the synchronous call gave."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((calls nil))
      (claude-manager-remote-test-set-delay 1)
      (let* ((t0 (float-time))
             (proc (claude-manager-remote--preflight
                    (claude-manager-remote-preflight-test--remote)
                    claude-manager-remote-preflight-test--id nil nil
                    (lambda (&rest args) (push args calls))))
             (elapsed (- (float-time) t0)))
        (should (processp proc))
        (should (< elapsed 0.05))
        (should (process-live-p proc))
        (should (null calls)))
      (should (claude-manager-test-wait-until (lambda () calls) 10))
      (claude-manager-remote-test-set-delay nil)
      (let ((expected (claude-manager-remote-preflight-test--preflight)))
        (should (= 1 (length calls)))
        (should (equal (list expected nil) (car calls)))
        (should (eq 'ok (plist-get expected :auth)))))))

(ert-deftest claude-manager-remote-preflight-timeout-follows-the-fake-clock-and-is-read-when-called ()
  "T37: rebound to 3 s only around the call: nothing at 2.9 s, the error at 3 s, the stub gone, one callback."
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_SLEEP=30")
    (claude-manager-test-with-clock 1000.0
      (let* ((calls nil)
             (proc (let ((claude-manager-remote--preflight-timeout 3))
                     (claude-manager-remote--preflight
                      (claude-manager-remote-preflight-test--remote)
                      claude-manager-remote-preflight-test--id nil nil
                      (lambda (&rest args) (push args calls)))))
             (pid (process-id proc)))
        (should (process-live-p proc))
        (claude-manager-test-advance-clock 2.9)
        (should (null calls))
        (should (process-live-p proc))
        (claude-manager-test-advance-clock 0.2)
        (should (equal '((nil "testhost did not respond within 3 s")) calls))
        (should (claude-manager-test-wait-until
                 (lambda () (not (claude-manager-remote-test-process-alive-p pid)))
                 2))
        (claude-manager-test-settle 0.1)
        (should (= 1 (length calls)))
        (should-not (claude-manager-remote-preflight-test--stub-pids))))))

(ert-deftest claude-manager-remote-preflight-refuses-a-bad-id-or-a-hostile-host-at-once-without-a-process ()
  "T38: both are synchronous user-errors; no process, no ssh call, no callback."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((calls nil)
          (before (process-list)))
      (cl-flet ((cb (&rest args) (push args calls)))
        (should-error
         (claude-manager-remote--preflight
          (claude-manager-remote-preflight-test--remote) "no-es-un-id" nil nil #'cb)
         :type 'user-error)
        (should-error
         (claude-manager-remote--preflight
          (claude-manager-remote-preflight-test--remote)
          claude-manager-remote-preflight-test--id nil "tampoco" #'cb)
         :type 'user-error)
        (should-error
         (claude-manager-remote--preflight
          (list :user nil :host "-oProxyCommand=evil" :port nil :path "/")
          claude-manager-remote-preflight-test--id nil nil #'cb)
         :type 'user-error))
      (should (null calls))
      (should (equal before (process-list)))
      (claude-manager-test-settle 0.1)
      (should (null (claude-manager-remote-test-calls))))))

;;; claude-manager-remote-preflight-test.el ends here
