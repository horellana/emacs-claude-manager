;;; claude-manager-ci-skips-test.el --- Tests for .github/scripts/check-skips  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; add-github-ci, D6: the CI fails when a test is skipped that is not on the
;; allowlist.  These tests run the real script, `.github/scripts/check-skips
;; OUTPUT_FILE ALLOWLIST_FILE', on ERT output files (committed under
;; fixtures/ci/ or built in a temporary directory) and on the output of a real
;; child Emacs.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defconst claude-manager-ci-skips-root
  (file-name-directory (directory-file-name claude-manager-test-dir))
  "Root directory of the repository.")

(defconst claude-manager-ci-skips-script
  (expand-file-name ".github/scripts/check-skips" claude-manager-ci-skips-root)
  "Absolute path of the script under test.")

(defconst claude-manager-ci-skips-real-allowlist
  (expand-file-name ".github/ci-allowed-skips" claude-manager-ci-skips-root)
  "Absolute path of the committed allowlist.")

(defconst claude-manager-ci-skips-fixtures
  (expand-file-name "fixtures/ci/" claude-manager-test-dir)
  "Directory of the committed ERT output fixtures.")

(defconst claude-manager-ci-skips-name-a
  "claude-manager-real-host-preflight-and-remote-events-reach-the-local-server"
  "First test the design allows to skip.")

(defconst claude-manager-ci-skips-name-b
  "claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use"
  "Second test the design allows to skip.")

(defconst claude-manager-ci-skips-unlisted "claude-manager-ci-fixture-unlisted-skip"
  "A skipped test name that no allowlist in these tests contains.")

(defconst claude-manager-ci-skips-ran-line
  "Ran 5 tests, 4 results as expected, 0 unexpected, 1 skipped (2026-12-15 11:10:57-0300, 1.5 sec)\n"
  "A summary line as ERT prints it.")

;;; Helpers

(defun claude-manager-ci-skips--fixture (name)
  "Absolute path of the committed fixture NAME."
  (expand-file-name name claude-manager-ci-skips-fixtures))

(defun claude-manager-ci-skips--tmpdir ()
  "Make a fresh directory inside the current test environment."
  (make-temp-file (expand-file-name "ci-" claude-manager-test-root) t))

(defun claude-manager-ci-skips--file (text &optional dir)
  "Write TEXT verbatim to a new file (in DIR if given) and return its path."
  (let ((file (make-temp-file
               (expand-file-name "f-" (or dir (claude-manager-ci-skips--tmpdir)))))
        (coding-system-for-write 'utf-8-unix))
    (write-region text nil file nil 'silent)
    file))

(defun claude-manager-ci-skips--output (&rest skipped)
  "ERT summary text that lists the test names SKIPPED as skipped."
  (concat "Running 5 tests (2026-12-15 11:10:57-0300, selector `t')\n"
          "\n" claude-manager-ci-skips-ran-line
          (if skipped
              (concat "\n" (number-to-string (length skipped)) " skipped results:\n"
                      (mapconcat (lambda (n) (concat "  SKIPPED  " n "\n")) skipped ""))
            "")))

(defun claude-manager-ci-skips--lines (&rest lines)
  "LINES joined, each ended by a newline."
  (mapconcat (lambda (l) (concat l "\n")) lines ""))

(defun claude-manager-ci-skips--d6-allowlist ()
  "Allowlist text with exactly the two names of the design."
  (claude-manager-ci-skips--lines claude-manager-ci-skips-name-a
                                  claude-manager-ci-skips-name-b))

(defun claude-manager-ci-skips--run (&rest args)
  "Run the script with ARGS.  Return (:code N :err STRING)."
  (should (file-executable-p claude-manager-ci-skips-script))
  (let ((errf (make-temp-file (expand-file-name "err-" claude-manager-test-root)))
        code)
    (setq code (with-temp-buffer
                 (apply #'call-process claude-manager-ci-skips-script nil
                        (list (current-buffer) errf) nil args)))
    (list :code code
          :err (with-temp-buffer (insert-file-contents errf) (buffer-string)))))

(defun claude-manager-ci-skips--passes-p (result)
  "Non-nil if RESULT (from `--run') is an exit status of 0."
  (eql 0 (plist-get result :code)))

