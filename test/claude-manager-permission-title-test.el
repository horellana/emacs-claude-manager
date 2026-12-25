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
transcript path, :size, the context window size, and :pending-agents and
:pending-tasks, the counts of the background work still running."
  (claude-manager-test-deliver
   (claude-manager-test-event-line
    (claude-manager-session-id session)
    `((hook_event_name . ,name)
      (session_id . ,(claude-manager-session-claude-session-id session))
      ,@(cl-loop for (key field) in '((:agent-id agent_id)
                                      (:tool-name tool_name)
                                      (:notification-type notification_type)
                                      (:path transcript_path)
                                      (:pending-agents pending_agents)
                                      (:pending-tasks pending_tasks))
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
  "P25: a session never marked idle; also a Claude Code that sets no title."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (cl-loop for title in '("T" "✶ T" "⠋ T" "")
             for n from 1
             do (ert-info ((format "%S" title))
                  (let ((s (claude-manager-core-test-create (format "proj%d" n))))
                    (claude-manager-permission-title-test--titles s title)
                    (claude-manager-permission-title-test--ask s)
                    (should (eq 'needs-permission
                                (claude-manager-session-state s)))
                    (claude-manager-permission-title-test--send s "PostToolUse")
                    (should (eq 'working (claude-manager-session-state s))))))))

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
    (should (eq 'needs-permission (claude-manager-session-state s)))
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

;;; Other tools while a dialog is open

(defun claude-manager-permission-title-test--fixture (session name &optional action)
  "Deliver fixture NAME for SESSION, answering with ACTION if non-nil."
  (let ((payload (claude-manager-test-fixture
                  name (claude-manager-session-claude-session-id session))))
    (claude-manager-test-deliver
     (claude-manager-test-event-line
      (claude-manager-session-id session)
      (if action
          (string-replace "\"accept\"" (json-serialize action) payload)
        payload)))))

(defun claude-manager-permission-title-test--label (session)
  "Redraw the panel and return the state cell of the row of SESSION."
  (claude-manager-core-test-flush)
  (nth 0 (claude-manager-core-test-row (claude-manager-session-id session))))

(defun claude-manager-permission-title-test--search-and-read (session reminder)
  "Open the dialog of a Read while a slow Bash of SESSION runs, then end the Bash.
The events come in the measured order.  With REMINDER non-nil, Claude Code
reminds of the dialog before the Bash ends.  The request is made at time 1100.0
and the session must stay in `needs-permission' from then on."
  (claude-manager-permission-title-test--titles session "◐ T")
  (claude-manager-permission-title-test--send session "PreToolUse" :tool-name "Bash")
  (claude-manager-permission-title-test--send session "PreToolUse" :tool-name "Read")
  (claude-manager-permission-title-test--titles session "✳ T")
  (claude-manager-test-set-clock 1100.0)
  (claude-manager-permission-title-test--send
   session "PermissionRequest" :tool-name "Read")
  (should (eq 'needs-permission (claude-manager-session-state session)))
  (when reminder
    (claude-manager-test-set-clock 1200.0)
    (claude-manager-permission-title-test--send
     session "Notification" :notification-type "permission_prompt")
    (should (eq 'needs-permission (claude-manager-session-state session))))
  (claude-manager-test-set-clock 1300.0)
  (claude-manager-permission-title-test--send
   session "PostToolUse" :tool-name "Bash")
  (should (eq 'needs-permission (claude-manager-session-state session))))

(ert-deftest claude-manager-permission-title-another-tool-ending-keeps-permission-while-the-dialog-is-open ()
  "D2: a slow Bash ends while a Read waits, with and without the reminder."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (dolist (reminder '(t nil))
      (ert-info ((format "reminder: %S" reminder))
        (let ((s (claude-manager-core-test-create
                  (if reminder "reminded" "silent"))))
          (claude-manager-permission-title-test--search-and-read s reminder)
          (should (equal "PERMISSION"
                         (claude-manager-permission-title-test--label s)))
          (should (= 1100.0 (claude-manager-session-changed-at s))))))))

(ert-deftest claude-manager-permission-title-other-tools-starting-or-failing-keep-permission-while-the-dialog-is-open ()
  "D3"
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (dolist (name '("PreToolUse" "PostToolUse" "PostToolUseFailure"))
      (ert-info (name)
        (let ((s (claude-manager-core-test-create name)))
          (claude-manager-permission-title-test--titles s "✳ T")
          (claude-manager-permission-title-test--ask s)
          (claude-manager-permission-title-test--send s name :tool-name "Read")
          (should (eq 'needs-permission (claude-manager-session-state s))))))))

(ert-deftest claude-manager-permission-title-a-form-result-keeps-permission-while-the-dialog-is-open ()
  "D3: the result of a form, with another dialog on screen."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (claude-manager-permission-title-test--send s "ElicitationResult")
    (should (eq 'needs-permission (claude-manager-session-state s)))))

(ert-deftest claude-manager-permission-title-answering-after-another-tool-ended-is-working ()
  "D4"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--search-and-read s t)
    (claude-manager-test-set-clock 1400.0)
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))
    (should (equal "WORKING" (claude-manager-permission-title-test--label s)))
    (claude-manager-test-set-clock 1500.0)
    (claude-manager-permission-title-test--send s "PostToolUse" :tool-name "Read")
    (should (eq 'working (claude-manager-session-state s)))
    (should (= 1400.0 (claude-manager-session-changed-at s)))))

(ert-deftest claude-manager-permission-title-a-subagent-tool-ending-keeps-its-dialog-until-work-resumes ()
  "D5"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send s "PostToolUse" :agent-id "a1")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-a-tool-ending-keeps-the-dialog-of-an-unknown-asker ()
  "D6: only the reminder told of the dialog."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "permission_prompt")
    (claude-manager-permission-title-test--send s "PostToolUse")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-events-that-close-a-dialog-still-leave-permission ()
  "D7: with the idle mark as the last one of the title."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (cl-loop
     for (label asker expected close) in
     `(("Stop" nil done
        ,(lambda (s) (claude-manager-permission-title-test--send s "Stop")))
       ("StopFailure" nil done
        ,(lambda (s) (claude-manager-permission-title-test--send s "StopFailure")))
       ("UserPromptSubmit" nil working
        ,(lambda (s)
           (claude-manager-permission-title-test--send s "UserPromptSubmit")))
       ("Interrupt" nil idle
        ,(lambda (s) (claude-manager-permission-title-test--send s "Interrupt")))
       ("SubagentStop of the asker" "a1" working
        ,(lambda (s)
           (claude-manager-permission-title-test--send
            s "SubagentStop" :agent-id "a1")))
       ("process exit" nil dead
        ,(lambda (s) (claude-manager-core-test-die s)))
       ("new conversation" nil working
        ,(lambda (s)
           (claude-manager-test-deliver
            (claude-manager-test-event-line
             (claude-manager-session-id s)
             '((hook_event_name . "PreToolUse")
               (session_id . "99999999-8888-4777-8666-555555555555")))))))
     for n from 1
     do (ert-info (label)
          (let ((s (claude-manager-core-test-create (format "proj%d" n))))
            (claude-manager-permission-title-test--send s "UserPromptSubmit")
            (claude-manager-permission-title-test--titles s "✳ T")
            (claude-manager-permission-title-test--ask s asker)
            (should (eq 'needs-permission (claude-manager-session-state s)))
            (funcall close s)
            (should (eq expected (claude-manager-session-state s))))))))

(ert-deftest claude-manager-permission-title-an-unmarked-title-after-the-idle-mark-leaves-the-dialog-open ()
  "D8"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--ask s)
    (claude-manager-permission-title-test--titles s "T")
    (claude-manager-permission-title-test--send s "PostToolUse")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-the-state-behind-an-open-dialog-keeps-following-the-events ()
  "D9: the turn ends and another subagent works while one waits."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send s "Stop")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "PostToolUse" :agent-id "a2")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "SubagentStop" :agent-id "a1")
    (should (eq 'working (claude-manager-session-state s)))))

;;; Forms of MCP servers

(ert-deftest claude-manager-permission-title-a-form-of-an-mcp-server-needs-permission ()
  "D10: the row keeps showing the tool that asks."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--send
     s "PreToolUse" :tool-name "mcp__form__ask_user")
    (claude-manager-core-test-flush)
    (let ((tool (nth 4 (claude-manager-core-test-row (claude-manager-session-id s)))))
      (should-not (equal "" tool))
      (claude-manager-permission-title-test--fixture s "elicitation")
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (equal "PERMISSION" (claude-manager-permission-title-test--label s)))
      (should (equal tool (nth 4 (claude-manager-core-test-row
                                  (claude-manager-session-id s))))))))

(ert-deftest claude-manager-permission-title-an-answered-form-stays-working ()
  "D11: the measured sequence of an accepted form, with its title."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--send
     s "PreToolUse" :tool-name "mcp__form__ask_user")
    (claude-manager-permission-title-test--titles s "◐ T")
    (claude-manager-permission-title-test--fixture s "elicitation")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "✳ T")))
    (claude-manager-permission-title-test--fixture
     s "notification-elicitation-dialog")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-test-set-clock 1100.0)
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))
    (claude-manager-test-set-clock 1200.0)
    (claude-manager-permission-title-test--fixture s "elicitation-result")
    (should (eq 'working (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "elicitation_response")
    (should (eq 'working (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send
     s "PostToolUse" :tool-name "mcp__form__ask_user")
    (should (eq 'working (claude-manager-session-state s)))
    (should (= 1100.0 (claude-manager-session-changed-at s)))))

(ert-deftest claude-manager-permission-title-a-form-result-ends-permission-without-a-title ()
  "D12: accepted, declined or closed."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (dolist (action '("accept" "decline" "cancel"))
      (ert-info (action)
        (claude-manager-permission-title-test--fixture s "elicitation")
        (should (eq 'needs-permission (claude-manager-session-state s)))
        (claude-manager-permission-title-test--fixture
         s "elicitation-result" action)
        (should (eq 'working (claude-manager-session-state s)))))))

(ert-deftest claude-manager-permission-title-the-reminder-of-a-form-or-address-request-needs-permission ()
  "D13: nothing but the notification arrives."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (dolist (type '("elicitation_dialog" "elicitation_url_dialog"))
      (ert-info (type)
        (let ((s (claude-manager-core-test-create type)))
          (claude-manager-permission-title-test--send s "UserPromptSubmit")
          (if (equal type "elicitation_dialog")
              (claude-manager-permission-title-test--fixture
               s "notification-elicitation-dialog")
            (claude-manager-permission-title-test--send
             s "Notification" :notification-type type))
          (should (eq 'needs-permission (claude-manager-session-state s))))))))

(ert-deftest claude-manager-permission-title-a-form-result-leaves-the-dialog-of-another-asker ()
  "D14: a form of a subagent and a permission of the main conversation."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--send s "Elicitation" :agent-id "a1")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--ask s)
    (claude-manager-permission-title-test--send
     s "ElicitationResult" :agent-id "a1")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "PostToolUse")
    (should (eq 'working (claude-manager-session-state s)))))

;; Claude Code sends no agent id with a form, also when a background subagent
;; opened it: the fixtures carry none.

(defun claude-manager-permission-title-test--form-outlives-the-turns (session)
  "Deliver the turns that end and start around an open form of SESSION.
The form must be open already.  The last event is the Stop of a turn with
nothing left running."
  (cl-loop for (name . fields)
           in '(("Stop" :pending-agents 1)
                ("UserPromptSubmit")
                ("Stop" :pending-agents 0 :pending-tasks 0))
           do (ert-info (name)
                (apply #'claude-manager-permission-title-test--send
                       session name fields)
                (should (eq 'needs-permission
                            (claude-manager-session-state session))))))

(ert-deftest claude-manager-permission-title-a-form-without-agent-id-outlives-the-turns-ending-around-it ()
  "F1: a background subagent asks while the main conversation works."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "◐ T")
    (claude-manager-permission-title-test--send s "UserPromptSubmit")
    (claude-manager-permission-title-test--fixture s "elicitation")
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "✳ T")))
    (claude-manager-permission-title-test--form-outlives-the-turns s)
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-a-form-without-agent-id-waits-for-its-result-without-a-title ()
  "F2: the turn behind the form is finished, and its result still means work."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--send s "UserPromptSubmit")
    (claude-manager-permission-title-test--fixture s "elicitation")
    (claude-manager-permission-title-test--form-outlives-the-turns s)
    (claude-manager-permission-title-test--fixture s "elicitation-result")
    (should (eq 'working (claude-manager-session-state s)))))

(ert-deftest claude-manager-permission-title-tools-and-subagents-ending-keep-a-form-open-without-a-title ()
  "F3: none of these events answers a form."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (cl-loop
     for (name agent) in '(("PreToolUse" nil)
                           ("PostToolUse" nil)
                           ("PostToolUseFailure" nil)
                           ("PreToolUse" "a1")
                           ("PostToolUse" "a1")
                           ("PostToolUseFailure" "a1")
                           ("SubagentStop" "a1"))
     for n from 1
     do (ert-info ((format "%s of %s" name (or agent "main")))
          (let ((s (claude-manager-core-test-create (format "proj%d" n))))
            (claude-manager-permission-title-test--send s "UserPromptSubmit")
            (claude-manager-permission-title-test--fixture s "elicitation")
            (claude-manager-permission-title-test--send
             s name :agent-id agent :tool-name "Read")
            (should (eq 'needs-permission (claude-manager-session-state s))))))))

(ert-deftest claude-manager-permission-title-an-interruption-exit-or-new-conversation-closes-a-form ()
  "F4"
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (cl-loop
     for (label expected close) in
     `(("Interrupt" idle
        ,(lambda (s) (claude-manager-permission-title-test--send s "Interrupt")))
       ("process exit" dead
        ,(lambda (s) (claude-manager-core-test-die s)))
       ("new conversation" working
        ,(lambda (s)
           (claude-manager-test-deliver
            (claude-manager-test-event-line
             (claude-manager-session-id s)
             '((hook_event_name . "PreToolUse")
               (session_id . "99999999-8888-4777-8666-555555555555")))))))
     for n from 1
     do (ert-info (label)
          (let ((s (claude-manager-core-test-create (format "proj%d" n))))
            (claude-manager-permission-title-test--send s "UserPromptSubmit")
            (claude-manager-permission-title-test--fixture s "elicitation")
            (should (eq 'needs-permission (claude-manager-session-state s)))
            (funcall close s)
            (should (eq expected (claude-manager-session-state s))))))))

(ert-deftest claude-manager-permission-title-a-form-and-a-permission-of-the-main-conversation-are-answered-apart ()
  "F5: whichever opens or is answered first, the other one keeps waiting."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((form (lambda (s)
                  (claude-manager-permission-title-test--fixture s "elicitation")))
          (permission (lambda (s)
                        (claude-manager-permission-title-test--ask s)))
          (result (lambda (s)
                    (claude-manager-permission-title-test--fixture
                     s "elicitation-result")))
          (tool (lambda (s)
                  (claude-manager-permission-title-test--send
                   s "PostToolUse" :tool-name "Bash")))
          (n 0))
      (dolist (opening `(("permission first" ,permission ,form)
                         ("form first" ,form ,permission)))
        (dolist (answering `(("form answered first" ,result ,tool)
                             ("tool ends first" ,tool ,result)))
          (ert-info ((format "%s, %s" (car opening) (car answering)))
            (let ((s (claude-manager-core-test-create
                      (format "proj%d" (cl-incf n)))))
              (claude-manager-permission-title-test--send s "UserPromptSubmit")
              (funcall (nth 1 opening) s)
              (funcall (nth 2 opening) s)
              (funcall (nth 1 answering) s)
              (should (eq 'needs-permission (claude-manager-session-state s)))
              (funcall (nth 2 answering) s)
              (should (eq 'working (claude-manager-session-state s))))))))))

;;; Background work behind a dialog

(ert-deftest claude-manager-permission-title-a-subagent-dialog-outlives-the-turns-ending-around-it ()
  "S1: the measured sequence of a dialog of a subagent while another one works."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--titles s "◐ T")
    (claude-manager-permission-title-test--send s "UserPromptSubmit")
    (claude-manager-permission-title-test--ask s "a1")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "Stop" :pending-agents 2)
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "✳ T")))
    (cl-loop for (name . fields)
             in '(("PreToolUse" :agent-id "a2" :tool-name "Bash")
                  ("PostToolUse" :agent-id "a2" :tool-name "Bash")
                  ("SubagentStop" :agent-id "a2")
                  ("UserPromptSubmit")
                  ("Stop" :pending-agents 1)
                  ("Notification" :notification-type "permission_prompt"))
             do (ert-info (name)
                  (apply #'claude-manager-permission-title-test--send s name fields)
                  (should (eq 'needs-permission
                              (claude-manager-session-state s)))))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-a-subagent-that-ends-without-an-answer-leaves-working-until-claude-is-idle ()
  "S2: the turn said the subagent was running, and Claude Code does not go on."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send s "Stop" :pending-agents 1)
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "PostToolUse" :agent-id "a1")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "SubagentStop" :agent-id "a1")
    (should (eq 'working (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "idle_prompt")
    (should (eq 'done (claude-manager-session-state s)))))

(ert-deftest claude-manager-permission-title-the-idle-reminder-keeps-the-dialog-of-the-main-conversation ()
  "S3"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s)
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "idle_prompt")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (should (eq 'working (claude-manager-permission-title-test--titles s "◐ T")))))

(ert-deftest claude-manager-permission-title-the-idle-reminder-keeps-the-dialog-of-a-subagent ()
  "S4: once the subagent ends, nothing is left running."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send s "Stop" :pending-agents 1)
    (claude-manager-permission-title-test--send
     s "Notification" :notification-type "idle_prompt")
    (should (eq 'needs-permission (claude-manager-session-state s)))
    (claude-manager-permission-title-test--send s "SubagentStop" :agent-id "a1")
    (should (eq 'done (claude-manager-session-state s)))))

(ert-deftest claude-manager-permission-title-pending-tasks-show-only-once-the-dialog-is-gone ()
  "S5: a form of a subagent with a command in the background."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--send s "Elicitation" :agent-id "a1")
    (claude-manager-permission-title-test--titles s "✳ T")
    (claude-manager-permission-title-test--send s "Stop" :pending-tasks 1)
    (should (equal "PERMISSION" (claude-manager-permission-title-test--label s)))
    (claude-manager-permission-title-test--send s "SubagentStop" :agent-id "a1")
    (should (equal "DONE +1" (claude-manager-permission-title-test--label s)))))

(ert-deftest claude-manager-permission-title-work-resuming-shows-no-pending-tasks ()
  "S6"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (claude-manager-permission-title-test--ask s "a1")
    (claude-manager-permission-title-test--send s "Stop" :pending-tasks 1)
    (should (eq 'needs-permission
                (claude-manager-permission-title-test--titles s "✳ T")))
    (claude-manager-permission-title-test--titles s "◐ T")
    (should (equal "WORKING" (claude-manager-permission-title-test--label s)))))

(ert-deftest claude-manager-permission-title-a-turn-ending-with-subagents-during-a-dialog-notifies-once ()
  "S7"
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let ((calls 0))
      (claude-manager-permission-title-test--titles s "✳ T")
      (claude-manager-permission-title-test--ask s "a1")
      (add-hook 'claude-manager-session-event-functions
                (lambda (_session _event) (cl-incf calls)))
      (claude-manager-permission-title-test--send s "Stop" :pending-agents 1)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (= 1 calls)))))

(ert-deftest claude-manager-permission-title-an-approved-subagent-is-working-until-the-last-turn-ends ()
  "S9: the measured sequence of an approval after the main turn ended."
  :tags '(:integration)
  (claude-manager-permission-title-test--with s
    (let (states)
      (cl-flet ((send (name &rest fields)
                  (apply #'claude-manager-permission-title-test--send s name fields)
                  (push (claude-manager-session-state s) states))
                (title (title)
                  (push (claude-manager-permission-title-test--titles s title)
                        states)))
        (title "◐ T")
        (send "UserPromptSubmit")
        (send "PermissionRequest" :agent-id "a1" :tool-name "Bash")
        (title "✳ T")
        (send "Stop" :pending-agents 1)
        (send "PreToolUse" :agent-id "a1" :tool-name "Read")
        (send "PostToolUse" :agent-id "a1" :tool-name "Read")
        (title "◐ T")
        (send "PostToolUse" :agent-id "a1" :tool-name "Bash")
        (send "SubagentStop" :agent-id "a1")
        (send "UserPromptSubmit")
        (send "Stop" :pending-agents 0 :pending-tasks 0))
      (should (equal '(idle working
                       needs-permission needs-permission needs-permission
                       needs-permission needs-permission
                       working working working working
                       done)
                     (nreverse states))))))

(provide 'claude-manager-permission-title-test)
;;; claude-manager-permission-title-test.el ends here
