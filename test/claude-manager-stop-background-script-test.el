;;; claude-manager-stop-background-script-test.el --- Tests for the stop-background script  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T21-T26 of resume-background-session: the script of
;; `claude-manager-core--stop-background-script' run by the real `dash' and
;; `bash' against the agents stub (test/bin/claude-agents-stub, reached through
;; a symlink named `claude') and the real `jq'.  The script runs `claude stop
;; ID' and then waits up to 10 s until `claude agents --json' no longer lists a
;; background session of the conversation; a failed or unreadable list counts
;; as "still there".  Exit 0: gone; exit 1: still there.  The script takes the
;; absolute paths of claude, jq and timeout, and bounds itself: `timeout 14'
;; for the whole script, `timeout 5' for `claude stop' and `timeout 3' for each
;; `claude agents', so a hung claude cannot outlive the 15 s ssh cap.  A missing shell fails
;; the test (it never skips): add it to manifest.scm.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-chain-test-helper)
(require 'claude-manager-core nil t)

(declare-function claude-manager-core--stop-background-script "claude-manager-core")

;; Timing knobs of the generated script (rendered into it as integers).
(defvar claude-manager-core--stop-script-cap)
(defvar claude-manager-core--stop-script-stop-timeout)
(defvar claude-manager-core--stop-script-agents-timeout)
(defvar claude-manager-core--stop-script-wait)

(defmacro claude-manager-stop-background-test-with-timings (cap stop agents wait &rest body)
  "Run BODY with the script's outer CAP, STOP and AGENTS timeouts and WAIT, in s."
  (declare (indent 4))
  `(let ((claude-manager-core--stop-script-cap ,cap)
         (claude-manager-core--stop-script-stop-timeout ,stop)
         (claude-manager-core--stop-script-agents-timeout ,agents)
         (claude-manager-core--stop-script-wait ,wait))
     ,@body))

(defconst claude-manager-stop-background-test-cap 25
  "Seconds after which a shell running the script is killed.")

(defun claude-manager-stop-background-test--shell (name)
  "Absolute path of shell NAME, or fail the test naming it."
  (or (executable-find name)
      (ert-fail (format "%s not found: add it to manifest.scm" name))))

(defun claude-manager-stop-background-test--link-dir (dir-name)
  "Make a directory DIR-NAME with symlinks `claude' (the stub), `jq', `timeout'.
Return (CLAUDE JQ TIMEOUT), their absolute paths."
  (let* ((dir (expand-file-name dir-name (claude-manager-test-make-socket-dir)))
         (claude (expand-file-name "claude" dir))
         (jq (expand-file-name "jq" dir))
         (timeout (expand-file-name "timeout" dir)))
    (make-directory dir t)
    (make-symbolic-link claude-manager-test-agents-stub claude)
    (make-symbolic-link (or (executable-find "jq") (ert-fail "jq not found")) jq)
    (make-symbolic-link (or (executable-find "timeout")
                            (ert-fail "timeout not found"))
                        timeout)
    (list claude jq timeout)))

(defun claude-manager-stop-background-test--run (shell script)
  "Run SCRIPT with SHELL -c, capped; return (EXIT-CODE . SECONDS)."
  (let* ((start (float-time))
         (proc (make-process :name "cm-stop-bg" :command (list shell "-c" script)
                             :connection-type 'pipe :noquery t
                             :buffer nil :stderr nil))
         (deadline (+ start claude-manager-stop-background-test-cap)))
    (while (and (process-live-p proc) (< (float-time) deadline))
      (accept-process-output proc 0.1))
    (when (process-live-p proc)
      (kill-process proc)
      (while (process-live-p proc) (accept-process-output proc 0.1)))
    (cons (process-exit-status proc) (- (float-time) start))))

(defun claude-manager-stop-background-test--script (paths &optional short-id root-id)
  "The script for the background conversation, whose chain starts at ROOT-ID.
ROOT-ID defaults to that same conversation: it was never continued."
  (claude-manager-core--stop-background-script
   (nth 0 paths) (nth 1 paths) (nth 2 paths)
   (or short-id claude-manager-test-bg-short-id)
   claude-manager-test-bg-claude-id
   (or root-id claude-manager-test-bg-claude-id)))

(defun claude-manager-stop-background-test--listing (&rest entries)
  (apply #'claude-manager-test-agents-list entries))

(defun claude-manager-stop-background-test--bg-entry (&optional id)
  (claude-manager-test-agents-entry
   "background" (or id claude-manager-test-bg-short-id)
   claude-manager-test-bg-claude-id))

(defmacro claude-manager-stop-background-test-for-each-shell (&rest body)
  "Run BODY once per shell (dash, bash) with `shell' bound, in a temp HOME."
  (declare (indent 0))
  `(dolist (name '("dash" "bash"))
     (claude-manager-test-with-env
       (let ((shell (claude-manager-stop-background-test--shell name)))
         ,@body))))

(ert-deftest claude-manager-stop-background-script-succeeds-at-once-when-the-stop-removes-the-session ()
  "T21: stops the session and exits 0 as soon as the list no longer has it."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-install home "background-pretty")
    (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
           (result (claude-manager-stop-background-test--run
                    shell (claude-manager-stop-background-test--script paths))))
      (should (eql 0 (car result)))
      (should (< (cdr result) 2))
      (should (member (list "stop" claude-manager-test-bg-short-id)
                      (claude-manager-test-agents-log home)))
      (should-not (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id)))))

(ert-deftest claude-manager-stop-background-script-fails-after-the-wait-when-the-session-ignores-the-stop ()
  "T22 (wait 1 s): stop ignored: exit 1 after the wait, the entry still listed."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-install home "background-pretty")
    (claude-manager-test-agents-flag home "stop-ignored")
    (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
           (result (claude-manager-stop-background-test-with-timings 14 5 3 1
                     (claude-manager-stop-background-test--run
                      shell (claude-manager-stop-background-test--script paths)))))
      (should (eql 1 (car result)))
      (should (>= (cdr result) 0.8))
      (should (< (cdr result) 3))
      (should (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id)))))

(ert-deftest claude-manager-stop-background-script-ignores-other-background-sessions-still-listed ()
  "T23: another conversation keeps running in background: still exit 0."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-write
     home (claude-manager-stop-background-test--listing
           (claude-manager-test-agents-entry
            "background" "aaaa1111" "99999999-aaaa-4bbb-8ccc-dddddddddddd")
           (claude-manager-stop-background-test--bg-entry)))
    (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
           (result (claude-manager-stop-background-test--run
                    shell (claude-manager-stop-background-test--script paths))))
      (should (eql 0 (car result)))
      (should (< (cdr result) 2))
      (should (claude-manager-test-agents-listed-p home "aaaa1111")))))

(ert-deftest claude-manager-stop-background-script-ignores-an-interactive-session-of-the-same-conversation ()
  "T24: an interactive entry with the same sessionId does not count: exit 0."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-write
     home (claude-manager-stop-background-test--listing
           (claude-manager-test-agents-entry
            "interactive" "0c3d9e11" claude-manager-test-bg-claude-id "idle" 4242)
           (claude-manager-stop-background-test--bg-entry)))
    (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
           (result (claude-manager-stop-background-test--run
                    shell (claude-manager-stop-background-test--script paths))))
      (should (eql 0 (car result)))
      (should (< (cdr result) 2))
      (should (claude-manager-test-agents-listed-p home "0c3d9e11"))
      (should-not (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id)))))

(ert-deftest claude-manager-stop-background-script-counts-a-failing-agents-query-as-still-running ()
  "T25 (wait 1 s): the session is gone from the list but `agents' fails: exit 1."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-write home "[]")
    (claude-manager-test-agents-flag home "agents-exit" "1")
    (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
           (result (claude-manager-stop-background-test-with-timings 14 5 3 1
                     (claude-manager-stop-background-test--run
                      shell (claude-manager-stop-background-test--script paths)))))
      (should (eql 1 (car result)))
      (should (>= (cdr result) 0.8))
      (should (< (cdr result) 3)))))

