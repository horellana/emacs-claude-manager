;;; claude-manager-remote-core-test.el --- Remote sessions in core  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T78-T111 (tasks 3.5 core side, 5.1, 5.2, 5.3 and 6.1 core side) at the
;; level of `claude-manager-create', `claude-manager-resume',
;; `claude-manager-kill' and the title reader, for sessions whose directory is
;; a TRAMP name `/ssh:testhost:PATH'.
;;
;; Everything runs against the fake remote of claude-manager-remote-test-helper
;; (test/bin/ssh-stub): the launch goes through the real eat backend
;; (terminal) with `claude-manager-ssh-program' pointing at the stub, and the
;; "remote" claude is the pipeline stub (see test/bin/claude-pipeline-stub).
;; The backend bound in `claude-manager-backend' (the spy of the core tests)
;; serves local sessions only.
;;
;; Operations end in a callback (non-blocking-session-ops): `claude-manager-create'
;; and `claude-manager-resume' return at once.  Tests that need the end of one
;; await it with `claude-manager-remote-core-test-create' or
;; `claude-manager-core-test-await-answering' / `-late-error', which press R on
;; a paused (CONFIRM) row, so the questions are still answered by the
;; stubbed `y-or-n-p' of `claude-manager-remote-core-test-ui'.  "Does not
;; ask" is asserted as "did not pause" (the fourth value of the await).
;;
;; The E-level cases T87, T90, T91, T103 and T112-T118 are in
;; claude-manager-remote-pipeline-test.el, which uses the helpers below.
;;
;; What these tests rely on beyond the spec (the implementer follows it):
;; - the user is asked with `read-passwd' (what `password-read' calls) and
;;   `y-or-n-p'; both are stubbed here and the prompts recorded;
;; - the remote claude is run through the stub as in test/bin/remote/claude:
;;   control files in $HOME/pipe/ of the fake remote;
;; - the host of the password-cache key `claude-manager:HOST' is the bare host
;;   name (here `testhost'), without user or port.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'server)
(require 'json)
(require 'tramp)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-chain-test-helper)
(require 'claude-manager-remote nil t)
(require 'claude-manager-channel nil t)
(require 'claude-manager-commands nil t)

;; Timing knobs of the remote scripts and of the resume (see core.el).
(defvar claude-manager-core--stop-script-wait)
(defvar claude-manager-core--end-orphan-wait)
(defvar claude-manager-core--watcher-poll)
(defvar claude-manager-core--watcher-grace)
(defvar claude-manager-core--kill-grace)

;;; T78 unsupported methods

(ert-deftest claude-manager-create-refuses-a-remote-path-that-is-not-plain-ssh-without-touching-anything ()
  "T78: another method or several hops is a user-error; no ssh call, no session, no file, no buffer."
  :tags '(:integration)
  (dolist (path '("/scp:testhost:/tmp" "/ssh:a|ssh:b:/tmp" "/sudo::/tmp"))
    (claude-manager-remote-core-test-with
      (let ((msg (claude-manager-remote-core-test--refused
                  (lambda () (claude-manager-create path)))))
        (should (stringp msg))
        (should-not (string-empty-p msg))
        (should (null (claude-manager-remote-test-calls)))))))

;;; T79 preflight refusals

(defmacro claude-manager-remote-core-test--refusal (name doc opts regexp)
  "Define test NAME: create on a host set up by OPTS is refused naming REGEXP."
  (declare (indent 2))
  `(ert-deftest ,name ()
     ,doc
     :tags '(:integration)
     (claude-manager-remote-core-test-with ,@opts
       (let ((msg (claude-manager-remote-core-test--refused-late
                    (claude-manager-create
                     (claude-manager-remote-core-test-tramp
                      (claude-manager-remote-core-test-dir "proj"))))))
         (should (string-match-p claude-manager-remote-core-test--host msg))
         (should (string-match-p ,regexp msg))))))

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-without-jq-naming-host-and-program
  "T79: jq missing: error naming host and jq; only the preflight ran."
  (:hide '("jq")) "jq")

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-whose-nc-has-no-unix-sockets
  "T79: nc without -U: error naming host and nc; only the preflight ran."
  (:programs '("uname" "claude" "git" "nc")) "\\<nc\\>")

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-that-answers-255
  "T79: ssh exits 255: error naming the host; no launch."
  (:env '("SSH_STUB_EXIT=255")) "")

(claude-manager-remote-core-test--refusal
    claude-manager-create-refuses-a-host-where-claude-is-not-logged-in
  "T79: auth none: error naming the host and Claude; no launch."
  (:env '("SSH_STUB_AUTH")) "Claude")

(ert-deftest claude-manager-create-refuses-a-missing-remote-directory-naming-it ()
  "T79: a directory that does not exist is an error naming it; no launch, no row."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((msg (claude-manager-remote-core-test--refused-late
                 (claude-manager-create
                  (claude-manager-remote-core-test-tramp
                   (claude-manager-remote-test-file "no-such-dir"))))))
      (should (string-match-p "no-such-dir" msg)))))

;;; T80-T84 the launch

(defun claude-manager-remote-core-test--wait-group-gone (pgid)
  "Wait in real time until the remote group PGID has ended; fail if it does not.
With a watcher of 1 s + 1 s (the callers bind it) that takes about 2 s."
  (should (claude-manager-test-wait-until
           (lambda () (not (claude-manager-remote-test-group-alive-p pgid)))
           4)))

(ert-deftest claude-manager-create-runs-one-preflight-then-one-tty-launch-with-the-ssh-options ()
  "T80: one preflight, one launch: -tt, keepalive options, -R and the port and user of the path.
T97: the forwarded socket is the channel socket of this Emacs, not the Emacs server's."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-remote-core-test-create-at
               (claude-manager-remote-core-test-tramp dir "bob" 2222)))
           (id (claude-manager-session-id s))
           (launches (claude-manager-remote-core-test-wait-launches 1)))
      (should (= 1 (length launches)))
      (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
      (should-not (member "-tt" (plist-get
                                 (car (claude-manager-remote-test-calls)) :argv)))
      (let ((argv (plist-get (car launches) :argv)))
        (should (member "-tt" argv))
        (should (member "ExitOnForwardFailure=yes" argv))
        (should (member "ServerAliveInterval=15" argv))
        (should (member "ServerAliveCountMax=3" argv))
        (should (equal "2222" (cadr (member "-p" argv))))
        (should (equal "bob" (cadr (member "-l" argv))))
        (should (member claude-manager-remote-core-test--host argv))
        (should (string-match-p
                 (concat "\\`" (regexp-quote claude-manager-remote-test-home)
                         "/\\.cache/claude-manager/" (regexp-quote id)
                         "-[0-9a-f]\\{8\\}\\.sock:"
                         (regexp-quote (claude-manager-channel-socket)) "\\'")
                 (cadr (member "-R" argv))))))))

