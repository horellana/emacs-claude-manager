;;; claude-manager-faces.el --- Faces of the session panel  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The faces of the panel.  Each one only inherits from a standard face and
;; fixes no color, so the theme in use decides how it looks.  They live here,
;; apart from the panel, so that the worktrees code can use them without
;; requiring the panel.

;;; Code:

(defgroup claude-manager-faces nil
  "Faces of the Claude Manager session panel."
  :group 'claude-manager
  :group 'faces)

(defface claude-manager-state-needs-permission
  '((t :inherit (error bold)))
  "Face of the PERMISSION state: the session waits for the user."
  :group 'claude-manager-faces)

(defface claude-manager-state-done
  '((t :inherit (success bold)))
  "Face of the DONE state: the session finished its turn."
  :group 'claude-manager-faces)

(defface claude-manager-state-working
  '((t :inherit default))
  "Face of the WORKING state."
  :group 'claude-manager-faces)

(defface claude-manager-state-idle
  '((t :inherit shadow))
  "Face of the IDLE state."
  :group 'claude-manager-faces)

(defface claude-manager-state-dead
  '((t :inherit shadow))
  "Face of the DEAD state."
  :group 'claude-manager-faces)

(defface claude-manager-state-lost-connection
  '((t :inherit warning))
  "Face of the DEAD (connection) state."
  :group 'claude-manager-faces)

(defface claude-manager-name-attention
  '((t :inherit bold))
  "Face of the name of a session in PERMISSION or DONE."
  :group 'claude-manager-faces)

(defface claude-manager-dead-row
  '((t :inherit shadow))
  "Face of every cell of a DEAD session."
  :group 'claude-manager-faces)

(defface claude-manager-tags
  '((t :inherit font-lock-doc-face))
  "Face of the Tags column."
  :group 'claude-manager-faces)

(defface claude-manager-elapsed
  '((t :inherit shadow))
  "Face of the Time column."
  :group 'claude-manager-faces)

(defface claude-manager-elapsed-overdue
  '((t :inherit warning))
  "Face of the Time column of a session that waited too long."
  :group 'claude-manager-faces)

(defface claude-manager-tool
  '((t :inherit font-lock-function-name-face))
  "Face of the tool column."
  :group 'claude-manager-faces)

(defface claude-manager-tool-permission
  '((t :inherit error))
  "Face of the tool column while the session waits for permission."
  :group 'claude-manager-faces)

(defface claude-manager-context-high
  '((t :inherit warning))
  "Face of the Ctx column from the low threshold."
  :group 'claude-manager-faces)

(defface claude-manager-context-critical
  '((t :inherit error))
  "Face of the Ctx column from the high threshold."
  :group 'claude-manager-faces)

(defface claude-manager-host-local
  '((t :inherit shadow))
  "Face of the Host column when the session is local."
  :group 'claude-manager-faces)

(defface claude-manager-host-remote
  '((t :inherit font-lock-constant-face))
  "Face of the Host column when the session is remote."
  :group 'claude-manager-faces)

(defface claude-manager-worktree-inside
  '((t :inherit bold))
  "Face of the mark `*' of the WT column."
  :group 'claude-manager-faces)

(defface claude-manager-unknown
  '((t :inherit warning))
  "Face of the mark `?' of the WT and Host columns."
  :group 'claude-manager-faces)

(defface claude-manager-empty
  '((t :inherit shadow))
  "Face of the empty values `—', `…' and blank cells."
  :group 'claude-manager-faces)

(provide 'claude-manager-faces)
;;; claude-manager-faces.el ends here
