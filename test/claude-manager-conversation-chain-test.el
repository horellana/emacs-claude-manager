;;; claude-manager-conversation-chain-test.el --- The chain of a local conversation  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T610-T633 of resume-background-session (task 6.1):
;;
;;   (claude-manager-naming-conversation-chain CLAUDE-ID)
;;     -> (:chain (ID...) :target ID)
;;
;; `:chain' starts with CLAUDE-ID and follows the `continued-in' entries of the
;; transcripts under ${CLAUDE_CONFIG_DIR:-$HOME/.claude}; `:target' is the id
;; to resume.  It never signals.  T610-T632 are the table of
;; claude-manager-chain-test-helper.el, shared with the preflight script.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-chain-test-helper)
(require 'claude-manager-naming nil t)

(defun claude-manager-conversation-chain-test--row (id)
  (claude-manager-test-with-env
    (claude-manager-chain-test-run-row
     id home
     (lambda (claude-id env)
       (let ((process-environment (append env process-environment)))
         (claude-manager-naming-conversation-chain claude-id))))))

(claude-manager-chain-test-define-cases
 claude-manager-conversation-chain claude-manager-conversation-chain-test--row)

(ert-deftest claude-manager-conversation-chain-returns-a-stored-id-that-is-not-a-uuid-as-it-is ()
  "T633: no error, the id is its own chain and target."
  (claude-manager-test-with-env
    (dolist (id '("not-a-uuid" "../../x" "" "*"))
      (ert-info ((format "id %S" id))
        (let ((got (claude-manager-naming-conversation-chain id)))
          (should (equal (list id) (plist-get got :chain)))
          (should (equal id (plist-get got :target))))))))

(provide 'claude-manager-conversation-chain-test)
;;; claude-manager-conversation-chain-test.el ends here
