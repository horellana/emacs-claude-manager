;;; claude-manager-remote-ssh-test.el --- Tests against a real ssh host  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T119 and T120 (task 7.2).  T120 talks to a real host through the real ssh,
;; so it only runs when CLAUDE_MANAGER_TEST_SSH_HOST names one (for example
;; `mac'): the host must accept `ssh -o BatchMode=yes HOST' with the user's
;; keys and have the programs the preflight asks for.  It never launches
;; `claude' (the preflight resolves the real one; launching is manual test 7.3).
;; Without the variable it is skipped, which is what T119 checks.
;;
;; The launch test (type-keychain-password) needs a macOS host and is skipped on
;; any other.  It runs the production launch with a fake `claude' and with a
;; wrapper of `security' that names a keychain it creates, with an invented
;; password, in a `mktemp' directory of the host, and deletes at the end.  It
;; never names, unlocks or locks the default keychain: it only reads the keychain
;; list and the name of the default one, and checks that they did not change.
;; It does not run the preflight, which unlocks the default keychain.  If Emacs
;; dies halfway, remove what is left on the host with
;; `security delete-keychain DIR/t.keychain-db' and `rm -rf DIR', where DIR is
;; /tmp/cm-keychain.XXXXXX.
;;
;; Run it with:
;;   CLAUDE_MANAGER_TEST_SSH_HOST=mac guix shell --pure \
;;     --preserve='^(CLAUDE_MANAGER_TEST_SSH_HOST|SSH_AUTH_SOCK)$' \
;;     -m manifest.scm -- make test-ssh

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-remote nil t)
(require 'claude-manager-channel nil t)

(defconst claude-manager-remote-ssh-test--real-ssh
  (let ((override (getenv "CLAUDE_MANAGER_TEST_SSH_PROGRAM")))
    (expand-file-name (if (and override (not (string-empty-p override)))
                          override
                        (or (executable-find "ssh") "ssh"))))
  "Absolute path of the real ssh, resolved at load time.
That is before any test puts the guard of test/bin first on PATH.  Set
CLAUDE_MANAGER_TEST_SSH_PROGRAM to use another one.")

(defconst claude-manager-remote-ssh-test--variable "CLAUDE_MANAGER_TEST_SSH_HOST")

(defun claude-manager-remote-ssh-test--host ()
  (let ((host (getenv claude-manager-remote-ssh-test--variable)))
    (and host (not (string-empty-p host)) host)))

(defun claude-manager-remote-ssh-test--ssh (host forward stdin command)
  "Run the real ssh to HOST with `-R FORWARD' (or none), STDIN and COMMAND.
Emacs keeps serving its sockets meanwhile.  Return (EXIT . OUTPUT)."
  (let* ((buf (generate-new-buffer " *cm-real-ssh*"))
         (proc (make-process
                :name "cm-real-ssh" :buffer buf :noquery t
                :connection-type 'pipe :coding 'utf-8
                ;; The default sentinel would write in the output.
                :sentinel #'ignore
                :command (append (list claude-manager-remote-ssh-test--real-ssh
                                       "-o" "BatchMode=yes"
                                       "-o" "ConnectTimeout=10"
                                       "-o" "ExitOnForwardFailure=yes")
                                 (and forward (list "-R" forward))
                                 (list host "--" command)))))
    (unwind-protect
        (progn
          (when stdin (process-send-string proc stdin))
          (process-send-eof proc)
          (claude-manager-test-wait-for-process proc 40)
          (when (process-live-p proc) (delete-process proc))
          (cons (process-exit-status proc)
                (with-current-buffer buf (buffer-string))))
      (kill-buffer buf))))

(ert-deftest claude-manager-real-host-preflight-and-remote-events-reach-the-local-server ()
  "T115: real preflight; the generated hook command over a real -R socket delivers an event; the socket is 0600 in a 0700 directory; no claude is launched."
  :tags '(:ssh :integration)
  (let ((host (claude-manager-remote-ssh-test--host)))
    (skip-unless host)
    (claude-manager-core-test-with
     (claude-manager-test-with-real-timers
      (claude-manager-startup)
      (let* ((claude-manager-ssh-program claude-manager-remote-ssh-test--real-ssh)
             (s (claude-manager-core-test-create "proj"))
             (id (claude-manager-session-id s))
             (local-socket (claude-manager-channel-socket))
             ;; (1) The real preflight passes.
             (pre (let ((calls nil))
                    (claude-manager-remote--preflight
                     (list :user nil :host host :port nil :path "~") id nil nil
                     (lambda (&rest args) (push args calls)))
                    (should (claude-manager-test-wait-until (lambda () calls) 30))
                    ;; The callback gets (PLIST ERR).
                    (should (null (cadr (car calls))))
                    (car (car calls))))
             (cache (concat (plist-get pre :home) "/.cache/claude-manager"))
             (sock1 (format "%s/%s-%s.sock" cache id "c0ffee01"))
             (sock2 (format "%s/%s-%s.sock" cache id "c0ffee02")))
        (unwind-protect
            (progn
              (should (string-prefix-p "/" (plist-get pre :home)))
              (dolist (key '(:claude :jq :timeout :nc))
                (should (string-prefix-p "/" (plist-get pre key))))
              (should (memq (plist-get pre :auth) '(ok locked)))
              ;; (2) The hook command of the remote settings, run on the host
              ;; with a fixture on stdin, reaches the channel of this Emacs.  The session
              ;; stays open a little: the hook script delivers detached.
              (let* ((settings (claude-manager-remote--settings id sock1 pre))
                     (obj (json-parse-string settings :object-type 'alist))
                     (stop (aref (alist-get 'Stop (alist-get 'hooks obj)) 0))
                     (cmd (alist-get 'command (aref (alist-get 'hooks stop) 0)))
                     (result (claude-manager-remote-ssh-test--ssh
                              host (concat sock1 ":" local-socket)
                              (claude-manager-test-fixture "stop" id)
                              (concat cmd "; sleep 2"))))
                (should (eql 0 (car result)))
                (should (claude-manager-core-test-wait-state s 'done 10)))
              ;; (3) On the host the socket is 0600 and its directory 0700.
              (let* ((result (claude-manager-remote-ssh-test--ssh
                              host (concat sock2 ":" local-socket) nil
                              (format "ls -ld %s; ls -ld %s; sleep 1" sock2 cache)))
                     (out (cdr result)))
                (should (eql 0 (car result)))
                (should (string-match-p "^srw-------[@+.]? " out))
                (should (string-match-p "^drwx------[@+.]? .*claude-manager$" out))))
          ;; (4) The real ssh leaves the sockets: remove them.
          (claude-manager-remote-ssh-test--ssh
           host nil nil (format "rm -f %s %s" sock1 sock2))))))))

;;; The launch against a throwaway keychain of a real Mac

(defconst claude-manager-remote-ssh-test--directory-regexp
  "\\`/tmp/cm-keychain\\.[A-Za-z0-9]\\{6\\}\\'"
  "What `mktemp' returns for the directory of the throwaway keychain.
Nothing is removed from the host unless its directory matches.")

(defun claude-manager-remote-ssh-test--sh (host script)
  "Run SCRIPT with `sh' on HOST, whatever its login shell; return (EXIT . OUTPUT)."
  (claude-manager-remote-ssh-test--ssh host nil script "/bin/sh -s"))

(defun claude-manager-remote-ssh-test--sh-ok (host script)
  "Like `--sh', failing unless SCRIPT exits 0; return the output, trimmed."
  (let ((result (claude-manager-remote-ssh-test--sh host script)))
    (unless (eql 0 (car result))
      (ert-fail (format "On %s, exit %s: %s" host (car result) (cdr result))))
    (string-trim (cdr result))))

(defun claude-manager-remote-ssh-test--keychains (host)
  "The keychain search list and the default keychain of HOST, both only read."
  (concat (claude-manager-remote-ssh-test--sh-ok host "security list-keychains")
          "\n--\n"
          (claude-manager-remote-ssh-test--sh-ok host "security default-keychain")))

(defun claude-manager-remote-ssh-test--write (host file text)
  "Write the executable script TEXT to FILE on HOST."
  (claude-manager-remote-ssh-test--sh-ok
   host (format "cat > %s <<'CM_SCRIPT'\n%sCM_SCRIPT\nchmod 700 %s\n"
                (claude-manager-remote--quote file) text
                (claude-manager-remote--quote file))))

(defun claude-manager-remote-ssh-test--security-script (dir password)
  "The `security' of the launch: it only unlocks the keychain in DIR.
It locks it first, or unlocks it with PASSWORD while DIR/open exists, so the
prompt is seen in both states."
  (format "#!/bin/sh
[ $# -eq 1 ] && [ \"$1\" = unlock-keychain ] || exit 64
if [ -e %1$s/open ]; then
  /usr/bin/security unlock-keychain -p %2$s %1$s/t.keychain-db || exit 70
else
  /usr/bin/security lock-keychain %1$s/t.keychain-db || exit 70
fi
exec /usr/bin/security unlock-keychain %1$s/t.keychain-db
" dir password))

(defun claude-manager-remote-ssh-test--claude-script (dir)
  "A `claude' that is logged in when the keychain in DIR is unlocked.
Any other call than `auth status' creates DIR/started and waits for DIR/exit."
  (format "#!/bin/sh
if [ \"$1\" = auth ] && [ \"$2\" = status ]; then
  if /usr/bin/security show-keychain-info %1$s/t.keychain-db >/dev/null 2>&1; then
    printf '{\"loggedIn\": true}\\n'
    exit 0
  fi
  printf '{\"loggedIn\": false}\\n'
  exit 1
fi
: > %1$s/started
n=0
while [ ! -e %1$s/exit ] && [ \"$n\" -lt 120 ]; do sleep 1; n=$((n + 1)); done
exit 0
" dir))

(defun claude-manager-remote-ssh-test--programs (host)
  "HOME and the programs the launch needs on HOST, found on its login PATH.
A plist like that of the preflight, which is not run here."
  (let* ((script (concat "echo \"cm-home=$HOME\"\n"
                         "for p in jq timeout nc; do\n"
                         "  echo \"cm-$p=$(command -v \"$p\")\"\n"
                         "done\n"))
         (result (claude-manager-remote-ssh-test--ssh
                  host nil nil (claude-manager-remote--login-command script)))
         (found nil))
    (unless (eql 0 (car result))
      (ert-fail (format "On %s, exit %s: %s" host (car result) (cdr result))))
    (dolist (name '("home" "jq" "timeout" "nc"))
      (unless (string-match (format "^cm-%s=\\(/.*[^\r\n]\\)\r?$" name)
                            (cdr result))
        (ert-fail (format "%s has no %s" host name)))
      (setq found (plist-put found (intern (concat ":" name))
                             (match-string 1 (cdr result)))))
    found))

(defun claude-manager-remote-ssh-test--launch (host dir pre password)
  "Launch a session on HOST in DIR with the plist PRE and PASSWORD.
Return the session."
  (let* ((id (claude-manager-uuid))
         (path (format "/ssh:%s:%s" host dir))
         (session (make-claude-manager-session
                   :id id :claude-session-id id :dir path :state 'idle
                   :changed-at (claude-manager-now)
                   :created (claude-manager-now))))
    (claude-manager-session-register session)
    (claude-manager-core--remote-launch
     session (claude-manager-remote--parse path) pre
     (list "--session-id" id) nil password)
    session))

(defun claude-manager-remote-ssh-test--terminal (buffer)
  "The text of the terminal BUFFER, without the line breaks of wrapping."
  (with-current-buffer buffer
    (replace-regexp-in-string "\n" "" (buffer-substring-no-properties
                                       (point-min) (point-max)))))

(defun claude-manager-remote-ssh-test--wait-started (host dir)
  "Wait on HOST until the fake claude of DIR started."
  (claude-manager-remote-ssh-test--sh-ok
   host (format "i=0
while [ ! -e %1$s/started ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
test -e %1$s/started
" dir)))

(defun claude-manager-remote-ssh-test--finish (host dir session)
  "Make the fake claude of SESSION in DIR on HOST exit and wait for the end."
  (claude-manager-remote-ssh-test--sh-ok host (format ": > %s/exit\n" dir))
  (should (claude-manager-core-test-wait-state session 'dead 30)))

(ert-deftest claude-manager-real-host-launch-types-the-password-of-a-throwaway-keychain ()
  "A real Mac asks on the terminal of the production launch and takes what is typed: right, wrong and already unlocked.
Only a keychain created by the test is named; the keychains of the host are as before."
  :tags '(:ssh :integration)
  (let ((host (claude-manager-remote-ssh-test--host)))
    (skip-unless host)
    (let ((uname (claude-manager-remote-ssh-test--ssh host nil nil "uname -s")))
      (should (eql 0 (car uname)))
      (skip-unless (equal "Darwin" (string-trim (cdr uname)))))
    (claude-manager-core-test-with
     (claude-manager-test-with-real-timers
      (claude-manager-startup)
      ;; Without a default keychain, creating one could make it the default.
      (let ((default (claude-manager-remote-ssh-test--sh
                      host "security default-keychain")))
        (skip-unless (and (eql 0 (car default))
                          (string-search "keychain" (cdr default)))))
      (let* ((claude-manager-ssh-program claude-manager-remote-ssh-test--real-ssh)
             (before (claude-manager-remote-ssh-test--keychains host))
             (default (claude-manager-remote-ssh-test--sh-ok
                       host "security default-keychain"))
             ;; Invented, and it protects nothing.
             (password (concat "cm-" (md5 (format "%s %s" (random t) (float-time)))))
             (wrong (concat password "-wrong"))
             (dir (claude-manager-remote-ssh-test--sh-ok
                   host "d=$(mktemp -d /tmp/cm-keychain.XXXXXX) && chmod 700 \"$d\" && echo \"$d\""))
             (sessions nil)
             (home nil))
        (should (string-match-p claude-manager-remote-ssh-test--directory-regexp
                                dir))
        (unwind-protect
            (let* ((keychain (concat dir "/t.keychain-db"))
                   (programs (claude-manager-remote-ssh-test--programs host))
                   (pre (list :os "Darwin"
                              :claude (concat dir "/claude")
                              :jq (plist-get programs :jq)
                              :timeout (plist-get programs :timeout)
                              :nc (plist-get programs :nc)
                              :security (concat dir "/security")
                              :home (plist-get programs :home)
                              :dir dir :auth 'locked)))
              (setq home (plist-get programs :home))
              (claude-manager-remote-ssh-test--sh-ok
               host (format "security create-keychain -p %s %s\n"
                            password keychain))
              ;; create-keychain may add to the search list (delete-keychain,
              ;; below, takes it out again) but must not change the default.
              (should (equal default (claude-manager-remote-ssh-test--sh-ok
                                      host "security default-keychain")))
              (claude-manager-remote-ssh-test--write
               host (concat dir "/security")
               (claude-manager-remote-ssh-test--security-script dir password))
              (claude-manager-remote-ssh-test--write
               host (concat dir "/claude")
               (claude-manager-remote-ssh-test--claude-script dir))
              (claude-manager-remote-ssh-test--sh-ok
               host "mkdir -p \"$HOME/.cache\" && { [ -d \"$HOME/.cache/claude-manager\" ] || mkdir -m 700 \"$HOME/.cache/claude-manager\"; }\n")
              (dolist (case (list (list "right password" password nil t)
                                  (list "wrong password" wrong nil nil)
                                  (list "keychain already open" password t t)))
                (pcase-let ((`(,name ,typed ,open ,starts) case))
                  (ert-info (name)
                    (claude-manager-remote-ssh-test--sh-ok
                     host (format "rm -f %1$s/started %1$s/exit %1$s/open\n%2$s"
                                  dir (if open (format ": > %s/open\n" dir) "")))
                    (let* ((session (claude-manager-remote-ssh-test--launch
                                     host dir pre typed))
                           (handle (claude-manager-session-handle session))
                           (buffer (claude-manager-host-buffer handle)))
                      (push session sessions)
                      (should (claude-manager-test-wait-until
                               (lambda ()
                                 (string-search
                                  "password to unlock"
                                  (claude-manager-remote-ssh-test--terminal
                                   buffer)))
                               30))
                      (if starts
                          (progn
                            (claude-manager-remote-ssh-test--wait-started host dir)
                            (claude-manager-remote-ssh-test--finish
                             host dir session))
                        (should (claude-manager-core-test-wait-state
                                 session 'dead 30))
                        (should (eql 3 (claude-manager-host-exit-status handle)))
                        (should (string-search
                                 "claude-manager: keychain-unlock-failed"
                                 (claude-manager-remote-ssh-test--terminal
                                  buffer)))
                        (claude-manager-remote-ssh-test--sh-ok
                         host (format "test ! -e %s/started\n" dir)))
                      (should-not (string-search
                                   typed
                                   (claude-manager-remote-ssh-test--terminal
                                    buffer))))))))
          ;; Each step on its own, so one that fails leaves the others to run.
          (dolist (session sessions)
            (ignore-errors
              (claude-manager-host-kill
               (claude-manager-session-handle session))))
          (when (string-match-p claude-manager-remote-ssh-test--directory-regexp
                                dir)
            ;; delete-keychain also takes it out of the search list.
            (ignore-errors
              (claude-manager-remote-ssh-test--sh
               host (format "security delete-keychain %s/t.keychain-db\n" dir)))
            (ignore-errors
              (claude-manager-remote-ssh-test--sh
               host (format "rm -rf -- %s\n" dir))))
          (when home
            (dolist (session sessions)
              (ignore-errors
                (claude-manager-remote-ssh-test--sh
                 host (format "rm -f -- %s/.cache/claude-manager/%s-*.sock\n"
                              (claude-manager-remote--quote home)
                              (claude-manager-session-id session))))))
          (claude-manager-test-kill-terminal-buffers))
        (should (equal before (claude-manager-remote-ssh-test--keychains
                               host))))))))

(ert-deftest claude-manager-the-real-keychain-test-is-skipped-without-its-variable ()
  "With CLAUDE_MANAGER_TEST_SSH_HOST unset, the launch test is skipped, never failed."
  :tags '(:integration)
  (let* ((process-environment
          (cons claude-manager-remote-ssh-test--variable process-environment))
         (result (ert-run-test
                  (ert-get-test
                   'claude-manager-real-host-launch-types-the-password-of-a-throwaway-keychain))))
    (should (ert-test-skipped-p result))))

(ert-deftest claude-manager-the-real-keychain-test-is-skipped-on-a-host-that-is-not-macos ()
  "On a Linux host (the fake ssh) the launch test is skipped before it creates a keychain."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :env '("SSH_STUB_UNAME=Linux" "CLAUDE_MANAGER_TEST_SSH_HOST=testhost")
    (let* ((claude-manager-remote-ssh-test--real-ssh
            claude-manager-remote-test-stub)
           (result (ert-run-test
                    (ert-get-test
                     'claude-manager-real-host-launch-types-the-password-of-a-throwaway-keychain)))
           (calls (claude-manager-remote-test-calls)))
      (should (ert-test-skipped-p result))
      ;; It did ask the host, and only that.
      (should (= 1 (length calls)))
      (dolist (call calls)
        (should-not (cl-some (lambda (arg)
                               (string-search "create-keychain" arg))
                             (plist-get call :argv)))))))

(ert-deftest claude-manager-the-real-keychain-test-goes-past-the-macos-check-on-a-mac ()
  "On a host that says Darwin the launch test goes on to ask for the default keychain.
The fake `security' refuses, so it stops there with nothing created.  Without
this, a check that never passes would skip the test on every Mac."
  :tags '(:integration)
  (claude-manager-remote-test-with
    :programs '("uname" "claude" "git" "security")
    :env '("SSH_STUB_UNAME=Darwin" "CLAUDE_MANAGER_TEST_SSH_HOST=testhost")
    (let* ((claude-manager-remote-ssh-test--real-ssh
            claude-manager-remote-test-stub)
           ;; Whatever Emacs still has to run when a process ends, its sentinel
           ;; above all, runs before the output is read: otherwise it is a
           ;; matter of timing whether a sentinel spoils that output.
           (drain (lambda (&rest _) (accept-process-output nil 0.1)))
           (result nil))
      (unwind-protect
          (progn
            (advice-add 'claude-manager-test-wait-for-process :after drain)
            (setq result
                  (ert-run-test
                   (ert-get-test
                    'claude-manager-real-host-launch-types-the-password-of-a-throwaway-keychain))))
        (advice-remove 'claude-manager-test-wait-for-process drain))
      (should (equal "default-keychain\n"
                     (claude-manager-remote-test-read ".stub-keychain/refused")))
      (should (ert-test-skipped-p result))
      ;; `uname' and that question, and nothing after them.
      (should (= 2 (length (claude-manager-remote-test-calls)))))))

(ert-deftest claude-manager-the-real-host-test-is-skipped-without-its-variable ()
  "T119: with CLAUDE_MANAGER_TEST_SSH_HOST unset, T120 is skipped, never failed."
  :tags '(:integration)
  (let* ((process-environment
          (cons claude-manager-remote-ssh-test--variable process-environment))
         (test (ert-get-test
                'claude-manager-real-host-preflight-and-remote-events-reach-the-local-server))
         (result (ert-run-test test)))
    (should-not (claude-manager-remote-ssh-test--host))
    (should (ert-test-skipped-p result))))

(provide 'claude-manager-remote-ssh-test)
;;; claude-manager-remote-ssh-test.el ends here
