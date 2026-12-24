;;; claude-manager-permission-title-test.el --- Terminal title and PERMISSION  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Claude Code marks its terminal title with "✳" while idle or asking, and with
;; "◐", "◑", "◒" or "◓" while working.  A change from the first to one of the
;; others is how an answered permission dialog shows (clear-permission-on-approval).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-commands nil t)

(defvar claude-manager-context-window-default)

;;; Harness

(defmacro claude-manager-permission-title-test--with (session &rest body)
  "Run BODY with SESSION bound to a new session of a started manager."
  (declare (indent 1))
  `(claude-manager-core-test-with
     (claude-manager-startup)
     (claude-manager-panel-open)
     (let ((,session (claude-manager-core-test-create "proj")))
       ,@body)))

(defun claude-manager-permission-title-test--send (session name &rest fields)
  "Deliver hook event NAME for SESSION.
FIELDS is a plist of :agent-id, :tool-name, :notification-type, :path, the
transcript path, and :size, the context window size."
  (claude-manager-test-deliver
   (claude-manager-test-event-line
    (claude-manager-session-id session)
    `((hook_event_name . ,name)
      (session_id . ,(claude-manager-session-claude-session-id session))
      ,@(cl-loop for (key field) in '((:agent-id agent_id)
                                      (:tool-name tool_name)
                                      (:notification-type notification_type)
                                      (:path transcript_path))
                 when (plist-get fields key)
                 collect (cons field (plist-get fields key)))
      ,@(when-let* ((size (plist-get fields :size)))
          `((context_window . ((context_window_size . ,size)))))))))

(defun claude-manager-permission-title-test--ask (session &optional agent)
  "Deliver a PermissionRequest for Bash of AGENT, or of the main conversation."
  (claude-manager-permission-title-test--send
   session "PermissionRequest" :agent-id agent :tool-name "Bash"))

(defun claude-manager-permission-title-test--titles (session &rest titles)
  "Make the terminal of SESSION report TITLES, in order; return the state left."
  (dolist (title titles)
    (claude-manager-host-fake-emit-title
     (claude-manager-session-handle session) title))
  (claude-manager-session-state session))

;;; Side effects

(ert-deftest claude-manager-permission-title-a-turn-ending-while-a-subagent-waits-updates-title-and-context ()
  "P12: the row stays in PERMISSION and the transcript is still read."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((claude-manager-context-window-default 200000))
      (claude-manager-permission-title-test--send s "UserPromptSubmit")
      (claude-manager-permission-title-test--ask s "a1")
      (claude-manager-permission-title-test--send
       s "Stop" :path claude-manager-core-test-usage-transcript)
      (claude-manager-core-test-flush 4)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (equal "Titulo con uso" (claude-manager-session-title s)))
      (should (equal 25 (claude-manager-session-context s))))))

(ert-deftest claude-manager-permission-title-a-turn-ending-while-a-subagent-waits-measures-its-window ()
  "X1: the size the Stop reports is the one Ctx is measured against."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((claude-manager-context-window-default 200000))
      (claude-manager-permission-title-test--ask s "a1")
      (claude-manager-permission-title-test--send
       s "Stop" :size 1000000 :path claude-manager-core-test-usage-transcript)
      (claude-manager-core-test-flush 4)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eql 1000000 (claude-manager-session-context-window s)))
      (should (equal "5%" (nth 6 (claude-manager-core-test-row
                                  (claude-manager-session-id s))))))))

(ert-deftest claude-manager-permission-title-a-subagent-working-during-a-dialog-leaves-the-window-size ()
  "X2: the size of the main conversation is used when its turn ends."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((claude-manager-context-window-default 200000))
      (claude-manager-permission-title-test--send s "PreToolUse" :size 1000000)
      (claude-manager-permission-title-test--ask s)
      (claude-manager-permission-title-test--send
       s "PostToolUse" :agent-id "a2" :size 200000)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (eql 1000000 (claude-manager-session-context-window s)))
      (claude-manager-permission-title-test--send
       s "Stop" :path claude-manager-core-test-usage-transcript)
      (claude-manager-core-test-flush 4)
      (should (eq 'done (claude-manager-session-state s)))
      (should (equal "5%" (nth 6 (claude-manager-core-test-row
                                  (claude-manager-session-id s))))))))

;;; The title clears PERMISSION

(ert-deftest claude-manager-permission-title-work-resuming-clears-permission-at-once ()
  "P20: the idle mark came before the hook."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-every-working-mark-clears-permission ()
  "P21: the hook came before the idle mark."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (dolist (mark '("◐" "◑" "◒" "◓"))
      (ert-info (mark)
        (claude-manager-permission-title-test--titles s "◐ T")
        (claude-manager-permission-title-test--ask s)
        (should (eq 'needs-permission
                    (claude-manager-permission-title-test--titles s "✳ T")))
        (should (eq 'working (claude-manager-permission-title-test--titles
                              s (concat mark " T"))))))))

(ert-deftest claude-manager-permission-title-a-working-mark-that-arrives-late-hides-no-dialog ()
  "P22"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "◐ T")
    (claude-manager-permission-title-test--ask s)
    (dolist (title '("◐ T" "◑ T" "✳ T"))
      (ert-info (title)
        (should (eq 'needs-permission
                    (claude-manager-permission-title-test--titles s title)))))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-a-working-mark-never-preceded-by-the-idle-one-does-nothing ()
  "P23"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s)
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-the-idle-mark-again-keeps-permission ()
  "P24: keys that answer nothing, or another dialog in the queue."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "✳ T" "✳ Other")))))

(ert-deftest claude-manager-permission-title-without-a-known-mark-the-tool-ending-clears-permission ()
  "P25: also how a Claude Code that sets no title behaves."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (dolist (title '("T" "✶ T" "⠋ T" ""))
      (ert-info ((format "%S" title))
        (claude-manager-permission-title-test--titles s "✳ T")
        (claude-manager-permission-title-test--ask s)
        (should (eq 'needs-permission
                    (claude-manager-permission-title-test--titles s title)))
        (claude-manager-permission-title-test--send s "PostToolUse")
        (should (eq 'working (claude-manager-session-state s)))))))

(ert-deftest claude-manager-permission-title-a-title-without-a-known-mark-keeps-the-idle-one-in-memory ()
  "Such a title between the idle mark and a working one changes nothing."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (dolist (title '("T" "✶ T" "⠋ T" ""))
      (ert-info ((format "%S" title))
        (claude-manager-permission-title-test--titles s "✳ T")
        (claude-manager-permission-title-test--ask s)
        (should (eq 'needs-permission
                    (claude-manager-permission-title-test--titles s title)))
        (should (eq 'working
                    (claude-manager-permission-title-test--titles s "◐ T")))))))

(ert-deftest claude-manager-permission-title-the-marks-change-nothing-outside-permission ()
  "P26"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((redraws 0))
      (claude-manager-permission-title-test--titles s "✳ T")
      (claude-manager-core-test-flush)
      (add-hook 'claude-manager-redraw-functions (lambda () (cl-incf redraws)))
      (dolist (state '(idle done working))
        (ert-info ((symbol-name state))
          (setf (claude-manager-session-state s) state
                (claude-manager-session-changed-at s) 1.0)
          (claude-manager-permission-title-test--titles s "✳ T" "◐ T")
          (claude-manager-core-test-flush)
          (should (eq state (claude-manager-session-state s)))
          (should (= 1.0 (claude-manager-session-changed-at s)))
          (should (= 0 redraws))))
      (claude-manager-core-test-die s)
      (should (eq 'dead (claude-manager-permission-title-test--titles
                         s "✳ T" "◐ T"))))))

(ert-deftest claude-manager-permission-title-work-resuming-forgets-every-waiting-dialog ()
  "P27"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--ask s "a2")
    (claude-manager-test-set-clock 1100.0)
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))
    (claude-manager-test-set-clock 1200.0)
    (claude-manager-permission-title-test--send s "PostToolUse" :agent-id "a1")
    (should (eq 'working (claude-manager-session-state s)))
    (should (= 1100.0 (claude-manager-session-changed-at s)))
    (claude-manager-permission-title-test--ask s)
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "PostToolUse")
    (should (eq 'working (claude-manager-session-state s)))))

(ert-deftest claude-manager-permission-title-work-resuming-after-a-finished-turn-is-working ()
  "P28: not the DONE of the main turn that ended while the subagent waited."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--send s "Stop")
    (should (eq 'working
                (claude-manager-permission-title-test--titles s "✳ T" "◐ T")))))

(ert-deftest claude-manager-permission-title-clearing-redraws-the-row-and-touches-nothing-else ()
  "P29: the title text is already known: no save and no rename."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((id (claude-manager-session-id s))
          (redraws 0) (saves 0) (renames 0))
      (claude-manager-permission-title-test--titles s "✳ T")
      (claude-manager-permission-title-test--ask s)
      (claude-manager-core-test-flush)
      (claude-manager-test-set-clock 1100.0)
      (add-hook 'claude-manager-redraw-functions (lambda () (cl-incf redraws)))
      (advice-add 'claude-manager-registry-save :before
                  (lambda (&rest _) (cl-incf saves))
                  '((name . cm-test-permission-save-spy)))
      (advice-add 'rename-buffer :before
                  (lambda (&rest _) (cl-incf renames))
                  '((name . cm-test-permission-rename-spy)))
      (unwind-protect
          (progn
            (claude-manager-permission-title-test--titles s "◐ T")
            (claude-manager-core-test-flush))
        (advice-remove 'rename-buffer 'cm-test-permission-rename-spy)
        (advice-remove 'claude-manager-registry-save 'cm-test-permission-save-spy))
      (should (= 1100.0 (claude-manager-session-changed-at s)))
      (should (= 1 redraws))
      (should (equal "WORKING" (nth 0 (claude-manager-core-test-row id))))
      (should (equal "Bash" (nth 4 (claude-manager-core-test-row id))))
      (should (= 0 saves))
      (should (= 0 renames)))))

(ert-deftest claude-manager-permission-title-follows-a-fast-tool-and-the-next-dialog ()
  "P30"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "PostToolUse")
    (should (eq 'working (claude-manager-session-state s)))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))
    (claude-manager-permission-title-test--ask s)
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "◑ T")))
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "✳ T")))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-the-notification-restores-a-dialog-hidden-by-mistake ()
  "P31"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "permission_prompt")
    (should (eq 'needs-permission (claude-manager-session-state s)))))

(ert-deftest claude-manager-permission-title-clears-a-permission-nobody-is-known-to-ask-for ()
  "P32"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "permission_prompt")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'working
                (claude-manager-permission-title-test--titles s "✳ T" "◐ T")))))

(ert-deftest claude-manager-permission-title-clears-a-manually-named-session-and-keeps-its-name ()
  "P33"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((id (claude-manager-session-id s)))
      (claude-manager-rename id "mio")
      (claude-manager-permission-title-test--titles s "✳ T")
      (claude-manager-permission-title-test--ask s)
      (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))
      (claude-manager-core-test-flush)
      (should (equal "WORKING" (nth 0 (claude-manager-core-test-row id))))
      (should (equal "mio" (nth 1 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-permission-title-a-resumed-process-starts-without-a-mark ()
  "P34: neither the old mark nor the old terminal clears the new dialog."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((id (claude-manager-session-id s))
          (old (claude-manager-session-handle s)))
      (claude-manager-permission-title-test--titles s "✳ T")
      (claude-manager-kill id)
      (should (claude-manager-core-test-wait-state s 'dead))
      (claude-manager-test-await (claude-manager-resume id))
      (should-not (eq old (claude-manager-session-handle s)))
      (claude-manager-permission-title-test--ask s)
      (should (eq 'needs-permission
                  (claude-manager-permission-title-test--titles s "◐ T")))
      (claude-manager-host-fake-emit-title old "✳ T")
      (claude-manager-host-fake-emit-title old "◐ T")
      (should (eq 'needs-permission (claude-manager-session-state s))))))

(ert-deftest claude-manager-permission-title-who-is-waiting-is-not-saved ()
  "P35"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((id (claude-manager-session-id s)))
      (claude-manager-permission-title-test--ask s "agent-still-waiting")
      (claude-manager-registry-save (claude-manager-sessions))
      (should (equal '(:id :claude-session-id :dir :name :title :tags :created)
                     (cl-loop for (key) on (claude-manager-core-test-saved-entry id)
                              by #'cddr collect key)))
      (should-not (string-search
                   "agent-still-waiting"
                   (car (claude-manager-core-test-file-signature))))
      (let ((loaded (claude-manager-registry-load)))
        (should (equal (list id) (mapcar #'claude-manager-session-id loaded)))
        (should (eq 'dead (claude-manager-session-state (car loaded))))))))

(provide 'claude-manager-permission-title-test)
;;; claude-manager-permission-title-test.el ends here
