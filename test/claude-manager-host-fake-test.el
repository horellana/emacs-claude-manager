;;; claude-manager-host-fake-test.el --- Contract run for the fake backend  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'claude-manager-host-contract)
(require 'claude-manager-host-fake)

(claude-manager-host-contract-define claude-manager-host-fake
  (claude-manager-host-fake-create))

;;; The optional operation of the contract

(ert-deftest claude-manager-host-fake-a-backend-without-answer-prompt-types-nothing ()
  "A handle with no method of its own: the call returns without error and sends nothing."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((handle (claude-manager-host-start
                    (claude-manager-host-fake-create) "id"
                    (claude-manager-host-contract--workdir) nil))
           (sent nil)
           (record (lambda (&rest args) (push args sent))))
      (unwind-protect
          (progn
            (advice-add 'process-send-string :before record)
            (claude-manager-host-answer-prompt
             handle "password to unlock [^\r\n]*: \\'" "secret" 30)
            (claude-manager-test-settle 0.3)
            (should-not sent)
            (should (claude-manager-host-live-p handle)))
        (advice-remove 'process-send-string record)
        (claude-manager-host-kill handle)))))

;;; claude-manager-host-fake-test.el ends here
