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
    (setq claude-manager-host-eat-nw--handle
          (claude-manager-host-start backend "nw-id" dir nil))
    (setq claude-manager-host-eat-nw--buffer
          (or (claude-manager-host-buffer claude-manager-host-eat-nw--handle)
              (cl-find-if (lambda (b) (string-prefix-p "*claude-manager:" (buffer-name b)))
                          (buffer-list))))
    (unless (buffer-live-p claude-manager-host-eat-nw--buffer)
      (error "The session has no terminal buffer"))))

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
