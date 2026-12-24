;;; claude-manager-worktrees-script-test.el --- Tests for the worktrees script  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T167-T176, T217, T218: the script of `claude-manager-worktrees-command' run
;; by the real `dash' and `bash' against real git repositories (two names for
;; every case, `-under-dash' and `-under-bash').  T182-T184 run it through the
;; ssh stub and T206-T208 through the real runner.  A missing tool (git, du,
;; dash, bash) fails the test, it never skips: add it to manifest.scm.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-worktrees nil t)
(require 'claude-manager-panel nil t)

(defvar claude-manager-worktrees-runner-function)
(defvar claude-manager-worktrees-timeout)

(declare-function claude-manager-worktrees-command "claude-manager-worktrees")
(declare-function claude-manager-worktrees-parse "claude-manager-worktrees")
(declare-function claude-manager-worktrees-parse-resolve "claude-manager-worktrees")
(declare-function claude-manager-worktrees-cell "claude-manager-worktrees")
(declare-function claude-manager-worktrees-refresh "claude-manager-worktrees")

;;; Running the script

(defun claude-manager-worktrees-script-test--shell (name)
  "Return the absolute path of shell NAME, or fail the test naming it."
  (or (executable-find name)
      (ert-fail (format "%s not found: add it to manifest.scm" name))))

(defun claude-manager-worktrees-script-test--require-du ()
  (unless (executable-find "du")
    (ert-fail "du not found: add it to manifest.scm")))

(defun claude-manager-worktrees-script-test--run (shell dir &optional resolve path)
  "Run the script for DIR with SHELL -c; return (EXIT . STDOUT).
RESOLVE selects the resolve mode; PATH, when non-nil, replaces PATH."
  (claude-manager-worktrees-script-test--require-du)
  (let ((process-environment (if path
                                 (cons (concat "PATH=" path) process-environment)
                               process-environment))
        (script (claude-manager-worktrees-command dir resolve)))
    (with-temp-buffer
      (let ((exit (call-process shell nil (list (current-buffer) nil) nil
                                "-c" script)))
        (cons exit (buffer-string))))))

(defun claude-manager-worktrees-script-test--lines (stdout prefix)
  "Lines of STDOUT that start with PREFIX followed by a space, prefix removed."
  (let ((p (concat prefix " ")))
    (cl-loop for l in (split-string stdout "\n" t)
             when (string-prefix-p p l) collect (substring l (length p)))))

(defun claude-manager-worktrees-script-test--wts (stdout)
  "The WT lines of STDOUT as a list of (KB . PATH)."
  (cl-loop for l in (claude-manager-worktrees-script-test--lines stdout "WT")
           do (unless (string-match "\\`\\([0-9]+\\) \\(.+\\)\\'" l)
                (ert-fail (format "malformed WT line: %S" l)))
           collect (cons (string-to-number (match-string 1 l)) (match-string 2 l))))

(defun claude-manager-worktrees-script-test--wt-paths (stdout)
  (sort (mapcar #'cdr (claude-manager-worktrees-script-test--wts stdout)) #'string<))

(defun claude-manager-worktrees-script-test--common (stdout)
  "The only COMMON path of STDOUT."
  (let ((commons (claude-manager-worktrees-script-test--lines stdout "COMMON")))
    (should (= 1 (length commons)))
    (car commons)))

(defun claude-manager-worktrees-script-test--path-without (&rest programs)
  "A PATH string of `exec-path' mirrors without PROGRAMS."
  (mapconcat #'identity (claude-manager-test-exec-path-without programs) ":"))

(defun claude-manager-worktrees-script-test--fake-du (script-body)
  "Create a directory holding a `du' running SCRIPT-BODY; return its path."
  (let* ((dir (claude-manager-worktrees-test-mkdir "fake-du"))
         (du (expand-file-name "du" dir)))
    (with-temp-file du (insert "#!/bin/sh\n" script-body "\n"))
    (set-file-modes du #o755)
    dir))

(defmacro claude-manager-worktrees-script-test-deftest (name doc tags &rest body)
  "Define NAME-under-dash and NAME-under-bash, each running BODY.
Inside BODY, `shell' is the absolute path of the shell and the test runs in
`claude-manager-worktrees-test-with-env'."
  (declare (indent 3))
  `(progn
     ,@(mapcar
        (lambda (sh)
          `(ert-deftest ,(intern (format "%s-under-%s" name sh)) ()
             ,(format "%s (under %s)" doc sh)
             :tags ',tags
             (let ((shell (claude-manager-worktrees-script-test--shell ,sh)))
               (claude-manager-worktrees-test-with-env ,@body))))
        '("dash" "bash"))))

(defmacro claude-manager-worktrees-script-test-run (dir &rest args)
  "Run the script for DIR with `shell' and ARGS (RESOLVE PATH)."
  `(claude-manager-worktrees-script-test--run shell ,dir ,@args))

;;; Local repositories

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-repo-without-worktrees-gives-only-the-common-dir
    "T167: exit 0, one absolute COMMON line and no WT line."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
         (r (claude-manager-worktrees-script-test-run repo)))
    (should (eql 0 (car r)))
    (should (equal (concat repo "/.git")
                   (claude-manager-worktrees-script-test--common (cdr r))))
    (should (null (claude-manager-worktrees-script-test--wts (cdr r))))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-lists-the-claude-worktrees-with-their-sizes-and-not-the-main-one
    "T168: two worktrees under .claude/worktrees, one with 300 KiB, are listed by path."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
         (a (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/a")))
         (b (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/b")))
         (_ (claude-manager-worktrees-test-write (concat b "/big.bin") 300))
         (r (claude-manager-worktrees-script-test-run repo))
         (wts (claude-manager-worktrees-script-test--wts (cdr r))))
    (should (eql 0 (car r)))
    (should (equal (list a b) (claude-manager-worktrees-script-test--wt-paths (cdr r))))
    (should (>= (car (rassoc b wts)) 300))
    (should-not (rassoc repo wts))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-ignores-worktrees-outside-claude-worktrees
    "T169: a worktree in ../feature-x is not counted, one under .claude/worktrees is."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo")))
    (claude-manager-worktrees-test-add-worktree
     repo (claude-manager-worktrees-test-path "feature-x"))
    (let ((r (claude-manager-worktrees-script-test-run repo)))
      (should (eql 0 (car r)))
      (should (null (claude-manager-worktrees-script-test--wts (cdr r)))))
    (let* ((a (claude-manager-worktrees-test-add-worktree
               repo (concat repo "/.claude/worktrees/a")))
           (r (claude-manager-worktrees-script-test-run repo)))
      (should (equal (list a) (claude-manager-worktrees-script-test--wt-paths (cdr r)))))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-does-not-count-a-worktree-deleted-without-git
    "T170: a worktree whose directory was removed (prunable) is not listed; exit 0."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
         (a (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/a")))
         (b (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/b"))))
    (delete-directory a t)
    (let ((r (claude-manager-worktrees-script-test-run repo)))
      (should (eql 0 (car r)))
      (should (equal (list b) (claude-manager-worktrees-script-test--wt-paths (cdr r)))))
    (delete-directory b t)
    (let ((r (claude-manager-worktrees-script-test-run repo)))
      (should (eql 0 (car r)))
      (should (null (claude-manager-worktrees-script-test--wts (cdr r)))))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-gives-the-same-common-dir-from-any-directory-of-the-repo
    "T171: main dir, worktree root and worktree subdir give one COMMON; INSIDE names the worktree."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
         (wt (claude-manager-worktrees-test-add-worktree
              repo (concat repo "/.claude/worktrees/a")))
         (sub (claude-manager-worktrees-test-mkdir "repo" ".claude" "worktrees" "a" "src" "deep"))
         (common (concat repo "/.git")))
    (dolist (dir (list repo wt sub))
      (ert-info (dir)
        (let ((r (claude-manager-worktrees-script-test-run dir)))
          (should (eql 0 (car r)))
          (should (equal common (claude-manager-worktrees-script-test--common (cdr r))))
          (should (equal (list wt) (claude-manager-worktrees-script-test--wt-paths (cdr r)))))))
    (dolist (dir (list wt sub))
      (ert-info (dir)
        (let* ((r (claude-manager-worktrees-script-test-run dir))
               (inside (claude-manager-worktrees-script-test--lines (cdr r) "INSIDE")))
          (should inside)
          (should (cl-every (lambda (p) (not (string-empty-p p))) inside)))))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-counts-a-hardlinked-file-once-across-worktrees
    "T172: a 1 MiB file linked into two worktrees adds about 1 MiB to the total, not 2."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
         (a (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/a")))
         (b (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/b"))))
    (claude-manager-worktrees-test-write (concat a "/big.bin") 1024)
    (add-name-to-file (concat a "/big.bin") (concat b "/big.bin"))
    (let* ((r (claude-manager-worktrees-script-test-run repo))
           (total (apply #'+ (mapcar #'car (claude-manager-worktrees-script-test--wts (cdr r))))))
      (should (eql 0 (car r)))
      (should (>= total 1024))
      (should (< total 1536)))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-outside-git-prints-norepo-and-never-runs-du
    "T173: a directory outside git gives NOREPO, exit 0 and du is not run."
    (:integration)
  (let* ((dir (claude-manager-worktrees-test-mkdir "plain"))
         (fake (claude-manager-worktrees-script-test--fake-du
                (format "echo ran > '%s'" (claude-manager-worktrees-test-path "du-ran"))))
         (r (claude-manager-worktrees-script-test-run
             dir nil (concat fake ":" (getenv "PATH")))))
    (should (eql 0 (car r)))
    (should (member "NOREPO" (split-string (cdr r) "\n" t)))
    (should (null (claude-manager-worktrees-script-test--lines (cdr r) "COMMON")))
    (should (null (claude-manager-worktrees-script-test--wts (cdr r))))
    (should-not (file-exists-p (claude-manager-worktrees-test-path "du-ran")))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-keeps-spaces-and-quotes-in-paths
    "T174: repo and worktree names with spaces and a single quote come out exact."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "my repo's home"))
         (wt (claude-manager-worktrees-test-add-worktree
              repo (concat repo "/.claude/worktrees/it's a wt")))
         (r (claude-manager-worktrees-script-test-run wt)))
    (should (eql 0 (car r)))
    (should (equal (concat repo "/.git")
                   (claude-manager-worktrees-script-test--common (cdr r))))
    (should (equal (list wt) (claude-manager-worktrees-script-test--wt-paths (cdr r))))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-exits-3-for-a-missing-directory-and-4-without-git
    "T175: a nonexistent directory exits 3; a PATH without git exits 4."
    (:integration)
  (let ((repo (claude-manager-worktrees-test-make-repo "repo")))
    (should (eql 3 (car (claude-manager-worktrees-script-test-run
                         (claude-manager-worktrees-test-path "nope")))))
    (should (eql 4 (car (claude-manager-worktrees-script-test-run
                         repo nil
                         (claude-manager-worktrees-script-test--path-without "git")))))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-does-not-count-lookalike-directories
    "T176: .claude/worktrees-old/x and .claude/worktreesX are not under .claude/worktrees/."
    (:integration)
  (let ((repo (claude-manager-worktrees-test-make-repo "repo")))
    (claude-manager-worktrees-test-add-worktree repo (concat repo "/.claude/worktrees-old/x"))
    (claude-manager-worktrees-test-add-worktree repo (concat repo "/.claude/worktreesX"))
    (let ((r (claude-manager-worktrees-script-test-run repo)))
      (should (eql 0 (car r)))
      (should (null (claude-manager-worktrees-script-test--wts (cdr r)))))))

;;; Resolve mode

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-resolve-mode-prints-only-the-common-dir-and-never-runs-du
    "T217: resolve gives exactly one COMMON line, no WT, and the fake du leaves no mark."
    (:integration)
  (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
         (_ (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/a")))
         (fake (claude-manager-worktrees-script-test--fake-du
                (format "echo ran > '%s'" (claude-manager-worktrees-test-path "du-ran"))))
         (r (claude-manager-worktrees-script-test-run
             repo t (concat fake ":" (getenv "PATH")))))
    (should (eql 0 (car r)))
    (should (equal (concat repo "/.git")
                   (claude-manager-worktrees-script-test--common (cdr r))))
    (should (null (claude-manager-worktrees-script-test--wts (cdr r))))
    (should-not (file-exists-p (claude-manager-worktrees-test-path "du-ran")))))

(claude-manager-worktrees-script-test-deftest
    claude-manager-worktrees-script-resolve-mode-handles-norepo-and-subdirectories
    "T218: resolve outside git gives NOREPO; from a worktree subdir it gives the main COMMON."
    (:integration)
  (let* ((plain (claude-manager-worktrees-test-mkdir "plain"))
         (repo (claude-manager-worktrees-test-make-repo "repo"))
         (_ (claude-manager-worktrees-test-add-worktree
             repo (concat repo "/.claude/worktrees/a")))
         (sub (claude-manager-worktrees-test-mkdir "repo" ".claude" "worktrees" "a" "src"))
         (outside (claude-manager-worktrees-script-test-run plain t))
         (from-main (claude-manager-worktrees-script-test-run repo t))
         (from-sub (claude-manager-worktrees-script-test-run sub t)))
    (should (eql 0 (car outside)))
    (should (member "NOREPO" (split-string (cdr outside) "\n" t)))
    (should (null (claude-manager-worktrees-script-test--lines (cdr outside) "COMMON")))
    (should (eql 0 (car from-sub)))
    (should (equal (claude-manager-worktrees-script-test--common (cdr from-main))
                   (claude-manager-worktrees-script-test--common (cdr from-sub))))))

;;; Through the default runner (ssh stub and local)

(defun claude-manager-worktrees-script-test--run-runner (remote dir mode)
  "Run MODE for DIR through the default runner and wait; return (EXIT STDOUT STDERR)."
  (let ((result :none))
    (funcall claude-manager-worktrees-runner-function remote dir mode
             (lambda (&rest r) (setq result r)))
    (claude-manager-test-wait-until (lambda () (not (eq result :none))) 15)
    (when (eq result :none) (ert-fail "the runner never called back"))
    result))

(ert-deftest claude-manager-worktrees-script-remote-run-gives-the-same-results-as-local-without-tramp ()
  "T182: through ssh and the login shell, resolve and measure equal the local ones."
  :tags '(:integration)
  (claude-manager-worktrees-test-with-env
    (claude-manager-remote-test-with
      :programs '()
      (let* ((repo (claude-manager-worktrees-test-make-repo "my repo's home"))
             (wt (claude-manager-worktrees-test-add-worktree
                  repo (concat repo "/.claude/worktrees/it's a wt")))
             (remote '(:user nil :host "box" :port nil))
             (_ (claude-manager-worktrees-test-write (concat wt "/big.bin") 200))
             (local-resolve (claude-manager-worktrees-script-test--run-runner nil wt 'resolve))
             (local-measure (claude-manager-worktrees-script-test--run-runner nil wt 'measure))
             (remote-resolve (claude-manager-worktrees-script-test--run-runner remote wt 'resolve))
             (remote-measure (claude-manager-worktrees-script-test--run-runner remote wt 'measure)))
        (should (equal (list :common (concat repo "/.git"))
                       (claude-manager-worktrees-parse-resolve
                        (car remote-resolve) (nth 1 remote-resolve))))
        (should (equal (claude-manager-worktrees-parse-resolve
                        (car local-resolve) (nth 1 local-resolve))
                       (claude-manager-worktrees-parse-resolve
                        (car remote-resolve) (nth 1 remote-resolve))))
        (let ((parsed (claude-manager-worktrees-parse
                       (car remote-measure) (nth 1 remote-measure))))
          (should parsed)
          (should (equal (list wt) (plist-get parsed :paths)))
          (should (>= (plist-get parsed :kb) 200))
          (should (equal (claude-manager-worktrees-parse
                          (car local-measure) (nth 1 local-measure))
                         parsed)))
        (should (null (tramp-list-connections)))
        (let ((calls (claude-manager-remote-test-calls)))
          (should (= 2 (length calls)))
          (dolist (c calls)
            (should-not (member "-tt" (plist-get c :argv)))
            (should (cl-some (lambda (a) (string-prefix-p "$SHELL -lc " a))
                             (plist-get c :argv)))))))))

(defun claude-manager-worktrees-script-test--cell-matches (session regexp)
  (string-match-p regexp (claude-manager-worktrees-cell session)))

(ert-deftest claude-manager-worktrees-script-remote-timeout-keeps-the-previous-value-and-adds-a-question-mark ()
  "T183: a remote row with a value, then a host that never answers: value plus `?' once the fake clock passes the timeout."
  :tags '(:integration)
  (with-timeout (60 (ert-fail "hang"))
    (claude-manager-worktrees-test-with-env
      (claude-manager-test-with-clock 1000.0
        (claude-manager-remote-test-with
          :programs '()
          (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
                 (_ (claude-manager-worktrees-test-add-worktree
                     repo (concat repo "/.claude/worktrees/a")))
                 (_ (claude-manager-worktrees-test-add-worktree
                     repo (concat repo "/.claude/worktrees/b")))
                 (tramp-mode t)
                 (session (claude-manager-worktrees-test-session (concat "/ssh:box:" repo))))
            (claude-manager-worktrees-note-event session)
            (should (claude-manager-worktrees-test-wait
                     (lambda () (claude-manager-worktrees-script-test--cell-matches
                                 session "\\`2 [0-9.]+[KMGT]\\'"))))
            (let ((value (claude-manager-worktrees-cell session))
                  (process-environment (cons "SSH_STUB_SLEEP=30" process-environment))
                  (before (length (claude-manager-remote-test-calls))))
              (claude-manager-worktrees-refresh)
              (should (claude-manager-worktrees-test-wait
                       (lambda () (> (length (claude-manager-remote-test-calls)) before))
                       4))
              (let ((pid (plist-get (nth before (claude-manager-remote-test-calls)) :pid))
                    (t0 (float-time)))
                (claude-manager-test-advance-clock 30)
                (should (claude-manager-worktrees-test-wait
                         (lambda () (equal (concat value "?")
                                           (claude-manager-worktrees-cell session)))
                         2))
                (should (< (- (float-time) t0) 2))
                (should (claude-manager-test-wait-until
                         (lambda () (not (claude-manager-remote-test-process-alive-p pid)))
                         2))))))))))

(ert-deftest claude-manager-worktrees-script-remote-computation-does-not-block-emacs ()
  "T184: while a remote computation waits 5 s for a slow host, a 10 ms timer never gaps 100 ms."
  :tags '(:integration)
  (claude-manager-worktrees-test-with-env
    (claude-manager-remote-test-with
      :programs '()
      :env '("SSH_STUB_SLEEP=5")
      (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
             (tramp-mode t)
             (session (claude-manager-worktrees-test-session (concat "/ssh:box:" repo)))
             (probe (claude-manager-worktrees-test-start-gap-probe)))
        (claude-manager-worktrees-note-event session)
        (should (claude-manager-worktrees-test-wait
                 (lambda () (equal "?" (claude-manager-worktrees-cell session)))
                 12))
        (should (< (claude-manager-worktrees-test-stop-gap-probe probe) 0.1))))))

;;; Local failure paths through the real runner

(ert-deftest claude-manager-worktrees-script-local-du-timeout-keeps-the-previous-value-and-adds-a-question-mark ()
  "T206: a du that sleeps past the timeout leaves the value with `?' once the fake clock passes it, and no process."
  :tags '(:integration)
  (with-timeout (60 (ert-fail "hang"))
    (claude-manager-worktrees-test-with-env
      (claude-manager-test-with-clock 1000.0
        (let* ((marker "4004.77")
               (repo (claude-manager-worktrees-test-make-repo "repo"))
               (_ (claude-manager-worktrees-test-add-worktree
                   repo (concat repo "/.claude/worktrees/a")))
               (session (claude-manager-worktrees-test-session repo)))
          (claude-manager-worktrees-note-event session)
          (should (claude-manager-worktrees-test-wait
                   (lambda () (claude-manager-worktrees-script-test--cell-matches
                               session "\\`1 [0-9.]+[KMGT]\\'"))))
          (let* ((value (claude-manager-worktrees-cell session))
                 (fake (claude-manager-worktrees-script-test--fake-du
                        (format "exec sleep %s" marker)))
                 (process-environment (cons (concat "PATH=" fake ":" (getenv "PATH"))
                                            process-environment)))
            (claude-manager-worktrees-refresh)
            (should (claude-manager-worktrees-test-wait
                     (lambda () (claude-manager-worktrees-test-live-pids-with marker))
                     4))
            (let ((t0 (float-time)))
              (claude-manager-test-advance-clock 30)
              (should (claude-manager-worktrees-test-wait
                       (lambda () (equal (concat value "?")
                                         (claude-manager-worktrees-cell session)))
                       2))
              (should (< (- (float-time) t0) 2))
              (should (claude-manager-test-wait-until
                       (lambda () (null (claude-manager-worktrees-test-live-pids-with marker)))
                       2)))))))))

(ert-deftest claude-manager-worktrees-script-missing-git-shows-a-question-mark-and-the-panel-still-renders ()
  "T207: with no git on PATH the WT cell is `?' and the other columns are intact."
  :tags '(:integration)
  (claude-manager-worktrees-test-with-env
    (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
           (session (claude-manager-worktrees-test-session repo)))
      (let ((exec-path (claude-manager-test-exec-path-without '("git")))
            (process-environment
             (cons (concat "PATH=" (claude-manager-worktrees-script-test--path-without "git"))
                   process-environment)))
        (claude-manager-worktrees-note-event session)
        (should (claude-manager-worktrees-test-wait
                 (lambda () (equal "?" (claude-manager-worktrees-cell session))))))
      (claude-manager-panel-open)
      (claude-manager-panel-refresh)
      (let ((cells (cdr (assoc (claude-manager-session-id session)
                               (claude-manager-worktrees-test-rows)))))
        (should (equal "IDLE" (nth 0 cells)))
        (should (equal "?" (nth 7 cells)))
        (should (equal "local" (nth 8 cells)))))))

(ert-deftest claude-manager-worktrees-script-slow-local-du-does-not-block-emacs ()
  "T208: a du that sleeps 3 s never makes a 10 ms timer gap more than 100 ms."
  :tags '(:integration)
  (claude-manager-worktrees-test-with-env
    (let* ((repo (claude-manager-worktrees-test-make-repo "repo"))
           (_ (claude-manager-worktrees-test-add-worktree
               repo (concat repo "/.claude/worktrees/a")))
           (fake (claude-manager-worktrees-script-test--fake-du "sleep 3"))
           (process-environment (cons (concat "PATH=" fake ":" (getenv "PATH"))
                                      process-environment))
           (session (claude-manager-worktrees-test-session repo))
           (probe (claude-manager-worktrees-test-start-gap-probe))
           (t0 (float-time)))
      (claude-manager-worktrees-note-event session)
      (should (claude-manager-worktrees-test-wait
               (lambda () (and (> (- (float-time) t0) 3.2)
                               (not (equal "…" (claude-manager-worktrees-cell session)))))
               12))
      (should (< (claude-manager-worktrees-test-stop-gap-probe probe) 0.1)))))

(provide 'claude-manager-worktrees-script-test)
;;; claude-manager-worktrees-script-test.el ends here
