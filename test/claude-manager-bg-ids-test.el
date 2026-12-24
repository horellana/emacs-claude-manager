;;; claude-manager-bg-ids-test.el --- Per-process background session ids  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; speed-up-ci-tests, D5: the conversation id and short id that the code looks
;; up in the process table (`pgrep -f') must differ between test processes
;; running in parallel.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'password-cache)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-core-test-helper)
(require 'claude-manager-remote nil t)
(require 'claude-manager-commands nil t)

(defconst claude-manager-bg-ids-test--canonical-short "51fa75a2"
  "The id that used to be fixed in the helpers and fixtures.")

(ert-deftest claude-manager-bg-ids-for-builds-a-uuid-and-its-short-id-from-the-pid ()
  (let* ((ids (claude-manager-test-bg-ids-for 4242))
         (claude-id (car ids))
         (short (cdr ids)))
    (should (string-match-p
             "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'"
             claude-id))
    (should (equal short (substring claude-id 0 8)))
    (should (string-match-p claude-manager-remote--background-id-regexp short))
    (should (equal ids (claude-manager-test-bg-ids-for 4242)))))

(ert-deftest claude-manager-bg-ids-differ-between-pids ()
  (let ((a (claude-manager-test-bg-ids-for 4242))
        (b (claude-manager-test-bg-ids-for 4243)))
    (should-not (equal (car a) (car b)))
    (should-not (equal (cdr a) (cdr b)))))

(ert-deftest claude-manager-bg-ids-of-this-process-are-the-helper-variables ()
  (let ((ids (claude-manager-test-bg-ids-for (emacs-pid))))
    (should (equal (car ids) claude-manager-test-bg-claude-id))
    (should (equal (cdr ids) claude-manager-test-bg-short-id))
    (should-not (equal claude-manager-bg-ids-test--canonical-short
                       claude-manager-test-bg-short-id))))

(ert-deftest claude-manager-bg-ids-fixtures-carry-the-per-process-ids-once-installed ()
  (dolist (fixture '("background-pretty" "blocked-null-pid" "interactive-same-session"))
    (ert-info (fixture)
      (claude-manager-test-with-env
        (claude-manager-test-agents-install (getenv "HOME") fixture)
        (let ((text (with-temp-buffer
                      (insert-file-contents
                       (expand-file-name "agents.json" (getenv "HOME")))
                      (buffer-string))))
          (should (string-search claude-manager-test-bg-short-id text))
          (should (string-search claude-manager-test-bg-claude-id text))
          (should-not (string-search claude-manager-bg-ids-test--canonical-short
                                     text))
          (should-not (string-search "6b1c-4c0e-9d3a-7f2e8a1b0c55" text)))))))

;;; T8: the remote preflight only sees this process's conversation

(ert-deftest claude-manager-bg-ids-a-remote-orphan-of-another-test-process-is-ignored ()
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let* ((other (car (claude-manager-test-bg-ids-for (1+ (emacs-pid)))))
           (id (claude-manager-uuid)))
      (claude-manager-remote-core-test-seed
       (list :id id :claude-id claude-manager-test-bg-claude-id
             :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
      (claude-manager-remote-test-agents-install "only-others")
      (let ((pgid (claude-manager-remote-test-spawn-orphan other)))
        (claude-manager-remote-core-test-ui nil t
          (let ((result (claude-manager-core-test-await-answering
                          (claude-manager-resume id))))
            (should (eq 'ok (nth 0 result)))
            ;; Another test process's orphan does not pause the resume.
            (should (= 0 (nth 3 result))))
          (should-not claude-manager-remote-core-test--confirm-prompts))
        (should (claude-manager-remote-core-test-wait-ready))
        (should (= 1 (length (claude-manager-remote-test-launch-calls))))
        (should (claude-manager-remote-test-group-alive-p pgid))))))

(ert-deftest claude-manager-bg-ids-resuming-a-seeded-session-with-only-other-conversations-asks-nothing ()
  :tags '(:integration)
  (claude-manager-remote-core-test-with
    (let ((id (claude-manager-uuid)))
      (claude-manager-remote-core-test-seed
       (list :id id :claude-id claude-manager-test-bg-claude-id
             :dir (claude-manager-remote-core-test-dir "proj") :name "api"))
      (claude-manager-remote-test-agents-install "only-others")
      (claude-manager-remote-core-test-ui nil t
        (let ((result (claude-manager-core-test-await-answering
                        (claude-manager-resume id))))
          (should (eq 'ok (nth 0 result)))
          (should (= 0 (nth 3 result))))
        (should-not claude-manager-remote-core-test--confirm-prompts))
      (should (claude-manager-remote-core-test-wait-ready))
      (should (= 1 (length (claude-manager-remote-test-launch-calls)))))))

(provide 'claude-manager-bg-ids-test)
;;; claude-manager-bg-ids-test.el ends here
