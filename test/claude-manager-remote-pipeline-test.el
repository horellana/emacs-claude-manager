;;; claude-manager-remote-pipeline-test.el --- End-to-end tests of remote sessions  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; End-to-end cases (T99-T108 of private-event-channel and the older T91,
;; T103, T115-T118).  An end-to-end case drives the real
;; eat backend -> test/bin/ssh-stub -> a fake remote shell ->
;; test/bin/claude-pipeline-stub -> the real bin/claude-manager-hook ->
;; `nc -U' through the -R socket (a symlink to the private event channel of
;; this test's Emacs) -> the panel, as claude-manager-pipeline-test.el does for
;; local sessions.  No real `claude', no real ssh, no server.el and no network
;; are involved.
;;
;; The helpers (environment, stub control, panel and stub log readers) are in
;; claude-manager-remote-core-test-helper.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'server)
(require 'json)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-channel-test-helper)
(require 'claude-manager-channel nil t)
(require 'claude-manager-host)
(require 'claude-manager-host-eat nil t)
(require 'claude-manager-remote nil t)
(require 'claude-manager-commands nil t)

;;; Helpers

;; Timing knobs of the watcher in the remote script (see core.el).
(defvar claude-manager-core--watcher-poll)
(defvar claude-manager-core--watcher-grace)

(defmacro claude-manager-remote-pipeline-test-with-short-watcher (&rest body)
  "Run BODY with a watcher that polls and waits 1 s before KILL.
The remote script is generated at create time, so BODY must contain the creates."
  (declare (indent 0))
  `(let ((claude-manager-core--watcher-poll 1)
         (claude-manager-core--watcher-grace 1))
     ,@body))

(defconst claude-manager-remote-pipeline-test--watcher-bound 4
  "Seconds in which a watcher with poll 1 and grace 1 must have ended a group.")

(defun claude-manager-remote-pipeline-test--step (n &optional sid)
  "Release step N of the fake claude and wait for its hook command to return."
  (claude-manager-remote-core-test-touch (format "go-%d" n) sid)
  (should (claude-manager-remote-core-test-wait-ctl (format "done-%d" n) sid)))

(defun claude-manager-remote-pipeline-test--buffer-contains-p (needle)
  "Non-nil if a live buffer holds NEEDLE."
  (cl-some (lambda (b)
             ;; The sources of the tests, if visited, hold the test password.
             (unless (buffer-file-name b)
              (with-current-buffer b
               (save-restriction
                 (widen)
                 (save-excursion
                   (goto-char (point-min))
                   (search-forward needle nil t))))))
           (buffer-list)))

(defun claude-manager-remote-pipeline-test--files-under (dir)
  "Regular files below DIR that are not links (sockets and the like are skipped)."
  (cl-remove-if (lambda (f) (or (file-symlink-p f) (not (file-regular-p f))))
                (directory-files-recursively dir "" nil)))

(defun claude-manager-remote-pipeline-test--tree (home)
  "Every path below HOME (directories and links included), relative to it."
  (sort (mapcar (lambda (f) (file-relative-name f home))
                (directory-files-recursively home "" t))
        #'string<))

(defun claude-manager-remote-pipeline-test--file-text (file)
  (claude-manager-remote-test--read-file file))

;;; The keychain password typed at launch (type-keychain-password)

(defconst claude-manager-remote-pipeline-test--tty-match
  "\\`unlock conn=[^ ]+ tty echo=off typeahead-bytes=0 match unlocked=1\\'"
  "The log line of one answered prompt: echo off and nothing typed before it.")

(defun claude-manager-remote-pipeline-test--tty-lines ()
  "Lines of the keychain log about an unlock on the terminal."
  (cl-remove-if-not (lambda (l) (string-match-p " tty" l))
                    (claude-manager-remote-core-test-keychain-log)))

(defun claude-manager-remote-pipeline-test--should-one-answered-prompt ()
  (let ((lines (claude-manager-remote-pipeline-test--tty-lines)))
    (should (= 1 (length lines)))
    (should (string-match-p claude-manager-remote-pipeline-test--tty-match
                            (car lines)))))

(defun claude-manager-remote-pipeline-test--wait-gated ()
  "Wait until the fake `security' of the launch holds its prompt at the gate."
  (should (claude-manager-test-wait-until
           (lambda () (file-exists-p (claude-manager-remote-test-file
                                      ".stub-keychain/waiting")))
           10)))

(defun claude-manager-remote-pipeline-test--open-gate ()
  (write-region "" nil (claude-manager-remote-test-file "gate") nil 'silent))

(defun claude-manager-remote-pipeline-test--process (session)
  "The terminal process of SESSION."
  (get-buffer-process
   (claude-manager-host-buffer (claude-manager-session-handle session))))

(defun claude-manager-remote-pipeline-test--shows-p (session text)
  "Non-nil if the terminal of SESSION shows TEXT."
  (let ((buf (claude-manager-host-buffer
              (claude-manager-session-handle session))))
    (and buf
         (with-current-buffer buf
           (save-excursion (goto-char (point-min))
                           (search-forward text nil t))))))

(defun claude-manager-remote-pipeline-test--wait-shows (session text)
  (should (claude-manager-test-wait-until
           (lambda ()
             (claude-manager-remote-pipeline-test--shows-p session text))
           10)))

(defun claude-manager-remote-pipeline-test--should-authenticated ()
  "Wait for the fake claude and check that it started logged in."
  (should (claude-manager-remote-core-test-wait-ready))
  (should (equal "ok" (claude-manager-remote-core-test-ctl-read "auth"))))

(defmacro claude-manager-remote-pipeline-test-with-password (extra-env &rest body)
  "Run BODY on a locked Mac with EXTRA-ENV, answering the password question."
  (declare (indent 1))
  `(claude-manager-remote-core-test-with-locked-keychain ,extra-env
     (claude-manager-remote-core-test-ui
         claude-manager-remote-core-test--password nil
       (claude-manager-remote-core-test-boot)
       ,@body)))

(ert-deftest claude-manager-a-locked-keychain-gets-the-password-typed-at-its-prompt-and-claude-starts-authenticated ()
  "One prompt on the terminal of the launch, answered with echo off and nothing typed before; no password request in any ssh argv."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password nil
    (claude-manager-remote-core-test-create "proj")
    (claude-manager-remote-pipeline-test--should-authenticated)
    (claude-manager-remote-pipeline-test--should-one-answered-prompt)
    (claude-manager-remote-core-test-wait-launches 1)
    (dolist (call (claude-manager-remote-test-calls))
      (dolist (arg (plist-get call :argv))
        (should-not (string-match-p "\"op\\\\?\":\\\\?\"password" arg))
        (should-not (string-match-p "nonce" arg))
        (should-not (string-search claude-manager-remote-core-test--password
                                   arg))))))

(ert-deftest claude-manager-the-keychain-password-is-not-typed-before-the-host-asks-for-it ()
  "While the prompt is held back nothing is typed, whatever time passes short of the limit; then it launches."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_SECURITY_GATE=gate")
    (claude-manager-remote-core-test-create "proj")
    (claude-manager-remote-pipeline-test--wait-gated)
    (claude-manager-test-advance-clock 5)
    (claude-manager-test-settle 1)
    (should-not (claude-manager-remote-pipeline-test--tty-lines))
    (should-not (claude-manager-remote-core-test-ctl-read "auth"))
    (claude-manager-remote-pipeline-test--open-gate)
    (claude-manager-remote-pipeline-test--should-authenticated)
    (claude-manager-remote-pipeline-test--should-one-answered-prompt)))

(ert-deftest claude-manager-the-keychain-password-appears-in-no-argv-buffer-message-or-file ()
  "After a launch with a typed password it is in no ssh argv, terminal buffer, message or file."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (claude-manager-core-test-capturing-messages messages
        (claude-manager-remote-core-test-boot)
        (claude-manager-remote-core-test-create "proj")
        (claude-manager-remote-pipeline-test--should-authenticated)
        (claude-manager-test-settle 0.5)
        ;; The test is not vacuous: the password was asked and typed on the terminal.
        (should (= 1 (length claude-manager-remote-core-test--password-prompts)))
        (claude-manager-remote-pipeline-test--should-one-answered-prompt)
        (let* ((pw claude-manager-remote-core-test--password)
               (needles (list pw (json-encode-string pw)
                              (substring (json-encode-string pw) 1 -1))))
          (dolist (needle needles)
            (dolist (call (claude-manager-remote-test-calls))
              (dolist (arg (plist-get call :argv))
                (should-not (string-match-p (regexp-quote needle) arg))))
            (should-not (claude-manager-remote-pipeline-test--buffer-contains-p needle))
            (dolist (m messages)
              (should-not (string-match-p (regexp-quote needle) m)))
            (dolist (root (list claude-manager-test-root
                                claude-manager-remote-test-home))
              (dolist (f (claude-manager-remote-pipeline-test--files-under root))
                (should-not
                 (string-match-p
                  (regexp-quote needle)
                  (or (claude-manager-remote-pipeline-test--file-text f) "")))))))))))

(ert-deftest claude-manager-a-prompt-shown-again-by-claude-gets-nothing-typed ()
  "The fake claude prints the text of the prompt; with echo on again, a typed password would show."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password nil
    (let ((say (claude-manager-remote-core-test--ctl "say")))
      (make-directory (file-name-directory say) t)
      (write-region "password to unlock imitation: " nil say nil 'silent))
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (claude-manager-remote-pipeline-test--should-authenticated)
      (claude-manager-remote-pipeline-test--should-one-answered-prompt)
      (claude-manager-remote-pipeline-test--wait-shows s "unlock imitation:")
      (claude-manager-test-settle 1)
      (should-not (claude-manager-remote-pipeline-test--buffer-contains-p
                   claude-manager-remote-core-test--password))
      ;; Control: what is typed now is echoed.
      (process-send-string (claude-manager-remote-pipeline-test--process s)
                           "cm-marker\r")
      (claude-manager-remote-pipeline-test--wait-shows s "cm-marker")
      (claude-manager-test-settle 0.3)
      (should-not (claude-manager-remote-pipeline-test--buffer-contains-p
                   claude-manager-remote-core-test--password)))))

(ert-deftest claude-manager-a-prompt-that-comes-too-late-gets-nothing-and-the-user-can-type-the-password ()
  "Past 30 s the prompt stays unanswered with the session alive; typed by hand, the password starts claude."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_SECURITY_GATE=gate")
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (claude-manager-remote-pipeline-test--wait-gated)
      (claude-manager-test-advance-clock 31)
      (claude-manager-remote-pipeline-test--open-gate)
      (claude-manager-remote-pipeline-test--wait-shows
       s "password to unlock default:")
      (claude-manager-test-settle 1)
      (should-not (claude-manager-remote-pipeline-test--tty-lines))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should-not (claude-manager-remote-core-test-ctl-read "auth"))
      (process-send-string
       (claude-manager-remote-pipeline-test--process s)
       (concat claude-manager-remote-core-test--password "\r"))
      (claude-manager-remote-pipeline-test--should-authenticated)
      (claude-manager-remote-pipeline-test--should-one-answered-prompt))))

(ert-deftest claude-manager-a-password-typed-by-hand-within-the-time-leaves-nothing-to-type-later ()
  "An unrecognised prompt answered by the user before 30 s: the usual prompt text printed by claude gets nothing."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_SECURITY_PROMPT=Enter the keychain password: ")
    (let ((say (claude-manager-remote-core-test--ctl "say")))
      (make-directory (file-name-directory say) t)
      (write-region "password to unlock default: " nil say nil 'silent))
    (let ((s (claude-manager-remote-core-test-create "proj")))
      (claude-manager-remote-pipeline-test--wait-shows
       s "Enter the keychain password:")
      (should-not (claude-manager-remote-pipeline-test--tty-lines))
      ;; Typed in the terminal, as the user does.
      (save-window-excursion
        (switch-to-buffer (claude-manager-host-buffer
                           (claude-manager-session-handle s)))
        (execute-kbd-macro
         (concat claude-manager-remote-core-test--password "\r")))
      (claude-manager-remote-pipeline-test--should-authenticated)
      (claude-manager-remote-pipeline-test--should-one-answered-prompt)
      (claude-manager-remote-pipeline-test--wait-shows
       s "password to unlock default:")
      (claude-manager-test-settle 1)
      ;; Only whether it shows: a failure report with the password in it would
      ;; reach *Messages*, which later tests search.
      (let ((shown (and (claude-manager-remote-pipeline-test--buffer-contains-p
                         claude-manager-remote-core-test--password)
                        t)))
        (should-not shown))
      ;; Control: what is typed now is echoed.
      (process-send-string (claude-manager-remote-pipeline-test--process s)
                           "cm-marker\r")
      (claude-manager-remote-pipeline-test--wait-shows s "cm-marker")
      (claude-manager-test-settle 0.3)
      (let ((shown (and (claude-manager-remote-pipeline-test--buffer-contains-p
                         claude-manager-remote-core-test--password)
                        t)))
        (should-not shown)))))

(ert-deftest claude-manager-text-like-the-prompt-followed-by-more-output-is-not-answered ()
  "A login banner that names a password is left alone; the real prompt after it is answered."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_MOTD=password to unlock your Mac: call IT")
    (claude-manager-remote-core-test-create "proj")
    (claude-manager-remote-pipeline-test--should-authenticated)
    (claude-manager-remote-pipeline-test--should-one-answered-prompt)))

(ert-deftest claude-manager-a-resume-on-a-locked-keychain-gets-the-password-typed-at-its-prompt ()
  "The second caller of the launch: the resume is unlocked and authenticated the same way."
  :tags '(:integration)
  (claude-manager-remote-core-test-with-locked-keychain nil
    (claude-manager-remote-core-test-ui claude-manager-remote-core-test--password nil
      (let ((id (claude-manager-uuid)))
        (claude-manager-remote-core-test-seed
         (list :id id :dir (claude-manager-remote-core-test-dir "proj")))
        (should (eq 'ok (car (claude-manager-core-test-await-answering
                               (claude-manager-resume id)))))
        (claude-manager-remote-pipeline-test--should-authenticated)
        (claude-manager-remote-pipeline-test--should-one-answered-prompt)))))

(ert-deftest claude-manager-a-resume-in-a-reused-buffer-types-the-keychain-password-once ()
  "reuse T33: nothing of the first run answers or repeats in the second, in the same buffer."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password nil
    (let* ((claude-manager-idle-output-interval nil)
           (s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (buffer (claude-manager-core-test-buffer s))
           answered)
      (claude-manager-remote-pipeline-test--should-authenticated)
      (claude-manager-remote-core-test-finish-claude)
      (should (claude-manager-core-test-wait-state s 'dead 10))
      (setq answered (length (claude-manager-remote-pipeline-test--tty-lines)))
      (should (= 1 answered))
      ;; Locked again.
      (dolist (marker (directory-files
                       (claude-manager-remote-test-file ".stub-keychain")
                       t "\\`unlocked-"))
        (delete-file marker))
      (claude-manager-remote-core-test-reset-pipe)
      (should (eq 'ok (car (claude-manager-core-test-await-answering
                             (claude-manager-resume id)))))
      (claude-manager-remote-pipeline-test--should-authenticated)
      (claude-manager-test-settle 0.5)
      (let ((lines (claude-manager-remote-pipeline-test--tty-lines)))
        (should (= (1+ answered) (length lines)))
        (should (string-match-p claude-manager-remote-pipeline-test--tty-match
                                (car (last lines)))))
      (should (eq buffer (claude-manager-core-test-buffer s)))
      ;; Only whether it shows: a failure report must not carry the password.
      (should-not (and (string-search claude-manager-remote-core-test--password
                                      (claude-manager-core-test-text buffer))
                       t)))))

;; A backend of the user's own: the required operations, on top of the eat one,
;; and no `claude-manager-host-answer-prompt'.

(cl-defstruct (claude-manager-remote-pipeline-test-plain
               (:constructor claude-manager-remote-pipeline-test-plain-create))
  program label)

(cl-defstruct (claude-manager-remote-pipeline-test-plain-handle
               (:constructor claude-manager-remote-pipeline-test-plain-wrap))
  inner)

(cl-defmethod claude-manager-host-start
  ((b claude-manager-remote-pipeline-test-plain) id dir args)
  (claude-manager-remote-pipeline-test-plain-wrap
   :inner (claude-manager-host-start
           (claude-manager-host-eat-create
            :program (claude-manager-remote-pipeline-test-plain-program b)
            :label (claude-manager-remote-pipeline-test-plain-label b))
           id dir args)))

(cl-defmethod claude-manager-host-buffer
  ((h claude-manager-remote-pipeline-test-plain-handle))
  (claude-manager-host-buffer
   (claude-manager-remote-pipeline-test-plain-handle-inner h)))

(cl-defmethod claude-manager-host-live-p
  ((h claude-manager-remote-pipeline-test-plain-handle))
  (claude-manager-host-live-p
   (claude-manager-remote-pipeline-test-plain-handle-inner h)))

(cl-defmethod claude-manager-host-kill
  ((h claude-manager-remote-pipeline-test-plain-handle))
  (claude-manager-host-kill
   (claude-manager-remote-pipeline-test-plain-handle-inner h)))

(cl-defmethod claude-manager-host-exit-status
  ((h claude-manager-remote-pipeline-test-plain-handle))
  (claude-manager-host-exit-status
   (claude-manager-remote-pipeline-test-plain-handle-inner h)))

(cl-defmethod claude-manager-host-on-exit
  ((h claude-manager-remote-pipeline-test-plain-handle) fn)
  (claude-manager-host-on-exit
   (claude-manager-remote-pipeline-test-plain-handle-inner h)
   (lambda (_) (funcall fn h))))

(cl-defmethod claude-manager-host-on-title
  ((h claude-manager-remote-pipeline-test-plain-handle) fn)
  (claude-manager-host-on-title
   (claude-manager-remote-pipeline-test-plain-handle-inner h) fn))

(defvar claude-manager-default-backend-function)

(ert-deftest claude-manager-a-backend-without-answer-prompt-leaves-the-prompt-for-the-user ()
  "The launch ends well, nothing is typed, and the password typed by hand starts claude."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password nil
    (let* ((claude-manager-default-backend-function
            #'claude-manager-remote-pipeline-test-plain-create)
           (s (claude-manager-remote-core-test-create "proj")))
      (should (claude-manager-remote-pipeline-test-plain-handle-p
               (claude-manager-session-handle s)))
      (claude-manager-remote-pipeline-test--wait-shows
       s "password to unlock default:")
      (claude-manager-test-settle 1)
      (should-not (claude-manager-remote-pipeline-test--tty-lines))
      (should-not (claude-manager-remote-core-test-ctl-read "auth"))
      (process-send-string
       (claude-manager-remote-pipeline-test--process s)
       (concat claude-manager-remote-core-test--password "\r"))
      (claude-manager-remote-pipeline-test--should-authenticated)
      (claude-manager-remote-pipeline-test--should-one-answered-prompt))))

(ert-deftest claude-manager-a-password-request-on-the-channel-during-a-launch-gets-no-answer ()
  "While the launch waits for the prompt, the forwarded socket gives nothing to a request; the launch then ends well."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_SECURITY_GATE=gate")
    (claude-manager-remote-core-test-create "proj")
    (claude-manager-remote-pipeline-test--wait-gated)
    (let ((forwarded (claude-manager-remote-core-test--socket-of
                      (car (claude-manager-remote-core-test-wait-launches 1)))))
      (should (equal (claude-manager-channel-socket) (file-symlink-p forwarded)))
      ;; The nonce a launch could be guessed from: that of the socket name.
      (should (string-match "-\\([0-9a-f]\\{8\\}\\)\\.sock\\'" forwarded))
      (let ((reply (claude-manager-channel-test-request
                    forwarded
                    (format "{\"v\":1,\"op\":\"password\",\"nonce\":\"%s\"}\n"
                            (match-string 1 forwarded)))))
        (should (equal '(t . "") reply))))
    (claude-manager-remote-pipeline-test--open-gate)
    (claude-manager-remote-pipeline-test--should-authenticated)
    (claude-manager-remote-pipeline-test--should-one-answered-prompt)))

(defun claude-manager-remote-pipeline-test--should-end-locked (session)
  "Wait until SESSION ended because its keychain could not be unlocked."
  (let ((id (claude-manager-session-id session))
        (seen nil))
    (should (claude-manager-test-wait-until
             (lambda ()
               (when (claude-manager-remote-pipeline-test--buffer-contains-p
                      "claude-manager: keychain-unlock-failed")
                 (setq seen t))
               (and seen (eq 'dead (claude-manager-session-state session))))
             15))
    (should (eql 3 (claude-manager-host-exit-status
                    (claude-manager-session-handle session))))
    (should (equal "DEAD" (claude-manager-remote-core-test-label id)))
    (should-not (claude-manager-session-lost-connection session))
    (should-not (password-in-cache-p
                 claude-manager-remote-core-test--password-key))
    ;; claude itself never ran.
    (should-not (claude-manager-remote-core-test-ctl-read "auth"))
    ;; It was asked on the terminal.
    (should (= 1 (length (claude-manager-remote-pipeline-test--tty-lines))))))

;;; T91 the keychain locks again between the verification and the launch

(ert-deftest claude-manager-a-keychain-that-relocks-before-the-launch-ends-the-session-and-forgets-the-password ()
  "The password typed at the launch is refused (exit 51): message in the buffer, exit 3, DEAD without mark, password forgotten."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_KEYCHAIN_RELOCK=1")
    (claude-manager-remote-pipeline-test--should-end-locked
     (claude-manager-remote-core-test-create "proj"))
    (should (string-match-p " unlocked=0\\'"
                            (car (claude-manager-remote-pipeline-test--tty-lines))))))

(ert-deftest claude-manager-a-failing-unlock-command-ends-the-launch-even-if-claude-looks-logged-in ()
  "`security' exits 1 although the keychain ends unlocked: claude does not start."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_SECURITY_EXIT=1")
    (claude-manager-remote-pipeline-test--should-end-locked
     (claude-manager-remote-core-test-create "proj"))))

(ert-deftest claude-manager-an-unlock-that-leaves-claude-logged-out-ends-the-launch ()
  "`security' exits 0 but `claude auth status' says logged out: claude does not start."
  :tags '(:integration)
  (claude-manager-remote-pipeline-test-with-password
      '("SSH_STUB_KEYCHAIN_RELOCK=1" "SSH_STUB_SECURITY_EXIT=0")
    (claude-manager-remote-pipeline-test--should-end-locked
     (claude-manager-remote-core-test-create "proj"))))

;;; T103 leftovers of a previous run

(ert-deftest claude-manager-resume-launches-and-gets-events-despite-a-stale-socket-in-the-remote-cache ()
  "T101: a leftover ID-OLD.sock in the remote cache does not stop the resume; events reach the panel."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj"))
           (cache (claude-manager-remote-test-file ".cache/claude-manager"))
           (stale (expand-file-name (concat id "-deadbeef.sock") cache)))
      (make-directory cache t)
      (set-file-modes cache #o700)
      (make-symbolic-link "/nonexistent/old-server" stale)
      (claude-manager-remote-core-test-seed (list :id id :dir dir))
      (claude-manager-test-launched (claude-manager-resume id))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (claude-manager-remote-core-test-wait-label id "IDLE"))
      (should-not (file-symlink-p stale))
      (claude-manager-remote-pipeline-test--step 1)
      (should (claude-manager-remote-core-test-wait-label id "WORKING" 2.0)))))

