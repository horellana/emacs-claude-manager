;;; claude-manager-panel-hint-test.el --- The hint of an empty panel  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; H1-H10 of the change empty-panel-hint.  `claude-manager-commands' is
;; required because it fills the keymap whose keys the hint names.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-commands nil t)

(defvar claude-manager-panel-mode-map)

(defconst claude-manager-panel-hint-test--text
  "No sessions yet. Press c to create one or ? to see all the commands."
  "The hint with the default keys, without properties.")

(defconst claude-manager-panel-hint-test--marker "No sessions yet"
  "The start of the hint, whatever the keys.")

(defun claude-manager-panel-hint-test--buffer-text ()
  "Return the text of the panel without properties and surrounding blanks."
  (with-current-buffer (claude-manager-panel-buffer)
    (string-trim (buffer-substring-no-properties (point-min) (point-max)))))

(defun claude-manager-panel-hint-test--shown-p ()
  "Return non-nil if the panel contains the hint."
  (and (string-search claude-manager-panel-hint-test--marker
                      (claude-manager-panel-hint-test--buffer-text))
       t))

(defun claude-manager-panel-hint-test--bounds ()
  "Return (BEG . END) of the hint in the panel; fail if it is not there."
  (with-current-buffer (claude-manager-panel-buffer)
    (save-excursion
      (goto-char (point-min))
      (unless (search-forward claude-manager-panel-hint-test--text nil t)
        (ert-fail (list "no hint in the panel" (buffer-string))))
      (cons (match-beginning 0) (match-end 0)))))

(defun claude-manager-panel-hint-test--map (&rest keys)
  "Return a copy of the panel keymap with KEYS, pairs (KEY . COMMAND), applied.
A nil COMMAND removes the binding of KEY."
  (let ((map (copy-keymap claude-manager-panel-mode-map)))
    (pcase-dolist (`(,key . ,command) keys)
      (define-key map (kbd key) command))
    map))

;;; H1 first time

(ert-deftest claude-manager-panel-without-sessions-says-so-and-names-the-keys ()
  "H1: the panel of a user without sessions holds the hint once and no rows."
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (should (equal claude-manager-panel-hint-test--text
                   (claude-manager-panel-hint-test--buffer-text)))
    (should (null (claude-manager-core-test-rows)))))

;;; H2 keys changed by the user

