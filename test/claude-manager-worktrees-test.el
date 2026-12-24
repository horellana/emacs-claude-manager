;;; claude-manager-worktrees-test.el --- Tests for the WT column logic  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T177-T181, T219, T220 (parsers), T185-T197, T221-T225 (cache, resolution
;; and scheduler), T203-T205 (failures) and T209-T211 (format) of the change
;; add-worktrees-column.  The runner is a fake (test/claude-manager-worktrees-
;; test-helper.el) that records each call and is answered by the test, and the
;; clock is moved by hand, so no process is started here and no test waits.
;; T225 is the one that touches the filesystem on purpose (a symlink).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'claude-manager-test-helper)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-worktrees nil t)
(require 'claude-manager-panel nil t)
(require 'claude-manager-events nil t)

(defvar claude-manager-worktrees-runner-function)

(declare-function claude-manager-worktrees-parse "claude-manager-worktrees")
(declare-function claude-manager-worktrees-parse-resolve "claude-manager-worktrees")
(declare-function claude-manager-worktrees-format-size "claude-manager-worktrees")
(declare-function claude-manager-worktrees-format-cell "claude-manager-worktrees")
(declare-function claude-manager-worktrees-host-key "claude-manager-worktrees")
(declare-function claude-manager-worktrees-state "claude-manager-worktrees")
(declare-function claude-manager-worktrees-cell "claude-manager-worktrees")
(declare-function claude-manager-worktrees-note-event "claude-manager-worktrees")
(declare-function claude-manager-worktrees-refresh "claude-manager-worktrees")

;;; Shorthands

(defun claude-manager-worktrees-test--layout (name &rest worktrees)
  "Create the directories of repo NAME and of its WORKTREES; return a plist.
The plist has :repo (main directory), :common (its .git) and :wts, the paths
of the worktrees under .claude/worktrees/."
  (let ((repo (claude-manager-worktrees-test-mkdir name)))
    (list :repo repo
          :common (concat repo "/.git")
          :wts (mapcar (lambda (w)
                         (claude-manager-worktrees-test-mkdir
                          name ".claude" "worktrees" w))
                       worktrees))))

(defun claude-manager-worktrees-test--sizes (paths kbs)
  "Pair each of KBS with the corresponding of PATHS as (KB . PATH)."
  (cl-mapcar #'cons kbs paths))

(defun claude-manager-worktrees-test--340m (layout)
  "Two worktrees of LAYOUT totalling 340 MiB (cell `2 340M')."
  (claude-manager-worktrees-test--sizes (plist-get layout :wts) '(200000 148160)))

(defun claude-manager-worktrees-test--calls-after (n &optional mode)
  "Calls of the fake runner after the first N."
  (nthcdr n (claude-manager-worktrees-test-calls mode)))

(defun claude-manager-worktrees-test--call-dir (call)
  (directory-file-name (plist-get call :dir)))

(defun claude-manager-worktrees-test--answer-all-resolves (common)
  (dolist (c (claude-manager-worktrees-test-pending 'resolve))
    (claude-manager-worktrees-test-answer-resolve c common)))

(defun claude-manager-worktrees-test--primed (layout)
  "Register a session in LAYOUT's repo, computed as `2 340M'; return it."
  (let ((s (claude-manager-worktrees-test-session (plist-get layout :repo))))
    (claude-manager-worktrees-test-prime
     s (plist-get layout :common)
     (claude-manager-worktrees-test--340m layout))
    s))

;;; Parsers (T177-T181, T219, T220)

(defconst claude-manager-worktrees-test--good-output
  (concat "COMMON /r/.git\n"
          "WT 100 /r/.claude/worktrees/a b\n"
          "WT 250 /r/.claude/worktrees/c\n"
          "INSIDE /r/.claude/worktrees/a b\n"))

(ert-deftest claude-manager-worktrees-parse-reads-common-count-total-paths-and-inside ()
  "T177: a well-formed output gives common dir, count, summed kb, paths with spaces, inside."
  (let ((r (claude-manager-worktrees-parse 0 claude-manager-worktrees-test--good-output)))
    (should (equal "/r/.git" (plist-get r :common)))
    (should (= 2 (plist-get r :count)))
    (should (= 350 (plist-get r :kb)))
    (should (equal '("/r/.claude/worktrees/a b" "/r/.claude/worktrees/c")
                   (plist-get r :paths)))
    (should (equal '("/r/.claude/worktrees/a b") (plist-get r :inside-paths)))))

(ert-deftest claude-manager-worktrees-parse-ignores-banners-and-unknown-lines ()
  "T178: login banners and lines of other prefixes do not change the result."
  (let ((clean (claude-manager-worktrees-parse 0 claude-manager-worktrees-test--good-output))
        (noisy (claude-manager-worktrees-parse
                0 (concat "Welcome to box\nLast login: today\n"
                          "COMMON /r/.git\nFUTURE something\n"
                          "WT 100 /r/.claude/worktrees/a b\n"
                          "random line\n"
                          "WT 250 /r/.claude/worktrees/c\n"
                          "INSIDE /r/.claude/worktrees/a b\n"))))
    (should clean)
    (should (equal clean noisy))))

(ert-deftest claude-manager-worktrees-parse-empty-output-is-a-failure ()
  "T179: exit 0 and no output give nil."
  (should (null (claude-manager-worktrees-parse 0 "")))
  (should (null (claude-manager-worktrees-parse 0 "just a banner\n"))))

(ert-deftest claude-manager-worktrees-parse-truncated-or-malformed-output-is-a-failure ()
  "T180: a last line without newline, or a malformed WT line, gives nil."
  (should (null (claude-manager-worktrees-parse
                 0 "COMMON /r/.git\nWT 100 /r/.claude/worktrees/a")))
  (should (null (claude-manager-worktrees-parse
                 0 "COMMON /r/.git\nWT abc /r/.claude/worktrees/a\n")))
  (should (null (claude-manager-worktrees-parse
                 0 "COMMON /r/.git\nWT 100\n")))
  (should (null (claude-manager-worktrees-parse
                 0 "COMMON /r/.git\nWT 100 /ok\nWT x /bad\n"))))

(ert-deftest claude-manager-worktrees-parse-failure-exit-codes-are-failures-even-with-valid-output ()
  "T181: exit 3, 4, 5, 255 or nil give nil whatever the output says."
  (dolist (exit '(3 4 5 255 1 nil))
    (ert-info ((format "exit %S" exit))
      (should (null (claude-manager-worktrees-parse
                     exit claude-manager-worktrees-test--good-output)))
      (should (null (claude-manager-worktrees-parse exit "NOREPO\n"))))))

(ert-deftest claude-manager-worktrees-parse-norepo-is-a-result-not-a-failure ()
  "T219: NOREPO with exit 0 gives (:norepo t), also after a login banner."
  (should (equal '(:norepo t) (claude-manager-worktrees-parse 0 "NOREPO\n")))
  (should (equal '(:norepo t) (claude-manager-worktrees-parse 0 "Welcome\nNOREPO\n"))))

(ert-deftest claude-manager-worktrees-parse-resolve-reads-the-common-dir-norepo-or-fails ()
  "T220: resolve output gives (:common C) or (:norepo t); anything else nil."
  (should (equal '(:common "/r/.git")
                 (claude-manager-worktrees-parse-resolve 0 "COMMON /r/.git\n")))
  (should (equal '(:common "/r/.git")
                 (claude-manager-worktrees-parse-resolve 0 "banner\nCOMMON /r/.git\n")))
  (should (equal '(:norepo t) (claude-manager-worktrees-parse-resolve 0 "NOREPO\n")))
  (should (null (claude-manager-worktrees-parse-resolve 0 "")))
  (should (null (claude-manager-worktrees-parse-resolve 3 "COMMON /r/.git\n")))
  (should (null (claude-manager-worktrees-parse-resolve 255 "")))
  (should (null (claude-manager-worktrees-parse-resolve nil "COMMON /r/.git\n"))))

;;; Format (T209-T211)

(ert-deftest claude-manager-worktrees-format-size-rounds-first-then-picks-unit-and-decimals ()
  "T210: base 1024; one decimal below 10, integer from 10; rounding up to 1024 moves unit."
  (dolist (case '((9 . "9.0K") (10 . "10K") (1023 . "1023K") (1024 . "1.0M")
                  (10239 . "10M") (10240 . "10M") (1048575 . "1.0G")
                  (1048576 . "1.0G") (1073741824 . "1.0T")))
    (ert-info ((format "%d KiB" (car case)))
      (should (equal (cdr case)
                     (claude-manager-worktrees-format-size (car case)))))))

(ert-deftest claude-manager-worktrees-format-cell-combines-count-size-and-marks ()
  "T209: count and size, `*' when inside a worktree, `?' when failed, `…' while running."
  (dolist (case '(((2 1258291) . "2 1.2G")
                  ((3 348160) . "3 340M")
                  ((1 12) . "1 12K")
                  ((2 1258291 t) . "2 1.2G*")
                  ((2 1258291 nil t) . "2 1.2G?")
                  ((3 1258291 t t) . "3 1.2G*?")
                  ((nil nil) . "")
                  ((nil nil nil nil t) . "…")
                  ((2 1258291 nil nil t) . "2 1.2G")
                  ((0 0) . "")
                  ((nil nil nil t) . "?")
                  ((0 0 nil t) . "?")))
    (ert-info ((format "%S" (car case)))
      (should (equal (cdr case)
                     (apply #'claude-manager-worktrees-format-cell (car case)))))))

(ert-deftest claude-manager-worktrees-cell-of-a-dead-session-is-empty-even-if-its-repo-has-a-value ()
  "T211: a dead session shows nothing in WT while a live one of the repo shows the value."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (live (claude-manager-worktrees-test--primed l))
           (other (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-prime other (plist-get l :common) nil)
      (should (equal "2 340M" (claude-manager-worktrees-cell live)))
      (should (equal "2 340M" (claude-manager-worktrees-cell other)))
      (setf (claude-manager-session-state other) 'dead)
      (should (equal "" (claude-manager-worktrees-cell other)))
      (should (equal "2 340M" (claude-manager-worktrees-cell live))))))

(ert-deftest claude-manager-worktrees-cell-of-a-directory-outside-git-is-empty ()
  "T211: NOREPO leaves the cell empty."
  (claude-manager-worktrees-test-with
    (let* ((dir (claude-manager-worktrees-test-mkdir "plain"))
           (s (claude-manager-worktrees-test-session dir)))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) 'norepo)
      (claude-manager-worktrees-test-fire)
      (should (equal "" (claude-manager-worktrees-cell s))))))

;;; Keys (T187)

(ert-deftest claude-manager-worktrees-host-key-tells-hosts-apart-by-user-host-and-port-only ()
  "T187: local is `local'; user, host or port change the key; the path and plist copies do not."
  (let ((base '(:user "u" :host "h" :port "22" :path "/a")))
    (should (eq 'local (claude-manager-worktrees-host-key nil)))
    (should (equal (claude-manager-worktrees-host-key base)
                   (claude-manager-worktrees-host-key (copy-sequence base))))
    (should (equal (claude-manager-worktrees-host-key base)
                   (claude-manager-worktrees-host-key
                    '(:user "u" :host "h" :port "22" :path "/other"))))
    (dolist (changed '((:user "v" :host "h" :port "22" :path "/a")
                       (:user "u" :host "g" :port "22" :path "/a")
                       (:user "u" :host "h" :port "23" :path "/a")
                       (:user nil :host "h" :port "22" :path "/a")))
      (should-not (equal (claude-manager-worktrees-host-key base)
                         (claude-manager-worktrees-host-key changed))))
    (should-not (equal 'local (claude-manager-worktrees-host-key base)))))

;;; Cache and resolution (T185, T186, T188-T190, T221-T225)

(ert-deftest claude-manager-worktrees-two-never-computed-sessions-of-one-repo-measure-it-once ()
  "T185: two resolves with the same COMMON lead to one measure and one shared state."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (feature-x (claude-manager-worktrees-test-mkdir "feature-x"))
           (main (claude-manager-worktrees-test-session (plist-get l :repo)))
           (other (claude-manager-worktrees-test-session feature-x)))
      (claude-manager-worktrees-note-event main)
      (claude-manager-worktrees-note-event other)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (= 0 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-test--answer-all-resolves (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure))
       (plist-get l :common) (claude-manager-worktrees-test--340m l))
      (claude-manager-worktrees-test-fire-all)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (equal "2 340M" (claude-manager-worktrees-cell main)))
      (should (equal "2 340M" (claude-manager-worktrees-cell other)))
      (should (claude-manager-worktrees-state main))
      (should (eq (claude-manager-worktrees-state main)
                  (claude-manager-worktrees-state other))))))

(ert-deftest claude-manager-worktrees-same-path-on-two-hosts-is-two-repos ()
  "T186: local /x and remote /ssh:box:/x with the same COMMON are measured apart."
  (claude-manager-worktrees-test-with
    (let* ((tramp-mode t)
           (local-dir (claude-manager-worktrees-test-mkdir "x"))
           (local (claude-manager-worktrees-test-session local-dir))
           (remote (claude-manager-worktrees-test-session "/ssh:box:/x")))
      (claude-manager-worktrees-note-event local)
      (claude-manager-worktrees-note-event remote)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-pending 'resolve))))
      (claude-manager-worktrees-test--answer-all-resolves "/x/.git")
      (claude-manager-worktrees-test-fire)
      (let ((measures (claude-manager-worktrees-test-pending 'measure)))
        (should (= 2 (length measures)))
        (let ((local-call (cl-find nil measures :key (lambda (c) (plist-get c :remote))))
              (remote-call (cl-find-if (lambda (c) (plist-get c :remote)) measures)))
          (should local-call)
          (should remote-call)
          (should (equal "box" (plist-get (plist-get remote-call :remote) :host)))
          (should (equal "/x" (claude-manager-worktrees-test--call-dir remote-call)))
          (claude-manager-worktrees-test-answer-measure
           local-call "/x/.git" '((100 . "/x/.claude/worktrees/a") (100 . "/x/.claude/worktrees/b")))
          (claude-manager-worktrees-test-answer-measure
           remote-call "/x/.git" '((1048576 . "/x/.claude/worktrees/w")))))
      (claude-manager-worktrees-test-fire)
      (should (equal "2 200K" (claude-manager-worktrees-cell local)))
      (should (equal "1 1.0G" (claude-manager-worktrees-cell remote)))
      (should-not (eq (claude-manager-worktrees-state local)
                      (claude-manager-worktrees-state remote))))))

(ert-deftest claude-manager-worktrees-marks-only-sessions-inside-a-counted-worktree ()
  "T188: with 3 worktrees of 1.2 GiB, the worktree and its subdirectory get `*', main does not."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "fix-a" "fix-b" "fix-c"))
           (fix-a (car (plist-get l :wts)))
           (deep (claude-manager-worktrees-test-mkdir "r" ".claude" "worktrees" "fix-a" "src" "deep"))
           (main (claude-manager-worktrees-test-session (plist-get l :repo)))
           (in-wt (claude-manager-worktrees-test-session fix-a))
           (in-sub (claude-manager-worktrees-test-session deep)))
      (dolist (s (list main in-wt in-sub)) (claude-manager-worktrees-note-event s))
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test--answer-all-resolves (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--sizes (plist-get l :wts) '(1000000 200000 58291)))
      (claude-manager-worktrees-test-fire)
      (should (equal "3 1.2G" (claude-manager-worktrees-cell main)))
      (should (equal "3 1.2G*" (claude-manager-worktrees-cell in-wt)))
      (should (equal "3 1.2G*" (claude-manager-worktrees-cell in-sub))))))

(ert-deftest claude-manager-worktrees-unparseable-remote-dir-is-ignored-without-error ()
  "T189: a /sudo: directory starts no runner call, signals nothing and shows nothing."
  (claude-manager-worktrees-test-with
    (let* ((tramp-mode t)
           (s (claude-manager-worktrees-test-session "/sudo:root@box:/etc")))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire-all)
      (claude-manager-worktrees-refresh)
      (claude-manager-worktrees-test-fire-all)
      (should (null (claude-manager-worktrees-test-calls)))
      (should (equal "" (claude-manager-worktrees-cell s))))))

(ert-deftest claude-manager-worktrees-session-without-directory-arms-no-timer-and-starts-nothing ()
  "T190: an event of a session with no dir leaves `timer-list' as it was and calls no runner."
  (claude-manager-worktrees-test-with
    (let ((s (claude-manager-worktrees-test-session nil 'working))
          (timers (copy-sequence timer-list)))
      (claude-manager-worktrees-note-event s)
      (should (equal timers timer-list))
      (should (null (claude-manager-worktrees-test-schedule-timers)))
      (claude-manager-worktrees-test-fire-all)
      (should (null (claude-manager-worktrees-test-calls)))
      (should (equal "" (claude-manager-worktrees-cell s))))))

(ert-deftest claude-manager-worktrees-events-during-the-first-resolve-do-not-resolve-again ()
  "T221: Stop and SubagentStop while a directory resolves keep one resolve, then one measure."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
      (dotimes (_ 3) (claude-manager-worktrees-note-event s))
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fire-all)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (= 0 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-test--answer-all-resolves (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--340m l))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (equal "2 340M" (claude-manager-worktrees-cell s))))))

(ert-deftest claude-manager-worktrees-failed-resolve-shows-a-question-mark-and-waits-for-the-next-event ()
  "T222: no retry by timers or by time; the next event resolves again."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fail
       (car (claude-manager-worktrees-test-pending 'resolve)))
      (claude-manager-worktrees-test-fire)
      (should (equal "?" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1600.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (equal "?" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve)))))))

(ert-deftest claude-manager-worktrees-failed-resolve-is-not-retried-by-events-inside-the-interval ()
  "T227: resolve started at 1000 failed; events at 1010-1030 arm one timer due at 1060 and run nothing."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-set-clock 1000.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
      (claude-manager-worktrees-test-set-clock 1005.0)
      (claude-manager-worktrees-test-fail
       (car (claude-manager-worktrees-test-pending 'resolve)))
      (claude-manager-worktrees-test-fire)
      (should (equal "?" (claude-manager-worktrees-cell s)))
      (dolist (at '(1010.0 1020.0 1030.0))
        (claude-manager-worktrees-test-set-clock at)
        (claude-manager-worktrees-note-event s)
        (claude-manager-worktrees-test-fire)
        (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
        (should (equal "?" (claude-manager-worktrees-cell s)))
        (should (<= (length (claude-manager-worktrees-test-schedule-timers)) 1)))
      (should (claude-manager-worktrees-test--single-interval-timer-p 1060.0))
      (claude-manager-worktrees-test-set-clock 1061.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (= 1 (length (claude-manager-worktrees-test-pending 'resolve)))))))

(ert-deftest claude-manager-worktrees-refresh-resolves-a-failed-directory-inside-the-interval ()
  "T227: `g' 20 s after a failed resolve resolves again at once."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-set-clock 1000.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fail
       (car (claude-manager-worktrees-test-pending 'resolve)))
      (claude-manager-worktrees-test-fire)
      (should (equal "?" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1020.0)
      (claude-manager-worktrees-refresh)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve)))))))

(ert-deftest claude-manager-worktrees-norepo-is-empty-and-not-recomputed-until-refresh ()
  "T223: NOREPO shows nothing, later events call no runner, `g' resolves again."
  (claude-manager-worktrees-test-with
    (let* ((dir (claude-manager-worktrees-test-mkdir "plain"))
           (s (claude-manager-worktrees-test-session dir)))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) 'norepo)
      (claude-manager-worktrees-test-fire)
      (should (equal "" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1600.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fire-all)
      (should (= 1 (length (claude-manager-worktrees-test-calls))))
      (claude-manager-worktrees-refresh)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (= 0 (length (claude-manager-worktrees-test-calls 'measure)))))))

(ert-deftest claude-manager-worktrees-second-resolve-during-a-measure-starts-no-second-measure ()
  "T224: another directory of the repo resolving while it is measured only marks it dirty."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (feature-x (claude-manager-worktrees-test-mkdir "feature-x"))
           (main (claude-manager-worktrees-test-session (plist-get l :repo)))
           (other (claude-manager-worktrees-test-session feature-x)))
      (claude-manager-worktrees-note-event main)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (claude-manager-worktrees-note-event other)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fire-all)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (let ((state (claude-manager-worktrees-state main)))
        (should (plist-get state :running))
        (should (plist-get state :dirty))))))

(ert-deftest claude-manager-worktrees-session-reached-through-a-symlink-is-inside-the-worktree ()
  "T225: a local session dir that is a symlink into a counted worktree gets `*'."
  :tags '(:integration)
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "wt1"))
           (wt (car (plist-get l :wts)))
           (link (claude-manager-worktrees-test-path "link-to-wt"))
           (_ (make-symbolic-link wt link))
           (s (claude-manager-worktrees-test-session link)))
      (claude-manager-worktrees-test-prime
       s (plist-get l :common) (list (cons 100 wt)))
      (should (equal "1 100K*" (claude-manager-worktrees-cell s))))))

;;; Scheduler (T191-T197)

(ert-deftest claude-manager-worktrees-first-event-resolves-then-measures-and-shows-an-ellipsis-meanwhile ()
  "T191: nothing runs inside the event; resolve then measure; `…' until the result."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-note-event s)
      (should (null (claude-manager-worktrees-test-calls)))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-pending 'resolve))))
      (should (equal "…" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (should (equal "…" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--340m l))
      (claude-manager-worktrees-test-fire)
      (should (equal "2 340M" (claude-manager-worktrees-cell s))))))

(defun claude-manager-worktrees-test--single-interval-timer-p (fake-due)
  "Non-nil if exactly one scheduler timer is pending and it is due at FAKE-DUE."
  (let ((timers (claude-manager-worktrees-test-schedule-timers)))
    (and (= 1 (length timers))
         (< (abs (- fake-due (claude-manager-worktrees-test-timer-due (car timers))))
            0.5))))

(ert-deftest claude-manager-worktrees-events-inside-the-interval-wait-for-one-timer ()
  "T192: measured at 100, events at 110, 120 and 130 run nothing and leave one timer due at 160."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-set-clock 100.0)
      (claude-manager-worktrees-test-prime s (plist-get l :common)
                                           (claude-manager-worktrees-test--340m l))
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (dolist (at '(110.0 120.0 130.0))
        (claude-manager-worktrees-test-set-clock at)
        (claude-manager-worktrees-note-event s)
        (claude-manager-worktrees-test-fire)
        (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
        (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve)))))
      (should (claude-manager-worktrees-test--single-interval-timer-p 160.0))
      (claude-manager-worktrees-test-set-clock 161.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure)))))))

(ert-deftest claude-manager-worktrees-subagent-stop-while-measuring-reruns-once-after-the-interval ()
  "T193: an event during a measure runs nothing concurrently and reruns once at last+60."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-set-clock 100.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test--answer-all-resolves (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (claude-manager-worktrees-test-set-clock 110.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (plist-get (claude-manager-worktrees-state s) :dirty))
      (claude-manager-worktrees-test-set-clock 120.0)
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--340m l))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (claude-manager-worktrees-test--single-interval-timer-p 160.0))
      (claude-manager-worktrees-test-set-clock 161.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--340m l))
      (claude-manager-worktrees-test-set-clock 400.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'measure)))))))

(ert-deftest claude-manager-worktrees-event-during-the-initial-resolve-gives-one-resolve-and-one-measure ()
  "T193: a SubagentStop while the directory resolves is absorbed by the pending resolve."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test--answer-all-resolves (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-calls 'resolve))))
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure)))))))

(ert-deftest claude-manager-worktrees-refresh-skips-the-interval-but-not-the-one-at-a-time-rule ()
  "T194: refresh 5 s after a measure measures at once; during a measure it queues one rerun."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-set-clock 100.0)
      (claude-manager-worktrees-test-prime s (plist-get l :common)
                                           (claude-manager-worktrees-test--340m l))
      (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-test-set-clock 105.0)
      (claude-manager-worktrees-refresh)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (claude-manager-worktrees-test-set-clock 106.0)
      (claude-manager-worktrees-refresh)
      (claude-manager-worktrees-test-fire)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--340m l))
      (claude-manager-worktrees-test-set-clock 200.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 3 (length (claude-manager-worktrees-test-calls 'measure))))
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure)))))))

(ert-deftest claude-manager-worktrees-dead-session-triggers-nothing-and-shows-nothing ()
  "T195: events and process exit of dead sessions run nothing; their cells are empty."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (l2 (claude-manager-worktrees-test--layout "r2" "a" "b"))
           (live (claude-manager-worktrees-test--primed l))
           (doomed (claude-manager-worktrees-test--primed l2))
           (dead-dir (claude-manager-worktrees-test-mkdir "dead-repo"))
           (dead (claude-manager-worktrees-test-session dead-dir 'dead)))
      (should (equal "2 340M" (claude-manager-worktrees-cell doomed)))
      (setf (claude-manager-session-state doomed) 'dead)
      (let ((n (length (claude-manager-worktrees-test-calls))))
        (claude-manager-worktrees-test-set-clock 2000.0)
        (claude-manager-worktrees-note-event doomed)
        (claude-manager-worktrees-note-event dead)
        (claude-manager-events-apply doomed (list :name 'process-exit))
        (claude-manager-worktrees-test-fire)
        (claude-manager-worktrees-test-fire-all)
        (should (= n (length (claude-manager-worktrees-test-calls)))))
      (should (equal "" (claude-manager-worktrees-cell doomed)))
      (should (equal "" (claude-manager-worktrees-cell dead)))
      (should (equal "2 340M" (claude-manager-worktrees-cell live))))))

(ert-deftest claude-manager-worktrees-idle-sessions-with-an-open-panel-run-nothing-as-time-passes ()
  "T196: ten minutes, panel ticks and every timer fired start no computation."
  (claude-manager-worktrees-test-with
    (let* ((l1 (claude-manager-worktrees-test--layout "r1" "a" "b"))
           (l2 (claude-manager-worktrees-test--layout "r2" "a" "b"))
           (s1 (claude-manager-worktrees-test--primed l1))
           (s2 (claude-manager-worktrees-test--primed l2))
           (n (length (claude-manager-worktrees-test-calls))))
      (ignore s1 s2)
      (claude-manager-panel-open)
      (claude-manager-worktrees-test-set-clock 1600.0)
      (dotimes (_ 3)
        (claude-manager-panel-refresh)
        (claude-manager-worktrees-test-fire-all))
      (should (= n (length (claude-manager-worktrees-test-calls)))))))

(ert-deftest claude-manager-worktrees-interval-is-per-repo ()
  "T197: an event in repo B right after repo A was measured runs B at once."
  (claude-manager-worktrees-test-with
    (let* ((la (claude-manager-worktrees-test--layout "ra" "a"))
           (lb (claude-manager-worktrees-test--layout "rb" "a"))
           (a (claude-manager-worktrees-test-session (plist-get la :repo)))
           (b (claude-manager-worktrees-test-session (plist-get lb :repo))))
      (claude-manager-worktrees-test-set-clock 100.0)
      (claude-manager-worktrees-test-prime a (plist-get la :common)
                                           (claude-manager-worktrees-test--sizes
                                            (plist-get la :wts) '(100)))
      (claude-manager-worktrees-test-set-clock 101.0)
      (claude-manager-worktrees-note-event b)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) (plist-get lb :common))
      (claude-manager-worktrees-test-fire)
      (let ((measures (claude-manager-worktrees-test-pending 'measure)))
        (should (= 1 (length measures)))
        (should (equal (plist-get lb :repo)
                       (claude-manager-worktrees-test--call-dir (car measures))))))))

;;; Failures (T203-T205)

(ert-deftest claude-manager-worktrees-failed-recompute-keeps-the-value-with-a-question-mark-until-the-next-event ()
  "T203: `2 340M' then a failed measure shows `2 340M?'; no retry by time; the next Stop runs."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
           (s (claude-manager-worktrees-test--primed l)))
      (should (equal "2 340M" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1100.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
      (claude-manager-worktrees-test-fail
       (car (claude-manager-worktrees-test-pending 'measure)))
      (claude-manager-worktrees-test-fire)
      (should (equal "2 340M?" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1700.0)
      (claude-manager-worktrees-test-fire-all)
      (should (= 2 (length (claude-manager-worktrees-test-calls 'measure))))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (should (= 3 (length (claude-manager-worktrees-test-calls 'measure)))))))

(ert-deftest claude-manager-worktrees-failure-without-a-useful-previous-value-shows-only-a-question-mark ()
  "T204: a failed first measure, and a failure after a count of 0, both show `?'."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-resolve
       (car (claude-manager-worktrees-test-pending 'resolve)) (plist-get l :common))
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fail (car (claude-manager-worktrees-test-pending 'measure)))
      (claude-manager-worktrees-test-fire)
      (should (equal "?" (claude-manager-worktrees-cell s)))))
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a"))
           (s (claude-manager-worktrees-test-session (plist-get l :repo))))
      (claude-manager-worktrees-test-prime s (plist-get l :common) nil)
      (should (equal "" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1100.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fail (car (claude-manager-worktrees-test-pending 'measure)))
      (claude-manager-worktrees-test-fire)
      (should (equal "?" (claude-manager-worktrees-cell s))))))

(ert-deftest claude-manager-worktrees-successful-recompute-clears-the-question-mark ()
  "T205: after `2 340M?' a good measure shows the new value without `?'."
  (claude-manager-worktrees-test-with
    (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b" "c"))
           (s (claude-manager-worktrees-test--primed
               (list :repo (plist-get l :repo) :common (plist-get l :common)
                     :wts (list (car (plist-get l :wts)) (cadr (plist-get l :wts)))))))
      (claude-manager-worktrees-test-set-clock 1100.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-fail (car (claude-manager-worktrees-test-pending 'measure)))
      (claude-manager-worktrees-test-fire)
      (should (equal "2 340M?" (claude-manager-worktrees-cell s)))
      (claude-manager-worktrees-test-set-clock 1200.0)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire)
      (claude-manager-worktrees-test-answer-measure
       (car (claude-manager-worktrees-test-pending 'measure)) (plist-get l :common)
       (claude-manager-worktrees-test--sizes (plist-get l :wts) '(524288 262144 262144)))
      (claude-manager-worktrees-test-fire)
      (should (equal "3 1.0G" (claude-manager-worktrees-cell s))))))

;;; Scheduler timers on the fake queue (T84-T86)

(defun claude-manager-worktrees-test--fake-schedule-timers ()
  "Fake timers (DUE FN . ARGS) that run the worktrees scheduler."
  (cl-remove-if-not (lambda (e) (eq (cadr e) #'claude-manager-worktrees-schedule))
                    (claude-manager-test-fake-timers)))

(defmacro claude-manager-worktrees-test--with-fake-clock (&rest body)
  "Run BODY in a worktrees env on the fake clock (1000.0) with the fake runner."
  (declare (indent 0))
  `(with-timeout (30 (ert-fail "hang"))
     (claude-manager-worktrees-test-with-env
       (claude-manager-test-with-clock 1000.0
         (claude-manager-worktrees-test-with-runner ,@body)))))

(defun claude-manager-worktrees-test--primed-with-pending-timer ()
  "Measure at 1100, events at 1110 and 1120; return the session.
Leaves one scheduler timer pending, due at 1160."
  (let* ((l (claude-manager-worktrees-test--layout "r" "a" "b"))
         (s (claude-manager-worktrees-test-session (plist-get l :repo))))
    (claude-manager-test-set-clock 1100.0)
    (claude-manager-worktrees-test-prime s (plist-get l :common)
                                         (claude-manager-worktrees-test--340m l))
    (dolist (at '(1110.0 1120.0))
      (claude-manager-test-set-clock at)
      (claude-manager-worktrees-note-event s)
      (claude-manager-worktrees-test-fire))
    s))

(ert-deftest claude-manager-worktrees-events-inside-the-interval-leave-one-scheduler-timer-on-the-fake-queue ()
  "T84: measured at 1100, events at 1110 and 1120 leave one timer due 1160; it measures again only then."
  (claude-manager-worktrees-test--with-fake-clock
    (claude-manager-worktrees-test--primed-with-pending-timer)
    (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
    (let ((timers (claude-manager-worktrees-test--fake-schedule-timers)))
      (should (= 1 (length timers)))
      (should (< (abs (- 1160.0 (car (car timers)))) 1e-6)))
    (claude-manager-test-advance-clock 39.9)
    (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
    (claude-manager-test-advance-clock (- 1160.0 (claude-manager-now)))
    (should (= 2 (length (claude-manager-worktrees-test-calls 'measure))))))

(ert-deftest claude-manager-worktrees-reset-cancels-the-pending-scheduler-timer-on-the-fake-queue ()
  "T85: after reset no scheduler timer is left, and time passing starts no run."
  (claude-manager-worktrees-test--with-fake-clock
    (claude-manager-worktrees-test--primed-with-pending-timer)
    (should (= 1 (length (claude-manager-worktrees-test--fake-schedule-timers))))
    (let ((calls (length (claude-manager-worktrees-test-calls))))
      (claude-manager-worktrees-reset)
      (should (null (claude-manager-worktrees-test--fake-schedule-timers)))
      (claude-manager-test-advance-clock 100)
      (should (= calls (length (claude-manager-worktrees-test-calls)))))))

(ert-deftest claude-manager-worktrees-timer-left-pending-by-an-earlier-clock-scope-does-not-block-a-new-one ()
  "T86: a timer whose fake queue is gone is not pending: the same key arms again, and reset copes."
  (claude-manager-worktrees-test-with-env
    (claude-manager-worktrees-test-with-runner
      (with-timeout (30 (ert-fail "hang"))
        (let* ((l (claude-manager-worktrees-test--layout "r" "a"))
               (s (claude-manager-worktrees-test-session (plist-get l :repo))))
          (claude-manager-test-with-clock 1000.0
            (claude-manager-worktrees-note-event s)
            (should (= 1 (length (claude-manager-worktrees-test--fake-schedule-timers)))))
          (claude-manager-test-with-clock 2000.0
            (should (null (claude-manager-worktrees-test--fake-schedule-timers)))
            (claude-manager-worktrees-note-event s)
            (should (= 1 (length (claude-manager-worktrees-test--fake-schedule-timers))))
            (should-not (condition-case err (progn (claude-manager-worktrees-reset) nil)
                          (error err)))
            (should (null (claude-manager-worktrees-test--fake-schedule-timers)))))))))

(provide 'claude-manager-worktrees-test)
;;; claude-manager-worktrees-test.el ends here
