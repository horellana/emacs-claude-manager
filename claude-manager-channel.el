;;; claude-manager-channel.el --- Private event channel  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The channel is a Unix socket server inside Emacs (design D1, D4, D5).  Hook
;; scripts and the remote launch script send ONE JSON line per connection;
;; `claude-manager-events-decode' validates it and nothing is ever evaluated.
;; An `event' is applied by a 0 s timer and gets no reply; a `password' gets
;; one JSON line back.  The socket lives in a private 0700 directory under a
;; random name, so every Emacs has its own; it is opened by the first
;; `claude-manager-channel-ensure', never by loading the package.
;;
;; All mutable state of one instance is in `claude-manager-channel--state';
;; per-connection state lives on the connection, so filters never read it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-model)
(require 'claude-manager-events)
(require 'claude-manager-remote)

(defconst claude-manager-channel--max-line 16384
  "Most bytes of one message, its newline included.")

(defconst claude-manager-channel--deadline 5
  "Seconds a connection has to send its line.")

(defconst claude-manager-channel--max-connections 32
  "Most connections open at once.")

(cl-defstruct (claude-manager-channel--inst
               (:constructor claude-manager-channel--make-inst))
  listener socket connections)

(defvar claude-manager-channel--state nil
  "The `claude-manager-channel--inst' of this Emacs, nil until opened.")

(defun claude-manager-channel-directory ()
  "Return the directory of the channel sockets; it is not created here."
  (let ((runtime (getenv "XDG_RUNTIME_DIR")))
    (if (and runtime (not (string-empty-p runtime)))
        (expand-file-name "claude-manager" runtime)
      (format "/tmp/claude-manager-%d" (user-uid)))))

(defun claude-manager-channel-socket ()
  "Return the path of the open socket, or nil when the channel is closed."
  (let ((inst claude-manager-channel--state))
    (and inst (claude-manager-channel--inst-socket inst))))

;;; Connections

(defun claude-manager-channel--close-connection (proc)
  "Close the connection PROC and cancel its deadline."
  (claude-manager-cancel-timer (process-get proc 'claude-manager-deadline))
  (process-put proc 'claude-manager-deadline nil)
  (process-put proc 'claude-manager-done t)
  (when (process-live-p proc) (delete-process proc)))

(defun claude-manager-channel--reply (proc password)
  "Write the JSON line carrying PASSWORD (a string or nil) to PROC."
  (let ((json (json-serialize (list :password (or password :null)))))
    (process-send-string
     proc (concat (if (multibyte-string-p json)
                      (encode-coding-string json 'utf-8)
                    json)
                  "\n"))))

(defun claude-manager-channel--handle (proc line)
  "Decode LINE, the message received on PROC, and act on it."
  (let ((msg (claude-manager-events-decode
              (decode-coding-string line 'utf-8))))
    (pcase (plist-get msg :op)
      ('event
       (claude-manager-run-at 0 #'claude-manager-events-receive
                              (plist-get msg :emacs-id)
                              (plist-get msg :event)))
      ('password
       (claude-manager-channel--reply
        proc (claude-manager-remote-take-password (plist-get msg :nonce)))))))

(defun claude-manager-channel--filter (proc text)
  "Accumulate TEXT from PROC; at the first newline handle the line and close."
  (unless (process-get proc 'claude-manager-done)
    (condition-case nil
        (let* ((data (concat (process-get proc 'claude-manager-data) text))
               (nl (string-search "\n" data)))
          (cond
           ((and nl (<= (1+ nl) claude-manager-channel--max-line))
            (process-put proc 'claude-manager-done t)
            (unwind-protect
                (claude-manager-channel--handle proc (substring data 0 (1+ nl)))
              (claude-manager-channel--close-connection proc)))
           ((>= (length data) claude-manager-channel--max-line)
            (claude-manager-channel--close-connection proc))
           (t (process-put proc 'claude-manager-data data))))
      (error (ignore-errors (claude-manager-channel--close-connection proc))))))

(defun claude-manager-channel--accept (inst proc)
  "Register the new connection PROC of INST, or close it if INST is full."
  (set-process-query-on-exit-flag proc nil)
  (setf (claude-manager-channel--inst-connections inst)
        (cl-remove-if-not #'process-live-p
                          (claude-manager-channel--inst-connections inst)))
  (if (>= (length (claude-manager-channel--inst-connections inst))
          claude-manager-channel--max-connections)
      (claude-manager-channel--close-connection proc)
    (push proc (claude-manager-channel--inst-connections inst))
    (process-put proc 'claude-manager-deadline
                 (claude-manager-run-at
                  claude-manager-channel--deadline
                  #'claude-manager-channel--close-connection proc))))

(defun claude-manager-channel--sentinel (proc _event)
  "Release the resources of PROC when its connection ends."
  (unless (process-live-p proc)
    (ignore-errors (claude-manager-channel--close-connection proc))))

;;; Directory and socket files

(defun claude-manager-channel--check-directory (dir)
  "Signal a `user-error' naming DIR unless it is private and ours."
  (let* ((attrs (file-attributes dir 'integer))
         (modes (and attrs (file-attribute-modes attrs))))
    (unless (and attrs
                 (eq (file-attribute-type attrs) t)
                 (eql (file-attribute-user-id attrs) (user-uid))
                 (string= (substring modes 4) "------"))
      (user-error "Channel directory %s must be a real directory of this user with mode 0700"
                  dir))))

(defun claude-manager-channel--prepare-directory ()
  "Create the channel directory if needed, verify it and return it."
  (let ((dir (directory-file-name (claude-manager-channel-directory))))
    (unless (file-exists-p dir)
      (with-file-modes #o700
        (make-directory dir t))
      (set-file-modes dir #o700))
    (claude-manager-channel--check-directory dir)
    dir))

(defun claude-manager-channel--socket-p (path)
  "Return non-nil if PATH is a socket file."
  (let ((modes (file-attribute-modes (file-attributes path))))
    (and modes (eq ?s (aref modes 0)))))

(defconst claude-manager-channel--probe-lifetime 3
  "Seconds a sweep probe may stay pending before it is closed.")

(defun claude-manager-channel--probe (file)
  "Probe the socket FILE without waiting; delete it only if it refuses.
Any other outcome keeps the file: an accepted connection, a full backlog
\(EAGAIN) or an error we do not know.  The probe is closed as soon as it has
an outcome, or after `claude-manager-channel--probe-lifetime' seconds."
  (let ((timer nil))
    (cl-labels
        ((settle (proc)
           ;; A failed connect keeps its error in the exit status; a refusal
           ;; is the only outcome that deletes the file.
           (unless (eq (process-status proc) 'connect)
             (claude-manager-cancel-timer timer)
             (when (and (eq (process-status proc) 'failed)
                        (member "Connection refused"
                                (ensure-list (process-exit-status proc)))
                        (not (equal file (claude-manager-channel-socket))))
               (ignore-errors (delete-file file)))
             (when (process-live-p proc) (delete-process proc))
             t)))
      (condition-case nil
          ;; The error text of a local socket is stored by the connect itself,
          ;; translated; the C locale keeps the one `settle' compares with.
          (let ((probe (let ((system-messages-locale "C"))
                         (make-network-process
                          :name "cm-channel-probe" :family 'local :service file
                          :nowait t :noquery t
                          :sentinel (lambda (proc _event) (settle proc))))))
            (unless (settle probe)
              (setq timer (claude-manager-run-at
                           claude-manager-channel--probe-lifetime
                           (lambda () (when (process-live-p probe)
                                        (delete-process probe)))))))
        (error nil)))))

(defun claude-manager-channel--sweep (dir)
  "Probe the socket files of DIR and delete those that refuse connections.
Return at once: the probes finish later, from their sentinels."
  (dolist (file (directory-files dir t "\\`[0-9a-f]\\{16\\}\\.sock\\'"))
    (when (claude-manager-channel--socket-p file)
      (claude-manager-channel--probe file))))

(defun claude-manager-channel--random-name ()
  "Return a random socket file name."
  (format "%08x%08x.sock" (random #x100000000) (random #x100000000)))

(defun claude-manager-channel--open (inst dir)
  "Start listening for INST on a new random socket in DIR."
  (let ((socket (let (path)
                  (while (or (null path) (file-exists-p path))
                    (setq path (expand-file-name
                                (claude-manager-channel--random-name) dir)))
                  path)))
    (setf (claude-manager-channel--inst-listener inst)
          (with-file-modes #o600
            (make-network-process
             ;; Not `claude-manager-*': that prefix names helper programs.
             :name "cm-event-channel" :family 'local :service socket
             :server t :noquery t :coding 'binary
             :filter #'claude-manager-channel--filter
             :sentinel #'claude-manager-channel--sentinel
             :log (lambda (_server client _msg)
                    (claude-manager-channel--accept inst client)))))
    (set-file-modes socket #o600)
    (setf (claude-manager-channel--inst-socket inst) socket)))

;;; Entry points

(defun claude-manager-channel-close ()
  "Close the channel of this instance and delete its socket file."
  (let ((inst claude-manager-channel--state))
    (when inst
      (mapc #'claude-manager-channel--close-connection
            (claude-manager-channel--inst-connections inst))
      (when (processp (claude-manager-channel--inst-listener inst))
        (delete-process (claude-manager-channel--inst-listener inst)))
      (let ((socket (claude-manager-channel--inst-socket inst)))
        (when (and socket (file-exists-p socket))
          (ignore-errors (delete-file socket))))
      (setq claude-manager-channel--state nil))))

(defun claude-manager-channel-ensure ()
  "Open the channel if needed and return the path of its socket.
Signal a `user-error' naming the directory if it is not private to this user.
A closed listener or a vanished socket file is replaced by a new socket."
  (let ((dir (claude-manager-channel--prepare-directory))
        (inst claude-manager-channel--state))
    (unless (and inst
                 (process-live-p (claude-manager-channel--inst-listener inst))
                 (file-exists-p (claude-manager-channel--inst-socket inst)))
      (claude-manager-channel-close)
      (claude-manager-channel--sweep dir)
      (setq inst (claude-manager-channel--make-inst)
            claude-manager-channel--state inst)
      (claude-manager-channel--open inst dir)
      (add-hook 'kill-emacs-hook #'claude-manager-channel-close))
    (claude-manager-channel--inst-socket inst)))

(provide 'claude-manager-channel)
;;; claude-manager-channel.el ends here
