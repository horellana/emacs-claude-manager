;;; claude-manager-host-fake-test.el --- Contract run for the fake backend  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'claude-manager-host-contract)
(require 'claude-manager-host-fake)

(claude-manager-host-contract-define claude-manager-host-fake
  (claude-manager-host-fake-create))

;;; claude-manager-host-fake-test.el ends here