(ert-deftest claude-manager-remote-launch-forwards-the-channel-socket-not-the-emacs-server ()
  "T97: -R forwards the private channel socket and nothing of server.el appears in the launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((server-socket-dir (claude-manager-test-make-socket-dir))
           (server-name "cmremsrv")
           (server-process nil)
           (s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (call (car (claude-manager-remote-core-test-wait-launches 1)))
           (argv (plist-get call :argv))
           (forward (cadr (member "-R" argv)))
           (local (cadr (split-string forward ":"))))
      (should (equal (claude-manager-channel-socket) local))
      (should (file-exists-p local))
      (should (string-prefix-p
               (file-name-as-directory (claude-manager-channel-directory)) local))
      (should-not (string-search server-name (mapconcat #'identity argv " ")))
      (should-not (string-search
                   (expand-file-name server-name server-socket-dir)
                   (mapconcat #'identity argv " ")))
      (should-not (string-search "emacsclient" (mapconcat #'identity argv " ")))
      (should-not (and (processp server-process) (process-live-p server-process)))
      (should (string-search id forward)))))

(ert-deftest claude-manager-remote-create-with-a-foreign-channel-directory-refuses ()
  "T98: a channel directory open to others fails the remote create naming it; nothing is forwarded."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let ((chan (directory-file-name (claude-manager-channel-directory))))
      (make-directory chan t)
      (set-file-modes chan #o755)
      ;; Whether the refusal comes at once or at the launch step is left open.
      (let* ((buffers (claude-manager-remote-core-test--visible-buffers))
             (msg (condition-case err
                      (claude-manager-remote-core-test--refused-late
                        (claude-manager-create
                         (claude-manager-remote-core-test-tramp
                          (claude-manager-remote-core-test-dir "proj"))))
                    (user-error (cadr err)))))
        (claude-manager-remote-core-test--left-nothing buffers nil)
        (should (string-search chan msg))
        (should-not (claude-manager-channel-socket))))))

(ert-deftest claude-manager-create-stores-the-physical-remote-path-as-the-tramp-dir ()
  "T81: the session dir and the registry dir are /ssh:HOST:PHYSICAL-PATH, links resolved."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((real (claude-manager-remote-core-test-dir "real"))
           (link (claude-manager-remote-test-file "link")))
      (make-symbolic-link real link)
      (let* ((s (claude-manager-remote-core-test-create-at
                 (claude-manager-remote-core-test-tramp link)))
             (expected (claude-manager-remote-core-test-tramp
                        (file-truename real))))
        (should (equal expected (claude-manager-session-dir s)))
        (should (equal expected
                       (plist-get (claude-manager-core-test-saved-entry
                                   (claude-manager-session-id s))
                                  :dir)))))))

(ert-deftest claude-manager-create-runs-the-claude-found-on-the-login-path-with-id-and-settings ()
  "T82: claude exists only on the login PATH; it runs with --session-id ID and --settings JSON."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :programs '("uname" "git")
    :login-programs '("claude")
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((args (claude-manager-remote-core-test-stub-args)))
        (should (equal (list "--session-id" id "--settings")
                       (seq-take args 3)))
        (let ((json (json-parse-string (nth 3 args) :object-type 'alist)))
          (should (alist-get 'hooks json)))
        (should-not (string-match-p "--nc" (nth 3 args)))
        (should-not (string-match-p "emacsclient\\|base64" (nth 3 args)))))))

(ert-deftest claude-manager-create-gives-the-remote-claude-the-configured-term ()
  "T83: the remote TERM is `claude-manager-remote-term'."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-create "proj")
    (should (claude-manager-remote-core-test-wait-ready))
    (should (equal claude-manager-remote-term
                   (claude-manager-remote-core-test-ctl-read "term")))
    ;; Design D9: the remote has no terminfo of eat, so COLORTERM says colors.
    (should (equal "truecolor"
                   (claude-manager-remote-core-test-ctl-read "colorterm")))))

(ert-deftest claude-manager-remote-sessions-never-open-a-tramp-connection ()
  "T84: create, kill and resume leave no TRAMP connection and never reach the real ssh."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-core--watcher-poll 1)
           (claude-manager-core--watcher-grace 1)
           (s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (null (tramp-list-connections)))
      (let ((pgid (claude-manager-remote-core-test-pgid)))
        (claude-manager-kill id)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (claude-manager-remote-core-test--wait-group-gone pgid))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-test-launched (claude-manager-resume id))
      (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (null (tramp-list-connections)))
      (claude-manager-kill id)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (null (tramp-list-connections)))
      (should-not (file-exists-p
                   (expand-file-name "ssh-guard.log" (getenv "HOME")))))))

;;; T85-T89 keychain password

(ert-deftest claude-manager-create-on-an-unlocked-keychain-never-asks-for-a-password ()
  "T85: Darwin with the keychain open: no password prompt; claude is authenticated."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :programs '("uname" "claude" "git" "security")
    :env '("SSH_STUB_UNAME=Darwin" "SSH_STUB_AUTH" "SSH_STUB_KEYCHAIN=open")
    (claude-manager-remote-core-test-ui "never-used" nil
      (let ((result (claude-manager-core-test-await-answering
                      (claude-manager-create
                       (claude-manager-remote-core-test-tramp
                        (claude-manager-remote-core-test-dir "proj"))))))
        (should (eq 'ok (nth 0 result)))
        (should (= 0 (nth 3 result))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (null claude-manager-remote-core-test--password-prompts))
      (should (equal "ok" (claude-manager-remote-core-test-ctl-read "auth"))))))

(ert-deftest claude-manager-create-on-a-locked-keychain-asks-once-hidden-and-verifies-over-stdin ()
  "T86: the create pauses; R asks one hidden prompt naming the host; the password reaches security by stdin; session launched."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (pcase-let ((`(,status ,s ,_err ,pauses)
                   (claude-manager-core-test-await-answering
                     (claude-manager-create
                      (claude-manager-remote-core-test-tramp
                       (claude-manager-remote-core-test-dir "proj"))))))
        (should (eq 'ok status))
        (should (= 1 pauses))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should (string-match-p claude-manager-remote-core-test--host
                                (car claude-manager-remote-core-test--password-prompts)))
        (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
        (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
        ;; The preflight and the verification are the two calls without a tty.
        (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
        (should (cl-some
                 (lambda (line)
                   (and (string-match-p " match " line)
                        (string-match-p
                         (format "stdin-bytes=%d "
                                 (string-bytes
                                  claude-manager-remote-core-test--password))
                         line)))
                 (claude-manager-remote-core-test-keychain-log)))))))

(ert-deftest claude-manager-create-with-a-wrong-keychain-password-fails-and-forgets-it ()
  "T88: user-error naming the host; no launch, row or registry; the password is not cached."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    ;; Answering the pause opens the panel: have it before the snapshot.
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui "bad-pw-1" nil
      (let ((msg (claude-manager-remote-core-test--refused-late
                   (claude-manager-create
                    (claude-manager-remote-core-test-tramp
                     (claude-manager-remote-core-test-dir "proj")))
                   ;; The preflight and the verification are two calls.
                   2)))
        (should (string-match-p claude-manager-remote-core-test--host msg)))
      (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
      (should-not (password-in-cache-p
                   claude-manager-remote-core-test--password-key))
      ;; The wrong password did go over stdin, and did not unlock anything.
      (should (cl-some (lambda (l) (and (string-match-p "no-match" l)
                                        (string-match-p "stdin-bytes=8 " l)))
                       (claude-manager-remote-core-test-keychain-log))))))

(ert-deftest claude-manager-a-remembered-keychain-password-is-not-asked-again-by-create-or-resume ()
  "T89: two creates pause together; answering the first caches the password, so the second and a resume do not ask again."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (claude-manager-remote-core-test-boot)
      ;; One control directory per session, to read the group of A alone.
      (write-region "" nil (claude-manager-remote-test-file "pipe-per-session")
                    nil 'silent)
      (let* ((claude-manager-core--watcher-poll 1)
             (claude-manager-core--watcher-grace 1)
             (ha (claude-manager-test-start
                   (claude-manager-create
                    (claude-manager-remote-core-test-tramp
                     (claude-manager-remote-core-test-dir "proj-a")))))
             (hb (claude-manager-test-start
                   (claude-manager-create
                    (claude-manager-remote-core-test-tramp
                     (claude-manager-remote-core-test-dir "proj-b")))))
             (a (plist-get ha :value))
             (b (plist-get hb :value))
             (ida (claude-manager-session-id a))
             (idb (claude-manager-session-id b)))
        ;; Neither knows the password yet: both pause, and nothing is asked.
        (claude-manager-remote-core-test-wait-confirm ida)
        (claude-manager-remote-core-test-wait-confirm idb)
        (should (null claude-manager-remote-core-test--password-prompts))
        ;; The first answer asks and caches; the second finds it cached.
        (claude-manager-remote-core-test-press "R" ida)
        (should (eq 'ok (car (claude-manager-test-await-handle ha))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (claude-manager-remote-core-test-press "R" idb)
        (should (eq 'ok (car (claude-manager-test-await-handle hb))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))
        (should (claude-manager-remote-core-test-wait-ready ida))
        (let ((pgid (claude-manager-remote-core-test-pgid ida)))
          (claude-manager-kill ida)
          (should (claude-manager-core-test-wait-state a 'dead 10))
          (claude-manager-remote-core-test--wait-group-gone pgid))
        (pcase-let ((`(,status ,_session ,_err ,pauses)
                     (claude-manager-core-test-await-answering
                       (claude-manager-resume ida))))
          (should (eq 'ok status))
          (should (= 0 pauses)))
        (should (= 3 (length (claude-manager-remote-core-test-wait-launches 3))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should (claude-manager-host-live-p (claude-manager-session-handle a)))
        (should (claude-manager-host-live-p (claude-manager-session-handle b)))))))

(ert-deftest claude-manager-with-password-cache-off-the-keychain-password-is-never-remembered ()
  "With `password-cache' nil a locked-keychain create launches but caches nothing; the next create asks again."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (let ((password-cache nil))
      (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
        (claude-manager-remote-core-test-create "proj-a")
        (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (should-not (password-in-cache-p
                     claude-manager-remote-core-test--password-key))
        (claude-manager-remote-core-test-create "proj-b")
        (should (= 2 (length claude-manager-remote-core-test--password-prompts)))
        (should (= 2 (length (claude-manager-remote-core-test-wait-launches 2))))))))

;;; T92-T96 how a remote session ends

(defun claude-manager-remote-core-test--cut-connection (session)
  "Make the stub of SESSION exit 255, leaving its remote side running."
  (let ((call (claude-manager-remote-core-test--call-for
               (claude-manager-session-id session))))
    (should call)
    (signal-process (plist-get call :pid) 'SIGUSR1)))

(ert-deftest claude-manager-a-session-whose-ssh-exits-255-is-dead-because-of-the-connection ()
  "T92: SIGUSR1 to the stub (exit 255): DEAD with the connection mark in the row."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "DEAD (connection)"
                     (claude-manager-remote-core-test-label id)))
      (should (eql 255 (claude-manager-host-exit-status
                        (claude-manager-session-handle s)))))))

(ert-deftest claude-manager-a-remote-claude-that-exits-normally-is-dead-without-the-connection-mark ()
  "T93: the remote claude exits 0: DEAD, no mark."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-finish-claude)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id)))
      (should (eql 0 (claude-manager-host-exit-status
                      (claude-manager-session-handle s)))))))

