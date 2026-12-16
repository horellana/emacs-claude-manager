;;; claude-manager.el --- List and manage Claude Code sessions  -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "31.1") (transient "0.7") (eat "0.9"))
;; Version: 0.1.0
;; Keywords: tools, processes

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

(provide 'claude-manager)
;;; claude-manager.el ends here
