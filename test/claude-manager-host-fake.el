;;; claude-manager-host-fake.el --- Fake host backend for tests  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Spawns a real subprocess (test/bin/fake-claude) instead of `claude'.  It
;; records its cwd and argv and then waits until told to exit.  Test
;; infrastructure only.

;;; Code:

(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-host-contract)

(cl-defstruct (claude-manager-host-fake
               (:constructor claude-manager-host-fake-create))
  "Fake backend.")

(cl-defstruct (claude-manager-host-fake-handle
               (:constructor claude-manager-host-fake-handle--create))
  id process record-dir exited exit-code on-exit-fns title-fns)

(defun claude-manager-host-fake--finish (handle)
  "Mark HANDLE exited and run its on-exit functions once."
  (unless (claude-manager-host-fake-handle-exited handle)
    (setf (claude-manager-host-fake-handle-exited handle) t)
    (let ((fns (nreverse (claude-manager-host-fake-handle-on-exit-fns handle))))
      (setf (claude-manager-host-fake-handle-on-exit-fns handle) nil)
      (dolist (fn fns) (funcall fn handle)))))

(defun claude-manager-host-fake--spawn (id dir args immediate)
  "Spawn the fake process; IMMEDIATE is an exit code string or nil."
  (let* ((rec (claude-manager-test-register-cleanup
               (make-temp-file "/tmp/cm-fake-" t)))
         (handle (claude-manager-host-fake-handle--create :id id :record-dir rec))
         (default-directory (file-name-as-directory dir))
         (locale-coding-system 'utf-8-unix)
         (process-environment
          (if immediate
              (cons (concat "FAKE_CLAUDE_IMMEDIATE=" immediate) process-environment)
            process-environment))
         (buf (generate-new-buffer (format " *fake-claude %s*" id)))
         (proc (make-process
                :name (format "fake-claude-%s" id)
                :buffer buf
                :command (append (list (expand-file-name
                                        "fake-claude" claude-manager-test-bin-dir)
                                       rec)
                                 args)
                :connection-type 'pty
                :noquery t
                :sentinel
                (lambda (p _event)
                  (unless (process-live-p p)
                    (setf (claude-manager-host-fake-handle-exit-code handle)
                          (process-exit-status p))
                    (claude-manager-host-fake--finish handle)
                    (when (buffer-live-p (process-buffer p))
                      (kill-buffer (process-buffer p))))))))
    (setf (claude-manager-host-fake-handle-process handle) proc)
    handle))

(cl-defmethod claude-manager-host-start ((_b claude-manager-host-fake) id dir args)
  (claude-manager-host-fake--spawn id dir args nil))

(cl-defmethod claude-manager-host-buffer ((h claude-manager-host-fake-handle))
  (let ((p (claude-manager-host-fake-handle-process h)))
    (and (process-live-p p)
         (buffer-live-p (process-buffer p))
         (process-buffer p))))

(cl-defmethod claude-manager-host-live-p ((h claude-manager-host-fake-handle))
  (and (process-live-p (claude-manager-host-fake-handle-process h)) t))

(cl-defmethod claude-manager-host-kill ((h claude-manager-host-fake-handle))
  (ignore-errors
    (let ((p (claude-manager-host-fake-handle-process h)))
      (when (process-live-p p) (delete-process p)))))

(cl-defmethod claude-manager-host-on-exit ((h claude-manager-host-fake-handle) fn)
  (if (and (claude-manager-host-fake-handle-exited h))
      (funcall fn h)
    (push fn (claude-manager-host-fake-handle-on-exit-fns h))
    ;; The process may have died without our sentinel having run yet; the
    ;; sentinel will still fire, so nothing else to do.
    ))

(cl-defmethod claude-manager-host-exit-status ((h claude-manager-host-fake-handle))
  (claude-manager-host-fake-handle-exit-code h))

;;; Titles

(cl-defmethod claude-manager-host-on-title
  ((h claude-manager-host-fake-handle) fn)
  (setf (claude-manager-host-fake-handle-title-fns h)
        (append (claude-manager-host-fake-handle-title-fns h) (list fn))))

(defun claude-manager-host-fake-emit-title (handle title)
  "Make HANDLE's terminal report TITLE: call its on-title functions, in order.
Synchronous, like a terminal that sets its title while Emacs reads output.
The functions stay registered after the process ended, so a test can emit
through a stale handle."
  (dolist (fn (copy-sequence (claude-manager-host-fake-handle-title-fns handle)))
    (funcall fn title)))

;;; Contract support

(cl-defmethod claude-manager-host-contract-emit-title
  ((_b claude-manager-host-fake) (h claude-manager-host-fake-handle) title)
  (claude-manager-host-fake-emit-title h title))

(cl-defmethod claude-manager-host-contract-start-exiting
  ((_b claude-manager-host-fake) id dir args)
  (claude-manager-host-fake--spawn id dir args "0"))

(cl-defmethod claude-manager-host-contract-finish
  ((_b claude-manager-host-fake) (h claude-manager-host-fake-handle) code)
  (let* ((rec (claude-manager-host-fake-handle-record-dir h))
         (tmp (expand-file-name "exit.tmp" rec)))
    (with-temp-file tmp (insert (number-to-string code)))
    (rename-file tmp (expand-file-name "exit" rec) t)))

(cl-defmethod claude-manager-host-contract-recorded
  ((_b claude-manager-host-fake) (h claude-manager-host-fake-handle))
  (let* ((rec (claude-manager-host-fake-handle-record-dir h))
         (cwd (expand-file-name "cwd" rec))
         (argsf (expand-file-name "args" rec)))
    (when (claude-manager-test-wait-until
           (lambda () (and (file-exists-p cwd) (file-exists-p argsf))))
      (list :cwd (string-trim-right
                  (with-temp-buffer
                    (insert-file-contents cwd) (buffer-string)))
            :args (with-temp-buffer
                    (insert-file-contents-literally argsf)
                    (mapcar (lambda (l)
                              (decode-coding-string
                               (base64-decode-string l) 'utf-8))
                            (split-string (buffer-string) "\n" t)))))))

(provide 'claude-manager-host-fake)
;;; claude-manager-host-fake.el ends here
