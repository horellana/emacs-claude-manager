;;; claude-manager-host-eat.el --- Host backend on top of eat  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Sessions run in a buffer of their own, in `eat-mode', started with
;; `eat-exec'.  The only file that names symbols of eat.  The buffer is named
;; `*claude-manager:<label or directory name>*'.  While the user does not
;; interact with a session, its output is drawn in groups, see
;; `claude-manager-idle-output-interval'.  A secret asked for by a prompt of
;; the program is typed once, see `claude-manager-host-answer-prompt'.  A
;; restart takes over the buffer of the previous run, without its content.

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

(defcustom claude-manager-idle-output-interval 0.2
  "Seconds that the output of an idle session may wait to be drawn.
A session is idle a second after the last input sent to it.  nil, 0 or a
value that is not a number draw every read at once.  It applies to the
sessions already open."
  :type '(choice (number :tag "Seconds")
                 (const :tag "Do not batch" nil))
  :group 'claude-manager)

(cl-defstruct (claude-manager-host-eat-handle
               (:constructor claude-manager-host-eat-handle--create))
  process buffer exited exit-code on-exit-fns title-fns
  last-input resync-timers answer kill-hook)

(cl-defstruct (claude-manager-host-eat-answer
               (:constructor claude-manager-host-eat-answer--create))
  "TEXT to type when the output matches REGEXP, until TIMER fires.
SEEN is the end of the output read since it was asked for."
  regexp text timer (seen ""))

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

;;; Size and position

(defun claude-manager-host-eat--sync-size ()
  "Make the size of the process of the current buffer that of eat's terminal."
  (when-let* ((proc (get-buffer-process (current-buffer)))
              ((process-live-p proc))
              ((bound-and-true-p eat-terminal)))
    (let ((size (eat-term-size eat-terminal)))
      (set-process-window-size proc (cdr size) (car size)))))

(defvar-local claude-manager-host-eat--seen-windows nil
  "Windows that have shown this buffer since its restart, as keys of a table.
nil in a buffer that was not restarted.")

(defun claude-manager-host-eat--windows-showing (buf)
  "Return the windows that show BUF now, as keys of a table."
  ;; Weak, so a deleted window lives only while a configuration holds it.
  (let ((table (make-hash-table :test #'eq :weakness 'key)))
    (dolist (window (get-buffer-window-list buf 'nomini t) table)
      (puthash window t table))))

(defun claude-manager-host-eat--on-window-change (window-or-frame)
  "Sync the process size when a window shows the session buffer.
Erasing the buffer on a restart left remembered positions at its beginning,
so a window that first shows it there afterwards is moved to the cursor.
WINDOW-OR-FRAME is the argument of `window-buffer-change-functions'."
  (when (and (windowp window-or-frame)
             (window-live-p window-or-frame))
    (with-current-buffer (window-buffer window-or-frame)
      (when (derived-mode-p 'eat-mode)
        (claude-manager-host-eat--sync-size)
        (when (and claude-manager-host-eat--seen-windows
                   (not (gethash window-or-frame
                                 claude-manager-host-eat--seen-windows)))
          (puthash window-or-frame t claude-manager-host-eat--seen-windows)
          (when (= (window-point window-or-frame) (point-min))
            (set-window-point window-or-frame
                              (if eat-terminal
                                  (eat-term-display-cursor eat-terminal)
                                (point-max)))))))))

(defconst claude-manager-host-eat--resync-delays '(0.3 2)
  "Seconds after the start at which the process size is synced again.")