(ert-deftest claude-manager-stop-background-script-counts-an-unreadable-agents-list-as-still-running ()
  "T25b (wait 1 s): `agents' exits 0 with text that is not JSON: exit 1."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-write home "this is not JSON")
    (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
           (result (claude-manager-stop-background-test-with-timings 14 5 3 1
                     (claude-manager-stop-background-test--run
                      shell (claude-manager-stop-background-test--script paths)))))
      (should (eql 1 (car result)))
      (should (>= (cdr result) 0.8))
      (should (< (cdr result) 3)))))

(ert-deftest claude-manager-stop-background-script-quotes-program-paths-with-spaces-and-quotes ()
  "T26: claude and jq under a directory with spaces and single quotes work."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-install home "background-pretty")
    (let* ((paths (claude-manager-stop-background-test--link-dir
                   "dir with 'quotes' and $x"))
           (result (claude-manager-stop-background-test--run
                    shell (claude-manager-stop-background-test--script paths))))
      (should (string-match-p "'" (nth 0 paths)))
      (should (string-match-p "'" (nth 2 paths)))
      (should (eql 0 (car result)))
      (should (member (list "stop" claude-manager-test-bg-short-id)
                      (claude-manager-test-agents-log home)))
      (should-not (claude-manager-test-agents-listed-p home claude-manager-test-bg-short-id)))))

