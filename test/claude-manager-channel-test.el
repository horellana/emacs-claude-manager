;;; claude-manager-channel-test.el --- Tests for the private event channel  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The channel is a Unix socket server inside Emacs.  These tests talk to it
;; through real sockets (see `claude-manager-channel-test-helper'); deadlines
;; and the deferred apply timer run on the fake clock.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-channel-test-helper)

(defvar claude-manager-channel-test--pwned)
(defvar claude-manager-channel--state)
(defvar claude-manager-remote--password-lifetime)
(defvar claude-manager-channel--deadline)
(defvar claude-manager-channel--max-connections)

(defun claude-manager-channel-test--dir ()
  "The channel directory the module should use in the current env."
  (expand-file-name "claude-manager" (getenv "XDG_RUNTIME_DIR")))

(defun claude-manager-channel-test--private-dir ()
  "Create the channel directory with mode 0700 and return it."
  (let ((dir (claude-manager-channel-test--dir)))
    (make-directory dir t)
    (set-file-modes dir #o700)
    dir))

(defun claude-manager-channel-test--password-line (nonce)
  (format "{\"v\":1,\"op\":\"password\",\"nonce\":\"%s\"}\n" nonce))

;;; Opening and closing

(ert-deftest claude-manager-channel-is-not-opened-by-loading-or-startup ()
  "T30: nothing is listening, and no directory exists, until a launch asks."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (should (featurep 'claude-manager-channel))
    (should-not (claude-manager-channel-socket))
    (should-not (file-exists-p (claude-manager-channel-test--dir)))
    (let* ((res (claude-manager-channel-test-run-child
                 "(progn (require 'claude-manager-channel)
                         (require 'claude-manager-core nil t)
                         (message \"RESULT: %S\"
                                  (list (file-exists-p (claude-manager-channel-directory))
                                        (claude-manager-channel-socket))))"))
           (result (claude-manager-channel-test-child-field (cdr res) "RESULT:")))
      (unless result (ert-fail (list "The child Emacs gave no result" res)))
      (should (equal '(nil nil) (read result))))))

(ert-deftest claude-manager-channel-ensure-creates-a-0700-directory-and-a-random-0600-socket ()
  "T31: permissions hold whatever the umask; the name is random."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (with-file-modes #o777
      (let* ((socket (claude-manager-channel-ensure))
             (dir (claude-manager-channel-test--dir)))
        (should (equal (file-name-as-directory dir)
                       (file-name-as-directory (file-name-directory socket))))
        (should (string-match-p "\\`[0-9a-f]\\{16\\}\\.sock\\'"
                                (file-name-nondirectory socket)))
        (should (= #o700 (file-modes dir)))
        (should (= #o600 (file-modes socket)))
        (should (equal socket (claude-manager-channel-socket)))))))

(ert-deftest claude-manager-channel-ensure-twice-reuses-the-same-socket ()
  "T32."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((first (claude-manager-channel-ensure))
          (second (claude-manager-channel-ensure)))
      (should (equal first second))
      (should (equal (list (file-name-nondirectory first))
                     (claude-manager-channel-test-socket-files
                      (claude-manager-channel-test--dir)))))))

