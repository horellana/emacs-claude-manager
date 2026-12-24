;;; claude-manager-no-blocking-test.el --- Static guards: nothing waits in Emacs' thread  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; non-blocking-session-ops, task 5 (plan T80, T83-T85).  These tests read the
;; source files with the Lisp reader, not with grep: a docstring, a comment or
;; a longer symbol (`claude-manager-remote--run-async',
;; `eat-enable-shell-command-history') must not count.
;;
;; - T83: no production file mentions a function that waits for a process or
;;   sleeps, nor one of the helpers that used to do it.
;; - T84: controls of that scanner, so T83 cannot pass by scanning nothing.
;; - T85: minibuffer prompts live only where a user command runs them.
;; - T80: a test does not use the return value of `claude-manager-create' or
;;   `claude-manager-resume' as a launched session; it goes through a callback
;;   (`claude-manager-test-launched', `claude-manager-test-await', ...).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defconst claude-manager-no-blocking-test--root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

;;; The scanner

(defun claude-manager-no-blocking-test--read-forms (text)
  "Return the top-level forms of the Lisp source TEXT."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (let (forms)
      (condition-case nil
          (while t (push (read (current-buffer)) forms))
        (end-of-file nil))
      (nreverse forms))))

(defun claude-manager-no-blocking-test--file-forms (file)
  "Return the top-level forms of FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (claude-manager-no-blocking-test--read-forms (buffer-string))))

(defun claude-manager-no-blocking-test--form-name (form)
  "Name of the top-level FORM: the defined symbol, else its head."
  (cond ((and (consp form) (symbolp (car form)) (symbolp (cadr form))
              (cadr form))
         (cadr form))
        ((consp form) (car form))
        (t form)))

(defun claude-manager-no-blocking-test--walk (x fn)
  "Call FN on every symbol inside X, at any depth, also in dotted tails."
  (cond ((symbolp x) (funcall fn x))
        ((consp x) (while (consp x)
                     (claude-manager-no-blocking-test--walk (car x) fn)
                     (setq x (cdr x)))
         (when x (claude-manager-no-blocking-test--walk x fn)))
        ((vectorp x) (mapc (lambda (e) (claude-manager-no-blocking-test--walk e fn))
                           x))))

(defun claude-manager-no-blocking-test--symbols-in (forms symbols)
  "List (NAME . SYMBOL) for each member of SYMBOLS that FORMS mention.
NAME is the name of the top-level form."
  (let (found)
    (dolist (form forms)
      (let ((name (claude-manager-no-blocking-test--form-name form)))
        (claude-manager-no-blocking-test--walk
         form (lambda (s) (when (memq s symbols) (push (cons name s) found))))))
    (nreverse found)))

(defun claude-manager-no-blocking-test--production-files ()
  "Root *.el of the package, without autoloads and package descriptors."
  (cl-remove-if (lambda (f) (string-match-p "-\\(?:autoloads\\|pkg\\)\\.el\\'" f))
                (directory-files claude-manager-no-blocking-test--root t
                                 "\\.el\\'")))

(defun claude-manager-no-blocking-test--scan-production (symbols &optional allowed)
  "Strings \"FILE: FORM: SYMBOL\" for each mention of SYMBOLS in production.
ALLOWED is an alist (FILE-NAME . FORM-NAMES) of mentions that do not count."
  (let (offenders)
    (dolist (file (claude-manager-no-blocking-test--production-files))
      (let ((base (file-name-nondirectory file)))
        (dolist (hit (claude-manager-no-blocking-test--symbols-in
                      (claude-manager-no-blocking-test--file-forms file)
                      symbols))
          (unless (memq (car hit) (cdr (assoc base allowed)))
            (push (format "%s: %s: %s" base (car hit) (cdr hit)) offenders)))))
    (nreverse offenders)))

;;; T83

(defconst claude-manager-no-blocking-test--waiting
  '(sleep-for sit-for accept-process-output call-process call-process-region
    call-process-shell-command process-file process-file-shell-command
    process-lines process-lines-ignore-status shell-command
    shell-command-on-region
    shell-command-to-string url-retrieve-synchronously read-event read-char
    read-char-exclusive discard-input
    ;; Helpers that waited, removed by task 5.2.
    claude-manager-remote--run claude-manager-core--run-claude
    claude-manager-core--local-agents claude-manager-core--local-background
    claude-manager-core--stop-local-background
    claude-manager-core--background-gone-p
    claude-manager-core--confirm-background claude-manager-core--confirm-stop)
  "Functions that wait or sleep in Emacs' thread, and the removed helpers.")

;; The only synchronous wait of the package (design D8): the local `nc -h'
;; probe for `-U', run once per nc binary (path + modification time), capped at
;; 5 s and cached.  Anything else that waits still fails.
(defconst claude-manager-no-blocking-test--allowed-waits
  '(("claude-manager-hooks.el" claude-manager-hooks--nc-unix-p))
  "Alist (FILE . FORMS) of the allowlisted waits; each needs its reason above.")

(ert-deftest claude-manager-no-production-form-waits-for-a-process-or-sleeps ()
  "T83: only the cached nc probe is allowlisted; a hit names file, form and symbol."
  (let ((files (claude-manager-no-blocking-test--production-files)))
    ;; The scan is not vacuous.
    (should (>= (length files) 10))
    (should (member "claude-manager-core.el" (mapcar #'file-name-nondirectory files)))
    (should (member "claude-manager-remote.el" (mapcar #'file-name-nondirectory files)))
    (should-not (claude-manager-no-blocking-test--scan-production
                 claude-manager-no-blocking-test--waiting
                 claude-manager-no-blocking-test--allowed-waits))
    ;; The allowlist is exactly one entry and still needed: without it the
    ;; probe is reported, so it cannot go stale or widen unnoticed.
    (should (= 1 (length claude-manager-no-blocking-test--allowed-waits)))
    (should (cl-every (lambda (h) (string-prefix-p "claude-manager-hooks.el: claude-manager-hooks--nc-unix-p: " h))
                      (claude-manager-no-blocking-test--scan-production
                       claude-manager-no-blocking-test--waiting)))
    (should (claude-manager-no-blocking-test--scan-production
             claude-manager-no-blocking-test--waiting))))

;;; T84

(defun claude-manager-no-blocking-test--scan-text (text symbols)
  "Hits of SYMBOLS in a temporary file holding TEXT, read as T83 reads files."
  (let ((file (make-temp-file "cm-scan" nil ".el" text)))
    (unwind-protect
        (claude-manager-no-blocking-test--symbols-in
         (claude-manager-no-blocking-test--file-forms file) symbols)
      (delete-file file))))

(ert-deftest claude-manager-the-blocking-scan-finds-each-way-of-naming-a-waiting-function ()
  "T84: call head, nested lambda, #' and quoted symbol are found."
  (let ((syms '(sleep-for call-process)))
    (should (equal '((a . sleep-for))
                   (claude-manager-no-blocking-test--scan-text
                    "(defun a () (sleep-for 1))" syms)))
    (should (equal '((b . sleep-for))
                   (claude-manager-no-blocking-test--scan-text
                    "(defun b () (mapc (lambda (x) (when x (sleep-for 1))) nil))"
                    syms)))
    (should (equal '((c . sleep-for))
                   (claude-manager-no-blocking-test--scan-text
                    "(defun c () (funcall #'sleep-for 1))" syms)))
    (should (equal '((d . call-process))
                   (claude-manager-no-blocking-test--scan-text
                    "(defun d () (apply 'call-process \"ls\" nil))" syms)))))

(ert-deftest claude-manager-the-blocking-scan-ignores-comments-docstrings-and-longer-symbols ()
  "T84: the word in a comment or a docstring, and look-alike symbols, do not count."
  (let ((syms '(sleep-for claude-manager-remote--run shell-command)))
    (should-not
     (claude-manager-no-blocking-test--scan-text
      (concat
       ";; this comment says (sleep-for 1) and claude-manager-remote--run\n"
       "(defun e ()\n"
       "  \"Docstring that mentions (sleep-for 1) and shell-command.\"\n"
       "  (claude-manager-remote--run-async nil \"x\" nil 1)\n"
       "  eat-enable-shell-command-history)\n")
      syms))))

;;; T85

(defconst claude-manager-no-blocking-test--prompts
  '(y-or-n-p yes-or-no-p read-passwd password-read read-string
    read-from-minibuffer completing-read read-directory-name read-file-name))

(defconst claude-manager-no-blocking-test--prompt-allowlist
  '(("claude-manager-commands.el"
     ;; The panel's readers and its confirmation: user commands ask the user.
     claude-manager--read-directory claude-manager--read-name
     claude-manager--read-tags claude-manager--confirm)
    ("claude-manager-core.el"
     ;; R answering a pause (D3): the question comes from the user's command,
     ;; never from an operation's callback.
     claude-manager-core-answer claude-manager-core--op-keychain))
  "Top-level forms that may open a minibuffer, with the reason in the comments.")

(ert-deftest claude-manager-minibuffer-prompts-appear-only-in-forms-a-user-command-runs ()
  "T85: a prompt anywhere else is reported; the scan has a control."
  (should (equal '((f . y-or-n-p))
                 (claude-manager-no-blocking-test--scan-text
                  "(defun f () (when (y-or-n-p \"x\") 1))"
                  claude-manager-no-blocking-test--prompts)))
  (should-not (claude-manager-no-blocking-test--scan-production
               claude-manager-no-blocking-test--prompts
               claude-manager-no-blocking-test--prompt-allowlist)))

;;; T80

(defconst claude-manager-no-blocking-test--launch-heads
  (list 'claude-manager-create 'claude-manager-resume))

(defconst claude-manager-no-blocking-test--await-heads
  '(claude-manager-test-await claude-manager-test-start
    claude-manager-test-launched claude-manager-core-test-await-answering
    claude-manager-core-test-late-error
    claude-manager-remote-core-test--refused-late should-error)
  "Forms whose argument is a launch call they wait for or expect to fail.")

(defconst claude-manager-no-blocking-test--lambda-takers
  '(claude-manager-remote-core-test--refused early)
  "Forms that call a lambda expecting a synchronous signal from it.")

(defun claude-manager-no-blocking-test--bare-launches (forms)
  "Return the launch calls in FORMS whose return value stands for the session.
A call is fine if it has a CALLBACK argument, or if the form around it is one
of `--await-heads', or a lambda given to one of `--lambda-takers'."
  (let (bare)
    (cl-labels
        ((head (x) (and (consp x) (symbolp (car x)) (car x)))
         (walk (x parents)
           (when (consp x)
             (when (and (memq (head x) claude-manager-no-blocking-test--launch-heads)
                        (< (length (cdr x)) 2))
               (let ((parent (head (car parents))))
                 (unless (or (memq parent claude-manager-no-blocking-test--await-heads)
                             (and (eq parent 'lambda)
                                  (memq (head (cadr parents))
                                        claude-manager-no-blocking-test--lambda-takers)))
                   (push x bare))))
             (let ((tail x))
               (while (consp tail)
                 (walk (car tail) (cons x parents))
                 (setq tail (cdr tail)))))))
      (dolist (form forms) (walk form nil)))
    (nreverse bare)))

(ert-deftest claude-manager-bare-launch-scan-reports-a-returned-session-and-accepts-the-helper ()
  "T80 control: the synthetic file is reported; with the helper it is not."
  (should (equal (list (list 'claude-manager-create 'd))
                 (claude-manager-no-blocking-test--bare-launches
                  (claude-manager-no-blocking-test--read-forms
                   "(let ((s (claude-manager-create d))) (foo s))"))))
  (should-not (claude-manager-no-blocking-test--bare-launches
               (claude-manager-no-blocking-test--read-forms
                "(let ((s (claude-manager-test-launched (claude-manager-create d)))) (foo s))")))
  (should-not (claude-manager-no-blocking-test--bare-launches
               (claude-manager-no-blocking-test--read-forms
                "(claude-manager-resume id (lambda (status s err) nil))"))))

(ert-deftest claude-manager-no-test-uses-the-return-value-of-create-or-resume-as-a-launched-session ()
  "T80: every create or resume in test/*.el goes through a callback.
Calls inside format strings run by a child Emacs are beyond the reader and are
checked in review."
  (let (offenders)
    (dolist (file (directory-files claude-manager-test-dir t "\\.el\\'"))
      (dolist (form (claude-manager-no-blocking-test--bare-launches
                     (claude-manager-no-blocking-test--file-forms file)))
        (push (format "%s: %S" (file-name-nondirectory file) form) offenders)))
    (should-not (nreverse offenders))))

(provide 'claude-manager-no-blocking-test)
;;; claude-manager-no-blocking-test.el ends here