;; Hung claude: the script must bound itself.

(defun claude-manager-stop-background-test--stub-alive (home)
  "Live processes (the stub, its children, sleeps) that carry HOME in their env."
  (cl-remove-if-not #'claude-manager-remote-test-process-alive-p
                    (claude-manager-remote-test--home-pids home)))

(defun claude-manager-stop-background-test--check-bounded (shell home limit)
  "Run the script under SHELL against a stub in HOME (timings already bound).
Expect a non-zero exit in under LIMIT seconds and no process of the stub left."
  (unwind-protect
      (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
             (result (claude-manager-stop-background-test--run
                      shell (claude-manager-stop-background-test--script paths))))
        (should (integerp (car result)))
        (should-not (eql 0 (car result)))
        (should (< (cdr result) limit))
        (claude-manager-test-settle 0.5)
        (should-not (claude-manager-stop-background-test--stub-alive home)))
    (claude-manager-remote-test--cleanup home)))

(ert-deftest claude-manager-stop-background-script-outer-cap-ends-a-hung-claude-stop-and-leaves-nothing ()
  "T30: cap 1 s, stop timeout 5 s, `claude stop' hangs: the cap ends it."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-install home "background-pretty")
    (claude-manager-test-agents-flag home "stop-hang")
    (claude-manager-stop-background-test-with-timings 1 5 3 10
      (claude-manager-stop-background-test--check-bounded shell home 2.5))))

(ert-deftest claude-manager-stop-background-script-outer-cap-ends-a-hung-agents-query-and-leaves-nothing ()
  "T31: cap 2 s, agents timeout 5 s, stop ignored and `agents' hangs."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-install home "background-pretty")
    (claude-manager-test-agents-flag home "stop-ignored")
    (claude-manager-test-agents-flag home "agents-hang")
    (claude-manager-stop-background-test-with-timings 2 5 5 10
      (claude-manager-stop-background-test--check-bounded shell home 3.5))))

(ert-deftest claude-manager-stop-background-script-inner-stop-timeout-lets-the-wait-continue ()
  "T32: cap 4, stop timeout 1, agents timeout 1, wait 1: exit 1, agents asked after the stop."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-test-agents-install home "background-pretty")
    (claude-manager-test-agents-flag home "stop-hang")
    (unwind-protect
        (let* ((paths (claude-manager-stop-background-test--link-dir "bin"))
               (result (claude-manager-stop-background-test-with-timings 4 1 1 1
                         (claude-manager-stop-background-test--run
                          shell (claude-manager-stop-background-test--script paths))))
               (log (claude-manager-test-agents-log home))
               (stop-at (cl-position-if (lambda (c) (equal (car c) "stop")) log)))
          (should (eql 1 (car result)))
          (should (< (cdr result) 4))
          (should stop-at)
          (should (cl-some (lambda (c) (equal (car c) "agents"))
                           (nthcdr (1+ stop-at) log))))
      (claude-manager-remote-test--cleanup home))))

(ert-deftest claude-manager-stop-background-script-gives-up-within-the-real-cap-when-claude-stop-hangs ()
  "T33: real values (dash only): `claude stop' hangs: non-zero in under 15 s, nothing alive."
  :tags '(:integration :slow)
  (claude-manager-test-with-env
    (let ((shell (claude-manager-stop-background-test--shell "dash")))
      (claude-manager-test-agents-install home "background-pretty")
      (claude-manager-test-agents-flag home "stop-hang")
      (claude-manager-stop-background-test--check-bounded shell home 15))))

;;; The id to resume, printed once the session is gone (6.5)
;;
;; Root A, continued in B; B is the one in background.