(defun claude-manager-host-eat--resync-later (buf)
  "Sync the size of the process of BUF after the wrapper of eat has run.
The wrapper runs `stty rows 24 columns 80' just before the program starts,
which overrides a size set before that.  There is no event for the end of the
wrapper, so the size is synced from timers, which never block Emacs.
Return the timers."
  (mapcar (lambda (delay)
            (claude-manager-run-at delay
                                   (lambda ()
                                     (when (buffer-live-p buf)
                                       (with-current-buffer buf
                                         (claude-manager-host-eat--sync-size))))))
          claude-manager-host-eat--resync-delays))

;;; Output

;; eat 0.9.4 reads the only parameter of CUP and HVP (ESC[nH, ESC[nf) as the
;; column, not the row.  Spelling out the column works around it; both forms
;; mean the same, so the rewrite is harmless once eat is fixed, and can then
;; be removed.

;; Emacs redisplays after every read.  That costs little unless the buffer
;; changed, and on PGTK it then repaints the whole frame.  So while nobody
;; types, eat keeps the output and draws it once per interval.  It reads its
;; latencies on every call of its filter, so they are chosen before each one.

(defconst claude-manager-host-eat--input-window 1
  "Seconds after an input during which output is drawn at once.")

;; The queries that eat 0.9.4 answers: device attributes and status, graphics
;; attributes, colours and clipboard.  An answer cannot wait, and one still
;; pending when the process ends would be sent to a dead process.
(defconst claude-manager-host-eat--query-regexp
  (concat "\e\\(?:\\[\\(?:>?0*c\\|0*[56]n\\|\\?[0-9;]*S\\)"
          "\\|\\]\\(?:1[01]\\|52;[^;\a\e]*\\);\\?\\(?:\a\\|\e\\\\\\)\\)"))

(defconst claude-manager-host-eat--query-tail 32
  "Characters kept of a read to recognise a query cut at its end.")

(defun claude-manager-host-eat--set-latencies (handle buf query)
  "Set eat's latencies in BUF, the buffer of HANDLE, for the read at hand.
QUERY non-nil means the read completes a terminal query."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (let* ((last (claude-manager-host-eat-handle-last-input handle))
             (latency
              (if (or query
                      (and last (< (- (claude-manager-now) last)
                                   claude-manager-host-eat--input-window)))
                  0
                (if (numberp claude-manager-idle-output-interval)
                    claude-manager-idle-output-interval
                  0))))
        (setq-local eat-minimum-latency latency)
        (setq-local eat-maximum-latency latency)))))

(defun claude-manager-host-eat--note-input (handle term)
  "Note in HANDLE the time of each input that TERM sends to its program.
Any input, also a reply of the terminal itself, drops a pending answer: the
user is answering, or a program other than the expected one is running."
  (let ((send (eat-term-parameter term 'input-function)))
    (setf (eat-term-parameter term 'input-function)
          (lambda (terminal input)
            ;; Before sending: eat reads output while it sends.
            (setf (claude-manager-host-eat-handle-last-input handle)
                  (claude-manager-now))
            (claude-manager-host-eat--drop-answer handle)
            (funcall send terminal input)))))

(defun claude-manager-host-eat--row-only-rewriter (handle)
  "Return a `:filter-args' function for the process filter of HANDLE.
It adds column 1 to the cursor moves that carry only the row.  The start of
a sequence cut at the end of a read is held until the next one.  It also
sets how long eat may wait to draw what is read."
  (let ((held "")
        (tail ""))
    (lambda (args)
      (pcase-let* ((`(,proc ,output) args)
                   (case-fold-search nil) ; CSI n h and n F are not moves
                   (text (concat held output))
                   (end (or (string-match "\e\\(?:\\[[0-9]*\\)?\\'" text)
                            (length text)))
                   (ready (substring text 0 end))
                   (seen (concat tail ready))
                   (from 0)
                   (query nil))
        (setq held (substring text end))
        (while (string-match claude-manager-host-eat--query-regexp seen from)
          (setq from (match-end 0)
                query t))
        ;; Never keep a query already seen, or it would match again.
        (setq tail (substring seen (max from (- (length seen)
                                                claude-manager-host-eat--query-tail))))
        (claude-manager-host-eat--set-latencies handle (process-buffer proc) query)
        (list proc (replace-regexp-in-string
                    "\e\\[\\([0-9]+\\)\\([Hf]\\)" "\e[\\1;1\\2"
                    ready t))))))

;;; Answering a prompt

(defconst claude-manager-host-eat--prompt-tail 1024
  "Characters kept of the output to recognise a prompt cut between reads.")

(defun claude-manager-host-eat--drop-answer (handle)
  "Forget what HANDLE was to type, if anything, and wipe it."
  (when-let* ((answer (claude-manager-host-eat-handle-answer handle)))
    (setf (claude-manager-host-eat-handle-answer handle) nil)
    (claude-manager-cancel-timer (claude-manager-host-eat-answer-timer answer))
    (clear-string (claude-manager-host-eat-answer-text answer))))

(defun claude-manager-host-eat--answer-prompt (handle proc output)
  "Type the pending answer of HANDLE into PROC if OUTPUT completes its prompt."
  (when-let* ((answer (claude-manager-host-eat-handle-answer handle)))
    (let ((seen (concat (claude-manager-host-eat-answer-seen answer) output))
          (case-fold-search nil))
      (if (not (string-match-p (claude-manager-host-eat-answer-regexp answer)
                               seen))
          (setf (claude-manager-host-eat-answer-seen answer)
                (substring seen (max 0 (- (length seen)
                                          claude-manager-host-eat--prompt-tail))))
        (let* ((bytes (encode-coding-string
                       (claude-manager-host-eat-answer-text answer) 'utf-8))
               (line (concat bytes "\r")))
          ;; Forgotten before it is sent: output is read while sending.
          (claude-manager-host-eat--drop-answer handle)
          ;; The process may be gone, with its last output still being read.
          (ignore-errors
            (when (process-live-p proc)
              (process-send-string proc line)))
          (clear-string bytes)
          (clear-string line))))))

;;; Timers

(defun claude-manager-host-eat--cancel-timers (handle)
  "Cancel what is still scheduled for the terminal of HANDLE.
A pending answer to a prompt is dropped too.  The sentinel of eat leaves its
prompt correction timer behind, and killing the buffer leaves the one of
pending output."
  (claude-manager-host-eat--drop-answer handle)
  (mapc #'claude-manager-cancel-timer
        (claude-manager-host-eat-handle-resync-timers handle))
  (let ((buf (claude-manager-host-eat-handle-buffer handle)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        ;; Internal to eat, so they may be missing or change.
        (dolist (var '(eat--process-output-queue-timer
                       eat--shell-prompt-annotation-correction-timer))
          (when (and (boundp var) (timerp (symbol-value var)))
            (cancel-timer (symbol-value var))))))))

;;; Reusing the buffer

(defun claude-manager-host-eat--erase ()
  "Erase the current buffer, leaving no way to undo that."
  (let ((inhibit-read-only t))
    (erase-buffer))
  (unless (eq buffer-undo-list t)
    (setq buffer-undo-list nil)))

(defun claude-manager-host-eat--stop-terminal (handle)
  "Leave the buffer of HANDLE with no terminal of its run.
Its process is detached from the buffer, not ended."
  (claude-manager-host-eat--cancel-timers handle)
  ;; Its end may not be handled yet: without a buffer, the sentinel of eat
  ;; does not touch this one.
  (when-let* ((proc (claude-manager-host-eat-handle-process handle)))
    (set-process-buffer proc nil))
  (with-current-buffer (claude-manager-host-eat-handle-buffer handle)
    (when eat-terminal
      (let ((inhibit-read-only t))
        (eat-term-delete eat-terminal))
      (setq eat-terminal nil))))

(defun claude-manager-host-eat--release (handle)
  "Make HANDLE let go of its buffer, so that it cannot act on it again."
  (with-current-buffer (claude-manager-host-eat-handle-buffer handle)
    (remove-hook 'kill-buffer-hook
                 (claude-manager-host-eat-handle-kill-hook handle) t))
  (setf (claude-manager-host-eat-handle-buffer handle) nil))

(defun claude-manager-host-eat--abort-start (handle)
  "Turn the buffer of HANDLE, whose start failed, into a dead terminal."
  (claude-manager-host-eat--stop-terminal handle)
  (when-let* ((proc (claude-manager-host-eat-handle-process handle)))
    (delete-process proc))
  (with-current-buffer (claude-manager-host-eat-handle-buffer handle)
    (eat-mode)
    (claude-manager-host-eat--erase)
    ;; As the sentinel of eat leaves a dead terminal.
    (setq buffer-read-only nil))
  (claude-manager-host-eat--release handle))

;;; Backend

(defun claude-manager-host-eat--buffer-name (backend dir)
  "Return the base buffer name of a session of BACKEND in DIR."
  (format "*claude-manager:%s*"
          (or (claude-manager-host-eat-label backend)
              (file-name-nondirectory (directory-file-name dir)))))

(defun claude-manager-host-eat--start (backend dir args previous)
  "Run the program of BACKEND with ARGS in DIR; return its handle.
The buffer of the handle PREVIOUS is used if it is still a dead terminal."
  (let* ((dir (file-name-as-directory dir))
         (locale-coding-system 'utf-8-unix)
         (process-adaptive-read-buffering nil)
         (handle (claude-manager-host-eat-handle--create))
         (reused (and previous
                      (not (claude-manager-host-live-p previous))
                      (claude-manager-host-last-buffer previous)))
         (buf (or reused
                  (generate-new-buffer
                   (generate-new-buffer-name
                    (claude-manager-host-eat--buffer-name backend dir)))))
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
                              (funcall fn title))))
                    (claude-manager-host-eat--note-input handle term))
                  (add-function :filter-args (process-filter proc)
                                (claude-manager-host-eat--row-only-rewriter handle))
                  ;; Added last, so it sees the output as the process wrote it.
                  (add-function :after (process-filter proc)
                                (apply-partially
                                 #'claude-manager-host-eat--answer-prompt handle))
                  ;; Before eat's sentinel, which draws what is pending.  It
                  ;; also runs when the process stops.
                  (add-function :before (process-sentinel proc)
                                (lambda (p _event)
                                  (unless (process-live-p p)
                                    (claude-manager-host-eat--cancel-timers handle))))
                  (add-function :after (process-sentinel proc)
                                (lambda (p _event)
                                  (unless (process-live-p p)
                                    (setf (claude-manager-host-eat-handle-exit-code handle)
                                          (process-exit-status p))
                                    (claude-manager-host-eat--finish handle))))
                  (setf (claude-manager-host-eat-handle-resync-timers handle)
                        (claude-manager-host-eat--resync-later (process-buffer proc))))
                eat-exec-hook)))
    (setf (claude-manager-host-eat-handle-buffer handle) buf
          (claude-manager-host-eat-handle-kill-hook handle)
          (lambda () (claude-manager-host-eat--cancel-timers handle)))
    (when reused
      (claude-manager-host-eat--stop-terminal previous))
    (condition-case err
        (with-current-buffer buf
          ;; Not bound around: BUF may be the current buffer, and the binding
          ;; would undo this.
          (setq default-directory dir)
          (widen)
          (eat-mode)
          (claude-manager-host-eat--erase)
          (when reused
            (setq claude-manager-host-eat--seen-windows
                  (claude-manager-host-eat--windows-showing buf)))
          (setq-local eat-term-name "xterm-256color")
          (setq-local eat-term-scrollback-size nil)
          (setq-local eat-enable-directory-tracking nil)
          (setq-local eat-enable-shell-command-history nil)
          (setq-local eat-enable-shell-prompt-annotation nil)
          ;; eat schedules the annotation timer even with annotations off.
          (setq-local eat-shell-prompt-annotation-correction-delay 3600)
          (add-hook 'window-buffer-change-functions
                    #'claude-manager-host-eat--on-window-change nil t)
          (add-hook 'kill-buffer-hook
                    (claude-manager-host-eat-handle-kill-hook handle)
                    nil t)
          ;; With the CLAUDE_JOB_DIR of an Emacs opened from a fork, the hook
          ;; would take the session for that fork and drop its events.
          ;; A name without "=" removes the variable from the child only.
          (let ((process-environment
                 (cons "CLAUDE_JOB_DIR" process-environment)))
            (eat-exec buf (buffer-name buf)
                      (claude-manager-host-eat-program backend) nil args))
          (claude-manager-host-eat--install-keys))
      ;; A failed start leaves no orphan buffer behind, and keeps the one of
      ;; PREVIOUS for the next start.
      (error (if reused
                 (claude-manager-host-eat--abort-start handle)
               (let ((kill-buffer-query-functions nil)) (kill-buffer buf)))
             (signal (car err) (cdr err))))
    (when reused
      (claude-manager-host-eat--release previous))
    handle))

(cl-defmethod claude-manager-host-start
  ((backend claude-manager-host-eat) _id dir args)
  (claude-manager-host-eat--start backend dir args nil))

(cl-defmethod claude-manager-host-restart
  ((backend claude-manager-host-eat) previous _id dir args)
  (claude-manager-host-eat--start backend dir args previous))

(cl-defmethod claude-manager-host-buffer
  ((h claude-manager-host-eat-handle))
  (let ((p (claude-manager-host-eat-handle-process h)))
    (and (process-live-p p)
         (buffer-live-p (process-buffer p))
         (process-buffer p))))

(cl-defmethod claude-manager-host-last-buffer
  ((h claude-manager-host-eat-handle))
  (let ((buf (claude-manager-host-eat-handle-buffer h)))
    (and (buffer-live-p buf)
         (or (claude-manager-host-live-p h)
             ;; The user may have put the dead buffer to another use.
             (with-current-buffer buf
               (and (derived-mode-p 'eat-mode)
                    (not (process-live-p (get-buffer-process buf))))))
         buf)))

(cl-defmethod claude-manager-host-live-p
  ((h claude-manager-host-eat-handle))
  (and (process-live-p (claude-manager-host-eat-handle-process h)) t))

(cl-defmethod claude-manager-host-kill
  ((h claude-manager-host-eat-handle))
  (when-let* ((buf (claude-manager-host-last-buffer h)))
    (with-current-buffer buf
      (ignore-errors (eat-kill-process)))
    (let ((kill-buffer-query-functions nil))
      (ignore-errors (kill-buffer buf)))))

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

(cl-defmethod claude-manager-host-answer-prompt
  ((h claude-manager-host-eat-handle) regexp text seconds)
  (claude-manager-host-eat--drop-answer h)
  (when (claude-manager-host-live-p h)
    (setf (claude-manager-host-eat-handle-answer h)
          (claude-manager-host-eat-answer--create
           :regexp regexp
           ;; A copy of our own, to be wiped.
           :text (copy-sequence text)
           :timer (claude-manager-run-at
                   seconds #'claude-manager-host-eat--drop-answer h)))))

(defvar claude-manager-default-backend-function)
(unless (bound-and-true-p claude-manager-default-backend-function)
  (setq claude-manager-default-backend-function
        #'claude-manager-host-eat-create))

(provide 'claude-manager-host-eat)
;;; claude-manager-host-eat.el ends here
