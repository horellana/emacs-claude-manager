;;; claude-manager-model-test.el --- Tests for the session model  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-model nil t)

(defmacro claude-manager-model-test--with-session (var &rest body)
  "Bind VAR to a fresh registered session and remove it afterwards."
  (declare (indent 1))
  `(let ((,var (make-claude-manager-session :id (claude-manager-uuid))))
     (unwind-protect
         (progn (claude-manager-session-register ,var) ,@body)
       (claude-manager-session-remove (claude-manager-session-id ,var)))))

(ert-deftest claude-manager-model-session-struct-keeps-all-fields ()
  (let ((s (make-claude-manager-session
            :id "e1" :claude-session-id "c1" :dir "/tmp/p" :name "n"
            :title "t" :tags '("a" "b") :state 'working :changed-at 12.5
            :handle 'h :created 3.0)))
    (should (equal "e1" (claude-manager-session-id s)))
    (should (equal "c1" (claude-manager-session-claude-session-id s)))
    (should (equal "/tmp/p" (claude-manager-session-dir s)))
    (should (equal "n" (claude-manager-session-name s)))
    (should (equal "t" (claude-manager-session-title s)))
    (should (equal '("a" "b") (claude-manager-session-tags s)))
    (should (eq 'working (claude-manager-session-state s)))
    (should (= 12.5 (claude-manager-session-changed-at s)))
    (should (eq 'h (claude-manager-session-handle s)))
    (should (= 3.0 (claude-manager-session-created s)))))

(ert-deftest claude-manager-model-session-fields-are-settable ()
  (let ((s (make-claude-manager-session :id "e1")))
    (setf (claude-manager-session-state s) 'needs-permission)
    (should (eq 'needs-permission (claude-manager-session-state s)))))

(ert-deftest claude-manager-model-registered-session-is-found-by-id ()
  (claude-manager-model-test--with-session s
    (should (eq s (claude-manager-session-get (claude-manager-session-id s))))
    (should (memq s (claude-manager-sessions)))))

(ert-deftest claude-manager-model-unknown-id-gives-nil ()
  (should-not (claude-manager-session-get "no-such-session")))

(ert-deftest claude-manager-model-removed-session-is-gone ()
  (claude-manager-model-test--with-session s
    (claude-manager-session-remove (claude-manager-session-id s))
    (should-not (claude-manager-session-get (claude-manager-session-id s)))
    (should-not (memq s (claude-manager-sessions)))))

(ert-deftest claude-manager-model-removing-unknown-session-does-not-error ()
  (claude-manager-session-remove "no-such-session"))

(ert-deftest claude-manager-model-registry-keeps-sessions-apart ()
  (claude-manager-model-test--with-session a
    (claude-manager-model-test--with-session b
      (should (eq a (claude-manager-session-get (claude-manager-session-id a))))
      (should (eq b (claude-manager-session-get (claude-manager-session-id b))))
      (claude-manager-session-remove (claude-manager-session-id a))
      (should-not (claude-manager-session-get (claude-manager-session-id a)))
      (should (eq b (claude-manager-session-get (claude-manager-session-id b)))))))

(ert-deftest claude-manager-model-clock-defaults-to-float-time ()
  (should (eq 'float-time (default-value 'claude-manager-clock-function)))
  (let ((before (float-time))
        (now (claude-manager-now))
        (after (float-time)))
    (should (<= before now after))))

;;; Injectable scheduler

(ert-deftest claude-manager-model-scheduler-defaults-to-run-at-time ()
  (should (eq #'run-at-time
              (default-value 'claude-manager-run-at-time-function))))

(ert-deftest claude-manager-model-run-at-delegates-to-the-scheduler-function ()
  (let* ((calls nil)
         (claude-manager-run-at-time-function
          (lambda (&rest args) (push args calls) 'the-timer))
         (fn (lambda (&rest _) nil)))
    (should (eq 'the-timer (claude-manager-run-at 7 fn 'a 2)))
    (should (equal (list (list 7 nil fn 'a 2)) calls))))

(ert-deftest claude-manager-model-real-timer-can-be-scheduled-checked-and-cancelled ()
  (let ((tm (claude-manager-run-at 60 #'ignore)))
    (unwind-protect
        (progn
          (should (memq tm timer-list))
          (should (claude-manager-timer-pending-p tm))
          (claude-manager-cancel-timer tm)
          (should-not (memq tm timer-list))
          (should-not (claude-manager-timer-pending-p tm)))
      (when (timerp tm) (cancel-timer tm))))
  (should-not (claude-manager-cancel-timer nil))
  (should-not (claude-manager-timer-pending-p nil)))

(ert-deftest claude-manager-model-now-uses-the-configured-clock ()
  (claude-manager-test-with-clock 1000.0
    (should (= 1000.0 (claude-manager-now)))
    (claude-manager-test-set-clock 1060.5)
    (should (= 1060.5 (claude-manager-now)))))

(ert-deftest claude-manager-model-uuid-is-lowercase-v4 ()
  (should (string-match-p
           "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'"
           (claude-manager-uuid))))

(ert-deftest claude-manager-model-uuids-are-unique-over-1000-calls ()
  (let ((seen (make-hash-table :test 'equal)))
    (dotimes (_ 1000)
      (let ((u (claude-manager-uuid)))
        (should (string-match-p
                 "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'" u))
        (puthash u t seen)))
    (should (= 1000 (hash-table-count seen)))))

(ert-deftest claude-manager-model-hooks-exist-and-default-to-nil ()
  (dolist (hook '(claude-manager-redraw-functions
                  claude-manager-session-event-functions))
    (should (boundp hook))
    (should (null (default-value hook)))))

(ert-deftest claude-manager-model-session-new-fields-default-to-nil-and-are-settable ()
  (let ((s (make-claude-manager-session :id "e1")))
    (should-not (claude-manager-session-tool s))
    (should-not (claude-manager-session-subagents s))
    (should-not (claude-manager-session-context s))
    (should-not (claude-manager-session-context-window s))
    (should-not (claude-manager-session-pending-tasks s)))
  (let ((s (make-claude-manager-session :id "e2" :tool "Bash"
                                        :subagents '("a1") :context 40
                                        :context-window 200000
                                        :pending-tasks 2)))
    (should (equal "Bash" (claude-manager-session-tool s)))
    (should (equal '("a1") (claude-manager-session-subagents s)))
    (should (= 40 (claude-manager-session-context s)))
    (should (= 200000 (claude-manager-session-context-window s)))
    (should (= 2 (claude-manager-session-pending-tasks s)))
    (setf (claude-manager-session-tool s) "Grep"
          (claude-manager-session-subagents s) nil
          (claude-manager-session-context s) 0
          (claude-manager-session-context-window s) 1000000
          (claude-manager-session-pending-tasks s) nil)
    (should (equal "Grep" (claude-manager-session-tool s)))
    (should-not (claude-manager-session-subagents s))
    (should (= 0 (claude-manager-session-context s)))
    (should (= 1000000 (claude-manager-session-context-window s)))
    (should-not (claude-manager-session-pending-tasks s))))

;;; Attention state: the rule the panel and the mode line indicator share

(ert-deftest claude-manager-model-attention-state-is-the-state-unless-a-confirmation-waits ()
  "T1: with no step, or a working one, the state; in CONFIRM, needs-permission."
  (claude-manager-model-test--with-session s
    (let ((id (claude-manager-session-id s)))
      (unwind-protect
          (dolist (state '(needs-permission done working idle dead))
            (setf (claude-manager-session-state s) state)
            (dolist (step '(nil starting resuming stopping))
              (claude-manager-operation-set-step id step)
              (should (equal (list state step state)
                             (list state step
                                   (claude-manager-session-attention-state s)))))
            (claude-manager-operation-set-step id 'confirm)
            (should (equal (list state 'needs-permission)
                           (list state
                                 (claude-manager-session-attention-state s)))))
        (claude-manager-operation-set-step id nil)))))

;;; claude-manager-model-test.el ends here
