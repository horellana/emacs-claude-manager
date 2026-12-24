;;; claude-manager.el --- List and manage Claude Code sessions  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Package-Requires: ((emacs "30.1") (transient "0.7") (eat "0.9"))
;; Version: 0.1.1
;; URL: https://github.com/horellana/emacs-claude-manager
;; Keywords: tools, processes

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; A panel of Claude Code sessions launched from Emacs, ordered by how much
;; they need the user's attention.

;;; Code:

(defgroup claude-manager nil
  "Manage Claude Code sessions launched from Emacs."
  :group 'tools
  :prefix "claude-manager-")

(require 'claude-manager-faces)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'claude-manager-state)
(require 'claude-manager-events)
(require 'claude-manager-naming)
(require 'claude-manager-registry)
(require 'claude-manager-hooks)
(require 'claude-manager-remote)
(require 'claude-manager-worktrees)
(require 'claude-manager-host-eat)
(require 'claude-manager-panel)
(require 'claude-manager-core)
(require 'claude-manager-commands)
(require 'claude-manager-mode-line)

(provide 'claude-manager)
;;; claude-manager.el ends here
