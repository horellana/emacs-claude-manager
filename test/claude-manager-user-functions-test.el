;;; claude-manager-user-functions-test.el --- Functions chosen by the user  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; F1-F7: the package keeps the function the user chose for the name column
;; (`claude-manager-panel-name-function') and for making the terminal backend
;; (`claude-manager-default-backend-function').  Most cases depend on what is
;; loaded and in which order, so they run in a child batch Emacs with the
;; temporary HOME of the test.  Sessions are made by the fake backend or run
;; the `claude' stub, never the real `claude'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)

;;; Child Emacs runs

(defconst claude-manager-user-functions-test-root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defconst claude-manager-user-functions-test--prelude
  "(setq server-socket-dir %S
         server-name \"cmchild\" server-use-tcp nil
         load-prefer-newer t)
   (defun cm-child-cell (id)
     (with-current-buffer (claude-manager-panel-buffer)
       (save-excursion
         (goto-char (point-min))
         (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
           (forward-line 1))
         (let ((entry (tabulated-list-get-entry)))
           (and entry (substring-no-properties (aref entry 1)))))))
   (defun cm-child-session (id &rest keys)
     (apply #'make-claude-manager-session
            :id id :claude-session-id id :tags '(\"t\") :state 'idle
            :created 1.0 :changed-at 1.0 keys))"
  "Settings and helpers evaluated first in the child Emacs.")

