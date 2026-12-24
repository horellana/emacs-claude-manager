;;; claude-manager-test-isolation-test.el --- Test files do not load each other  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; speed-up-ci-tests, D5: every test file must run alone (one Emacs per file
;; under `make -j'), so no test/*-test.el may `require' a feature provided by
;; another test/*-test.el.  Shared code goes in test/*-helper.el modules.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-channel nil t)

(defun claude-manager-test-isolation--forms (file)
  "All the top-level forms of FILE, read without evaluating them."
  (with-temp-buffer
    (insert-file-contents file)
    (let (forms)
      (condition-case nil
          (while t (push (read (current-buffer)) forms))
        (end-of-file nil))
      (nreverse forms))))

(defun claude-manager-test-isolation--walk (form fn)
  "Call FN on FORM and on every cons inside it, at any depth."
  (when (consp form)
    (funcall fn form)
    (let ((tail form))
      (while (consp tail)
        (claude-manager-test-isolation--walk (car tail) fn)
        (setq tail (cdr tail))))))

(defun claude-manager-test-isolation--symbol-arg (form)
  "The symbol of FORM's first argument when it is a quoted symbol, else nil."
  (let ((arg (cadr form)))
    (and (consp arg) (eq (car arg) 'quote) (symbolp (cadr arg)) (cadr arg))))

(defun claude-manager-test-isolation--calls (file head)
  "Quoted-symbol arguments of every (HEAD 'SYM ...) form in FILE."
  (let (found)
    (dolist (form (claude-manager-test-isolation--forms file))
      (claude-manager-test-isolation--walk
       form
       (lambda (f)
         (when (eq (car f) head)
           (when-let* ((sym (claude-manager-test-isolation--symbol-arg f)))
             (push sym found))))))
    (nreverse found)))

(defun claude-manager-test-isolation--violations (files)
  "Strings \"FILE requires FEATURE\" for each cross-require among test FILES.
A violation is a (require 'X ...) anywhere in a file, whose X is a feature
provided by a different file of FILES."
  (let ((provided (mapcar (lambda (f)
                            (cons f (claude-manager-test-isolation--calls
                                     f 'provide)))
                          files))
        violations)
    (dolist (file files)
      (dolist (feature (claude-manager-test-isolation--calls file 'require))
        (dolist (entry provided)
          (when (and (not (equal (car entry) file))
                     (memq feature (cdr entry)))
            (push (format "%s requires %s (provided by %s)"
                          (file-name-nondirectory file) feature
                          (file-name-nondirectory (car entry)))
                  violations)))))
    (nreverse violations)))

(ert-deftest claude-manager-test-isolation-no-test-file-requires-another-test-file ()
  (let ((files (directory-files claude-manager-test-dir t "-test\\.el\\'")))
    (should (> (length files) 10))
    (should (equal nil (claude-manager-test-isolation--violations files)))))

(ert-deftest claude-manager-test-isolation-checker-flags-a-require-inside-a-test-body ()
  (claude-manager-test-with-env
    (let* ((dir (make-temp-file (expand-file-name "iso-" claude-manager-test-root) t))
           (foo (expand-file-name "claude-manager-foo-test.el" dir))
           (bar (expand-file-name "claude-manager-bar-test.el" dir))
           (ok (expand-file-name "claude-manager-ok-test.el" dir)))
      (with-temp-file foo
        (insert "(ert-deftest foo () t)\n(provide 'claude-manager-foo-test)\n"))
      (with-temp-file bar
        (insert "(ert-deftest bar ()\n"
                "  (let ((x 1))\n"
                "    (require 'claude-manager-foo-test nil t)\n"
                "    x))\n(provide 'claude-manager-bar-test)\n"))
      (with-temp-file ok
        (insert "(require 'claude-manager-test-helper)\n"
                "(require 'claude-manager-ok-test)\n"
                "(provide 'claude-manager-ok-test)\n"))
      (let ((violations (claude-manager-test-isolation--violations
                         (list foo bar ok))))
        (should (= 1 (length violations)))
        (should (string-match-p "claude-manager-bar-test\\.el" (car violations)))
        (should (string-match-p "claude-manager-foo-test" (car violations)))))))

(ert-deftest claude-manager-test-env-points-xdg-runtime-dir-at-a-short-temp-dir ()
  "T116: inside the test env XDG_RUNTIME_DIR is a private short temp dir, seen by children too."
  (let ((outside (getenv "XDG_RUNTIME_DIR")))
    (claude-manager-test-with-env
      (let ((xdg (getenv "XDG_RUNTIME_DIR")))
        (should (stringp xdg))
        (should (file-name-absolute-p xdg))
        (should (file-directory-p xdg))
        (should-not (equal xdg outside))
        (should (string-prefix-p (file-name-as-directory claude-manager-test-root)
                                 (file-name-as-directory xdg)))
        (should (string-prefix-p "/tmp/" xdg))
        (should (equal "rwx------" (substring (file-attribute-modes
                                               (file-attributes xdg))
                                              1)))
        ;; Short enough that the channel socket path fits a Unix socket address.
        (should (< (length (expand-file-name
                            "claude-manager/0123456789abcdef.sock" xdg))
                   100))
        (should (equal (expand-file-name "claude-manager" xdg)
                       (claude-manager-channel-directory)))
        (should (equal xdg
                       (with-temp-buffer
                         (call-process "sh" nil t nil "-c"
                                       "printf %s \"$XDG_RUNTIME_DIR\"")
                         (buffer-string))))))))

(ert-deftest claude-manager-test-env-unsets-claude-config-dir ()
  "T601: a CLAUDE_CONFIG_DIR of the developer reaches neither Emacs nor children."
  (let ((process-environment (cons "CLAUDE_CONFIG_DIR=/x" process-environment)))
    (claude-manager-test-with-env
      (should-not (getenv "CLAUDE_CONFIG_DIR"))
      (should (equal "unset"
                     (with-temp-buffer
                       (call-process "sh" nil t nil "-c"
                                     "printf %s \"${CLAUDE_CONFIG_DIR-unset}\"")
                       (buffer-string)))))))

(ert-deftest claude-manager-test-env-unsets-claude-job-dir ()
  "background-copy T4: a CLAUDE_JOB_DIR of the developer reaches neither Emacs nor children."
  (let ((process-environment (cons "CLAUDE_JOB_DIR=/x" process-environment)))
    (claude-manager-test-with-env
      (should-not (getenv "CLAUDE_JOB_DIR"))
      (should (equal "unset"
                     (with-temp-buffer
                       (call-process "sh" nil t nil "-c"
                                     "printf %s \"${CLAUDE_JOB_DIR-unset}\"")
                       (buffer-string)))))))


(provide 'claude-manager-test-isolation-test)
;;; claude-manager-test-isolation-test.el ends here
