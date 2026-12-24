;;; claude-manager-mode-line-nw-driver.el --- Driver run inside a child `emacs -nw'  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Not a test: claude-manager-mode-line-nw-test.el starts `emacs -nw -Q -l'
;; this file under `script', because `format-mode-line' renders nothing under
;; --batch.  The child loads only `claude-manager', renders
;; `mode-line-misc-info' and writes one sexp per line to CM_NW_RESULTS: for
;; each section (:label NAME ...) with what it saw, or (:label NAME :failure
;; MESSAGE), so that one failing section does not hide the others.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(setq inhibit-startup-screen t
      visible-bell t)

(defvar claude-manager--registry)
(defvar claude-manager-mode-line-mode)

(defvar claude-manager-mode-line-nw--other "other"
  "What another package shows through a symbol of `global-mode-string'.")

(defvar claude-manager-mode-line-nw--flag t
  "Condition of the conditional `global-mode-string' case.")

(defun claude-manager-mode-line-nw--record (&rest plist)
  "Append PLIST as one line to the results file."
  (let ((coding-system-for-write 'utf-8-unix)
        (print-escape-newlines t))
    (write-region (concat (prin1-to-string plist) "\n") nil
                  (getenv "CM_NW_RESULTS") t 'silent)))

(defun claude-manager-mode-line-nw--render ()
  "The text of the mode line part that shows `global-mode-string'."
  (format-mode-line mode-line-misc-info))

(defun claude-manager-mode-line-nw--plain ()
  (substring-no-properties (claude-manager-mode-line-nw--render)))

(defun claude-manager-mode-line-nw--sessions (&rest states)
  "Replace the registry by one session without a process per STATES."
  (clrhash claude-manager--registry)
  (mapcar (lambda (state)
            (claude-manager-session-register
             (make-claude-manager-session
              :id (claude-manager-uuid) :claude-session-id (claude-manager-uuid)
              :dir (getenv "HOME") :state state
              :changed-at (float-time) :created (float-time))))
          states))

(defun claude-manager-mode-line-nw--enable-documented ()
  "The line the documentation tells the user to write."
  (claude-manager-mode-line-mode 1))

(defun claude-manager-mode-line-nw--mark (text needle)
  "What each character of NEEDLE carries in TEXT, or nil without NEEDLE."
  (when-let* ((start (string-search needle text)))
    (cl-loop for i from start below (+ start (length needle))
             collect (let ((map (get-text-property i 'keymap text)))
                       (list :faces (ensure-list (get-text-property i 'face text))
                             :help (get-text-property i 'help-echo text)
                             :command (and (keymapp map)
                                           (commandp (lookup-key
                                                      map [mode-line mouse-1]))
                                           t))))))

(defun claude-manager-mode-line-nw--t16 ()
  (claude-manager-mode-line-nw--sessions 'needs-permission 'done 'done)
  (setq-default global-mode-string nil)
  (claude-manager-mode-line-nw--enable-documented)
  (let ((text (claude-manager-mode-line-nw--render)))
    (list :text (substring-no-properties text)
          :waiting (claude-manager-mode-line-nw--mark text "!1")
          :finished (claude-manager-mode-line-nw--mark text "✓2"))))

(defun claude-manager-mode-line-nw--t17 ()
  (claude-manager-mode-line-nw--sessions 'needs-permission)
  (list
   :cases
   (mapcar
    (lambda (initial)
      (claude-manager-mode-line-mode -1)
      (setq-default global-mode-string (copy-tree initial))
      (let ((before (claude-manager-mode-line-nw--plain)))
        (claude-manager-mode-line-nw--enable-documented)
        (let ((enabled (claude-manager-mode-line-nw--plain)))
          (claude-manager-mode-line-mode -1)
          (list :initial (format "%S" initial) :before before
                :enabled enabled :after (claude-manager-mode-line-nw--plain)))))
    (list nil
          "other"
          (list "" "other")
          (list "" 'claude-manager-mode-line-nw--other)
          (list 'claude-manager-mode-line-nw--flag "alt")
          (list :propertize "other" 'face 'bold)))))

(defun claude-manager-mode-line-nw--t18-start ()
  "Enable with nothing pending over another package's text, then show one.
Return the plist started; `--t18-end' completes it once the redraw ran."
  (claude-manager-mode-line-mode -1)
  (claude-manager-mode-line-nw--sessions)
  (setq-default global-mode-string (list "" "other"))
  (let ((before (claude-manager-mode-line-nw--plain)))
    (claude-manager-mode-line-nw--enable-documented)
    (let ((at-zero (claude-manager-mode-line-nw--plain)))
      (claude-manager-mode-line-nw--sessions 'needs-permission)
      (claude-manager-events-schedule-redraw)
      (list :before before :at-zero at-zero))))

(defun claude-manager-mode-line-nw--click ()
  "With the panel closed, click the indicator."
  (claude-manager-mode-line-mode -1)
  (claude-manager-mode-line-nw--sessions 'needs-permission)
  (setq-default global-mode-string nil)
  (claude-manager-mode-line-nw--enable-documented)
  (delete-other-windows)
  (switch-to-buffer "*scratch*")
  (let* ((text (claude-manager-mode-line-nw--render))
         (start (or (string-search "!1" text) (error "No indicator in %S" text)))
         (map (get-text-property start 'keymap text))
         (command (and (keymapp map) (lookup-key map [mode-line mouse-1])))
         (window (selected-window))
         (panel-before (and (get-buffer "*claude-manager*") t))
         (event (list 'mouse-1 (list window 'mode-line '(0 . 0) 0 nil nil
                                     '(0 . 0) nil '(0 . 0) '(1 . 1)))))
    (unless (commandp command)
      (error "[mode-line mouse-1] is not bound to a command: %S" command))
    (call-interactively command nil (vector event))
    (list :panel-before panel-before
          :selected-buffer (buffer-name (window-buffer (selected-window)))
          :clicked-buffer (buffer-name (window-buffer window))
          :mode (with-current-buffer (window-buffer (selected-window))
                  (symbol-name major-mode)))))

(defun claude-manager-mode-line-nw--section (label fn)
  "Record what FN returns, or how it failed, under LABEL."
  (condition-case err
      (apply #'claude-manager-mode-line-nw--record :label label (funcall fn))
    (error (claude-manager-mode-line-nw--record
            :label label :failure (format "%S" err)))))

(defun claude-manager-mode-line-nw--finish ()
  (claude-manager-mode-line-nw--section "t19" #'claude-manager-mode-line-nw--click)
  (claude-manager-mode-line-nw--record :done t)
  (kill-emacs 0))

(defun claude-manager-mode-line-nw--run ()
  (condition-case err
      (let (t18)
        (require 'claude-manager)
        (claude-manager-mode-line-nw--section
         "t16" #'claude-manager-mode-line-nw--t16)
        (claude-manager-mode-line-nw--section
         "t17" #'claude-manager-mode-line-nw--t17)
        (condition-case err
            (setq t18 (claude-manager-mode-line-nw--t18-start))
          (error (claude-manager-mode-line-nw--record
                  :label "t18" :failure (format "%S" err))))
        ;; The redraw T18 scheduled runs before the next step.
        (run-with-timer
         0.3 nil
         (lambda ()
           (when t18
             (claude-manager-mode-line-nw--section
              "t18"
              (lambda ()
                (let ((shown (claude-manager-mode-line-nw--plain)))
                  (claude-manager-mode-line-nw--sessions)
                  (claude-manager-events-schedule-redraw)
                  (setq t18 (append t18 (list :shown shown)))
                  nil))))
           (run-with-timer
            0.3 nil
            (lambda ()
              (when (plist-get t18 :shown)
                (claude-manager-mode-line-nw--section
                 "t18-result"
                 (lambda ()
                   (append t18 (list :at-zero-again
                                     (claude-manager-mode-line-nw--plain))))))
              (claude-manager-mode-line-nw--finish))))))
    (error
     (claude-manager-mode-line-nw--record :error (format "%S" err))
     (kill-emacs 1))))

;; Hard stop in case a step never finishes.
(run-with-timer 20 nil (lambda ()
                         (claude-manager-mode-line-nw--record
                          :error "driver timeout")
                         (kill-emacs 1)))
(run-with-timer 0 nil #'claude-manager-mode-line-nw--run)

(provide 'claude-manager-mode-line-nw-driver)
;;; claude-manager-mode-line-nw-driver.el ends here
