;;; claude-manager-test-await-test.el --- Tests of the await helper  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; non-blocking-session-ops, slice 1 (task 2.3, plan T1-T6): the helper
;; `claude-manager-test-await' of claude-manager-test-helper.el drives an
;; operation that ends in a callback.  There is no production code here: the
;; operations under test are made up by this file.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-model nil t)
(require 'claude-manager-remote nil t)

(defun claude-manager-test-await-test--chain (n cb)
  "Call CB with (ok nil nil) after N timers of 2 seconds, one after another."
  (if (zerop n)
      (funcall cb 'ok nil nil)
    (claude-manager-run-at 2 #'claude-manager-test-await-test--chain
                           (1- n) cb)))

(defun claude-manager-test-await-test--never (cb)
  "Re-arm a timer of 0.5 seconds forever; never call CB."
  (ignore cb)
  (claude-manager-run-at 0.5 #'claude-manager-test-await-test--never cb))

(defun claude-manager-test-await-test--idle (_cb)
  "Do nothing: no timer, no process, no callback."
  nil)

(defun claude-manager-test-await-test--refuse (_cb)
  "Refuse at once, as an operation does with a request that is not valid."
  (user-error "Cannot start"))

(defun claude-manager-test-await-test--twice (cb)
  "Call CB now and once more from a timer that is already due."
  (funcall cb 'ok nil nil)
  (claude-manager-run-at 0 cb 'ok nil nil))

;;; T1

(ert-deftest claude-manager-await-finishes-an-operation-of-ten-fake-seconds-in-no-real-time ()
  (claude-manager-test-with-clock 1000.0
    (let* ((t0 (float-time))
           (result (claude-manager-test-await
                     (claude-manager-test-await-test--chain 5))))
      (should (equal '(ok nil nil) result))
      (should (>= (claude-manager-now) 1010.0))
      (should (< (- (float-time) t0) 0.1)))))

;;; T2

(ert-deftest claude-manager-await-fails-by-its-step-cap-on-a-callback-that-never-comes ()
  (claude-manager-test-with-clock 1000.0
    (let* ((t0 (float-time))
           (err (should-error
                 (claude-manager-test-await
                   (claude-manager-test-await-test--never))
                 :type 'ert-test-failed)))
      (should (string-match-p "max-steps" (format "%S" err)))
      (should (< (- (float-time) t0) 2.0)))))

;;; T3

(ert-deftest claude-manager-await-fails-at-once-when-nothing-is-pending-and-no-callback-came ()
  (claude-manager-test-with-clock 1000.0
    (let* ((t0 (float-time))
           (err (should-error
                 (claude-manager-test-await
                   (claude-manager-test-await-test--idle))
                 :type 'ert-test-failed)))
      (should (string-match-p "nothing is pending" (format "%S" err)))
      (should (< (- (float-time) t0) 0.5)))))

;;; T4

(ert-deftest claude-manager-await-does-not-move-the-fake-clock-while-a-helper-process-runs ()
  :tags '(:integration)
  (claude-manager-test-with-clock 1000.0
    (let ((result (claude-manager-test-await
                    (claude-manager-remote--run-async
                     nil "sleep 0.3; echo ok" nil 10))))
      ;; The timeout of 10 fake seconds did not fire during the 0.3 real ones.
      (should (eql 0 (nth 0 result)))
      (should (equal "ok\n" (nth 1 result)))
      (should (= 1000.0 (claude-manager-now))))))

;;; T5

(ert-deftest claude-manager-await-propagates-a-synchronous-user-error-of-the-form ()
  (claude-manager-test-with-clock 1000.0
    (let ((err (should-error
                (claude-manager-test-await
                  (claude-manager-test-await-test--refuse))
                :type 'user-error)))
      (should (equal "Cannot start" (cadr err))))))

;;; T6

(ert-deftest claude-manager-await-fails-when-the-callback-runs-twice ()
  (claude-manager-test-with-clock 1000.0
    (let ((err (should-error
                (claude-manager-test-await
                  (claude-manager-test-await-test--twice))
                :type 'ert-test-failed)))
      (should (string-match-p "2 times" (format "%S" err))))))

;;; T79 (task 5.1, helper `claude-manager-test-launched')

(defun claude-manager-test-await-test--ends (status session err cb)
  "Call CB with STATUS, SESSION and ERR from a fake timer of 1 second."
  (claude-manager-run-at 1 cb status session err))

(ert-deftest claude-manager-launched-returns-the-session-the-callback-gave ()
  (claude-manager-test-with-clock 1000.0
    (should (equal '(:session "uno")
                   (claude-manager-test-launched
                     (claude-manager-test-await-test--ends
                      'ok '(:session "uno") nil))))))

(ert-deftest claude-manager-launched-fails-naming-status-and-error-when-the-operation-did-not-end-ok ()
  (dolist (case '((error "it broke") (declined "said no")
                  (cancelled "Operation cancelled")))
    (claude-manager-test-with-clock 1000.0
      (let ((err (should-error
                  (claude-manager-test-launched
                    (claude-manager-test-await-test--ends
                     (nth 0 case) nil (nth 1 case)))
                  :type 'ert-test-failed)))
        (should (string-match-p (symbol-name (nth 0 case)) (format "%S" err)))
        (should (string-match-p (nth 1 case) (format "%S" err)))))))

(ert-deftest claude-manager-launched-propagates-a-synchronous-user-error-unchanged ()
  (claude-manager-test-with-clock 1000.0
    (let ((err (should-error
                (claude-manager-test-launched
                  (claude-manager-test-await-test--refuse))
                :type 'user-error)))
      (should (equal "Cannot start" (cadr err))))))

(provide 'claude-manager-test-await-test)
;;; claude-manager-test-await-test.el ends here
