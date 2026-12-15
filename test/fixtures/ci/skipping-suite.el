;;; skipping-suite.el --- ERT suite with one skipped test  -*- lexical-binding: t; -*-

;; Fixture for claude-manager-ci-skips-test.el.  It is run by a child Emacs,
;; never loaded by `make test' (the name does not end in -test.el).

;;; Code:

(require 'ert)

(ert-deftest claude-manager-ci-fixture-skips-itself-on-purpose ()
  "Skip unconditionally, as a test with a missing external tool would."
  (ert-skip "skipped by the CI fixture"))

(provide 'skipping-suite)
;;; skipping-suite.el ends here
