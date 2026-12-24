;;; claude-manager-boundary-test.el --- The project does not depend on the old terminal package  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; The sessions run on the terminal backend of claude-manager-host-eat.el, which
;; uses eat alone.  The old terminal package may appear only in the two files
;; that test independence from it (the nw test and its driver) and in this
;; file, which names it to forbid it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'lisp-mnt)
(require 'claude-manager-test-helper)

(defconst claude-manager-boundary-test--root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defconst claude-manager-boundary-test--old-name
  (concat "claude" "-code")
  "Name of the old terminal package, assembled so this file does not carry it.")

(defconst claude-manager-boundary-test--allowed
  '("claude-manager-host-eat-nw-test.el"
    "claude-manager-host-eat-nw-claude-code.el")
  "Files allowed to name the old package: the independence tests.")

(defun claude-manager-boundary-test--files ()
  "Return the root *.el, the test/*.el and every file under test/bin."
  (append (directory-files claude-manager-boundary-test--root t "\\.el\\'")
          (directory-files claude-manager-test-dir t "\\.el\\'")
          (cl-remove-if-not #'file-regular-p
                            (directory-files-recursively
                             claude-manager-test-bin-dir ""))))

(ert-deftest claude-manager-boundary-no-file-names-the-old-terminal-package ()
  "No production file, test or test script mentions the old package, as a
feature, a function, a variable or a file name, except the independence tests."
  (let* ((regexp (concat (regexp-quote claude-manager-boundary-test--old-name)
                         "\\(?:[-.]\\|\\_>\\)"))
         (self (file-name-nondirectory (or load-file-name buffer-file-name
                                           "claude-manager-boundary-test.el")))
         offenders)
    (dolist (f (claude-manager-boundary-test--files))
      (let ((name (file-name-nondirectory f)))
        (unless (or (equal name self)
                    (member name claude-manager-boundary-test--allowed))
          (when (with-temp-buffer
                  (insert-file-contents-literally f)
                  (goto-char (point-min))
                  (re-search-forward regexp nil t))
            (push (file-relative-name f claude-manager-boundary-test--root)
                  offenders)))))
    (should-not offenders)))

(ert-deftest claude-manager-boundary-package-requires-eat-and-not-the-old-terminal-package ()
  "The package header asks for eat and does not ask for the old package."
  (let ((reqs (with-temp-buffer
                (insert-file-contents
                 (expand-file-name "claude-manager.el"
                                   claude-manager-boundary-test--root))
                (lm-package-requires))))
    (should reqs)
    (should (assq 'eat reqs))
    (should-not (assq (intern claude-manager-boundary-test--old-name) reqs))))

;;; claude-manager-boundary-test.el ends here
