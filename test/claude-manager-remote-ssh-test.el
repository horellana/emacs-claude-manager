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
;; Run it with:
;;   CLAUDE_MANAGER_TEST_SSH_HOST=mac guix shell --pure -m manifest.scm -- \
;;     make test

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
