;;; claude-manager-remote-test.el --- Unit tests of claude-manager-remote.el  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T32-T37 (parse), T39 (quote), T40 (preflight output parser), T61 (password
;; handoff), T62 and T64 (remote settings JSON).  The integration cases of the
;; same module are in claude-manager-remote-preflight-test.el.
;;
;; INTERFACE CHOSEN HERE (the implementer follows it; both test files use it).
;; REMOTE is the plist returned by `--parse'.
;;
;;   (claude-manager-remote--parse PATH)
;;     nil when PATH is local; else the plist
;;     (:user USER-or-nil :host HOST :port PORT-or-nil :path REMOTE-PATH).
;;     PORT may be a string or a number (tests compare with (format "%s")).
;;     A remote method other than ssh, or a multi-hop path, signals
;;     `user-error' whose message names the method or the path.  No process
;;     is started and no TRAMP connection is opened.
;;
;;   (claude-manager-remote--quote STRING) -> POSIX single-quoted STRING.
;;
;;   (claude-manager-remote--parse-output OUTPUT)
;;     -> alist (KEY . VALUE) of the `key=value' lines of OUTPUT.  A line is
;;     one when it matches ^[A-Za-z0-9_]+=; the value is everything after the
;;     FIRST `=' (may contain `=' and be empty).  Other lines (banner noise)
;;     are skipped.  Keys are strings, looked up with
;;     (alist-get KEY ALIST nil nil #\\='equal).
;;
;;   (claude-manager-remote--preflight REMOTE EMACS-ID RESUME SOCK-ID CALLBACK)
;;     One asynchronous ssh call (BatchMode=yes, ConnectTimeout=N, no -tt):
;;     returns the process at once; CALLBACK is called once with (PLIST ERR),
;;     ERR being the text of the `user-error' the call used to signal (and
;;     PLIST nil).  An invalid id or host is still a synchronous `user-error'.
;;     PLIST is:
;;       :os :claude :jq :timeout :nc           strings (absolute paths for
;;                                              the programs; no :base64)
;;       :security   absolute path (Darwin only; nil otherwise)
;;       :home       remote HOME            :dir  physical path of (:path REMOTE)
;;       :toplevel   git toplevel or nil (create mode only; RESUME nil)
;;       :auth       the symbol `ok' or `locked'
;;       :orphan     pgid (integer) of a live remote claude of conversation
;;                   EMACS-ID (argv has --resume ID or --session-id ID), or
;;                   nil; only looked for when RESUME is non-nil.
;;     Otherwise the error names the host (and the missing program, the
;;     directory...).  Auth none gives exactly
;;     "Claude Code is not logged in on HOST".  Side effects on the
;;     remote: ~/.cache/claude-manager created 0700 (or chmod 0700), and
;;     `<ID>-*.sock' removed when no live process belongs to ID.
;;
;;   (claude-manager-remote--background-id JSON CLAUDE-ID)
;;     Pure.  JSON is the text of `claude agents --json' (or nil).  Returns the
;;     short id (`id') of the first array element with kind \"background\" and
;;     sessionId CLAUDE-ID (any state, pid may be null), or nil: invalid or
;;     non-array JSON, empty text, no match, interactive entries.  An id that
;;     is not `claude-manager-remote--background-id-regexp' (alphanumeric
;;     first, then alphanumerics, `_' and `-', at most 64 chars) is dropped
;;     with a `message' and nil.  No signal is ever raised.
;;
;;   (claude-manager-remote--settings EMACS-ID SOCKET PREFLIGHT)
;;     The `--settings' JSON string for a remote session reporting to the
;;     remote SOCKET.  PREFLIGHT is the plist above (:jq :timeout :nc are
;;     used).  Each command is
;;       sh -c '<bin/claude-manager-hook>' claude-manager-hook ID SOCKET JQ TIMEOUT NC
;;     with every word after `claude-manager-hook' quoted by `--quote'.
;;
;;   (claude-manager-remote--verify-password REMOTE PASSWORD)
;;     Synchronous (cap 10 s), no tty: ssh passes PASSWORD on stdin to
;;     `security unlock-keychain' then runs `claude auth status'.  Non-nil iff
;;     loggedIn is true.  PASSWORD never appears in argv.
;;
;;   (claude-manager-remote-register-password NONCE PASSWORD)
;;     Registers NONCE as waiting for PASSWORD (a string, or nil for none).
;;   (claude-manager-remote-take-password NONCE)
;;     The plain PASSWORD string of a registered NONCE, once (the nonce is
;;     forgotten); nil afterwards, for unknown nonces and for nonces without
;;     password, and once the lifetime of the registration has ended.
;;
;;   (claude-manager-remote--read-transcript REMOTE TRANSCRIPT-PATH CALLBACK)
;;     Starts ONE asynchronous `ssh ... HOST -- CMD' and returns at once.
;;     CMD filters the last 2 MiB of PATH on the host, one pipeline per type:
;;       tail -c 2097152 PATH | LC_ALL=C grep -a '"type":"ai-title"' | tail -n 1
;;       tail -c 2097152 PATH | LC_ALL=C grep -a '"type":"assistant"' | tail -n 200
;;     CALLBACK is called exactly once, on the main thread, with the plist
;;     (:title :usage) of the transcript or nil (ssh failure, or the process
;;     killed after 15 s); a missing file may give (:title nil :usage nil).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'tramp)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote nil t)

(defmacro claude-manager-remote-test--user-error (form)
  "Evaluate FORM, expect a `user-error', and return its message."
  `(cadr (should-error ,form :type 'user-error)))

;;; Parsing (3.1)

(ert-deftest claude-manager-remote-parse-extracts-host-and-path-without-user-or-port ()
  (let ((r (claude-manager-remote--parse "/ssh:mac:/x")))
    (should (equal (plist-get r :host) "mac"))
    (should (null (plist-get r :user)))
    (should (null (plist-get r :port)))
    (should (equal (plist-get r :path) "/x"))))

(ert-deftest claude-manager-remote-parse-extracts-user-and-port ()
  (let ((r (claude-manager-remote--parse "/ssh:u@mac#2222:/x")))
    (should (equal (plist-get r :host) "mac"))
    (should (equal (plist-get r :user) "u"))
    (should (equal (format "%s" (plist-get r :port)) "2222"))
    (should (equal (plist-get r :path) "/x"))))

(ert-deftest claude-manager-remote-parse-rejects-unsupported-methods-naming-them ()
  (dolist (case '(("/sudo::/x" . "sudo") ("/scp:mac:/x" . "scp")
                  ("/docker:c:/x" . "docker")))
    (let ((msg (claude-manager-remote-test--user-error
                (claude-manager-remote--parse (car case)))))
      (should (string-match-p (regexp-quote (cdr case)) msg)))))

(ert-deftest claude-manager-remote-parse-rejects-multi-hop-paths ()
  (claude-manager-remote-test--user-error
   (claude-manager-remote--parse "/ssh:a|ssh:b:/x")))

(ert-deftest claude-manager-remote-parse-treats-local-paths-as-not-remote ()
  (should (null (claude-manager-remote--parse "/home/x")))
  (should (null (claude-manager-remote--parse "~/x"))))

(ert-deftest claude-manager-remote-parse-starts-no-process-and-opens-no-tramp-connection ()
  (let ((procs (process-list)))
    (claude-manager-remote--parse "/ssh:u@mac#2222:/x")
    (ignore-errors (claude-manager-remote--parse "/sudo::/x"))
    (should (equal (process-list) procs))
    (should (null (tramp-list-connections)))))

;;; Exact English wording of the refusals

(ert-deftest claude-manager-remote-refused-paths-and-endpoints-say-why-in-english ()
  "Multi-hop paths, other methods and unsafe host, user or port."
  (dolist (case `((,(lambda () (claude-manager-remote--parse "/ssh:a|ssh:b:/x"))
                   "Multi-hop paths are not supported: /ssh:a|ssh:b:/x")
                  (,(lambda () (claude-manager-remote--parse "/scp:mac:/x"))
                   "Unsupported remote method: scp (only ssh)")
                  (,(lambda () (claude-manager-remote--check-endpoint nil "-bad" nil))
                   "Invalid value for host: \"-bad\"")
                  (,(lambda () (claude-manager-remote--check-endpoint "-x" "mac" nil))
                   "Invalid value for user: \"-x\"")
                  (,(lambda () (claude-manager-remote--check-endpoint nil "mac" "2x"))
                   "Invalid value for port: \"2x\"")))
    (pcase-let ((`(,thunk ,expected) case))
      (ert-info (expected)
        (should (equal expected
                       (claude-manager-remote-test--user-error
                        (funcall thunk))))))))

(defconst claude-manager-remote-test--valid-preflight
  '(("os" . "Linux") ("claude" . "/bin/claude") ("jq" . "/bin/jq")
    ("timeout" . "/bin/timeout") ("nc" . "/bin/nc") ("ncunix" . "1")
    ("dir" . "/h") ("home" . "/h") ("sockdir" . "ok") ("auth" . "ok"))
  "A parsed preflight that is accepted.")

(ert-deftest claude-manager-remote-preflight-refuses-a-bad-answer-of-the-host-in-english ()
  "One key of a valid preflight is changed per row; nil removes it."
  (should (equal "Linux"
                 (plist-get (claude-manager-remote--preflight-plist
                             "h" "/h" claude-manager-remote-test--valid-preflight
                             nil "c1")
                            :os)))
  (dolist (case '(("os" nil "Invalid response from h")
                  ("auth" "maybe" "Invalid response from h")
                  ("sockdir" "bad"
                   "The socket directory ~/.cache/claude-manager of h is not usable (does it belong to another user?)")))
    (pcase-let ((`(,key ,value ,expected) case))
      (ert-info ((format "%s=%s" key value))
        (let ((alist (cl-remove key claude-manager-remote-test--valid-preflight
                                :key #'car :test #'equal)))
          (when value
            (push (cons key value) alist))
          (should (equal expected
                         (claude-manager-remote-test--user-error
                          (claude-manager-remote--preflight-plist
                           "h" "/h" alist nil "c1")))))))))

;;; Quoting (3.2)

(ert-deftest claude-manager-remote-quote-escapes-a-single-quote-as-close-escape-open ()
  (should (equal (claude-manager-remote--quote "it's") "'it'\\''s'")))

;;; Preflight output parser (3.4)

(ert-deftest claude-manager-remote-parse-output-reads-key-value-lines ()
  (let ((r (claude-manager-remote--parse-output "os=Linux\njq=/usr/bin/jq\n")))
    (should (equal (alist-get "os" r nil nil #'equal) "Linux"))
    (should (equal (alist-get "jq" r nil nil #'equal) "/usr/bin/jq"))))

(ert-deftest claude-manager-remote-parse-output-keeps-values-containing-equals-whole ()
  (let ((r (claude-manager-remote--parse-output "dir=/tmp/a=b=c\nempty=\n")))
    (should (equal (alist-get "dir" r nil nil #'equal) "/tmp/a=b=c"))
    (should (equal (alist-get "empty" r nil nil #'equal) ""))))

(ert-deftest claude-manager-remote-parse-output-ignores-unknown-keys-and-login-noise ()
  (let ((r (claude-manager-remote--parse-output
            (concat "Last login: Mon Dec 14 10:00:00 on ttys001\n"
                    "*** System restart required = soon ***\n"
                    "\n"
                    "os=Darwin\n"
                    "somethingnew=whatever\n"
                    "Welcome back\n"
                    "nc=/usr/bin/nc\n"))))
    (should (equal (alist-get "os" r nil nil #'equal) "Darwin"))
    (should (equal (alist-get "nc" r nil nil #'equal) "/usr/bin/nc"))
    (should-not (alist-get "Last login: Mon Dec 14 10:00:00 on ttys001" r
                           nil nil #'equal))))

(ert-deftest claude-manager-remote-parse-output-reports-a-missing-key-as-missing ()
  (let ((r (claude-manager-remote--parse-output "os=Linux\n")))
    (should (null (alist-get "jq" r nil nil #'equal)))))

;;; Password handoff (3.5)

(ert-deftest claude-manager-remote-take-password-returns-the-registered-password-once ()
  (dolist (password (list "contraseña ñ'$" "with \"quotes\" and \\backslash"
                          "line1\nline2" "日本語 😀 `x` $(y)" "plain"))
    (ert-info (password)
      (claude-manager-remote-register-password "n1" password)
      (should (equal password (claude-manager-remote-take-password "n1")))
      (should (null (claude-manager-remote-take-password "n1"))))))

(ert-deftest claude-manager-remote-take-password-is-nil-for-unknown-or-passwordless-nonces ()
  (should (null (claude-manager-remote-take-password "never-registered")))
  (claude-manager-remote-register-password "n2" nil)
  (should (null (claude-manager-remote-take-password "n2")))
  (should (null (claude-manager-remote-take-password "n2"))))

(ert-deftest claude-manager-remote-take-password-does-not-hand-out-a-password-for-another-nonce ()
  (claude-manager-remote-register-password "n3" "secret")
  (should (null (claude-manager-remote-take-password "n4")))
  (should (equal "secret" (claude-manager-remote-take-password "n3"))))

(defvar claude-manager-remote--password-lifetime)

(ert-deftest claude-manager-remote-take-password-is-nil-once-the-lifetime-ends ()
  "On the fake clock, a password is there just before its lifetime and gone at it."
  (with-timeout (10 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (let ((due (+ 1000.0 claude-manager-remote--password-lifetime)))
        (claude-manager-remote-register-password "n5" "pw5")
        (claude-manager-remote-register-password "n6" "pw6")
        (claude-manager-test-advance-clock
         (- claude-manager-remote--password-lifetime 0.1))
        (should (equal "pw5" (claude-manager-remote-take-password "n5")))
        (claude-manager-test-advance-clock (- due (claude-manager-now)))
        (should (null (claude-manager-remote-take-password "n6")))))))

(ert-deftest claude-manager-remote-take-password-collected-before-its-lifetime-ends-leaves-no-error-after-it ()
  "The timer of an already collected password fires without error."
  (with-timeout (10 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (claude-manager-remote-register-password "n7" "pw7")
      (should (equal "pw7" (claude-manager-remote-take-password "n7")))
      (claude-manager-test-advance-clock
       (+ claude-manager-remote--password-lifetime 10))
      (should (null (claude-manager-remote-take-password "n7"))))))

;;; Remote settings (4.2)

(defconst claude-manager-remote-test--events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd" "SubagentStart" "SubagentStop" "Elicitation"
    "ElicitationResult"))

(defconst claude-manager-remote-test--tool-events
  '("PreToolUse" "PostToolUse" "PostToolUseFailure" "PermissionRequest"))

(defconst claude-manager-remote-test--preflight
  '(:os "Linux" :claude "/r/bin/claude" :jq "/r/bin/jq"
    :timeout "/r/bin/timeout" :nc "/r/bin/nc"
    :home "/r" :dir "/r/p" :auth ok))

(defun claude-manager-remote-test--settings-hooks ()
  "Parsed `hooks' alist (event . list of entries) of a sample remote JSON."
  (let ((json (claude-manager-remote--settings
               "11111111-2222-3333-4444-555555555555" "/r/.cache/s.sock"
               claude-manager-remote-test--preflight)))
    (alist-get 'hooks (json-parse-string json :object-type 'alist
                                         :array-type 'list))))

(ert-deftest claude-manager-remote-settings-register-the-fourteen-events-with-wildcard-on-tool-events ()
  (let ((hooks (claude-manager-remote-test--settings-hooks)))
    (should (equal (sort (mapcar (lambda (e) (symbol-name (car e))) hooks)
                         #'string<)
                   (sort (copy-sequence claude-manager-remote-test--events)
                         #'string<)))
    (dolist (e hooks)
      (let* ((entry (car (cdr e)))
             (matcher (alist-get 'matcher entry)))
        (if (member (symbol-name (car e))
                    claude-manager-remote-test--tool-events)
            (should (equal matcher "*"))
          (should (null matcher)))))))

(ert-deftest claude-manager-remote-settings-use-one-identical-command-for-every-event ()
  (let* ((hooks (claude-manager-remote-test--settings-hooks))
         (commands (mapcar (lambda (e)
                             (alist-get 'command
                                        (car (alist-get 'hooks (cadr e)))))
                           hooks)))
    (should (= 14 (length commands)))
    (should (cl-every #'stringp commands))
    (should (= 1 (length (delete-dups (copy-sequence commands)))))))

(ert-deftest claude-manager-remote-settings-run-the-embedded-script-with-id-socket-jq-timeout-nc ()
  (let* ((hooks (claude-manager-remote-test--settings-hooks))
         (command (alist-get 'command (car (alist-get 'hooks (cadr (car hooks))))))
         (script (with-temp-buffer
                   (insert-file-contents
                    (expand-file-name "../bin/claude-manager-hook"
                                      claude-manager-test-dir))
                   (buffer-string))))
    ;; Neither the local script path nor emacsclient is needed on the remote:
    ;; the script text travels in the command.
    (should-not (string-match-p
                 (regexp-quote (expand-file-name "../bin/claude-manager-hook"
                                                 claude-manager-test-dir))
                 command))
    (should (string-match-p (regexp-quote (claude-manager-remote--quote script))
                            command))
    ;; Only the arguments after the script are checked: the script text may
    ;; mention anything.
    (let ((args (with-temp-buffer
                  (insert command)
                  (goto-char (point-max))
                  (search-backward " claude-manager-hook ")
                  (buffer-substring (point) (point-max)))))
      (should (equal args
                     (concat " claude-manager-hook "
                             (mapconcat
                              #'claude-manager-remote--quote
                              '("11111111-2222-3333-4444-555555555555"
                                "/r/.cache/s.sock" "/r/bin/jq" "/r/bin/timeout"
                                "/r/bin/nc")
                              " "))))
      (should-not (string-match-p "--nc" args))
      (should-not (string-match-p "base64" args))
      (should-not (string-match-p "emacsclient" args)))))

(ert-deftest claude-manager-remote-settings-subagent-events-have-no-matcher ()
  (let ((hooks (claude-manager-remote-test--settings-hooks)))
    (dolist (name '("SubagentStart" "SubagentStop"))
      (let ((e (assq (intern name) hooks)))
        (should e)
        (should (= 1 (length (cdr e))))
        (should-not (assq 'matcher (car (cdr e))))))))

(defun claude-manager-remote-test--fixture-text (name)
  (with-temp-buffer
    (insert-file-contents (expand-file-name (concat "fixtures/transcripts/" name)
                                            claude-manager-test-dir))
    (buffer-string)))

(ert-deftest claude-manager-remote-transcript-from-output-gives-title-and-usage ()
  (let* ((r (claude-manager-remote--transcript-from-output
             (claude-manager-remote-test--fixture-text "usage-main.jsonl")))
         (u (plist-get r :usage)))
    (should (equal "Titulo con uso" (plist-get r :title)))
    (should (= 50000 (plist-get u :tokens)))
    (should (equal "claude-opus-5-5" (plist-get u :requested-model)))
    (should (equal "claude-opus-5-5" (plist-get u :model)))))

(ert-deftest claude-manager-remote-transcript-from-output-ignores-sidechain-and-synthetic-entries ()
  (should (= 50000 (plist-get
                    (plist-get (claude-manager-remote--transcript-from-output
                                (claude-manager-remote-test--fixture-text
                                 "usage-sidechain-last.jsonl"))
                               :usage)
                    :tokens)))
  (should (= 50000 (plist-get
                    (plist-get (claude-manager-remote--transcript-from-output
                                (claude-manager-remote-test--fixture-text
                                 "usage-synthetic-last.jsonl"))
                               :usage)
                    :tokens))))

(ert-deftest claude-manager-remote-transcript-from-output-drops-the-first-line-of-a-full-window ()
  (let* ((good "{\"type\":\"assistant\",\"isSidechain\":false,\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":111}}}\n")
         ;; A first line that is a valid usage entry but sits where a cut line would be.
         (first "{\"type\":\"assistant\",\"isSidechain\":false,\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":999}}}\n")
         (pad (make-string (max 0 (- claude-manager-naming--tail-bytes
                                     (string-bytes first)
                                     (string-bytes good)))
                           ?x))
         (output (concat first pad "\n" good))
         (only-first (concat first (make-string claude-manager-naming--tail-bytes ?x))))
    (should (>= (string-bytes output) claude-manager-naming--tail-bytes))
    (should (= 111 (plist-get (plist-get (claude-manager-remote--transcript-from-output output)
                                         :usage)
                              :tokens)))
    (should-not (plist-get (claude-manager-remote--transcript-from-output only-first)
                           :usage))))

;; Output of the remote filter (grep): only the matching lines, in any order,
;; possibly with noise from the remote shell, and with a first line that may
;; be the cut tail of a line (invalid JSON).

(defconst claude-manager-remote-test--cut-tail
  ;; Raw bytes: the end of a 3-byte character, then what is left of an
  ;; assistant line whose usage (999) must never count.
  (concat "\245\246\",\"type\":\"assistant\",\"isSidechain\":false,"
          "\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":999}}}\n"))

(ert-deftest claude-manager-remote-transcript-from-output-ignores-a-cut-first-line-of-filtered-output ()
  (let ((output (concat claude-manager-remote-test--cut-tail
                        (claude-manager-test-main-line 111))))
    (should (equal 111 (plist-get (plist-get (claude-manager-remote--transcript-from-output
                                              output)
                                             :usage)
                                  :tokens))))
  (should-not (plist-get (claude-manager-remote--transcript-from-output
                          claude-manager-remote-test--cut-tail)
                         :usage)))

(ert-deftest claude-manager-remote-transcript-from-output-tolerates-noise-lines ()
  (let* ((output (concat "grep: (standard input): binary file matches\n"
                         "Welcome to testhost, last login: yesterday\n"
                         (claude-manager-test-title-line "Con ruido")
                         (claude-manager-test-main-line 50000)))
         (r (claude-manager-remote--transcript-from-output output)))
    (should (equal "Con ruido" (plist-get r :title)))
    (should (equal 50000 (plist-get (plist-get r :usage) :tokens)))))

;;; Background session interpreter (S0, T1-T12)

(defconst claude-manager-remote-test--other-id
  "99999999-aaaa-4bbb-8ccc-dddddddddddd")

(defun claude-manager-remote-test--bg-id (json)
  "Interpret JSON for the conversation of the agents fixtures."
  (claude-manager-remote--background-id
   json claude-manager-test-bg-claude-id))

(defun claude-manager-remote-test--bg-entry (id &optional session-id)
  (claude-manager-test-agents-entry
   "background" id (or session-id claude-manager-test-bg-claude-id)))

(defmacro claude-manager-remote-test--with-messages (var &rest body)
  "Run BODY collecting the text of every `message' in VAR (after BODY).
VAR must be bound by the caller; it is set to the messages, oldest first."
  (declare (indent 1))
  `(progn
     (setq ,var nil)
     (cl-letf (((symbol-function 'message)
                (lambda (fmt &rest args)
                  (when fmt (push (apply #'format fmt args) ,var)))))
       ,@body)
     (setq ,var (nreverse ,var))))

(ert-deftest claude-manager-remote-background-id-returns-the-short-id-of-the-conversation ()
  (should (equal claude-manager-test-bg-short-id
                 (claude-manager-remote-test--bg-id
                  (claude-manager-test-agents-list
                   (claude-manager-remote-test--bg-entry claude-manager-test-bg-short-id))))))

(ert-deftest claude-manager-remote-background-id-ignores-background-sessions-of-other-conversations ()
  (should-not (claude-manager-remote-test--bg-id
               (claude-manager-test-agents-fixture "only-others"))))

(ert-deftest claude-manager-remote-background-id-does-not-count-interactive-sessions ()
  (let ((interactive (claude-manager-test-agents-entry
                      "interactive" "0c3d9e11"
                      claude-manager-test-bg-claude-id "idle" 4242)))
    (should-not (claude-manager-remote-test--bg-id
                 (claude-manager-test-agents-list interactive)))
    (should (equal claude-manager-test-bg-short-id
                   (claude-manager-remote-test--bg-id
                    (claude-manager-test-agents-list
                     interactive
                     (claude-manager-remote-test--bg-entry claude-manager-test-bg-short-id)))))))

(ert-deftest claude-manager-remote-background-id-counts-a-blocked-session-without-pid ()
  (should (equal claude-manager-test-bg-short-id
                 (claude-manager-remote-test--bg-id
                  (claude-manager-test-agents-fixture "blocked-null-pid")))))

(ert-deftest claude-manager-remote-background-id-gives-nil-for-invalid-or-truncated-json ()
  (dolist (json '("not json" "[{\"kind\":\"background\"" "[{\"kind\":"
                  "{\"kind\":\"background\",}" "]["))
    (should-not (claude-manager-remote-test--bg-id json))))

(ert-deftest claude-manager-remote-background-id-gives-nil-when-the-json-is-not-an-array ()
  (let ((entry (claude-manager-remote-test--bg-entry claude-manager-test-bg-short-id)))
    (dolist (json (list entry
                        (format "{\"agents\":[%s]}" entry)
                        "\"background\"" "42" "null" "true"))
      (should-not (claude-manager-remote-test--bg-id json)))))

(ert-deftest claude-manager-remote-background-id-gives-nil-for-empty-input ()
  (dolist (json '("[]" "" "  " "\n" " \n\t " nil))
    (should-not (claude-manager-remote-test--bg-id json))))

(ert-deftest claude-manager-remote-background-id-rejects-ids-that-are-not-safe-for-claude-stop ()
  (let ((session claude-manager-test-bg-claude-id))
    (dolist (raw (list "\"a;b\"" "\"$(x)\"" "\"\"" "\"--all\"" "\"-x\""
                       (format "\"%s\"" (make-string 65 ?a))
                       "51" "null" nil))
      (let* ((json (format "[{\"kind\":\"background\",%s\"sessionId\":\"%s\"}]"
                           (if raw (format "\"id\":%s," raw) "") session))
             result msgs)
        (claude-manager-remote-test--with-messages msgs
          (setq result (claude-manager-remote-test--bg-id json)))
        (should-not result)
        (should msgs)
        (when (equal raw "\"a;b\"")
          (should (equal '("claude-manager: invalid background session id: \"a;b\"")
                         msgs)))))))

(ert-deftest claude-manager-remote-background-id-accepts-ids-of-up-to-64-safe-characters ()
  (dolist (id (list (make-string 64 ?a) "a" "7" "A_b-c" "ab_" "a-"
                    (concat "z" (make-string 62 ?-) "9")))
    (should (equal id (claude-manager-remote-test--bg-id
                       (claude-manager-test-agents-list
                        (claude-manager-remote-test--bg-entry id)))))))

(ert-deftest claude-manager-remote-background-id-skips-malformed-elements-and-finds-a-later-match ()
  (let ((json (format "[42,null,\"x\",[],{},{\"kind\":\"background\"},{\"sessionId\":\"%s\"},{\"kind\":7,\"sessionId\":\"%s\"},%s]"
                      claude-manager-test-bg-claude-id
                      claude-manager-test-bg-claude-id
                      (claude-manager-remote-test--bg-entry claude-manager-test-bg-short-id))))
    (should (equal claude-manager-test-bg-short-id (claude-manager-remote-test--bg-id json)))))

(ert-deftest claude-manager-remote-background-id-reads-pretty-printed-output-with-unknown-fields ()
  (should (equal claude-manager-test-bg-short-id
                 (claude-manager-remote-test--bg-id
                  (claude-manager-test-agents-fixture "background-pretty")))))

(ert-deftest claude-manager-remote-background-id-returns-the-first-of-several-matching-sessions ()
  (should (equal "aaaa1111"
                 (claude-manager-remote-test--bg-id
                  (claude-manager-test-agents-list
                   (claude-manager-remote-test--bg-entry "aaaa1111")
                   (claude-manager-remote-test--bg-entry "bbbb2222"))))))

;;; The chain of a continued conversation (6.2, 6.3)

(defconst claude-manager-remote-test--a "aaaaaaaa-1111-4111-8111-111111111111")
(defconst claude-manager-remote-test--b "bbbbbbbb-2222-4222-8222-222222222222")
(defconst claude-manager-remote-test--other "cccccccc-3333-4333-8333-333333333333")

(defun claude-manager-remote-test--chain-json (&rest specs)
  "An agents list with a background entry per (SHORT . CLAUDE-ID) of SPECS."
  (apply #'claude-manager-test-agents-list
         (mapcar (lambda (spec)
                   (claude-manager-test-agents-entry "background" (car spec)
                                                     (cdr spec)))
                 specs)))

(ert-deftest claude-manager-remote-background-in-chain-prefers-the-newest-conversation ()
  "T640: chain (A B): B alone, A alone, and both, which gives B."
  (let ((chain (list claude-manager-remote-test--a claude-manager-remote-test--b))
        (a (cons "aaaa1111" claude-manager-remote-test--a))
        (b (cons "bbbb2222" claude-manager-remote-test--b)))
    (should (equal b (claude-manager-remote--background-in-chain
                      (claude-manager-remote-test--chain-json b) chain)))
    (should (equal a (claude-manager-remote--background-in-chain
                      (claude-manager-remote-test--chain-json a) chain)))
    (should (equal b (claude-manager-remote--background-in-chain
                      (claude-manager-remote-test--chain-json a b) chain)))))

(ert-deftest claude-manager-remote-background-in-chain-gives-nil-without-a-match-or-a-readable-list ()
  "T641: other conversations only, invalid JSON, nil text."
  (let ((chain (list claude-manager-remote-test--a claude-manager-remote-test--b)))
    (dolist (json (list (claude-manager-remote-test--chain-json
                         (cons "cccc3333" claude-manager-remote-test--other))
                        "[]" "not json" "" nil))
      (ert-info ((format "json %S" json))
        (should-not (claude-manager-remote--background-in-chain json chain))))))

(defun claude-manager-remote-test--plist (&rest extra)
  "The plist of a resume preflight of A that also printed the lines EXTRA."
  (claude-manager-remote--preflight-plist
   "h" "/h"
   (claude-manager-remote--parse-output
    (mapconcat #'identity
               (append '("os=Linux" "claude=/bin/claude" "jq=/bin/jq"
                         "timeout=/bin/timeout" "nc=/bin/nc" "ncunix=1"
                         "dir=/h" "home=/h" "sockdir=ok" "auth=ok")
                       extra)
               "\n"))
   t claude-manager-remote-test--a))

(ert-deftest claude-manager-remote-preflight-plist-keeps-the-chain-in-order-with-its-target ()
  "T642: `:chain' as printed, `:target', and the background session of B."
  (let* ((a claude-manager-remote-test--a)
         (b claude-manager-remote-test--b)
         (pre (claude-manager-remote-test--plist
               (concat "chain=" a) (concat "chain=" b) (concat "target=" b)
               (concat "agents=" (claude-manager-remote-test--chain-json
                                  (cons "bbbb2222" b))))))
    (should (equal (list a b) (plist-get pre :chain)))
    (should (equal b (plist-get pre :target)))
    (should (equal "bbbb2222" (plist-get pre :background)))
    (should (equal b (plist-get pre :background-claude-id)))))

(ert-deftest claude-manager-remote-preflight-plist-keeps-the-stored-id-when-the-chain-is-not-valid ()
  "T643: missing lines, a bad element or target, a wrong first id."
  (let* ((a claude-manager-remote-test--a)
         (b claude-manager-remote-test--b)
         (ca (concat "chain=" a))
         (cb (concat "chain=" b))
         (tb (concat "target=" b)))
    (dolist (lines (list '()
                         (list ca cb)
                         (list tb)
                         (list ca cb "target=not-a-uuid")
                         (list ca cb "target=")
                         (list ca cb (concat "target="
                                             claude-manager-remote-test--other))
                         (list ca "chain=--all" cb tb)
                         (list cb tb)
                         (list cb ca tb)))
      (ert-info ((format "lines %S" lines))
        (let ((pre (apply #'claude-manager-remote-test--plist lines)))
          (should (equal (list a) (plist-get pre :chain)))
          (should (equal a (plist-get pre :target))))))))

;;; claude-manager-remote-test.el ends here
