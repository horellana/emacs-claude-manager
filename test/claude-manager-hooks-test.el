;;; claude-manager-hooks-test.el --- Tests for the --settings hook generation  -*- lexical-binding: t; -*-

;; T61 (unit), T62 and T63 (integration).  Uses the server helpers of
;; claude-manager-hook-script-test.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'server)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-hook-script-test)
(require 'claude-manager-hooks nil t)

(defvar claude-manager-hooks-script)

(defconst claude-manager-hooks-test-events
  '("UserPromptSubmit" "PreToolUse" "PostToolUse" "PostToolUseFailure"
    "PermissionRequest" "Notification" "Stop" "StopFailure" "Interrupt"
    "SessionEnd"))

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

(ert-deftest claude-manager-hooks-settings-json-has-one-command-hook-per-event ()
  "T61: valid JSON with exactly the 10 events, each running the script with id and socket."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (id claude-manager-hook-test-id)
         (socket "/tmp/cm-abc/server")
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json id socket)))
         (events (mapcar (lambda (kv) (symbol-name (car kv)))
                         (alist-get 'hooks parsed))))
    (should (equal (sort (copy-sequence claude-manager-hooks-test-events) #'string<)
                   (sort (copy-sequence events) #'string<)))
    (dolist (event claude-manager-hooks-test-events)
      (ert-info (event)
        (let* ((cmd (claude-manager-hooks-test--command parsed event))
               (p-script (string-search claude-manager-hooks-script cmd))
               (p-id (string-search id cmd))
               (p-socket (string-search socket cmd)))
          (should p-script)
          (should p-id)
          (should p-socket)
          (should (< p-script p-id p-socket)))))))

(ert-deftest claude-manager-hooks-settings-json-tool-events-match-every-tool ()
  "T61: tool events carry a matcher that selects all tools (\"*\", \"\" or none)."
  (let* ((claude-manager-hooks-script "/opt/cm/bin/claude-manager-hook")
         (parsed (claude-manager-hooks-test--parse
                  (claude-manager-hooks-settings-json
                   claude-manager-hook-test-id "/tmp/cm-abc/server"))))
    (dolist (event claude-manager-hooks-test-tool-events)
      (ert-info (event)
        (let ((entry (car (alist-get (intern event) (alist-get 'hooks parsed)))))
          (should (member (alist-get 'matcher entry) '(nil "" "*"))))))))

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
  "T62: with a non-default server-name, delivery goes to this Emacs, not a default-named server."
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
                            (claude-manager-hooks-socket)))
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
  "T63: `sh -c' on the generated command works when script and socket paths hold spaces and '."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((base (claude-manager-test-make-socket-dir))
           (weird (expand-file-name "a b'c" base))
           (script (expand-file-name "claude manager 'hook" weird)))
      (make-directory weird t)
      (set-file-modes weird #o700)
      (copy-file claude-manager-hook-test-script script)
      (set-file-modes script #o755)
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
                       (json (claude-manager-hooks-settings-json
                              claude-manager-hook-test-id socket))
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
