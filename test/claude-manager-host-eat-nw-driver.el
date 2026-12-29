;;; claude-manager-host-eat-nw-driver.el --- Driver run inside a child `emacs -nw'  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Not a test: claude-manager-host-eat-nw-test.el starts `emacs -nw -Q -l' this
;; file under `script', so the child has a real tty frame (the case where eat
;; resizes processes from redisplay).  Environment of the child:
;;   CM_NW_RESULTS   file that receives one sexp per line (the measurements)
;;   CM_NW_SCENARIO  name of the scenario to run when this file is loaded; when
;;                   unset the file only defines its functions, for the other
;;                   driver of this test.
;; Steps are chained with timers so that redisplay happens between them.
;; Each measurement compares the size the process sees (`stty size' asked of
;; test/bin/size-reporter), the size of eat's terminal and the size of the
;; window.  The child writes (:done t) and exits when the scenario ends, or
;; (:error MESSAGE) and exits when anything fails.
;;
;; The restart scenarios also end the process and restart the session from its
;; current handle, and record, per window, which buffer it shows and where its
;; point is with respect to the cursor of the terminal.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(setq inhibit-startup-screen t
      visible-bell t)

(defconst claude-manager-host-eat-nw--test-dir
  (file-name-directory (or load-file-name buffer-file-name)))

(defvar claude-manager-host-eat-nw--buffer nil "Terminal buffer of the session.")
(defvar claude-manager-host-eat-nw--handle nil "Host handle of the session.")
(defvar claude-manager-host-eat-nw--count 0 "Number of size questions asked.")
(defvar claude-manager-host-eat-nw--backend nil "Backend of the session.")
(defvar claude-manager-host-eat-nw--first-buffer nil
  "Terminal buffer of the first run of the session.")
(defvar claude-manager-host-eat-nw--windows nil
  "Windows remembered by a scenario.")
(defvar claude-manager-host-eat-nw--configuration nil
  "Window configuration saved by a scenario.")

