;;; claude-manager-boundary-test.el --- T3: only the adapter names claude-code.el  -*- lexical-binding: t; -*-

;; Note: with no root *.el files yet this passes vacuously; it starts to bite
;; as production files appear.

;;; Code:

(require 'ert)
(require 'claude-manager-test-helper)

(ert-deftest claude-manager-boundary-only-the-adapter-names-claude-code-symbols ()
  (let* ((root (file-name-directory (directory-file-name claude-manager-test-dir)))
         (files (cl-remove-if
                 (lambda (f)
                   (equal "claude-manager-host-claude-code.el"
                          (file-name-nondirectory f)))
                 (directory-files root t "\\.el\\'")))
         offenders)
    (dolist (f files)
      (when (with-temp-buffer
              (insert-file-contents f)
              (search-forward "claude-code-" nil t))
        (push (file-name-nondirectory f) offenders)))
    (should-not offenders)))

;;; claude-manager-boundary-test.el ends here