(ert-deftest claude-manager-a-local-session-exiting-255-gets-no-connection-mark ()
  "T94: only remote sessions are marked: a local process exiting 255 is a plain DEAD."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-host-contract-finish
       claude-manager-backend (claude-manager-session-handle s) 255)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id)))
      (should-not (claude-manager-session-lost-connection s)))))

(ert-deftest claude-manager-resuming-after-a-lost-connection-clears-the-mark-for-a-normal-exit ()
  "T95: lost connection, resume, normal exit: the second death has no mark."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "DEAD (connection)"
                     (claude-manager-remote-core-test-label id)))
      (claude-manager-remote-core-test-kill-remote-group
       (claude-manager-remote-core-test-pgid))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-test-launched (claude-manager-resume id))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (claude-manager-remote-core-test-finish-claude)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-killing-a-remote-session-with-k-leaves-it-dead-without-the-mark ()
  "T96: k on a remote row and a yes: DEAD, no connection mark."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui nil t
      (let* ((s (claude-manager-remote-core-test-create "proj"))
             (id (claude-manager-session-id s)))
        (should (claude-manager-remote-core-test-wait-ready))
        (claude-manager-remote-core-test-command-on-row
         id #'claude-manager-kill-session)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (should (equal "DEAD" (claude-manager-remote-core-test-label id)))
        (should-not (claude-manager-session-lost-connection s))))))

;;; T97-T104 resume

(ert-deftest claude-manager-resume-after-a-cut-relaunches-the-conversation-on-the-same-host-keeping-name-and-tags ()
  "T97: --resume CLAUDE-ID, same host and physical cwd, --name, name and tags kept, IDLE, a new socket name."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-remote-core-test-create-at
               (claude-manager-remote-core-test-tramp dir)))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "api")
      (claude-manager-set-tags id '("t1" "t2"))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (claude-manager-remote-core-test-kill-remote-group
       (claude-manager-remote-core-test-pgid))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-test-launched (claude-manager-resume id))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((args (claude-manager-remote-core-test-stub-args))
            (launches (claude-manager-remote-core-test-wait-launches 2)))
        (should (equal id (cadr (member "--resume" args))))
        (should-not (member "--session-id" args))
        (should (equal "api" (cadr (member "--name" args))))
        (should (equal (file-truename dir)
                       (claude-manager-remote-core-test-ctl-read "cwd")))
        (should (member claude-manager-remote-core-test--host
                        (plist-get (nth 1 launches) :argv)))
        (should-not (equal (claude-manager-remote-core-test--socket-of (nth 0 launches))
                           (claude-manager-remote-core-test--socket-of (nth 1 launches)))))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (should (equal "api" (nth 1 (claude-manager-core-test-row id))))
      (should (equal '("t1" "t2") (claude-manager-session-tags s)))
      (should (equal "t1 t2" (nth 2 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-resume-asks-once-naming-the-host-when-the-conversation-is-still-alive ()
  "T98: a live remote claude of the conversation: y-or-n-p asked once, mentioning the host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (claude-manager-remote-test-spawn-orphan id)
      (claude-manager-remote-core-test-ui nil nil
        (claude-manager-core-test-late-error (claude-manager-resume id) 'declined)
        (should (= 1 (length claude-manager-remote-core-test--confirm-prompts)))
        (should (string-match-p claude-manager-remote-core-test--host
                                (car claude-manager-remote-core-test--confirm-prompts)))))))

(ert-deftest claude-manager-resume-declined-leaves-the-remote-process-and-the-session-untouched ()
  "T99: answering no: user-error saying it is still active on the host; no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let ((pgid (claude-manager-remote-test-spawn-orphan id)))
        (claude-manager-remote-core-test-ui nil nil
          (let ((msg (claude-manager-core-test-late-error
                       (claude-manager-resume id) 'declined)))
            (should (string-match-p claude-manager-remote-core-test--host msg))
            (should (string-match-p "still active" msg))))
        (claude-manager-test-settle 0.3)
        (should (null (claude-manager-remote-test-launch-calls)))
        (should (claude-manager-remote-test-group-alive-p pgid))
        (should (eq 'dead (claude-manager-session-state
                           (claude-manager-session-get id))))
        (should (equal "DEAD" (claude-manager-remote-core-test-label id)))))))

(ert-deftest claude-manager-resume-accepted-ends-the-remote-process-before-launching ()
  "T100: answering yes: the orphan's group is gone before the launch starts; IDLE."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let* ((pgid (claude-manager-remote-test-spawn-orphan id))
             (alive-at-launch nil)
             (probe (lambda (&rest _)
                      (push (claude-manager-remote-test-group-alive-p pgid)
                            alive-at-launch))))
        (advice-add 'claude-manager-host-start :before probe
                    '((name . cm-test-orphan-probe)))
        (unwind-protect
            (claude-manager-remote-core-test-ui nil t
              (should (eq 'ok (car (claude-manager-core-test-await-answering
                                     (claude-manager-resume id))))))
          (advice-remove 'claude-manager-host-start 'cm-test-orphan-probe))
        (should (equal '(nil) alive-at-launch))
        (should-not (claude-manager-remote-test-group-alive-p pgid))
        (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
        (should (claude-manager-remote-core-test-wait-label id "IDLE"))))))

(ert-deftest claude-manager-resume-on-a-host-that-lost-nc-names-nc-and-stays-dead ()
  "T102: no nc with -U on the host: error naming nc, no launch, DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :programs '("uname" "claude" "git" "nc")
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (let ((msg (claude-manager-core-test-late-error (claude-manager-resume id))))
        (should (string-match-p "\\<nc\\>" msg)))
      (should (null (claude-manager-remote-test-launch-calls)))
      (should (eq 'dead (claude-manager-session-state
                         (claude-manager-session-get id))))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-a-session-loaded-from-the-registry-resumes-on-its-host-with-its-name ()
  "T104: a registry session named api resumes with `R' on its host: --resume and --name api."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed
       (list :id id :dir dir :name "api" :tags '("proj")))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id)))
      (claude-manager-remote-core-test-command-on-row
       id #'claude-manager-resume-session)
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((args (claude-manager-remote-core-test-stub-args)))
        (should (equal id (cadr (member "--resume" args))))
        (should (equal "api" (cadr (member "--name" args)))))
      (should (member claude-manager-remote-core-test--host
                      (plist-get (car (claude-manager-remote-core-test-wait-launches 1))
                                 :argv)))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (should (equal "api" (nth 1 (claude-manager-core-test-row id)))))))

;;; The terminal buffer of a resumed remote session

(ert-deftest claude-manager-resuming-after-a-lost-connection-reuses-the-buffer ()
  "reuse T32: intact while the resume fails, asks or is declined; then reused, without the old text."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((claude-manager-idle-output-interval nil)
           (answer nil)
           (dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-remote-core-test-create-at
               (claude-manager-remote-core-test-tramp dir)))
           (id (claude-manager-session-id s))
           (buffer (claude-manager-core-test-buffer s))
           before)
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-core-test-print s "OLD-CONVERSATION\r\n")
      (claude-manager-remote-core-test--cut-connection s)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (setq before (claude-manager-core-test-text buffer))
      (should (string-search "OLD-CONVERSATION" before))
      (claude-manager-remote-core-test-ui nil answer
        ;; The preflight fails: the directory is gone.
        (delete-directory dir t)
        (claude-manager-core-test-late-error (claude-manager-resume id))
        (should (buffer-live-p buffer))
        (should (equal before (claude-manager-core-test-text buffer)))
        (make-directory dir t)
        ;; The remote claude is still alive: the resume asks, and is declined.
        (let ((h (claude-manager-test-start (claude-manager-resume id))))
          (claude-manager-remote-core-test-wait-confirm id 10)
          (should (equal before (claude-manager-core-test-text buffer)))
          (claude-manager-remote-core-test-press "R" id)
          (claude-manager-test-await-handle h)
          (should (eq 'declined (car (car (plist-get h :calls))))))
        (claude-manager-test-settle 0.3)
        (should (buffer-live-p buffer))
        (should (equal before (claude-manager-core-test-text buffer)))
        ;; Accepted.
        (setq answer t)
        (claude-manager-remote-core-test-reset-pipe)
        (should (eq 'ok (car (claude-manager-core-test-await-answering
                               (claude-manager-resume id))))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (should-not (claude-manager-session-lost-connection s))
      (should (eq buffer (claude-manager-core-test-buffer s)))
      (should (equal "*claude-manager:testhost:proj*" (buffer-name buffer)))
      (should-not (string-search "OLD-CONVERSATION"
                                 (claude-manager-core-test-text buffer))))))

