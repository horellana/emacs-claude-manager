;;; claude-manager-ci-changes-test.el --- Tests for .github/scripts/ci-changes  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; skip-tests-on-spec-only, D3: the CI decides from the list of files a PR
;; changes whether to run the test suite (some path outside openspec/) and
;; whether to validate OpenSpec (some path under openspec/).  These tests run
;; the real script, `.github/scripts/ci-changes', with the paths on stdin, and
;; read its `$GITHUB_OUTPUT' lines `tests=...' and `openspec=...'.  An empty
;; list answers true to both: when in doubt, test.

;;; Code:

(require 'ert)
(require 'claude-manager-test-helper)

(defconst claude-manager-ci-changes-script
  (expand-file-name ".github/scripts/ci-changes"
                    (file-name-directory
                     (directory-file-name claude-manager-test-dir)))
  "Absolute path of the script under test.")

(defun claude-manager-ci-changes--run (&rest paths)
  "Run the script with PATHS, one per line, on stdin.
Return (:code N :tests STRING :openspec STRING :out STRING)."
  (should (file-executable-p claude-manager-ci-changes-script))
  (with-temp-buffer
    (let ((input (mapconcat (lambda (p) (concat p "\n")) paths ""))
          code out)
      (insert input)
      (setq code (call-process-region (point-min) (point-max)
                                      claude-manager-ci-changes-script
                                      t (list t nil) nil))
      (setq out (buffer-string))
      (list :code code :out out
            :tests (and (string-match "^tests=\\(.*\\)$" out)
                        (match-string 1 out))
            :openspec (and (string-match "^openspec=\\(.*\\)$" out)
                           (match-string 1 out))))))

(defun claude-manager-ci-changes--should-answer (result tests openspec)
  "Assert RESULT exited 0 and answered TESTS and OPENSPEC (strings)."
  (ert-info ((plist-get result :out) :prefix "output: ")
    (should (eql 0 (plist-get result :code)))
    (should (equal tests (plist-get result :tests)))
    (should (equal openspec (plist-get result :openspec)))))

(ert-deftest claude-manager-ci-changes-a-spec-only-pr-skips-tests-and-validates-openspec ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run
    "openspec/changes/foo/proposal.md"
    "openspec/changes/foo/.openspec.yaml"
    "openspec/specs/remote-sessions/spec.md")
   "false" "true"))

(ert-deftest claude-manager-ci-changes-a-code-only-pr-runs-tests-and-skips-openspec ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run "claude-manager-core.el" "test/claude-manager-core-test.el")
   "true" "false"))

(ert-deftest claude-manager-ci-changes-a-mixed-pr-runs-both ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run "openspec/changes/foo/tasks.md" "README.md")
   "true" "true"))

(ert-deftest claude-manager-ci-changes-a-workflow-change-runs-tests ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run ".github/workflows/ci.yml")
   "true" "false"))

(ert-deftest claude-manager-ci-changes-an-empty-list-runs-both ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run)
   "true" "true"))

(ert-deftest claude-manager-ci-changes-only-blank-lines-count-as-an-empty-list ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run "" "")
   "true" "true"))

(ert-deftest claude-manager-ci-changes-paths-that-only-start-with-openspec-are-code ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run "openspec" "openspecx/notes.md")
   "true" "false"))

(ert-deftest claude-manager-ci-changes-blank-lines-between-spec-paths-do-not-count ()
  (claude-manager-ci-changes--should-answer
   (claude-manager-ci-changes--run "openspec/a.md" "" "openspec/b.md")
   "false" "true"))

(provide 'claude-manager-ci-changes-test)
;;; claude-manager-ci-changes-test.el ends here