(defun claude-manager-stop-background-test--run-chain (shell)
  "Stop B of the chain that starts at A, with SHELL.
Return (EXIT . VALUES), VALUES being those of the `target=' lines of stdout."
  (let ((script (claude-manager-stop-background-test--script
                 (claude-manager-stop-background-test--link-dir "bin")
                 nil (claude-manager-chain-test-id "A"))))
    (with-temp-buffer
      (let ((status (call-process "timeout" nil (list t nil) nil
                                  (number-to-string
                                   claude-manager-stop-background-test-cap)
                                  shell "-c" script)))
        (cons status
              (cl-loop for line in (split-string (buffer-string) "\n" t)
                       when (string-prefix-p "target=" line)
                       collect (substring line (length "target="))))))))

(defun claude-manager-stop-background-test--bg-listed (home)
  "Have the stub of HOME list the background session of B."
  (claude-manager-test-agents-write
   home (claude-manager-stop-background-test--listing
         (claude-manager-stop-background-test--bg-entry))))

(ert-deftest claude-manager-stop-background-script-prints-the-continuation-that-has-turns ()
  "T680: B has turns: exit 0, target=B."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-stop-background-test--bg-listed home)
    (claude-manager-chain-test-walk (claude-manager-chain-test-base home) "AB")
    (should (equal (list 0 (claude-manager-chain-test-id "B"))
                   (claude-manager-stop-background-test--run-chain shell)))))

(ert-deftest claude-manager-stop-background-script-prints-the-previous-conversation-when-the-copy-has-no-turns ()
  "T681: B is bare: exit 0, target=A."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-stop-background-test--bg-listed home)
    (let ((base (claude-manager-chain-test-base home)))
      (claude-manager-chain-test-moved base "A" "B")
      (claude-manager-chain-test-copy base "B"))
    (should (equal (list 0 (claude-manager-chain-test-id "A"))
                   (claude-manager-stop-background-test--run-chain shell)))))

(ert-deftest claude-manager-stop-background-script-counts-a-first-turn-written-while-stopping ()
  "T682: B is bare when the script starts and gets its first turn during `stop'."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-stop-background-test--bg-listed home)
    (let ((base (claude-manager-chain-test-base home)))
      (claude-manager-chain-test-moved base "A" "B")
      (claude-manager-chain-test-copy base "B")
      (claude-manager-test-agents-flag
       home "stop-appends"
       (concat (claude-manager-chain-test-file base "B") "\n"
               (claude-manager-chain-test-turn "B"))))
    (should (equal (list 0 (claude-manager-chain-test-id "B"))
                   (claude-manager-stop-background-test--run-chain shell)))))

(ert-deftest claude-manager-stop-background-script-waits-for-the-matched-conversation-not-the-root ()
  "T683 (wait 1 s): stop ignored, B still listed and A not: exit 1."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-stop-background-test--bg-listed home)
    (claude-manager-test-agents-flag home "stop-ignored")
    (claude-manager-chain-test-walk (claude-manager-chain-test-base home) "AB")
    (claude-manager-stop-background-test-with-timings 14 5 3 1
      (should (eql 1 (car (claude-manager-stop-background-test--run-chain shell)))))))

(ert-deftest claude-manager-stop-background-script-prints-the-root-without-transcripts ()
  "T684: nothing to read: exit 0, target=A."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-stop-background-test--bg-listed home)
    (should (equal (list 0 (claude-manager-chain-test-id "A"))
                   (claude-manager-stop-background-test--run-chain shell)))))

(ert-deftest claude-manager-stop-background-script-reads-a-claude-config-dir-with-spaces-and-a-quote ()
  "T685: the transcripts are only under CLAUDE_CONFIG_DIR."
  :tags '(:integration)
  (claude-manager-stop-background-test-for-each-shell
    (claude-manager-stop-background-test--bg-listed home)
    (let* ((base (expand-file-name "conf 'quoted' dir" home))
           (process-environment
            (cons (concat "CLAUDE_CONFIG_DIR=" base) process-environment)))
      (claude-manager-chain-test-walk base "AB")
      (should (equal (list 0 (claude-manager-chain-test-id "B"))
                     (claude-manager-stop-background-test--run-chain shell))))))

(provide 'claude-manager-stop-background-script-test)
;;; claude-manager-stop-background-script-test.el ends here
