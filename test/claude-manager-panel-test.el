;;; claude-manager-panel-test.el --- Tests for panel rendering  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-model nil t)
(require 'claude-manager-panel nil t)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-core-test-helper)
(require 'tramp)

(defconst claude-manager-panel-test--t0 100000.0 "Fixed clock origin.")

(defun claude-manager-panel-test--mk (id state ago &rest args)
  "Register a session ID in STATE that changed AGO seconds before the fixed clock."
  (claude-manager-session-register
   (apply #'make-claude-manager-session
          (append args
                  (list :id id :dir (format "/tmp/proj-%s" id) :state state
                        :changed-at (- claude-manager-panel-test--t0 ago))))))

(defmacro claude-manager-panel-test--with (&rest body)
  "Run BODY with an empty registry, a fixed clock and a clean panel."
  (declare (indent 0))
  `(let ((claude-manager--registry (make-hash-table :test 'equal))
         (claude-manager-redraw-functions nil)
         (window-buffer-change-functions (default-value 'window-buffer-change-functions))
         (window-selection-change-functions (default-value 'window-selection-change-functions)))
     (claude-manager-test-with-clock claude-manager-panel-test--t0
       (unwind-protect (progn ,@body)
         (when-let* ((b (get-buffer "*claude-manager*")))
           (let ((kill-buffer-query-functions nil)) (kill-buffer b)))
         (when (and (boundp 'claude-manager-panel--tick-timer)
                    (timerp claude-manager-panel--tick-timer))
           (cancel-timer claude-manager-panel--tick-timer))))))

(defun claude-manager-panel-test--ids (sessions)
  (mapcar #'claude-manager-session-id sessions))

(defun claude-manager-panel-test--rows ()
  "Return the panel rows as a list of (ID . COLUMN-VECTOR)."
  (with-current-buffer (claude-manager-panel-buffer)
    (save-excursion
      (goto-char (point-min))
      (let (rows)
        (while (not (eobp))
          (when-let* ((id (tabulated-list-get-id)))
            (push (cons id (append (tabulated-list-get-entry) nil)) rows))
          (forward-line 1))
        (nreverse rows)))))

(defun claude-manager-panel-test--row-ids ()
  (mapcar #'car (claude-manager-panel-test--rows)))

(defun claude-manager-panel-test--show ()
  "Display the panel buffer in the selected window."
  (set-window-buffer (selected-window) (claude-manager-panel-buffer)))

(defun claude-manager-panel-test--hide ()
  (set-window-buffer (selected-window) (get-buffer-create "*cm-other*")))

(defun claude-manager-panel-test--timer-live-p ()
  (and (boundp 'claude-manager-panel--tick-timer)
       (timerp claude-manager-panel--tick-timer)
       (memq claude-manager-panel--tick-timer timer-list)
       t))

(defun claude-manager-panel-test--fire-tick ()
  (let ((tm claude-manager-panel--tick-timer))
    (apply (timer--function tm) (timer--args tm))))

;; Window-change hooks never run in batch (no redisplay): emulate it.
(defun claude-manager-panel-test--run-window-change-hooks (buffer)
  "Run `window-buffer-change-functions' as redisplay would after BUFFER was shown.
Buffer-local functions of BUFFER get the window, then the global ones the frame."
  (let ((win (selected-window)))
    (with-current-buffer buffer
      (when (local-variable-p 'window-buffer-change-functions)
        (dolist (fn (buffer-local-value 'window-buffer-change-functions buffer))
          (unless (eq fn t) (funcall fn win)))))
    (dolist (fn (default-value 'window-buffer-change-functions))
      (unless (eq fn t) (funcall fn (window-frame win))))))

(defun claude-manager-panel-test--tick-timer-count ()
  "Count timers in `timer-list' that run the panel tick."
  (cl-count-if (lambda (tm) (eq (timer--function tm) #'claude-manager-panel--tick))
               timer-list))

;;; Ordering (T75, T76, T77)

(ert-deftest claude-manager-panel-sort-puts-states-in-attention-order ()
  (claude-manager-panel-test--with
    (let* ((ss (list (claude-manager-panel-test--mk "dead" 'dead 5)
                     (claude-manager-panel-test--mk "idle" 'idle 5)
                     (claude-manager-panel-test--mk "work" 'working 5)
                     (claude-manager-panel-test--mk "done" 'done 5)
                     (claude-manager-panel-test--mk "perm" 'needs-permission 5))))
      (should (equal '("perm" "done" "work" "idle" "dead")
                     (claude-manager-panel-test--ids
                      (claude-manager-panel-sort ss)))))))

(ert-deftest claude-manager-panel-sort-puts-older-state-change-first-within-a-state ()
  (claude-manager-panel-test--with
    (let ((ss (list (claude-manager-panel-test--mk "recent" 'done 60)
                    (claude-manager-panel-test--mk "old" 'done 600))))
      (should (equal '("old" "recent")
                     (claude-manager-panel-test--ids
                      (claude-manager-panel-sort ss)))))))

(ert-deftest claude-manager-panel-sort-breaks-equal-timestamps-deterministically-by-id ()
  (claude-manager-panel-test--with
    (let* ((a (claude-manager-panel-test--mk "a" 'working 30))
           (b (claude-manager-panel-test--mk "b" 'working 30))
           (c (claude-manager-panel-test--mk "c" 'working 30)))
      (should (equal '("a" "b" "c")
                     (claude-manager-panel-test--ids
                      (claude-manager-panel-sort (list c a b)))))
      (should (equal '("a" "b" "c")
                     (claude-manager-panel-test--ids
                      (claude-manager-panel-sort (list b c a))))))))

(ert-deftest claude-manager-panel-session-needing-permission-moves-to-first-row-on-refresh ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "w" 'working 50)
    (claude-manager-panel-test--mk "i" 'idle 40)
    (let ((x (claude-manager-panel-test--mk "x" 'working 10)))
      (claude-manager-panel-open)
      (should-not (equal "x" (car (claude-manager-panel-test--row-ids))))
      (setf (claude-manager-session-state x) 'needs-permission)
      (claude-manager-panel-refresh)
      (should (equal "x" (car (claude-manager-panel-test--row-ids)))))))

;;; Listing (T78)

(ert-deftest claude-manager-panel-lists-sessions-of-different-projects-as-three-flat-rows ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "s1" 'working 5 :dir "/home/u/proj-a")
    (claude-manager-panel-test--mk "s2" 'idle 5 :dir "/home/u/proj-a")
    (claude-manager-panel-test--mk "s3" 'dead 5 :dir "/home/u/proj-b")
    (claude-manager-panel-open)
    (should (= 3 (length (claude-manager-panel-test--rows))))
    (with-current-buffer (claude-manager-panel-buffer)
      ;; Every body line is a session row: no section or header lines.
      (goto-char (point-min))
      (while (not (eobp))
        (should (tabulated-list-get-id))
        (forward-line 1)))))

;;; Row content (T79, T80, T81)

(ert-deftest claude-manager-panel-row-shows-state-name-tag-and-elapsed-time ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "s1" 'working 10
                                   :name "Fix parser" :tags '("aoc-2026"))
    (claude-manager-panel-open)
    (should (equal '("s1" "WORKING" "Fix parser" "aoc-2026" "10s" "" "" "—" "" "local")
                   (car (claude-manager-panel-test--rows))))))

(defun claude-manager-panel-test--cells (&rest args)
  "Open the panel with one session s1 built from ARGS; return its column list (no id)."
  (apply #'claude-manager-panel-test--mk "s1" args)
  (claude-manager-panel-open)
  (cdr (car (claude-manager-panel-test--rows))))

(ert-deftest claude-manager-panel-tool-shows-only-while-working-or-waiting-for-permission ()
  (dolist (case '((working . "Bash") (needs-permission . "Bash")
                  (idle . "") (done . "") (dead . "")))
    (ert-info ((symbol-name (car case)))
      (claude-manager-panel-test--with
        (should (equal (cdr case)
                       (nth 4 (claude-manager-panel-test--cells
                               (car case) 5 :name "n" :tool "Bash"))))))))

(ert-deftest claude-manager-panel-subagent-count-is-a-number-or-empty ()
  (dolist (case '((nil . "") (("a1" "a2") . "2") (("a1") . "1")))
    (claude-manager-panel-test--with
      (should (equal (cdr case)
                     (nth 5 (claude-manager-panel-test--cells
                             'working 5 :name "n" :subagents (car case))))))))

(ert-deftest claude-manager-panel-context-is-a-percentage-or-a-dash ()
  (dolist (case '((nil . "—") (25 . "25%") (0 . "0%") (100 . "100%")))
    (claude-manager-panel-test--with
      (should (equal (cdr case)
                     (nth 6 (claude-manager-panel-test--cells
                             'working 5 :name "n" :context (car case))))))))

(ert-deftest claude-manager-panel-host-column-names-the-machine ()
  (let ((tramp-mode t))
    (dolist (case '(("/tmp/proj" . "local")
                    ("/ssh:dev@build-box:~/proj" . "build-box")
                    ("/ssh:u@mac#2222:/x" . "mac")))
      (ert-info ((car case))
        (claude-manager-panel-test--with
          (should (equal (cdr case)
                         (nth 8 (claude-manager-panel-test--cells
                                 'working 5 :name "n" :dir (car case))))))))
    (claude-manager-panel-test--with
      (should (equal "build-box"
                     (nth 8 (claude-manager-panel-test--cells
                             'dead 5 :name "n" :dir "/ssh:dev@build-box:~/proj")))))))

(ert-deftest claude-manager-panel-unparseable-remote-dir-shows-a-question-mark-and-other-rows-render ()
  (let ((tramp-mode t))
    (claude-manager-panel-test--with
      (claude-manager-panel-test--mk "bad" 'working 5 :name "x"
                                     :dir "/sudo:root@box:/etc")
      (claude-manager-panel-test--mk "ok" 'idle 6 :name "y")
      (claude-manager-panel-open)
      (let ((rows (claude-manager-panel-test--rows)))
        (should (equal "?" (nth 9 (assoc "bad" rows))))
        (should (equal "" (nth 8 (assoc "bad" rows))))
        (should (equal "local" (nth 9 (assoc "ok" rows))))))))

(ert-deftest claude-manager-panel-columns-are-state-name-tags-time-tool-subagents-context-worktrees-host ()
  "T212: the WT column is 8 wide and sits after Ctx and before Host."
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (with-current-buffer (claude-manager-panel-buffer)
      (should (equal [("State" 12 nil) ("Name" 30 nil) ("Tags" 20 nil)
                      ("Time" 6 nil) ("Tool" 10 nil) ("Sub" 3 nil)
                      ("Ctx" 4 nil) ("WT" 8 nil) ("Host" 10 nil)]
                     tabulated-list-format)))))

;;; Worktrees column (T213, T214)

(defun claude-manager-panel-test--wt-session (state)
  "Register a session in STATE in a real directory; return it."
  (claude-manager-worktrees-test-session (claude-manager-test-make-socket-dir) state))

(ert-deftest claude-manager-panel-row-shows-the-worktrees-of-the-repo-in-the-wt-column ()
  "T213: a repo with 2 worktrees of 1258291 KiB shows `2 1.2G' between Ctx and Host."
  (claude-manager-panel-test--with
    (claude-manager-worktrees-test-with-runner
      (let ((s (claude-manager-panel-test--wt-session 'idle)))
        (claude-manager-worktrees-test-prime
         s "/repo/.git" '((1000000 . "/repo/.claude/worktrees/a")
                          (258291 . "/repo/.claude/worktrees/b")))
        (claude-manager-panel-open)
        (let ((cells (cdr (assoc (claude-manager-session-id s)
                                 (claude-manager-panel-test--rows)))))
          (should (equal "—" (nth 6 cells)))
          (should (equal "2 1.2G" (nth 7 cells)))
          (should (equal "local" (nth 8 cells))))))))

(ert-deftest claude-manager-panel-wt-cell-of-a-dead-session-is-empty ()
  "T213: the row of a dead session leaves WT empty."
  (claude-manager-panel-test--with
    (claude-manager-worktrees-test-with-runner
      (let ((s (claude-manager-panel-test--wt-session 'idle)))
        (claude-manager-worktrees-test-prime
         s "/repo/.git" '((100 . "/repo/.claude/worktrees/a")))
        (setf (claude-manager-session-state s) 'dead)
        (claude-manager-panel-open)
        (should (equal "" (nth 7 (cdr (assoc (claude-manager-session-id s)
                                             (claude-manager-panel-test--rows))))))))))

(ert-deftest claude-manager-panel-row-updates-after-a-worktrees-computation-completes-and-timers-run ()
  "T214: the row shows the new value once the callback ran and the due timers fired."
  (claude-manager-panel-test--with
    (claude-manager-worktrees-test-with-runner
      (add-hook 'claude-manager-redraw-functions #'claude-manager-panel-refresh)
      (let ((s (claude-manager-panel-test--wt-session 'idle))
            (wt-column (lambda (id)
                         (nth 7 (cdr (assoc id (claude-manager-panel-test--rows)))))))
        (claude-manager-panel-open)
        (should (equal "" (funcall wt-column (claude-manager-session-id s))))
        (claude-manager-worktrees-note-event s)
        (claude-manager-worktrees-test-fire)
        (claude-manager-worktrees-test-answer-resolve
         (car (claude-manager-worktrees-test-pending 'resolve)) "/repo/.git")
        (claude-manager-worktrees-test-fire)
        (claude-manager-worktrees-test-answer-measure
         (car (claude-manager-worktrees-test-pending 'measure)) "/repo/.git"
         '((1000000 . "/repo/.claude/worktrees/a") (258291 . "/repo/.claude/worktrees/b")))
        (claude-manager-test-run-timers)
        (claude-manager-test-run-timers)
        (should (equal "2 1.2G" (funcall wt-column (claude-manager-session-id s))))))))

(ert-deftest claude-manager-panel-tags-render-joined-by-a-single-space ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "s1" 'idle 5 :name "n" :tags '("guix" "urgente"))
    (claude-manager-panel-open)
    (should (equal "guix urgente"
                   (nth 3 (car (claude-manager-panel-test--rows)))))))

(ert-deftest claude-manager-panel-state-labels-are-in-english ()
  (should (equal "PERMISSION" (claude-manager-panel-state-label 'needs-permission)))
  (should (equal "DONE" (claude-manager-panel-state-label 'done)))
  (should (equal "WORKING" (claude-manager-panel-state-label 'working)))
  (should (equal "IDLE" (claude-manager-panel-state-label 'idle)))
  (should (equal "DEAD" (claude-manager-panel-state-label 'dead))))

(ert-deftest claude-manager-panel-elapsed-time-uses-the-largest-whole-unit ()
  (should (equal "0s" (claude-manager-panel-format-elapsed 0)))
  (should (equal "59s" (claude-manager-panel-format-elapsed 59)))
  (should (equal "1m" (claude-manager-panel-format-elapsed 60)))
  (should (equal "59m" (claude-manager-panel-format-elapsed 3599)))
  (should (equal "1h" (claude-manager-panel-format-elapsed 3600)))
  (should (equal "23h" (claude-manager-panel-format-elapsed 86399)))
  (should (equal "1d" (claude-manager-panel-format-elapsed 86400))))

(ert-deftest claude-manager-panel-elapsed-time-floors-fractions ()
  (should (equal "59s" (claude-manager-panel-format-elapsed 59.9)))
  (should (equal "1m" (claude-manager-panel-format-elapsed 119.9))))

;;; Name column

(ert-deftest claude-manager-panel-name-prefers-manual-name-over-title-and-directory ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "s1" 'idle 5 :name "Manual" :title "Auto"
                                   :dir "/home/u/cv-maker")
    (claude-manager-panel-open)
    (should (equal "Manual" (nth 2 (car (claude-manager-panel-test--rows)))))))

(ert-deftest claude-manager-panel-name-falls-back-to-title-then-directory-basename ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "t" 'idle 5 :title "Auto title"
                                   :dir "/home/u/cv-maker")
    (claude-manager-panel-test--mk "d" 'idle 5 :dir "/home/u/cv-maker")
    (claude-manager-panel-open)
    (let ((rows (claude-manager-panel-test--rows)))
      (should (equal "Auto title" (nth 2 (assoc "t" rows))))
      (should (equal "cv-maker" (nth 2 (assoc "d" rows)))))))

(ert-deftest claude-manager-panel-empty-manual-name-falls-back-to-automatic-name ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "e" 'idle 5 :name "" :title "Auto title"
                                   :dir "/home/u/cv-maker")
    (claude-manager-panel-test--mk "f" 'idle 5 :name "" :dir "/home/u/cv-maker/")
    (claude-manager-panel-open)
    (let ((rows (claude-manager-panel-test--rows)))
      (should (equal "Auto title" (nth 2 (assoc "e" rows))))
      (should (equal "cv-maker" (nth 2 (assoc "f" rows)))))))

(ert-deftest claude-manager-panel-name-column-uses-the-name-function ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "s1" 'idle 5 :name "Manual")
    (let ((claude-manager-panel-name-function
           (lambda (s) (concat "custom-" (claude-manager-session-id s)))))
      (claude-manager-panel-open)
      (should (equal "custom-s1" (nth 2 (car (claude-manager-panel-test--rows))))))))

;;; Cursor (T82)

(ert-deftest claude-manager-panel-cursor-follows-its-session-when-rows-move ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 50)
    (claude-manager-panel-test--mk "b" 'working 40)
    (let ((c (claude-manager-panel-test--mk "c" 'idle 30)))
      (claude-manager-panel-open)
      (with-current-buffer (claude-manager-panel-buffer)
        (goto-char (point-min))
        (while (not (equal "c" (tabulated-list-get-id)))
          (forward-line 1)))
      (setf (claude-manager-session-state c) 'needs-permission)
      (claude-manager-panel-refresh)
      (should (equal "c" (car (claude-manager-panel-test--row-ids))))
      (with-current-buffer (claude-manager-panel-buffer)
        (should (equal "c" (tabulated-list-get-id)))))))

(ert-deftest claude-manager-panel-cursor-lands-on-a-valid-row-when-its-session-is-removed ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 50)
    (claude-manager-panel-test--mk "b" 'working 40)
    (claude-manager-panel-test--mk "c" 'idle 30)
    (claude-manager-panel-open)
    (with-current-buffer (claude-manager-panel-buffer)
      (goto-char (point-min))
      (while (not (equal "c" (tabulated-list-get-id)))
        (forward-line 1)))
    (claude-manager-session-remove "c")
    (claude-manager-panel-refresh)
    (with-current-buffer (claude-manager-panel-buffer)
      (should (member (tabulated-list-get-id) '("a" "b"))))))

(ert-deftest claude-manager-panel-refresh-of-an-empty-registry-renders-no-rows-without-error ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 50)
    (claude-manager-panel-open)
    (claude-manager-session-remove "a")
    (claude-manager-panel-refresh)
    (should (null (claude-manager-panel-test--rows)))
    (claude-manager-panel-open)
    (should (null (claude-manager-panel-test--rows)))))

;;; Refresh without panel (T83) and redraw hook

(ert-deftest claude-manager-panel-refresh-without-a-panel-does-nothing-and-creates-none ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 5)
    (should-not (get-buffer "*claude-manager*"))
    (claude-manager-panel-refresh)
    (should-not (get-buffer "*claude-manager*"))))

(ert-deftest claude-manager-panel-refresh-after-the-panel-was-killed-does-not-recreate-it ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 5)
    (claude-manager-panel-open)
    (kill-buffer (claude-manager-panel-buffer))
    (should-not (claude-manager-panel-buffer))
    (claude-manager-panel-refresh)
    (should-not (get-buffer "*claude-manager*"))
    (should-not (claude-manager-panel-buffer))))

(ert-deftest claude-manager-panel-mode-hooks-refresh-into-the-redraw-functions ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (should (memq 'claude-manager-panel-refresh claude-manager-redraw-functions))))

(ert-deftest claude-manager-panel-refresh-shows-sessions-registered-after-opening ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (should (null (claude-manager-panel-test--rows)))
    (claude-manager-panel-test--mk "late" 'working 5)
    (claude-manager-panel-refresh)
    (should (equal '("late") (claude-manager-panel-test--row-ids)))))

;;; Tick (T84)

(ert-deftest claude-manager-panel-tick-timer-is-not-running-while-the-panel-is-hidden ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 10)
    (claude-manager-panel-open)
    (claude-manager-panel-test--hide)
    (should (boundp 'claude-manager-panel--tick-timer))
    (when (claude-manager-panel-test--timer-live-p)
      (claude-manager-panel-test--fire-tick))
    (should-not (claude-manager-panel-test--timer-live-p))))

(ert-deftest claude-manager-panel-tick-updates-elapsed-column-while-visible ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 10)
    (claude-manager-panel-open)
    (claude-manager-panel-test--show)
    (claude-manager-panel-open)
    (should (claude-manager-panel-test--timer-live-p))
    (should (equal "10s" (nth 4 (car (claude-manager-panel-test--rows)))))
    (claude-manager-test-set-clock (+ claude-manager-panel-test--t0 5))
    (claude-manager-panel-test--fire-tick)
    (should (equal "15s" (nth 4 (car (claude-manager-panel-test--rows)))))))

(ert-deftest claude-manager-panel-tick-timer-repeats-every-second ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--show)
    (claude-manager-panel-open)
    (should (claude-manager-panel-test--timer-live-p))
    (should (equal 1 (timer--repeat-delay claude-manager-panel--tick-timer)))))

(ert-deftest claude-manager-panel-tick-timer-is-cancelled-when-the-buffer-is-killed ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--show)
    (claude-manager-panel-open)
    (should (claude-manager-panel-test--timer-live-p))
    (claude-manager-panel-test--hide)
    (kill-buffer (claude-manager-panel-buffer))
    (should-not (claude-manager-panel-test--timer-live-p))))

(ert-deftest claude-manager-panel-tick-timer-restarts-when-the-panel-is-shown-again ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--show)
    (claude-manager-panel-open)
    (claude-manager-panel-test--hide)
    (when (claude-manager-panel-test--timer-live-p)
      (claude-manager-panel-test--fire-tick))
    (should-not (claude-manager-panel-test--timer-live-p))
    (claude-manager-panel-test--show)
    (claude-manager-panel-open)
    (should (claude-manager-panel-test--timer-live-p))))

(ert-deftest claude-manager-panel-never-runs-two-tick-timers-at-once ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--show)
    (claude-manager-panel-open)
    (claude-manager-panel-open)
    (claude-manager-panel-refresh)
    (should (claude-manager-panel-test--timer-live-p))
    (let ((fn (timer--function claude-manager-panel--tick-timer)))
      (should (= 1 (cl-count-if (lambda (tm) (eq fn (timer--function tm)))
                                timer-list))))))

;;; Tick starts on window change (T148, T149, T150)

(ert-deftest claude-manager-panel-tick-timer-starts-when-switch-to-buffer-shows-the-panel ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 10)
    (claude-manager-panel-open)
    (claude-manager-panel-test--hide)
    (should-not (claude-manager-panel-test--timer-live-p))
    (switch-to-buffer (claude-manager-panel-buffer))
    (claude-manager-panel-test--run-window-change-hooks (claude-manager-panel-buffer))
    (should (claude-manager-panel-test--timer-live-p))
    (should (equal 1 (timer--repeat-delay claude-manager-panel--tick-timer)))))

(ert-deftest claude-manager-panel-window-change-to-another-buffer-starts-no-timer-while-hidden ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--hide)
    (should-not (claude-manager-panel-test--timer-live-p))
    (switch-to-buffer (get-buffer-create "*cm-other*"))
    (claude-manager-panel-test--run-window-change-hooks (get-buffer "*cm-other*"))
    (should-not (claude-manager-panel-test--timer-live-p))
    (should (= 0 (claude-manager-panel-test--tick-timer-count)))))

(ert-deftest claude-manager-panel-window-change-without-a-panel-buffer-does-nothing ()
  (claude-manager-panel-test--with
    (should-not (get-buffer "*claude-manager*"))
    (switch-to-buffer (get-buffer-create "*cm-other*"))
    (claude-manager-panel-test--run-window-change-hooks (get-buffer "*cm-other*"))
    (should-not (get-buffer "*claude-manager*"))
    (should (= 0 (claude-manager-panel-test--tick-timer-count)))))

(ert-deftest claude-manager-panel-window-change-after-the-panel-was-killed-neither-errors-nor-recreates-it ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--show)
    (claude-manager-panel-test--hide)
    (kill-buffer (claude-manager-panel-buffer))
    (switch-to-buffer (get-buffer-create "*cm-other*"))
    (claude-manager-panel-test--run-window-change-hooks (get-buffer "*cm-other*"))
    (should-not (get-buffer "*claude-manager*"))
    (should (= 0 (claude-manager-panel-test--tick-timer-count)))))

(ert-deftest claude-manager-panel-repeated-window-changes-keep-exactly-one-tick-timer ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (claude-manager-panel-test--hide)
    (switch-to-buffer (claude-manager-panel-buffer))
    (dotimes (_ 3)
      (claude-manager-panel-test--run-window-change-hooks (claude-manager-panel-buffer)))
    (should (claude-manager-panel-test--timer-live-p))
    (should (= 1 (claude-manager-panel-test--tick-timer-count)))))

;;; Mode and buffer (T85)

(ert-deftest claude-manager-panel-buffer-is-read-only-and-in-panel-mode ()
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "a" 'working 5)
    (claude-manager-panel-open)
    (with-current-buffer (claude-manager-panel-buffer)
      (should (equal "*claude-manager*" (buffer-name)))
      (should (derived-mode-p 'claude-manager-panel-mode))
      (should (derived-mode-p 'tabulated-list-mode))
      (should buffer-read-only)
      (should-error (insert "x") :type 'buffer-read-only))))

(ert-deftest claude-manager-panel-opening-twice-reuses-one-buffer ()
  (claude-manager-panel-test--with
    (claude-manager-panel-open)
    (let ((first (claude-manager-panel-buffer)))
      (should (buffer-live-p first))
      (claude-manager-panel-open)
      (should (eq first (claude-manager-panel-buffer)))
      (should (= 1 (cl-count-if (lambda (b) (equal "*claude-manager*" (buffer-name b)))
                                (buffer-list)))))))

;;; Operation in progress (non-blocking-session-ops, T32-T35)

(defmacro claude-manager-panel-test--with-steps (ids &rest body)
  "Run BODY; whatever steps it set on the sessions IDS are cleared at the end."
  (declare (indent 1))
  `(unwind-protect (progn ,@body)
     (dolist (id ,ids) (claude-manager-operation-set-step id nil))))

(defun claude-manager-panel-test--state-cell (id)
  "Text of the State cell of the panel row of session ID."
  (claude-manager-panel-refresh)
  (nth 0 (cdr (assoc id (claude-manager-panel-test--rows)))))

(ert-deftest claude-manager-panel-operation-step-replaces-the-state-label-and-leaves-the-state ()
  "T32: each step is shown in place of the state; without one the row shows the state."
  (claude-manager-panel-test--with
    (let ((s (claude-manager-panel-test--mk "op-row" 'dead 5)))
      (claude-manager-panel-open)
      (claude-manager-panel-test--with-steps '("op-row")
        (should (equal "DEAD" (claude-manager-panel-test--state-cell "op-row")))
        (dolist (case '((starting . "STARTING") (resuming . "RESUMING")
                        (stopping . "STOPPING") (confirm . "CONFIRM")))
          (claude-manager-operation-set-step "op-row" (car case))
          (should (eq (car case) (claude-manager-operation-step "op-row")))
          (should (equal (cdr case)
                         (claude-manager-panel-test--state-cell "op-row")))
          (should (eq 'dead (claude-manager-session-state s))))
        (claude-manager-operation-set-step "op-row" nil)
        (should (null (claude-manager-operation-step "op-row")))
        (should (equal "DEAD" (claude-manager-panel-test--state-cell "op-row")))))))

(ert-deftest claude-manager-panel-operation-step-of-a-live-state-is-shown-instead-of-it ()
  "T32: the step replaces the label whatever the state; the other rows are untouched."
  (claude-manager-panel-test--with
    (let ((s (claude-manager-panel-test--mk "op-idle" 'idle 5)))
      (claude-manager-panel-test--mk "op-other" 'working 5)
      (claude-manager-panel-open)
      (claude-manager-panel-test--with-steps '("op-idle")
        (claude-manager-operation-set-step "op-idle" 'stopping)
        (should (equal "STOPPING" (claude-manager-panel-test--state-cell "op-idle")))
        (should (equal "WORKING" (claude-manager-panel-test--state-cell "op-other")))
        (should (eq 'idle (claude-manager-session-state s)))))))

(ert-deftest claude-manager-panel-a-row-waiting-for-confirmation-sorts-before-every-done-working-idle-and-dead-row ()
  "T33: CONFIRM comes before DONE, WORKING, IDLE and DEAD, whatever its age."
  (claude-manager-panel-test--with
    (let ((ss (list (claude-manager-panel-test--mk "done" 'done 900)
                    (claude-manager-panel-test--mk "work" 'working 900)
                    (claude-manager-panel-test--mk "idle" 'idle 900)
                    (claude-manager-panel-test--mk "dead" 'dead 900)
                    (claude-manager-panel-test--mk "conf" 'dead 1))))
      (claude-manager-panel-test--with-steps '("conf")
        (claude-manager-operation-set-step "conf" 'confirm)
        (let ((ids (claude-manager-panel-test--ids (claude-manager-panel-sort ss))))
          (should (equal "conf" (car ids)))
          (should (equal '("done" "work" "idle" "dead") (cdr ids))))
        (claude-manager-panel-open)
        (should (equal "conf" (car (claude-manager-panel-test--row-ids))))))))

(ert-deftest claude-manager-panel-a-step-other-than-confirm-keeps-the-position-of-the-state ()
  "T34: STARTING, RESUMING and STOPPING do not move a row."
  (claude-manager-panel-test--with
    (let ((ss (list (claude-manager-panel-test--mk "work" 'working 100)
                    (claude-manager-panel-test--mk "idle" 'idle 100)
                    (claude-manager-panel-test--mk "dead-new" 'dead 10)
                    (claude-manager-panel-test--mk "dead-old" 'dead 500))))
      (claude-manager-panel-test--with-steps '("work" "idle" "dead-new" "dead-old")
        (let ((plain (claude-manager-panel-test--ids (claude-manager-panel-sort ss))))
          (should (equal '("work" "idle" "dead-old" "dead-new") plain))
          (claude-manager-operation-set-step "dead-new" 'starting)
          (claude-manager-operation-set-step "dead-old" 'resuming)
          (claude-manager-operation-set-step "idle" 'stopping)
          (should (equal plain (claude-manager-panel-test--ids
                                (claude-manager-panel-sort ss)))))))))

(ert-deftest claude-manager-panel-state-tooltip-shows-the-error-stored-by-the-operation ()
  "T35: a resume that fails after the command returned leaves its text in the tooltip."
  (claude-manager-core-test-with
    (let* ((id (claude-manager-uuid))
           (text "testhost did not respond within 10 s"))
      (claude-manager-session-register
       (make-claude-manager-session
        :id id :claude-session-id id :dir "/ssh:testhost:/tmp/proj"
        :state 'dead :changed-at 900.0 :tags '("proj")))
      (claude-manager-panel-open)
      (cl-letf (((symbol-function 'claude-manager-remote--preflight)
                 (lambda (_remote _id _resume _sock-id callback)
                   (claude-manager-run-at 0 callback nil text)
                   nil)))
        (let ((result (claude-manager-test-await (claude-manager-resume id))))
          (should (eq 'error (nth 0 result)))
          (should (equal text (nth 2 result)))))
      (claude-manager-core-test-flush 2)
      (let ((cell (nth 0 (claude-manager-core-test-row id))))
        (should (equal "DEAD" cell))
        (should (string-match-p (regexp-quote text)
                                (or (get-text-property 0 'help-echo cell) "")))))))

;;; Pending background work (show-pending-background-work)

(ert-deftest claude-manager-panel-only-done-and-idle-show-the-number-of-pending-tasks ()
  "B24: the other states, and no pending task, show the bare label."
  (pcase-dolist (`(,state ,tasks ,label)
                 '((done 2 "DONE +2") (idle 2 "IDLE +2")
                   (needs-permission 2 "PERMISSION") (working 2 "WORKING")
                   (dead 2 "DEAD")
                   (done 0 "DONE") (idle 0 "IDLE")
                   (done nil "DONE") (idle nil "IDLE")))
    (ert-info ((format "%s with %s pending" state tasks))
      (claude-manager-panel-test--with
        (claude-manager-panel-test--mk "p" state 5 :pending-tasks tasks)
        (claude-manager-panel-open)
        (should (equal label (claude-manager-panel-test--state-cell "p")))))))

(ert-deftest claude-manager-panel-an-operation-step-hides-the-number-of-pending-tasks ()
  "B24."
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "p" 'idle 5 :pending-tasks 2)
    (claude-manager-panel-open)
    (claude-manager-panel-test--with-steps '("p")
      (pcase-dolist (`(,step . ,label)
                     '((starting . "STARTING") (resuming . "RESUMING")
                       (stopping . "STOPPING") (confirm . "CONFIRM")))
        (claude-manager-operation-set-step "p" step)
        (should (equal label (claude-manager-panel-test--state-cell "p")))))))

(ert-deftest claude-manager-panel-pending-tasks-do-not-change-the-row-order ()
  "B26: two DONE rows sort by time, whichever has pending tasks."
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "recent" 'done 60 :pending-tasks 2)
    (claude-manager-panel-test--mk "old" 'done 600)
    (claude-manager-panel-open)
    (should (equal '("old" "recent") (claude-manager-panel-test--row-ids)))))

(provide 'claude-manager-panel-test)
;;; claude-manager-panel-test.el ends here

;;; Lost connection (remote sessions, task 5.2)

(defun claude-manager-panel-test--lost (id ago)
  "Register a dead session ID with the lost-connection mark, changed AGO s ago."
  (let ((s (claude-manager-panel-test--mk id 'dead ago)))
    (setf (claude-manager-session-lost-connection s) t)
    s))

(ert-deftest claude-manager-panel-dead-session-with-lost-connection-shows-the-connection-label ()
  "T71: dead + lost-connection reads DEAD (connection); dead without it, DEAD."
  (claude-manager-panel-test--with
    (claude-manager-panel-test--lost "cut" 10)
    (claude-manager-panel-test--mk "plain" 'dead 20)
    (claude-manager-panel-open)
    (let ((rows (claude-manager-panel-test--rows)))
      (should (equal "DEAD (connection)" (nth 0 (cdr (assoc "cut" rows)))))
      (should (equal "DEAD" (nth 0 (cdr (assoc "plain" rows))))))))

(ert-deftest claude-manager-panel-lost-connection-does-not-change-the-row-order ()
  "T72: a lost-connection session sorts among the dead by changed-at, as before."
  (claude-manager-panel-test--with
    (claude-manager-panel-test--mk "old" 'dead 300)
    (claude-manager-panel-test--lost "cut" 200)
    (claude-manager-panel-test--mk "new" 'dead 100)
    (claude-manager-panel-test--mk "idle" 'idle 400)
    (claude-manager-panel-open)
    (should (equal '("idle" "old" "cut" "new")
                   (claude-manager-panel-test--row-ids)))))

(ert-deftest claude-manager-panel-default-name-of-a-remote-directory-is-its-leaf ()
  "T77: the name of a TRAMP dir is its last component."
  (claude-manager-panel-test--with
    (let ((s (claude-manager-panel-test--mk
              "r1" 'dead 10 :dir "/ssh:mac:/Users/hector/proyecto")))
      (should (equal "proyecto" (claude-manager-panel-default-name s)))
      (setf (claude-manager-session-dir s) "/ssh:u@mac#2222:/Users/h/api/")
      (should (equal "api" (claude-manager-panel-default-name s))))))
