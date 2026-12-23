;;; claude-manager-host-eat.el --- Host backend on top of eat  -*- lexical-binding: t; -*-

;;; Commentary:

;; Sessions run in a buffer of their own, in `eat-mode', started with
;; `eat-exec'.  The only file that names symbols of eat.  The buffer is named
;; `*claude-manager:<label or directory name>*'.

;;; Code:

(require 'cl-lib)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'eat)

(cl-defstruct (claude-manager-host-eat
               (:constructor claude-manager-host-eat-create))
  "Backend that runs PROGRAM in an eat terminal.
LABEL, when non-nil, names the buffer instead of the session directory."
  (program "claude")
  (label nil))

(cl-defstruct (claude-manager-host-eat-handle
               (:constructor claude-manager-host-eat-handle--create))
  process buffer exited exit-code on-exit-fns title-fns)

(defun claude-manager-host-eat--finish (handle)
  "Mark HANDLE exited and run its on-exit functions once."
  (unless (claude-manager-host-eat-handle-exited handle)
    (setf (claude-manager-host-eat-handle-exited handle) t)
    (let ((fns (nreverse (claude-manager-host-eat-handle-on-exit-fns handle))))
      (setf (claude-manager-host-eat-handle-on-exit-fns handle) nil)
      (dolist (fn fns) (funcall fn handle)))))

;;; Keys

(defun claude-manager-host-eat-send-newline ()
  "Send ESC RET to the program: a newline in the input of Claude Code."
  (interactive)
  (eat-term-send-string eat-terminal "\e\r"))

(defun claude-manager-host-eat-send-escape ()
  "Send ESC to the program."
  (interactive)
  (eat-term-send-string eat-terminal "\e"))

(defvar claude-manager-host-eat-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map eat-semi-char-mode-map)
    (define-key map [S-return] #'claude-manager-host-eat-send-newline)
    (define-key map [?\C-g] #'claude-manager-host-eat-send-escape)
    map)
  "Keys of a session buffer; the keymap of eat's semi-char mode is the parent.")

(defun claude-manager-host-eat--install-keys ()
  "Make the keys of a session win over those of eat's semi-char mode.
The map of `eat--semi-char-mode' outranks the local map, so a buffer-local
entry in `minor-mode-overriding-map-alist' puts our keymap in its place."
  (setq-local minor-mode-overriding-map-alist
              (cons (cons 'eat--semi-char-mode claude-manager-host-eat-mode-map)
                    (assq-delete-all 'eat--semi-char-mode
                                     (copy-sequence
                                      minor-mode-overriding-map-alist)))))

;;; Size

(defun claude-manager-host-eat--sync-size ()
  "Make the size of the process of the current buffer that of eat's terminal."
  (when-let* ((proc (get-buffer-process (current-buffer)))
              ((process-live-p proc))
              ((bound-and-true-p eat-terminal)))
    (let ((size (eat-term-size eat-terminal)))
      (set-process-window-size proc (cdr size) (car size)))))

(defun claude-manager-host-eat--on-window-change (window-or-frame)
  "Sync the process size when a window shows the session buffer.
WINDOW-OR-FRAME is the argument of `window-buffer-change-functions'."
  (when (and (windowp window-or-frame)
             (window-live-p window-or-frame))
    (with-current-buffer (window-buffer window-or-frame)
      (when (derived-mode-p 'eat-mode)
        (claude-manager-host-eat--sync-size)))))

(defconst claude-manager-host-eat--resync-delays '(0.3 2)
  "Seconds after the start at which the process size is synced again.")