;;; T112 the whole pipeline

(ert-deftest claude-manager-remote-pipeline-follows-hook-events-from-a-claude-in-a-hard-directory ()
  "T99: in a directory with a space, quote and $ inside a repo: IDLE, WORKING, PERMISSION, WORKING, DONE, each within 1 s; no emacs on the remote and no Emacs server here."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    ;; The remote PATH has no Emacs at all.
    (dolist (dir (split-string (getenv "SSH_STUB_PATH") ":" t))
      (should-not (file-exists-p (expand-file-name "emacsclient" dir)))
      (should-not (file-exists-p (expand-file-name "emacs" dir))))
    (let* ((server-process nil)
           (root (claude-manager-remote-test-make-repo "pro yecto's $x" '("lisp")))
           (dir (expand-file-name "lisp" root))
           (local (claude-manager-core-test-create "local"))
           (s (claude-manager-remote-core-test-create-at
               (claude-manager-remote-core-test-tramp dir)))
           (id (claude-manager-session-id s)))
      (should (equal '("pro yecto's $x" "lisp") (claude-manager-session-tags s)))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal (file-truename dir)
                     (claude-manager-remote-core-test-ctl-read "cwd")))
      (claude-manager-core-test-flush)
      (should (equal "IDLE" (nth 0 (claude-manager-core-test-row id))))
      (should (equal "IDLE"
                     (nth 0 (claude-manager-core-test-row
                             (claude-manager-session-id local)))))
      (cl-loop
       for (step state label) in '((1 working "WORKING")
                                   (2 needs-permission "PERMISSION")
                                   (3 working "WORKING")
                                   (4 done "DONE"))
       do
       (when (= step 4)
         ;; The Stop must not find the terminal in the selected window.
         (set-window-buffer (selected-window) (get-buffer-create "*cm-other*")))
       (claude-manager-remote-pipeline-test--step step)
       (let ((returned (float-time)))
         (should (claude-manager-test-wait-until
                  (lambda ()
                    (claude-manager-core-test-flush 1)
                    (and (eq state (claude-manager-session-state s))
                         (equal label (nth 0 (claude-manager-core-test-row id)))))
                  1.0))
         (should (< (- (float-time) returned) 1.1)))
       (when (= step 2)
         (let ((ids (mapcar #'car (claude-manager-core-test-rows))))
           (should (< (cl-position id ids :test #'equal)
                      (cl-position (claude-manager-session-id local) ids
                                   :test #'equal))))))
      (should-not (and (processp server-process) (process-live-p server-process)))
      (claude-manager-remote-core-test-touch "exit")
      (should (claude-manager-core-test-wait-state s 'dead 10)))))

;;; T107 the generated command delivers through nc -U

(ert-deftest claude-manager-the-generated-remote-hook-command-delivers-by-nc-to-the-channel ()
  "T107: the hook command of the remote settings, run with sh -c and a Stop fixture on stdin, reaches the channel."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (settings (claude-manager-remote--settings
                      id (claude-manager-channel-socket)
                      (list :jq (executable-find "jq")
                            :timeout (executable-find "timeout")
                            :nc (executable-find "nc"))))
           (obj (json-parse-string settings :object-type 'alist))
           (stop (aref (alist-get 'Stop (alist-get 'hooks obj)) 0))
           (cmd (alist-get 'command (aref (alist-get 'hooks stop) 0)))
           (in (make-temp-file (expand-file-name "in-" claude-manager-test-root))))
      (with-temp-file in
        (insert (claude-manager-test-fixture "stop" id)))
      (should (eq 'idle (claude-manager-session-state s)))
      (should (= 0 (call-process "sh" in nil nil "-c" cmd)))
      (should (claude-manager-core-test-wait-state s 'done 5))
      (claude-manager-remote-core-test--quiesce))))

;;; T106 hostile input through the forwarded socket

(defvar claude-manager-remote-pipeline-test--pwned)

(ert-deftest claude-manager-lisp-or-server-el-protocol-sent-through-the-forwarded-socket-has-no-effect ()
  "T106: a process of the host writing Lisp or server.el requests to the forwarded socket changes nothing; the channel still serves valid events."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (call (car (claude-manager-remote-core-test-wait-launches 1)))
           (forwarded (claude-manager-remote-core-test--socket-of call))
           (killed nil))
      (should (claude-manager-remote-core-test-wait-ready))
      ;; Guard: nothing hostile is sent unless the forwarded socket is
      ;; this Emacs's own private channel (never some other server).
      (should (stringp (claude-manager-channel-socket)))
      (should (equal (claude-manager-channel-socket) (file-symlink-p forwarded)))
      (makunbound 'claude-manager-remote-pipeline-test--pwned)
      (cl-letf (((symbol-function 'kill-emacs)
                 (lambda (&rest _) (setq killed t))))
        (dolist (line '("(setq claude-manager-remote-pipeline-test--pwned t)\n"
                        "-eval (setq claude-manager-remote-pipeline-test--pwned t) \n"
                        "-nowait -eval (kill-emacs) \n"
                        "(kill-emacs)\n"))
          (ert-info (line)
            (let ((reply (claude-manager-channel-test-request forwarded line)))
              (should (car reply))
              (should (equal "" (cdr reply)))))))
      (claude-manager-core-test-flush)
      (should-not killed)
      (should-not (boundp 'claude-manager-remote-pipeline-test--pwned))
      (should (eq 'idle (claude-manager-session-state s)))
      ;; The channel is still alive and applies a valid event from the host.
      (let ((reply (claude-manager-channel-test-request
                    forwarded
                    (claude-manager-test-event-line
                     id `((hook_event_name . "UserPromptSubmit")
                          (session_id . ,id))))))
        (should (car reply)))
      (should (claude-manager-core-test-wait-state s 'working 5)))))

;;; T114 two sessions, one host and directory

(ert-deftest claude-manager-two-remote-sessions-in-one-directory-each-follow-only-their-own-events ()
  "T100: same host and directory, different sockets; each event changes only its own row."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (write-region "" nil (claude-manager-remote-test-file "pipe-per-session")
                  nil 'silent)
    (let* ((dir (claude-manager-remote-core-test-dir "proj"))
           (path (claude-manager-remote-core-test-tramp dir))
           (a (claude-manager-test-launched (claude-manager-create path)))
           (b (claude-manager-test-launched (claude-manager-create path)))
           (ia (claude-manager-session-id a))
           (ib (claude-manager-session-id b)))
      (should (claude-manager-remote-core-test-wait-ready ia))
      (should (claude-manager-remote-core-test-wait-ready ib))
      (let ((launches (claude-manager-remote-core-test-wait-launches 2)))
        (should-not (equal (claude-manager-remote-core-test--socket-of (nth 0 launches))
                           (claude-manager-remote-core-test--socket-of (nth 1 launches))))
        ;; Both forward to the one private channel of this Emacs.
        (dolist (launch launches)
          (should (equal (claude-manager-channel-socket)
                         (cadr (split-string
                                (cadr (member "-R" (plist-get launch :argv)))
                                ":"))))))
      (cl-flet ((labels-are (la lb)
                  (claude-manager-test-settle 0.3)
                  (claude-manager-core-test-flush)
                  (and (equal la (nth 0 (claude-manager-core-test-row ia)))
                       (equal lb (nth 0 (claude-manager-core-test-row ib))))))
        (should (labels-are "IDLE" "IDLE"))
        (claude-manager-remote-pipeline-test--step 1 ia)
        (should (claude-manager-remote-core-test-wait-label ia "WORKING" 2))
        (should (labels-are "WORKING" "IDLE"))
        (claude-manager-remote-pipeline-test--step 1 ib)
        (claude-manager-remote-pipeline-test--step 2 ib)
        (should (claude-manager-remote-core-test-wait-label ib "PERMISSION" 2))
        (should (labels-are "WORKING" "PERMISSION"))
        (claude-manager-remote-pipeline-test--step 2 ia)
        (should (claude-manager-remote-core-test-wait-label ia "PERMISSION" 2))
        (should (labels-are "PERMISSION" "PERMISSION"))
        (claude-manager-remote-pipeline-test--step 3 ib)
        (should (claude-manager-remote-core-test-wait-label ib "WORKING" 2))
        (should (labels-are "PERMISSION" "WORKING"))))))

;;; T115 nothing installed or changed on the remote

(ert-deftest claude-manager-a-full-remote-cycle-leaves-the-remote-config-and-files-alone ()
  "T115: create, events, kill, resume, forget: the remote settings are byte-identical and only the socket directory and test control files appear."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((home claude-manager-remote-test-home)
           (settings (claude-manager-remote-test-file ".claude/settings.json"))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (make-directory (file-name-directory settings) t)
      (with-temp-file settings (insert "{\"theme\":\"dark\",\"hooks\":{}}\n"))
      (let* ((before (claude-manager-remote-pipeline-test--tree home))
             (hash (secure-hash
                    'sha256
                    (claude-manager-remote-pipeline-test--file-text settings)))
             (s (claude-manager-test-launched
                 (claude-manager-create
                  (claude-manager-remote-core-test-tramp dir))))
             (id (claude-manager-session-id s))
             (script (with-temp-buffer
                       (insert-file-contents claude-manager-hooks-script)
                       (car (sort (split-string (buffer-string) "\n" t)
                                  (lambda (x y) (> (length x) (length y))))))))
        (should (claude-manager-remote-core-test-wait-ready))
        (claude-manager-remote-core-test-finish-claude)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (claude-manager-remote-core-test-reset-pipe)
        (claude-manager-test-launched (claude-manager-resume id))
        (should (claude-manager-remote-core-test-wait-ready))
        (claude-manager-remote-pipeline-test--step 1)
        (claude-manager-kill id)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (claude-manager-forget id)
        (claude-manager-core-test-flush)
        (claude-manager-test-settle 0.5)
        (should (equal hash (secure-hash
                             'sha256
                             (claude-manager-remote-pipeline-test--file-text settings))))
        (let* ((after (claude-manager-remote-pipeline-test--tree home))
               (allowed (concat "\\`\\(\\.cache\\|\\.cache/claude-manager\\(/.*\\)?"
                                "\\|pipe\\(/.*\\)?\\|\\.stub-keychain\\(/.*\\)?"
                                "\\|claude-agents\\.log\\)\\'")))
          (should (null (cl-set-difference before after :test #'equal)))
          (dolist (new (cl-set-difference after before :test #'equal))
            (should (string-match-p allowed new))))
        ;; Nothing but the control files of the test holds the socket or the script.
        (dolist (f (claude-manager-remote-pipeline-test--files-under home))
          (unless (string-prefix-p (claude-manager-remote-test-file "pipe/") f)
            (let ((text (or (claude-manager-remote-pipeline-test--file-text f) "")))
              (should-not (string-match-p
                           (regexp-quote (claude-manager-channel-socket)) text))
              (should-not (string-match-p
                           (regexp-quote (concat "claude-manager/" id)) text))
              (should-not (string-match-p (regexp-quote script) text)))))))))

;;; T116-T118 nothing is left running on the remote

(ert-deftest claude-manager-killing-a-remote-session-with-k-leaves-no-process-or-socket-on-the-host ()
  "T116 (real values): k and a yes: within 15 s no process of the remote group and no socket remain."
  :tags '(:integration :slow)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui nil t
      (let* ((s (claude-manager-remote-core-test-create "proj"))
             (id (claude-manager-session-id s)))
        (should (claude-manager-remote-core-test-wait-ready))
        (let ((pgid (claude-manager-remote-core-test-pgid)))
          (should (> pgid 1))
          (should (claude-manager-remote-test-group-alive-p pgid))
          (should (claude-manager-remote-core-test-sockets))
          (claude-manager-remote-core-test-command-on-row
           id #'claude-manager-kill-session)
          (should (claude-manager-core-test-wait-state s 'dead 10))
          (should (claude-manager-test-wait-until
                   (lambda ()
                     (and (not (claude-manager-remote-test-group-alive-p pgid))
                          (null (claude-manager-remote-core-test-sockets))))
                   15)))))))

(ert-deftest claude-manager-a-local-ssh-killed-by-any-signal-leaves-no-remote-process-or-socket ()
  "T117 (watcher 1 s + 1 s): three sessions whose ssh gets HUP, TERM and KILL: each remote group and socket are gone within 4 s."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-pipeline-test-with-short-watcher
    (write-region "" nil (claude-manager-remote-test-file "pipe-per-session")
                  nil 'silent)
    (let* ((path (claude-manager-remote-core-test-tramp
                  (claude-manager-remote-core-test-dir "proj")))
           (sessions (cl-loop repeat 3 collect (claude-manager-test-launched (claude-manager-create path))))
           (ids (mapcar #'claude-manager-session-id sessions))
           (pgids nil))
      (dolist (id ids)
        (should (claude-manager-remote-core-test-wait-ready id))
        (push (claude-manager-remote-core-test-pgid id) pgids))
      (should (= 3 (length (claude-manager-remote-core-test-sockets))))
      (should (= 3 (length (claude-manager-remote-core-test-wait-launches 3))))
      (cl-loop for id in ids
               for sig in '(SIGHUP SIGTERM SIGKILL)
               do (let ((call (claude-manager-remote-core-test--call-for id)))
                    (should call)
                    (signal-process (plist-get call :pid) sig)))
      (should (claude-manager-test-wait-until
               (lambda ()
                 (and (cl-notany #'claude-manager-remote-test-group-alive-p pgids)
                      (null (claude-manager-remote-core-test-sockets))))
               claude-manager-remote-pipeline-test--watcher-bound))))))

(ert-deftest claude-manager-a-remote-claude-that-exits-normally-leaves-no-process-or-socket-on-the-host ()
  "T118: after a normal exit, within 6 s no process of the remote group and no socket remain."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (claude-manager-remote-core-test-boot)
    (let* ((s (claude-manager-remote-core-test-create "proj")))
      (should (claude-manager-remote-core-test-wait-ready))
      (let ((pgid (claude-manager-remote-core-test-pgid)))
        (should (claude-manager-remote-core-test-sockets))
        (claude-manager-remote-core-test-finish-claude)
        (should (claude-manager-core-test-wait-state s 'dead 10))
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (and (not (claude-manager-remote-test-group-alive-p pgid))
                        (null (claude-manager-remote-core-test-sockets))))
                 6))))))

;;; A login shell that does not exec sh (fish, nushell)

(ert-deftest claude-manager-a-local-ssh-killed-leaves-nothing-on-the-host-even-if-the-login-shell-does-not-exec ()
  "The login shell stays as the parent of sh: killing the ssh (the stub) still ends the remote session and removes its socket within 4 s with a watcher of 1 s + 1 s."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :env '("SSH_STUB_LOGIN_NO_EXEC=1")
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-pipeline-test-with-short-watcher
    (write-region "" nil (claude-manager-remote-test-file "pipe-per-session")
                  nil 'silent)
    (let* ((path (claude-manager-remote-core-test-tramp
                  (claude-manager-remote-core-test-dir "proj")))
           (sessions (cl-loop repeat 3 collect (claude-manager-test-launched (claude-manager-create path))))
           (ids (mapcar #'claude-manager-session-id sessions))
           (pgids nil))
      (dolist (id ids)
        (should (claude-manager-remote-core-test-wait-ready id))
        (push (claude-manager-remote-core-test-pgid id) pgids))
      (should (= 3 (length (claude-manager-remote-core-test-wait-launches 3))))
      (cl-loop for id in ids
               for sig in '(SIGHUP SIGTERM SIGKILL)
               do (let ((call (claude-manager-remote-core-test--call-for id)))
                    (should call)
                    (signal-process (plist-get call :pid) sig)))
      (should (claude-manager-test-wait-until
               (lambda ()
                 (and (cl-notany #'claude-manager-remote-test-group-alive-p pgids)
                      (null (claude-manager-remote-core-test-sockets))))
               claude-manager-remote-pipeline-test--watcher-bound))))))

(ert-deftest claude-manager-killing-with-k-leaves-nothing-on-the-host-even-if-the-login-shell-does-not-exec ()
  "Same login shell: k and a yes ends the remote session and removes its socket within 4 s with a watcher of 1 s + 1 s."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :env '("SSH_STUB_LOGIN_NO_EXEC=1")
    (claude-manager-remote-core-test-boot)
    (claude-manager-remote-core-test-ui nil t
     (claude-manager-remote-pipeline-test-with-short-watcher
      (let* ((s (claude-manager-remote-core-test-create "proj"))
             (id (claude-manager-session-id s)))
        (should (claude-manager-remote-core-test-wait-ready))
        (let ((pgid (claude-manager-remote-core-test-pgid)))
          (should (claude-manager-remote-test-group-alive-p pgid))
          (claude-manager-remote-core-test-command-on-row
           id #'claude-manager-kill-session)
          (should (claude-manager-core-test-wait-state s 'dead 10))
          (should (claude-manager-test-wait-until
                   (lambda ()
                     (and (not (claude-manager-remote-test-group-alive-p pgid))
                          (null (claude-manager-remote-core-test-sockets))))
                   claude-manager-remote-pipeline-test--watcher-bound))))))))

;;; Conversation id different from the Emacs id

(ert-deftest claude-manager-resume-removes-the-stale-socket-named-after-the-emacs-id-when-the-conversation-id-differs ()
  "Scenario of a previous run: sockets are named EMACS-ID-RANDOM; with another conversation id the stale one is removed, the session launches and events arrive."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (claude-id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj"))
           (cache (claude-manager-remote-test-file ".cache/claude-manager"))
           (stale (expand-file-name (concat id "-old.sock") cache)))
      (make-directory cache t)
      (set-file-modes cache #o700)
      (make-symbolic-link "/nonexistent/old-server" stale)
      (claude-manager-remote-core-test-seed
       (list :id id :claude-id claude-id :dir dir))
      (claude-manager-test-launched (claude-manager-resume id))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (equal claude-id
                     (cadr (member "--resume"
                                   (claude-manager-remote-core-test-stub-args)))))
      (should-not (file-symlink-p stale))
      (claude-manager-remote-pipeline-test--step 1)
      (should (claude-manager-remote-core-test-wait-label id "WORKING" 2.0)))))

(ert-deftest claude-manager-resume-still-detects-a-live-orphan-of-the-conversation-id-when-it-differs-from-the-emacs-id ()
  "A live remote claude with --resume CLAUDE-ID makes the resume ask, whatever the Emacs id."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((id (claude-manager-uuid))
           (claude-id (claude-manager-uuid))
           (dir (claude-manager-remote-core-test-dir "proj")))
      (claude-manager-remote-core-test-seed
       (list :id id :claude-id claude-id :dir dir))
      (let ((pgid (claude-manager-remote-test-spawn-orphan claude-id)))
        (claude-manager-remote-core-test-ui nil nil
          (should (string-match-p
                   "still active"
                   (claude-manager-core-test-late-error
                     (claude-manager-resume id) 'declined)))
          (should (= 1 (length claude-manager-remote-core-test--confirm-prompts))))
        (should (claude-manager-remote-test-group-alive-p pgid))
        (should (null (claude-manager-remote-test-launch-calls)))))))

(provide 'claude-manager-remote-pipeline-test)
;;; claude-manager-remote-pipeline-test.el ends here
