;;; claude-manager-hook-script-test.el --- Tests for bin/claude-manager-hook  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T64-T76: the real script, run against a raw listener on a Unix socket that
;; records what it receives (`claude-manager-hook-test-with-recorder').  The
;; script is called as
;;   claude-manager-hook EMACS-ID SOCKET JQ TIMEOUT NC
;; and sends one line  {"v":1,"op":"event","emacs_id":ID,"event":{...}}  \n
;; with the real jq, timeout and nc.  The helpers are in
;; claude-manager-hook-script-test-helper.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-hook-script-test-helper)
(require 'claude-manager-events)
(require 'claude-manager-hooks)
(require 'claude-manager-remote nil t)

(defconst claude-manager-hook-script-test--uuid-session
  "11111111-2222-4333-8444-555555555555"
  "A valid session id for payloads built in these tests.")

(defun claude-manager-hook-script-test--payload (event &rest extra)
  "Return a hook payload JSON string for EVENT with a UUID session id and EXTRA pairs."
  (json-serialize
   `((hook_event_name . ,event)
     (session_id . ,claude-manager-hook-script-test--uuid-session)
     ,@(cl-loop for (k v) on extra by #'cddr collect (cons k v)))))

(defun claude-manager-hook-script-test--event (line)
  "Return the `event' member of the recorded LINE as an alist."
  (alist-get 'event (claude-manager-hook-test-line-json line)))

(defun claude-manager-hook-script-test--deliver-one (socket)
  "Run the script with the stop fixture towards SOCKET and wait for one recorded line.
Used as the control that a silent no-delivery case could deliver."
  (claude-manager-hook-test-should-be-silent
   (claude-manager-hook-test-run-script
    claude-manager-hook-test-id socket (claude-manager-test-fixture "stop")))
  (should (claude-manager-hook-test-wait-lines 1))
  (should (= 1 (length claude-manager-hook-test-lines)))
  (should (claude-manager-events-decode
           (claude-manager-hook-test-line-text
            (car claude-manager-hook-test-lines)))))

(defun claude-manager-hook-script-test--link-path-dir (excluded)
  "Make a directory with a link to every program on PATH except those in EXCLUDED."
  (let ((dir (make-temp-file (expand-file-name "path-" claude-manager-test-root) t)))
    (dolist (d (parse-colon-path (getenv "PATH")))
      (when (file-directory-p d)
        (dolist (f (directory-files d nil "\\`[^.]"))
          (unless (or (member f excluded)
                      (file-exists-p (expand-file-name f dir)))
            (ignore-errors
              (make-symbolic-link (expand-file-name f d)
                                  (expand-file-name f dir)))))))
    (dolist (f excluded)
      (should-not (file-exists-p (expand-file-name f dir))))
    dir))

(defun claude-manager-hook-script-test--run-with-path (path id socket stdin programs)
  "Run the script with PATH as the whole PATH."
  (let ((process-environment
         (cl-remove-if (lambda (e) (string-prefix-p "PATH=" e))
                       process-environment)))
    (claude-manager-hook-test-run-script
     id socket stdin (list (concat "PATH=" path)) programs)))

;;; T64

(ert-deftest claude-manager-hook-script-sends-one-v1-event-line-for-every-fixture ()
  "T64: each real payload becomes one newline-terminated v1 line the channel decoder accepts."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((names (directory-files claude-manager-test-fixtures-dir nil "\\.json\\'"))
            (n 0))
        (should (>= (length names) 10))
        (dolist (name names)
          (ert-info (name)
            (let* ((raw (claude-manager-hook-test-read-fixture-bytes name))
                   (res (claude-manager-hook-test-run-script
                         claude-manager-hook-test-id socket raw)))
              (claude-manager-hook-test-should-be-silent res)
              (setq n (1+ n))
              (should (= n (length (claude-manager-hook-test-wait-lines n))))
              (claude-manager-test-settle 0.05)
              (should (= n (length claude-manager-hook-test-lines)))
              (let* ((line (car (last claude-manager-hook-test-lines)))
                     (text (claude-manager-hook-test-line-text line))
                     (msg (claude-manager-hook-test-line-json line)))
                (should (string-suffix-p "\n" text))
                (should (= 1 (cl-count ?\n text)))
                (should (equal '(emacs_id event op v)
                               (sort (mapcar #'car msg)
                                     (lambda (a b) (string< (symbol-name a)
                                                            (symbol-name b))))))
                (should (equal 1 (alist-get 'v msg)))
                (should (equal "event" (alist-get 'op msg)))
                (should (equal claude-manager-hook-test-id (alist-get 'emacs_id msg)))
                (should (equal (claude-manager-hook-test-slim
                                (decode-coding-string raw 'utf-8))
                               (sort (cl-remove-if (lambda (kv) (eq (cdr kv) :null))
                                                   (copy-sequence (alist-get 'event msg)))
                                     (lambda (a b) (string< (symbol-name (car a))
                                                            (symbol-name (car b)))))))
                (let ((decoded (claude-manager-events-decode text))
                      (registered (member (alist-get 'hook_event_name
                                                     (alist-get 'event msg))
                                          claude-manager-hooks--events)))
                  (if (not registered)
                      (should-not decoded)
                    (should decoded)
                    (should (eq 'event (plist-get decoded :op)))
                    (should (equal claude-manager-hook-test-id
                                   (plist-get decoded :emacs-id)))))))))))))

;;; Context window size

(defun claude-manager-hook-script-test--send (socket payload)
  "Run the script with PAYLOAD towards SOCKET; return the one new recorded line."
  (let ((n (1+ (length claude-manager-hook-test-lines))))
    (claude-manager-hook-test-should-be-silent
     (claude-manager-hook-test-run-script
      claude-manager-hook-test-id socket payload))
    (should (= n (length (claude-manager-hook-test-wait-lines n))))
    (car (last claude-manager-hook-test-lines))))

(defun claude-manager-hook-script-test--stop-with-window (window-json)
  "A Stop payload whose `context_window' is the JSON text WINDOW-JSON."
  (format "{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"context_window\":%s}"
          claude-manager-hook-script-test--uuid-session window-json))

(defun claude-manager-hook-script-test--sends-no-size (socket window-json)
  "Check that a Stop with WINDOW-JSON arrives at SOCKET, without a size."
  (let* ((line (claude-manager-hook-script-test--send
                socket
                (claude-manager-hook-script-test--stop-with-window window-json)))
         (ev (claude-manager-hook-script-test--event line))
         (decoded (claude-manager-events-decode
                   (claude-manager-hook-test-line-text line))))
    (should (equal "Stop" (alist-get 'hook_event_name ev)))
    (should-not (assq 'context_window_size ev))
    (should-not (assq 'context_window ev))
    (should decoded)
    (should-not (plist-get (plist-get decoded :event) :context-window-size))))

(defun claude-manager-hook-script-test--sends-the-fixture-size (socket)
  "Control: the stop fixture does send its window size to SOCKET."
  (should (eql 1000000
               (alist-get 'context_window_size
                          (claude-manager-hook-script-test--event
                           (claude-manager-hook-script-test--send
                            socket (claude-manager-test-fixture "stop")))))))

(ert-deftest claude-manager-hook-script-forwards-the-window-size-flat ()
  "C1: a captured event with a window sends its size flat and no window object."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (dolist (name '("stop" "permission-request" "pre-tool-use" "post-tool-use"
                      "interrupt-stop" "interrupt-permission-denied"))
        (ert-info (name)
          (let ((ev (claude-manager-hook-script-test--event
                     (claude-manager-hook-script-test--send
                      socket (claude-manager-test-fixture name)))))
            (should (eql 1000000 (alist-get 'context_window_size ev)))
            (should-not (assq 'context_window ev))))))))

(ert-deftest claude-manager-hook-script-omits-a-window-size-that-is-not-a-number ()
  "C2: a size that is not a number is left out and the event still goes out."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--sends-the-fixture-size socket)
      (dolist (size '("\"1000000\"" "true" "null" "[1]" "{}"))
        (ert-info (size)
          (claude-manager-hook-script-test--sends-no-size
           socket (format "{\"context_window_size\":%s}" size)))))))

(ert-deftest claude-manager-hook-script-still-sends-the-event-when-the-window-is-not-an-object ()
  "C3: a `context_window' of another type, or an empty one, does not lose the event."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--sends-the-fixture-size socket)
      (dolist (window '("\"x\"" "[1]" "5" "null" "false" "{}"))
        (ert-info (window)
          (claude-manager-hook-script-test--sends-no-size socket window))))))

(ert-deftest claude-manager-hook-script-an-absurd-window-size-does-not-lose-the-event ()
  "C4: a size too large for a float still gives a line Emacs can decode."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--sends-the-fixture-size socket)
      (let ((decoded (claude-manager-events-decode
                      (claude-manager-hook-test-line-text
                       (claude-manager-hook-script-test--send
                        socket
                        (claude-manager-hook-script-test--stop-with-window
                         "{\"context_window_size\":1e400}"))))))
        (should decoded)
        (should (equal "Stop" (plist-get (plist-get decoded :event) :name)))
        (should-not (plist-get (plist-get decoded :event)
                               :context-window-size))))))

(ert-deftest claude-manager-hook-script-generated-remote-command-forwards-the-window-size ()
  "C5: the hook command generated for remote sessions sends the window size."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((programs (claude-manager-hook-test-programs))
             (settings (claude-manager-remote--settings
                        claude-manager-hook-test-id socket
                        (list :jq (nth 0 programs)
                              :timeout (nth 1 programs)
                              :nc (nth 2 programs))))
             (obj (json-parse-string settings :object-type 'alist))
             (stop (aref (alist-get 'Stop (alist-get 'hooks obj)) 0))
             (cmd (alist-get 'command (aref (alist-get 'hooks stop) 0))))
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-test-run
          "sh" (list "-c" cmd) (claude-manager-test-fixture "stop")))
        (should (claude-manager-hook-test-wait-lines 1))
        (should (eql 1000000
                     (alist-get 'context_window_size
                                (claude-manager-hook-script-test--event
                                 (car claude-manager-hook-test-lines)))))))))

;;; T65

(ert-deftest claude-manager-hook-script-forwards-tool-name-and-agent-id-and-omits-nulls ()
  "T65: tool_name and agent_id travel when present and are absent when missing or null."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (cl-flet ((send (payload n)
                  (claude-manager-hook-test-should-be-silent
                   (claude-manager-hook-test-run-script
                    claude-manager-hook-test-id socket payload))
                  (should (= n (length (claude-manager-hook-test-wait-lines n))))
                  (claude-manager-hook-script-test--event
                   (car (last claude-manager-hook-test-lines)))))
        (let ((ev (send (claude-manager-test-fixture "pre-tool-use") 1)))
          (should (equal "Bash" (alist-get 'tool_name ev))))
        (let ((ev (send (claude-manager-test-fixture "subagent-start") 2)))
          (should (equal "SubagentStart" (alist-get 'hook_event_name ev)))
          (should (equal "a11a0398535380b2f" (alist-get 'agent_id ev))))
        (let ((ev (send (claude-manager-test-fixture "subagent-stop") 3)))
          (should (equal "SubagentStop" (alist-get 'hook_event_name ev)))
          (should (equal "a11a0398535380b2f" (alist-get 'agent_id ev))))
        (let ((ev (send (claude-manager-hook-script-test--payload "Stop") 4)))
          (should (equal "Stop" (alist-get 'hook_event_name ev)))
          (should-not (assq 'tool_name ev))
          (should-not (assq 'agent_id ev)))
        (let ((ev (send (format "{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\",\"tool_name\":null,\"agent_id\":null,\"reason\":null}"
                                claude-manager-hook-script-test--uuid-session)
                        5)))
          (should (equal "Stop" (alist-get 'hook_event_name ev)))
          (should-not (assq 'tool_name ev))
          (should-not (assq 'agent_id ev))
          (should-not (assq 'reason ev)))))))

;;; T66

(ert-deftest claude-manager-hook-script-hostile-field-values-arrive-verbatim-on-one-line-and-nothing-runs ()
  "T66: quotes, backslashes, newlines, $(...), backticks, Lisp and non-ASCII stay data on one line."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((victim (expand-file-name "X" claude-manager-test-root))
             (nasty (concat "a\"b\\c)d\n$(touch " victim ")`touch " victim "`"
                            "(setq claude-manager-test-pwned t) -eval (kill-emacs) "
                            "ñandú 日本語 ✓"))
             (payload (json-serialize
                       `((hook_event_name . "Notification")
                         (session_id . ,nasty)
                         (notification_type . ,nasty)
                         (reason . ,nasty)
                         (transcript_path . ,nasty))))
             (default-directory claude-manager-test-root))
        (makunbound 'claude-manager-test-pwned)
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-test-run-script
          claude-manager-hook-test-id socket payload))
        (should (claude-manager-hook-test-wait-lines 1))
        (claude-manager-test-settle 0.2)
        (should (= 1 (length claude-manager-hook-test-lines)))
        (let* ((line (car claude-manager-hook-test-lines))
               (text (claude-manager-hook-test-line-text line))
               (ev (claude-manager-hook-script-test--event line)))
          (should (= 1 (cl-count ?\n text)))
          (should (string-suffix-p "\n" text))
          (dolist (k '(session_id notification_type reason transcript_path))
            (should (equal nasty (alist-get k ev)))))
        (should-not (file-exists-p victim))
        (should-not (boundp 'claude-manager-test-pwned))))))

;;; T67

(ert-deftest claude-manager-hook-script-huge-payloads-are-slimmed-to-a-line-under-the-limit ()
  "T67: a 1 MiB tool_response and a 512 KiB tool_input give a line of at most 16384 bytes."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((n 0))
        (dolist (case `(("PostToolUse" tool_response ,(make-string (* 1024 1024) ?x))
                        ("PreToolUse" tool_input
                         ((command . ,(make-string (* 512 1024) ?y))))))
          (ert-info ((car case))
            (let ((res (claude-manager-hook-test-run-script
                        claude-manager-hook-test-id socket
                        (claude-manager-hook-script-test--payload
                         (car case)
                         'transcript_path "/t/s-1.jsonl"
                         (nth 1 case) (nth 2 case)))))
              (claude-manager-hook-test-should-be-silent res)
              (setq n (1+ n))
              (should (= n (length (claude-manager-hook-test-wait-lines n))))
              (let* ((line (car (last claude-manager-hook-test-lines)))
                     (ev (claude-manager-hook-script-test--event line)))
                (should (<= (length line) claude-manager-events--max-line))
                (should (equal (car case) (alist-get 'hook_event_name ev)))
                (should (equal claude-manager-hook-script-test--uuid-session
                               (alist-get 'session_id ev)))
                (should (equal "/t/s-1.jsonl" (alist-get 'transcript_path ev)))
                (should-not (assq 'tool_response ev))
                (should-not (assq 'tool_input ev))
                (should (claude-manager-events-decode
                         (claude-manager-hook-test-line-text line)))))))))))

;;; T68

(ert-deftest claude-manager-hook-script-is-silent-and-fast-without-a-socket-or-with-a-stale-socket ()
  "T68: no socket file or one nobody listens on: exit 0, no output, under 1 s, nothing created."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-test-make-socket-dir))
           (none (expand-file-name "none" dir))
           (stale (expand-file-name "stale" dir)))
      (claude-manager-hook-test-should-be-silent
       (claude-manager-hook-test-run-script
        claude-manager-hook-test-id none (claude-manager-test-fixture "stop")))
      (should-not (file-exists-p none))
      (claude-manager-hook-test-stale-socket stale)
      (claude-manager-hook-test-should-be-silent
       (claude-manager-hook-test-run-script
        claude-manager-hook-test-id stale (claude-manager-test-fixture "stop"))))))

;;; T69

(ert-deftest claude-manager-hook-script-returns-fast-while-emacs-is-busy-and-the-event-arrives-later ()
  "T69: Emacs cannot serve during the call; the script returns under 1 s and the event arrives after."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((res (claude-manager-hook-test-run-script
                  claude-manager-hook-test-id socket
                  (claude-manager-test-fixture "stop"))))
        (claude-manager-hook-test-should-be-silent res)
        (should (null claude-manager-hook-test-lines))
        (should (claude-manager-hook-test-wait-lines 1))
        (claude-manager-test-settle 0.2)
        (should (= 1 (length claude-manager-hook-test-lines)))
        (let ((decoded (claude-manager-events-decode
                        (claude-manager-hook-test-line-text
                         (car claude-manager-hook-test-lines)))))
          (should decoded)
          (should (equal claude-manager-hook-test-id (plist-get decoded :emacs-id))))))))

;;; The terminal closes as the script exits (hangup)

(ert-deftest claude-manager-hook-script-delivers-the-event-when-the-terminal-closes-as-it-exits ()
  "hangup T1: the hangup of the terminal as the script exits does not lose the event."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      ;; What makes the race certain, all of it needed:
      ;; - the exported function makes every `trap' slow; `bash', because dash
      ;;   drops the BASH_FUNC_trap%% variable;
      ;; - a pty, with the script exec'ed so that it leads the session: its
      ;;   exit hangs up the terminal (a pipe has no hangup);
      ;; - the payload comes from a file, not through the pty.
      (let* ((process-environment
              (cons "BASH_FUNC_trap%%=() { sleep 0.3; builtin trap \"$@\"; }"
                    process-environment))
             (hook (make-process
                    :name "hook" :connection-type 'pty :noquery t :buffer nil
                    :sentinel #'ignore
                    :command (append
                              (list "bash" "-c"
                                    "in=$1; shift; exec \"$@\" <\"$in\"" "bash"
                                    (expand-file-name
                                     "stop.json" claude-manager-test-fixtures-dir)
                                    "bash" claude-manager-hook-test-script
                                    claude-manager-hook-test-id socket)
                              (claude-manager-hook-test-programs)))))
        (should (claude-manager-test-wait-for-process hook 10))
        (should (eql 0 (process-exit-status hook)))
        (claude-manager-hook-test-wait-lines)
        (claude-manager-test-settle 0.2)
        (should (= 1 (length claude-manager-hook-test-lines)))
        (should (equal claude-manager-hook-test-id
                       (alist-get 'emacs_id
                                  (claude-manager-hook-test-line-json
                                   (car claude-manager-hook-test-lines)))))))))

;;; T70

(ert-deftest claude-manager-hook-script-empty-or-non-json-stdin-sends-nothing ()
  "T70: empty or non-JSON stdin: exit 0, silent, nothing sent (a valid payload does, as control)."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--deliver-one socket)
      (dolist (bad '("" "   \n" "not json" "{\"hook_event_name\":"))
        (ert-info (bad)
          (claude-manager-hook-test-should-be-silent
           (claude-manager-hook-test-run-script
            claude-manager-hook-test-id socket bad))))
      (claude-manager-test-settle 0.5)
      (should (= 1 (length claude-manager-hook-test-lines))))))

;;; T71

(ert-deftest claude-manager-hook-script-an-invalid-emacs-id-sends-nothing ()
  "T71: an EMACS-ID that is not a UUID (including injection strings) sends nothing."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--deliver-one socket)
      (dolist (bad '("not-a-uuid" "" "(kill-emacs)" "\"))(kill-emacs"
                    "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab\""
                    "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab\",\"x\":\"y"
                    "0a1b2c3d-4e5f-4a6b-8c7d-0123456789a"
                    "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab "))
        (ert-info (bad)
          (claude-manager-hook-test-should-be-silent
           (claude-manager-hook-test-run-script
            bad socket (claude-manager-test-fixture "stop")))))
      (claude-manager-test-settle 0.5)
      (should (= 1 (length claude-manager-hook-test-lines))))))

;;; T72

(ert-deftest claude-manager-hook-script-a-missing-or-unusable-program-ends-silently ()
  "T72: jq, timeout or nc nonexistent, not executable or a directory: silent, nothing sent, no PATH fallback.
The PATH holds the real programs, which would deliver if the script looked them up."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((real (claude-manager-hook-test-programs))
             (plain (expand-file-name "not-executable" claude-manager-test-root))
             (dir (expand-file-name "a-directory" claude-manager-test-root)))
        (with-temp-file plain (insert "#!/bin/sh\nexit 0\n"))
        (set-file-modes plain #o644)
        (make-directory dir)
        (claude-manager-hook-script-test--deliver-one socket)
        (dotimes (pos 3)
          (dolist (bad (list (expand-file-name "no-such-program" claude-manager-test-root)
                             plain dir ""))
            (ert-info ((format "position %d, %S" pos (file-name-nondirectory bad)))
              (let ((programs (copy-sequence real)))
                (setf (nth pos programs) bad)
                (claude-manager-hook-test-should-be-silent
                 (claude-manager-hook-test-run-script
                  claude-manager-hook-test-id socket
                  (claude-manager-test-fixture "stop") nil programs))))))
        (claude-manager-test-settle 0.5)
        (should (= 1 (length claude-manager-hook-test-lines)))))))

;;; T73

(ert-deftest claude-manager-hook-script-fewer-than-five-arguments-or-an-old-invocation-sends-nothing ()
  "T73: the two-argument form, the --nc form, the six-argument emacsclient form and extra arguments send nothing."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((id claude-manager-hook-test-id)
             (jq (executable-find "jq"))
             (timeout (executable-find "timeout"))
             (nc (executable-find "nc"))
             (b64 (or (executable-find "base64") "/nonexistent/base64"))
             (emacsclient (or (executable-find "emacsclient") "/nonexistent/emacsclient"))
             (forms `(()
                      (,id)
                      (,id ,socket)
                      (,id ,socket ,jq)
                      (,id ,socket ,jq ,timeout)
                      (,id ,socket "--nc" ,jq ,b64 ,timeout ,nc)
                      (,id ,socket ,jq ,emacsclient ,b64 ,timeout)
                      (,id ,socket ,jq ,timeout ,nc "extra"))))
        (claude-manager-hook-script-test--deliver-one socket)
        (dolist (args forms)
          (ert-info ((format "%S" args))
            (claude-manager-hook-test-should-be-silent
             (claude-manager-hook-test-run
              claude-manager-hook-test-script args
              (claude-manager-test-fixture "stop")))))
        (claude-manager-test-settle 0.6)
        (should (= 1 (length claude-manager-hook-test-lines)))))))

;;; T74

(ert-deftest claude-manager-hook-script-uses-exactly-the-given-programs ()
  "T74: decoy jq, timeout and nc first on PATH are never run; the given ones deliver."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((marker (expand-file-name "decoy-ran" claude-manager-test-root))
             (decoys (make-temp-file
                      (expand-file-name "decoys-" claude-manager-test-root) t)))
        (dolist (n '("jq" "timeout" "nc"))
          (let ((f (expand-file-name n decoys)))
            (with-temp-file f
              (insert (format "#!/bin/sh\n: > %s\nexit 1\n"
                              (shell-quote-argument marker))))
            (set-file-modes f #o755)))
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-script-test--run-with-path
          (concat decoys ":" (getenv "PATH"))
          claude-manager-hook-test-id socket
          (claude-manager-test-fixture "stop")
          (claude-manager-hook-test-programs)))
        (should (claude-manager-hook-test-wait-lines 1))
        (claude-manager-test-settle 0.2)
        (should (= 1 (length claude-manager-hook-test-lines)))
        (should (equal claude-manager-hook-test-id
                       (alist-get 'emacs_id
                                  (claude-manager-hook-test-line-json
                                   (car claude-manager-hook-test-lines)))))
        (should-not (file-exists-p marker))))))

;;; T75

(defun claude-manager-hook-script-test--nc-processes-p (socket)
  "Non-nil if some process still has `-U SOCKET' in its command line."
  (eql 0 (call-process "pgrep" nil nil nil "-f" "--" (concat "-U " socket))))

(ert-deftest claude-manager-hook-script-leaves-no-nc-process-behind ()
  "T75: once the event is delivered no nc or timeout for the socket remains."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--deliver-one socket)
      (should (claude-manager-test-wait-until
               (lambda () (not (claude-manager-hook-script-test--nc-processes-p socket)))
               5))
      (should (= 1 (length claude-manager-hook-test-lines))))))

;;; T76

(ert-deftest claude-manager-hook-script-needs-neither-emacsclient-nor-base64 ()
  "T76: with no emacsclient and no base64 on PATH the event is still delivered."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((path (claude-manager-hook-script-test--link-path-dir
                   '("emacsclient" "base64"))))
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-script-test--run-with-path
          path claude-manager-hook-test-id socket
          (claude-manager-test-fixture "stop")
          (claude-manager-hook-test-programs)))
        (should (claude-manager-hook-test-wait-lines 1))
        (claude-manager-test-settle 0.2)
        (should (= 1 (length claude-manager-hook-test-lines)))
        (should (claude-manager-events-decode
                 (claude-manager-hook-test-line-text
                  (car claude-manager-hook-test-lines))))))))

;;; Events of background sessions (ignore-background-copy-events)

(ert-deftest claude-manager-hook-script-sends-nothing-from-a-fork ()
  "background-copy T1, agent-view T3: with the state.json of a fork, nothing is sent.
Also when the path of the job directory has spaces, and when the fork has the
measured shape: template \"bg\" and `interactiveLineage' true."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--deliver-one socket)
      (cl-loop
       for (label state)
       in `(("fork" ,claude-manager-hook-test-fork-state)
            ("fork of a returned session"
             ,(concat (substring claude-manager-hook-test-returned-state 0 -1)
                      ",\"forkParentSessionId\":"
                      "\"11111111-2222-4333-8444-555555555555\"}")))
       for i from 0
       do
       (dolist (name (list (format "jobs/abc%d" i) (format "my jobs/a b%d" i)))
         (ert-info ((format "%s in %s" label name))
           (let ((dir (claude-manager-hook-test-job-dir name state)))
             (claude-manager-hook-test-should-be-silent
              (claude-manager-hook-test-run-script
               claude-manager-hook-test-id socket
               (claude-manager-test-fixture "stop")
               (list (concat "CLAUDE_JOB_DIR=" dir))))))))
      (claude-manager-test-settle 0.5)
      (should (= 1 (length claude-manager-hook-test-lines))))))

(ert-deftest claude-manager-hook-script-delivers-the-event-when-claude-job-dir-is-empty ()
  "background-copy T2: an empty CLAUDE_JOB_DIR is not a background copy; the event arrives."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((payload (claude-manager-test-fixture "stop")))
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-test-run-script
          claude-manager-hook-test-id socket payload '("CLAUDE_JOB_DIR=")))
        (should (claude-manager-hook-test-wait-lines 1))
        (claude-manager-test-settle 0.2)
        (should (= 1 (length claude-manager-hook-test-lines)))
        (let ((line (car claude-manager-hook-test-lines)))
          (should (equal claude-manager-hook-test-id
                         (alist-get 'emacs_id
                                    (claude-manager-hook-test-line-json line))))
          (should (equal (alist-get 'session_id
                                    (json-parse-string payload :object-type 'alist))
                         (alist-get 'session_id
                                    (claude-manager-hook-script-test--event
                                     line)))))))))

(ert-deftest claude-manager-the-generated-remote-hook-command-sends-nothing-from-a-fork ()
  "background-copy T3, agent-view T4: the remote form skips forks and agents.
It delivers unless CLAUDE_JOB_DIR is that of a fork or of an agent launched
from the agent view."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((programs (claude-manager-hook-test-programs))
             (settings (claude-manager-remote--settings
                        claude-manager-hook-test-id socket
                        (list :jq (nth 0 programs)
                              :timeout (nth 1 programs)
                              :nc (nth 2 programs))))
             (obj (json-parse-string settings :object-type 'alist))
             (stop (aref (alist-get 'Stop (alist-get 'hooks obj)) 0))
             (cmd (alist-get 'command (aref (alist-get 'hooks stop) 0)))
             (no-fork (claude-manager-hook-test-job-dir
                       "jobs/bg" claude-manager-hook-test-job-state))
             (fork (claude-manager-hook-test-job-dir
                    "jobs/fork" claude-manager-hook-test-fork-state))
             (returned (claude-manager-hook-test-job-dir
                        "jobs/returned" claude-manager-hook-test-returned-state))
             (agent (claude-manager-hook-test-job-dir
                     "jobs/agent" claude-manager-hook-test-agent-state)))
        (cl-flet ((run (env)
                    (claude-manager-hook-test-should-be-silent
                     (claude-manager-hook-test-run
                      "sh" (list "-c" cmd)
                      (claude-manager-test-fixture "stop") env))))
          (ert-info ("unset")
            (run nil)
            (should (= 1 (length (claude-manager-hook-test-wait-lines 1)))))
          (ert-info ("empty")
            (run '("CLAUDE_JOB_DIR="))
            (should (= 2 (length (claude-manager-hook-test-wait-lines 2)))))
          (ert-info ("not a fork")
            (run (list (concat "CLAUDE_JOB_DIR=" no-fork)))
            (should (= 3 (length (claude-manager-hook-test-wait-lines 3)))))
          (ert-info ("fork")
            (run (list (concat "CLAUDE_JOB_DIR=" fork)))
            (claude-manager-test-settle 0.5)
            (should (= 3 (length claude-manager-hook-test-lines))))
          (ert-info ("returned session")
            (run (list (concat "CLAUDE_JOB_DIR=" returned)))
            (should (= 4 (length (claude-manager-hook-test-wait-lines 4)))))
          (ert-info ("agent")
            (run (list (concat "CLAUDE_JOB_DIR=" agent)))
            (claude-manager-test-settle 0.5)
            (should (= 4 (length claude-manager-hook-test-lines)))))))))

(defun claude-manager-hook-script-test--each-job-dir-delivers (socket cases)
  "Check that each of CASES delivers exactly one line to SOCKET.
CASES is a list of (LABEL . DIR); DIR is the CLAUDE_JOB_DIR of a run of the script."
  (let ((n 0))
    (pcase-dolist (`(,label . ,dir) cases)
      (ert-info (label)
        (claude-manager-hook-test-should-be-silent
         (claude-manager-hook-test-run-script
          claude-manager-hook-test-id socket
          (claude-manager-test-fixture "stop")
          (list (concat "CLAUDE_JOB_DIR=" dir))))
        (setq n (1+ n))
        (should (= n (length (claude-manager-hook-test-wait-lines n))))
        (claude-manager-test-settle 0.2)
        (should (= n (length claude-manager-hook-test-lines)))
        (should (equal claude-manager-hook-test-id
                       (alist-get 'emacs_id
                                  (claude-manager-hook-test-line-json
                                   (car (last claude-manager-hook-test-lines))))))))))

(ert-deftest claude-manager-hook-script-delivers-the-event-when-the-job-state-names-no-fork-parent ()
  "background-copy T8: a state.json without a non-empty string `forkParentSessionId' is no fork."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((with-parent
             (lambda (value)
               (concat (substring claude-manager-hook-test-job-state 0 -1)
                       ",\"forkParentSessionId\":" value "}"))))
        (claude-manager-hook-script-test--each-job-dir-delivers
         socket
         (cl-loop
          for (label state)
          in `(("no key" ,claude-manager-hook-test-job-state)
               ("null" ,(funcall with-parent "null"))
               ("empty string" ,(funcall with-parent "\"\""))
               ("number" ,(funcall with-parent "7")))
          for i from 0
          collect (cons label (claude-manager-hook-test-job-dir
                               (format "jobs/%d" i) state))))))))

(ert-deftest claude-manager-hook-script-delivers-the-event-when-the-job-state-cannot-be-read ()
  "background-copy T8: with no state.json object to read, the event is sent."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--each-job-dir-delivers
       socket
       (cons
        (cons "no such directory"
              (expand-file-name "no-such-job" claude-manager-test-root))
        (cl-loop
         for (label state)
         in '(("no state.json" nil)
              ("empty file" "")
              ("invalid JSON" "{\"forkParentSessionId\":\"abc\"")
              ("array" "[{\"forkParentSessionId\":\"abc\"}]")
              ("null" "null")
              ("string" "\"forkParentSessionId\""))
         for i from 0
         collect (cons label (claude-manager-hook-test-job-dir
                              (format "jobs/%d" i) state))))))))

;;; Events of agents launched from the agent view (ignore-agent-view-events)

(ert-deftest claude-manager-hook-script-sends-nothing-from-an-agent ()
  "agent-view T1: a template other than \"bg\" without `interactiveLineage' true is silent."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--deliver-one socket)
      (cl-loop
       for (label state)
       in `(("claude without interactiveLineage"
             ,claude-manager-hook-test-agent-state)
            ("claude with interactiveLineage false"
             ,(concat (substring claude-manager-hook-test-agent-state 0 -1)
                      ",\"interactiveLineage\":false}"))
            ("another template name" "{\"template\":\"Explore\"}"))
       for i from 0
       do
       (ert-info (label)
         (claude-manager-hook-test-should-be-silent
          (claude-manager-hook-test-run-script
           claude-manager-hook-test-id socket
           (claude-manager-test-fixture "stop")
           (list (concat "CLAUDE_JOB_DIR="
                         (claude-manager-hook-test-job-dir
                          (format "jobs/%d" i) state)))))))
      (claude-manager-test-settle 0.5)
      (should (= 1 (length claude-manager-hook-test-lines))))))

(ert-deftest claude-manager-hook-script-delivers-the-event-unless-both-signals-name-an-agent ()
  "agent-view T2: with a single signal, or a doubtful state, the event is sent."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (claude-manager-hook-script-test--each-job-dir-delivers
       socket
       (cl-loop
        for (label state)
        in `(("bg with interactiveLineage true"
              ,claude-manager-hook-test-returned-state)
             ("claude with interactiveLineage true"
              ,(concat (substring claude-manager-hook-test-agent-state 0 -1)
                       ",\"interactiveLineage\":true}"))
             ("no template key" "{\"daemonShort\":\"22222222\"}")
             ("template null" "{\"template\":null}")
             ("template empty string" "{\"template\":\"\"}")
             ("template number" "{\"template\":7}")
             ("array" "[{\"template\":\"claude\"}]"))
        for i from 0
        collect (cons label (claude-manager-hook-test-job-dir
                             (format "jobs/%d" i) state)))))))

;;; Pending background work (show-pending-background-work)

(defun claude-manager-hook-script-test--stop-with-tasks (tasks-json)
  "A Stop payload whose `background_tasks' is the JSON text TASKS-JSON.
With nil the payload has no `background_tasks'."
  (format "{\"hook_event_name\":\"Stop\",\"session_id\":\"%s\"%s}"
          claude-manager-hook-script-test--uuid-session
          (if tasks-json (concat ",\"background_tasks\":" tasks-json) "")))

(defun claude-manager-hook-script-test--counts (line)
  "Return the list (PENDING-AGENTS PENDING-TASKS) of the recorded LINE."
  (let ((ev (claude-manager-hook-script-test--event line)))
    (list (alist-get 'pending_agents ev) (alist-get 'pending_tasks ev))))

(defun claude-manager-hook-script-test--should-carry-no-texts (line fixture)
  "Check that LINE has neither the list of FIXTURE nor any text of its tasks."
  (let ((text (claude-manager-hook-test-line-text line))
        (tasks (alist-get 'background_tasks
                          (json-parse-string
                           (claude-manager-test-fixture fixture)
                           :object-type 'alist))))
    (should-not (string-search "background_tasks" text))
    (seq-doseq (task tasks)
      (dolist (key '(description command))
        (when-let* ((value (alist-get key task)))
          (should-not (string-search value text)))))))

(ert-deftest claude-manager-hook-script-sends-the-pending-work-as-two-numbers-without-texts ()
  "B1: the captured Stops give the counts, and no text of a task leaves."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (dolist (case '(("stop" (0 0))
                      ("stop-with-shell" (0 1))
                      ("stop-with-subagent" (1 0))))
        (pcase-let ((`(,name ,counts) case))
          (ert-info (name)
            (let ((line (claude-manager-hook-script-test--send
                         socket (claude-manager-test-fixture name))))
              (should (equal counts
                             (claude-manager-hook-script-test--counts line)))
              (claude-manager-hook-script-test--should-carry-no-texts
               line name))))))))

(ert-deftest claude-manager-hook-script-counts-subagents-and-workflows-apart-from-other-tasks ()
  "B2: every other type, a new one or a missing one, counts as a task."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let ((tasks (concat
                    "[{\"type\":\"subagent\"},{\"type\":\"workflow\"},"
                    "{\"type\":\"shell\"},{\"type\":\"monitor\"},"
                    "{\"type\":\"teammate\"},{\"type\":\"cloud session\"},"
                    "{\"type\":\"MCP task\"},{\"type\":\"invented\"},"
                    "{\"id\":\"x\"}]")))
        (should (equal '(2 7)
                       (claude-manager-hook-script-test--counts
                        (claude-manager-hook-script-test--send
                         socket
                         (claude-manager-hook-script-test--stop-with-tasks
                          tasks)))))))))

(ert-deftest claude-manager-hook-script-sends-no-numbers-when-the-background-tasks-are-not-a-list ()
  "B3: the event still arrives and decodes, with neither number."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      ;; Control: a list, even empty, does send both numbers.
      (should (equal '(0 0)
                     (claude-manager-hook-script-test--counts
                      (claude-manager-hook-script-test--send
                       socket
                       (claude-manager-hook-script-test--stop-with-tasks "[]")))))
      (dolist (tasks '(nil "\"x\"" "5" "true" "false" "null" "{}"))
        (ert-info ((format "background_tasks %s" (or tasks "absent")))
          (let* ((line (claude-manager-hook-script-test--send
                        socket
                        (claude-manager-hook-script-test--stop-with-tasks tasks)))
                 (ev (claude-manager-hook-script-test--event line))
                 (decoded (claude-manager-events-decode
                           (claude-manager-hook-test-line-text line))))
            (should (equal "Stop" (alist-get 'hook_event_name ev)))
            (should-not (assq 'pending_agents ev))
            (should-not (assq 'pending_tasks ev))
            (should-not (assq 'background_tasks ev))
            (should decoded)
            (should-not (plist-get (plist-get decoded :event) :pending-agents))
            (should-not (plist-get (plist-get decoded :event)
                                   :pending-tasks))))))))

(ert-deftest claude-manager-hook-script-counts-an-odd-element-of-the-background-tasks-as-a-task ()
  "B4: elements that are not objects do not lose the event."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (should (equal '(0 3)
                     (claude-manager-hook-script-test--counts
                      (claude-manager-hook-script-test--send
                       socket
                       (claude-manager-hook-script-test--stop-with-tasks
                        "[1,\"x\",null]"))))))))

(ert-deftest claude-manager-hook-script-a-long-list-of-background-tasks-gives-a-short-line ()
  "B5: 500 commands of 1 KB each."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((task (format "{\"type\":\"shell\",\"command\":\"%s\"}"
                           (make-string 1024 ?x)))
             (line (claude-manager-hook-script-test--send
                    socket
                    (claude-manager-hook-script-test--stop-with-tasks
                     (concat "[" (string-join (make-list 500 task) ",") "]")))))
        (should (<= (length line) claude-manager-events--max-line))
        (should (equal '(0 500)
                       (claude-manager-hook-script-test--counts line)))))))

(ert-deftest claude-manager-hook-script-generated-remote-command-sends-the-pending-work-as-numbers ()
  "B6: the hook command generated for remote sessions gives the same numbers."
  :tags '(:integration)
  (claude-manager-test-with-env
    (claude-manager-hook-test-with-recorder socket
      (let* ((programs (claude-manager-hook-test-programs))
             (settings (claude-manager-remote--settings
                        claude-manager-hook-test-id socket
                        (list :jq (nth 0 programs)
                              :timeout (nth 1 programs)
                              :nc (nth 2 programs))))
             (obj (json-parse-string settings :object-type 'alist))
             (stop (aref (alist-get 'Stop (alist-get 'hooks obj)) 0))
             (cmd (alist-get 'command (aref (alist-get 'hooks stop) 0)))
             (n 0))
        (dolist (case '(("stop-with-shell" (0 1))
                        ("stop-with-subagent" (1 0))))
          (pcase-let ((`(,name ,counts) case))
            (ert-info (name)
              (claude-manager-hook-test-should-be-silent
               (claude-manager-hook-test-run
                "sh" (list "-c" cmd) (claude-manager-test-fixture name)))
              (setq n (1+ n))
              (should (= n (length (claude-manager-hook-test-wait-lines n))))
              (let ((line (car (last claude-manager-hook-test-lines))))
                (should (equal counts
                               (claude-manager-hook-script-test--counts line)))
                (claude-manager-hook-script-test--should-carry-no-texts
                 line name)))))))))

;;; claude-manager-hook-script-test.el ends here
