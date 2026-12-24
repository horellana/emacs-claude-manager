;;; claude-manager-bench-base-test.el --- Tests for .github/scripts/bench-base  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; performance-benchmarks, decision 7: the weekly benchmark compares HEAD with
;; the commit of the last successful run on `main', unless a manual run names
;; the base.  These tests run the real script, `.github/scripts/bench-base HEAD
;; [MANUAL_BASE]', inside temporary git repositories, with the output of `gh run
;; list --json databaseId,headSha,headBranch,status,conclusion,createdAt' on
;; stdin.  It answers on stdout with the `$GITHUB_OUTPUT' lines `base=SHA' and
;; `measure=true|false'; errors go to stderr, with a non-zero status and
;; nothing on stdout.  T31-T38 are the ids of the test plan.

;;; Code:

(require 'ert)
(require 'claude-manager-test-helper)

(defconst claude-manager-bench-base-script
  (expand-file-name ".github/scripts/bench-base"
                    (file-name-directory
                     (directory-file-name claude-manager-test-dir)))
  "Absolute path of the script under test.")

;;; Temporary repository

(defvar claude-manager-bench-base--repo nil
  "Repository of the current test.")

(defun claude-manager-bench-base--git (&rest args)
  "Run git ARGS in the test repository and return its trimmed output."
  (with-temp-buffer
    (let ((exit (apply #'call-process "git" nil t nil
                       "-C" claude-manager-bench-base--repo args)))
      (unless (eql 0 exit)
        (ert-fail (format "git %S failed (%s): %s" args exit (buffer-string))))
      (string-trim (buffer-string)))))

(defun claude-manager-bench-base--commit (message &rest changes)
  "Commit CHANGES with MESSAGE and return the new SHA.
CHANGES alternate a relative path and its new contents, or nil to delete it."
  (while changes
    (let* ((path (pop changes))
           (contents (pop changes))
           (file (expand-file-name path claude-manager-bench-base--repo)))
      (if (not contents)
          (delete-file file)
        (make-directory (file-name-directory file) t)
        (write-region contents nil file nil 'silent))))
  (claude-manager-bench-base--git "add" "-A")
  (claude-manager-bench-base--git "commit" "-q" "--allow-empty" "-m" message)
  (claude-manager-bench-base--git "rev-parse" "HEAD"))

(defun claude-manager-bench-base--source (n)
  "Commit version N of the package source and return the new SHA."
  (claude-manager-bench-base--commit (format "source %d" n)
                                     "pkg.el" (format ";; version %d\n" n)))

(defmacro claude-manager-bench-base--with-repo (&rest body)
  "Run BODY with an empty repository on branch `main'.
The repository has its own identity and does not sign commits."
  (declare (indent 0))
  `(claude-manager-test-with-env
     (let ((process-environment
            (append (list "GIT_CONFIG_NOSYSTEM=1" "GIT_CONFIG_GLOBAL=/dev/null"
                          "GIT_TERMINAL_PROMPT=0"
                          "GIT_DIR" "GIT_WORK_TREE" "GIT_INDEX_FILE")
                    process-environment))
           (claude-manager-bench-base--repo
            (expand-file-name "repo" claude-manager-test-root)))
       (make-directory claude-manager-bench-base--repo)
       (claude-manager-bench-base--git "init" "-q")
       (claude-manager-bench-base--git "symbolic-ref" "HEAD" "refs/heads/main")
       (claude-manager-bench-base--git "config" "user.name" "t")
       (claude-manager-bench-base--git "config" "user.email" "t@example.com")
       (claude-manager-bench-base--git "config" "commit.gpgsign" "false")
       ,@body)))

;;; The script and its input

(defun claude-manager-bench-base--run-entry (id sha &rest overrides)
  "Return one workflow run of commit SHA, successful and on `main'.
ID orders the runs: a larger one was created later.  OVERRIDES is a plist
with :branch, :status and :conclusion."
  `((databaseId . ,id)
    (headSha . ,sha)
    (headBranch . ,(or (plist-get overrides :branch) "main"))
    (status . ,(or (plist-get overrides :status) "completed"))
    (conclusion . ,(if (plist-member overrides :conclusion)
                       (plist-get overrides :conclusion)
                     "success"))
    (createdAt . ,(format "2026-12-%02dT03:00:00Z" id))))

(defun claude-manager-bench-base--list (&rest runs)
  "Return RUNS as the JSON array `gh run list' prints."
  (json-encode (vconcat runs)))