(defun claude-manager-user-functions-test--child (body)
  "Run BODY, a string of forms, in a batch Emacs and return its last value.
The child has the temporary HOME of the enclosing test.  An error in BODY
gives (:error TEXT)."
  (let ((forms (format "(progn %s
                          (let ((print-escape-newlines t)
                                (result (condition-case err
                                            (progn %s)
                                          (error (list :error
                                                       (error-message-string err))))))
                            (princ (format \"\\nRESULT: %%S\\n\" result))
                            (kill-emacs 0)))"
                       (format claude-manager-user-functions-test--prelude
                               (claude-manager-test-make-socket-dir))
                       body)))
    (with-temp-buffer
      (let ((status (call-process
                     "timeout" nil t nil "90"
                     (expand-file-name invocation-name invocation-directory)
                     "-Q" "--batch"
                     "-L" claude-manager-user-functions-test-root
                     "-L" (directory-file-name claude-manager-test-dir)
                     "--eval" forms)))
        (goto-char (point-min))
        (unless (re-search-forward "^RESULT: \\(.*\\)$" nil t)
          (ert-fail (list "The child Emacs gave no result"
                          status (buffer-string))))
        (car (read-from-string (match-string 1)))))))

(defun claude-manager-user-functions-test--dir (name)
  "Create directory NAME inside the temporary HOME and return its path."
  (let ((dir (expand-file-name name (getenv "HOME"))))
    (make-directory dir t)
    dir))

;;; The name column

(ert-deftest claude-manager-name-function-set-before-loading-names-the-rows ()
  "F1: a name function set in the configuration is used by the first panel."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should
     (equal
      '(t "mine-s1")
      (claude-manager-user-functions-test--child
       (format
        "(defun cm-child-name (s) (concat \"mine-\" (claude-manager-session-id s)))
         (setq claude-manager-panel-name-function #'cm-child-name)
         (require 'claude-manager)
         (claude-manager-registry-save
          (list (cm-child-session \"s1\" :dir %S)))
         (claude-manager)
         (list (eq claude-manager-panel-name-function #'cm-child-name)
               (cm-child-cell \"s1\"))"
        (claude-manager-user-functions-test--dir "proj")))))))

(ert-deftest claude-manager-panel-loaded-alone-shows-name-title-or-directory ()
  "F2: with only the panel loaded, the default shows name, title or directory."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should
     (equal
      '(claude-manager-naming-effective-name "Manual" "Auto title" "cv-maker")
      (claude-manager-user-functions-test--child
       "(require 'claude-manager-panel)
        (claude-manager-session-register
         (cm-child-session \"n\" :name \"Manual\" :title \"Other\" :dir \"/tmp/x/a\"))
        (claude-manager-session-register
         (cm-child-session \"t\" :title \"Auto title\" :dir \"/tmp/x/b\"))
        (claude-manager-session-register
         (cm-child-session \"d\" :dir \"/tmp/x/cv-maker\"))
        (claude-manager-panel-open)
        (list claude-manager-panel-name-function
              (cm-child-cell \"n\")
              (cm-child-cell \"t\")
              (cm-child-cell \"d\"))")))))

(ert-deftest claude-manager-name-function-set-after-startup-is-not-replaced ()
  "F3: a function set with the panel open names the rows, also after a new start."
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-session-register
     (make-claude-manager-session :id "s1" :claude-session-id "s1"
                                  :dir "/tmp/a" :tags '("a") :name "Manual"
                                  :state 'idle :created 1.0 :changed-at 1.0))
    (claude-manager-panel-open)
    (should (equal "Manual" (substring-no-properties
                             (nth 1 (claude-manager-core-test-row "s1")))))
    (let ((mine (lambda (s) (concat "mine-" (claude-manager-session-id s)))))
      (setq claude-manager-panel-name-function mine)
      (claude-manager-panel-refresh)
      (should (equal "mine-s1" (substring-no-properties
                                (nth 1 (claude-manager-core-test-row "s1")))))
      (claude-manager-startup)
      (claude-manager-panel-refresh)
      (should (eq mine claude-manager-panel-name-function))
      (should (equal "mine-s1" (substring-no-properties
                                (nth 1 (claude-manager-core-test-row "s1"))))))))

;;; The backend function

(defconst claude-manager-user-functions-test--backend
  "(defvar cm-child-calls 0)
   (defun cm-child-backend (&rest _)
     (require 'claude-manager-host-fake)
     (setq cm-child-calls (1+ cm-child-calls))
     (claude-manager-host-fake-create))"
  "A backend function of the user, making the fake backend.")

(defconst claude-manager-user-functions-test--create
  "(claude-manager-startup)
   (let ((done nil)
         (deadline (+ (float-time) 10)))
     (claude-manager-create %S (lambda (&rest _) (setq done t)))
     (while (and (not done) (< (float-time) deadline))
       (accept-process-output nil 0.02))
     (unless done (error \"The session was not created in 10 s\")))
   (list (eq claude-manager-default-backend-function #'cm-child-backend)
         cm-child-calls
         (type-of claude-manager-backend))"
  "Forms creating a session and telling which backend function made it.")

(ert-deftest claude-manager-host-eat-loaded-alone-becomes-the-backend-function ()
  "F4: loading the terminal with no backend function declared provides one."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should
     (equal
      '(nil claude-manager-host-eat)
      (claude-manager-user-functions-test--child
       "(let ((bound (boundp 'claude-manager-default-backend-function)))
          (require 'claude-manager-host-eat)
          (list bound
                (type-of (funcall claude-manager-default-backend-function))))")))))

(ert-deftest claude-manager-backend-function-set-before-loading-makes-the-sessions ()
  "F5: a backend function set in the configuration makes the new sessions."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should
     (equal
      '(t 1 claude-manager-host-fake)
      (claude-manager-user-functions-test--child
       (concat
        claude-manager-user-functions-test--backend
        "(setq claude-manager-default-backend-function #'cm-child-backend)
         (require 'claude-manager)"
        (format claude-manager-user-functions-test--create
                (claude-manager-user-functions-test--dir "proj"))))))))

(ert-deftest claude-manager-backend-function-survives-loading-the-terminal-again ()
  "F6: loading the default terminal again keeps the function of the user."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should
     (equal
      '(t 1 claude-manager-host-fake)
      (claude-manager-user-functions-test--child
       (concat
        claude-manager-user-functions-test--backend
        "(require 'claude-manager)
         (setq claude-manager-default-backend-function #'cm-child-backend)
         (load \"claude-manager-host-eat\" nil t)"
        (format claude-manager-user-functions-test--create
                (claude-manager-user-functions-test--dir "proj"))))))))

;;; Nothing set

(ert-deftest claude-manager-without-configuration-uses-effective-names-and-eat ()
  "F7: with nothing set, rows show effective names and sessions use eat."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should
     (equal
      '(claude-manager-naming-effective-name claude-manager-host-eat)
      (claude-manager-user-functions-test--child
       "(require 'claude-manager)
        (list claude-manager-panel-name-function
              (type-of (funcall claude-manager-default-backend-function)))")))))

(provide 'claude-manager-user-functions-test)
;;; claude-manager-user-functions-test.el ends here