(defun claude-manager-ci-skips--should-fail (result)
  "Assert RESULT is a normal exit with a non-zero status; return RESULT."
  (should (integerp (plist-get result :code)))
  (should-not (claude-manager-ci-skips--passes-p result))
  result)

(defun claude-manager-ci-skips--should-name (result &rest names)
  "Assert the stderr of RESULT mentions every one of NAMES."
  (dolist (name names)
    (should (string-search name (plist-get result :err)))))

(defun claude-manager-ci-skips--check (output allowlist)
  "Run the script on OUTPUT and ALLOWLIST texts written to temporary files."
  (let ((dir (claude-manager-ci-skips--tmpdir)))
    (claude-manager-ci-skips--run
     (claude-manager-ci-skips--file output dir)
     (claude-manager-ci-skips--file allowlist dir))))

(defun claude-manager-ci-skips--effective-entries (file)
  "The allowlist entries of FILE: lines that are neither blank nor comments."
  (with-temp-buffer
    (insert-file-contents file)
    (cl-remove-if (lambda (l) (or (string-empty-p l) (string-prefix-p "#" l)))
                  (split-string (buffer-string) "\n"))))

;;; T1 - T2

(ert-deftest claude-manager-ci-skips-accepts-a-run-without-skips ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--run
              (claude-manager-ci-skips--fixture "no-skips.txt")
              (claude-manager-ci-skips--file
               (claude-manager-ci-skips--d6-allowlist)))))))

(ert-deftest claude-manager-ci-skips-accepts-real-ert-output-skipping-only-allowed-tests ()
  "Lowercase progress lines and the skipped-results block of real output."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run
                   (claude-manager-ci-skips--fixture "allowed-skips.txt")
                   (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--d6-allowlist)))))
      (should (claude-manager-ci-skips--passes-p result)))))

;;; T3 - T4

(ert-deftest claude-manager-ci-skips-rejects-a-disallowed-skip-and-names-only-it ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run
                   (claude-manager-ci-skips--fixture "disallowed-skip.txt")
                   (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--d6-allowlist)))))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-unlisted)
      (should-not (string-search claude-manager-ci-skips-name-a
                                 (plist-get result :err))))))

(ert-deftest claude-manager-ci-skips-names-every-disallowed-skip ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run
                   (claude-manager-ci-skips--fixture "two-disallowed.txt")
                   (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--d6-allowlist)))))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-unlisted
       "claude-manager-ci-fixture-other-unlisted-skip"))))

;;; T5 - T7: the summary line must be there

(ert-deftest claude-manager-ci-skips-rejects-output-without-the-ran-summary ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-ci-skips--should-fail
     (claude-manager-ci-skips--run
      (claude-manager-ci-skips--fixture "no-summary.txt")
      (claude-manager-ci-skips--file (claude-manager-ci-skips--d6-allowlist))))))

(ert-deftest claude-manager-ci-skips-rejects-empty-output ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-ci-skips--should-fail
     (claude-manager-ci-skips--check "" (claude-manager-ci-skips--d6-allowlist)))))

(ert-deftest claude-manager-ci-skips-rejects-lines-that-only-look-like-the-ran-summary ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (dolist (text '("Ran out of retries\n"
                    "  Ran 3 tests, 3 results as expected, 0 unexpected\n"))
      (ert-info (text)
        (claude-manager-ci-skips--should-fail
         (claude-manager-ci-skips--check
          text (claude-manager-ci-skips--d6-allowlist)))))))

;;; T8 - T10: allowlist entries match whole lines, literally

(ert-deftest claude-manager-ci-skips-does-not-allow-a-longer-name-through-a-prefix-entry ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run
                   (claude-manager-ci-skips--fixture "prefix-skip.txt")
                   (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--d6-allowlist)))))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result (concat claude-manager-ci-skips-name-a "-extended")))))

(ert-deftest claude-manager-ci-skips-does-not-allow-a-shorter-name-through-a-longer-entry ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--check
                   (claude-manager-ci-skips--output claude-manager-ci-skips-name-a)
                   (claude-manager-ci-skips--lines
                    (concat claude-manager-ci-skips-name-a "-extended")))))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-name-a))))

