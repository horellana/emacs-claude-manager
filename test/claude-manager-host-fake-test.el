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

;;; A backend with no methods of its own for reusing a terminal

(ert-deftest claude-manager-host-fake-a-backend-without-its-own-restart-starts-as-usual ()
  "reuse T3: no terminal once the process ended, and restart is a plain start."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((backend (claude-manager-host-fake-create))
           (dir (claude-manager-host-contract--workdir))
           (args (list "--resume" "id"))
           (old (claude-manager-host-start backend "id" dir nil))
           (calls nil)
           (returned nil)
           (probe (lambda (start &rest arguments)
                    (push arguments calls)
                    (setq returned (apply start arguments))))
           new)
      (unwind-protect
          (progn
            (claude-manager-host-contract-finish backend old 0)
            (should (claude-manager-test-wait-until
                     (lambda () (not (claude-manager-host-live-p old)))))
            (claude-manager-test-settle)
            (should-not (claude-manager-host-last-buffer old))
            (advice-add 'claude-manager-host-start :around probe)
            (setq new (claude-manager-host-restart backend old "id" dir args))
            (should (equal (list (list backend "id" dir args)) calls))
            (should returned)
            (should (eq returned new))
            (should (claude-manager-host-live-p new)))
        (advice-remove 'claude-manager-host-start probe)
        (claude-manager-host-kill old)
        (when new (claude-manager-host-kill new))))))

;;; claude-manager-host-fake-test.el ends here
