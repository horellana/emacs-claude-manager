;;; claude-manager-timeouts-test.el --- Timing variables of the generated scripts  -*- lexical-binding: t; -*-

;; T10-T15g of speed-up-ci-tests.  The scripts that run on the host
;; (`claude-manager-core--stop-background-script', the remote launch script and
;; `claude-manager-core--end-orphan-script') carry their timings as integers
;; taken from internal variables.  With the default values the text of each
;; script must stay byte for byte what it was before the timings became
;; variables (T10-T12, golden strings captured from that code); with other
;; values every number lands in its own slot (T13, T14); and the defaults keep
;; the relations the specs and the ssh cap rely on (T15a-T15f).  No process is
;; started: every test here is instantaneous.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-core)
(require 'claude-manager-remote)

(defvar claude-manager-core--remote-call-cap)
(defvar claude-manager-core--stop-script-cap)
(defvar claude-manager-core--stop-script-stop-timeout)
(defvar claude-manager-core--stop-script-agents-timeout)
(defvar claude-manager-core--stop-script-wait)
(defvar claude-manager-core--end-orphan-wait)
(defvar claude-manager-core--watcher-poll)
(defvar claude-manager-core--watcher-grace)

(defconst claude-manager-timeouts-test--uuid "abcd1234-0000-4000-8000-000000000000")

(defun claude-manager-timeouts-test--stop-script ()
  (claude-manager-core--stop-background-script
   "/p/claude" "/p/jq" "/p/timeout" "abcd1234" claude-manager-timeouts-test--uuid))

(defun claude-manager-timeouts-test--remote-script (&optional secure)
  "The remote launch script with fixed arguments, SECURE for keychain + password."
  (let ((claude-manager-remote-term "xterm-256color")
        (socket "/h/.cache/claude-manager/s.sock"))
    (if secure
        (claude-manager-core--remote-script
         socket
         '(:security "/usr/bin/security" :timeout "/p/timeout" :nc "/p/nc"
                     :jq "/p/jq" :claude "/p/cl aude")
         "/h/proj dir" '("--session-id" "x y") "deadbeef" t)
      (claude-manager-core--remote-script
       socket '(:claude "/p/cl aude") "/h/proj dir"
       '("--session-id" "x y") "deadbeef" nil))))

;;; T10-T12 golden strings: the default timings render exactly as before

(ert-deftest claude-manager-timeouts-the-stop-script-with-default-timings-is-unchanged ()
  "T10: byte for byte the text produced before the timings were variables."
  :tags '(:unit)
  (should (equal (claude-manager-timeouts-test--stop-script)
                 "exec '/p/timeout' 14 sh -c ''\\''/p/timeout'\\'' --foreground 5 '\\''/p/claude'\\'' stop '\\''abcd1234'\\'' </dev/null >/dev/null 2>&1\ni=0\nwhile [ $i -lt 50 ]; do\n  l=$('\\''/p/timeout'\\'' --foreground 3 '\\''/p/claude'\\'' agents --json </dev/null 2>/dev/null) &&\n    printf '\\''%s'\\'' \"$l\" | '\\''/p/jq'\\'' -e --arg s '\\''abcd1234-0000-4000-8000-000000000000'\\'' '\\''type == \"array\" and (any(.[]; .kind == \"background\" and .sessionId == $s) | not)'\\'' >/dev/null 2>&1 && exit 0\n  sleep 0.2; i=$((i + 1))\ndone\nexit 1'")))

(ert-deftest claude-manager-timeouts-the-remote-script-with-default-timings-is-unchanged-without-keychain ()
  "T11a: no security program: the watcher and the launch line are unchanged."
  :tags '(:unit)
  (should (equal (claude-manager-timeouts-test--remote-script)
                 "sock='/h/.cache/claude-manager/s.sock'\ng=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')\ncase $g in ''|*[!0-9]*) g=$$ ;; esac\np=$(ps -o ppid= -p \"$g\" 2>/dev/null | tr -d ' ')\ncase $p in ''|*[!0-9]*) p=$PPID ;; esac\n( trap 'kill $s 2>/dev/null; exit 0' TERM; while kill -0 \"$p\" 2>/dev/null; do sleep 5 & s=$!; wait \"$s\"; done; rm -f \"$sock\"; trap '' HUP; kill -HUP -$g; sleep 5; kill -KILL -$g ) &\nw=$!\ntrap 'kill \"$w\" 2>/dev/null; rm -f \"$sock\"' EXIT\ncd '/h/proj dir' && TERM='xterm-256color' COLORTERM=truecolor '/p/cl aude' '--session-id' 'x y'")))

(ert-deftest claude-manager-timeouts-the-remote-script-with-keychain-and-password-requests-it-by-nonce-over-the-channel ()
  "T109: security and a waiting password: a JSON password request over nc -U, read with jq -r, no base64, -eval or sed; the rest is unchanged."
  :tags '(:unit)
  (let ((script (claude-manager-timeouts-test--remote-script t)))
    ;; The watcher and the launch line keep their exact text.
    (dolist (part '("sock='/h/.cache/claude-manager/s.sock'\n"
                    "( trap 'kill $s 2>/dev/null; exit 0' TERM; while kill -0 \"$p\" 2>/dev/null; do sleep 5 & s=$!; wait \"$s\"; done; rm -f \"$sock\"; trap '' HUP; kill -HUP -$g; sleep 5; kill -KILL -$g ) &\n"
                    "trap 'kill \"$w\" 2>/dev/null; rm -f \"$sock\"' EXIT\n"
                    "nt() { if command -v perl >/dev/null 2>&1; then perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' \"$@\"; else \"$@\"; fi; }\n"
                    "'/p/cl aude' auth status </dev/null 2>/dev/null | grep -Eq '\"loggedIn\"[[:space:]]*:[[:space:]]*true' || { echo 'claude-manager: keychain-unlock-failed'; exit 3; }\n"
                    "cd '/h/proj dir' && TERM='xterm-256color' COLORTERM=truecolor '/p/cl aude' '--session-id' 'x y'"))
      (ert-info (part)
        (should (string-search part script))))
    ;; The request: one JSON line with the nonce, sent with the resolved nc and timeout.
    (should (string-match-p "\"v\\\\?\":1" script))
    (should (string-match-p "\"op\\\\?\":\\\\?\"password" script))
    (should (string-match-p "\"nonce\\\\?\":\\\\?\"deadbeef" script))
    (should (string-match-p "'/p/timeout' [0-9]+ '/p/nc' -U \"\\$sock\"" script))
    ;; The reply is read with the resolved jq -r and goes to security.
    (should (string-match-p "'/p/jq' -r" script))
    (should (string-match-p "'/usr/bin/security' unlock-keychain" script))
    ;; None of the old machinery remains.
    (dolist (gone '("base64" "-eval" "sed " "claude-manager-remote-password"
                    "emacsclient" "-print"))
      (ert-info (gone)
        (should-not (string-search gone script))))))

(ert-deftest claude-manager-timeouts-the-end-orphan-script-with-default-timings-is-unchanged ()
  "T12: byte for byte the text produced before the wait was a variable."
  :tags '(:unit)
  (should (equal (claude-manager-core--end-orphan-script 12345)
                 "kill -TERM -12345 2>/dev/null\ni=0\nwhile kill -0 -12345 2>/dev/null && [ $i -lt 50 ]; do\n  sleep 0.2; i=$((i + 1))\ndone\nif kill -0 -12345 2>/dev/null; then exit 1; fi\nexit 0")))

;;; T13, T14 other values land in their own slots

(ert-deftest claude-manager-timeouts-each-stop-script-timing-lands-in-its-own-slot ()
  "T13: cap 7, stop 2, agents 4, wait 3: each number in its place, loop bound 15."
  :tags '(:unit)
  (let* ((claude-manager-core--stop-script-cap 7)
         (claude-manager-core--stop-script-stop-timeout 2)
         (claude-manager-core--stop-script-agents-timeout 4)
         (claude-manager-core--stop-script-wait 3)
         (script (claude-manager-timeouts-test--stop-script)))
    (should (string-prefix-p "exec '/p/timeout' 7 sh -c " script))
    (should (string-match-p
             "'/p/timeout'\\\\'' --foreground 2 '\\\\''/p/claude'\\\\'' stop " script))
    (should (string-match-p
             "'/p/timeout'\\\\'' --foreground 4 '\\\\''/p/claude'\\\\'' agents --json" script))
    (should (string-match-p "while \\[ \\$i -lt 15 \\]; do" script))
    (should-not (string-match-p "-lt 50" script))
    (should-not (string-match-p " 14 sh -c\\| --foreground 5 \\| --foreground 3 " script))))

(ert-deftest claude-manager-timeouts-the-watcher-uses-its-poll-and-grace-and-the-end-orphan-loop-its-wait ()
  "T14: poll 2 in the watcher loop, grace 3 between HUP and KILL; end-orphan wait 3 gives 15 loops."
  :tags '(:unit)
  (let ((script (let ((claude-manager-core--watcher-poll 2)
                      (claude-manager-core--watcher-grace 3))
                  (claude-manager-timeouts-test--remote-script))))
    (should (string-match-p "do sleep 2 & s=\\$!; wait" script))
    (should (string-match-p "kill -HUP -\\$g; sleep 3; kill -KILL -\\$g" script))
    (should-not (string-match-p "sleep 5" script)))
  (let ((script (let ((claude-manager-core--end-orphan-wait 3))
                  (claude-manager-core--end-orphan-script 12345))))
    (should (string-match-p "\\[ \\$i -lt 15 \\]" script))
    (should-not (string-match-p "-lt 50" script))))

;;; T15 relations between the timings

(ert-deftest claude-manager-timeouts-the-stop-script-cap-is-below-the-ssh-call-cap ()
  "T15a: the script ends by itself before ssh gives up on it."
  :tags '(:unit)
  (should (< claude-manager-core--stop-script-cap
             claude-manager-core--remote-call-cap)))

(ert-deftest claude-manager-timeouts-the-inner-stop-script-timeouts-fit-in-its-cap ()
  "T15b: a hung stop still leaves one agents query; three queries always fit."
  :tags '(:unit)
  (should (< (+ claude-manager-core--stop-script-stop-timeout
                claude-manager-core--stop-script-agents-timeout)
             claude-manager-core--stop-script-cap))
  (should (<= (+ claude-manager-core--stop-script-stop-timeout
                 (* 3 claude-manager-core--stop-script-agents-timeout))
              claude-manager-core--stop-script-cap)))

(ert-deftest claude-manager-timeouts-a-resume-gives-up-in-seventeen-seconds-or-less ()
  "T15c: the remote call cap and the local stop path both stay under 17 s."
  :tags '(:unit)
  (should (< claude-manager-core--remote-call-cap 17))
  (should (< (+ claude-manager-core--agents-timeout
                claude-manager-core--background-stop-wait
                claude-manager-core--background-poll)
             17)))

(ert-deftest claude-manager-timeouts-the-preflight-gives-up-in-ten-seconds-and-ssh-connects-sooner ()
  "T15d: preflight at most 10 s (spec); the ssh connect timeout is shorter."
  :tags '(:unit)
  (should (<= claude-manager-remote--preflight-timeout 10))
  (should (< claude-manager-remote--connect-timeout
             claude-manager-remote--preflight-timeout)))

(ert-deftest claude-manager-timeouts-the-watcher-ends-the-group-within-fifteen-seconds-and-within-the-kill-grace ()
  "T15e: poll + grace is at most 15 s (spec) and at most the grace of a resume."
  :tags '(:unit)
  (let ((total (+ claude-manager-core--watcher-poll
                  claude-manager-core--watcher-grace)))
    (should (<= total 15))
    (should (<= total claude-manager-core--kill-grace))))

(ert-deftest claude-manager-timeouts-the-end-orphan-wait-is-below-the-ssh-call-cap ()
  "T15f: ending an orphan gives up before ssh does."
  :tags '(:unit)
  (should (< claude-manager-core--end-orphan-wait
             claude-manager-core--remote-call-cap)))

;;; T15g the exact defaults

(ert-deftest claude-manager-timeouts-every-timing-variable-has-its-documented-default ()
  "T15g: the table of defaults; the list of mismatches (or void ones) must be empty."
  :tags '(:unit)
  (let (wrong)
    (dolist (row '((claude-manager-core--remote-call-cap . 15)
                   (claude-manager-core--stop-script-cap . 14)
                   (claude-manager-core--stop-script-stop-timeout . 5)
                   (claude-manager-core--stop-script-agents-timeout . 3)
                   (claude-manager-core--stop-script-wait . 10)
                   (claude-manager-core--end-orphan-wait . 10)
                   (claude-manager-core--watcher-poll . 5)
                   (claude-manager-core--watcher-grace . 5)
                   (claude-manager-core--title-delay . 0.5)
                   (claude-manager-core--ssh-connect-timeout . 10)
                   (claude-manager-core--kill-grace . 12)
                   (claude-manager-core--agents-timeout . 5)
                   (claude-manager-core--background-stop-wait . 10)
                   (claude-manager-core--background-poll . 0.5)
                   (claude-manager-remote--connect-timeout . 5)
                   (claude-manager-remote--preflight-timeout . 10)
                   (claude-manager-remote--title-timeout . 15)
                   (claude-manager-remote--password-lifetime . 120)))
      (let ((actual (if (boundp (car row)) (symbol-value (car row)) 'void)))
        (unless (equal actual (cdr row))
          (push (list (car row) :expected (cdr row) :got actual) wrong))))
    (should (equal nil (nreverse wrong)))))

(provide 'claude-manager-timeouts-test)
;;; claude-manager-timeouts-test.el ends here