(ert-deftest claude-manager-ci-skips-reads-allowlist-entries-literally-not-as-patterns ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-ci-skips--should-fail
     (claude-manager-ci-skips--check
      (claude-manager-ci-skips--output "axb")
      (claude-manager-ci-skips--lines "a.b")))
    (claude-manager-ci-skips--should-fail
     (claude-manager-ci-skips--check
      (claude-manager-ci-skips--output claude-manager-ci-skips-unlisted)
      (claude-manager-ci-skips--lines ".*")))
    ;; Control: the literal text of the entry does match.
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--check
              (claude-manager-ci-skips--output "a.b")
              (claude-manager-ci-skips--lines "a.b"))))))

;;; T11 - T13: blank lines and comments in the allowlist

(ert-deftest claude-manager-ci-skips-ignores-blank-and-comment-lines-in-the-allowlist ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--check
              (claude-manager-ci-skips--output
               claude-manager-ci-skips-name-a claude-manager-ci-skips-name-b)
              (claude-manager-ci-skips--lines
               "# Tests that may be skipped on CI"
               ""
               claude-manager-ci-skips-name-a
               "# the second one needs a real display"
               ""
               claude-manager-ci-skips-name-b
               ""))))))

(ert-deftest claude-manager-ci-skips-does-not-treat-a-blank-allowlist-line-as-allowing-everything ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--check
                   (claude-manager-ci-skips--output claude-manager-ci-skips-unlisted)
                   (claude-manager-ci-skips--lines "" "claude-manager-some-other-test"))))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-unlisted))))

(ert-deftest claude-manager-ci-skips-does-not-allow-a-name-that-only-appears-in-a-comment ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (dolist (entry (list (concat "# " claude-manager-ci-skips-unlisted)
                         (concat "#" claude-manager-ci-skips-unlisted)))
      (ert-info (entry)
        (let ((result (claude-manager-ci-skips--check
                       (claude-manager-ci-skips--output
                        claude-manager-ci-skips-unlisted)
                       (claude-manager-ci-skips--lines entry))))
          (claude-manager-ci-skips--should-fail result)
          (claude-manager-ci-skips--should-name
           result claude-manager-ci-skips-unlisted))))))

;;; T14 - T16

(ert-deftest claude-manager-ci-skips-accepts-allowed-tests-that-did-not-skip ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--check
              (claude-manager-ci-skips--output)
              (claude-manager-ci-skips--d6-allowlist))))))

(ert-deftest claude-manager-ci-skips-with-an-empty-allowlist-allows-no-skips ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--check (claude-manager-ci-skips--output) "")))
    (let ((result (claude-manager-ci-skips--check
                   (claude-manager-ci-skips--output claude-manager-ci-skips-unlisted)
                   "")))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-unlisted))))

(ert-deftest claude-manager-ci-skips-reads-a-last-line-that-has-no-trailing-newline ()
  :tags '(:integration)
  (claude-manager-test-with-env
    ;; The allowlist entry needed by the skip is its unterminated last line.
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--check
              (claude-manager-ci-skips--output claude-manager-ci-skips-name-b)
              (concat "# comment\n" claude-manager-ci-skips-name-b))))
    ;; The disallowed SKIPPED line is the unterminated last line of the output.
    (let ((result (claude-manager-ci-skips--check
                   (concat claude-manager-ci-skips-ran-line
                           "\n1 skipped results:\n  SKIPPED  "
                           claude-manager-ci-skips-unlisted)
                   (claude-manager-ci-skips--d6-allowlist))))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-unlisted))))

;;; T17 - T20: files and arguments

(ert-deftest claude-manager-ci-skips-fails-when-an-input-file-is-missing ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-ci-skips--tmpdir))
           (output (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--output) dir))
           (allowlist (claude-manager-ci-skips--file
                       (claude-manager-ci-skips--d6-allowlist) dir))
           (missing (expand-file-name "does-not-exist" dir)))
      ;; Control: both present, no skips.
      (should (claude-manager-ci-skips--passes-p
               (claude-manager-ci-skips--run output allowlist)))
      (claude-manager-ci-skips--should-fail
       (claude-manager-ci-skips--run missing allowlist))
      (claude-manager-ci-skips--should-fail
       (claude-manager-ci-skips--run output missing)))))

