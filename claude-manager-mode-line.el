;;; claude-manager-mode-line.el --- Attention indicator in the mode line  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A global minor mode that shows in `global-mode-string' how many sessions
;; wait for an answer and how many finished and were not looked at.  The text
;; is computed when the panel would redraw, never on redisplay.

;;; Code:

(require 'cl-lib)
(require 'claude-manager-model)
(require 'claude-manager-faces)
(require 'claude-manager-commands)

(defvar claude-manager-mode-line-mode)

(defvar claude-manager-mode-line--string nil
  "The text of the indicator, or nil when there is nothing to show.")
;; Without this, Emacs drops the faces and the keymap of the text.
(put 'claude-manager-mode-line--string 'risky-local-variable t)

(defvar-keymap claude-manager-mode-line--map
  :doc "Keymap of the indicator."
  "<mode-line> <mouse-1>" #'claude-manager)

(defun claude-manager-mode-line--format (waiting finished)
  "Return the text for WAITING and FINISHED sessions, or nil if both are zero."
  (let (marks help)
    (when (> finished 0)
      (push (propertize (format "✓%d" finished) 'face 'claude-manager-state-done)
            marks)
      (push (if (= finished 1)
                "1 session finished and you have not looked at it"
              (format "%d sessions finished and you have not looked at them"
                      finished))
            help))
    (when (> waiting 0)
      (push (propertize (format "!%d" waiting)
                        'face 'claude-manager-state-needs-permission)
            marks)
      (push (if (= waiting 1)
                "1 session waits for your answer"
              (format "%d sessions wait for your answer" waiting))
            help))
    (when marks
      (propertize (concat " Claude " (string-join marks " "))
                  'help-echo (string-join
                              (append help '("mouse-1: open the panel")) "\n")
                  'mouse-face 'mode-line-highlight
                  'keymap claude-manager-mode-line--map))))

(defun claude-manager-mode-line--update ()
  "Recompute the text; refresh every mode line only if it changed."
  (let* ((states (mapcar #'claude-manager-session-attention-state
                         (claude-manager-sessions)))
         (text (and claude-manager-mode-line-mode
                    (claude-manager-mode-line--format
                     (cl-count 'needs-permission states)
                     (cl-count 'done states)))))
    (unless (equal text claude-manager-mode-line--string)
      (setq claude-manager-mode-line--string text)
      (force-mode-line-update t))))

(defun claude-manager-mode-line--insert (value)
  "Return the `global-mode-string' VALUE with the indicator added once.
A list that starts with a symbol is a conditional, so only a list that starts
with a string or a list can be appended to; anything else is wrapped."
  (cond ((null value) (list "" 'claude-manager-mode-line--string))
        ((and (consp value) (memq 'claude-manager-mode-line--string value))
         value)
        ((and (consp value) (or (stringp (car value)) (consp (car value))))
         (append value (list 'claude-manager-mode-line--string)))
        (t (list "" value 'claude-manager-mode-line--string))))

;;;###autoload
(define-minor-mode claude-manager-mode-line-mode
  "Show in the mode line the Claude sessions that need your attention.
`!N' counts the sessions waiting for your answer and `✓N' the finished ones
you have not looked at.  Clicking it opens the panel."
  :global t
  :group 'claude-manager
  (if claude-manager-mode-line-mode
      (progn
        (setq-default global-mode-string
                      (claude-manager-mode-line--insert
                       (default-value 'global-mode-string)))
        (add-hook 'claude-manager-redraw-functions
                  #'claude-manager-mode-line--update))
    (remove-hook 'claude-manager-redraw-functions
                 #'claude-manager-mode-line--update)
    (when (consp (default-value 'global-mode-string))
      (setq-default global-mode-string
                    (remq 'claude-manager-mode-line--string
                          (default-value 'global-mode-string)))))
  (claude-manager-mode-line--update))

(provide 'claude-manager-mode-line)
;;; claude-manager-mode-line.el ends here