(defun claude-manager-host-eat--resync-later (buf)
  "Sync the size of the process of BUF after the wrapper of eat has run.
The wrapper runs `stty rows 24 columns 80' just before the program starts,
which overrides a size set before that.  There is no event for the end of the
wrapper, so the size is synced from timers, which never block Emacs."
  (dolist (delay claude-manager-host-eat--resync-delays)
    (claude-manager-run-at delay
                           (lambda ()
                             (when (buffer-live-p buf)
                               (with-current-buffer buf
                                 (claude-manager-host-eat--sync-size)))))))

;;; Output

;; eat 0.9.4 reads the only parameter of CUP and HVP (ESC[nH, ESC[nf) as the
;; column, not the row.  Spelling out the column works around it; both forms
;; mean the same, so the rewrite is harmless once eat is fixed, and can then
;; be removed.

(defun claude-manager-host-eat--row-only-rewriter ()
  "Return a `:filter-args' function for the process filter of one session.
It adds column 1 to the cursor moves that carry only the row.  The start of
a sequence cut at the end of a read is held until the next one."
  (let ((held ""))
    (lambda (args)
      (pcase-let* ((`(,proc ,output) args)
                   (case-fold-search nil) ; CSI n h and n F are not moves
                   (text (concat held output))
                   (end (or (string-match "\e\\(?:\\[[0-9]*\\)?\\'" text)
                            (length text))))
        (setq held (substring text end))
        (list proc (replace-regexp-in-string
                    "\e\\[\\([0-9]+\\)\\([Hf]\\)" "\e[\\1;1\\2"
                    (substring text 0 end) t))))))

;;; Backend

(defun claude-manager-host-eat--buffer-name (backend dir)
  "Return the base buffer name of a session of BACKEND in DIR."
  (format "*claude-manager:%s*"
          (or (claude-manager-host-eat-label backend)
              (file-name-nondirectory (directory-file-name dir)))))

(cl-defmethod claude-manager-host-start
  ((backend claude-manager-host-eat) _id dir args)
  (let* ((dir (file-name-as-directory dir))
         (default-directory dir)
         (locale-coding-system 'utf-8-unix)
         (process-adaptive-read-buffering nil)
         (handle (claude-manager-host-eat-handle--create))
         (buf (generate-new-buffer
               (generate-new-buffer-name
                (claude-manager-host-eat--buffer-name backend dir))))
         ;; Hooked as soon as the process exists: a process that dies at once
         ;; may finish before `eat-exec' returns.
         (eat-exec-hook
          (cons (lambda (proc)
                  (setf (claude-manager-host-eat-handle-process handle) proc)
                  (when-let* ((term (with-current-buffer (process-buffer proc)
                                      (bound-and-true-p eat-terminal))))
                    (setf (eat-term-parameter term 'set-title-function)
                          (lambda (_term title)
                            (dolist (fn (claude-manager-host-eat-handle-title-fns
                                         handle))
                              (funcall fn title)))))
                  (add-function :filter-args (process-filter proc)
                                (claude-manager-host-eat--row-only-rewriter))
                  (add-function :after (process-sentinel proc)
                                (lambda (p _event)
                                  (unless (process-live-p p)
                                    (setf (claude-manager-host-eat-handle-exit-code handle)
                                          (process-exit-status p))
                                    (claude-manager-host-eat--finish handle))))
                  (claude-manager-host-eat--resync-later (process-buffer proc)))
                eat-exec-hook)))
    (setf (claude-manager-host-eat-handle-buffer handle) buf)
    (condition-case err
        (with-current-buffer buf
          (eat-mode)
          (setq-local eat-term-name "xterm-256color")
          (setq-local eat-term-scrollback-size nil)
          (setq-local eat-enable-directory-tracking nil)
          (setq-local eat-enable-shell-command-history nil)
          (setq-local eat-enable-shell-prompt-annotation nil)
          ;; Emacs redisplays after every read anyway, so eat's queue only adds
          ;; a second redisplay; and eat schedules the annotation timer even with
          ;; annotations off.  On PGTK each redisplay repaints the whole frame.
          (setq-local eat-minimum-latency 0)
          (setq-local eat-maximum-latency 0)
          (setq-local eat-shell-prompt-annotation-correction-delay 3600)
          (add-hook 'window-buffer-change-functions
                    #'claude-manager-host-eat--on-window-change nil t)
          ;; A session is in the foreground: with the CLAUDE_JOB_DIR of an
          ;; Emacs opened from a background one, the hook would drop its events.
          ;; A name without "=" removes the variable from the child only.
          (let ((process-environment
                 (cons "CLAUDE_JOB_DIR" process-environment)))
            (eat-exec buf (buffer-name buf)
                      (claude-manager-host-eat-program backend) nil args))
          (claude-manager-host-eat--install-keys))
      ;; A failed start leaves no orphan buffer behind.
      (error (let ((kill-buffer-query-functions nil)) (kill-buffer buf))
             (signal (car err) (cdr err))))
    handle))

(cl-defmethod claude-manager-host-buffer
  ((h claude-manager-host-eat-handle))
  (let ((p (claude-manager-host-eat-handle-process h)))
    (and (process-live-p p)
         (buffer-live-p (process-buffer p))
         (process-buffer p))))

(cl-defmethod claude-manager-host-live-p
  ((h claude-manager-host-eat-handle))
  (and (process-live-p (claude-manager-host-eat-handle-process h)) t))

(cl-defmethod claude-manager-host-kill
  ((h claude-manager-host-eat-handle))
  (let ((buf (claude-manager-host-eat-handle-buffer h)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (ignore-errors (eat-kill-process)))
      (let ((kill-buffer-query-functions nil))
        (ignore-errors (kill-buffer buf))))))

(cl-defmethod claude-manager-host-on-exit
  ((h claude-manager-host-eat-handle) fn)
  (if (claude-manager-host-eat-handle-exited h)
      (funcall fn h)
    ;; The sentinel still fires for a process that already died.
    (push fn (claude-manager-host-eat-handle-on-exit-fns h))))

(cl-defmethod claude-manager-host-on-title
  ((h claude-manager-host-eat-handle) fn)
  (setf (claude-manager-host-eat-handle-title-fns h)
        (append (claude-manager-host-eat-handle-title-fns h) (list fn))))

(cl-defmethod claude-manager-host-exit-status
  ((h claude-manager-host-eat-handle))
  (claude-manager-host-eat-handle-exit-code h))

(defvar claude-manager-default-backend-function)
(setq claude-manager-default-backend-function
      #'claude-manager-host-eat-create)

(provide 'claude-manager-host-eat)
;;; claude-manager-host-eat.el ends here