(defun claude-manager-host-eat-nw--record (&rest plist)
  "Append PLIST as one line to the results file."
  (write-region (concat (prin1-to-string plist) "\n") nil
                (getenv "CM_NW_RESULTS") t 'silent))

(defun claude-manager-host-eat-nw--guard (fn)
  "Call FN; on error record it and exit the child."
  (condition-case err
      (funcall fn)
    (error
     (claude-manager-host-eat-nw--record :error (format "%S" err))
     (kill-emacs 1))))

(defun claude-manager-host-eat-nw--bin (name)
  (expand-file-name (concat "bin/" name) claude-manager-host-eat-nw--test-dir))

(defun claude-manager-host-eat-nw--setup ()
  "Load the backend; signal a clear error when it does not exist."
  (unless (require 'claude-manager-host-eat nil t)
    (error "Feature claude-manager-host-eat not found"))
  (require 'claude-manager-host)
  (require 'eat))

(defun claude-manager-host-eat-nw-start (&optional program env)
  "Start the session on PROGRAM (default the size reporter), with ENV added."
  (claude-manager-host-eat-nw--setup)
  (let* ((dir (expand-file-name "proj" (getenv "HOME")))
         (process-environment (append env process-environment))
         (backend (claude-manager-host-eat-create
                   :program (or program
                                (claude-manager-host-eat-nw--bin "size-reporter")))))
    (make-directory dir t)
    (setq claude-manager-host-eat-nw--backend backend)
    (setq claude-manager-host-eat-nw--handle
          (claude-manager-host-start backend "nw-id" dir nil))
    (setq claude-manager-host-eat-nw--buffer
          (or (claude-manager-host-buffer claude-manager-host-eat-nw--handle)
              (cl-find-if (lambda (b) (string-prefix-p "*claude-manager:" (buffer-name b)))
                          (buffer-list))))
    (unless (buffer-live-p claude-manager-host-eat-nw--buffer)
      (error "The session has no terminal buffer"))
    (setq claude-manager-host-eat-nw--first-buffer
          claude-manager-host-eat-nw--buffer)))

(defun claude-manager-host-eat-nw-restart (&optional env)
  "Restart the session from its current handle, with ENV added."
  (let ((process-environment (append env process-environment)))
    (setq claude-manager-host-eat-nw--handle
          (claude-manager-host-restart
           claude-manager-host-eat-nw--backend
           claude-manager-host-eat-nw--handle
           "nw-id" (expand-file-name "proj" (getenv "HOME")) nil))
    (setq claude-manager-host-eat-nw--buffer
          (or (claude-manager-host-buffer claude-manager-host-eat-nw--handle)
              (error "The restarted session has no terminal buffer")))))

(defconst claude-manager-host-eat-nw--flood '("CM_STUB_FLOOD=150")
  "Environment that makes the size reporter print more than 100 lines first.")

(defun claude-manager-host-eat-nw--wait (predicate what next)
  "Call NEXT once PREDICATE returns non-nil; fail after 8 s waiting for WHAT."
  (let ((deadline (+ (float-time) 8))
        poll)
    (setq poll
          (lambda ()
            (claude-manager-host-eat-nw--guard
             (lambda ()
               (cond ((funcall predicate) (funcall next))
                     ((> (float-time) deadline) (error "Timed out: %s" what))
                     (t (run-with-timer 0.1 nil poll)))))))
    (funcall poll)))

(defun claude-manager-host-eat-nw--wait-flood ()
  "Return a step that waits until the flood is in the terminal buffer."
  (lambda (next)
    (claude-manager-host-eat-nw--wait
     (lambda ()
       (with-current-buffer claude-manager-host-eat-nw--buffer
         (save-excursion
           (goto-char (point-min))
           (search-forward "FLOOD-END" nil t))))
     "the flood" next)))

(defun claude-manager-host-eat-nw--end-process ()
  "Return a step that terminates the process and waits until that was handled."
  (lambda (next)
    (let ((ended nil))
      (claude-manager-host-on-exit claude-manager-host-eat-nw--handle
                                   (lambda (_) (setq ended t)))
      (signal-process
       (get-buffer-process claude-manager-host-eat-nw--buffer) 'SIGTERM)
      (claude-manager-host-eat-nw--wait (lambda () ended) "the end" next))))

(defun claude-manager-host-eat-nw--position (window)
  "Describe what WINDOW shows and where its point is."
  (let ((buffer (window-buffer window)))
    (with-current-buffer buffer
      (let* ((live (process-live-p (get-buffer-process buffer)))
             (cursor (if (and live (bound-and-true-p eat-terminal))
                         (eat-term-display-cursor eat-terminal)
                       (point-max)))
             (point (window-point window)))
        (list :shows-session (eq buffer claude-manager-host-eat-nw--buffer)
              :same-buffer (eq buffer claude-manager-host-eat-nw--first-buffer)
              :line (line-number-at-pos point t)
              :at-cursor (= point cursor)
              :visible (and (pos-visible-in-window-p point window) t))))))

(defun claude-manager-host-eat-nw--positions-step (label &optional windows)
  "Return a step recording under LABEL the positions of WINDOWS.
WINDOWS is a function returning them; by default, the selected window."
  (claude-manager-host-eat-nw--sync
   (lambda ()
     (claude-manager-host-eat-nw--record
      :label label
      :positions (mapcar #'claude-manager-host-eat-nw--position
                         (if windows (funcall windows) (list (selected-window))))
      :errors (with-current-buffer (get-buffer-create "*Messages*")
                (cl-remove-if-not
                 (lambda (l) (string-match-p "Error in" l))
                 (split-string (buffer-string) "\n" t)))))))

(defun claude-manager-host-eat-nw--place (window line)
  "Put the point of WINDOW on LINE, with the first line at its top."
  (with-selected-window window
    (goto-char (point-min))
    (forward-line (1- line))
    (set-window-start window (point-min))
    (set-window-point window (point))))

(defun claude-manager-host-eat-nw--start-flooded ()
  "Return the steps that start the session, show it and wait for the flood."
  (list (claude-manager-host-eat-nw--sync
         (lambda ()
           (claude-manager-host-eat-nw-start
            nil claude-manager-host-eat-nw--flood)))
        (claude-manager-host-eat-nw--sync #'claude-manager-host-eat-nw--show)
        (claude-manager-host-eat-nw--wait-flood)))

(defun claude-manager-host-eat-nw--restart-flooded ()
  "Return the steps that restart the session and wait for the flood."
  (list (claude-manager-host-eat-nw--sync
         (lambda ()
           (claude-manager-host-eat-nw-restart claude-manager-host-eat-nw--flood)))
        (claude-manager-host-eat-nw--wait-flood)))

(defun claude-manager-host-eat-nw--leave-from-the-top ()
  "Return the steps that scroll to the beginning, leave the buffer and return."
  (list (claude-manager-host-eat-nw--sync
         (lambda ()
           (claude-manager-host-eat-nw--place (selected-window) 1)))
        (claude-manager-host-eat-nw--positions-step "top")
        (claude-manager-host-eat-nw--sync
         (lambda () (switch-to-buffer "*scratch*")))
        (claude-manager-host-eat-nw--sync #'claude-manager-host-eat-nw--show)
        (claude-manager-host-eat-nw--positions-step "back")))

(defun claude-manager-host-eat-nw--hidden (restarts display)
  "Return the steps of a session restarted RESTARTS times while hidden.
DISPLAY is a function that shows the session buffer again."
  (append
   (claude-manager-host-eat-nw--start-flooded)
   (list (claude-manager-host-eat-nw--end-process)
         (claude-manager-host-eat-nw--sync
          (lambda () (switch-to-buffer "*scratch*"))))
   (claude-manager-host-eat-nw--restart-flooded)
   (when (= restarts 2)
     (cons (claude-manager-host-eat-nw--end-process)
           (claude-manager-host-eat-nw--restart-flooded)))
   (list (claude-manager-host-eat-nw--sync display)
         (claude-manager-host-eat-nw--positions-step "shown-again"))))

(defun claude-manager-host-eat-nw--show ()
  (switch-to-buffer claude-manager-host-eat-nw--buffer))

(defun claude-manager-host-eat-nw--window-size ()
  "Rows and columns of the window showing the session, as eat computes them."
  (when-let* ((w (get-buffer-window claude-manager-host-eat-nw--buffer)))
    (with-selected-window w
      (list (floor (window-screen-lines)) (window-max-chars-per-line)))))

(defun claude-manager-host-eat-nw--eat-size ()
  (with-current-buffer claude-manager-host-eat-nw--buffer
    (let ((sz (eat-term-size eat-terminal)))
      (list (cdr sz) (car sz)))))

(defun claude-manager-host-eat-nw--measure (label next)
  "Record the three sizes under LABEL, then call NEXT."
  (let* ((n (cl-incf claude-manager-host-eat-nw--count))
         (proc (get-buffer-process claude-manager-host-eat-nw--buffer))
         (rec (expand-file-name (format "stub-rec/%d" (process-id proc))
                                (getenv "HOME")))
         (size-file (expand-file-name (format "size-%d" n) rec))
         (deadline (+ (float-time) 8))
         poll)
    (make-directory rec t)
    (write-region "" nil (expand-file-name (format "ask-%d" n) rec) nil 'silent)
    (setq poll
          (lambda ()
            (claude-manager-host-eat-nw--guard
             (lambda ()
               (cond
                ((file-exists-p size-file)
                 (let ((rep (mapcar #'string-to-number
                                    (split-string
                                     (with-temp-buffer
                                       (insert-file-contents size-file)
                                       (buffer-string))))))
                   (claude-manager-host-eat-nw--record
                    :label label :reporter rep
                    :eat (claude-manager-host-eat-nw--eat-size)
                    :window (claude-manager-host-eat-nw--window-size)))
                 (funcall next))
                ((> (float-time) deadline)
                 (error "The size reporter did not answer for %s" label))
                (t (run-with-timer 0.1 nil poll)))))))
    (funcall poll)))

(defun claude-manager-host-eat-nw--run-steps (steps)
  "Run STEPS (functions of one argument, NEXT) one timer apart."
  (if (null steps)
      (progn (claude-manager-host-eat-nw--record :done t)
             (kill-emacs 0))
    (run-with-timer
     0.7 nil
     (lambda ()
       (claude-manager-host-eat-nw--guard
        (lambda ()
          (funcall (car steps)
                   (lambda () (claude-manager-host-eat-nw--run-steps (cdr steps))))))))))

(defun claude-manager-host-eat-nw--sync (fn)
  "Return a step that calls FN and goes on."
  (lambda (next) (funcall fn) (funcall next)))

(defun claude-manager-host-eat-nw--measure-step (label)
  (lambda (next) (claude-manager-host-eat-nw--measure label next)))

(defun claude-manager-host-eat-nw--split (fn)
  "Split with FN keeping the session in this window; the new window shows *scratch*."
  (let ((new (funcall fn)))
    (set-window-buffer new (get-buffer-create "*scratch*"))))

(defun claude-manager-host-eat-nw--scenario (name)
  "Return the steps of scenario NAME (a symbol)."
  (let ((sync #'claude-manager-host-eat-nw--sync)
        (m #'claude-manager-host-eat-nw--measure-step))
    (pcase name
      ;; T22: started unshown, shown in a later step.
      ('t22 (list (funcall sync #'claude-manager-host-eat-nw-start)
                  (funcall sync #'claude-manager-host-eat-nw--show)
                  (funcall m "shown-later")))
      ;; T23: started and shown in the same callback.
      ('t23 (list (funcall sync (lambda ()
                                  (claude-manager-host-eat-nw-start)
                                  (claude-manager-host-eat-nw--show)))
                  (funcall m "shown-at-once")))
      ;; T24 (and T28): height changes only.
      ('t24 (list (funcall sync #'claude-manager-host-eat-nw-start)
                  (funcall sync #'claude-manager-host-eat-nw--show)
                  (funcall m "full")
                  (funcall sync (lambda ()
                                  (claude-manager-host-eat-nw--split
                                   #'split-window-below)))
                  (funcall m "split-below")
                  (funcall sync #'delete-other-windows)
                  (funcall m "joined")))
      ;; T25: width changes.
      ('t25 (list (funcall sync #'claude-manager-host-eat-nw-start)
                  (funcall sync #'claude-manager-host-eat-nw--show)
                  (funcall m "full")
                  (funcall sync (lambda ()
                                  (claude-manager-host-eat-nw--split
                                   #'split-window-right)))
                  (funcall m "split-right")))
      ;; T26: shown, hidden, the frame split, shown again in the smaller window.
      ('t26 (list (funcall sync #'claude-manager-host-eat-nw-start)
                  (funcall sync #'claude-manager-host-eat-nw--show)
                  (funcall m "full")
                  (funcall sync (lambda () (switch-to-buffer "*scratch*")))
                  (funcall sync (lambda ()
                                  (select-window (split-window-below))
                                  (claude-manager-host-eat-nw--show)))
                  (funcall m "small-window")))
      ;; T27: the process exits by itself, then its buffer is shown and split.
      ('t27 (list (funcall sync (lambda ()
                                  (claude-manager-host-eat-nw-start
                                   (claude-manager-host-eat-nw--bin "term-stub")
                                   (list "CM_STUB_IMMEDIATE=0"))))
                  (lambda (next) (run-with-timer 1.0 nil next))
                  (funcall sync #'claude-manager-host-eat-nw--show)
                  (funcall sync (lambda ()
                                  (claude-manager-host-eat-nw--split
                                   #'split-window-below)))
                  (funcall sync #'delete-other-windows)
                  (funcall sync (lambda ()
                                  (claude-manager-host-eat-nw--split
                                   #'split-window-right)))
                  (funcall sync
                           (lambda ()
                             (claude-manager-host-eat-nw--record
                              :label "messages" :alive t
                              :errors
                              (with-current-buffer (get-buffer-create "*Messages*")
                                (cl-remove-if-not
                                 (lambda (l) (string-match-p "Error in" l))
                                 (split-string (buffer-string) "\n" t))))))))
      ;; Restart with the buffer in the selected window.
      ('restart-visible
       (let ((w (lambda () claude-manager-host-eat-nw--windows)))
         (append
          (claude-manager-host-eat-nw--start-flooded)
          (list (funcall sync (lambda ()
                                (setq claude-manager-host-eat-nw--windows
                                      (list (selected-window)))
                                (claude-manager-host-eat-nw--place
                                 (selected-window) 1)))
                (claude-manager-host-eat-nw--positions-step "scrolled" w)
                (claude-manager-host-eat-nw--end-process))
          (claude-manager-host-eat-nw--restart-flooded)
          (list (claude-manager-host-eat-nw--positions-step "restarted" w)
                (funcall m "restarted-size")))))
      ;; Restart with the buffer in two windows, at different positions.
      ('restart-two-windows
       (let ((w (lambda () claude-manager-host-eat-nw--windows)))
         (append
          (claude-manager-host-eat-nw--start-flooded)
          (list (funcall sync (lambda ()
                                (setq claude-manager-host-eat-nw--windows
                                      (list (selected-window)
                                            (split-window-below)))))
                (claude-manager-host-eat-nw--end-process)
                (funcall sync
                         (lambda ()
                           (claude-manager-host-eat-nw--place
                            (car claude-manager-host-eat-nw--windows) 1)
                           (claude-manager-host-eat-nw--place
                            (cadr claude-manager-host-eat-nw--windows) 8)))
                (claude-manager-host-eat-nw--positions-step "scrolled" w))
          (claude-manager-host-eat-nw--restart-flooded)
          (list (claude-manager-host-eat-nw--positions-step "restarted" w)
                (funcall m "restarted-size")))))
      ('hidden-switch
       (claude-manager-host-eat-nw--hidden 2 #'claude-manager-host-eat-nw--show))
      ('hidden-previous
       (claude-manager-host-eat-nw--hidden 2 #'previous-buffer))
      ;; The new run ends before its buffer is shown again.
      ('hidden-ended
       (let ((steps (claude-manager-host-eat-nw--hidden
                     1 #'claude-manager-host-eat-nw--show)))
         (append (butlast steps 2)
                 (list (claude-manager-host-eat-nw--end-process))
                 (last steps 2))))
      ;; Two windows that showed the buffer show it again one after the other.
      ('hidden-two-windows
       (let ((first (lambda ()
                      (select-window (car claude-manager-host-eat-nw--windows))))
             (scratch (lambda () (switch-to-buffer "*scratch*"))))
         (append
          (claude-manager-host-eat-nw--start-flooded)
          (list (funcall sync (lambda ()
                                (setq claude-manager-host-eat-nw--windows
                                      (list (selected-window)
                                            (split-window-below)))))
                (claude-manager-host-eat-nw--end-process)
                (funcall sync
                         (lambda ()
                           (dolist (w claude-manager-host-eat-nw--windows)
                             (with-selected-window w
                               (switch-to-buffer "*scratch*"))))))
          (claude-manager-host-eat-nw--restart-flooded)
          (list (funcall sync (lambda ()
                                (funcall first)
                                (claude-manager-host-eat-nw--show)))
                (claude-manager-host-eat-nw--positions-step "first")
                (funcall sync (lambda ()
                                (claude-manager-host-eat-nw--place
                                 (selected-window) 6)))
                (claude-manager-host-eat-nw--positions-step "moved")
                (funcall sync scratch)
                (funcall sync #'claude-manager-host-eat-nw--show)
                (claude-manager-host-eat-nw--positions-step "back")
                (funcall sync (lambda ()
                                (select-window
                                 (cadr claude-manager-host-eat-nw--windows))
                                (claude-manager-host-eat-nw--show)))
                (claude-manager-host-eat-nw--positions-step "second")))))
      ;; Restarted while its buffer is only in a tab that is not the current one.
      ('other-tab
       (append
        (claude-manager-host-eat-nw--start-flooded)
        (list (claude-manager-host-eat-nw--end-process)
              (claude-manager-host-eat-nw--positions-step "dead")
              (funcall sync (lambda ()
                              (require 'tab-bar)
                              (tab-bar-new-tab)
                              (switch-to-buffer "*scratch*"))))
        (claude-manager-host-eat-nw--restart-flooded)
        (list (funcall sync #'tab-bar-switch-to-recent-tab)
              (claude-manager-host-eat-nw--positions-step "back"))))
      ;; Restarted while its window is only in a saved window configuration.
      ('saved-configuration
       (let ((w (lambda () claude-manager-host-eat-nw--windows)))
         (append
          (claude-manager-host-eat-nw--start-flooded)
          (list (funcall sync (lambda ()
                                (let ((other (selected-window)))
                                  (select-window (split-window-below))
                                  (with-selected-window other
                                    (switch-to-buffer "*scratch*")))
                                (setq claude-manager-host-eat-nw--windows
                                      (list (selected-window)))))
                (claude-manager-host-eat-nw--end-process)
                (claude-manager-host-eat-nw--positions-step "dead" w)
                (funcall sync (lambda ()
                                (setq claude-manager-host-eat-nw--configuration
                                      (current-window-configuration))
                                (delete-window
                                 (car claude-manager-host-eat-nw--windows)))))
          (claude-manager-host-eat-nw--restart-flooded)
          (list (funcall sync (lambda ()
                                (set-window-configuration
                                 claude-manager-host-eat-nw--configuration)))
                (claude-manager-host-eat-nw--positions-step "back" w)))))
      ;; Shown after a restart and, in the same command, moved to line 10: in a
      ;; window that never showed it and in one that showed the earlier run.
      ('chosen-position
       (let ((show-at-10 (lambda ()
                           (claude-manager-host-eat-nw--show)
                           (claude-manager-host-eat-nw--place
                            (selected-window) 10))))
         (append
          (claude-manager-host-eat-nw--start-flooded)
          (list (claude-manager-host-eat-nw--end-process)
                (funcall sync (lambda () (switch-to-buffer "*scratch*"))))
          (claude-manager-host-eat-nw--restart-flooded)
          (list (funcall sync (lambda ()
                                (setq claude-manager-host-eat-nw--windows
                                      (list (selected-window)))
                                (select-window (split-window-below))
                                (funcall show-at-10)))
                (claude-manager-host-eat-nw--positions-step "new-window")
                (funcall sync (lambda ()
                                (select-window
                                 (car claude-manager-host-eat-nw--windows))
                                (funcall show-at-10)))
                (claude-manager-host-eat-nw--positions-step "old-window")))))
      ;; The window that shows the buffer at the restart is scrolled to the
      ;; beginning, leaves it and comes back.
      ('top-of-visible
       (append
        (claude-manager-host-eat-nw--start-flooded)
        (list (claude-manager-host-eat-nw--end-process))
        (claude-manager-host-eat-nw--restart-flooded)
        (claude-manager-host-eat-nw--leave-from-the-top)))
      ;; The same in a window that first shows the new run after the restart.
      ('top-of-reopened
       (append
        (claude-manager-host-eat-nw--start-flooded)
        (list (claude-manager-host-eat-nw--end-process)
              (funcall sync (lambda () (switch-to-buffer "*scratch*"))))
        (claude-manager-host-eat-nw--restart-flooded)
        (list (funcall sync #'claude-manager-host-eat-nw--show)
              (claude-manager-host-eat-nw--positions-step "first"))
        (claude-manager-host-eat-nw--leave-from-the-top)))
      (_ (error "Unknown scenario %S" name)))))

(defun claude-manager-host-eat-nw-run (name &optional before)
  "Run scenario NAME; BEFORE, if given, is called first in the first step."
  (run-with-timer
   0 nil
   (lambda ()
     (claude-manager-host-eat-nw--guard
      (lambda ()
        ;; Hard stop in case a step never finishes.
        (run-with-timer 25 nil
                        (lambda ()
                          (claude-manager-host-eat-nw--record
                           :error "driver timeout")
                          (kill-emacs 1)))
        (let ((steps (claude-manager-host-eat-nw--scenario name)))
          (claude-manager-host-eat-nw--run-steps
           (if before
               (cons (lambda (next) (funcall before) (funcall next)) steps)
             steps))))))))

(provide 'claude-manager-host-eat-nw-driver)

(when (getenv "CM_NW_SCENARIO")
  (claude-manager-host-eat-nw-run (intern (getenv "CM_NW_SCENARIO"))))

;;; claude-manager-host-eat-nw-driver.el ends here
