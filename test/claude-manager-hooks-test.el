;;; claude-manager-hooks-test.el --- Tests for the --settings hook generation  -*- lexical-binding: t; -*-

;; T61 (unit), T62 and T63 (integration).  Uses the server helpers of
;; claude-manager-hook-script-test-helper.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'server)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-hook-script-test-helper)
(require 'claude-manager-hooks nil t)

(defvar claude-manager-hooks-script)

(defconst claude-manager-hooks-test-events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd" "SubagentStart" "SubagentStop"))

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
    :emacsclient "/gnu/store/e'q/bin/emacsclient"
    :base64 "/gnu/store/c/bin/base64" :timeout "/gnu/store/c/bin/timeout")
  "Absolute program paths for the unit tests, some needing shell quoting.")

(defun claude-manager-hooks-test--expected-command (script id socket programs)
  "The command the design fixes: SCRIPT ID SOCKET jq emacsclient base64 timeout."
  (mapconcat #'shell-quote-argument
             (list script id socket
                   (plist-get programs :jq) (plist-get programs :emacsclient)
                   (plist-get programs :base64) (plist-get programs :timeout))
             " "))

(ert-deftest claude-manager-hooks-settings-json-has-one-command-hook-per-event ()
  "T127: valid JSON with exactly the 12 events, each the exact 7-argument quoted command."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude manager-hook")
         (id claude-manager-hook-test-id)
         (socket "/tmp/cm-abc/server")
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
  "T127: PROGRAMS may carry :claude and other keys; only the four hook programs are used."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (id claude-manager-hook-test-id)
         (socket "/tmp/cm-abc/server")
         (a (claude-manager-hooks-settings-json
             id socket claude-manager-hooks-test-fake-programs))
         (b (claude-manager-hooks-settings-json
             id socket (append '(:extra "zzz") claude-manager-hooks-test-fake-programs
                               '(:claude "/elsewhere/claude")))))
    (should (equal a b))))

(ert-deftest claude-manager-hooks-settings-json-tool-events-match-every-tool ()
  "T128: tool events carry a matcher that selects all tools (\"*\", \"\" or none)."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json
                   claude-manager-hook-test-id "/tmp/cm-abc/server"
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
    (should (= 12 (length (alist-get 'hooks parsed))))
    (dolist (event '("SubagentStart" "SubagentStop"))
      (ert-info (event)
        (let ((entries (alist-get (intern event) (alist-get 'hooks parsed))))
          (should (= 1 (length entries)))
          (should-not (assq 'matcher (car entries)))
          (should (stringp (claude-manager-hooks-test--command parsed event))))))))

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

(ert-deftest claude-manager-hooks-programs-returns-the-absolute-path-of-each-program ()
  "T129: with all five installed the result is the plist of `executable-find' paths."
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-test-link-programs
                 (expand-file-name "progs" claude-manager-test-root)))
           (exec-path (list dir))
           (programs (claude-manager-hooks-programs)))
      (should (equal (list :claude (executable-find "claude")
                           :jq (executable-find "jq")
                           :emacsclient (executable-find "emacsclient")
                           :base64 (executable-find "base64")
                           :timeout (executable-find "timeout"))
                     programs))
      (dolist (key '(:claude :jq :emacsclient :base64 :timeout))
        (should (file-name-absolute-p (plist-get programs key)))
        (should (equal (expand-file-name (substring (symbol-name key) 1) dir)
                       (plist-get programs key)))))))

(ert-deftest claude-manager-hooks-programs-names-the-one-program-that-is-missing ()
  "T130: each of the five missing alone gives a user-error naming it."
  (claude-manager-test-with-env
    (dolist (name claude-manager-test-programs)
      (ert-info (name)
        (should (claude-manager-hooks-test--mentions-p
                 (claude-manager-hooks-test--programs-error (list name))
                 name))))))

(ert-deftest claude-manager-hooks-programs-lists-every-missing-program-in-one-error ()
  "T131: one user-error names each missing program and none of the present ones."
  (claude-manager-test-with-env
    (let ((msg (claude-manager-hooks-test--programs-error '("jq" "timeout"))))
      (should (claude-manager-hooks-test--mentions-p msg "jq"))
      (should (claude-manager-hooks-test--mentions-p msg "timeout"))
      (dolist (present '("claude" "emacsclient" "base64"))
        (ert-info (present)
          (should-not (claude-manager-hooks-test--mentions-p msg present)))))
    (let ((msg (claude-manager-hooks-test--programs-error
                claude-manager-test-programs)))
      (dolist (name claude-manager-test-programs)
        (ert-info (name)
          (should (claude-manager-hooks-test--mentions-p msg name)))))))

(ert-deftest claude-manager-hooks-socket-follows-server-name-and-socket-dir ()
  "T62: the socket is where this Emacs's server listens."
  (let ((server-name "cmhx")
        (server-socket-dir "/tmp/cm-zzzz"))
    (should (equal "/tmp/cm-zzzz/cmhx" (claude-manager-hooks-socket)))))

(defun claude-manager-hooks-test--decoy (path received-cell)
  "Listen on PATH and push whatever arrives onto the car of RECEIVED-CELL."
  (make-directory (file-name-directory path) t)
  (make-network-process :name "decoy" :server t :family 'local :service path
                        :noquery t
                        :filter (lambda (_p s) (push s (car received-cell)))))

(ert-deftest claude-manager-hooks-command-reaches-this-emacs-not-a-server-at-the-default-name ()
  "T128: with a non-default server-name, delivery goes to this Emacs, not a default-named server."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((xdg (claude-manager-test-make-socket-dir))
           (tmp (claude-manager-test-make-socket-dir))
           (received (list nil))
           (decoys (list (claude-manager-hooks-test--decoy
                          (expand-file-name "emacs/server" xdg) received)
                         (claude-manager-hooks-test--decoy
                          (expand-file-name (format "emacs%d/server" (user-uid)) tmp)
                          received))))
      (unwind-protect
          (claude-manager-hook-test-with-server _socket
            (should-not (equal "server" server-name))
            (claude-manager-hook-test-capturing
              (let* ((json (claude-manager-hooks-settings-json
                            claude-manager-hook-test-id
                            (claude-manager-hooks-socket)
                            (claude-manager-hooks-programs)))
                     (cmd (claude-manager-hooks-test--command
                           (claude-manager-hooks-test--parse json) "Stop"))
                     (res (claude-manager-hook-test-run
                           "sh" (list "-c" cmd) (claude-manager-test-fixture "stop")
                           (list (concat "XDG_RUNTIME_DIR=" xdg)
                                 (concat "TMPDIR=" tmp)
                                 "EMACS_SOCKET_NAME"))))
                (should (eql 0 (plist-get res :code)))
                (should (claude-manager-hook-test-wait-captured))
                (should (equal claude-manager-hook-test-id
                               (car (car claude-manager-hook-test-captured))))
                (claude-manager-test-settle 0.2)
                (should (null (car received))))))
        (mapc #'delete-process decoys)))))

(ert-deftest claude-manager-hooks-command-survives-spaces-and-quotes-in-paths ()
  "T128: `sh -c' on the generated command works when script and socket paths hold spaces and '."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((base (claude-manager-test-make-socket-dir))
           (weird (expand-file-name "a b'c" base))
           (script (expand-file-name "claude manager 'hook" weird)))
      (make-directory weird t)
      (set-file-modes weird #o700)
      (copy-file claude-manager-hook-test-script script)
      (set-file-modes script #o755)
      (claude-manager-test-link-programs
       weird '("jq" "emacsclient" "base64" "timeout"))
      (let ((server-socket-dir weird)
            (server-name "s p'q")
            (server-use-tcp nil)
            (server-process nil)
            (claude-manager-hooks-script script))
        (unwind-protect
            (progn
              (server-start)
              (claude-manager-hook-test-capturing
                (let* ((socket (expand-file-name server-name weird))
                       (programs
                        (list :claude (expand-file-name "claude" weird)
                              :jq (expand-file-name "jq" weird)
                              :emacsclient (expand-file-name "emacsclient" weird)
                              :base64 (expand-file-name "base64" weird)
                              :timeout (expand-file-name "timeout" weird)))
                       (json (claude-manager-hooks-settings-json
                              claude-manager-hook-test-id socket programs))
                       (cmd (claude-manager-hooks-test--command
                             (claude-manager-hooks-test--parse json) "Stop"))
                       (res (claude-manager-hook-test-run
                             "sh" (list "-c" cmd)
                             (claude-manager-test-fixture "stop"))))
                  (should (eql 0 (plist-get res :code)))
                  (should (equal "" (plist-get res :err)))
                  (should (claude-manager-hook-test-wait-captured))
                  (should (equal claude-manager-hook-test-id
                                 (car (car claude-manager-hook-test-captured)))))))
          (when (processp server-process)
            (ignore-errors (delete-process server-process))))))))

;;; claude-manager-hooks-test.el ends here
