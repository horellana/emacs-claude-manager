;;; claude-manager-harness-test.el --- T2: the test environment guard  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Guard so that no test can touch the user's HOME or run the real `claude'.

;;; Code:

(require 'ert)
(require 'claude-manager-test-helper)

(ert-deftest claude-manager-harness-home-is-temporary-during-tests ()
  (claude-manager-test-with-env
    (let ((home (getenv "HOME")))
      (should-not (equal home claude-manager-test-real-home))
      (should (string-prefix-p (file-name-as-directory claude-manager-test-root)
                               (file-name-as-directory home)))
      (should (equal (file-name-as-directory home)
                     (file-name-as-directory (expand-file-name "~"))))
      (should (string-prefix-p claude-manager-test-root
                               (expand-file-name user-emacs-directory)))
      (should (string-prefix-p claude-manager-test-root
                               (getenv "XDG_CONFIG_HOME"))))))

(ert-deftest claude-manager-harness-claude-resolves-to-the-test-stub ()
  (claude-manager-test-with-env
    (let ((found (executable-find "claude")))
      (should found)
      (should (equal (file-truename (expand-file-name "claude" claude-manager-test-bin-dir))
                     (file-truename found))))))

(ert-deftest claude-manager-harness-claude-stub-logs-the-call-and-fails ()
  (claude-manager-test-with-env
    (let ((status (call-process "claude" nil nil nil "--session-id" "abc" "two words")))
      (should (= 1 status))
      (let ((log (expand-file-name "claude-stub.log" (getenv "HOME"))))
        (should (file-exists-p log))
        (should (string-match-p "--session-id abc two words"
                                (with-temp-buffer
                                  (insert-file-contents log)
                                  (buffer-string))))))))

;;; The fake timer queue installed by the fake clock

(defun claude-manager-harness-test--recorder (log tag)
  "Return a callback pushing TAG on the list in the cons LOG."
  (lambda (&rest _) (push tag (car log))))

(ert-deftest claude-manager-harness-fake-timer-fires-exactly-when-the-clock-reaches-it ()
  (claude-manager-test-with-clock 1000.0
    (let ((fired 0)
          (start (float-time)))
      (claude-manager-run-at 10 (lambda () (cl-incf fired)))
      (claude-manager-test-advance-clock 9.9)
      (should (= 0 fired))
      (claude-manager-test-advance-clock 0.1)
      (should (= 1 fired))
      (should (= 1010.0 (claude-manager-now)))
      (should (< (- (float-time) start) 0.1)))))

(ert-deftest claude-manager-harness-advance-fires-timers-in-due-then-scheduling-order ()
  (claude-manager-test-with-clock 1000.0
    (let ((log (list nil)))
      (dolist (spec '((30 . t30) (10 . t10) (20 . t20) (5 . a) (5 . b)))
        (claude-manager-run-at (car spec)
                               (claude-manager-harness-test--recorder
                                log (cdr spec))))
      (claude-manager-test-advance-clock 40)
      (should (equal '(a b t10 t20 t30) (reverse (car log)))))))

(ert-deftest claude-manager-harness-clock-reads-the-due-time-inside-a-fired-callback ()
  (claude-manager-test-with-clock 1000.0
    (let ((seen nil))
      (claude-manager-run-at 10 (lambda () (setq seen (claude-manager-now))))
      (claude-manager-test-advance-clock 40)
      (should (= 1010.0 seen))
      (should (= 1040.0 (claude-manager-now))))))

(ert-deftest claude-manager-harness-cancelled-timer-never-fires-and-is-no-longer-pending ()
  (claude-manager-test-with-clock 1000.0
    (let* ((fired nil)
           (cancelled (claude-manager-run-at 10 (lambda () (push 'cancelled fired))))
           (normal (claude-manager-run-at 20 (lambda () (push 'normal fired)))))
      (should (claude-manager-timer-pending-p cancelled))
      (claude-manager-cancel-timer cancelled)
      (should-not (claude-manager-timer-pending-p cancelled))
      (should (claude-manager-timer-pending-p normal))
      (claude-manager-test-advance-clock 30)
      (should (equal '(normal) fired))
      (should-not (claude-manager-timer-pending-p normal)))))

(ert-deftest claude-manager-harness-timer-scheduled-by-a-fired-timer-fires-in-the-same-advance-if-due ()
  (claude-manager-test-with-clock 1000.0
    (let ((fired nil))
      (claude-manager-run-at
       10 (lambda ()
            (claude-manager-run-at 5 (lambda () (push (claude-manager-now) fired)))
            (claude-manager-run-at 50 (lambda () (push (claude-manager-now) fired)))))
      (claude-manager-test-advance-clock 40)
      (should (equal '(1015.0) fired))
      (claude-manager-test-advance-clock 20)
      (should (equal '(1060.0 1015.0) fired)))))

(ert-deftest claude-manager-harness-fake-timer-passes-its-arguments-to-the-callback ()
  (claude-manager-test-with-clock 1000.0
    (let ((got nil))
      (claude-manager-run-at 1 (lambda (&rest args) (setq got args)) 'x 2)
      (claude-manager-test-advance-clock 1)
      (should (equal '(x 2) got)))))

(ert-deftest claude-manager-harness-set-clock-fires-nothing-and-run-timers-fires-the-due-ones ()
  (claude-manager-test-with-clock 1000.0
    (let ((fired 0)
          tm)
      (setq tm (claude-manager-run-at 10 (lambda () (cl-incf fired))))
      (claude-manager-test-set-clock 2000.0)
      (should (= 0 fired))
      (should (claude-manager-timer-pending-p tm))
      (claude-manager-test-run-timers)
      (should (= 1 fired))
      (should (= 2000.0 (claude-manager-now))))))

(ert-deftest claude-manager-harness-run-timers-fires-due-fake-timers-one-round-at-a-time ()
  (claude-manager-test-with-clock 1000.0
    (let ((log nil))
      (claude-manager-run-at 0 (lambda ()
                                 (push 'zero log)
                                 (claude-manager-run-at 0 (lambda () (push 'nested log)))))
      (claude-manager-run-at 10 (lambda () (push 'future log)))
      (claude-manager-test-run-timers)
      (should (equal '(zero) log))
      (claude-manager-test-run-timers)
      (should (equal '(nested zero) log))
      (should (= 1000.0 (claude-manager-now)))
      (claude-manager-test-set-clock 1010.0)
      (claude-manager-test-run-timers)
      (should (equal '(future nested zero) log)))))

(ert-deftest claude-manager-harness-wait-until-and-settle-run-due-fake-timers-without-moving-the-clock ()
  (claude-manager-test-with-clock 1000.0
    (let ((fired nil)
          (second nil)
          (start (float-time)))
      (claude-manager-run-at 0 (lambda () (setq fired t)))
      (should (claude-manager-test-wait-until (lambda () fired) 1))
      (should (< (- (float-time) start) 0.5))
      (claude-manager-run-at 0 (lambda () (setq second t)))
      (claude-manager-test-settle 0.05)
      (should second)
      (should (= 1000.0 (claude-manager-now))))))

(ert-deftest claude-manager-harness-pending-fake-timer-is-inert-after-the-clock-scope-exits ()
  (let ((before (copy-sequence timer-list))
        (fired nil)
        tm)
    (claude-manager-test-with-clock 1000.0
      (setq tm (claude-manager-run-at 10 (lambda () (setq fired t)))))
    (should (eq #'run-at-time claude-manager-run-at-time-function))
    (claude-manager-test-settle 0.05)
    (claude-manager-test-run-timers)
    (should-not fired)
    (should (equal before timer-list))
    (should-not (claude-manager-timer-pending-p tm))
    (claude-manager-cancel-timer tm)))

(ert-deftest claude-manager-harness-real-timers-scope-schedules-on-the-real-timer-list ()
  (claude-manager-test-with-clock 1000.0
    (let (real)
      (claude-manager-test-with-real-timers
        (setq real (claude-manager-run-at 60 #'ignore))
        (unwind-protect
            (progn
              (should (memq real timer-list))
              (should-not (cl-find #'ignore (claude-manager-test-fake-timers)
                                   :key #'cadr))
              (should (= 1000.0 (claude-manager-now)))
              (claude-manager-cancel-timer real)
              (should-not (memq real timer-list)))
          (when (timerp real) (cancel-timer real))))
      (let ((fake (claude-manager-run-at 60 #'ignore)))
        (should-not (memq fake timer-list))
        (should (cl-find #'ignore (claude-manager-test-fake-timers)
                         :key #'cadr))))))

(ert-deftest claude-manager-harness-advance-rejects-negative-time-and-negative-delay-is-due-now ()
  (claude-manager-test-with-clock 1000.0
    (should-error (claude-manager-test-advance-clock -1))
    (let ((fired nil))
      (claude-manager-run-at -5 (lambda () (setq fired t)))
      (should-not fired)
      (claude-manager-test-run-timers)
      (should fired))))

(ert-deftest claude-manager-harness-failing-fake-callback-does-not-stop-the-other-timers ()
  (claude-manager-test-with-clock 1000.0
    (let ((fired nil))
      (claude-manager-run-at 1 (lambda () (error "Boom in advance")))
      (claude-manager-run-at 2 (lambda () (push 'after-advance fired)))
      (claude-manager-test-advance-clock 5)
      (should (equal '(after-advance) fired))
      (claude-manager-run-at 0 (lambda () (error "Boom in run-timers")))
      (claude-manager-run-at 0 (lambda () (push 'after-run fired)))
      (claude-manager-test-run-timers)
      (should (equal '(after-run after-advance) fired)))))

(ert-deftest claude-manager-harness-fake-timers-lists-pending-entries-in-due-order ()
  (should-not (claude-manager-test-fake-timers))
  (claude-manager-test-with-clock 1000.0
    (should-not (claude-manager-test-fake-timers))
    (let ((f30 (lambda (&rest _) nil))
          (f10 (lambda (&rest _) nil))
          (f20 (lambda (&rest _) nil)))
      (claude-manager-run-at 30 f30)
      (claude-manager-run-at 10 f10 'a 'b)
      (claude-manager-run-at 20 f20)
      (should (equal (list (list 1010.0 f10 'a 'b)
                           (list 1020.0 f20)
                           (list 1030.0 f30))
                     (claude-manager-test-fake-timers)))
      (claude-manager-test-advance-clock 100)
      (should-not (claude-manager-test-fake-timers)))))

;;; claude-manager-harness-test.el ends here