;;; T105-T111 remote title

(defconst claude-manager-remote-core-test--transcript-name "transcript.jsonl")

(defun claude-manager-remote-core-test--put-transcript ()
  "Copy the one-title transcript into the remote HOME; return its remote path."
  (let ((dest (claude-manager-remote-test-file
               claude-manager-remote-core-test--transcript-name)))
    (copy-file claude-manager-core-test-transcript dest t)
    dest))

(defun claude-manager-remote-core-test--put-usage-transcript ()
  "Copy the usage transcript into the remote HOME; return its remote path."
  (let ((dest (claude-manager-remote-test-file "usage.jsonl")))
    (copy-file claude-manager-core-test-usage-transcript dest t)
    dest))

(ert-deftest claude-manager-stop-on-a-remote-session-reads-the-title-over-ssh-and-saves-it ()
  "T105: after a Stop the title read in the background becomes the name and is saved."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (equal "proj" (claude-manager-naming-effective-name s)))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (equal "Unico titulo" (claude-manager-session-title s)))
               10))
      (claude-manager-core-test-flush 2)
      (should (equal "Unico titulo" (claude-manager-naming-effective-name s)))
      (should (equal "Unico titulo" (nth 1 (claude-manager-core-test-row id))))
      (should (equal "Unico titulo"
                     (plist-get (claude-manager-core-test-saved-entry id) :title))))))

(defun claude-manager-remote-core-test--title-fails (path extra-env)
  "Stop a fresh remote session with transcript PATH under EXTRA-ENV; check it fails softly."
  (claude-manager-remote-core-test-boot)
  (let* ((s (claude-manager-remote-core-test-create "proj"))
         (id (claude-manager-session-id s)))
    (should (claude-manager-remote-core-test-wait-ready))
    (let ((process-environment (append extra-env process-environment)))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (let ((c (car (claude-manager-remote-core-test--tail-calls))))
                   (and c (plist-get c :exit))))
               10))
      (claude-manager-test-settle 0.3)
      (claude-manager-core-test-flush 3))
    (should-not (claude-manager-session-title s))
    (should (equal "proj" (claude-manager-naming-effective-name s)))
    (should (equal "proj" (nth 1 (claude-manager-core-test-row id))))))

(ert-deftest claude-manager-a-missing-remote-transcript-keeps-the-directory-name ()
  "T106: tail fails on a missing file: no title, the directory name stays, the panel renders."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test--title-fails
     (claude-manager-remote-test-file "no-such-transcript.jsonl") nil)))

(ert-deftest claude-manager-an-ssh-failure-while-reading-the-title-keeps-the-directory-name ()
  "T106: ssh answers 255: no title, the directory name stays, the panel renders."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test--title-fails
     (claude-manager-remote-core-test--put-transcript)
     '("SSH_STUB_EXIT=255"))))

(ert-deftest claude-manager-scheduling-a-remote-title-read-never-waits-for-ssh ()
  "T107: with a stub that sleeps 5 s, receiving a Stop and running the due timers take under 50 ms each."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      ;; Warm up the paths of the receiver before measuring.
      (claude-manager-remote-core-test-event s "UserPromptSubmit")
      (claude-manager-remote-core-test-run-due-timers)
      (let ((process-environment (cons "SSH_STUB_SLEEP=5" process-environment)))
        (unwind-protect
            (let ((t0 (float-time)) receive timers)
              (claude-manager-remote-core-test-event s "Stop" path)
              (setq receive (- (float-time) t0)
                    t0 (float-time))
              (claude-manager-remote-core-test-run-due-timers)
              (setq timers (- (float-time) t0))
              (should (< receive 0.05))
              (should (< timers 0.05))
              ;; The read did start, or the measurement means nothing.
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-remote-core-test--tail-calls))
                       5)))
          (claude-manager-remote-core-test-stop-title-reads))))))

(ert-deftest claude-manager-two-stops-during-a-slow-title-read-start-a-single-ssh-tail ()
  "T108: a second Stop while the first read is still running starts no second tail."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((process-environment (cons "SSH_STUB_SLEEP=5" process-environment)))
        (unwind-protect
            (progn
              (claude-manager-remote-core-test-event s "Stop" path)
              (claude-manager-remote-core-test-run-due-timers)
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-remote-core-test--tail-calls))
                       5))
              (claude-manager-remote-core-test-event s "UserPromptSubmit")
              (claude-manager-remote-core-test-event s "Stop" path)
              (claude-manager-remote-core-test-run-due-timers)
              (claude-manager-test-settle 0.5)
              (should (= 1 (length (claude-manager-remote-core-test--tail-calls)))))
          (claude-manager-remote-core-test-stop-title-reads))))))

(ert-deftest claude-manager-a-manually-named-remote-session-reads-the-transcript-once-for-context-only ()
  "T67: with a manual name, a Stop still reads the tail once (context), but the name stays."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-usage-transcript)))
      (claude-manager-rename (claude-manager-session-id s) "mio")
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (claude-manager-session-context s))
               10))
      (claude-manager-test-settle 0.5)
      (should (= 1 (length (claude-manager-remote-core-test--tail-calls))))
      (should (= 5 (claude-manager-session-context s)))
      ;; The title is kept even with a manual name; the name shown stays.
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (equal "mio" (claude-manager-naming-effective-name s))))))

(ert-deftest claude-manager-stop-on-a-remote-session-updates-context-and-title-with-one-tail ()
  "T66: one ssh tail yields both the context and the title; the row shows the percentage."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-remote-core-test--put-usage-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (claude-manager-session-context s))
               10))
      (claude-manager-core-test-flush 3)
      (claude-manager-test-settle 0.3)
      (should (= 5 (claude-manager-session-context s)))
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (equal "5%" (nth 6 (claude-manager-core-test-row id))))
      (should (= 1 (length (claude-manager-remote-core-test--tail-calls)))))))

(ert-deftest claude-manager-stop-on-a-remote-session-finds-the-context-behind-large-attachments ()
  "A Stop reads title and context with one ssh call although attachments follow the reply."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-test-write-transcript
                  (claude-manager-remote-test-file "att.jsonl")
                  (concat (claude-manager-test-title-line "Remoto")
                          (claude-manager-test-main-line 50000)
                          (claude-manager-test-attachments 100000)
                          (claude-manager-test-attachments 20000)))))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-remote-core-test-event s "Stop" path)
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (claude-manager-session-context s))
               10))
      (claude-manager-core-test-flush 3)
      (claude-manager-test-settle 0.3)
      (should (equal 5 (claude-manager-session-context s)))
      (should (equal "5%" (nth 6 (claude-manager-core-test-row id))))
      (should (= 1 (length (claude-manager-remote-core-test--tail-calls)))))))

