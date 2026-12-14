;;; claude-manager-host-claude-code.el --- Host backend on top of claude-code.el  -*- lexical-binding: t; -*-

;;; Commentary:

;; The only file that names symbols of claude-code.el.  Sessions run in an
;; eat terminal started through claude-code.el, so the user keeps its buffer
;; setup (faces, keymap, window display).

;;; Code:

(require 'cl-lib)
(require 'claude-manager-host)
(require 'claude-code)
(require 'eat)

(cl-defstruct (claude-manager-host-claude-code
               (:constructor claude-manager-host-claude-code-create))
  "Backend that launches PROGRAM through claude-code.el."
  (program "claude"))

(cl-defstruct (claude-manager-host-claude-code-handle
               (:constructor claude-manager-host-claude-code-handle--create))
  process exited exit-code on-exit-fns)

(defun claude-manager-host-claude-code--finish (handle)
  "Mark HANDLE exited and run its on-exit functions once."
  (unless (claude-manager-host-claude-code-handle-exited handle)
    (setf (claude-manager-host-claude-code-handle-exited handle) t)
    (let ((fns (nreverse (claude-manager-host-claude-code-handle-on-exit-fns handle))))
      (setf (claude-manager-host-claude-code-handle-on-exit-fns handle) nil)
      (dolist (fn fns) (funcall fn handle)))))

(cl-defmethod claude-manager-host-start
  ((backend claude-manager-host-claude-code) id dir args)
  (let* ((dir (file-name-as-directory dir))
         (default-directory dir)
         (locale-coding-system 'utf-8-unix)
         (claude-code-program (claude-manager-host-claude-code-program backend))
         (claude-code-program-switches nil)
         (claude-code-terminal-backend 'eat)
         (claude-code--auto-mode-enabled nil)
         (handle (claude-manager-host-claude-code-handle--create))
         ;; Hooked as soon as the process exists: a process that dies at once
         ;; may finish before `claude-code--start' returns.
         (eat-exec-hook
          (cons (lambda (proc)
                  (setf (claude-manager-host-claude-code-handle-process handle) proc)
                  (add-function :after (process-sentinel proc)
                                (lambda (p _event)
                                  (unless (process-live-p p)
                                    (setf (claude-manager-host-claude-code-handle-exit-code handle)
                                          (process-exit-status p))
                                    (claude-manager-host-claude-code--finish handle)))))
                eat-exec-hook)))
    ;; The Emacs id is the instance name, so two sessions in one directory get
    ;; distinct buffers and claude-code.el never prompts.
    (cl-letf (((symbol-function 'claude-code--directory) (lambda () dir))
              ((symbol-function 'claude-code--prompt-for-instance-name)
               (lambda (&rest _) id)))
      (claude-code--start nil args))
    handle))

(cl-defmethod claude-manager-host-buffer
  ((h claude-manager-host-claude-code-handle))
  (let ((p (claude-manager-host-claude-code-handle-process h)))
    (and (process-live-p p)
         (buffer-live-p (process-buffer p))
         (process-buffer p))))

(cl-defmethod claude-manager-host-live-p
  ((h claude-manager-host-claude-code-handle))
  (and (process-live-p (claude-manager-host-claude-code-handle-process h)) t))

(cl-defmethod claude-manager-host-kill
  ((h claude-manager-host-claude-code-handle))
  (when-let* ((buf (claude-manager-host-buffer h)))
    (ignore-errors (claude-code--kill-buffer buf))))

(cl-defmethod claude-manager-host-on-exit
  ((h claude-manager-host-claude-code-handle) fn)
  (if (claude-manager-host-claude-code-handle-exited h)
      (funcall fn h)
    ;; The sentinel still fires for a process that already died.
    (push fn (claude-manager-host-claude-code-handle-on-exit-fns h))))

(cl-defmethod claude-manager-host-exit-status
  ((h claude-manager-host-claude-code-handle))
  (claude-manager-host-claude-code-handle-exit-code h))

(defvar claude-manager-default-backend-function)
(setq claude-manager-default-backend-function
      #'claude-manager-host-claude-code-create)

(provide 'claude-manager-host-claude-code)
;;; claude-manager-host-claude-code.el ends here
