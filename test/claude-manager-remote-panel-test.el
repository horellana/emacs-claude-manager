;;; claude-manager-remote-panel-test.el --- Remote entries in the panel  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T75, T76 (task 6.2): a registry with remote (TRAMP) entries opens in the
;; panel as dead rows without any network access.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-commands nil t)

(defun claude-manager-remote-panel-test--save-remote-entries ()
  "Write a registry file with two remote sessions, \"api\" and a titled one."
  (claude-manager-registry-save
   (list (make-claude-manager-session
          :id "r1" :claude-session-id "c1" :dir "/ssh:mac:/Users/hector/proyecto"
          :name "api" :tags '("proyecto") :created 1700000000.0 :state 'idle)
         (make-claude-manager-session
          :id "r2" :claude-session-id "c2" :dir "/ssh:u@mac#2222:/Users/hector/otro"
          :title "Titulo" :tags '("otro") :created 1700000001.0 :state 'idle))))

(ert-deftest claude-manager-remote-panel-startup-lists-remote-entries-as-dead-rows-without-tramp ()
  "T75: with tramp-mode off, startup and the panel show DEAD rows, named api."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-remote-panel-test--save-remote-entries)
    (let ((tramp-mode nil))
      (claude-manager-startup)
      (claude-manager-panel-open)
      (claude-manager-core-test-flush)
      (let ((r1 (claude-manager-core-test-row "r1"))
            (r2 (claude-manager-core-test-row "r2")))
        (should (equal "DEAD" (nth 0 r1)))
        (should (equal "api" (nth 1 r1)))
        (should (equal "DEAD" (nth 0 r2)))
        (should (equal "Titulo" (nth 1 r2)))
        (should (equal "mac" (nth 8 r1)))
        (should (equal "mac" (nth 8 r2)))))))

(ert-deftest claude-manager-remote-panel-opening-with-remote-entries-never-touches-the-network ()
  "T76: with tramp-mode on and ssh pointed at a sleeping stub, the panel opens
fast, the stub is never called and no TRAMP connection exists."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-remote-test-with
      :env '("SSH_STUB_SLEEP=30")
      (claude-manager-remote-panel-test--save-remote-entries)
      (let ((tramp-mode t)
            (tramp-verbose 0)
            (start (float-time)))
        (save-window-excursion
          (claude-manager)
          (claude-manager-core-test-flush))
        (should (< (- (float-time) start) 0.2))
        (should (equal "DEAD" (nth 0 (claude-manager-core-test-row "r1"))))
        (should (equal "api" (nth 1 (claude-manager-core-test-row "r1"))))
        (should (equal "mac" (nth 8 (claude-manager-core-test-row "r1"))))
        (should (equal "mac" (nth 8 (claude-manager-core-test-row "r2"))))
        (should (null (claude-manager-remote-test-calls)))
        (should (null (tramp-list-connections)))))))

(provide 'claude-manager-remote-panel-test)
;;; claude-manager-remote-panel-test.el ends here