(ert-deftest claude-manager-stop-on-a-remote-session-measures-the-context-against-the-reported-window ()
  "C21: the reported size wins over the default, with one ssh tail."
  :tags '(:integration)
  (let ((claude-manager-context-window-default 200000))
    (claude-manager-remote-core-test-with
      (claude-manager-remote-core-test-boot)
      (let* ((s (claude-manager-remote-core-test-create "proj"))
             (id (claude-manager-session-id s))
             (path (claude-manager-remote-core-test--put-usage-transcript)))
        (should (claude-manager-remote-core-test-wait-ready))
        (claude-manager-test-deliver
         (claude-manager-test-event-line
          id `((hook_event_name . "Stop") (session_id . ,id)
               (transcript_path . ,path)
               (context_window . ((context_window_size . 1000000))))))
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (claude-manager-session-context s))
                 10))
        (claude-manager-core-test-flush 3)
        (claude-manager-test-settle 0.3)
        (should (= 5 (claude-manager-session-context s)))
        (should (equal "5%" (nth 6 (claude-manager-core-test-row id))))
        (should (= 1 (length (claude-manager-remote-core-test--tail-calls))))))))

(ert-deftest claude-manager-an-ssh-failure-while-reading-usage-keeps-the-last-context ()
  "T68: ssh answers 255: the context stays at 40 and the row renders."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (path (claude-manager-remote-core-test--put-usage-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (setf (claude-manager-session-context s) 40)
      (let ((process-environment (cons "SSH_STUB_EXIT=255" process-environment)))
        (claude-manager-remote-core-test-event s "Stop" path)
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (let ((c (car (claude-manager-remote-core-test--tail-calls))))
                     (and c (plist-get c :exit))))
                 10))
        (claude-manager-test-settle 0.3)
        (claude-manager-core-test-flush 3))
      (should (= 40 (claude-manager-session-context s)))
      (should (equal "40%" (nth 6 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-events-other-than-stop-cause-no-ssh-call-on-a-remote-session ()
  "T110: prompts, permission and tool events leave the stub log unchanged."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (should (claude-manager-remote-core-test-wait-ready))
      (claude-manager-test-settle 0.3)
      (let ((before (length (claude-manager-remote-test-calls))))
        (dolist (fixture '("user-prompt-submit" "permission-request"
                           "post-tool-use" "user-prompt-submit"))
          (claude-manager-core-test-hook s fixture))
        (claude-manager-core-test-flush 3)
        (claude-manager-test-settle 0.5)
        (should (= before (length (claude-manager-remote-test-calls))))))))

(ert-deftest claude-manager-emacs-keeps-running-timers-while-a-remote-title-read-is-slow ()
  "T111: the largest gap of a 10 ms timer stays under 100 ms during a 5 s title read."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (path (claude-manager-remote-core-test--put-transcript)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((process-environment (cons "SSH_STUB_SLEEP=5" process-environment))
            (max-gap 0.0) (last nil) (timer nil))
        (unwind-protect
            (progn
              (claude-manager-remote-core-test-event s "Stop" path)
              (claude-manager-remote-core-test-run-due-timers)
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-remote-core-test--tail-calls))
                       5))
              (setq last (float-time))
              (setq timer (run-with-timer
                           0.01 0.01
                           (lambda ()
                             (let ((now (float-time)))
                               (setq max-gap (max max-gap (- now last)) last now)))))
              (let ((pid (plist-get (car (claude-manager-remote-core-test--tail-calls))
                                    :pid)))
                (while (claude-manager-remote-test-process-alive-p pid)
                  (accept-process-output nil 0.01)))
              (cancel-timer timer))
          (when timer (cancel-timer timer))
          (claude-manager-remote-core-test-stop-title-reads))
        (message "claude-manager T111: largest 10 ms-timer gap %.1f ms"
                 (* 1000 max-gap))
        (should (< max-gap 0.1))))))

;;; Terminal buffer name of remote sessions

(defun claude-manager-remote-core-test--buffer-name (session)
  "Name of the terminal buffer of SESSION, or nil."
  (when-let* ((h (claude-manager-session-handle session))
              (b (claude-manager-host-buffer h)))
    (buffer-name b)))

(ert-deftest claude-manager-remote-session-buffer-is-named-after-the-host-and-the-directory ()
  "T32: a session in /ssh:testhost:.../proj has the buffer *claude-manager:testhost:proj*."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj*"
                     (claude-manager-remote-core-test--buffer-name s))))))

(ert-deftest claude-manager-remote-session-buffer-name-leaves-out-the-user-and-the-port ()
  "T32: with user and port in the path, the buffer name still carries the bare host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-remote-core-test-create-at
               (claude-manager-remote-core-test-tramp dir "bob" 2222))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj*"
                     (claude-manager-remote-core-test--buffer-name s))))))

(ert-deftest claude-manager-resuming-a-killed-remote-session-reuses-the-buffer-name ()
  "T33: kill (which kills the buffer) and resume give *claude-manager:testhost:proj* again."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-core--watcher-poll 1)
           (claude-manager-core--watcher-grace 1)
           (s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((pgid (claude-manager-remote-core-test-pgid)))
        (claude-manager-kill id)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (claude-manager-remote-core-test--wait-group-gone pgid))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-test-launched (claude-manager-resume id))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj*"
                     (claude-manager-remote-core-test--buffer-name s))))))

;;; Terminal title of remote sessions (descriptive-session-names)

(defun claude-manager-remote-core-test--put-title (title)
  "Make the fake remote claude print TITLE as its terminal title at start-up."
  (let ((f (claude-manager-remote-test-file "pipe/title"))
        (coding-system-for-write 'utf-8-unix))
    (make-directory (file-name-directory f) t)
    (write-region title nil f nil 'silent)))

(defun claude-manager-remote-core-test--wait-title (session title)
  "Wait until SESSION has TITLE as its title; non-nil if it does."
  (claude-manager-test-wait-until
   (lambda ()
     (claude-manager-core-test-flush 1)
     (equal title (claude-manager-session-title session)))
   10))

(defvar claude-manager-remote-core-test--transcript-reads 0)

(defmacro claude-manager-remote-core-test--counting-transcript-reads (&rest body)
  "Run BODY counting the calls of `claude-manager-remote--read-transcript'."
  `(progn
     (setq claude-manager-remote-core-test--transcript-reads 0)
     (advice-add 'claude-manager-remote--read-transcript :before
                 (lambda (&rest _)
                   (cl-incf claude-manager-remote-core-test--transcript-reads))
                 '((name . cm-test-remote-read-spy)))
     (unwind-protect (progn ,@body)
       (advice-remove 'claude-manager-remote--read-transcript
                      'cm-test-remote-read-spy))))

(ert-deftest claude-manager-a-remote-terminal-title-names-the-session-and-its-buffer-without-reading-the-transcript ()
  "T35: the title printed over ssh is the name and the buffer follows it; no transcript is read."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test--put-title "✳ Lentitud del CI en synapse")
    (claude-manager-remote-core-test--counting-transcript-reads
     (let* ((s (claude-manager-remote-core-test-create "proj"))
            (id (claude-manager-session-id s)))
       (should (claude-manager-remote-core-test-wait-ready))
       (should (claude-manager-remote-core-test--wait-title
                s "Lentitud del CI en synapse"))
       (should (equal "Lentitud del CI en synapse"
                      (claude-manager-naming-effective-name s)))
       (should (equal "*claude-manager:testhost:proj* Lentitud del CI en synapse"
                      (claude-manager-remote-core-test--buffer-name s)))
       (should (claude-manager-host-live-p (claude-manager-session-handle s)))
       (claude-manager-core-test-flush 2)
       (should (equal "Lentitud del CI en synapse"
                      (nth 1 (claude-manager-core-test-row id))))
       (should (= 0 (hash-table-count claude-manager-core--title-reads)))
       (should (= 0 claude-manager-remote-core-test--transcript-reads))
       (should (null (claude-manager-remote-core-test--tail-calls)))))))

(ert-deftest claude-manager-the-remote-buffer-name-with-a-title-leaves-out-the-user-and-the-port ()
  "T36: with user and port in the path the buffer is still *claude-manager:testhost:proj* TITLE."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test--put-title "✳ Fix parser")
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (s (claude-manager-remote-core-test-create-at
               (claude-manager-remote-core-test-tramp dir "bob" 2222))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test--wait-title s "Fix parser"))
      (should (equal "*claude-manager:testhost:proj* Fix parser"
                     (claude-manager-remote-core-test--buffer-name s))))))

(ert-deftest claude-manager-resuming-a-remote-session-names-the-buffer-after-its-stored-title ()
  "T37: after kill and resume, before any new title, the buffer carries the stored one."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test--put-title "✳ Fix parser")
    (let* ((claude-manager-core--watcher-poll 1)
           (claude-manager-core--watcher-grace 1)
           (s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test--wait-title s "Fix parser"))
      (let ((pgid (claude-manager-remote-core-test-pgid)))
        (claude-manager-kill id)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (claude-manager-remote-core-test--wait-group-gone pgid))
      ;; Removing the control files also removes the title the stub would print.
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-test-launched (claude-manager-resume id))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal "*claude-manager:testhost:proj* Fix parser"
                     (claude-manager-remote-core-test--buffer-name s))))))

;;; Background sessions on the host (resume-background-session S1, T42-T50)

(defconst claude-manager-remote-core-test--bg-question
  (concat "The conversation is still in the background (" claude-manager-test-bg-short-id ") on testhost. Stop it and resume it here? "))
(defconst claude-manager-remote-core-test--bg-refusal
  (concat "The conversation is still in the background on testhost: open it with \"claude attach " claude-manager-test-bg-short-id "\""))
(defconst claude-manager-remote-core-test--bg-failure
  (concat "Could not stop the background session " claude-manager-test-bg-short-id " on testhost"))

(defun claude-manager-remote-core-test--bg-seed (&optional fixture)
  "Seed a dead remote session of the background conversation; return its id.
FIXTURE (default background-pretty) is what the fake remote lists."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :claude-id claude-manager-test-bg-claude-id
           :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
    (when fixture (claude-manager-remote-test-agents-install fixture))
    id))

(defun claude-manager-remote-core-test--stop-calls ()
  (cl-remove-if-not (lambda (c) (equal (car c) "stop"))
                    (claude-manager-remote-test-agents-log)))

(defun claude-manager-remote-core-test--late-error (id &optional status)
  "Resume ID, which must end after the call returned with STATUS (default `error').
Pauses are answered by whatever stubs `y-or-n-p'.  Return the text of the error."
  (claude-manager-core-test-late-error (claude-manager-resume id) status))

(ert-deftest claude-manager-resume-asks-once-naming-the-host-when-the-conversation-runs-in-background ()
  "T42: one prompt with the short id and the host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil nil
        (claude-manager-remote-core-test--late-error id 'declined)
        (should (equal (list claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts))))))

(ert-deftest claude-manager-resume-declined-leaves-the-remote-background-session-and-the-session-untouched ()
  "T43: no: the refusal user-error naming the host; no launch, no stop; DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--bg-refusal
                       (claude-manager-remote-core-test--late-error id 'declined))))
      (claude-manager-test-settle 0.3)
      (should-not (claude-manager-remote-test-launch-calls))
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should (claude-manager-remote-test-agents-listed-p claude-manager-test-bg-short-id))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-accepted-stops-the-remote-background-session-before-launching ()
  "T44: yes: gone at launch, two calls without tty and one launch, --resume, IDLE."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (listed-at-start nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-agents-listed-p claude-manager-test-bg-short-id)
                          listed-at-start))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-remote-bg-probe)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil t
            (should (eq 'ok (car (claude-manager-core-test-await-answering
                                   (claude-manager-resume id))))))
        (advice-remove 'claude-manager-host-start 'cm-test-remote-bg-probe))
      (should (equal '(nil) listed-at-start))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-remote-core-test--stop-calls)))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
      (should (= 1 (length (claude-manager-remote-test-launch-calls))))
      (should (equal claude-manager-test-bg-claude-id
                     (cadr (member "--resume"
                                   (claude-manager-remote-core-test-stub-args)))))
      (should (claude-manager-remote-core-test-wait-label id "IDLE")))))

(ert-deftest claude-manager-resume-makes-no-extra-ssh-call-when-only-other-conversations-run-in-background ()
  "T46 (guard): no prompt; one call without tty (the preflight) and one launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "only-others")))
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
      (should (= 1 (length (claude-manager-remote-test-launch-calls))))
      (should-not (claude-manager-remote-core-test--stop-calls)))))

(ert-deftest claude-manager-resume-proceeds-as-before-when-the-host-cannot-list-background-sessions ()
  "T47 (guard): unsupported `agents' or unreadable JSON: no prompt, one preflight call."
  :tags '(:integration)
  (dolist (breakage (list (lambda () (claude-manager-remote-test-agents-flag
                                      "agents-unsupported"))
                          (lambda () (claude-manager-remote-test-agents-write
                                      "unreadable {not json"))))
    (claude-manager-remote-core-test-with
      (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
        (funcall breakage)
        (claude-manager-remote-core-test-ui nil t
          (let ((result (claude-manager-core-test-await-answering
                          (claude-manager-resume id))))
            (should (eq 'ok (nth 0 result)))
            (should (= 0 (nth 3 result))))
          (should-not claude-manager-remote-core-test--confirm-prompts))
        (should (claude-manager-remote-core-test-wait-ready))
        (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
        (should (= 1 (length (claude-manager-remote-test-launch-calls))))
        (should (claude-manager-remote-core-test-wait-label id "IDLE"))))))

(ert-deftest claude-manager-resume-handles-the-background-session-before-the-orphan ()
  "T48: both present, yes to both: two prompts (background first), both ended, launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-test-spawn-orphan
                  claude-manager-test-bg-claude-id)))
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 2 (nth 3 result))))
        (let ((prompts (reverse claude-manager-remote-core-test--confirm-prompts)))
          (should (= 2 (length prompts)))
          (should (equal claude-manager-remote-core-test--bg-question
                         (car prompts)))
          (should (string-match-p "still active" (cadr prompts)))))
      (should-not (claude-manager-remote-test-agents-listed-p claude-manager-test-bg-short-id))
      (should-not (claude-manager-remote-test-group-alive-p pgid))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1)))))))

