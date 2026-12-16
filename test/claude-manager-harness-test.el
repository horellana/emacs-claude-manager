;;; claude-manager-harness-test.el --- T2: the test environment guard  -*- lexical-binding: t; -*-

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

;;; The fake sleep installed by the fake clock

(ert-deftest claude-manager-harness-fake-sleep-advances-the-fake-clock-without-waiting ()
  (claude-manager-test-with-clock 1000.0
    (let ((start (float-time)))
      (funcall claude-manager-sleep-function 10)
      (should (= 1010.0 (claude-manager-now)))
      (should (< (- (float-time) start) 0.1)))))

(ert-deftest claude-manager-harness-fake-sleeps-accumulate-and-the-real-sleep-is-restored-outside ()
  (claude-manager-test-with-clock 1000.0
    (funcall claude-manager-sleep-function 0.5)
    (funcall claude-manager-sleep-function 0.5)
    (should (= 1001.0 (claude-manager-now))))
  (should (eq 'sleep-for claude-manager-sleep-function)))

;;; claude-manager-harness-test.el ends here
