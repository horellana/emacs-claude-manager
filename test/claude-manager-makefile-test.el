;;; claude-manager-makefile-test.el --- Tests for the Makefile test targets  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; speed-up-ci-tests, D6: `make test' runs one Emacs per test/*-test.el and
;; joins the per-file logs (test/.logs/<file>.log) into test/.logs/all.log;
;; `make test-serial' is the single-process mode; `test-unit' and `test-bench'
;; keep their selectors.  Each test copies the real Makefile into a temporary
;; project that has small fake test files, and runs the real `make' there with
;; the Emacs that is running these tests.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defconst claude-manager-makefile-root
  (file-name-directory (directory-file-name claude-manager-test-dir))
  "Root directory of the repository.")

(defconst claude-manager-makefile-passing-a
  "(require 'ert)
(ert-deftest fake-a-passes () (should t))
(provide 'fake-a-test)
"
  "A fake test file with one passing test.")

(defconst claude-manager-makefile-passing-b
  "(require 'ert)
(ert-deftest fake-b-passes () (should t))
(provide 'fake-b-test)
"
  "Another fake test file with one passing test.")

(defconst claude-manager-makefile-failing-b
  "(require 'ert)
(ert-deftest fake-b-breaks () (should nil))
(provide 'fake-b-test)
"
  "A fake test file with one failing test.")

;;; Helpers

(defun claude-manager-makefile--project (files)
  "Make a temp project with the real Makefile and test FILES.
FILES is an alist of (BASENAME . TEXT) placed under test/.  Return its root."
  (let* ((dir (make-temp-file (expand-file-name "mk-" claude-manager-test-root) t))
         (test-dir (expand-file-name "test" dir)))
    (make-directory test-dir)
    (copy-file (expand-file-name "Makefile" claude-manager-makefile-root)
               (expand-file-name "Makefile" dir))
    (pcase-dolist (`(,name . ,text) files)
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region text nil (expand-file-name name test-dir) nil 'silent)))
    dir))

(defun claude-manager-makefile--make (dir &rest args)
  "Run `make -C DIR ARGS' with the running Emacs.  Return (:code N :out STRING)."
  (let ((process-environment
         (cl-remove-if (lambda (e)
                         (string-match-p
                          "\\`\\(MAKEFLAGS\\|MFLAGS\\|MAKELEVEL\\|MAKEOVERRIDES\\)\\(=\\|\\'\\)" e))
                       process-environment))
        code)
    (with-temp-buffer
      (setq code (apply #'call-process "make" nil (current-buffer) nil
                        "-C" dir
                        (concat "EMACS="
                                (expand-file-name invocation-name
                                                  invocation-directory))
                        args))
      (list :code code :out (buffer-string)))))

(defun claude-manager-makefile--ok-p (result)
  "Non-nil if RESULT is an exit status of 0."
  (eql 0 (plist-get result :code)))

(defun claude-manager-makefile--should-fail (result)
  "Assert RESULT is a normal exit with a non-zero status."
  (should (integerp (plist-get result :code)))
  (should-not (claude-manager-makefile--ok-p result)))

(defun claude-manager-makefile--joined-log (dir)
  "Contents of DIR/test/.logs/all.log; fail the test if it does not exist."
  (let ((file (expand-file-name "test/.logs/all.log" dir)))
    (should (file-readable-p file))
    (with-temp-buffer (insert-file-contents file) (buffer-string))))

(defun claude-manager-makefile--count (regexp text)
  "Number of matches of REGEXP in TEXT."
  (let ((n 0) (start 0))
    (while (string-match regexp text start)
      (setq n (1+ n) start (match-end 0)))
    n))

(defun claude-manager-makefile--progress-count (name text)
  "Number of ERT progress lines for the test NAME in TEXT."
  (claude-manager-makefile--count
   (concat "^ *\\(passed\\|skipped\\|FAILED\\) +[0-9]+/[0-9]+ +"
           (regexp-quote name) "\\b")
   text))

;;; T47 - T52

(ert-deftest claude-manager-makefile-test-joins-one-log-per-file-into-all-log ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-a-test.el" . ,claude-manager-makefile-passing-a)
                   ("fake-b-test.el" . ,claude-manager-makefile-passing-b))))
           (result (claude-manager-makefile--make dir "-j2" "test")))
      (should (claude-manager-makefile--ok-p result))
      (let ((log (claude-manager-makefile--joined-log dir)))
        (should (= 2 (claude-manager-makefile--count "^Ran 1 tests" log)))
        (should (= 1 (claude-manager-makefile--progress-count "fake-a-passes" log)))
        (should (= 1 (claude-manager-makefile--progress-count "fake-b-passes" log)))))))