(ert-deftest claude-manager-resume-gives-up-within-seventeen-seconds-when-the-remote-stop-hangs ()
  "T50 (real values, the one resume contract test): `claude stop' hangs on the host: the failure user-error in under 17 s, no launch."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-test-agents-flag "stop-hang")
      (let ((start (float-time)))
        ;; Real values: the hang is cut by the real timeouts, so real timers.
        (claude-manager-test-with-real-timers
          (claude-manager-remote-core-test-ui nil t
            (let* ((h (claude-manager-test-start (claude-manager-resume id)))
                   (result
                    (claude-manager-test-await-handle
                     h :real-cap 20
                     :on-step
                     (lambda (hh)
                       (when (eq 'confirm (claude-manager-operation-step id))
                         (claude-manager-core-test-command-on-row
                          id #'claude-manager-resume-session))))))
              (should (eq 'error (nth 0 result)))
              (should (equal claude-manager-remote-core-test--bg-failure
                             (nth 2 result))))))
        (should (< (- (float-time) start) 17.0)))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

;;; Option `claude-manager-resume-stop-running' on the host (5.1, T57-T66)

(defvar claude-manager-resume-stop-running)

(defconst claude-manager-remote-core-test--orphan-question
  "The conversation is still active on testhost. End it and resume it here? ")
(defconst claude-manager-remote-core-test--orphan-refusal
  "The conversation is still active on testhost")
(defconst claude-manager-remote-core-test--orphan-failure
  "Could not end the active conversation on testhost")

(defun claude-manager-remote-core-test--orphan-of-bg ()
  "Spawn a remote orphan of the background conversation; return its pgid."
  (claude-manager-remote-test-spawn-orphan claude-manager-test-bg-claude-id))

(ert-deftest claude-manager-resume-with-stop-running-t-stops-the-remote-background-session-without-asking ()
  "T57: option t: no prompt; stopped before launching; two calls without tty; IDLE."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (listed-at-start nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-agents-listed-p claude-manager-test-bg-short-id)
                          listed-at-start))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-remote-always-probe)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil nil
            (let ((result (claude-manager-core-test-await-answering
                            (claude-manager-resume id))))
              (should (eq 'ok (nth 0 result)))
              (should (= 0 (nth 3 result))))
            (should-not claude-manager-remote-core-test--confirm-prompts))
        (advice-remove 'claude-manager-host-start 'cm-test-remote-always-probe))
      (should (equal '(nil) listed-at-start))
      (should (equal (list (list "stop" claude-manager-test-bg-short-id))
                     (claude-manager-remote-core-test--stop-calls)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 2 (length (claude-manager-remote-test-preflight-calls))))
      (should (= 1 (length (claude-manager-remote-test-launch-calls))))
      (should (claude-manager-remote-core-test-wait-label id "IDLE")))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-a-remote-background-session-without-asking ()
  "T58: option nil: the refusal user-error, no prompt, no stop, no launch; DEAD."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'declined (nth 0 result)))
          (should (equal claude-manager-remote-core-test--bg-refusal (nth 2 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (claude-manager-test-settle 0.3)
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (= 1 (length (claude-manager-remote-test-preflight-calls))))
      (should (claude-manager-remote-test-agents-listed-p claude-manager-test-bg-short-id))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-background-session-does-not-stop ()
  "T59 (stop wait 1 s): option t, stop ignored: no prompt, the failure user-error in under 3 s, no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (claude-manager-core--stop-script-wait 1)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (start (float-time)))
      (claude-manager-remote-test-agents-flag "stop-ignored")
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'error (nth 0 result)))
          (should (equal claude-manager-remote-core-test--bg-failure (nth 2 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should (< (- (float-time) start) 3.0))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-an-unknown-stop-running-value-asks-about-a-remote-background-session ()
  "T60 (guard): `always' asks; no declines; nothing stops or launches."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running 'always)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty")))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--bg-refusal
                       (claude-manager-remote-core-test--late-error id 'declined)))
        (should (equal (list claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts)))
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should-not (claude-manager-remote-test-launch-calls)))))

(ert-deftest claude-manager-resume-with-stop-running-t-ends-the-remote-orphan-without-asking ()
  "T61: option t: no prompt; the orphan's group is gone at launch; one launch; IDLE."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-core-test--orphan-of-bg))
           (alive-at-launch nil)
           (probe (lambda (&rest _)
                    (push (claude-manager-remote-test-group-alive-p pgid)
                          alive-at-launch))))
      (advice-add 'claude-manager-host-start :before probe
                  '((name . cm-test-orphan-always-probe)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil nil
            (let ((result (claude-manager-core-test-await-answering
                            (claude-manager-resume id))))
              (should (eq 'ok (nth 0 result)))
              (should (= 0 (nth 3 result))))
            (should-not claude-manager-remote-core-test--confirm-prompts))
        (advice-remove 'claude-manager-host-start 'cm-test-orphan-always-probe))
      (should (equal '(nil) alive-at-launch))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1))))
      (should (claude-manager-remote-core-test-wait-label id "IDLE")))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-a-remote-orphan-without-asking ()
  "T62: option nil: the orphan refusal user-error, no prompt, group alive, no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'declined (nth 0 result)))
          (should (equal claude-manager-remote-core-test--orphan-refusal
                         (nth 2 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (claude-manager-test-settle 0.3)
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-orphan-ignores-term ()
  "T63 (end-orphan wait 1 s): option t, orphan ignores TERM: no prompt, the failure user-error in [0.8, 3) s."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (claude-manager-core--end-orphan-wait 1)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-test-spawn-orphan
                  claude-manager-test-bg-claude-id :ignore-term t))
           (start (float-time)))
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'error (nth 0 result)))
          (should (equal claude-manager-remote-core-test--orphan-failure
                         (nth 2 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (let ((elapsed (- (float-time) start)))
        (should (>= elapsed 0.8))
        (should (< elapsed 3.0)))
      (should-not (claude-manager-remote-test-launch-calls))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should (equal "DEAD" (claude-manager-remote-core-test-label id))))))

(ert-deftest claude-manager-resume-with-an-unknown-stop-running-value-asks-about-a-remote-orphan ()
  "T64 (guard): `always' asks; no declines; the group stays alive; no launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running 'always)
           (id (claude-manager-remote-core-test--bg-seed))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil nil
        (should (equal claude-manager-remote-core-test--orphan-refusal
                       (claude-manager-remote-core-test--late-error id 'declined)))
        (should (equal (list claude-manager-remote-core-test--orphan-question)
                       claude-manager-remote-core-test--confirm-prompts)))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls)))))

(ert-deftest claude-manager-resume-with-stop-running-t-handles-background-and-orphan-without-asking ()
  "T65: option t, both present: no prompt, both ended, one launch."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running t)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should-not (claude-manager-remote-test-agents-listed-p claude-manager-test-bg-short-id))
      (should-not (claude-manager-remote-test-group-alive-p pgid))
      (should (= 1 (length (claude-manager-remote-core-test-wait-launches 1)))))))