(defun claude-manager-bench-base--run (input &rest args)
  "Run the script with ARGS in the test repository and INPUT on stdin.
Return (:code N :out STRING :err STRING)."
  (unless (file-executable-p claude-manager-bench-base-script)
    (ert-fail (format "not implemented: %s is missing or not executable"
                      claude-manager-bench-base-script)))
  (let ((errfile (expand-file-name "stderr" claude-manager-test-root))
        (default-directory
         (file-name-as-directory claude-manager-bench-base--repo)))
    (with-temp-buffer
      (insert input)
      (let ((code (apply #'call-process-region (point-min) (point-max)
                         claude-manager-bench-base-script
                         t (list t errfile) nil args)))
        (list :code code
              :out (buffer-string)
              :err (with-temp-buffer
                     (insert-file-contents errfile)
                     (buffer-string)))))))

(defun claude-manager-bench-base--should-choose (result base measure)
  "Assert RESULT exited 0 and printed exactly BASE and MEASURE (a string)."
  (ert-info ((plist-get result :err) :prefix "stderr: ")
    (should (eql 0 (plist-get result :code)))
    (should (equal (list (concat "base=" base) (concat "measure=" measure))
                   (sort (split-string (plist-get result :out) "\n" t)
                         #'string<)))))

(defun claude-manager-bench-base--should-fail (result &rest texts)
  "Assert RESULT failed, printed nothing on stdout and put TEXTS on stderr."
  (ert-info ((plist-get result :err) :prefix "stderr: ")
    (should (integerp (plist-get result :code)))
    (should-not (eql 0 (plist-get result :code)))
    (should (equal "" (plist-get result :out)))
    (let ((case-fold-search t))
      (dolist (text texts)
        (should (string-match-p (regexp-quote text) (plist-get result :err)))))))

;;; T31: the last successful run

(ert-deftest claude-manager-bench-base-picks-the-newest-successful-run-on-main ()
  "T31: newer failed, cancelled, unfinished and other-branch runs do not count."
  (claude-manager-bench-base--with-repo
    (let* ((c1 (claude-manager-bench-base--source 1))
           (c2 (claude-manager-bench-base--source 2))
           (c3 (claude-manager-bench-base--source 3))
           (c4 (claude-manager-bench-base--source 4))
           (c5 (claude-manager-bench-base--source 5))
           (c6 (claude-manager-bench-base--source 6)))
      (claude-manager-bench-base--source 7)
      (claude-manager-bench-base--should-choose
       (claude-manager-bench-base--run
        (claude-manager-bench-base--list
         (claude-manager-bench-base--run-entry 4 c4 :conclusion "cancelled")
         (claude-manager-bench-base--run-entry 1 c1)
         (claude-manager-bench-base--run-entry 6 c6 :branch "dev")
         (claude-manager-bench-base--run-entry 2 c2)
         (claude-manager-bench-base--run-entry 5 c5 :status "in_progress"
                                               :conclusion "")
         (claude-manager-bench-base--run-entry 3 c3 :conclusion "failure"))
        "HEAD")
       c2 "true"))))

;;; T32: a manual base

(ert-deftest claude-manager-bench-base-a-manual-base-wins-over-the-run-history ()
  "T32: the base given by hand is used although a run succeeded later."
  (claude-manager-bench-base--with-repo
    (let ((c1 (claude-manager-bench-base--source 1))
          (c2 (claude-manager-bench-base--source 2)))
      (claude-manager-bench-base--source 3)
      (claude-manager-bench-base--should-choose
       (claude-manager-bench-base--run
        (claude-manager-bench-base--list
         (claude-manager-bench-base--run-entry 1 c2))
        "HEAD" c1)
       c1 "true"))))

(ert-deftest claude-manager-bench-base-a-manual-base-needs-no-previous-run ()
  "T32: with an empty history a manual branch name is answered as its SHA."
  (claude-manager-bench-base--with-repo
    (let ((c1 (claude-manager-bench-base--source 1)))
      (claude-manager-bench-base--git "branch" "good")
      (claude-manager-bench-base--source 2)
      (claude-manager-bench-base--should-choose
       (claude-manager-bench-base--run "[]" "HEAD" "good")
       c1 "true"))))

;;; T33: no previous base

(defun claude-manager-bench-base--should-ask-for-a-manual-run (result head)
  "Assert RESULT failed telling to run by hand on `main' with HEAD as base."
  (claude-manager-bench-base--should-fail
   result "no previous base" "by hand" "main" head))

(ert-deftest claude-manager-bench-base-an-empty-history-is-an-error-that-asks-for-a-manual-run ()
  "T33: nothing to compare with must not end well and become the base."
  (claude-manager-bench-base--with-repo
    (claude-manager-bench-base--source 1)
    (let ((head (claude-manager-bench-base--source 2)))
      (claude-manager-bench-base--should-ask-for-a-manual-run
       (claude-manager-bench-base--run "[]" "HEAD") head))))

(ert-deftest claude-manager-bench-base-a-history-without-a-successful-run-on-main-is-an-error ()
  "T33: failed, cancelled, unfinished and other-branch runs give no base."
  (claude-manager-bench-base--with-repo
    (let ((c1 (claude-manager-bench-base--source 1))
          (head (claude-manager-bench-base--source 2)))
      (claude-manager-bench-base--should-ask-for-a-manual-run
       (claude-manager-bench-base--run
        (claude-manager-bench-base--list
         (claude-manager-bench-base--run-entry 1 c1 :conclusion "failure")
         (claude-manager-bench-base--run-entry 2 c1 :conclusion "cancelled")
         (claude-manager-bench-base--run-entry 3 c1 :status "in_progress"
                                               :conclusion "")
         (claude-manager-bench-base--run-entry 4 c1 :branch "dev"))
        "HEAD")
       head))))

;;; T34: nothing to measure

(defun claude-manager-bench-base--measure-after (measure &rest changes)
  "Assert that committing CHANGES over the last good run answers MEASURE."
  (claude-manager-bench-base--with-repo
    (let ((base (claude-manager-bench-base--commit
                 "base"
                 "pkg.el" ";; 1\n" "other.el" ";; 1\n" "README.md" "1\n"
                 "test/x.el" ";; 1\n" "bench/bench.py" "# 1\n")))
      (apply #'claude-manager-bench-base--commit "change" changes)
      (ert-info ((format "%S" changes) :prefix "changes: ")
        (claude-manager-bench-base--should-choose
         (claude-manager-bench-base--run
          (claude-manager-bench-base--list
           (claude-manager-bench-base--run-entry 1 base))
          "HEAD")
         base measure)))))

(ert-deftest claude-manager-bench-base-changes-outside-the-package-sources-are-not-measured ()
  "T34: tests, the bench and the docs are not sources, even when they are .el."
  (claude-manager-bench-base--measure-after
   "false"
   "test/x.el" ";; 2\n"
   "test/y.el" ";; 1\n"
   "bench/bench.py" "# 2\n"
   "bench/helper.el" ";; 1\n"
   "README.md" "2\n"))

(ert-deftest claude-manager-bench-base-a-changed-package-source-is-measured ()
  "T34: a modified .el at the root."
  (claude-manager-bench-base--measure-after "true" "pkg.el" ";; 2\n"))

(ert-deftest claude-manager-bench-base-an-added-package-source-is-measured ()
  "T34: a new .el at the root."
  (claude-manager-bench-base--measure-after "true" "new.el" ";; 1\n"))

(ert-deftest claude-manager-bench-base-a-deleted-package-source-is-measured ()
  "T34: a removed .el at the root."
  (claude-manager-bench-base--measure-after "true" "other.el" nil))

;;; T35: accepting a slowdown

(ert-deftest claude-manager-bench-base-a-manual-base-equal-to-head-succeeds-without-measuring ()
  "T35: this is how a slowdown is accepted or the first base is set."
  (claude-manager-bench-base--with-repo
    (let* ((c1 (claude-manager-bench-base--source 1))
           (head (claude-manager-bench-base--source 2))
           (history (claude-manager-bench-base--list
                     (claude-manager-bench-base--run-entry 1 c1))))
      (dolist (manual (list head "HEAD"))
        (claude-manager-bench-base--should-choose
         (claude-manager-bench-base--run history "HEAD" manual)
         head "false"))
      (claude-manager-bench-base--should-choose
       (claude-manager-bench-base--run "[]" head head)
       head "false"))))

;;; T36: an unusable base

(defun claude-manager-bench-base--side-commit ()
  "Commit on branch `side' and return to `main'; return its SHA.
`main' must already have a commit."
  (claude-manager-bench-base--git "checkout" "-q" "-b" "side")
  (prog1 (claude-manager-bench-base--commit "side" "side.el" ";; side\n")
    (claude-manager-bench-base--git "checkout" "-q" "main")))

(ert-deftest claude-manager-bench-base-a-manual-base-that-does-not-exist-is-an-error ()
  "T36: the error names it, and the run history is not used instead."
  (claude-manager-bench-base--with-repo
    (let ((c1 (claude-manager-bench-base--source 1)))
      (claude-manager-bench-base--source 2)
      (dolist (manual '("no-such-ref" "0123456789012345678901234567890123456789"))
        (claude-manager-bench-base--should-fail
         (claude-manager-bench-base--run
          (claude-manager-bench-base--list
           (claude-manager-bench-base--run-entry 1 c1))
          "HEAD" manual)
         manual)))))

(ert-deftest claude-manager-bench-base-a-manual-base-that-is-not-an-ancestor-of-head-is-an-error ()
  "T36: a commit of a diverged branch cannot be the base."
  (claude-manager-bench-base--with-repo
    (claude-manager-bench-base--source 1)
    (claude-manager-bench-base--side-commit)
    (claude-manager-bench-base--source 2)
    (claude-manager-bench-base--should-fail
     (claude-manager-bench-base--run "[]" "HEAD" "side")
     "side")))

(ert-deftest claude-manager-bench-base-a-base-from-history-that-cannot-be-used-is-an-error ()
  "T36: the last good commit may be gone or rewritten; the error names it."
  (claude-manager-bench-base--with-repo
    (claude-manager-bench-base--source 1)
    (let ((side (claude-manager-bench-base--side-commit)))
      (claude-manager-bench-base--source 2)
      (dolist (sha (list side "0123456789012345678901234567890123456789"))
        (claude-manager-bench-base--should-fail
         (claude-manager-bench-base--run
          (claude-manager-bench-base--list
           (claude-manager-bench-base--run-entry 1 sha))
          "HEAD")
         sha)))))

(ert-deftest claude-manager-bench-base-a-manual-base-starting-with-a-dash-is-an-error ()
  "T36: external input is never taken as a git option."
  (claude-manager-bench-base--with-repo
    (let ((c1 (claude-manager-bench-base--source 1)))
      (claude-manager-bench-base--source 2)
      (dolist (manual '("--all" "-q" "--output=pwned"))
        (claude-manager-bench-base--should-fail
         (claude-manager-bench-base--run
          (claude-manager-bench-base--list
           (claude-manager-bench-base--run-entry 1 c1))
          "HEAD" manual)
         manual))
      (should-not (file-exists-p
                   (expand-file-name "pwned" claude-manager-bench-base--repo))))))

;;; T37: an unreadable list

(ert-deftest claude-manager-bench-base-an-unreadable-run-list-is-not-reported-as-a-missing-base ()
  "T37: a failed `gh' call must not advise setting a new base."
  (claude-manager-bench-base--with-repo
    (claude-manager-bench-base--source 1)
    (claude-manager-bench-base--source 2)
    (dolist (input '("" "[{\"databaseId\":1," "HTTP 502: Bad Gateway\n"))
      (ert-info ((format "%S" input) :prefix "stdin: ")
        (let ((result (claude-manager-bench-base--run input "HEAD")))
          (claude-manager-bench-base--should-fail result "unreadable")
          (let ((case-fold-search t))
            (should-not (string-match-p "no previous base"
                                        (plist-get result :err)))))))))

;;; T38: an empty manual base

(ert-deftest claude-manager-bench-base-an-empty-manual-base-uses-the-run-history ()
  "T38: the cron passes an empty second argument, which names no base."
  (claude-manager-bench-base--with-repo
    (let ((c1 (claude-manager-bench-base--source 1))
          (c2 (claude-manager-bench-base--source 2)))
      (claude-manager-bench-base--source 3)
      (claude-manager-bench-base--should-choose
       (claude-manager-bench-base--run
        (claude-manager-bench-base--list
         (claude-manager-bench-base--run-entry 2 c2)
         (claude-manager-bench-base--run-entry 1 c1))
        "HEAD" "")
       c2 "true"))))

(ert-deftest claude-manager-bench-base-an-empty-manual-base-and-history-ask-for-a-manual-run ()
  "T38: with nothing to compare with, the empty argument changes nothing."
  (claude-manager-bench-base--with-repo
    (claude-manager-bench-base--source 1)
    (let ((head (claude-manager-bench-base--source 2)))
      (claude-manager-bench-base--should-ask-for-a-manual-run
       (claude-manager-bench-base--run "[]" "HEAD" "") head))))

(provide 'claude-manager-bench-base-test)
;;; claude-manager-bench-base-test.el ends here