(ert-deftest claude-manager-channel-ensure-replaces-a-deleted-socket-and-events-arrive ()
  "T32b: a socket file that vanished, or a dead listener, is reopened."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((s (claude-manager-channel-test-session 'idle))
           (first (claude-manager-channel-ensure)))
      (delete-file first)
      (let ((second (claude-manager-channel-ensure)))
        (should (file-exists-p second))
        (should (equal second (claude-manager-channel-socket)))
        (should (equal '(t . "")
                       (claude-manager-channel-test-request
                        second (claude-manager-channel-test-event-line
                                s "UserPromptSubmit"))))
        (should (claude-manager-channel-test-wait-state s 'working))
        ;; The listener itself was deleted.
        (delete-process (claude-manager-channel-test-listener second))
        (let ((third (claude-manager-channel-ensure)))
          (should (file-exists-p third))
          (should (equal '(t . "")
                         (claude-manager-channel-test-request
                          third (claude-manager-channel-test-event-line
                                 s "PermissionRequest"))))
          (should (claude-manager-channel-test-wait-state s 'needs-permission)))))))

(ert-deftest claude-manager-channel-directory-is-tmp-claude-manager-uid-without-xdg-runtime-dir ()
  "T33: pure path computation, no directory created."
  (let ((process-environment (cons "XDG_RUNTIME_DIR" process-environment)))
    (setenv "XDG_RUNTIME_DIR" nil)
    (should (equal (format "/tmp/claude-manager-%d" (user-uid))
                   (directory-file-name (claude-manager-channel-directory))))
    (should-not (file-exists-p (format "/tmp/claude-manager-%d" (user-uid)))))
  (let ((process-environment (cons "XDG_RUNTIME_DIR=/run/user/4242" process-environment)))
    (should (equal "/run/user/4242/claude-manager"
                   (directory-file-name (claude-manager-channel-directory))))))

(ert-deftest claude-manager-channel-ensure-refuses-a-directory-with-group-or-other-bits-naming-it ()
  "T34."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (dolist (mode '(#o750 #o705 #o777))
      (let ((dir (claude-manager-channel-test--private-dir)))
        (set-file-modes dir mode)
        (let ((err (should-error (claude-manager-channel-ensure) :type 'user-error)))
          (should (string-match-p (regexp-quote (directory-file-name dir))
                                  (error-message-string err))))
        (should-not (claude-manager-channel-socket))
        (should-not (claude-manager-channel-test-socket-files dir))
        (should (= mode (file-modes dir)))
        (delete-directory dir t)))))

(ert-deftest claude-manager-channel-ensure-refuses-a-directory-owned-by-another-user-naming-it ()
  "T35: the uid check, with this user's uid faked."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((dir (claude-manager-channel-test--private-dir))
          (real (user-uid)))
      (cl-letf (((symbol-function 'user-uid) (lambda () (1+ real))))
        (let ((err (should-error (claude-manager-channel-ensure) :type 'user-error)))
          (should (string-match-p (regexp-quote (directory-file-name dir))
                                  (error-message-string err)))))
      (should-not (claude-manager-channel-socket))
      (should-not (claude-manager-channel-test-socket-files dir)))))

(ert-deftest claude-manager-channel-ensure-refuses-a-symlink-or-file-at-the-directory-path ()
  "T36."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((dir (claude-manager-channel-test--dir))
           (real (make-temp-file "/tmp/cm-real-" t)))
      (claude-manager-test-register-cleanup real)
      (set-file-modes real #o700)
      (make-symbolic-link real dir)
      (let ((err (should-error (claude-manager-channel-ensure) :type 'user-error)))
        (should (string-match-p (regexp-quote dir) (error-message-string err))))
      (should-not (claude-manager-channel-test-socket-files real))
      (delete-file dir)
      (with-temp-file dir (insert "not a directory"))
      (let ((err (should-error (claude-manager-channel-ensure) :type 'user-error)))
        (should (string-match-p (regexp-quote dir) (error-message-string err))))
      (should-not (claude-manager-channel-socket)))))

(ert-deftest claude-manager-channel-ensure-removes-sockets-that-refuse-connections ()
  "T37: leftovers of an Emacs that ended badly are deleted."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((dir (claude-manager-channel-test--private-dir))
           (stale (claude-manager-channel-test-make-stale-socket
                   (expand-file-name "deadbeefdeadbeef.sock" dir))))
      (should (file-exists-p stale))
      (should-error (claude-manager-channel-test-connect stale))
      (let ((socket (claude-manager-channel-ensure)))
        ;; The sweep probes without blocking, so the deletion may come later.
        (should (claude-manager-test-wait-until
                 (lambda () (not (file-exists-p stale))) 3))
        (should (file-exists-p socket))
        (should (equal (list (file-name-nondirectory socket))
                       (claude-manager-channel-test-socket-files dir)))
        ;; No probe is left behind: every claude-manager- process still alive
        ;; belongs to the channel's own socket.
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (cl-every
                    (lambda (p)
                      (or (not (string-prefix-p "claude-manager-" (process-name p)))
                          (equal socket (process-contact p :service))))
                    (cl-remove-if-not #'process-live-p (process-list))))
                 3))))))

(ert-deftest claude-manager-channel-ensure-returns-promptly-and-keeps-a-socket-that-accepts-nothing ()
  "D6: a listener with a full backlog must not freeze `ensure' (no timeout, no blocking connect) and its socket is not deleted."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((dir (claude-manager-channel-test--private-dir))
           (full (expand-file-name "feedfacefeedface.sock" dir))
           ;; A listener in another Emacs, backlog 1, that never accepts: it spins
           ;; without ever reading process output.
           (listener (make-process
                      :name "cm-test-deaf-listener" :noquery t
                      :connection-type 'pipe
                      :command (list "timeout" "40"
                                     (expand-file-name invocation-name
                                                       invocation-directory)
                                     "-Q" "--batch" "--eval"
                                     (format "(progn (make-network-process :name \"l\" :family 'local :service %S :server 1 :noquery t) (let ((i 0)) (while t (setq i (1+ i)))))" full)))))
      (unwind-protect
          (progn
            (should (claude-manager-test-wait-until
                     (lambda () (file-exists-p full)) 10))
            ;; Fill the queue: two connections wait unaccepted.
            (claude-manager-channel-test-connect full)
            (claude-manager-channel-test-connect full)
            ;; Precondition: one more connection can no longer be made at once.
            (let ((probe (make-network-process
                          :name "cm-test-precondition" :family 'local
                          :service full :nowait t :noquery t
                          :sentinel #'ignore)))
              (claude-manager-channel-test-pump 0.3)
              (should-not (eq 'open (process-status probe)))
              (delete-process probe))
            ;; `ensure' in a child Emacs under a hard timeout: a blocking
            ;; sweep never returns and the child is killed (status 124).
            (let* ((forms (format "(progn (require 'claude-manager-channel)
                                    (let ((t0 (float-time)))
                                      (claude-manager-channel-ensure)
                                      (message \"ELAPSED: %%.3f\" (- (float-time) t0)))
                                    (let ((end (+ (float-time) 1.0)))
                                      (while (< (float-time) end) (accept-process-output nil 0.05)))
                                    (message \"KEPT: %%S\" (file-exists-p %S))
                                    (claude-manager-channel-close))" full))
                   (cmd (copy-sequence
                         (claude-manager-channel-test--child-command forms)))
                   (_ (setcar (cdr cmd) "15"))
                   (res (with-temp-buffer
                          (let ((status (apply #'call-process (car cmd) nil t nil
                                               (cdr cmd))))
                            (cons status (buffer-string)))))
                   (elapsed (claude-manager-channel-test-child-field
                             (cdr res) "ELAPSED:"))
                   (kept (claude-manager-channel-test-child-field
                          (cdr res) "KEPT:")))
              (unless elapsed (ert-fail (list "ensure never returned" res)))
              (should (< (string-to-number elapsed) 1.0))
              (should (equal "t" kept))))
        (when (process-live-p listener) (delete-process listener))))))

(ert-deftest claude-manager-channel-ensure-keeps-a-live-socket-of-another-instance-and-non-socket-files ()
  "T38."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((other (claude-manager-channel-ensure))
           (dir (claude-manager-channel-test--dir))
           (note (expand-file-name "notes.txt" dir))
           (fake (expand-file-name "0123456789abcdef.sock" dir)))
      (with-temp-file note (insert "mine"))
      (with-temp-file fake (insert "a regular file"))
      (claude-manager-channel-test-with-instance
        (let ((mine (claude-manager-channel-ensure)))
          (should-not (equal other mine))
          ;; Let any asynchronous probe of the sweep finish before looking.
          (claude-manager-test-settle 0.5)
          (should (file-exists-p other))
          (should (file-exists-p note))
          (should (file-exists-p fake))
          (should (claude-manager-channel-test-connect other))
          (should (claude-manager-channel-test-connect mine)))))))

;;; Cleanup with translated system messages

(defun claude-manager-channel-test--check-sweep ()
  "Open a second channel next to an abandoned socket and a live one.
The abandoned one must be deleted, the live one of the first channel kept, and
`system-messages-locale' left as it was."
  (let* ((locale system-messages-locale)
         (other (claude-manager-channel-ensure))
         (dir (claude-manager-channel-test--dir))
         (stale (claude-manager-channel-test-make-stale-socket
                 (expand-file-name "deadbeefdeadbeef.sock" dir))))
    (should (file-exists-p stale))
    (claude-manager-channel-test-with-instance
      (let ((mine (claude-manager-channel-ensure)))
        (should-not (equal other mine))
        ;; First the deletion, which proves that a sweep ran; only then does
        ;; the live socket being there mean that it was kept.
        (should (claude-manager-test-wait-until
                 (lambda () (not (file-exists-p stale))) 3))
        (claude-manager-test-settle 0.5)
        (should (file-exists-p other))
        (should (claude-manager-channel-test-connect other))
        (should (claude-manager-channel-test-connect mine))))
    (should (equal locale system-messages-locale))))

(ert-deftest claude-manager-channel-ensure-removes-abandoned-sockets-with-translated-system-messages ()
  "The translation is simulated: a refusal reads otherwise unless the connection
was made with the C locale for messages, as the C library does."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((system-messages-locale "xx_XX.UTF-8")
          (record (lambda (orig &rest args)
                    (let ((proc (apply orig args)))
                      (when (processp proc)
                        (process-put proc 'cm-test-locale system-messages-locale))
                      proc)))
          (translate (lambda (orig proc)
                       (let ((status (funcall orig proc)))
                         (if (and (consp status)
                                  (not (equal "C" (process-get proc 'cm-test-locale))))
                             (mapcar (lambda (item)
                                       (if (equal item "Connection refused")
                                           "Translated refusal"
                                         item))
                                     status)
                           status)))))
      (unwind-protect
          (progn
            (advice-add 'make-network-process :around record)
            (advice-add 'process-exit-status :around translate)
            (claude-manager-channel-test--check-sweep))
        (advice-remove 'make-network-process record)
        (advice-remove 'process-exit-status translate)))))

(ert-deftest claude-manager-channel-ensure-removes-abandoned-sockets-with-spanish-system-messages ()
  "The same with the real translation of the C library, where the locale exists."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((system-messages-locale "es_ES.UTF-8")
           ;; Outside the channel directory, so that the sweep does not see it.
           (sample (claude-manager-channel-test-make-stale-socket
                    (expand-file-name "sample.sock"
                                      (claude-manager-test-make-socket-dir))))
           (probe (make-network-process
                   :name "cm-channel-test-locale" :family 'local :service sample
                   :nowait t :noquery t :sentinel #'ignore)))
      (unwind-protect
          (progn
            (should (claude-manager-test-wait-until
                     (lambda () (not (eq 'connect (process-status probe)))) 3))
            (should (eq 'failed (process-status probe)))
            (when (member "Connection refused"
                          (ensure-list (process-exit-status probe)))
              (ert-skip "es_ES.UTF-8 does not translate system errors here")))
        (delete-process probe))
      (claude-manager-channel-test--check-sweep))))

(ert-deftest claude-manager-channel-two-instances-get-distinct-sockets-and-each-event-reaches-only-its-own ()
  "T39: two instances in one Emacs; an event changes only the session it names."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((sa (claude-manager-channel-test-session 'idle))
           (sb (claude-manager-channel-test-session 'idle))
           (socket-a (claude-manager-channel-ensure)))
      (claude-manager-channel-test-with-instance
        (let ((socket-b (claude-manager-channel-ensure)))
          (should-not (equal socket-a socket-b))
          (should (equal '(t . "")
                         (claude-manager-channel-test-request
                          socket-a (claude-manager-channel-test-event-line
                                    sa "UserPromptSubmit"))))
          (should (claude-manager-channel-test-wait-state sa 'working))
          (claude-manager-channel-test-quiesce)
          (should (eq 'idle (claude-manager-session-state sb)))
          (should (equal '(t . "")
                         (claude-manager-channel-test-request
                          socket-b (claude-manager-channel-test-event-line
                                    sb "PermissionRequest"))))
          (should (claude-manager-channel-test-wait-state sb 'needs-permission))
          (should (eq 'working (claude-manager-session-state sa))))))))

(ert-deftest claude-manager-channel-a-child-emacs-channel-receives-only-its-own-events ()
  "T40: events sent to the other Emacs's socket never reach this Emacs, and back."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((y (claude-manager-channel-test-session 'idle))
           (x-id (claude-manager-uuid))
           (x (make-claude-manager-session
               :id x-id :claude-session-id claude-manager-channel-test-claude-id
               :state 'idle :changed-at 1.0))
           (stop (expand-file-name "stop" claude-manager-test-root))
           (mine (claude-manager-channel-ensure))
           (child (claude-manager-channel-test-start-child
                   (format
                    "(progn
                       (require 'claude-manager-model)
                       (require 'claude-manager-events)
                       (require 'claude-manager-channel)
                       (let* ((x (claude-manager-session-register
                                  (make-claude-manager-session
                                   :id %S :claude-session-id %S
                                   :state 'idle :changed-at 1.0)))
                              (socket (claude-manager-channel-ensure))
                              (end (+ (float-time) 40)))
                         (message \"SOCKET: %%s\" socket)
                         (while (and (not (file-exists-p %S)) (< (float-time) end))
                           (accept-process-output nil 0.05)
                           (sleep-for 0.01))
                         (message \"RESULT: %%S\"
                                  (list (claude-manager-session-state x)
                                        (and (claude-manager-session-get %S) t)))))"
                    x-id claude-manager-channel-test-claude-id stop
                    (claude-manager-session-id y)))))
      (unwind-protect
          (progn
            (should (claude-manager-test-wait-until
                     (lambda () (claude-manager-channel-test-child-field
                                 (cadr child) "SOCKET:"))
                     20))
            (let ((theirs (claude-manager-channel-test-child-field
                           (cadr child) "SOCKET:")))
              (should-not (equal mine theirs))
              ;; An event for a session of this Emacs, sent to the child.
              (claude-manager-channel-test-request
               theirs (claude-manager-channel-test-event-line y "UserPromptSubmit"))
              (claude-manager-channel-test-quiesce)
              (should (eq 'idle (claude-manager-session-state y)))
              ;; An event for the child's session, sent to this Emacs.
              (claude-manager-channel-test-request
               mine (claude-manager-channel-test-event-line x "UserPromptSubmit"))
              (claude-manager-channel-test-quiesce)
              (should-not (claude-manager-session-get x-id))
              ;; Each socket delivers to its own Emacs.
              (claude-manager-channel-test-request
               theirs (claude-manager-channel-test-event-line x "UserPromptSubmit"))
              (claude-manager-channel-test-request
               mine (claude-manager-channel-test-event-line y "UserPromptSubmit"))
              (should (claude-manager-channel-test-wait-state y 'working))
              (claude-manager-channel-test-pump 0.3)
              (write-region "" nil stop)
              (should (claude-manager-test-wait-until
                       (lambda () (claude-manager-channel-test-child-field
                                   (cadr child) "RESULT:"))
                       20))
              (should (equal '(working nil)
                             (read (claude-manager-channel-test-child-field
                                    (cadr child) "RESULT:"))))))
        (when (process-live-p (car child)) (delete-process (car child)))))))

(ert-deftest claude-manager-channel-close-deletes-the-socket-and-is-on-kill-emacs-hook ()
  "T41."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((socket (claude-manager-channel-ensure)))
      (should (memq 'claude-manager-channel-close kill-emacs-hook))
      (should (file-exists-p socket))
      (claude-manager-channel-close)
      (should-not (file-exists-p socket))
      (should-not (claude-manager-channel-socket))
      (should-error (claude-manager-channel-test-connect socket))
      (claude-manager-channel-close)
      (let ((again (claude-manager-channel-ensure)))
        (should (file-exists-p again))))))

(ert-deftest claude-manager-channel-a-child-emacs-that-exits-leaves-no-socket ()
  "T42: leaving Emacs removes the socket."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((res (claude-manager-channel-test-run-child
                 "(progn (require 'claude-manager-channel)
                         (let ((socket (claude-manager-channel-ensure)))
                           (message \"SOCKET: %s\" socket)
                           (message \"EXISTS: %S\" (file-exists-p socket))
                           (kill-emacs 0)))"))
           (socket (claude-manager-channel-test-child-field (cdr res) "SOCKET:")))
      (unless socket (ert-fail (list "The child Emacs gave no socket" res)))
      (should (equal "t" (claude-manager-channel-test-child-field (cdr res) "EXISTS:")))
      (should-not (file-exists-p socket)))))

(ert-deftest claude-manager-channel-listener-and-connections-do-not-query-on-exit ()
  "T43: an open channel never makes Emacs ask before exiting."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (client (claude-manager-channel-test-connect-and-pump socket)))
      (claude-manager-channel-test-quiesce)
      (should-not (claude-manager-channel-test-closed-p client))
      (let ((listener (claude-manager-channel-test-listener socket))
            (connections (claude-manager-channel-test-server-connections socket)))
        (should listener)
        (should connections)
        (should-not (process-query-on-exit-flag listener))
        (dolist (p connections)
          (should-not (process-query-on-exit-flag p)))))))

;;; Receiving events

(ert-deftest claude-manager-channel-a-valid-event-is-applied-after-timers-run-and-the-connection-closes-without-reply ()
  "T44: receiving only queues; the effect comes from a timer."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (client (claude-manager-channel-test-connect socket)))
      (claude-manager-channel-test-send
       client (claude-manager-channel-test-event-line s "UserPromptSubmit"))
      (claude-manager-channel-test-pump 0.3)
      (should (eq 'idle (claude-manager-session-state s)))
      (should (claude-manager-channel-test-wait-state s 'working))
      (should (claude-manager-channel-test-wait-closed client))
      (should (equal "" (claude-manager-channel-test-reply client))))))

(ert-deftest claude-manager-channel-lisp-and-server-el-protocol-lines-are-never-evaluated ()
  "T45."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (killed nil)
           (before (claude-manager-channel-test-snapshot s)))
      (cl-letf (((symbol-function 'kill-emacs) (lambda (&rest _) (setq killed t))))
        (dolist (line '("(setq claude-manager-channel-test--pwned t)\n"
                        "-eval (setq claude-manager-channel-test--pwned t) \n"
                        "-auth 0123456789 -eval (kill-emacs) \n"
                        "(kill-emacs)\n"))
          (should (equal '(t . "")
                         (claude-manager-channel-test-request socket line)))))
      (claude-manager-channel-test-quiesce)
      (should-not killed)
      (should-not (boundp 'claude-manager-channel-test--pwned))
      (should (equal before (claude-manager-channel-test-snapshot s)))
      (should-not (claude-manager-channel-test-received))
      ;; Lisp inside a text field of a valid message is only text.
      (cl-letf (((symbol-function 'kill-emacs) (lambda (&rest _) (setq killed t))))
        (should (equal '(t . "")
                       (claude-manager-channel-test-request
                        socket (claude-manager-channel-test-event-line
                                s "UserPromptSubmit"
                                '(reason . "(setq claude-manager-channel-test--pwned t)")
                                '(tool_name . "(kill-emacs)")))))
        (should (claude-manager-channel-test-wait-state s 'working)))
      (should-not killed)
      (should-not (boundp 'claude-manager-channel-test--pwned))
      ;; The channel keeps working.
      (should (equal '(t . "")
                     (claude-manager-channel-test-request
                      socket (claude-manager-channel-test-event-line
                              s "PermissionRequest"))))
      (should (claude-manager-channel-test-wait-state s 'needs-permission)))))

(defun claude-manager-channel-test--invalid-lines (s)
  "Ten lines the channel must drop, for session S."
  (let ((valid (claude-manager-channel-test-event-line s "UserPromptSubmit"))
        (id (claude-manager-session-id s)))
    (list (string-replace "\"v\":1" "\"v\":2" valid)
          (string-replace "\"op\":\"event\"" "\"op\":\"event\",\"x\":1" valid)
          "this is not json\n"
          "[]\n"
          "{\"v\":1,\"op\":\"eval\",\"code\":\"(kill-emacs)\"}\n"
          (claude-manager-test-event-line
           id `((hook_event_name . "UserPromptSubmit") (session_id . "x")))
          (claude-manager-test-event-line
           id `((hook_event_name . "Bogus")
                (session_id . ,claude-manager-channel-test-claude-id)))
          (claude-manager-test-event-line
           id `((hook_event_name . "UserPromptSubmit")
                (session_id . ,claude-manager-channel-test-claude-id)
                (reason . 5)))
          "{\"v\":1,\"op\":\"password\",\"nonce\":\"zzzzzzzz\"}\n"
          "\n")))

(ert-deftest claude-manager-channel-an-invalid-message-is-closed-silently-and-changes-nothing ()
  "T46."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (before (claude-manager-channel-test-snapshot s)))
      (dolist (line (claude-manager-channel-test--invalid-lines s))
        (should (equal '(t . "") (claude-manager-channel-test-request socket line))))
      (claude-manager-channel-test-quiesce)
      (should (equal before (claude-manager-channel-test-snapshot s)))
      (should-not (claude-manager-channel-test-received)))))

(ert-deftest claude-manager-channel-17-kib-without-newline-closes-the-connection-unprocessed ()
  "T47: closed by size, with the clock fixed, so not by the deadline."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (before (claude-manager-channel-test-snapshot s))
           (prefix (format "{\"v\":1,\"op\":\"event\",\"emacs_id\":%S,\"event\":{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":%S,\"reason\":\""
                           (claude-manager-session-id s)
                           claude-manager-channel-test-claude-id))
           (bytes (concat prefix (make-string (* 17 1024) ?a)))
           (client (claude-manager-channel-test-connect socket)))
      (claude-manager-channel-test-send-chunks
       client bytes (number-sequence 4096 (length bytes) 4096))
      (should (claude-manager-channel-test-wait-closed client))
      (should (equal "" (claude-manager-channel-test-reply client)))
      (claude-manager-channel-test-quiesce)
      (should (equal before (claude-manager-channel-test-snapshot s)))
      (should-not (claude-manager-channel-test-received)))))

(ert-deftest claude-manager-channel-an-overlong-line-ending-in-newline-is-discarded ()
  "T48."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (before (claude-manager-channel-test-snapshot s))
           (line (claude-manager-channel-test-event-line
                  s "UserPromptSubmit"
                  `(notification_type . ,(make-string 4096 ?a))
                  `(transcript_path . ,(make-string 4096 ?a))
                  `(tool_name . ,(make-string 4096 ?a))
                  `(agent_id . ,(make-string 4096 ?a)))))
      (should (> (string-bytes (claude-manager-channel-test-bytes line)) 16384))
      (should (equal '(t . "") (claude-manager-channel-test-request socket line)))
      (claude-manager-channel-test-quiesce)
      (should (equal before (claude-manager-channel-test-snapshot s)))
      (should-not (claude-manager-channel-test-received)))))

(ert-deftest claude-manager-channel-a-message-in-several-chunks-is-processed-once ()
  "T49: cut in the middle of a two-byte character."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (line (claude-manager-channel-test-event-line
                  s "UserPromptSubmit" '(reason . "caf\u00e9 \u00f1")))
           (bytes (claude-manager-channel-test-bytes line))
           (inside (1+ (cl-position-if (lambda (b) (>= b #x80)) bytes)))
           (client (claude-manager-channel-test-connect socket)))
      (claude-manager-channel-test-send-chunks
       client bytes (list 10 30 inside (- (length bytes) 1)))
      (should (claude-manager-channel-test-wait-closed client))
      (should (claude-manager-channel-test-wait-state s 'working))
      (claude-manager-channel-test-quiesce)
      (should (equal (list (cons (claude-manager-session-id s) "UserPromptSubmit"))
                     (claude-manager-channel-test-received))))))

(ert-deftest claude-manager-channel-the-size-limit-counts-bytes-including-the-newline-not-characters ()
  "T49: 16384 bytes pass, 16385 are dropped, though both have fewer characters."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (id (claude-manager-session-id s))
           (sid claude-manager-channel-test-claude-id)
           (too-big (claude-manager-channel-test-line-of-bytes id sid 16385 t))
           (fits (claude-manager-channel-test-line-of-bytes id sid 16384 t)))
      (should (< (length too-big) 16384))
      (should (equal '(t . "") (claude-manager-channel-test-request socket too-big)))
      (claude-manager-channel-test-quiesce)
      (should (eq 'idle (claude-manager-session-state s)))
      (should-not (claude-manager-channel-test-received))
      (should (equal '(t . "") (claude-manager-channel-test-request socket fits)))
      (should (claude-manager-channel-test-wait-state s 'working)))))

(ert-deftest claude-manager-channel-only-the-first-line-of-a-connection-is-processed ()
  "T50."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle)))
      (should (equal '(t . "")
                     (claude-manager-channel-test-request
                      socket (concat (claude-manager-channel-test-event-line
                                      s "UserPromptSubmit")
                                     (claude-manager-channel-test-event-line
                                      s "PermissionRequest")))))
      (should (claude-manager-channel-test-wait-state s 'working))
      (claude-manager-channel-test-quiesce)
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal (list (cons (claude-manager-session-id s) "UserPromptSubmit"))
                     (claude-manager-channel-test-received))))))

(ert-deftest claude-manager-channel-a-line-without-newline-at-eof-is-discarded ()
  "T51."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (client (claude-manager-channel-test-connect socket))
           (line (claude-manager-channel-test-event-line s "UserPromptSubmit")))
      (claude-manager-channel-test-send client (string-remove-suffix "\n" line))
      (claude-manager-channel-test-pump 0.1)
      (claude-manager-channel-test-hang-up client)
      (claude-manager-channel-test-quiesce)
      (should (eq 'idle (claude-manager-session-state s)))
      (should-not (claude-manager-channel-test-received))
      (should (equal '(t . "") (claude-manager-channel-test-request socket line)))
      (should (claude-manager-channel-test-wait-state s 'working)))))

;;; Limits

(ert-deftest claude-manager-channel-an-incomplete-line-is-closed-at-the-5-second-deadline ()
  "T52."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (should (= 5 claude-manager-channel--deadline))
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (client (claude-manager-channel-test-connect socket)))
      (claude-manager-channel-test-send client "{\"v\":1,\"op\":\"event\"")
      (claude-manager-channel-test-quiesce)
      (claude-manager-test-advance-clock 4.9)
      (claude-manager-channel-test-quiesce)
      (should-not (claude-manager-channel-test-closed-p client))
      (claude-manager-test-advance-clock 0.15)
      (should (claude-manager-channel-test-wait-closed client))
      (should (equal "" (claude-manager-channel-test-reply client)))
      (should (equal '(t . "")
                     (claude-manager-channel-test-request
                      socket (claude-manager-channel-test-event-line
                              s "UserPromptSubmit"))))
      (should (claude-manager-channel-test-wait-state s 'working)))))

(ert-deftest claude-manager-channel-a-line-completed-just-before-the-deadline-is-processed ()
  "T53."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (line (claude-manager-channel-test-event-line s "UserPromptSubmit"))
           (client (claude-manager-channel-test-connect socket)))
      (claude-manager-channel-test-send client (substring line 0 20))
      (claude-manager-channel-test-quiesce)
      (claude-manager-test-advance-clock 4.9)
      (claude-manager-channel-test-quiesce)
      (should-not (claude-manager-channel-test-closed-p client))
      (claude-manager-channel-test-send client (substring line 20))
      (should (claude-manager-channel-test-wait-state s 'working)))))

(ert-deftest claude-manager-channel-a-finished-connection-leaves-no-pending-timer ()
  "T54: the deadline timer of a closed connection is cancelled."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle)))
      (claude-manager-channel-test-request
       socket (claude-manager-channel-test-event-line s "UserPromptSubmit"))
      (should (claude-manager-channel-test-wait-state s 'working))
      (dotimes (_ 3) (claude-manager-channel-test-quiesce))
      (should-not (claude-manager-test-fake-timers)))))

(ert-deftest claude-manager-channel-the-33rd-simultaneous-connection-is-closed-at-once ()
  "T55."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (should (= 32 claude-manager-channel--max-connections))
    (let* ((socket (claude-manager-channel-ensure))
           (idle (cl-loop repeat 32
                          collect (claude-manager-channel-test-connect-and-pump socket)))
           (extra (claude-manager-channel-test-connect socket)))
      (should (claude-manager-channel-test-wait-closed extra))
      (should (equal "" (claude-manager-channel-test-reply extra)))
      (claude-manager-channel-test-quiesce)
      (should-not (cl-some #'claude-manager-channel-test-closed-p idle)))))

(ert-deftest claude-manager-channel-slots-are-freed-by-client-close-and-by-the-deadline ()
  "T56."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (idle (cl-loop repeat 32
                          collect (claude-manager-channel-test-connect-and-pump socket))))
      ;; A client that leaves frees a slot.
      (claude-manager-channel-test-hang-up (car idle))
      (claude-manager-channel-test-quiesce)
      (should (equal '(t . "")
                     (claude-manager-channel-test-request
                      socket (claude-manager-channel-test-event-line
                              s "UserPromptSubmit"))))
      (should (claude-manager-channel-test-wait-state s 'working))
      ;; Full again: 31 idle plus one more.
      (let ((last (claude-manager-channel-test-connect-and-pump socket))
            (rejected (claude-manager-channel-test-connect socket)))
        (should (claude-manager-channel-test-wait-closed rejected))
        (should-not (claude-manager-channel-test-closed-p last))
        ;; The deadline frees every slot.
        (claude-manager-test-advance-clock 5.2)
        (dolist (c (cons last (cdr idle)))
          (should (claude-manager-channel-test-wait-closed c))))
      (should (equal '(t . "")
                     (claude-manager-channel-test-request
                      socket (claude-manager-channel-test-event-line
                              s "PermissionRequest"))))
      (should (claude-manager-channel-test-wait-state s 'needs-permission)))))

(ert-deftest claude-manager-channel-invalid-input-writes-no-warning-or-message ()
  "T57: a hostile peer cannot flood the log."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (lines (claude-manager-channel-test--invalid-lines s))
           (noise nil))
      (cl-letf (((symbol-function 'message)
                 (lambda (&rest args) (push (cons 'message args) noise) nil))
                ((symbol-function 'display-warning)
                 (lambda (&rest args) (push (cons 'warning args) noise) nil)))
        (dotimes (i 50)
          (claude-manager-channel-test-request socket (nth (mod i 10) lines)))
        (claude-manager-channel-test-quiesce))
      (should-not noise)
      (should (eq 'idle (claude-manager-session-state s))))))

(ert-deftest claude-manager-channel-events-on-separate-connections-apply-in-arrival-order ()
  "T58."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (s (claude-manager-channel-test-session 'idle))
           (id (claude-manager-session-id s)))
      (dolist (name '("UserPromptSubmit" "PermissionRequest" "PreToolUse" "Interrupt"))
        (claude-manager-channel-test-request
         socket (claude-manager-channel-test-event-line s name))
        (claude-manager-channel-test-pump 0.05))
      (should (claude-manager-channel-test-wait-state s 'idle))
      (claude-manager-channel-test-quiesce)
      (should (equal (mapcar (lambda (n) (cons id n))
                             '("UserPromptSubmit" "PermissionRequest"
                               "PreToolUse" "Interrupt"))
                     (claude-manager-channel-test-received))))))

;;; Password requests

(defun claude-manager-channel-test--parse-reply (reply)
  "The single JSON line REPLY as a hash table."
  (should (string-suffix-p "\n" reply))
  (should (= 1 (cl-count ?\n reply)))
  (json-parse-string reply :object-type 'hash-table))

(ert-deftest claude-manager-channel-a-registered-nonce-gets-its-password-once-as-a-json-line ()
  "T59: exact text back, quotes, backslash, newline and non-ASCII included."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((socket (claude-manager-channel-ensure))
          (password "p\u00e4ss \"q\" \\ \n end"))
      (claude-manager-remote-register-password "abcd1234" password)
      (let ((res (claude-manager-channel-test-request
                  socket (claude-manager-channel-test--password-line "abcd1234"))))
        (should (car res))
        (let ((table (claude-manager-channel-test--parse-reply (cdr res))))
          (should (= 1 (hash-table-count table)))
          (should (equal password (gethash "password" table))))))))

(ert-deftest claude-manager-channel-a-second-request-for-the-same-nonce-gets-null ()
  "T60."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((socket (claude-manager-channel-ensure)))
      (claude-manager-remote-register-password "abcd1234" "secret")
      (should (equal "secret"
                     (gethash "password"
                              (claude-manager-channel-test--parse-reply
                               (cdr (claude-manager-channel-test-request
                                     socket (claude-manager-channel-test--password-line
                                             "abcd1234")))))))
      (let ((res (claude-manager-channel-test-request
                  socket (claude-manager-channel-test--password-line "abcd1234"))))
        (should (car res))
        (should (eq :null (gethash "password"
                                   (claude-manager-channel-test--parse-reply (cdr res)))))))))

(ert-deftest claude-manager-channel-unknown-expired-or-passwordless-nonces-get-null ()
  "T61."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((socket (claude-manager-channel-ensure)))
      (claude-manager-remote-register-password "00000001" nil)
      (claude-manager-remote-register-password "00000002" "late")
      (claude-manager-test-advance-clock (1+ claude-manager-remote--password-lifetime))
      (dolist (nonce '("deadbeef" "00000001" "00000002"))
        (let ((res (claude-manager-channel-test-request
                    socket (claude-manager-channel-test--password-line nonce))))
          (should (car res))
          (should (eq :null (gethash "password"
                                     (claude-manager-channel-test--parse-reply
                                      (cdr res))))))))))

(ert-deftest claude-manager-channel-a-malformed-password-request-gets-no-reply-and-is-closed ()
  "T62: and it does not spend the nonce."
  :tags '(:integration)
  (claude-manager-channel-test-with-channel
    (let ((socket (claude-manager-channel-ensure)))
      (claude-manager-remote-register-password "abcd1234" "secret")
      (dolist (line '("{\"v\":1,\"op\":\"password\",\"nonce\":\"abcd123\"}\n"
                      "{\"v\":1,\"op\":\"password\",\"nonce\":\"ABCD1234\"}\n"
                      "{\"v\":1,\"op\":\"password\",\"nonce\":\"abcd1234\",\"x\":1}\n"
                      "{\"v\":2,\"op\":\"password\",\"nonce\":\"abcd1234\"}\n"
                      "{\"v\":1,\"op\":\"password\"}\n"
                      "{\"v\":1,\"op\":\"password\",\"nonce\":12345678}\n"))
        (should (equal '(t . "") (claude-manager-channel-test-request socket line))))
      (should (equal "secret"
                     (gethash "password"
                              (claude-manager-channel-test--parse-reply
                               (cdr (claude-manager-channel-test-request
                                     socket (claude-manager-channel-test--password-line
                                             "abcd1234"))))))))))

(ert-deftest claude-manager-channel-a-real-nc-client-gets-the-password-and-exits-within-2-seconds ()
  "T63: the client the hook launch script uses, with its stdin left open."
  :tags '(:integration)
  (skip-unless (executable-find "nc"))
  (claude-manager-channel-test-with-channel
    (let* ((socket (claude-manager-channel-ensure))
           (out "")
           (proc (progn
                   (claude-manager-remote-register-password "abcd1234" "s3cr\u00e9t")
                   (make-process :name "cm-channel-test-nc" :noquery t
                                 :command (list (executable-find "nc") "-U" socket)
                                 :connection-type 'pipe :coding 'utf-8
                                 :filter (lambda (_p text) (setq out (concat out text))))))
           (start (float-time)))
      (unwind-protect
          (progn
            (process-send-string proc (claude-manager-channel-test--password-line
                                       "abcd1234"))
            (should (claude-manager-test-wait-until
                     (lambda () (not (process-live-p proc))) 2))
            (should (< (- (float-time) start) 2.0))
            (should (equal "s3cr\u00e9t"
                           (gethash "password"
                                    (claude-manager-channel-test--parse-reply out)))))
        (when (process-live-p proc) (delete-process proc))))))

(provide 'claude-manager-channel-test)
;;; claude-manager-channel-test.el ends here