(ert-deftest claude-manager-resume-with-stop-running-nil-refuses-the-background-session-first-when-both-are-present ()
  "T66: option nil, both present: the background refusal; nothing stopped or launched."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((claude-manager-resume-stop-running nil)
           (id (claude-manager-remote-core-test--bg-seed "background-pretty"))
           (pgid (claude-manager-remote-core-test--orphan-of-bg)))
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'declined (nth 0 result)))
          (should (equal claude-manager-remote-core-test--bg-refusal (nth 2 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should-not (claude-manager-remote-core-test--stop-calls))
      (should (claude-manager-remote-test-group-alive-p pgid))
      (should-not (claude-manager-remote-test-launch-calls)))))

(defvar claude-manager-run-at-time-function)

(ert-deftest claude-manager-remote-core-environment-runs-on-fake-timers-and-the-fake-clock ()
  "T86: timers are fake, the clock is 1000.0, and a timer fires only when the clock moves."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (should-not (eq #'run-at-time claude-manager-run-at-time-function))
    (should (= 1000.0 (claude-manager-now)))
    (let ((fired 0))
      (claude-manager-run-at 10 (lambda () (cl-incf fired)))
      (claude-manager-test-settle 0.1)
      (should (= 0 fired))
      (claude-manager-test-advance-clock 10)
      (should (= 1 fired)))))

;;; Wheel scroll speed (session-scroll-speed T5)

(defvar claude-manager-scroll-speed)

(ert-deftest claude-manager-create-gives-the-remote-claude-the-scroll-speed-without-touching-its-configuration ()
  "T5: the remote claude gets the speed in --settings; no settings.json is written."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((claude-manager-scroll-speed 5))
      (claude-manager-remote-core-test-create "proj")
      (should (claude-manager-remote-core-test-wait-ready))
      (let* ((args (claude-manager-remote-core-test-stub-args))
             (parsed (json-parse-string (cadr (member "--settings" args))
                                        :object-type 'alist)))
        (should (equal "5" (alist-get 'CLAUDE_CODE_SCROLL_SPEED
                                      (alist-get 'env parsed))))
        (should (alist-get 'hooks parsed)))
      (should-not (file-exists-p
                   (claude-manager-remote-test-file ".claude/settings.json"))))))

;;; Following the continuation on the host (6.5, T690-T702)
;;
;; The session has stored the id of conversation A; B is the background one.

(defun claude-manager-remote-core-test--base ()
  (claude-manager-chain-test-base claude-manager-remote-test-home))

(defun claude-manager-remote-core-test--chain-seed ()
  "Seed a dead remote session of conversation A; return its id."
  (let ((id (claude-manager-uuid)))
    (claude-manager-remote-core-test-seed
     (list :id id :claude-id (claude-manager-chain-test-id "A")
           :dir (claude-manager-remote-core-test-dir "proj")
           :name "api" :tags '("t1" "t2")))
    id))

(defun claude-manager-remote-core-test--listed (&optional pid)
  "Have the fake remote list a background session of B, with PID or none."
  (claude-manager-remote-test-agents-write
   (claude-manager-test-agents-list
    (claude-manager-test-agents-entry
     "background" claude-manager-test-bg-short-id
     (claude-manager-chain-test-id "B") "working" pid))))

(defun claude-manager-remote-core-test--moved ()
  "A was continued in B, which has turns."
  (claude-manager-chain-test-walk (claude-manager-remote-core-test--base) "AB"))

(defun claude-manager-remote-core-test--moved-to-a-copy ()
  "A was continued in B, which has no turns."
  (let ((base (claude-manager-remote-core-test--base)))
    (claude-manager-chain-test-moved base "A" "B")
    (claude-manager-chain-test-copy base "B")))

(defun claude-manager-remote-core-test--resume (id)
  "Resume ID to its end; return (STATUS SESSION ERR PAUSES)."
  (claude-manager-core-test-await-answering (claude-manager-resume id)))

(defun claude-manager-remote-core-test--resumed ()
  "The conversation id the fake remote claude got with --resume."
  (should (claude-manager-remote-core-test-wait-ready))
  (cadr (member "--resume" (claude-manager-remote-core-test-stub-args))))

(defun claude-manager-remote-core-test--counts (calls launches)
  "Check the number of ssh CALLS without tty and of LAUNCHES."
  (claude-manager-remote-core-test-wait-launches launches 5)
  (should (= calls (length (claude-manager-remote-test-preflight-calls))))
  (should (= launches (length (claude-manager-remote-test-launch-calls)))))

(defun claude-manager-remote-core-test--stored-is (id letter)
  "Check that session ID has stored conversation LETTER, in memory and on disk."
  (claude-manager-test-run-timers)
  (let ((expected (claude-manager-chain-test-id letter)))
    (should (equal expected (claude-manager-session-claude-session-id
                             (claude-manager-session-get id))))
    (should (equal expected
                   (plist-get (claude-manager-core-test-saved-entry id)
                              :claude-session-id)))))

(defun claude-manager-remote-core-test--stopped ()
  (list (list "stop" claude-manager-test-bg-short-id)))

(ert-deftest claude-manager-remote-resume-asks-about-the-continuation-running-in-background ()
  "T690: the question has B's short id and the host."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'declined (nth 0 result))))
        (should (equal (list claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts))))))

(ert-deftest claude-manager-remote-resume-stops-the-continuation-and-resumes-it-from-then-on ()
  "T691: yes: two calls and one launch, B resumed, stored and reused."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-core-test-ui nil t
        (should (eq 'ok (car (claude-manager-remote-core-test--resume id)))))
      (should (equal (claude-manager-remote-core-test--stopped)
                     (claude-manager-remote-core-test--stop-calls)))
      (claude-manager-remote-core-test--counts 2 1)
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-remote-core-test--resumed)))
      (should (equal "api" (cadr (member "--name"
                                         (claude-manager-remote-core-test-stub-args)))))
      (should (equal '("t1" "t2") (claude-manager-session-tags
                                   (claude-manager-session-get id))))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (claude-manager-remote-core-test--stored-is id "B")
      (claude-manager-remote-core-test-finish-claude)
      (should (claude-manager-core-test-wait-state
               (claude-manager-session-get id) 'dead 10))
      (claude-manager-remote-core-test-reset-pipe)
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-remote-core-test--resumed))))))

(ert-deftest claude-manager-remote-resume-takes-a-finished-continuation-without-asking ()
  "T692: B has turns and is not listed: one call, one launch, B."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (claude-manager-remote-core-test--counts 1 1)
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-remote-core-test--resumed)))
      (claude-manager-remote-core-test--stored-is id "B"))))

