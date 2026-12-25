;;; claude-manager-ssh-stub-test.el --- Tests of the ssh stub and the fake remote  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T1-T15.  These pin the behavior of the test infrastructure the remote
;; sessions are tested with: test/bin/ssh-stub, the fake remote programs in
;; test/bin/remote/ and test/bin/remote-nc-no-unix/, the test/bin/ssh guard,
;; the extensions of test/bin/claude-pipeline-stub and the helper
;; claude-manager-remote-test-helper.el.  There is no production code here, so
;; these tests have no red phase of their own.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'server)
(require 'json)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-hook-script-test-helper)

(defvar claude-manager-ssh-program)

;;; Running the stub

(defconst claude-manager-ssh-stub-test--ssh-args
  '("-tt" "-o" "X=y" "-oBatchMode=yes" "-p" "2222" "-l" "u" "mac" "--")
  "Options and host of a typical call; the remote command follows.")

(defun claude-manager-ssh-stub-test--start (args &optional stdin)
  "Start the stub with ARGS; STDIN (a string) is sent and closed if non-nil.
Return the process; its output (stdout and stderr) accumulates in the
process property `out'."
  (let ((proc (make-process
               :name "ssh-stub-test"
               :command (cons claude-manager-ssh-program args)
               :buffer nil :noquery t :connection-type 'pipe
               :coding 'utf-8
               :filter (lambda (p s)
                         (process-put p 'out (concat (process-get p 'out) s)))
               :sentinel #'ignore)))
    (when stdin
      (process-send-string proc stdin)
      (process-send-eof proc))
    proc))

(defun claude-manager-ssh-stub-test--finish (proc &optional timeout)
  "Wait for PROC to exit; return (:code N :out STRING)."
  (should (claude-manager-test-wait-for-process proc (or timeout 10)))
  (claude-manager-test-settle 0.05)
  (list :code (process-exit-status proc) :out (or (process-get proc 'out) "")))

(defun claude-manager-ssh-stub-test--run (command &optional stdin &rest extra-args)
  "Run COMMAND (a string, or a list of words) through the stub.
STDIN is sent if non-nil; EXTRA-ARGS go before the typical options.
Return (:code N :out STRING)."
  (let ((words (if (listp command) command (list command))))
    (claude-manager-ssh-stub-test--finish
     (claude-manager-ssh-stub-test--start
      (append extra-args claude-manager-ssh-stub-test--ssh-args words)
      stdin))))

(defun claude-manager-ssh-stub-test--wait-file (name &optional timeout)
  "Wait until NAME exists in the remote HOME; return its trimmed contents."
  (should (claude-manager-test-wait-until
           (lambda ()
             (let ((s (claude-manager-remote-test-read name)))
               (and s (string-suffix-p "\n" s))))
           (or timeout 10)))
  (string-trim (claude-manager-remote-test-read name)))

(defconst claude-manager-ssh-stub-test--loop
  "while :; do sleep 0.2; done"
  "Remote command fragment that keeps a command alive.")

(defun claude-manager-ssh-stub-test--serve (path)
  "Start a server on the Unix socket PATH; return it.
Everything its clients send accumulates in the property `got' of the server."
  (let (server)
    (setq server
          (make-network-process
           :name "stub-test-server" :server t :family 'local :service path
           :noquery t :coding 'utf-8
           :filter (lambda (_p s)
                     (process-put server 'got
                                  (concat (process-get server 'got) s)))))
    server))

(defun claude-manager-ssh-stub-test--server-got (server)
  "Everything received so far by SERVER's clients."
  (or (process-get server 'got) ""))

(defun claude-manager-ssh-stub-test--json (string)
  (json-parse-string string :object-type 'alist :false-object :false))

;;; T1 options and joined words

(ert-deftest claude-manager-ssh-stub-runs-the-joined-words-in-the-remote-home-ignoring-ssh-options ()
  "T1: -tt, -o, -oX, -p and -l are ignored but logged; the words run in the remote HOME."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((words '("pwd" "-P" ">" "cwd" ";" "echo" "$HOME" ">" "home" ";"
                    "printf" "'%s|'" "a" "b" ">" "args"))
           (r (claude-manager-ssh-stub-test--run words)))
      (should (= 0 (plist-get r :code)))
      (should (equal (file-truename claude-manager-remote-test-home)
                     (string-trim (claude-manager-remote-test-read "cwd"))))
      (should (equal claude-manager-remote-test-home
                     (string-trim (claude-manager-remote-test-read "home"))))
      (should-not (equal (getenv "HOME") claude-manager-remote-test-home))
      (should (equal "a|b|" (claude-manager-remote-test-read "args")))
      (let ((calls (claude-manager-remote-test-calls)))
        (should (= 1 (length calls)))
        (should (equal (append claude-manager-ssh-stub-test--ssh-args words)
                       (plist-get (car calls) :argv)))
        (should (eql 0 (plist-get (car calls) :exit)))))))

(ert-deftest claude-manager-ssh-stub-rejects-an-unsupported-option ()
  "T1: an option the stub does not know exits 255 and names it."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((r (claude-manager-ssh-stub-test--finish
              (claude-manager-ssh-stub-test--start
               '("-Z" "mac" "--" "touch" "ran")))))
      (should (= 255 (plist-get r :code)))
      (should (string-match-p "ssh-stub: unsupported option -Z" (plist-get r :out)))
      (should-not (file-exists-p (claude-manager-remote-test-file "ran"))))))

;;; T2-T4 forwarding

(ert-deftest claude-manager-ssh-stub-forwards-a-remote-socket-to-the-local-one ()
  "T2: -R S:L makes S a symlink to L before the command runs; nc -U S reaches L."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((local (expand-file-name "l.sock" (claude-manager-test-make-socket-dir)))
           (remote (claude-manager-remote-test-file "s.sock"))
           (server (claude-manager-ssh-stub-test--serve local)))
      (unwind-protect
          (let ((r (claude-manager-ssh-stub-test--run
                    (format "test -L %s && readlink %s > target; printf ping | nc -N -U %s"
                            remote remote remote)
                    nil "-R" (concat remote ":" local))))
            (should (= 0 (plist-get r :code)))
            (should (equal local (string-trim
                                  (claude-manager-remote-test-read "target"))))
            (should (claude-manager-test-wait-until
                     (lambda () (equal "ping" (claude-manager-ssh-stub-test--server-got
                                               server)))
                     5)))
        (delete-process server)))))

(ert-deftest claude-manager-ssh-stub-fails-forwarding-when-the-socket-exists-or-its-directory-is-missing ()
  "T3: S existing, or S's directory missing, exits 255 and the command does not run."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((local (expand-file-name "l.sock" (claude-manager-test-make-socket-dir)))
          (existing (claude-manager-remote-test-file "taken.sock"))
          (orphaned (claude-manager-remote-test-file "nodir/s.sock")))
      (write-region "" nil existing nil 'silent)
      (dolist (sock (list existing orphaned))
        (let ((r (claude-manager-ssh-stub-test--run
                  "touch ran" nil "-R" (concat sock ":" local))))
          (should (= 255 (plist-get r :code)))
          (should (string-match-p
                   (regexp-quote
                    (concat "remote port forwarding failed for listen path " sock))
                   (plist-get r :out)))
          (should-not (file-exists-p (claude-manager-remote-test-file "ran"))))))))

(ert-deftest claude-manager-ssh-stub-never-removes-the-forwarded-socket ()
  "T4: S stays after a normal exit, a 255 exit and a killed stub."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((local (expand-file-name "l.sock" (claude-manager-test-make-socket-dir))))
      (cl-flet ((forward (name) (list "-R" (concat (claude-manager-remote-test-file name)
                                                    ":" local))))
        (let ((r (apply #'claude-manager-ssh-stub-test--run "true" nil
                        (forward "a.sock"))))
          (should (= 0 (plist-get r :code)))
          (should (file-symlink-p (claude-manager-remote-test-file "a.sock"))))
        (let ((r (apply #'claude-manager-ssh-stub-test--run "exit 255" nil
                        (forward "b.sock"))))
          (should (= 255 (plist-get r :code)))
          (should (file-symlink-p (claude-manager-remote-test-file "b.sock"))))
        (let ((proc (claude-manager-ssh-stub-test--start
                     (append (forward "c.sock")
                             claude-manager-ssh-stub-test--ssh-args
                             (list (format "echo $$ > pid; %s"
                                           claude-manager-ssh-stub-test--loop))))))
          (claude-manager-ssh-stub-test--wait-file "pid")
          (should (file-symlink-p (claude-manager-remote-test-file "c.sock")))
          (signal-process proc 'SIGKILL)
          (should (claude-manager-test-wait-for-process proc 5))
          (should (file-symlink-p (claude-manager-remote-test-file "c.sock"))))))))

;;; T5 exit codes

(ert-deftest claude-manager-ssh-stub-propagates-the-remote-exit-code ()
  "T5: exit 0 and exit 3 of the remote command are the stub's exit codes."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (= 0 (plist-get (claude-manager-ssh-stub-test--run "exit 0") :code)))
    (should (= 3 (plist-get (claude-manager-ssh-stub-test--run "exit 3") :code)))
    (should (equal '(0 3) (mapcar (lambda (c) (plist-get c :exit))
                                  (claude-manager-remote-test-calls))))))

(ert-deftest claude-manager-ssh-stub-exits-255-without-running-anything-when-told-to ()
  "T5: SSH_STUB_EXIT=255 exits 255 at once; the command never runs."
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_EXIT=255")
    (let ((r (claude-manager-ssh-stub-test--run "touch ran")))
      (should (= 255 (plist-get r :code)))
      (should-not (file-exists-p (claude-manager-remote-test-file "ran"))))))

;;; T6, T7 lost connection

(ert-deftest claude-manager-ssh-stub-exits-255-on-sigusr1-and-leaves-the-remote-running ()
  "T6: SIGUSR1 ends the stub with 255 while the remote command keeps running."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((proc (claude-manager-ssh-stub-test--start
                 (append claude-manager-ssh-stub-test--ssh-args
                         (list (format "echo $$ > pid; %s"
                                       claude-manager-ssh-stub-test--loop))))))
      (let ((pid (string-to-number (claude-manager-ssh-stub-test--wait-file "pid"))))
        (signal-process proc 'SIGUSR1)
        (should (claude-manager-test-wait-for-process proc 5))
        (should (= 255 (process-exit-status proc)))
        (claude-manager-test-settle 0.4)
        (should (claude-manager-remote-test-process-alive-p pid))))))

(ert-deftest claude-manager-ssh-stub-remote-shell-is-a-child-of-the-stub-and-survives-its-death ()
  "T7: the remote shell's parent is the stub, it leads a session and group; TERM or KILL of the stub spares it."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (dolist (sig '(SIGTERM SIGKILL))
      (let* ((n (symbol-name sig))
             (proc (claude-manager-ssh-stub-test--start
                    (append claude-manager-ssh-stub-test--ssh-args
                            (list (format "echo $$ > pid-%s; echo $PPID > ppid-%s; %s"
                                          n n claude-manager-ssh-stub-test--loop))))))
        (let* ((pid (string-to-number
                     (claude-manager-ssh-stub-test--wait-file (concat "pid-" n))))
               (ppid (string-to-number
                      (claude-manager-ssh-stub-test--wait-file (concat "ppid-" n))))
               (attrs (process-attributes pid)))
          (should (= ppid (process-id proc)))
          (should (eql pid (alist-get 'sess attrs)))
          (should (eql pid (alist-get 'pgrp attrs)))
          (signal-process proc sig)
          (should (claude-manager-test-wait-for-process proc 5))
          (claude-manager-test-settle 0.4)
          (should (claude-manager-remote-test-process-alive-p pid))
          ;; and its whole group can be signalled on its own
          (signal-process (- pid) 'SIGHUP)
          (should (claude-manager-test-wait-until
                   (lambda () (not (claude-manager-remote-test-group-alive-p pid)))
                   5)))))))

;;; T8 slow host

(ert-deftest claude-manager-ssh-stub-sleeping-host-prints-nothing-runs-nothing-and-stops-on-term ()
  "T8: SSH_STUB_SLEEP: no output, command not run; TERM leaves no child behind."
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_SLEEP=30")
    (let* ((proc (claude-manager-ssh-stub-test--start
                  (append claude-manager-ssh-stub-test--ssh-args '("touch ran"))))
           (stub-pid (process-id proc))
           (children (cl-flet ((kids ()
                                 (cl-remove-if-not
                                  (lambda (p) (eql stub-pid (alist-get
                                                             'ppid (process-attributes p))))
                                  (list-system-processes))))
                       (should (claude-manager-test-wait-until #'kids 5))
                       (kids))))
      (claude-manager-test-settle 0.3)
      (should (process-live-p proc))
      (should (equal "" (or (process-get proc 'out) "")))
      (should-not (file-exists-p (claude-manager-remote-test-file "ran")))
      (signal-process proc 'SIGTERM)
      (should (claude-manager-test-wait-for-process proc 5))
      (should (= 255 (process-exit-status proc)))
      (should (claude-manager-test-wait-until
               (lambda () (not (cl-some #'claude-manager-remote-test-process-alive-p
                                        children)))
               5))
      (should-not (file-exists-p (claude-manager-remote-test-file "ran"))))))

;;; T9 isolation

(ert-deftest claude-manager-ssh-stub-hides-the-local-environment-and-passes-stdin ()
  "T9: a local sentinel variable and EMACS_SOCKET_NAME do not leak; stdin arrives."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((process-environment (append '("CM_SENTINEL=leaked"
                                          "EMACS_SOCKET_NAME=/leak/sock")
                                        process-environment))
           (r (claude-manager-ssh-stub-test--run
               "env > env.txt; cat > stdin.txt" "first line\nsecond line\n"))
           (names (mapcar (lambda (l) (car (split-string l "=")))
                          (split-string (claude-manager-remote-test-read "env.txt")
                                        "\n" t))))
      (should (= 0 (plist-get r :code)))
      (should-not (member "CM_SENTINEL" names))
      (should-not (member "EMACS_SOCKET_NAME" names))
      (should-not (cl-some (lambda (n) (string-prefix-p "XDG_" n)) names))
      (should (member (concat "HOME=" claude-manager-remote-test-home)
                      (split-string (claude-manager-remote-test-read "env.txt")
                                    "\n" t)))
      (should (equal "first line\nsecond line\n"
                     (claude-manager-remote-test-read "stdin.txt"))))))

;;; T10 login shell

(ert-deftest claude-manager-ssh-stub-login-shell-adds-the-login-path-and-banner-only-with-l ()
  "T10: $SHELL -lc sees SSH_STUB_LOGIN_PATH and the MOTD; plain sh -c sees neither."
  :tags '(:integration)
  (claude-manager-remote-test-with :env '("SSH_STUB_MOTD=WELCOME-BANNER")
    (let ((login (plist-get (claude-manager-ssh-stub-test--run
                             "\"$SHELL\" -lc 'echo p=$PATH'")
                            :out))
          (plain (plist-get (claude-manager-ssh-stub-test--run
                             "sh -c 'echo p=$PATH'")
                            :out))
          (dir claude-manager-remote-test-login-bin))
      (should (string-match-p "WELCOME-BANNER" login))
      (should (string-match-p (concat "^p=" (regexp-quote dir) ":") login))
      (should-not (string-match-p "WELCOME-BANNER" plain))
      (should-not (string-match-p (regexp-quote dir) plain))
      (should (string-match-p "^p=" plain)))))

;;; T11 keychain model

(defconst claude-manager-ssh-stub-test--keychain-programs
  '("uname" "claude" "git" "security"))

(defconst claude-manager-ssh-stub-test--no-tty
  "perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' "
  "Prefix that runs a remote program without the controlling terminal.")

(defun claude-manager-ssh-stub-test--auth-state (suffix)
  "Return (LOGGED-IN . EXIT-CODE) recorded in out-SUFFIX and code-SUFFIX."
  (let ((json (claude-manager-ssh-stub-test--json
               (claude-manager-remote-test-read (concat "out-" suffix)))))
    (cons (eq t (alist-get 'loggedIn json))
          (string-to-number (claude-manager-remote-test-read (concat "code-" suffix))))))

(defconst claude-manager-ssh-stub-test--status
  "claude auth status > out-%s; echo $? > code-%s"
  "Remote fragment recording `claude auth status'.")

(ert-deftest claude-manager-ssh-stub-open-keychain-unlocks-only-the-connection-that-asked ()
  "T11: with keychain=open, </dev/null unlocks this connection only; security exits 0."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-ssh-stub-test--keychain-programs
    :env '("SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=open")
    (claude-manager-ssh-stub-test--run
     (concat claude-manager-ssh-stub-test--no-tty "security unlock-keychain </dev/null; echo $? > sec; "
             (format claude-manager-ssh-stub-test--status "a" "a")))
    (claude-manager-ssh-stub-test--run
     (format claude-manager-ssh-stub-test--status "b" "b"))
    (should (equal "0" (string-trim (claude-manager-remote-test-read "sec"))))
    (should (equal '(t . 0) (claude-manager-ssh-stub-test--auth-state "a")))
    (should (equal '(nil . 1) (claude-manager-ssh-stub-test--auth-state "b")))))

(ert-deftest claude-manager-ssh-stub-security-with-a-terminal-ignores-stdin-like-macos ()
  "T11: over -tt and still in the connection's session, security reads the tty: stdin is ignored, the keychain stays locked."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-ssh-stub-test--keychain-programs
    :env '("SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=open")
    (claude-manager-ssh-stub-test--run
     (concat "security unlock-keychain </dev/null; echo $? > sec; "
             (format claude-manager-ssh-stub-test--status "a" "a")))
    (should-not (equal "0" (string-trim (claude-manager-remote-test-read "sec"))))
    (should (equal '(nil . 1) (claude-manager-ssh-stub-test--auth-state "a")))
    (should (string-match-p "tty-prompt"
                            (claude-manager-remote-test-read ".stub-keychain/log")))))

(ert-deftest claude-manager-ssh-stub-locked-keychain-accepts-only-the-exact-password ()
  "T11: keychain=locked unlocks only if stdin minus one trailing newline is the password; security exits 0 either way; no file holds the password."
  :tags '(:integration)
  (let ((pw "p'a$s w\"ord"))
    (claude-manager-remote-test-with
      :programs claude-manager-ssh-stub-test--keychain-programs
      :env (list "SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=locked"
                 (concat "SSH_STUB_KEYCHAIN_PASSWORD=" pw))
      (let ((cmd (concat claude-manager-ssh-stub-test--no-tty "security unlock-keychain; echo $? > sec-%s; "
                         claude-manager-ssh-stub-test--status))
            (cases `(("right" ,(concat pw "\n") t)
                     ("bare" ,pw t)
                     ("wrong" ,(concat "x" pw "\n") nil)
                     ("short" ,(substring pw 0 3) nil)
                     ("extra" ,(concat pw "\n\n") nil)
                     ("empty" "" nil))))
        (dolist (c cases)
          (let ((tag (nth 0 c)))
            (claude-manager-ssh-stub-test--run
             (format cmd tag tag tag) (nth 1 c))
            (should (equal "0" (string-trim
                                (claude-manager-remote-test-read (concat "sec-" tag)))))
            (should (equal (if (nth 2 c) '(t . 0) '(nil . 1))
                           (claude-manager-ssh-stub-test--auth-state tag))))))
      (let ((klog (claude-manager-remote-test-read ".stub-keychain/log")))
        (should (string-match-p "no-match" klog))
        (should (string-match-p " match " klog)))
      (dolist (file (append (directory-files-recursively
                             claude-manager-remote-test-home "" nil)
                            (directory-files-recursively
                             claude-manager-remote-test-log "" nil)))
        (when (file-regular-p file)
          (should-not (string-match-p
                       (regexp-quote pw)
                       (or (claude-manager-remote-test--read-file file) ""))))))))

(ert-deftest claude-manager-ssh-stub-relocking-keychain-lets-only-the-first-password-unlock-succeed ()
  "T11: SSH_STUB_KEYCHAIN_RELOCK=1 makes later correct passwords ineffective."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-ssh-stub-test--keychain-programs
    :env '("SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=locked"
           "SSH_STUB_KEYCHAIN_PASSWORD=secret" "SSH_STUB_KEYCHAIN_RELOCK=1")
    (dolist (tag '("one" "two"))
      (claude-manager-ssh-stub-test--run
       (concat claude-manager-ssh-stub-test--no-tty "security unlock-keychain; "
               (format claude-manager-ssh-stub-test--status tag tag))
       "secret\n"))
    (should (equal '(t . 0) (claude-manager-ssh-stub-test--auth-state "one")))
    (should (equal '(nil . 1) (claude-manager-ssh-stub-test--auth-state "two")))))

(ert-deftest claude-manager-ssh-stub-security-exit-code-can-be-forced ()
  "T11: SSH_STUB_SECURITY_EXIT is the exit code of security; the unlock still happens."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs claude-manager-ssh-stub-test--keychain-programs
    :env '("SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=open" "SSH_STUB_SECURITY_EXIT=36")
    (claude-manager-ssh-stub-test--run
     (concat claude-manager-ssh-stub-test--no-tty "security unlock-keychain </dev/null; echo $? > sec; "
             (format claude-manager-ssh-stub-test--status "a" "a")))
    (should (equal "36" (string-trim (claude-manager-remote-test-read "sec"))))
    (should (equal '(t . 0) (claude-manager-ssh-stub-test--auth-state "a")))))

;;; The prompt of `security' on a terminal (type-keychain-password)

(defconst claude-manager-ssh-stub-test--password "p\u00e4ss \"q\" \\ $x")

(defconst claude-manager-ssh-stub-test--prompt "password to unlock default: ")

(defmacro claude-manager-ssh-stub-test--with-tty-keychain (extra-env &rest body)
  "Run BODY on a fake Mac, keychain locked, with EXTRA-ENV winning."
  (declare (indent 1))
  `(claude-manager-remote-test-with
     :programs claude-manager-ssh-stub-test--keychain-programs
     :env (append ,extra-env
                  (list "SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=locked"
                        (concat "SSH_STUB_KEYCHAIN_PASSWORD="
                                claude-manager-ssh-stub-test--password)))
     ,@body))

(defun claude-manager-ssh-stub-test--on-terminal (command)
  "Run COMMAND through the stub with -tt on a pty that echoes, like a session's.
Return the process; its output accumulates in the property `out'."
  (make-process
   :name "ssh-stub-tty-test"
   :command (append (list claude-manager-ssh-program)
                    claude-manager-ssh-stub-test--ssh-args
                    (list (concat "stty echo icanon icrnl; " command)))
   :buffer nil :noquery t :connection-type 'pty :coding 'utf-8
   :filter (lambda (p s) (process-put p 'out (concat (process-get p 'out) s)))
   :sentinel #'ignore))

(defun claude-manager-ssh-stub-test--wait-output (proc text)
  "Wait until PROC printed TEXT."
  (should (claude-manager-test-wait-until
           (lambda () (string-search text (or (process-get proc 'out) "")))
           10)))

(defun claude-manager-ssh-stub-test--keychain-lines ()
  "Lines of the log of the fake `security', without their connection."
  (mapcar (lambda (l) (replace-regexp-in-string "conn=[^ ]+ " "" l))
          (split-string (or (claude-manager-remote-test-read ".stub-keychain/log")
                            "")
                        "\n" t)))

(defconst claude-manager-ssh-stub-test--unlock
  (concat "security unlock-keychain >/dev/null 2>&1; echo \"sec=$?\"; "
          "claude auth status >/dev/null; echo \"auth=$?\"")
  "Remote command that asks on the terminal and reports how it went.")

(defun claude-manager-ssh-stub-test--answer-prompt (input &optional command)
  "Run COMMAND on a terminal and type INPUT at the prompt; return all output."
  (let ((proc (claude-manager-ssh-stub-test--on-terminal
               (or command claude-manager-ssh-stub-test--unlock))))
    (claude-manager-ssh-stub-test--wait-output
     proc claude-manager-ssh-stub-test--prompt)
    (process-send-string proc input)
    (plist-get (claude-manager-ssh-stub-test--finish proc) :out)))

(ert-deftest claude-manager-ssh-stub-security-asks-on-the-terminal-and-does-not-echo-the-password ()
  "Over -tt the prompt shows with stdout and stderr discarded; the right password unlocks, is not echoed, and echo comes back."
  :tags '(:integration)
  (claude-manager-ssh-stub-test--with-tty-keychain nil
    (let ((out (claude-manager-ssh-stub-test--answer-prompt
                (concat claude-manager-ssh-stub-test--password "\r")
                (concat claude-manager-ssh-stub-test--unlock
                        "; stty -a | tr -s ' ;' '\\n\\n' | grep -x -e echo -e -echo"))))
      (should (string-match-p "sec=0\r?\nauth=0\r?\necho\r?\n" out))
      (should-not (string-search claude-manager-ssh-stub-test--password out)))
    (should (equal '("unlock tty echo=on typeahead-bytes=0 match unlocked=1")
                   (claude-manager-ssh-stub-test--keychain-lines)))))

(ert-deftest claude-manager-ssh-stub-security-discards-what-was-typed-before-its-prompt ()
  "What arrives before the prompt is counted and dropped; security keeps waiting for a line."
  :tags '(:integration)
  (claude-manager-ssh-stub-test--with-tty-keychain
      '("SSH_STUB_SECURITY_GATE=gate")
    (let ((proc (claude-manager-ssh-stub-test--on-terminal
                 claude-manager-ssh-stub-test--unlock)))
      (should (claude-manager-test-wait-until
               (lambda () (file-exists-p (claude-manager-remote-test-file
                                          ".stub-keychain/waiting")))
               10))
      (should-not (string-search claude-manager-ssh-stub-test--prompt
                                 (or (process-get proc 'out) "")))
      (process-send-string proc "early\r")
      (claude-manager-ssh-stub-test--wait-output proc "early")
      (write-region "" nil (claude-manager-remote-test-file "gate") nil 'silent)
      (claude-manager-ssh-stub-test--wait-output
       proc claude-manager-ssh-stub-test--prompt)
      (claude-manager-test-settle 0.3)
      (should (process-live-p proc))
      (process-send-string
       proc (concat claude-manager-ssh-stub-test--password "\r"))
      (should (string-match-p
               "sec=0"
               (plist-get (claude-manager-ssh-stub-test--finish proc) :out))))
    (should (equal '("unlock tty echo=on typeahead-bytes=6 match unlocked=1")
                   (claude-manager-ssh-stub-test--keychain-lines)))))

(ert-deftest claude-manager-ssh-stub-security-exits-51-on-a-wrong-or-missing-line ()
  "A wrong password, an empty line and end of input each leave the keychain locked with exit 51."
  :tags '(:integration)
  (dolist (input '("wrong\r" "\r" "\C-d"))
    (ert-info ((format "%S" input))
      (claude-manager-ssh-stub-test--with-tty-keychain nil
        (should (string-match-p
                 "sec=51\r?\nauth=1"
                 (claude-manager-ssh-stub-test--answer-prompt input)))
        (should (equal '("unlock tty echo=on typeahead-bytes=0 no-match unlocked=0")
                       (claude-manager-ssh-stub-test--keychain-lines)))))))

(ert-deftest claude-manager-ssh-stub-security-asks-on-the-terminal-when-the-keychain-is-open ()
  "Like macOS, an unlocked keychain still asks."
  :tags '(:integration)
  (claude-manager-ssh-stub-test--with-tty-keychain '("SSH_STUB_KEYCHAIN=open")
    (should (string-match-p
             "sec=0\r?\nauth=0"
             (claude-manager-ssh-stub-test--answer-prompt
              (concat claude-manager-ssh-stub-test--password "\r"))))))

(ert-deftest claude-manager-ssh-stub-security-on-a-terminal-ignores-stdin-and-names-its-keychain ()
  "A password piped on stdin does nothing: the line of the terminal decides.  The prompt names the keychain given."
  :tags '(:integration)
  (claude-manager-ssh-stub-test--with-tty-keychain nil
    (let ((proc (claude-manager-ssh-stub-test--on-terminal
                 (concat "printf '%s\\n' \"$SSH_STUB_KEYCHAIN_PASSWORD\" | "
                         "security unlock-keychain /k/t.keychain-db; echo \"sec=$?\""))))
      (claude-manager-ssh-stub-test--wait-output
       proc "password to unlock /k/t.keychain-db: ")
      (process-send-string proc "wrong\r")
      (should (string-match-p
               "sec=51"
               (plist-get (claude-manager-ssh-stub-test--finish proc) :out))))))

(ert-deftest claude-manager-ssh-stub-security-on-a-terminal-honours-relock-and-forced-exit-code ()
  "With RELOCK the second right password exits 51 and stays locked; SSH_STUB_SECURITY_EXIT replaces the code."
  :tags '(:integration)
  (let ((input (concat claude-manager-ssh-stub-test--password "\r")))
    (claude-manager-ssh-stub-test--with-tty-keychain
        '("SSH_STUB_KEYCHAIN_RELOCK=1")
      (should (string-match-p
               "sec=0\r?\nauth=0"
               (claude-manager-ssh-stub-test--answer-prompt input)))
      (should (string-match-p
               "sec=51\r?\nauth=1"
               (claude-manager-ssh-stub-test--answer-prompt input))))
    (claude-manager-ssh-stub-test--with-tty-keychain
        '("SSH_STUB_SECURITY_EXIT=1")
      (should (string-match-p
               "sec=1\r?\nauth=0"
               (claude-manager-ssh-stub-test--answer-prompt input))))))

(ert-deftest claude-manager-ssh-stub-claude-auth-status-has-the-real-cli-format ()
  "T11: pretty JSON with loggedIn/authMethod/apiProvider; exit 0 logged in, 1 logged out; SSH_STUB_AUTH_EXIT overrides."
  :tags '(:integration)
  (let ((status (concat "claude auth status; echo \"exit=$?\"")))
    (claude-manager-remote-test-with
      (let* ((out (plist-get (claude-manager-ssh-stub-test--run status) :out))
             (json (claude-manager-ssh-stub-test--json (car (split-string out "exit=")))))
        (should (string-match-p "^{\n  \"loggedIn\": true,\n" out))
        (should (string-match-p "\n}\nexit=0" out))
        (should (eq t (alist-get 'loggedIn json)))
        (should (equal "claude.ai" (alist-get 'authMethod json)))
        (should (equal "firstParty" (alist-get 'apiProvider json)))))
    (claude-manager-remote-test-with :env '("SSH_STUB_AUTH=none")
      (let* ((out (plist-get (claude-manager-ssh-stub-test--run status) :out))
             (json (claude-manager-ssh-stub-test--json (car (split-string out "exit=")))))
        (should (string-match-p "\n}\nexit=1" out))
        (should (eq :false (alist-get 'loggedIn json)))
        (should (equal "none" (alist-get 'authMethod json)))
        (should (equal "firstParty" (alist-get 'apiProvider json)))))
    (claude-manager-remote-test-with :env '("SSH_STUB_AUTH_EXIT=7")
      (should (string-match-p
               "exit=7" (plist-get (claude-manager-ssh-stub-test--run status) :out))))
    (claude-manager-remote-test-with
      :env '("SSH_STUB_AUTH=none" "SSH_STUB_AUTH_EXIT=0")
      (let ((out (plist-get (claude-manager-ssh-stub-test--run status) :out)))
        (should (string-match-p "\"loggedIn\": false" out))
        (should (string-match-p "exit=0" out))))))

(ert-deftest claude-manager-ssh-stub-remote-claude-records-its-launch-and-runs-the-pipeline-stub ()
  "T11/T15: a non-auth call of the fake claude records auth, TERM and ids, then runs claude-pipeline-stub."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let ((proc (claude-manager-ssh-stub-test--start
                 (append '("-tt" "mac" "--")
                         '("claude --session-id sid-9")))))
      (should (claude-manager-test-wait-until
               (lambda () (file-exists-p (claude-manager-remote-test-file "pipe/ready")))
               10))
      (should (equal "ok" (string-trim (claude-manager-remote-test-read "pipe/auth"))))
      (should (equal (or (getenv "TERM") "dumb")
                     (string-trim (claude-manager-remote-test-read "pipe/term"))))
      (should (equal "" (string-trim (claude-manager-remote-test-read "pipe/colorterm"))))
      (should (string-match-p "\\`[0-9]+\\'" (string-trim
                                                (claude-manager-remote-test-read "pipe/pid"))))
      (should (string-match-p "\\`[0-9]+\\'" (string-trim
                                                (claude-manager-remote-test-read "pipe/pgid"))))
      (should (equal (file-truename claude-manager-remote-test-home)
                     (string-trim (claude-manager-remote-test-read "pipe/cwd"))))
      (signal-process proc 'SIGKILL))))

;;; T12 other fakes

(ert-deftest claude-manager-ssh-stub-uname-reports-the-configured-system ()
  "T12: uname -s prints Linux by default and SSH_STUB_UNAME when set."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (should (equal "Linux" (string-trim (plist-get (claude-manager-ssh-stub-test--run
                                                    "uname -s")
                                                   :out)))))
  (claude-manager-remote-test-with :env '("SSH_STUB_UNAME=Darwin")
    (should (equal "Darwin" (string-trim (plist-get (claude-manager-ssh-stub-test--run
                                                     "uname -s")
                                                    :out))))))

(ert-deftest claude-manager-ssh-stub-git-finds-the-toplevel-of-a-fake-repository-or-exits-128 ()
  "T12: git -C DIR rev-parse --show-toplevel walks the physical path; outside a repo it exits 128."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (let* ((repo (claude-manager-remote-test-make-repo "pro yecto's $x" '("lisp/deep")))
           (link (claude-manager-remote-test-file "link"))
           (outside (claude-manager-remote-test-file "outside")))
      (make-symbolic-link (expand-file-name "lisp" repo) link)
      (make-directory outside)
      (let ((q (lambda (dir) (format "git -C '%s' rev-parse --show-toplevel"
                                     (string-replace "'" "'\\''" dir)))))
        (dolist (dir (list repo (expand-file-name "lisp/deep" repo) link))
          (let ((r (claude-manager-ssh-stub-test--run (funcall q dir))))
            (should (= 0 (plist-get r :code)))
            (should (equal (file-truename repo) (string-trim (plist-get r :out))))))
        (let ((r (claude-manager-ssh-stub-test--run (funcall q outside))))
          (should (= 128 (plist-get r :code)))
          (should (string-match-p "fatal: not a git repository" (plist-get r :out))))))))

(ert-deftest claude-manager-ssh-stub-nc-without-unix-sockets-rejects-the-u-option ()
  "T12: the fake nc prints `invalid option -- 'U'' and exits 1; -h shows a usage without -U."
  :tags '(:integration)
  (claude-manager-remote-test-with :programs '("uname" "claude" "git" "nc")
    (let ((r (claude-manager-ssh-stub-test--run "nc -U /nonexistent")))
      (should (= 1 (plist-get r :code)))
      (should (string-match-p "invalid option -- 'U'" (plist-get r :out))))
    (let ((r (claude-manager-ssh-stub-test--run "nc -h")))
      (should (string-match-p "usage" (plist-get r :out)))
      (let ((case-fold-search nil))
        (should-not (string-match-p "-[A-Za-z0-9]*U" (plist-get r :out)))))))

;;; T13 the pure environment

(ert-deftest claude-manager-ssh-stub-environment-has-nc-setsid-pgrep-and-the-ssh-guard ()
  "T114: nc -U reaches a local listener without server.el; setsid and pgrep exist; ssh resolves to the guard."
  :tags '(:integration)
  (claude-manager-test-with-env
    (dolist (prog '("nc" "setsid" "pgrep" "ps" "base64" "timeout" "jq"))
      (should (executable-find prog)))
    (should (file-equal-p (executable-find "ssh")
                          (expand-file-name "ssh" claude-manager-test-bin-dir)))
    (let ((starts 0))
      (advice-add 'server-start :before (lambda (&rest _) (cl-incf starts))
                  '((name . cm-stub-count-server-start)))
      (unwind-protect
          (claude-manager-hook-test-with-recorder socket
            (make-process
             :name "nc-client" :noquery t :connection-type 'pipe
             :command (list "sh" "-c"
                            "printf '%s\\n' \"$1\" | nc -N -U \"$2\""
                            "nc-test" "hello-channel" socket))
            (let ((lines (claude-manager-hook-test-wait-lines 1 5)))
              (should (equal '("hello-channel\n") lines)))
            (should (= 0 starts))
            (should-not (and (boundp 'server-process)
                             (processp server-process)
                             (process-live-p server-process))))
        (advice-remove 'server-start 'cm-stub-count-server-start)))))

;;; T14 the ssh guard

(ert-deftest claude-manager-ssh-guard-logs-its-call-and-fails ()
  "T14: test/bin/ssh logs its argv in $HOME/ssh-guard.log and exits non-zero."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((code (call-process (expand-file-name "ssh" claude-manager-test-bin-dir)
                              nil nil nil "-tt" "somehost" "--" "ls")))
      (should (not (eql 0 code)))
      (let ((log (claude-manager-remote-test--read-file
                  (expand-file-name "ssh-guard.log" (getenv "HOME")))))
        (should (string-match-p "CALL -tt somehost -- ls" log))))))

;;; T15 claude-pipeline-stub

(defun claude-manager-ssh-stub-test--pipe (&rest parts)
  (apply #'expand-file-name (mapconcat #'identity parts "/") (list (getenv "HOME"))))

(defmacro claude-manager-ssh-stub-test--with-pipeline-stub (var args &rest body)
  "Run the pipeline stub with ARGS from a symlinked directory, bound to VAR."
  (declare (indent 2))
  `(let* ((real (make-temp-file (expand-file-name "real-" claude-manager-test-root) t))
          (link (make-temp-name (expand-file-name "link-" claude-manager-test-root)))
          (_ (make-symbolic-link real link))
          (default-directory (file-name-as-directory link))
          (,var (make-process
                 :name "pipeline-stub" :noquery t :connection-type 'pipe
                 :command (cons (expand-file-name "claude-pipeline-stub"
                                                  claude-manager-test-bin-dir)
                                ,args))))
     (ignore real)
     (unwind-protect (progn ,@body)
       (when (process-live-p ,var) (kill-process ,var)))))

(defun claude-manager-ssh-stub-test--wait-ready (file)
  (should (claude-manager-test-wait-until (lambda () (file-exists-p file)) 10)))

(ert-deftest claude-manager-pipeline-stub-records-the-physical-cwd ()
  "T15: the stub writes `pwd -P' into the control file `cwd'."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-ssh-stub-test--with-pipeline-stub proc '("--session-id" "sid-1")
      (claude-manager-ssh-stub-test--wait-ready
       (claude-manager-ssh-stub-test--pipe "pipe" "ready"))
      (should (equal (file-truename real)
                     (string-trim
                      (claude-manager-remote-test--read-file
                       (claude-manager-ssh-stub-test--pipe "pipe" "cwd"))))))))

(ert-deftest claude-manager-pipeline-stub-takes-resume-as-the-session-id-in-per-session-dirs ()
  "T15: with $HOME/pipe-per-session the control dir is pipe/<id>/, for --session-id and --resume."
  :tags '(:integration)
  (claude-manager-test-with-env
    (write-region "" nil (claude-manager-ssh-stub-test--pipe "pipe-per-session")
                  nil 'silent)
    (claude-manager-ssh-stub-test--with-pipeline-stub p1 '("--resume" "conv-1")
      (claude-manager-ssh-stub-test--with-pipeline-stub p2
          '("--session-id" "conv-2" "--name" "x")
        (claude-manager-ssh-stub-test--wait-ready
         (claude-manager-ssh-stub-test--pipe "pipe" "conv-1" "ready"))
        (claude-manager-ssh-stub-test--wait-ready
         (claude-manager-ssh-stub-test--pipe "pipe" "conv-2" "ready"))
        (should (file-exists-p (claude-manager-ssh-stub-test--pipe "pipe" "conv-1" "cwd")))
        (should (file-exists-p (claude-manager-ssh-stub-test--pipe "pipe" "conv-2" "cwd")))
        (should-not (file-exists-p (claude-manager-ssh-stub-test--pipe "pipe" "ready")))
        (should (equal '("--resume" "conv-1")
                       (mapcar (lambda (l) (decode-coding-string
                                            (base64-decode-string l) 'utf-8))
                               (split-string
                                (claude-manager-remote-test--read-file
                                 (claude-manager-ssh-stub-test--pipe
                                  "pipe" "conv-1" "args"))
                                "\n" t))))))))

;;; T39 the delay option (non-blocking-session-ops)

(defun claude-manager-ssh-stub-test--catches-term-p (pid)
  "Non-nil if process PID has a handler for SIGTERM (Linux: SigCgt of /proc)."
  (let ((status (claude-manager-remote-test--read-file
                 (format "/proc/%d/status" pid))))
    (and status
         (string-match "^SigCgt:[ \t]*\\([0-9a-fA-F]+\\)" status)
         ;; SIGTERM is signal 15: bit 14 of the mask.
         (/= 0 (logand #x4000 (string-to-number (match-string 1 status) 16))))))

(ert-deftest claude-manager-ssh-stub-delay-answers-normally-after-the-delay-and-dies-with-its-group ()
  "T39: $HOME/.ssh-stub-delay holds N seconds: the stub waits, then answers as usual; TERM ends it at once and a KILL to its group leaves nothing running."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-test-set-delay 1)
    (let* ((t0 (float-time))
           (proc (claude-manager-ssh-stub-test--start
                  (append claude-manager-ssh-stub-test--ssh-args
                          '("echo hi")))))
      (claude-manager-test-settle 0.4)
      (should (process-live-p proc))
      (should-not (process-get proc 'out))
      (let ((r (claude-manager-ssh-stub-test--finish proc)))
        (should (= 0 (plist-get r :code)))
        (should (equal "hi\n" (plist-get r :out)))
        (should (>= (- (float-time) t0) 0.9))))
    ;; Without the file the stub answers at once again.
    (claude-manager-remote-test-set-delay nil)
    (let ((t0 (float-time)))
      (should (= 0 (plist-get (claude-manager-ssh-stub-test--run "true") :code)))
      (should (< (- (float-time) t0) 0.9)))
    ;; A long delay: KILL to the group leaves neither the stub nor its sleep.
    (claude-manager-remote-test-set-delay 30)
    (let* ((proc (claude-manager-ssh-stub-test--start
                  (append claude-manager-ssh-stub-test--ssh-args
                          '("touch ran"))))
           (pid (process-id proc)))
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-remote-test-calls)) 5))
      (claude-manager-test-settle 0.2)
      (should (claude-manager-remote-test-group-alive-p pid))
      (signal-process (- pid) 'SIGKILL)
      (should (claude-manager-test-wait-until
               (lambda () (not (claude-manager-remote-test-group-alive-p pid)))
               3))
      (should-not (process-live-p proc)))
    ;; TERM ends the stub at once, with 255, whatever the delay.
    (let* ((proc (claude-manager-ssh-stub-test--start
                  (append claude-manager-ssh-stub-test--ssh-args
                          '("touch ran"))))
           (pid (process-id proc))
           (t0 (float-time)))
      ;; TERM before the stub installs its trap kills it with the signal (exit
      ;; 15, not 255): wait until the kernel lists TERM as caught.
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-ssh-stub-test--catches-term-p pid))
               10))
      (should (process-live-p proc))
      (signal-process pid 'SIGTERM)
      (should (claude-manager-test-wait-for-process proc 3))
      (should (< (- (float-time) t0) 3))
      (should (= 255 (process-exit-status proc)))
      (should (claude-manager-test-wait-until
               (lambda () (not (claude-manager-remote-test-group-alive-p pid)))
               3)))
    (should-not (file-exists-p (claude-manager-remote-test-file "ran")))))

(provide 'claude-manager-ssh-stub-test)
;;; claude-manager-ssh-stub-test.el ends here