(ert-deftest claude-manager-ci-skips-fails-when-an-input-file-is-unreadable ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (when (zerop (user-uid)) (ert-skip "root reads files whatever their mode"))
    (let* ((dir (claude-manager-ci-skips--tmpdir))
           (output (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--output) dir))
           (allowlist (claude-manager-ci-skips--file
                       (claude-manager-ci-skips--d6-allowlist) dir)))
      (should (claude-manager-ci-skips--passes-p
               (claude-manager-ci-skips--run output allowlist)))
      (set-file-modes output #o000)
      (claude-manager-ci-skips--should-fail
       (claude-manager-ci-skips--run output allowlist))
      (set-file-modes output #o600)
      (set-file-modes allowlist #o000)
      (claude-manager-ci-skips--should-fail
       (claude-manager-ci-skips--run output allowlist))
      (set-file-modes allowlist #o600))))

(ert-deftest claude-manager-ci-skips-fails-unless-given-exactly-two-arguments ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-ci-skips--tmpdir))
           (output (claude-manager-ci-skips--file
                    (claude-manager-ci-skips--output) dir))
           (allowlist (claude-manager-ci-skips--file
                       (claude-manager-ci-skips--d6-allowlist) dir)))
      (should (claude-manager-ci-skips--passes-p
               (claude-manager-ci-skips--run output allowlist)))
      (claude-manager-ci-skips--should-fail (claude-manager-ci-skips--run))
      (claude-manager-ci-skips--should-fail
       (claude-manager-ci-skips--run output))
      (claude-manager-ci-skips--should-fail
       (claude-manager-ci-skips--run output allowlist allowlist)))))

(ert-deftest claude-manager-ci-skips-accepts-files-in-a-directory-whose-name-has-a-space ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (expand-file-name "with a space" (claude-manager-ci-skips--tmpdir))))
      (make-directory dir)
      (should (claude-manager-ci-skips--passes-p
               (claude-manager-ci-skips--run
                (claude-manager-ci-skips--file
                 (claude-manager-ci-skips--output
                  claude-manager-ci-skips-name-a claude-manager-ci-skips-name-b)
                 dir)
                (claude-manager-ci-skips--file
                 (claude-manager-ci-skips--d6-allowlist) dir)))))))

;;; T21: a real ERT run in a child Emacs

(defun claude-manager-ci-skips--child-ert-output ()
  "Run the skipping fixture suite in a child Emacs; return the file of its output."
  (let ((out (make-temp-file (expand-file-name "ert-" claude-manager-test-root)))
        (suite (expand-file-name "skipping-suite.el" claude-manager-ci-skips-fixtures)))
    (with-temp-buffer
      (call-process (expand-file-name invocation-name invocation-directory)
                    nil (list (current-buffer) t) nil
                    "-Q" "--batch" "-l" "ert" "-l" suite
                    "-f" "ert-run-tests-batch-and-exit")
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region (point-min) (point-max) out nil 'silent)))
    out))

(ert-deftest claude-manager-ci-skips-judges-the-output-of-a-real-ert-run ()
  "A test that calls `ert-skip' in a child Emacs is caught unless allowlisted."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((output (claude-manager-ci-skips--child-ert-output))
          (name "claude-manager-ci-fixture-skips-itself-on-purpose"))
      ;; The child printed the summary in the format the script reads.
      (should (string-search (concat "  SKIPPED  " name)
                             (with-temp-buffer (insert-file-contents output)
                                               (buffer-string))))
      (let ((result (claude-manager-ci-skips--run
                     output (claude-manager-ci-skips--file ""))))
        (claude-manager-ci-skips--should-fail result)
        (claude-manager-ci-skips--should-name result name))
      (should (claude-manager-ci-skips--passes-p
               (claude-manager-ci-skips--run
                output (claude-manager-ci-skips--file
                        (claude-manager-ci-skips--lines name))))))))

;;; T22 - T23: the committed allowlist