(ert-deftest claude-manager-remote-resume-stops-a-copy-without-turns-and-resumes-the-previous-conversation ()
  "T693: B is bare and listed, yes: B stopped, A resumed."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved-to-a-copy)
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 1 (nth 3 result)))))
      (should (equal (claude-manager-remote-core-test--stopped)
                     (claude-manager-remote-core-test--stop-calls)))
      (should (equal (claude-manager-chain-test-id "A")
                     (claude-manager-remote-core-test--resumed)))
      (claude-manager-remote-core-test--stored-is id "A"))))

(ert-deftest claude-manager-remote-resume-takes-a-first-turn-written-while-the-question-was-open ()
  "T694: B gets its first turn before the answer: B resumed, still two calls."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved-to-a-copy)
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-core-test-ui
          nil (progn (claude-manager-chain-test-append
                      (claude-manager-remote-core-test--base) "B"
                      (claude-manager-chain-test-turn "B"))
                     t)
        (should (eq 'ok (car (claude-manager-remote-core-test--resume id)))))
      (claude-manager-remote-core-test--counts 2 1)
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-remote-core-test--resumed)))
      (claude-manager-remote-core-test--stored-is id "B"))))

(ert-deftest claude-manager-remote-resume-stays-on-a-conversation-the-user-went-on-with ()
  "T695 (guard): turns in A after `continued-in': A resumed, B left running."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved)
      (claude-manager-chain-test-append
       (claude-manager-remote-core-test--base) "A"
       (claude-manager-chain-test-turn "A"))
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (claude-manager-remote-core-test--counts 1 1)
      (should (equal (claude-manager-chain-test-id "A")
                     (claude-manager-remote-core-test--resumed)))
      (should (claude-manager-remote-test-agents-listed-p
               claude-manager-test-bg-short-id))
      (claude-manager-remote-core-test--stored-is id "A"))))

(ert-deftest claude-manager-remote-resume-declined-on-a-continuation-changes-nothing-and-asks-again ()
  "T696: no: refusal, no stop or launch, DEAD, A stored; asked again next time."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-core-test-ui nil nil
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'declined (nth 0 result)))
          (should (equal claude-manager-remote-core-test--bg-refusal
                         (nth 2 result))))
        (should-not (claude-manager-remote-core-test--stop-calls))
        (should-not (claude-manager-remote-test-launch-calls))
        (should (claude-manager-remote-test-agents-listed-p
                 claude-manager-test-bg-short-id))
        (should (equal "DEAD" (claude-manager-remote-core-test-label id)))
        (claude-manager-remote-core-test--stored-is id "A")
        (should (eq 'declined
                    (car (claude-manager-remote-core-test--resume id))))
        (should (equal (list claude-manager-remote-core-test--bg-question
                             claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts))))))

(ert-deftest claude-manager-remote-resume-fails-and-keeps-the-stored-id-when-the-continuation-does-not-stop ()
  "T697 (script wait 1 s): stop ignored: failure, no launch, A stored."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((claude-manager-core--stop-script-wait 1)
          (id (claude-manager-remote-core-test--chain-seed)))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test--listed)
      (claude-manager-remote-test-agents-flag "stop-ignored")
      (claude-manager-remote-core-test-ui nil t
        (should (equal claude-manager-remote-core-test--bg-failure
                       (claude-manager-remote-core-test--late-error id))))
      (should-not (claude-manager-remote-test-launch-calls))
      (claude-manager-remote-core-test--stored-is id "A"))))

(ert-deftest claude-manager-remote-resume-takes-the-stored-conversation-when-its-transcript-is-unreadable ()
  "T698 (guard): no transcript of A, or a directory: A, no error, one call."
  :tags '(:integration)
  (dolist (kind '(missing directory))
    (ert-info ((format "%s" kind))
      (claude-manager-remote-core-test-with
        (let ((id (claude-manager-remote-core-test--chain-seed)))
          (when (eq kind 'directory)
            (make-directory (claude-manager-chain-test-file
                             (claude-manager-remote-core-test--base) "A")
                            t))
          (claude-manager-remote-core-test-ui nil t
            (let ((result (claude-manager-remote-core-test--resume id)))
              (should (eq 'ok (nth 0 result)))
              (should (null (nth 2 result)))
              (should (= 0 (nth 3 result)))))
          (claude-manager-remote-core-test--counts 1 1)
          (should (equal (claude-manager-chain-test-id "A")
                         (claude-manager-remote-core-test--resumed)))
          (claude-manager-remote-core-test--stored-is id "A"))))))

(ert-deftest claude-manager-remote-resume-asks-a-single-question-about-a-forked-background-process ()
  "T699: the background session runs as `--session-id B': one question only."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed))
          (bg (claude-manager-remote-test-spawn
               "claude" "--session-id" (claude-manager-chain-test-id "B"))))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test--listed (car bg))
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 1 (nth 3 result))))
        (should (equal (list claude-manager-remote-core-test--bg-question)
                       claude-manager-remote-core-test--confirm-prompts)))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-remote-core-test--resumed))))))

(ert-deftest claude-manager-remote-resume-takes-the-preflight-target-when-the-stop-names-none ()
  "T700: the stop succeeds without a usable `target=': the preflight's B."
  :tags '(:integration)
  (dolist (script '("exit 0" "echo target=not-a-uuid\nexit 0"
                    "echo target=--all\nexit 0"))
    (ert-info (script)
      (claude-manager-remote-core-test-with
        (let ((id (claude-manager-remote-core-test--chain-seed))
              (replaced 0))
          (claude-manager-remote-core-test--moved)
          (claude-manager-remote-core-test--listed)
          (cl-letf (((symbol-function 'claude-manager-core--stop-background-script)
                     (lambda (&rest _) (cl-incf replaced) script)))
            (claude-manager-remote-core-test-ui nil t
              (should (eq 'ok (car (claude-manager-remote-core-test--resume id))))))
          (should (= 1 replaced))
          (should (equal (claude-manager-chain-test-id "B")
                         (claude-manager-remote-core-test--resumed)))
          (claude-manager-remote-core-test--stored-is id "B"))))))

(ert-deftest claude-manager-remote-resume-ends-a-live-process-of-a-finished-continuation ()
  "T701: B not in background, a live `--resume B': orphan question, ended, B."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-remote-core-test--chain-seed))
          (pgid (claude-manager-remote-test-spawn-orphan
                 (claude-manager-chain-test-id "B"))))
      (claude-manager-remote-core-test--moved)
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-remote-core-test--resume id)))
          (should (eq 'ok (nth 0 result)))
          (should (= 1 (nth 3 result))))
        (should (equal (list claude-manager-remote-core-test--orphan-question)
                       claude-manager-remote-core-test--confirm-prompts)))
      (should-not (claude-manager-remote-test-group-alive-p pgid))
      (should (equal (claude-manager-chain-test-id "B")
                     (claude-manager-remote-core-test--resumed))))))

(ert-deftest claude-manager-remote-resume-keeps-the-stored-id-when-launching-the-continuation-fails ()
  "T702: starting the terminal signals: error, A still stored."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-remote-core-test--chain-seed))
           (attempted nil)
           (refuse (lambda (_backend _id _dir args)
                     (push args attempted)
                     (error "The backend refused to start"))))
      (claude-manager-remote-core-test--moved)
      (advice-add 'claude-manager-host-start :before refuse
                  '((name . cm-test-remote-chain-refuse)))
      (unwind-protect
          (claude-manager-remote-core-test-ui nil t
            (should (eq 'error
                        (car (claude-manager-remote-core-test--resume id)))))
        (advice-remove 'claude-manager-host-start 'cm-test-remote-chain-refuse))
      (should (= 1 (length attempted)))
      (should (string-search (claude-manager-chain-test-id "B")
                             (car (last (car attempted)))))
      (claude-manager-remote-core-test--stored-is id "A"))))

;;; claude-manager-remote-core-test.el ends here
