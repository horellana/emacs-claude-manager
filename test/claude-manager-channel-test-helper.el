;;; claude-manager-channel-test-helper.el --- Helpers for the event channel tests  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Clients of the private event channel for tests: they connect to the Unix
;; socket from the same Emacs, collect the reply and notice when the server
;; closes the connection.  Everything that waits is bounded by a real-time
;; timeout, so a broken channel fails a test instead of hanging it.
;;
;; The tests depend on these names of `claude-manager-channel.el':
;;
;;   `claude-manager-channel--state'  one variable holding ALL the mutable
;;       state of one channel instance (listener, socket path...).  Its value
;;       is nil in an Emacs that never opened the channel, and binding it to
;;       nil gives a fresh instance that opens its own socket.  Per-connection
;;       state must live on the connection, not in this variable, so that two
;;       instances can coexist in one Emacs.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-model nil t)
(require 'claude-manager-events nil t)
(require 'claude-manager-remote nil t)
(require 'claude-manager-channel nil t)

(defvar claude-manager-channel--state)
(defvar claude-manager--registry)
(defvar claude-manager-redraw-functions)
(defvar claude-manager-session-event-functions)
(defvar claude-manager-events-visible-function)
(defvar claude-manager-remote--passwords)
(defvar claude-manager-remote--password-lifetime)

(defconst claude-manager-channel-test-claude-id "0a0a0a0a-0000-4000-8000-0000000000a1"
  "Conversation id of the sessions the tests register.")

(defconst claude-manager-channel-test-root
  (expand-file-name ".." claude-manager-test-dir)
  "Root of the checkout, for child Emacs processes.")

;;; Environment

(defvar claude-manager-channel-test--clients nil
  "Clients opened by the running test, closed when it ends.")

(defvar claude-manager-channel-test--received nil
  "Events handed to `claude-manager-events-receive', newest first.")

(defun claude-manager-channel-test--close-instance ()
  "Close the channel instance bound now, if the module exists."
  (when (fboundp 'claude-manager-channel-close)
    (ignore-errors (funcall 'claude-manager-channel-close))))

(defmacro claude-manager-channel-test-with-instance (&rest body)
  "Run BODY as a fresh channel instance, closed when BODY ends."
  (declare (indent 0))
  `(let ((claude-manager-channel--state nil))
     (unwind-protect (progn ,@body)
       (claude-manager-channel-test--close-instance))))

(defmacro claude-manager-channel-test-with-channel (&rest body)
  "Run BODY with a private env, empty registry, fake clock and a fresh channel.
Events handed to `claude-manager-events-receive' are recorded."
  (declare (indent 0))
  `(claude-manager-test-with-env
     (let* ((claude-manager--registry (make-hash-table :test 'equal))
            (claude-manager-redraw-functions nil)
            (claude-manager-session-event-functions nil)
            (claude-manager-events-visible-function (lambda (_s) nil))
            (claude-manager-remote--passwords (make-hash-table :test #'equal))
            (kill-emacs-hook kill-emacs-hook)
            (claude-manager-channel-test--clients nil)
            (claude-manager-channel-test--received nil)
            (recorder (lambda (orig id event)
                        (push (cons id (plist-get event :name))
                              claude-manager-channel-test--received)
                        (funcall orig id event))))
       (advice-add 'claude-manager-events-receive :around recorder)
       (unwind-protect
           (claude-manager-test-with-clock 100.0
             (claude-manager-channel-test-with-instance
               (unwind-protect (progn ,@body)
                 (mapc #'claude-manager-channel-test-hang-up
                       claude-manager-channel-test--clients))))
         (advice-remove 'claude-manager-events-receive recorder)))))

(defun claude-manager-channel-test-received ()
  "Events received so far, oldest first, as (EMACS-ID . HOOK-NAME)."
  (reverse claude-manager-channel-test--received))

;;; Sessions

(defun claude-manager-channel-test-session (state)
  "Register and return a session in STATE."
  (claude-manager-session-register
   (make-claude-manager-session
    :id (claude-manager-uuid)
    :claude-session-id claude-manager-channel-test-claude-id
    :state state :changed-at 1.0)))

(defun claude-manager-channel-test-snapshot (session)
  "What an event can change in SESSION."
  (list (claude-manager-session-state session)
        (claude-manager-session-claude-session-id session)
        (claude-manager-session-changed-at session)))

(defun claude-manager-channel-test-event-line (session name &rest extra)
  "The line of hook event NAME for SESSION; EXTRA is more event alist entries."
  (claude-manager-test-event-line
   (claude-manager-session-id session)
   (append `((hook_event_name . ,name)
             (session_id . ,(claude-manager-session-claude-session-id session)))
           extra)))

(defun claude-manager-channel-test-wait-state (session state &optional timeout)
  "Wait, firing due fake timers, until SESSION is in STATE; non-nil if it is."
  (claude-manager-test-wait-until
   (lambda () (eq state (claude-manager-session-state session)))
   (or timeout 3)))

(defun claude-manager-channel-test-quiesce ()
  "Let the channel read and apply everything it has pending."
  (claude-manager-test-settle 0.3))

(defun claude-manager-channel-test-line-of-bytes (emacs-id claude-id total &optional multibyte)
  "A valid event line of exactly TOTAL UTF-8 bytes, newline included.
With MULTIBYTE, one text field holds two-byte characters, so the line has
fewer characters than bytes."
  (cl-flet ((build (m)
              (claude-manager-test-event-line
               emacs-id
               `((hook_event_name . "UserPromptSubmit")
                 (session_id . ,claude-id)
                 (notification_type . ,(if multibyte
                                           (make-string 2000 ?é)
                                         (make-string 4096 ?a)))
                 (reason . ,(make-string 4096 ?a))
                 (transcript_path . ,(make-string 4096 ?a))
                 (tool_name . ,(make-string m ?a))))))
    (let* ((m (+ 1 (- total (string-bytes (encode-coding-string (build 1) 'utf-8)))))
           (line (progn (unless (<= 1 m 4096) (error "Cannot pad to %d bytes" total))
                        (build m))))
      (unless (= total (string-bytes (encode-coding-string line 'utf-8)))
        (error "Line is not %d bytes" total))
      line)))

(defun claude-manager-channel-test-bytes (text)
  "TEXT as unibyte UTF-8."
  (encode-coding-string text 'utf-8))

;;; Clients

(cl-defstruct (claude-manager-channel-test-client
               (:constructor claude-manager-channel-test--make-client))
  proc (reply "") closed)

(defun claude-manager-channel-test-connect (socket)
  "Connect to the Unix SOCKET and return a client; signal if refused."
  (let* ((client (claude-manager-channel-test--make-client))
         (proc (make-network-process
                :name "cm-channel-test-client" :family 'local :service socket
                :coding 'no-conversion :noquery t
                :filter (lambda (_p text)
                          (setf (claude-manager-channel-test-client-reply client)
                                (concat (claude-manager-channel-test-client-reply client)
                                        text)))
                :sentinel (lambda (p _event)
                            (unless (process-live-p p)
                              (setf (claude-manager-channel-test-client-closed client) t))))))
    (setf (claude-manager-channel-test-client-proc client) proc)
    (push client claude-manager-channel-test--clients)
    client))

(defun claude-manager-channel-test-connect-and-pump (socket)
  "`claude-manager-channel-test-connect' then let the server accept."
  (prog1 (claude-manager-channel-test-connect socket)
    (accept-process-output nil 0.02)))

(defun claude-manager-channel-test-send (client text)
  "Send TEXT (encoded as UTF-8) on CLIENT.  Return nil if the peer is gone."
  (condition-case nil
      (progn (process-send-string (claude-manager-channel-test-client-proc client)
                                  (if (multibyte-string-p text)
                                      (encode-coding-string text 'utf-8)
                                    text))
             t)
    (error nil)))

(defun claude-manager-channel-test-hang-up (client)
  "Close CLIENT from this side."
  (let ((proc (claude-manager-channel-test-client-proc client)))
    (when (process-live-p proc) (delete-process proc))
    (setf (claude-manager-channel-test-client-closed client) t)))

(defun claude-manager-channel-test-closed-p (client)
  "Non-nil if the server closed CLIENT's connection."
  (and (claude-manager-channel-test-client-closed client) t))

(defun claude-manager-channel-test-wait-closed (client &optional timeout)
  "Wait up to TIMEOUT (default 3) real seconds for the server to close CLIENT."
  (claude-manager-test-wait-until
   (lambda () (claude-manager-channel-test-closed-p client))
   (or timeout 3)))

(defun claude-manager-channel-test-reply (client)
  "The bytes the server wrote to CLIENT, decoded as UTF-8."
  (decode-coding-string (claude-manager-channel-test-client-reply client) 'utf-8))

(defun claude-manager-channel-test-pump (secs)
  "Process I/O for SECS real seconds without firing any fake timer."
  (let ((end (+ (float-time) secs)))
    (while (< (float-time) end)
      (accept-process-output nil 0.02))))

(defun claude-manager-channel-test-request (socket text)
  "Open a connection to SOCKET, send TEXT, wait for the close.
Return (CLOSED . REPLY): CLOSED non-nil if the server closed within 3 s."
  (let ((client (claude-manager-channel-test-connect socket)))
    (claude-manager-channel-test-send client text)
    (let ((closed (claude-manager-channel-test-wait-closed client)))
      (cons closed (claude-manager-channel-test-reply client)))))

(defun claude-manager-channel-test-send-chunks (client bytes offsets)
  "Send BYTES (unibyte) on CLIENT cut at OFFSETS, letting the server read between."
  (let ((start 0))
    (dolist (end (append offsets (list (length bytes))))
      (claude-manager-channel-test-send client (substring bytes start end))
      (claude-manager-channel-test-pump 0.05)
      (setq start end))))

;;; Server-side processes

(defun claude-manager-channel-test--network-processes (socket)
  "Network processes of this Emacs whose service is the Unix SOCKET."
  (cl-remove-if-not
   (lambda (p) (and (eq (process-type p) 'network)
                    (equal (process-contact p :service) socket)))
   (process-list)))

(defun claude-manager-channel-test-listener (socket)
  "The listening process of SOCKET, or nil."
  (cl-find-if (lambda (p) (process-contact p :server))
              (claude-manager-channel-test--network-processes socket)))

(defun claude-manager-channel-test-server-connections (socket)
  "Accepted connections of the server on SOCKET (not the test clients)."
  (let ((mine (mapcar #'claude-manager-channel-test-client-proc
                      claude-manager-channel-test--clients)))
    (cl-remove-if (lambda (p) (or (memq p mine) (process-contact p :server)))
                  (claude-manager-channel-test--network-processes socket))))

(defun claude-manager-channel-test-socket-files (dir)
  "Names of the `*.sock' entries of DIR."
  (and (file-directory-p dir) (directory-files dir nil "\\.sock\\'")))

(defun claude-manager-channel-test-make-stale-socket (path)
  "Leave a Unix socket file at PATH that nobody listens on."
  (let* ((tmp (concat path ".tmp"))
         (server (make-network-process :name "cm-channel-test-stale"
                                       :family 'local :service tmp :server t
                                       :noquery t)))
    (rename-file tmp path)
    (delete-process server)
    path))

;;; Child Emacs

(defun claude-manager-channel-test--child-command (forms)
  "Command line running FORMS (a string) in a batch Emacs, under a hard timeout."
  (list "timeout" "60"
        (expand-file-name invocation-name invocation-directory)
        "-Q" "--batch"
        "-L" (directory-file-name claude-manager-channel-test-root)
        "-L" (directory-file-name claude-manager-test-dir)
        "--eval" forms))

(defun claude-manager-channel-test-run-child (forms)
  "Run FORMS in a batch Emacs and wait; return (STATUS . OUTPUT)."
  (with-temp-buffer
    (let ((status (apply #'call-process (car (claude-manager-channel-test--child-command forms))
                         nil t nil (cdr (claude-manager-channel-test--child-command forms)))))
      (cons status (buffer-string)))))

(defun claude-manager-channel-test-start-child (forms)
  "Start FORMS in a batch Emacs without waiting; return (PROCESS . OUTPUT-CELL).
OUTPUT-CELL is a one-element list whose car accumulates the output."
  (let* ((cell (list ""))
         (proc (make-process
                :name "cm-channel-test-child" :noquery t
                :command (claude-manager-channel-test--child-command forms)
                :connection-type 'pipe
                :filter (lambda (_p text) (setcar cell (concat (car cell) text))))))
    (cons proc cell)))

(defun claude-manager-channel-test-child-field (output marker)
  "The text after MARKER on its line in OUTPUT, or nil."
  (when (string-match (concat "^" (regexp-quote marker) " \\(.*\\)$") output)
    (match-string 1 output)))

(provide 'claude-manager-channel-test-helper)
;;; claude-manager-channel-test-helper.el ends here