(ert-deftest claude-manager-ci-skips-committed-allowlist-covers-the-expected-real-skips ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--run
              (claude-manager-ci-skips--fixture "allowed-skips.txt")
              claude-manager-ci-skips-real-allowlist)))))

(defun claude-manager-ci-skips--defined-in-test-files-p (name)
  "Non-nil if some test/*.el file has an `(ert-deftest NAME' form.
Scans the text of the files; it does not load them, so no other test file is
required (each test file must run alone)."
  (let ((re (concat "(ert-deftest[ \t\n]+" (regexp-quote name) "[ \t\n]"))
        found)
    (dolist (file (directory-files claude-manager-test-dir t "\\.el\\'"))
      (unless found
        (with-temp-buffer
          (insert-file-contents file)
          (setq found (re-search-forward re nil t)))))
    found))

(ert-deftest claude-manager-ci-skips-committed-allowlist-names-only-existing-tests ()
  (should (file-readable-p claude-manager-ci-skips-real-allowlist))
  (let ((entries (claude-manager-ci-skips--effective-entries
                  claude-manager-ci-skips-real-allowlist)))
    (should entries)
    (dolist (entry entries)
      (ert-info (entry)
        (should (claude-manager-ci-skips--defined-in-test-files-p entry))))))

;;; T42 - T46: duplicate test names in the joined log (speed-up-ci-tests, D6)

;; `make test' joins the per-file ERT outputs into one log.  A name that has a
;; progress line (`passed|skipped|FAILED  N/M  NAME') in two blocks means the
;; same test ran twice; the script must fail and name it on stderr.

(defun claude-manager-ci-skips--run-joined (fixture &rest allowlist-names)
  "Run the script on the joined-log FIXTURE with ALLOWLIST-NAMES allowed."
  (claude-manager-ci-skips--run
   (claude-manager-ci-skips--fixture fixture)
   (claude-manager-ci-skips--file
    (apply #'claude-manager-ci-skips--lines allowlist-names))))

(ert-deftest claude-manager-ci-skips-accepts-a-joined-log-of-two-blocks-with-distinct-names ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--run-joined
              "joined-distinct.txt"
              claude-manager-ci-skips-name-a claude-manager-ci-skips-name-b)))))

(ert-deftest claude-manager-ci-skips-rejects-a-test-name-repeated-across-blocks-and-names-it ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run-joined
                   "joined-duplicate-name.txt")))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result "claude-manager-shared-name-in-two-files")
      (should-not (string-search "claude-manager-alpha-works"
                                 (plist-get result :err)))
      (should-not (string-search "claude-manager-beta-works"
                                 (plist-get result :err))))))

(ert-deftest claude-manager-ci-skips-does-not-count-a-skipped-summary-line-as-a-duplicate ()
  "A skipped test has a progress line and a SKIPPED summary line, in one block."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--run-joined
              "joined-skip-in-progress-and-summary.txt"
              claude-manager-ci-skips-name-a)))))

(ert-deftest claude-manager-ci-skips-still-rejects-a-disallowed-skip-in-the-second-block ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run-joined
                   "joined-disallowed-in-second.txt"
                   claude-manager-ci-skips-name-a)))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result claude-manager-ci-skips-unlisted))))

(ert-deftest claude-manager-ci-skips-does-not-count-failed-summary-lines-or-prefix-names-as-duplicates ()
  "A FAILED test appears in the progress and in the summary; `a' prefixes `a-b'."
  :tags '(:integration)
  (claude-manager-test-with-env
    (should (claude-manager-ci-skips--passes-p
             (claude-manager-ci-skips--run-joined
              "joined-failed-and-prefix-names.txt")))))

(ert-deftest claude-manager-ci-skips-reports-a-duplicate-and-a-disallowed-skip-in-the-same-run ()
  :tags '(:integration)
  (claude-manager-test-with-env
    (let ((result (claude-manager-ci-skips--run-joined
                   "joined-duplicate-and-disallowed.txt")))
      (claude-manager-ci-skips--should-fail result)
      (claude-manager-ci-skips--should-name
       result "claude-manager-shared-name-in-two-files"
       claude-manager-ci-skips-unlisted))))

(provide 'claude-manager-ci-skips-test)
;;; claude-manager-ci-skips-test.el ends here
