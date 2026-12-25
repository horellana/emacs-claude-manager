;;; claude-manager-hooks-test.el --- Tests for the --settings hook generation  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; --settings generation (T81, T82), dependency check (T77-T80) and the
;; removal of the server.el entry points (T117).  Uses the recorder of
;; claude-manager-hook-script-test-helper.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-hook-script-test-helper)
(require 'claude-manager-hooks nil t)
(require 'claude-manager nil t)
(require 'claude-manager-core nil t)
(require 'claude-manager-host-eat nil t)

(defvar claude-manager-hooks-script)

(defconst claude-manager-hooks-test-events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd" "SubagentStart" "SubagentStop" "Elicitation"
    "ElicitationResult"))

(defconst claude-manager-hooks-test-tool-events
  '("PreToolUse" "PostToolUse" "PostToolUseFailure" "PermissionRequest"))

(defun claude-manager-hooks-test--parse (json)
  "Parse settings JSON into an alist, arrays as lists."
  (json-parse-string json :object-type 'alist :array-type 'list))

(defun claude-manager-hooks-test--command (parsed event)
  "Return the single command string of EVENT in PARSED, asserting the shape."
  (let* ((entries (alist-get (intern event) (alist-get 'hooks parsed))))
    (should (= 1 (length entries)))
    (let ((hooks (alist-get 'hooks (car entries))))
      (should (= 1 (length hooks)))
      (should (equal "command" (alist-get 'type (car hooks))))
      (alist-get 'command (car hooks)))))

(defconst claude-manager-hooks-test-fake-programs
  '(:claude "/opt/guix/claude" :jq "/gnu/store/x y/bin/jq"
    :timeout "/gnu/store/c/bin/time out" :nc "/gnu/store/n'c/bin/nc")
  "Absolute program paths for the unit tests, some needing shell quoting.")

(defun claude-manager-hooks-test--expected-command (script id socket programs)
  "The command the design fixes: SCRIPT ID SOCKET JQ TIMEOUT NC."
  (mapconcat #'shell-quote-argument
             (list script id socket
                   (plist-get programs :jq) (plist-get programs :timeout)
                   (plist-get programs :nc))
             " "))

(ert-deftest claude-manager-hooks-settings-json-command-is-script-id-socket-jq-timeout-nc ()
  "T81: valid JSON with exactly the 14 events, each the exact 6-argument quoted command."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude manager-hook")
         (id claude-manager-hook-test-id)
         (socket "/tmp/cm-abc/0123456789abcdef.sock")
         (programs claude-manager-hooks-test-fake-programs)
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json id socket programs)))
         (events (mapcar (lambda (kv) (symbol-name (car kv)))
                         (alist-get 'hooks parsed)))
         (expected (claude-manager-hooks-test--expected-command
                    claude-manager-hooks-script id socket programs)))
    (should (equal (sort (copy-sequence claude-manager-hooks-test-events) #'string<)
                   (sort (copy-sequence events) #'string<)))
    (dolist (event claude-manager-hooks-test-events)
      (ert-info (event)
        (should (equal expected
                       (claude-manager-hooks-test--command parsed event)))))))

(ert-deftest claude-manager-hooks-settings-json-ignores-extra-program-keys ()
  "T81: PROGRAMS may carry :claude and other keys; only :jq, :timeout and :nc are used."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (id claude-manager-hook-test-id)
         (socket "/tmp/cm-abc/0123456789abcdef.sock")
         (a (claude-manager-hooks-settings-json
             id socket claude-manager-hooks-test-fake-programs))
         (b (claude-manager-hooks-settings-json
             id socket (append '(:extra "zzz" :emacsclient "/x/emacsclient"
                                 :base64 "/x/base64")
                               claude-manager-hooks-test-fake-programs
                               '(:claude "/elsewhere/claude")))))
    (should (equal a b))))

(ert-deftest claude-manager-hooks-settings-json-tool-events-match-every-tool ()
  "T128: tool events carry a matcher that selects all tools (\"*\", \"\" or none)."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json
                   claude-manager-hook-test-id "/tmp/cm-abc/0123456789abcdef.sock"
                   claude-manager-hooks-test-fake-programs))))
    (dolist (event claude-manager-hooks-test-tool-events)
      (ert-info (event)
        (let ((entry (car (alist-get (intern event) (alist-get 'hooks parsed)))))
          (should (member (alist-get 'matcher entry) '(nil "" "*"))))))))

(ert-deftest claude-manager-hooks-settings-json-registers-subagent-events-without-matcher ()
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json
                   claude-manager-hook-test-id "/tmp/cm-abc/server"
                   claude-manager-hooks-test-fake-programs))))
    (should (= 14 (length (alist-get 'hooks parsed))))
    (dolist (event '("SubagentStart" "SubagentStop"))
      (ert-info (event)
        (let ((entries (alist-get (intern event) (alist-get 'hooks parsed))))
          (should (= 1 (length entries)))
          (should-not (assq 'matcher (car entries)))
          (should (stringp (claude-manager-hooks-test--command parsed event))))))))

;;; Forms of MCP servers

(ert-deftest claude-manager-hooks-settings-json-registers-the-elicitation-events-without-matcher ()
  "D16"
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json
                   claude-manager-hook-test-id "/tmp/cm-abc/server"
                   claude-manager-hooks-test-fake-programs))))
    (dolist (event '("Elicitation" "ElicitationResult"))
      (ert-info (event)
        (let ((entries (alist-get (intern event) (alist-get 'hooks parsed))))
          (should (= 1 (length entries)))
          (should-not (assq 'matcher (car entries)))
          (should (stringp (claude-manager-hooks-test--command parsed event))))))))

(ert-deftest claude-manager-hooks-settings-command-of-a-form-leaves-the-answer-to-the-user ()
  "D15: the generated command reports the event and prints nothing."
  :tags '(:integration)
  (claude-manager-test-with-env
    (cl-loop
     for (event fixture) in '(("Elicitation" "elicitation")
                              ("ElicitationResult" "elicitation-result"))
     do (ert-info (event)
          (claude-manager-hook-test-with-recorder socket
            (pcase-let*
                ((`(,jq ,timeout ,nc) (claude-manager-hook-test-programs))
                 (claude-manager-hooks-script claude-manager-hook-test-script)
                 (json (claude-manager-hooks-settings-json
                        claude-manager-hook-test-id socket
                        (list :jq jq :timeout timeout :nc nc)))
                 (cmd (claude-manager-hooks-test--command
                       (claude-manager-hooks-test--parse json) event))
                 (res (claude-manager-hook-test-run
                       "sh" (list "-c" cmd)
                       (claude-manager-test-fixture fixture))))
              (should (eql 0 (plist-get res :code)))
              (should (equal "" (plist-get res :out)))
              (should (equal "" (plist-get res :err)))
              (let ((lines (claude-manager-hook-test-wait-lines)))
                (should (= 1 (length lines)))
                (should (equal event
                               (plist-get
                                (plist-get (claude-manager-events-decode
                                            (claude-manager-hook-test-line-text
                                             (car lines)))
                                           :event)
                                :name)))))))))) 

;;; Dependency check (T129-T131)

(defun claude-manager-hooks-test--mentions-p (message name)
  "Non-nil if MESSAGE names program NAME as a word (not inside claude-manager)."
  (string-match-p
   (concat "\\(?:\\`\\|[^[:alnum:]_-]\\)" (regexp-quote name)
           "\\(?:\\'\\|[^[:alnum:]_-]\\)")
   message))

(defun claude-manager-hooks-test--programs-error (hidden)
  "Return the message of the `user-error' from `-programs' with HIDDEN missing."
  (claude-manager-test-with-hidden-programs hidden
    (error-message-string
     (should-error (claude-manager-hooks-programs) :type 'user-error))))

(ert-deftest claude-manager-hooks-programs-returns-claude-jq-timeout-nc-paths ()
  "T77: with all four installed the result is the plist of `executable-find' paths."
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-test-link-programs
                 (expand-file-name "progs" claude-manager-test-root)
                 '("claude" "jq" "timeout" "nc")))
           (exec-path (list dir))
           (programs (claude-manager-hooks-programs)))
      (should (equal (list :claude (executable-find "claude")
                           :jq (executable-find "jq")
                           :timeout (executable-find "timeout")
                           :nc (executable-find "nc"))
                     programs))
      (dolist (key '(:claude :jq :timeout :nc))
        (should (file-name-absolute-p (plist-get programs key)))
        (should (equal (expand-file-name (substring (symbol-name key) 1) dir)
                       (plist-get programs key)))))))

(ert-deftest claude-manager-hooks-programs-names-each-missing-program ()
  "T78: each of claude, jq, timeout and nc missing alone gives a user-error naming it."
  (claude-manager-test-with-env
    (dolist (name claude-manager-test-programs)
      (ert-info (name)
        (should (claude-manager-hooks-test--mentions-p
                 (claude-manager-hooks-test--programs-error (list name))
                 name))))))

(ert-deftest claude-manager-hooks-programs-lists-every-missing-program-in-one-error ()
  "T79: one user-error names each missing program and none of the present ones."
  (claude-manager-test-with-env
    (let ((msg (claude-manager-hooks-test--programs-error '("jq" "timeout"))))
      (should (claude-manager-hooks-test--mentions-p msg "jq"))
      (should (claude-manager-hooks-test--mentions-p msg "timeout"))
      (dolist (present '("claude" "nc"))
        (ert-info (present)
          (should-not (claude-manager-hooks-test--mentions-p msg present)))))
    (let ((msg (claude-manager-hooks-test--programs-error
                claude-manager-test-programs)))
      (dolist (name claude-manager-test-programs)
        (ert-info (name)
          (should (claude-manager-hooks-test--mentions-p msg name)))))))

(ert-deftest claude-manager-hooks-programs-rejects-an-nc-without-unix-sockets-naming-nc ()
  "T80: an nc whose -h output lacks -U is refused with an error naming nc."
  (claude-manager-test-with-env
    (let* ((exec-path (cons (expand-file-name "remote-nc-no-unix"
                                              claude-manager-test-bin-dir)
                            exec-path))
           (err (should-error (claude-manager-hooks-programs)
                              :type 'user-error))
           (msg (error-message-string err)))
      (should (claude-manager-hooks-test--mentions-p msg "nc")))))

(defvar claude-manager-hooks--nc-cache)

(defun claude-manager-hooks-test--fake-nc (dir counter help)
  "Create DIR/nc, a program printing HELP for -h and logging each run in COUNTER."
  (make-directory dir t)
  (let ((nc (expand-file-name "nc" dir)))
    (with-temp-file nc
      (insert "#!/bin/sh\necho run >> " (shell-quote-argument counter) "\n"
              "cat <<'EOF'\n" help "\nEOF\n"))
    (set-file-modes nc #o755)
    nc))

(defun claude-manager-hooks-test--runs (counter)
  "How many times the fake nc logged a run in COUNTER."
  (if (file-exists-p counter)
      (with-temp-buffer (insert-file-contents counter)
                        (count-lines (point-min) (point-max)))
    0))

(ert-deftest claude-manager-hooks-programs-probes-each-nc-binary-once ()
  "D8: the nc -h probe runs once per nc binary (path + mtime); a cached no-U still refuses."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((claude-manager-hooks--nc-cache nil)
           (counter (expand-file-name "runs" claude-manager-test-root))
           (dir-a (expand-file-name "nc-a" claude-manager-test-root))
           (dir-b (expand-file-name "nc-b" claude-manager-test-root))
           (nc-a (claude-manager-hooks-test--fake-nc
                  dir-a counter "usage: nc [-U] [-h]"))
           (exec-path (cons dir-a exec-path)))
      ;; Two calls, one probe.
      (should (equal nc-a (plist-get (claude-manager-hooks-programs) :nc)))
      (should (equal nc-a (plist-get (claude-manager-hooks-programs) :nc)))
      (should (= 1 (claude-manager-hooks-test--runs counter)))
      ;; A new modification time probes again.
      (set-file-times nc-a (time-add (current-time) 100))
      (claude-manager-hooks-programs)
      (should (= 2 (claude-manager-hooks-test--runs counter)))
      (claude-manager-hooks-programs)
      (should (= 2 (claude-manager-hooks-test--runs counter)))
      ;; A different nc first on the path probes again, once; it has no -U.
      (let* ((nc-b (claude-manager-hooks-test--fake-nc
                    dir-b counter "usage: nc [-h]"))
             (exec-path (cons dir-b exec-path)))
        (dotimes (_ 2)
          (let ((err (should-error (claude-manager-hooks-programs)
                                   :type 'user-error)))
            (should (claude-manager-hooks-test--mentions-p
                     (error-message-string err) "nc"))))
        (should (= 3 (claude-manager-hooks-test--runs counter)))
        (ignore nc-b)))))

(ert-deftest claude-manager-hooks-programs-does-not-cache-a-failed-nc-probe ()
  "D8: only a definite answer (normal exit) is cached; a failing probe refuses and the next call probes again."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((claude-manager-hooks--nc-cache nil)
           (counter (expand-file-name "runs" claude-manager-test-root))
           (dir (expand-file-name "nc-flaky" claude-manager-test-root))
           (nc (expand-file-name "nc" dir))
           (exec-path (cons dir exec-path)))
      (make-directory dir t)
      ;; Fails transiently: exits non-zero without any output.
      (with-temp-file nc
        (insert "#!/bin/sh\necho run >> " (shell-quote-argument counter)
                "\nexit 3\n"))
      (set-file-modes nc #o755)
      (let ((err (should-error (claude-manager-hooks-programs)
                               :type 'user-error)))
        (should (claude-manager-hooks-test--mentions-p
                 (error-message-string err) "nc")))
      (should (= 1 (claude-manager-hooks-test--runs counter)))
      ;; The same binary, now healthy (same path; keep the mtime to prove the
      ;; failure was not cached under it).
      (let ((mtime (file-attribute-modification-time (file-attributes nc))))
        (with-temp-file nc
          (insert "#!/bin/sh\necho run >> " (shell-quote-argument counter)
                  "\necho 'usage: nc [-U] [-h]'\n"))
        (set-file-modes nc #o755)
        (set-file-times nc mtime))
      (should (equal nc (plist-get (claude-manager-hooks-programs) :nc)))
      (should (= 2 (claude-manager-hooks-test--runs counter)))
      ;; The definite answer is now cached.
      (claude-manager-hooks-programs)
      (should (= 2 (claude-manager-hooks-test--runs counter))))))

(ert-deftest claude-manager-removed-server-entry-points-are-gone ()
  "T117: the server.el entry points and the password hand-off no longer exist."
  (dolist (sym '(claude-manager-hook-receive claude-manager-remote-password
                 claude-manager-ensure-server claude-manager-hooks-socket
                 claude-manager-remote-register-password
                 claude-manager-remote-take-password
                 claude-manager-channel--reply))
    (ert-info ((symbol-name sym))
      (should-not (fboundp sym)))))

(ert-deftest claude-manager-hooks-settings-command-survives-spaces-and-quotes-in-script-and-socket-paths ()
  "T82: `sh -c' on the generated command works when script and socket paths hold spaces and '."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((base (claude-manager-test-make-socket-dir))
           (weird (expand-file-name "a b'c" base))
           (script (expand-file-name "claude manager 'hook" weird))
           (link (expand-file-name "s p'q.sock" weird)))
      (make-directory weird t)
      (copy-file claude-manager-hook-test-script script)
      (set-file-modes script #o755)
      (claude-manager-test-link-programs weird '("jq" "timeout" "nc"))
      (claude-manager-hook-test-with-recorder socket
        (make-symbolic-link socket link)
        (let* ((claude-manager-hooks-script script)
               (programs (list :claude (expand-file-name "claude" weird)
                               :jq (expand-file-name "jq" weird)
                               :timeout (expand-file-name "timeout" weird)
                               :nc (expand-file-name "nc" weird)))
               (json (claude-manager-hooks-settings-json
                      claude-manager-hook-test-id link programs))
               (cmd (claude-manager-hooks-test--command
                     (claude-manager-hooks-test--parse json) "Stop"))
               (res (claude-manager-hook-test-run
                     "sh" (list "-c" cmd)
                     (claude-manager-test-fixture "stop"))))
          (should (eql 0 (plist-get res :code)))
          (should (equal "" (plist-get res :err)))
          (let ((lines (claude-manager-hook-test-wait-lines)))
            (should (= 1 (length lines)))
            (should (equal claude-manager-hook-test-id
                           (alist-get 'emacs_id
                                      (claude-manager-hook-test-line-json
                                       (car lines)))))))))))

;;; Wheel scroll speed (session-scroll-speed T1-T3)

(defvar claude-manager-scroll-speed)

(defun claude-manager-hooks-test--settings ()
  "The parsed `--settings' JSON generated now for a fixed hook command."
  (claude-manager-hooks-test--parse
   (claude-manager-hooks-settings-for-command "/bin/true hook")))

(defun claude-manager-hooks-test--speed (parsed)
  "The scroll speed in the env of PARSED settings, or nil."
  (alist-get 'CLAUDE_CODE_SCROLL_SPEED (alist-get 'env parsed)))

(ert-deftest claude-manager-scroll-speed-defaults-to-three-and-accepts-only-nil-or-a-positive-integer ()
  "T1: the option defaults to 3; its type matches nil and positive integers only."
  (require 'wid-edit)
  (let ((standard (get 'claude-manager-scroll-speed 'standard-value)))
    (should (equal 3 (eval (car standard) t))))
  (let ((widget (widget-convert (get 'claude-manager-scroll-speed 'custom-type))))
    (dolist (value '(nil 1 3 5))
      (ert-info ((format "accepted value %S" value))
        (should (widget-apply widget :match value))))
    (dolist (value '(0 -1 1.5 "3"))
      (ert-info ((format "rejected value %S" value))
        (should-not (widget-apply widget :match value))))))

(ert-deftest claude-manager-hooks-settings-json-carries-the-scroll-speed-as-a-string-next-to-the-hooks ()
  "T2: env holds only the speed, as a string, and the hooks do not change."
  (let ((without (let ((claude-manager-scroll-speed nil))
                   (claude-manager-hooks-test--settings)))
        (check (lambda (parsed expected without)
                 (should (equal expected
                                (claude-manager-hooks-test--speed parsed)))
                 (should (= 1 (length (alist-get 'env parsed))))
                 (should (equal '("env" "hooks")
                                (sort (mapcar (lambda (kv) (symbol-name (car kv)))
                                              parsed)
                                      #'string<)))
                 (should (equal (alist-get 'hooks without)
                                (alist-get 'hooks parsed))))))
    (ert-info ("default value")
      (funcall check (claude-manager-hooks-test--settings) "3" without))
    (dolist (case '((1 . "1") (5 . "5")))
      (ert-info ((format "value %S" (car case)))
        (let ((claude-manager-scroll-speed (car case)))
          (funcall check (claude-manager-hooks-test--settings)
                   (cdr case) without))))))

(ert-deftest claude-manager-hooks-settings-json-omits-env-when-the-scroll-speed-is-nil-or-not-a-positive-integer ()
  "T3: nil and invalid values leave no env key and keep the hooks."
  ;; Positive control: a valid value does produce the key.
  (let ((claude-manager-scroll-speed 5))
    (should (assq 'env (claude-manager-hooks-test--settings))))
  (dolist (value '(nil 0 -1 1.5 "3"))
    (ert-info ((format "value %S" value))
      (let* ((claude-manager-scroll-speed value)
             (parsed (claude-manager-hooks-test--settings)))
        (should-not (assq 'env parsed))
        (should (= 14 (length (alist-get 'hooks parsed))))))))

;;; Customization labels

(defun claude-manager-hooks-test--tags (type)
  "Return the strings that follow `:tag' anywhere in the custom TYPE, in order."
  (cond ((not (consp type)) nil)
        ((and (eq (car type) :tag) (stringp (cadr type)))
         (cons (cadr type) (claude-manager-hooks-test--tags (cddr type))))
        (t (append (claude-manager-hooks-test--tags (car type))
                   (claude-manager-hooks-test--tags (cdr type))))))

(ert-deftest claude-manager-hooks-customize-choices-are-labelled-in-english ()
  "The labels Customize shows for the options that offer a choice."
  (dolist (case '((claude-manager-resume-stop-running
                   ("Ask" "Stop without asking" "Never stop"))
                  (claude-manager-scroll-speed
                   ("Lines per notch" "Do not set any"))
                  (claude-manager-idle-output-interval
                   ("Seconds" "Do not batch"))))
    (pcase-let ((`(,symbol ,expected) case))
      (ert-info ((symbol-name symbol))
        (should (equal expected
                       (claude-manager-hooks-test--tags
                        (get symbol 'custom-type))))))))

;;; claude-manager-hooks-test.el ends here