(ert-deftest claude-manager-panel-hint-names-the-keys-bound-at-that-moment ()
  "H2: rebound keys are named, also when rebound with the panel already open."
  (claude-manager-core-test-with
    (let ((claude-manager-panel-mode-map
           (claude-manager-panel-hint-test--map
            '("c") '("?")
            '("N" . claude-manager-create-session)
            '("h" . claude-manager-dispatch))))
      (claude-manager-panel-open)
      (should (equal "No sessions yet. Press N to create one or h to see all the commands."
                     (claude-manager-panel-hint-test--buffer-text)))
      (define-key claude-manager-panel-mode-map (kbd "N") nil)
      (define-key claude-manager-panel-mode-map (kbd "h") nil)
      (define-key claude-manager-panel-mode-map (kbd "M")
                  #'claude-manager-create-session)
      (define-key claude-manager-panel-mode-map (kbd "H")
                  #'claude-manager-dispatch)
      (claude-manager-panel-refresh)
      (should (equal "No sessions yet. Press M to create one or H to see all the commands."
                     (claude-manager-panel-hint-test--buffer-text))))))

;;; H3 first session

(ert-deftest claude-manager-panel-hint-is-replaced-by-the-row-of-the-first-session ()
  "H3: creating a session removes the hint and leaves point on its row."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (switch-to-buffer (claude-manager-panel-open))
    (should (claude-manager-panel-hint-test--shown-p))
    (goto-char (+ (car (claude-manager-panel-hint-test--bounds)) 10))
    (let ((id (claude-manager-session-id
               (claude-manager-core-test-create "proj"))))
      (claude-manager-core-test-flush)
      (should-not (claude-manager-panel-hint-test--shown-p))
      (should (equal (list id)
                     (mapcar #'car (claude-manager-core-test-rows))))
      (with-current-buffer (claude-manager-panel-buffer)
        (should (equal id (tabulated-list-get-id)))))))

;;; H4 last session forgotten

(ert-deftest claude-manager-panel-hint-returns-when-the-last-session-is-forgotten ()
  "H4: forgetting the only session, a dead one, brings the hint back."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((session (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id session))
           (asked 0))
      (claude-manager-core-test-die session)
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--confirm)
                 (lambda (&rest _) (cl-incf asked) t)))
        (claude-manager-core-test-command-on-row
         id #'claude-manager-forget-session))
      (claude-manager-core-test-flush)
      (should (= 1 asked))
      (should (null (claude-manager-sessions)))
      (should (null (claude-manager-core-test-rows)))
      (should (equal claude-manager-panel-hint-test--text
                     (claude-manager-panel-hint-test--buffer-text))))))

;;; H5 row commands on the hint

(ert-deftest claude-manager-panel-row-commands-on-the-hint-find-no-session-and-change-nothing ()
  "H5: at the start, middle and end of the hint there is no row."
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((bounds (claude-manager-panel-hint-test--bounds))
           (text (with-current-buffer (claude-manager-panel-buffer)
                   (buffer-substring-no-properties (point-min) (point-max))))
           (file (claude-manager-core-test-file-signature))
           (boom (lambda (&rest _) (ert-fail "prompted on the hint"))))
      (cl-letf (((symbol-function 'claude-manager--read-name) boom)
                ((symbol-function 'claude-manager--read-tags) boom)
                ((symbol-function 'claude-manager--read-directory) boom)
                ((symbol-function 'claude-manager--confirm) boom))
        (dolist (position (list (car bounds)
                                (/ (+ (car bounds) (cdr bounds)) 2)
                                (cdr bounds)))
          (dolist (command '(claude-manager-visit claude-manager-rename-session
                             claude-manager-edit-tags claude-manager-kill-session
                             claude-manager-forget-session
                             claude-manager-resume-session))
            (ert-info ((format "%s at %d" command position))
              (with-current-buffer (claude-manager-panel-buffer)
                (goto-char position)
                (should-not (tabulated-list-get-id))
                (should (equal "No session on this line"
                               (cadr (should-error (call-interactively command)
                                                   :type 'user-error))))
                (should (equal text (buffer-substring-no-properties
                                     (point-min) (point-max))))))
            (should (null (claude-manager-sessions)))
            (should (equal file (claude-manager-core-test-file-signature)))))))))

;;; H6 redraws keep point

(ert-deftest claude-manager-panel-redraws-do-not-move-point-on-the-hint ()
  "H6: refreshes and the tick leave point and window point where they were."
  (claude-manager-core-test-with
    (claude-manager-startup)
    (switch-to-buffer (claude-manager-panel-open))
    (claude-manager-panel-open)
    (let ((bounds (claude-manager-panel-hint-test--bounds))
          (window (selected-window)))
      (should (eq (window-buffer window) (claude-manager-panel-buffer)))
      (should (timerp claude-manager-panel--tick-timer))
      (dolist (position (list (save-excursion
                                (goto-char (car bounds))
                                (move-to-column 10)
                                (point))
                              (point-max)))
        (ert-info ((format "position %d" position))
          (goto-char position)
          (set-window-point window position)
          (dotimes (_ 3)
            (claude-manager-panel-refresh)
            (should (= position (point)))
            (should (= position (window-point window))))
          (let ((timer claude-manager-panel--tick-timer))
            (apply (timer--function timer) (timer--args timer)))
          (should (= position (point)))
          (should (= position (window-point window)))
          (should (equal claude-manager-panel-hint-test--text
                         (claude-manager-panel-hint-test--buffer-text))))))))

;;; H7 only dead sessions

(ert-deftest claude-manager-panel-with-only-dead-sessions-shows-rows-and-no-hint ()
  "H7: a dead session is still a session."
  (claude-manager-core-test-with
    (dolist (id '("d1" "d2"))
      (claude-manager-session-register
       (make-claude-manager-session
        :id id :claude-session-id id :dir "/tmp/proj" :state 'dead
        :changed-at 900.0 :created 900.0)))
    (claude-manager-panel-open)
    (should (equal '("d1" "d2")
                   (mapcar #'car (claude-manager-core-test-rows))))
    (should-not (claude-manager-panel-hint-test--shown-p))))

;;; H8 appearance

(ert-deftest claude-manager-panel-hint-is-dimmed-and-leaves-the-buffer-read-only-and-unmodified ()
  "H8: the hint uses the `shadow' face; the panel stays a read-only view."
  (claude-manager-core-test-with
    (claude-manager-panel-open)
    (let ((beg (car (claude-manager-panel-hint-test--bounds))))
      (with-current-buffer (claude-manager-panel-buffer)
        (dotimes (i (length claude-manager-panel-hint-test--marker))
          (should (memq 'shadow
                        (ensure-list (get-char-property (+ beg i) 'face)))))
        (should buffer-read-only)
        (should-not (buffer-modified-p))))))

;;; H9 command without a key

(ert-deftest claude-manager-panel-hint-names-the-command-when-it-has-no-key ()
  "H9: with no key to create a session the hint gives the M-x form."
  (claude-manager-core-test-with
    (let ((claude-manager-panel-mode-map
           (claude-manager-panel-hint-test--map '("c"))))
      (claude-manager-panel-open)
      (should (equal (concat "No sessions yet. Press M-x claude-manager-create-session"
                             " to create one or ? to see all the commands.")
                     (claude-manager-panel-hint-test--buffer-text))))))

;;; H10 remote creation that fails

(ert-deftest claude-manager-panel-hint-returns-after-a-remote-creation-fails-its-preflight ()
  "H10: the provisional row replaces the hint; its removal brings the hint back."
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    :env '("SSH_STUB_EXIT=255")
    (claude-manager-remote-core-test-boot)
    (should (equal claude-manager-panel-hint-test--text
                   (claude-manager-panel-hint-test--buffer-text)))
    (let* ((handle (claude-manager-test-start
                     (claude-manager-create
                      (claude-manager-remote-core-test-tramp
                       (claude-manager-remote-core-test-dir "proj")))))
           (id (claude-manager-session-id (plist-get handle :value))))
      (claude-manager-panel-refresh)
      (should (equal (list id)
                     (mapcar #'car (claude-manager-core-test-rows))))
      (should-not (claude-manager-panel-hint-test--shown-p))
      (should (eq 'error
                  (car (claude-manager-core-test--await-answering handle))))
      (claude-manager-core-test-flush)
      (should (null (claude-manager-sessions)))
      (should (null (claude-manager-core-test-rows)))
      (should (equal claude-manager-panel-hint-test--text
                     (claude-manager-panel-hint-test--buffer-text))))))

(provide 'claude-manager-panel-hint-test)
;;; claude-manager-panel-hint-test.el ends here
