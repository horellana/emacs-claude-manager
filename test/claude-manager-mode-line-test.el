;;; claude-manager-mode-line-test.el --- Tests for the mode line indicator  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; `format-mode-line' returns "" under --batch, so these tests read the text
;; from `global-mode-string' itself; what Emacs renders is checked in
;; claude-manager-mode-line-nw-test.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-commands nil t)
(require 'claude-manager-mode-line nil t)

(defvar claude-manager-mode-line-mode)
(defvar claude-manager--operations)
(defvar claude-manager--operation-steps)
(defvar claude-manager--operation-errors)
(defvar claude-manager-core--confirm-timeout)
(defvar claude-manager-resume-stop-running)
(defvar global-mode-string)

(defconst claude-manager-mode-line-test--root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defvar claude-manager-mode-line-test--other "other"
  "What another package shows through a symbol of `global-mode-string'.")

;;; Harness

(defmacro claude-manager-mode-line-test--with (&rest body)
  "Run BODY in the core harness, with an empty `global-mode-string'.
The indicator is disabled at the end."
  (declare (indent 0))
  `(claude-manager-core-test-with
     (let ((global-mode-string nil)
           (claude-manager--operations (make-hash-table :test 'equal))
           (claude-manager--operation-steps (make-hash-table :test 'equal))
           (claude-manager--operation-errors (make-hash-table :test 'equal)))
       (unwind-protect (progn ,@body)
         (when (fboundp 'claude-manager-mode-line-mode)
           (claude-manager-mode-line-mode -1))))))

(defun claude-manager-mode-line-test--text ()
  "The text `global-mode-string' stands for, without the renderer.
Its string elements and the string values of its symbol elements."
  (let ((value global-mode-string))
    (mapconcat (lambda (e)
                 (cond ((stringp e) e)
                       ((and e (symbolp e) (boundp e) (stringp (symbol-value e)))
                        (symbol-value e))
                       (t "")))
               (if (listp value) value (list value))
               "")))

(defun claude-manager-mode-line-test--plain ()
  "`claude-manager-mode-line-test--text' without text properties."
  (substring-no-properties (claude-manager-mode-line-test--text)))

(defun claude-manager-mode-line-test--enable ()
  (claude-manager-mode-line-mode 1))

(defun claude-manager-mode-line-test--disable ()
  (claude-manager-mode-line-mode -1))

(defun claude-manager-mode-line-test--session (state)
  "Register a session without a process in STATE."
  (claude-manager-session-register
   (make-claude-manager-session
    :id (claude-manager-uuid) :dir (getenv "HOME") :state state
    :changed-at 1000.0 :created 1000.0)))

(defun claude-manager-mode-line-test--redraw ()
  "Schedule a redraw and run it."
  (claude-manager-events-schedule-redraw)
  (claude-manager-test-run-timers))

(defun claude-manager-mode-line-test--faces-at (text needle)
  "The faces of each character of NEEDLE in TEXT, one list per character."
  (let ((start (string-search needle text)))
    (should start)
    (cl-loop for i from start below (+ start (length needle))
             collect (ensure-list (get-text-property i 'face text)))))

;;; T2 disabled by default

(ert-deftest claude-manager-mode-line-is-disabled-by-default-and-a-permission-changes-nothing ()
  "T2: loading the package enables nothing."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (require 'claude-manager)
    (should (fboundp 'claude-manager-mode-line-mode))
    (should (boundp 'claude-manager-mode-line-mode))
    (should-not (default-value 'claude-manager-mode-line-mode))
    (claude-manager-startup)
    (setq global-mode-string (list "" "other"))
    (let ((before (copy-tree global-mode-string))
          (s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-hook s "permission-request")
      (claude-manager-core-test-flush)
      (should (eq 'needs-permission (claude-manager-session-state s)))
      (should (equal before global-mode-string)))))

;;; T3 permission with the panel closed

(ert-deftest claude-manager-mode-line-shows-a-new-permission-request-without-a-panel ()
  "T3: WORKING to PERMISSION shows at once, and no panel buffer is created."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (claude-manager-startup)
    (claude-manager-mode-line-test--enable)
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-hook s "user-prompt-submit")
      (claude-manager-core-test-flush)
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal "" (claude-manager-mode-line-test--plain)))
      (claude-manager-core-test-hook s "permission-request")
      (claude-manager-test-run-timers)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (should-not (claude-manager-panel-buffer)))))

;;; T4 paused operation

(ert-deftest claude-manager-mode-line-counts-a-session-in-confirm-as-waiting-whatever-its-state ()
  "T4: CONFIRM is one waiting, never also finished; without it, the state counts."
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--enable)
    (let* ((s (claude-manager-mode-line-test--session 'idle))
           (id (claude-manager-session-id s)))
      (dolist (case '((needs-permission " Claude !1")
                      (done " Claude ✓1")
                      (working "")
                      (idle "")
                      (dead "")))
        (pcase-let ((`(,state ,unpaused) case))
          (setf (claude-manager-session-state s) state)
          (claude-manager-operation-set-step id 'confirm)
          (claude-manager-mode-line-test--redraw)
          (should (equal (list state " Claude !1")
                         (list state (claude-manager-mode-line-test--plain))))
          (claude-manager-operation-set-step id nil)
          (claude-manager-mode-line-test--redraw)
          (should (equal (list state unpaused)
                         (list state (claude-manager-mode-line-test--plain)))))))))

;;; T5 paused operation, real flow

(defmacro claude-manager-mode-line-test--paused (id handle &rest body)
  "Pause the resume of a dead local session with a background conversation.
Bind ID to its id and HANDLE to the handle of the operation, check that the
indicator shows it waiting, then run BODY.  No redraw is scheduled by hand."
  (declare (indent 2))
  `(claude-manager-mode-line-test--with
     (claude-manager-test-with-agents-stub
       (unwind-protect
           (with-timeout (60 (ert-fail "The paused resume test took over 60 s"))
             (claude-manager-mode-line-test--enable)
             (let* ((claude-manager-resume-stop-running 'ask)
                    (session (claude-manager-core-test-create "proj"))
                    (,id (claude-manager-session-id session)))
               (setf (claude-manager-session-claude-session-id session)
                     claude-manager-test-bg-claude-id)
               (claude-manager-core-test-die session)
               (claude-manager-core-test-flush)
               (claude-manager-test-agents-install (getenv "HOME")
                                                   "background-pretty")
               (should (equal "" (claude-manager-mode-line-test--plain)))
               (let ((,handle (claude-manager-test-start
                               (claude-manager-resume ,id))))
                 (should (claude-manager-test-wait-until
                          (lambda ()
                            (eq 'confirm (claude-manager-operation-step ,id)))
                          10))
                 (claude-manager-test-run-timers)
                 (should (equal " Claude !1"
                                (claude-manager-mode-line-test--plain)))
                 ,@body)))
         (claude-manager-remote-test--cleanup (getenv "HOME"))))))

(ert-deftest claude-manager-mode-line-stops-counting-a-confirmation-answered-yes ()
  "T5: yes to the question of the paused resume: nothing waits any more."
  :tags '(:integration)
  (claude-manager-mode-line-test--paused id handle
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (claude-manager-core-test-command-on-row id #'claude-manager-resume-session))
    (claude-manager-test-run-timers)
    (should (equal "" (claude-manager-mode-line-test--plain)))
    (should (eq 'ok (car (claude-manager-test-await-handle handle))))
    (claude-manager-test-run-timers)
    (should (equal "" (claude-manager-mode-line-test--plain)))))

(ert-deftest claude-manager-mode-line-stops-counting-a-confirmation-answered-no ()
  "T5: no to the question of the paused resume."
  :tags '(:integration)
  (claude-manager-mode-line-test--paused id handle
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
      (claude-manager-core-test-command-on-row id #'claude-manager-resume-session))
    (claude-manager-test-run-timers)
    (should (eq 'declined (car (claude-manager-test-await-handle handle))))
    (should (equal "" (claude-manager-mode-line-test--plain)))))

(ert-deftest claude-manager-mode-line-stops-counting-a-confirmation-cancelled-with-k ()
  "T5: k on the paused row."
  :tags '(:integration)
  (claude-manager-mode-line-test--paused id handle
    (claude-manager-core-test-command-on-row id #'claude-manager-kill-session)
    (claude-manager-test-run-timers)
    (should-not (claude-manager-operation-step id))
    (should (equal "" (claude-manager-mode-line-test--plain)))))

(ert-deftest claude-manager-mode-line-stops-counting-a-confirmation-that-expired ()
  "T5: nobody answers until the pause expires."
  :tags '(:integration)
  (let ((claude-manager-core--confirm-timeout 60))
    (claude-manager-mode-line-test--paused id handle
      (claude-manager-test-advance-clock 61)
      (claude-manager-test-run-timers)
      (should-not (claude-manager-operation-step id))
      (should (equal "" (claude-manager-mode-line-test--plain))))))

;;; T6 waiting and finished

(ert-deftest claude-manager-mode-line-shows-waiting-then-finished-and-omits-a-zero ()
  "T6: one waiting and two finished; others are not counted."
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--enable)
    (let ((waiting (claude-manager-mode-line-test--session 'needs-permission)))
      (mapc #'claude-manager-mode-line-test--session
            '(done done working idle dead))
      (claude-manager-mode-line-test--redraw)
      (should (equal " Claude !1 ✓2" (claude-manager-mode-line-test--plain)))
      (let ((text (claude-manager-mode-line-test--text)))
        (dolist (faces (claude-manager-mode-line-test--faces-at text "!1"))
          (should (memq 'claude-manager-state-needs-permission faces)))
        (dolist (faces (claude-manager-mode-line-test--faces-at text "✓2"))
          (should (memq 'claude-manager-state-done faces))))
      (claude-manager-session-remove (claude-manager-session-id waiting))
      (claude-manager-mode-line-test--redraw)
      (should (equal " Claude ✓2" (claude-manager-mode-line-test--plain))))))

;;; T7 nothing pending after a visit

(ert-deftest claude-manager-mode-line-disappears-when-the-finished-session-is-visited ()
  "T7: visiting the only DONE session leaves nothing to show."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (claude-manager-startup)
    (claude-manager-mode-line-test--enable)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (set-window-buffer (selected-window) (get-buffer-create "*cm-other*"))
      (claude-manager-core-test-hook s "stop")
      (claude-manager-core-test-flush)
      (should (equal " Claude ✓1" (claude-manager-mode-line-test--plain)))
      (claude-manager-core-test-command-on-row id #'claude-manager-visit)
      ;; Redisplay does not run in batch: call what it would call.
      (run-hook-with-args 'window-buffer-change-functions (selected-window))
      (run-hook-with-args 'window-selection-change-functions (selected-frame))
      (claude-manager-core-test-flush)
      (should (eq 'idle (claude-manager-session-state s)))
      (should (equal "" (claude-manager-mode-line-test--plain))))))

;;; T8 session removed

(ert-deftest claude-manager-mode-line-disappears-when-the-waiting-row-is-forgotten ()
  "T8: a dead row left in CONFIRM, without an operation, is removed with x."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--enable)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (unwind-protect
          (progn
            (claude-manager-operation-set-step id 'confirm)
            (claude-manager-mode-line-test--redraw)
            (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
            (cl-letf (((symbol-function 'claude-manager--confirm)
                       (lambda (&rest _) t)))
              (claude-manager-core-test-command-on-row
               id #'claude-manager-forget-session))
            (claude-manager-test-run-timers)
            (should-not (claude-manager-session-get id))
            (should (equal "" (claude-manager-mode-line-test--plain))))
        (claude-manager-operation-set-step id nil)))))

;;; T9 session ends while waiting

(ert-deftest claude-manager-mode-line-disappears-when-the-waiting-session-ends ()
  "T9: the terminal buffer of a session in PERMISSION is killed."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--enable)
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-hook s "permission-request")
      (claude-manager-core-test-flush)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (let ((buffer (claude-manager-host-buffer
                     (claude-manager-session-handle s))))
        (should (buffer-live-p buffer))
        (kill-buffer buffer))
      (should (claude-manager-core-test-wait-state s 'dead))
      (claude-manager-test-run-timers)
      (should (equal "" (claude-manager-mode-line-test--plain))))))

;;; T10 enabling with sessions already waiting

(ert-deftest claude-manager-mode-line-is-up-to-date-as-soon-as-it-is-enabled ()
  "T10: the text is right without any timer, also when enabled again."
  (claude-manager-mode-line-test--with
    (let ((s (claude-manager-mode-line-test--session 'needs-permission)))
      (claude-manager-mode-line-test--enable)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (claude-manager-mode-line-test--disable)
      (should (equal "" (claude-manager-mode-line-test--plain)))
      (setf (claude-manager-session-state s) 'done)
      (claude-manager-mode-line-test--enable)
      (should (equal " Claude ✓1" (claude-manager-mode-line-test--plain))))))

;;; T11 enable twice, disable once

(ert-deftest claude-manager-mode-line-enabled-twice-and-disabled-once-leaves-the-others-untouched ()
  "T11: the indicator is there once; disabling removes it and nothing else."
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--session 'needs-permission)
    (dolist (initial (list nil
                           "other"
                           (list "" "other")
                           (list "" 'claude-manager-mode-line-test--other)))
      (setq global-mode-string initial)
      (let ((original (claude-manager-mode-line-test--plain))
            (label (format "%S" initial)))
        (claude-manager-mode-line-test--enable)
        (claude-manager-mode-line-test--enable)
        (should (equal (list label (concat original " Claude !1"))
                       (list label (claude-manager-mode-line-test--plain))))
        (claude-manager-mode-line-test--disable)
        (should (equal (list label original)
                       (list label (claude-manager-mode-line-test--plain))))
        ;; Another package appends while the indicator is enabled.
        (claude-manager-mode-line-test--enable)
        (should (equal (list label (concat original " Claude !1"))
                       (list label (claude-manager-mode-line-test--plain))))
        (setq global-mode-string (append global-mode-string (list " tail")))
        (claude-manager-mode-line-test--disable)
        (should (equal (list label (concat original " tail"))
                       (list label (claude-manager-mode-line-test--plain))))))))

;;; T12 disable with a redraw pending

(ert-deftest claude-manager-mode-line-stays-gone-when-disabled-with-a-redraw-pending ()
  "T12: neither the pending redraw nor a later permission brings it back."
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--enable)
    (claude-manager-mode-line-test--session 'needs-permission)
    (let ((later (claude-manager-mode-line-test--session 'working)))
      (claude-manager-mode-line-test--redraw)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (claude-manager-events-schedule-redraw)
      (claude-manager-mode-line-test--disable)
      (claude-manager-test-run-timers)
      (should (equal "" (claude-manager-mode-line-test--plain)))
      (claude-manager-events-apply later '(:name "PermissionRequest"))
      (claude-manager-test-run-timers)
      (should (eq 'needs-permission (claude-manager-session-state later)))
      (should (equal "" (claude-manager-mode-line-test--plain))))))

;;; T13 no refresh when unchanged

(ert-deftest claude-manager-mode-line-refreshes-all-mode-lines-only-when-the-text-changes ()
  "T13: redraws that leave the text as it is do not call for a mode line update."
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--enable)
    (let ((a (claude-manager-mode-line-test--session 'needs-permission))
          (b (claude-manager-mode-line-test--session 'working))
          (updates nil)
          (redraws 0))
      (claude-manager-mode-line-test--redraw)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (add-hook 'claude-manager-redraw-functions
                (lambda () (cl-incf redraws)))
      (cl-letf (((symbol-function 'force-mode-line-update)
                 (lambda (&optional all) (push all updates))))
        ;; A change of tool.
        (claude-manager-events-apply b '(:name "PreToolUse" :tool-name "Bash"))
        (claude-manager-test-run-timers)
        (should (equal "Bash" (claude-manager-session-tool b)))
        (should (= 1 redraws))
        ;; A rename.
        (claude-manager-rename (claude-manager-session-id b) "renamed")
        (claude-manager-test-run-timers)
        (should (= 2 redraws))
        ;; One stops waiting and another starts, in the same batch.
        (claude-manager-events-apply a '(:name "UserPromptSubmit"))
        (claude-manager-events-apply b '(:name "PermissionRequest"))
        (claude-manager-test-run-timers)
        (should-not (eq 'needs-permission (claude-manager-session-state a)))
        (should (eq 'needs-permission (claude-manager-session-state b)))
        (should (= 3 redraws))
        (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
        (should (null updates))
        ;; A second one waits.
        (claude-manager-events-apply a '(:name "PermissionRequest"))
        (claude-manager-test-run-timers)
        (should (equal " Claude !2" (claude-manager-mode-line-test--plain)))
        (should updates)
        (should (cl-every #'identity updates))))))

;;; T14 help text

(ert-deftest claude-manager-mode-line-help-says-in-words-what-each-number-means ()
  "T14: singular and plural, no line for a zero, how to open the panel last."
  (claude-manager-mode-line-test--with
    (dolist (case '((1 0 ("1 session waits for your answer"))
                    (2 0 ("2 sessions wait for your answer"))
                    (0 1 ("1 session finished and you have not looked at it"))
                    (0 2 ("2 sessions finished and you have not looked at them"))
                    (1 2 ("1 session waits for your answer"
                          "2 sessions finished and you have not looked at them"))
                    (2 1 ("2 sessions wait for your answer"
                          "1 session finished and you have not looked at it"))))
      (pcase-let ((`(,waiting ,finished ,lines) case))
        (claude-manager-mode-line-test--disable)
        (clrhash claude-manager--registry)
        (dotimes (_ waiting)
          (claude-manager-mode-line-test--session 'needs-permission))
        (dotimes (_ finished)
          (claude-manager-mode-line-test--session 'done))
        (claude-manager-mode-line-test--enable)
        (let* ((text (claude-manager-mode-line-test--text))
               (help (and (> (length text) 0)
                          (get-text-property 0 'help-echo text))))
          (should (stringp help))
          (dotimes (i (length text))
            (should (equal help (get-text-property i 'help-echo text))))
          (should (equal (append lines '("mouse-1: open the panel"))
                         (split-string help "\n"))))))))

;;; T15 autoload

(ert-deftest claude-manager-mode-line-mode-is-autoloaded ()
  "T15: the mode carries an autoload cookie."
  (let ((file (expand-file-name "claude-manager-mode-line.el"
                                claude-manager-mode-line-test--root)))
    (should (file-exists-p file))
    (with-temp-buffer
      (insert-file-contents file)
      (should (re-search-forward
               "^;;;###autoload\n(define-minor-mode claude-manager-mode-line-mode\\_>"
               nil t)))))

;;; A permission that was answered (clear-permission-on-approval)

(ert-deftest claude-manager-mode-line-keeps-a-waiting-permission-until-work-resumes ()
  "P36: a subagent working does not clear it; the title resuming work does."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (claude-manager-startup)
    (claude-manager-mode-line-test--enable)
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-hook s "permission-request")
      (claude-manager-test-run-timers)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (claude-manager-test-deliver
       (claude-manager-test-event-line
        (claude-manager-session-id s)
        `((hook_event_name . "PreToolUse")
          (session_id . ,(claude-manager-session-id s))
          (tool_name . "Grep")
          (agent_id . "a2"))))
      (claude-manager-test-run-timers)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (claude-manager-host-fake-emit-title (claude-manager-session-handle s) "✳ T")
      (claude-manager-test-run-timers)
      (should (equal " Claude !1" (claude-manager-mode-line-test--plain)))
      (claude-manager-host-fake-emit-title (claude-manager-session-handle s) "◐ T")
      (claude-manager-test-run-timers)
      (should (equal "" (claude-manager-mode-line-test--plain))))))

;;; Pending background work (show-pending-background-work)

(defun claude-manager-mode-line-test--end-turn (fixture)
  "Create a working session nobody looks at and end its turn with FIXTURE.
Return the session."
  (claude-manager-startup)
  (claude-manager-mode-line-test--enable)
  (let ((s (claude-manager-core-test-create "proj")))
    (set-window-buffer (selected-window) (get-buffer-create "*cm-other*"))
    (claude-manager-core-test-hook s "user-prompt-submit")
    (claude-manager-core-test-flush)
    (claude-manager-core-test-hook s fixture)
    (claude-manager-core-test-flush)
    s))

(ert-deftest claude-manager-mode-line-counts-a-finished-turn-with-a-command-running ()
  "B27: guard."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (claude-manager-mode-line-test--end-turn "stop-with-shell")
    (should (equal " Claude ✓1" (claude-manager-mode-line-test--plain)))))

(ert-deftest claude-manager-mode-line-does-not-count-a-turn-with-a-subagent-running ()
  "B27."
  :tags '(:integration)
  (claude-manager-mode-line-test--with
    (let ((s (claude-manager-mode-line-test--end-turn "stop-with-subagent")))
      (should (eq 'working (claude-manager-session-state s)))
      (should (equal "" (claude-manager-mode-line-test--plain))))))

(provide 'claude-manager-mode-line-test)
;;; claude-manager-mode-line-test.el ends here
