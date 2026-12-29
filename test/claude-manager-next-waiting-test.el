;;; claude-manager-next-waiting-test.el --- Tests for the command to the next session  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; J1-J15 and S8: `claude-manager-next-waiting'.  Sessions run on the fake backend and
;; are moved between states by their hooks.  The test clock is set before each
;; change, so the order of the panel is known.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-commands nil t)

(defconst claude-manager-next-waiting-test-none
  "No Claude session needs you")

(defconst claude-manager-next-waiting-test-no-other
  "No other Claude session needs you")

(defmacro claude-manager-next-waiting-test-with (&rest body)
  "Run BODY with startup done, in the core harness."
  (declare (indent 0))
  `(claude-manager-core-test-with
     (claude-manager-startup)
     ,@body))

;;; Windows

(defun claude-manager-next-waiting-test--windows-changed ()
  "Run the window hooks; redisplay, which would run them, is off in batch."
  (run-hook-with-args 'window-buffer-change-functions (selected-window))
  (run-hook-with-args 'window-selection-change-functions (selected-frame)))

(defun claude-manager-next-waiting-test--shown ()
  "Return the buffer of the selected window."
  (window-buffer (selected-window)))

(defun claude-manager-next-waiting-test--show (buffer)
  "Show BUFFER in the selected window, as the user would without the command."
  (switch-to-buffer buffer)
  (claude-manager-next-waiting-test--windows-changed))

(defun claude-manager-next-waiting-test--edit ()
  "Show in the selected window a buffer that belongs to no session."
  (claude-manager-next-waiting-test--show (get-buffer-create "*cm-editing*")))

(defun claude-manager-next-waiting-test--run ()
  "Run the command from the selected window; return the buffer it then shows."
  (with-current-buffer (claude-manager-next-waiting-test--shown)
    (call-interactively #'claude-manager-next-waiting))
  (claude-manager-next-waiting-test--windows-changed)
  (claude-manager-next-waiting-test--shown))

(defun claude-manager-next-waiting-test--press-a ()
  "Press `a' in the selected window; return the buffer it then shows."
  (with-current-buffer (claude-manager-next-waiting-test--shown)
    (let ((command (key-binding (kbd "a"))))
      (should (eq 'claude-manager-next-waiting command))
      (call-interactively command)))
  (claude-manager-next-waiting-test--windows-changed)
  (claude-manager-next-waiting-test--shown))

;;; Sessions

(defun claude-manager-next-waiting-test--terminal (session)
  "Return the live terminal buffer of SESSION."
  (let ((buffer (claude-manager-host-buffer
                 (claude-manager-session-handle session))))
    (should (buffer-live-p buffer))
    buffer))

(defun claude-manager-next-waiting-test--hook (session fixture time state)
  "At TIME deliver hook FIXTURE to SESSION and check that it is in STATE."
  (claude-manager-test-set-clock time)
  (claude-manager-core-test-hook session fixture)
  (should (eq state (claude-manager-session-state session))))

(defun claude-manager-next-waiting-test--ask (session time)
  "Make SESSION ask for a permission at TIME."
  (claude-manager-next-waiting-test--hook
   session "permission-request" time 'needs-permission))

(defun claude-manager-next-waiting-test--finish (session time)
  "Make SESSION finish its turn at TIME, while the user is not looking at it."
  (claude-manager-next-waiting-test--hook session "stop" time 'done))

(defmacro claude-manager-next-waiting-test-with-confirm (session &rest body)
  "Run BODY with the operation of SESSION waiting in CONFIRM."
  (declare (indent 1))
  (let ((id (make-symbol "id")))
    `(let ((,id (claude-manager-session-id ,session)))
       (unwind-protect
           (progn (claude-manager-operation-set-step ,id 'confirm)
                  ,@body)
         (claude-manager-operation-set-step ,id nil)))))

(defun claude-manager-next-waiting-test--dead (name time)
  "Create session NAME and let its process die at TIME; return it."
  (let ((session (claude-manager-core-test-create name)))
    (claude-manager-test-set-clock time)
    (claude-manager-core-test-die session)
    (claude-manager-core-test-flush)
    session))

;;; Panel

(defun claude-manager-next-waiting-test--open-panel-on (session)
  "Show the panel in the selected window with point on the row of SESSION."
  (claude-manager-core-test-flush)
  (claude-manager-next-waiting-test--show (claude-manager-panel-open))
  (let ((id (claude-manager-session-id session)))
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
      (forward-line 1))
    (should (equal id (tabulated-list-get-id)))
    (set-window-point (selected-window) (point))))

(defun claude-manager-next-waiting-test--should-be-on-row (session)
  "Check that the panel is selected, with its points on the row of SESSION."
  (let ((panel (claude-manager-panel-buffer))
        (id (claude-manager-session-id session)))
    (should panel)
    (should (eq panel (claude-manager-next-waiting-test--shown)))
    (with-current-buffer panel
      (should (equal id (tabulated-list-get-id)))
      (should (equal id (tabulated-list-get-id
                         (window-point (selected-window))))))))

;;; J1 from another buffer

(ert-deftest claude-manager-next-waiting-from-another-buffer-shows-the-permission-before-the-finished-one ()
  "J1: the selected window shows the session in PERMISSION, though newer than DONE."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((finished (claude-manager-core-test-create "finished"))
          (asking (claude-manager-core-test-create "asking"))
          (other (get-buffer-create "*cm-other*")))
      (delete-other-windows)
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--finish finished 1001.0)
      (claude-manager-next-waiting-test--ask asking 1002.0)
      (let ((side (split-window-right)))
        (set-window-buffer side other)
        (should (eq (claude-manager-next-waiting-test--terminal asking)
                    (claude-manager-next-waiting-test--run)))
        (should (eq other (window-buffer side)))))))

;;; J2 go through all

(ert-deftest claude-manager-next-waiting-goes-through-every-waiting-session-before-repeating ()
  "J2: four calls show PERMISSION, both DONE oldest first, and PERMISSION again."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((asking (claude-manager-core-test-create "asking"))
          (older (claude-manager-core-test-create "older"))
          (newer (claude-manager-core-test-create "newer")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1001.0)
      (claude-manager-next-waiting-test--finish older 1002.0)
      (claude-manager-next-waiting-test--finish newer 1003.0)
      (cl-loop for expected in (list asking older newer asking)
               for time from 1010.0
               for call from 1
               do (claude-manager-test-set-clock time)
               (ert-info ((format "call %d" call))
                 (should (eq (claude-manager-next-waiting-test--terminal expected)
                             (claude-manager-next-waiting-test--run)))))
      (should (eq 'idle (claude-manager-session-state older)))
      (should (eq 'idle (claude-manager-session-state newer))))))

;;; J3 asks again

(ert-deftest claude-manager-next-waiting-shows-a-visited-session-again-once-it-asks-again ()
  "J3: the session that asks again is shown, although it is now second in the panel."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((a (claude-manager-core-test-create "a"))
          (b (claude-manager-core-test-create "b")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask a 1001.0)
      (claude-manager-next-waiting-test--ask b 1002.0)
      (should (eq (claude-manager-next-waiting-test--terminal a)
                  (claude-manager-next-waiting-test--run)))
      (should (eq (claude-manager-next-waiting-test--terminal b)
                  (claude-manager-next-waiting-test--run)))
      (claude-manager-next-waiting-test--hook a "post-tool-use" 1003.0 'working)
      (claude-manager-next-waiting-test--ask a 1004.0)
      (claude-manager-next-waiting-test--edit)
      (should (eq (claude-manager-next-waiting-test--terminal a)
                  (claude-manager-next-waiting-test--run))))))

;;; J4 current one skipped

(ert-deftest claude-manager-next-waiting-skips-the-session-the-user-is-already-in ()
  "J4: from A's terminal, opened without the command, the calls show B, A, B."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((a (claude-manager-core-test-create "a"))
          (b (claude-manager-core-test-create "b")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask a 1001.0)
      (claude-manager-next-waiting-test--ask b 1002.0)
      (claude-manager-next-waiting-test--show
       (claude-manager-next-waiting-test--terminal a))
      (cl-loop for expected in (list b a b)
               for call from 1
               do (ert-info ((format "call %d" call))
                    (should (eq (claude-manager-next-waiting-test--terminal expected)
                                (claude-manager-next-waiting-test--run))))))))

;;; J5 new arrival

(ert-deftest claude-manager-next-waiting-shows-a-new-arrival-before-the-one-already-visited ()
  "J5: after visiting P1, a P2 that asks later is the one shown."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((p1 (claude-manager-core-test-create "p1"))
          (p2 (claude-manager-core-test-create "p2")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask p1 1001.0)
      (should (eq (claude-manager-next-waiting-test--terminal p1)
                  (claude-manager-next-waiting-test--run)))
      (claude-manager-next-waiting-test--ask p2 1002.0)
      (claude-manager-next-waiting-test--edit)
      (should (eq (claude-manager-next-waiting-test--terminal p2)
                  (claude-manager-next-waiting-test--run))))))

;;; J6 paused operation

(ert-deftest claude-manager-next-waiting-opens-the-panel-on-the-row-of-a-paused-operation ()
  "J6: with the panel closed, it is opened with point on the row in CONFIRM."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((paused (claude-manager-next-waiting-test--dead "paused" 1001.0)))
      (claude-manager-core-test-create "quiet")
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test-with-confirm paused
        (should-not (claude-manager-panel-buffer))
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)))))

(ert-deftest claude-manager-next-waiting-moves-the-point-of-an-open-panel-to-a-paused-operation ()
  "J6: with the panel open and point on another row, point goes to the row in CONFIRM."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((paused (claude-manager-next-waiting-test--dead "paused" 1001.0))
          (quiet (claude-manager-core-test-create "quiet")))
      (claude-manager-next-waiting-test-with-confirm paused
        (claude-manager-next-waiting-test--open-panel-on quiet)
        (claude-manager-next-waiting-test--edit)
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)))))

(ert-deftest claude-manager-next-waiting-reaches-a-paused-operation-that-is-not-the-first-row ()
  "J6: with a visited PERMISSION row above it, point lands on the row in CONFIRM."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((asking (claude-manager-core-test-create "asking"))
          (paused (claude-manager-next-waiting-test--dead "paused" 1002.0)))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1001.0)
      (claude-manager-next-waiting-test-with-confirm paused
        (should (eq (claude-manager-next-waiting-test--terminal asking)
                    (claude-manager-next-waiting-test--run)))
        (claude-manager-next-waiting-test--edit)
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)))))

;;; J7 CONFIRM among others

(ert-deftest claude-manager-next-waiting-counts-a-paused-operation-among-the-waiting-sessions ()
  "J7: CONFIRM, then PERMISSION, in the order of the panel, then CONFIRM again."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((paused (claude-manager-next-waiting-test--dead "paused" 1001.0))
          (asking (claude-manager-core-test-create "asking")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1002.0)
      (claude-manager-next-waiting-test-with-confirm paused
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)
        (claude-manager-next-waiting-test--edit)
        (should (eq (claude-manager-next-waiting-test--terminal asking)
                    (claude-manager-next-waiting-test--run)))
        (claude-manager-next-waiting-test--edit)
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)))))

;;; J8 no live buffer

(ert-deftest claude-manager-next-waiting-shows-the-row-of-a-finished-session-without-a-terminal ()
  "J8: a DONE session with no terminal opens the panel with point on its row."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((quiet (claude-manager-core-test-create "quiet"))
          (finished (make-claude-manager-session
                     :id (claude-manager-uuid)
                     :claude-session-id (claude-manager-uuid)
                     :dir "/tmp/a" :created 1.0 :changed-at 1001.0
                     :state 'done)))
      (claude-manager-session-register finished)
      (claude-manager-next-waiting-test--open-panel-on quiet)
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--run)
      (claude-manager-next-waiting-test--should-be-on-row finished))))

;;; A paused session whose terminal buffer is still there

(ert-deftest claude-manager-next-waiting-shows-the-row-of-a-paused-session-with-a-dead-buffer ()
  "reuse T31: a dead terminal is not one to go to, from elsewhere or from itself."
  :tags '(:integration)
  (claude-manager-core-test-with-eat
    (claude-manager-startup)
    (let* ((paused (claude-manager-core-test-create "paused"))
           (buffer (claude-manager-core-test-buffer paused)))
      (claude-manager-test-set-clock 1001.0)
      (claude-manager-core-test-end paused)
      (claude-manager-core-test-flush)
      (should (buffer-live-p buffer))
      (claude-manager-next-waiting-test-with-confirm paused
        (claude-manager-next-waiting-test--edit)
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)
        (claude-manager-next-waiting-test--show buffer)
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)))))

;;; J9 nothing pending

(defun claude-manager-next-waiting-test--should-only-say (text)
  "Run the command and check that it says TEXT and leaves the window as it was."
  (let ((window (selected-window))
        (buffer (claude-manager-next-waiting-test--shown)))
    (claude-manager-core-test-capturing-messages messages
      (claude-manager-next-waiting-test--run)
      (should (member text messages)))
    (should (eq window (selected-window)))
    (should (eq buffer (claude-manager-next-waiting-test--shown)))))

(ert-deftest claude-manager-next-waiting-says-so-when-no-session-is-waiting ()
  "J9: with only WORKING, IDLE and DEAD sessions, a message and nothing moves."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((working (claude-manager-core-test-create "working")))
      (claude-manager-core-test-create "idle")
      (claude-manager-next-waiting-test--dead "dead" 1001.0)
      (claude-manager-next-waiting-test--hook
       working "user-prompt-submit" 1002.0 'working)
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--should-only-say
       claude-manager-next-waiting-test-none))))

(ert-deftest claude-manager-next-waiting-says-so-when-there-are-no-sessions ()
  "J9: with no sessions, a message and nothing moves."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (claude-manager-next-waiting-test--edit)
    (claude-manager-next-waiting-test--should-only-say
     claude-manager-next-waiting-test-none)))

(ert-deftest claude-manager-next-waiting-from-an-empty-panel-says-that-nothing-is-waiting ()
  "J9: from the panel without rows it is a message, not an error."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (claude-manager-next-waiting-test--show (claude-manager-panel-open))
    (claude-manager-next-waiting-test--should-only-say
     claude-manager-next-waiting-test-none)))

;;; J10, J11 only the current one

(ert-deftest claude-manager-next-waiting-says-no-other-from-the-terminal-of-the-only-waiting-session ()
  "J10: in the terminal of the only session in PERMISSION, a message and nothing moves."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((asking (claude-manager-core-test-create "asking")))
      (claude-manager-core-test-create "quiet")
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1001.0)
      (claude-manager-next-waiting-test--show
       (claude-manager-next-waiting-test--terminal asking))
      (claude-manager-next-waiting-test--should-only-say
       claude-manager-next-waiting-test-no-other))))

(ert-deftest claude-manager-next-waiting-says-no-other-on-the-row-of-the-only-paused-operation ()
  "J11: called again on the only CONFIRM row, a message and point stays."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((paused (claude-manager-next-waiting-test--dead "paused" 1001.0)))
      (claude-manager-core-test-create "quiet")
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test-with-confirm paused
        (claude-manager-next-waiting-test--run)
        (claude-manager-next-waiting-test--should-be-on-row paused)
        (claude-manager-next-waiting-test--should-only-say
         claude-manager-next-waiting-test-no-other)
        (claude-manager-next-waiting-test--should-be-on-row paused)))))

;;; J12, J13 from the panel

(ert-deftest claude-manager-next-waiting-key-in-the-panel-leaves-an-idle-row-for-the-permission ()
  "J12: `a' with point on an IDLE row shows the session in PERMISSION."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((asking (claude-manager-core-test-create "asking"))
          (quiet (claude-manager-core-test-create "quiet")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1001.0)
      (claude-manager-next-waiting-test--open-panel-on quiet)
      (should (eq (claude-manager-next-waiting-test--terminal asking)
                  (claude-manager-next-waiting-test--press-a))))))

(ert-deftest claude-manager-next-waiting-key-in-the-panel-skips-the-row-at-point ()
  "J12: `a' with point on the PERMISSION row shows the DONE session."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((asking (claude-manager-core-test-create "asking"))
          (finished (claude-manager-core-test-create "finished")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1001.0)
      (claude-manager-next-waiting-test--finish finished 1002.0)
      (claude-manager-next-waiting-test--open-panel-on asking)
      (should (eq (claude-manager-next-waiting-test--terminal finished)
                  (claude-manager-next-waiting-test--press-a))))))

(ert-deftest claude-manager-next-waiting-key-visits-the-only-waiting-row-at-point ()
  "J13: `a' on the only waiting row, which has a terminal, shows that terminal."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((asking (claude-manager-core-test-create "asking")))
      (claude-manager-core-test-create "quiet")
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--ask asking 1001.0)
      (claude-manager-next-waiting-test--open-panel-on asking)
      (should (eq (claude-manager-next-waiting-test--terminal asking)
                  (claude-manager-next-waiting-test--press-a))))))

;;; J14 starts the package

(ert-deftest claude-manager-next-waiting-starts-the-package-and-loads-the-saved-sessions ()
  "J14: as the first command it loads the registry, every session dead."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-registry-save
     (list (make-claude-manager-session
            :id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
            :claude-session-id "c1a0de00-0000-4000-8000-00000000000a"
            :dir "/tmp/a" :created 1.0 :state 'working)
           (make-claude-manager-session
            :id "1a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
            :claude-session-id "c1a0de00-0000-4000-8000-00000000000b"
            :dir "/tmp/b" :created 2.0 :state 'done)))
    (claude-manager-next-waiting-test--edit)
    (should-not claude-manager-core--started)
    (claude-manager-next-waiting-test--should-only-say
     claude-manager-next-waiting-test-none)
    (should claude-manager-core--started)
    (should (equal '(dead dead)
                   (mapcar #'claude-manager-session-state
                           (claude-manager-sessions))))))

;;; J15 autoload, no global key

(ert-deftest claude-manager-next-waiting-is-autoloaded-and-has-no-global-key ()
  "J15: the command carries an autoload cookie and is bound to no global key."
  (should (commandp 'claude-manager-next-waiting))
  (with-temp-buffer
    (insert-file-contents
     (expand-file-name "../claude-manager-commands.el" claude-manager-test-dir))
    (should (re-search-forward
             "^;;;###autoload\n(\\(?:cl-\\)?defun claude-manager-next-waiting\\_>"
             nil t)))
  (should-not (where-is-internal 'claude-manager-next-waiting global-map)))

;;; S8 forms and background work

(ert-deftest claude-manager-next-waiting-visits-a-form-and-a-turn-with-tasks-but-no-running-subagent ()
  "S8: the form, the DONE with a command running and the form again."
  :tags '(:integration)
  (claude-manager-next-waiting-test-with
    (let ((form (claude-manager-core-test-create "form"))
          (finished (claude-manager-core-test-create "finished"))
          (working (claude-manager-core-test-create "working")))
      (claude-manager-next-waiting-test--edit)
      (claude-manager-next-waiting-test--hook
       form "elicitation" 1001.0 'needs-permission)
      (claude-manager-next-waiting-test--hook
       finished "stop-with-shell" 1002.0 'done)
      (claude-manager-next-waiting-test--hook
       working "stop-with-subagent" 1003.0 'working)
      (cl-loop for expected in (list form finished form)
               for time from 1010.0
               for call from 1
               do (claude-manager-test-set-clock time)
               (claude-manager-next-waiting-test--edit)
               (ert-info ((format "call %d" call))
                 (should (eq (claude-manager-next-waiting-test--terminal expected)
                             (claude-manager-next-waiting-test--run)))))
      (claude-manager-panel-open)
      (claude-manager-core-test-flush)
      (should (equal "IDLE +1"
                     (nth 0 (claude-manager-core-test-row
                             (claude-manager-session-id finished))))))))

(provide 'claude-manager-next-waiting-test)
;;; claude-manager-next-waiting-test.el ends here