(ert-deftest claude-manager-makefile-test-runs-every-file-and-fails-when-one-file-fails ()
  "Q4 = a: the failure does not stop the other files nor truncate the log."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-a-test.el" . ,claude-manager-makefile-passing-a)
                   ("fake-b-test.el" . ,claude-manager-makefile-failing-b))))
           (result (claude-manager-makefile--make dir "-j2" "test")))
      (claude-manager-makefile--should-fail result)
      (let ((log (claude-manager-makefile--joined-log dir)))
        (should (= 1 (claude-manager-makefile--progress-count "fake-b-breaks" log)))
        (should (string-match-p "FAILED +[0-9]+/[0-9]+ +fake-b-breaks" log))
        (should (= 1 (claude-manager-makefile--progress-count "fake-a-passes" log)))
        (should (= 2 (claude-manager-makefile--count "^Ran 1 tests" log)))))))

(ert-deftest claude-manager-makefile-test-serial-runs-all-files-in-one-emacs ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-a-test.el" . ,claude-manager-makefile-passing-a)
                   ("fake-b-test.el" . ,claude-manager-makefile-passing-b))))
           (result (claude-manager-makefile--make dir "test-serial")))
      (should (claude-manager-makefile--ok-p result))
      (should (= 1 (claude-manager-makefile--count "^Ran 2 tests"
                                                   (plist-get result :out)))))))

(ert-deftest claude-manager-makefile-test-serial-fails-when-a-test-fails ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-a-test.el" . ,claude-manager-makefile-passing-a)
                   ("fake-b-test.el" . ,claude-manager-makefile-failing-b))))
           (result (claude-manager-makefile--make dir "test-serial")))
      (claude-manager-makefile--should-fail result)
      (should (= 1 (claude-manager-makefile--count "^Ran 2 tests"
                                                   (plist-get result :out))))
      (should (string-search "fake-b-breaks" (plist-get result :out))))))

(defconst claude-manager-makefile-tagged
  "(require 'ert)
(ert-deftest fake-plain () (should t))
(ert-deftest fake-integration () :tags '(:integration) (should t))
(ert-deftest fake-bench () :tags '(:bench) (should t))
(provide 'fake-c-test)
"
  "A fake test file with a plain, an :integration and a :bench test.")

(ert-deftest claude-manager-makefile-test-skips-bench-tests ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-c-test.el" . ,claude-manager-makefile-tagged))))
           (result (claude-manager-makefile--make dir "test")))
      (should (claude-manager-makefile--ok-p result))
      (let ((log (claude-manager-makefile--joined-log dir)))
        (should (= 1 (claude-manager-makefile--progress-count "fake-plain" log)))
        (should (= 1 (claude-manager-makefile--progress-count "fake-integration" log)))
        (should (= 0 (claude-manager-makefile--progress-count "fake-bench" log)))))))

(ert-deftest claude-manager-makefile-test-unit-skips-integration-tests ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-c-test.el" . ,claude-manager-makefile-tagged))))
           (result (claude-manager-makefile--make dir "test-unit"))
           (out (plist-get result :out)))
      (should (claude-manager-makefile--ok-p result))
      (should (= 1 (claude-manager-makefile--progress-count "fake-plain" out)))
      (should (= 0 (claude-manager-makefile--progress-count "fake-integration" out)))
      (should (= 0 (claude-manager-makefile--progress-count "fake-bench" out))))))

(ert-deftest claude-manager-makefile-test-leaves-nothing-in-the-log-of-a-deleted-file ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-makefile--project
                 `(("fake-a-test.el" . ,claude-manager-makefile-passing-a)
                   ("fake-b-test.el" . ,claude-manager-makefile-passing-b)))))
      (should (claude-manager-makefile--ok-p
               (claude-manager-makefile--make dir "-j2" "test")))
      (should (= 1 (claude-manager-makefile--progress-count
                    "fake-b-passes" (claude-manager-makefile--joined-log dir))))
      (delete-file (expand-file-name "test/fake-b-test.el" dir))
      (should (claude-manager-makefile--ok-p
               (claude-manager-makefile--make dir "-j2" "test")))
      (let ((log (claude-manager-makefile--joined-log dir)))
        (should (= 0 (claude-manager-makefile--progress-count "fake-b-passes" log)))
        (should (= 1 (claude-manager-makefile--progress-count "fake-a-passes" log)))
        (should (= 1 (claude-manager-makefile--count "^Ran 1 tests" log)))))))

(ert-deftest claude-manager-makefile-test-logs-are-ignored-by-git ()
  :tags '(:integration)
  (should (zerop (call-process "git" nil nil nil
                               "-C" claude-manager-makefile-root
                               "check-ignore" "-q" "test/.logs/x.log"))))

(provide 'claude-manager-makefile-test)
;;; claude-manager-makefile-test.el ends here
