;;; claude-manager-pipeline-test.el --- End-to-end tests of the manager  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T112-T115.  T113 and T114 run the real terminal backend (eat) on
;; test/bin/claude-pipeline-stub, which replays hook events through the real
;; bin/claude-manager-hook into the private event channel the manager opens in
;; this Emacs (no server.el).  Neither the real `claude' nor any network is
;; ever involved.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'server)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-hook-script-test-helper)
(require 'claude-manager-channel nil t)
(require 'claude-manager-host-eat nil t)
(require 'claude-manager-commands nil t)

(defconst claude-manager-pipeline-test-root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defconst claude-manager-pipeline-test-script
  (expand-file-name "bin/claude-manager-hook" claude-manager-pipeline-test-root))

(defconst claude-manager-pipeline-test-stub
  (expand-file-name "claude-pipeline-stub" claude-manager-test-bin-dir))

(defun claude-manager-pipeline-test--ctl (name)
  "Path of control file NAME of the pipeline stub."
  (expand-file-name (concat "pipe/" name) (getenv "HOME")))

(defun claude-manager-pipeline-test--touch (name)
  (make-directory (file-name-directory (claude-manager-pipeline-test--ctl name)) t)
  (write-region "" nil (claude-manager-pipeline-test--ctl name) nil 'silent))

(defun claude-manager-pipeline-test--exists (name)
  (file-exists-p (claude-manager-pipeline-test--ctl name)))

(defun claude-manager-pipeline-test--files-under (dir)
  "Return the regular files under DIR (sockets and the like are skipped)."
  (cl-remove-if-not (lambda (f) (file-regular-p f))
                    (directory-files-recursively dir "" nil)))

(defun claude-manager-pipeline-test--file-text (file)
  (ignore-errors
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (buffer-string))))

(defun claude-manager-pipeline-test--run-script (id socket fixture &optional claude-id)
  "Run the real hook script for ID and SOCKET with FIXTURE as stdin.
The script gets the five arguments ID SOCKET JQ TIMEOUT NC.  CLAUDE-ID is the
session id of the payload and defaults to ID."
  (let ((in (make-temp-file (expand-file-name "in-" claude-manager-test-root))))
    (with-temp-file in
      (insert (claude-manager-test-fixture fixture (or claude-id id))))
    (apply #'call-process claude-manager-pipeline-test-script in nil nil id socket
           (claude-manager-hook-test-programs))))

;;; T112 global settings stay intact

(ert-deftest claude-manager-full-session-cycle-leaves-the-global-claude-config-untouched ()
  "T112: create, events, rename, kill, resume and forget never touch ~/.claude."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let* ((cdir (expand-file-name ".claude" (getenv "HOME")))
           (settings (expand-file-name "settings.json" cdir)))
      (make-directory cdir t)
      (with-temp-file settings (insert "{\"theme\":\"dark\",\"hooks\":{}}\n"))
      (let ((hash (secure-hash 'sha256 (claude-manager-pipeline-test--file-text settings)))
            (files (sort (directory-files-recursively cdir "" t) #'string<)))
        (claude-manager-startup)
        (let* ((s (claude-manager-core-test-create "proj"))
               (id (claude-manager-session-id s)))
          (claude-manager-core-test-hook s "user-prompt-submit")
          (claude-manager-core-test-hook s "permission-request")
          (claude-manager-core-test-hook s "stop")
          (claude-manager-rename id "mio")
          (claude-manager-kill id)
          (should (claude-manager-core-test-wait-state s 'dead))
          (claude-manager-test-await (claude-manager-resume id))
          (claude-manager-core-test-hook s "user-prompt-submit")
          (claude-manager-kill id)
          (should (claude-manager-core-test-wait-state s 'dead))
          (claude-manager-forget id)
          (claude-manager-core-test-flush))
        (should (equal hash (secure-hash
                             'sha256
                             (claude-manager-pipeline-test--file-text settings))))
        (should (equal files (sort (directory-files-recursively cdir "" t)
                                   #'string<)))))))

;;; T113 the whole pipeline

(defmacro claude-manager-pipeline-test-with (&rest body)
  "Run BODY with the real eat backend pointed at the pipeline stub."
  (declare (indent 0))
  `(claude-manager-core-test-with
     (let ((claude-manager-backend
            (claude-manager-host-eat-create
             :program claude-manager-pipeline-test-stub)))
       (should (file-executable-p claude-manager-pipeline-test-stub))
       (claude-manager-test-kill-terminal-buffers)
       (claude-manager-startup)
       (claude-manager-panel-open)
       (unwind-protect (progn ,@body)
         (claude-manager-test-kill-terminal-buffers)))))

(ert-deftest claude-manager-pipeline-follows-hook-events-from-a-real-claude-process ()
  "T113: working, needs-permission, working, done, each within 1 s of the hook returning."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-pipeline-test--exists "ready")) 10))
      (claude-manager-core-test-flush)
      (should (equal "IDLE" (nth 0 (claude-manager-core-test-row id))))
      (cl-loop
       for (step state label) in '((1 working "WORKING")
                                   (2 needs-permission "PERMISSION")
                                   (3 working "WORKING")
                                   (4 done "DONE"))
       do
       (when (= step 4)
         ;; The terminal window may be the selected one: the Stop
         ;; must not find the buffer in the selected window.
         (set-window-buffer (selected-window) (get-buffer-create "*cm-other*")))
       (claude-manager-pipeline-test--touch (format "go-%d" step))
       (should (claude-manager-test-wait-until
                (lambda () (claude-manager-pipeline-test--exists
                            (format "done-%d" step)))
                10))
       (let ((returned (float-time)))
         (should (claude-manager-test-wait-until
                  (lambda ()
                    (claude-manager-core-test-flush 1)
                    (and (eq state (claude-manager-session-state s))
                         (equal label
                                (nth 0 (claude-manager-core-test-row id)))))
                  1.0))
         (should (< (- (float-time) returned) 1.1))))
      (claude-manager-pipeline-test--touch "exit")
      (should (claude-manager-core-test-wait-state s 'dead 10)))))

;;; T114 hooks only in argv

(ert-deftest claude-manager-hooks-live-only-in-the-argv-of-launched-processes ()
  "T114: --settings carries the hooks; no settings file is written anywhere."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-pipeline-test--exists "ready")) 10))
      (let ((args (mapcar (lambda (l) (decode-coding-string
                                       (base64-decode-string l) 'utf-8))
                          (split-string
                           (claude-manager-pipeline-test--file-text
                            (claude-manager-pipeline-test--ctl "args"))
                           "\n" t))))
        (should (equal (list "--session-id" id
                             "--settings"
                             (claude-manager-hooks-settings-json
                              id (claude-manager-channel-socket)
                              (claude-manager-hooks-programs)))
                       args))
        (should (string-match-p "claude-manager-hook" (nth 3 args))))
      (claude-manager-core-test-flush)
      (should-not (file-exists-p (expand-file-name ".claude" (getenv "HOME"))))
      (dolist (f (claude-manager-pipeline-test--files-under claude-manager-test-root))
        (should-not (string-match-p "settings" (file-name-nondirectory f)))
        (should-not (string-match-p
                     "claude-manager-hook"
                     (or (claude-manager-pipeline-test--file-text f) "")))))))

(ert-deftest claude-manager-event-for-an-unregistered-id-through-the-real-script-is-dropped ()
  "T111: the receiver gets the event from the script and drops it; no row appears."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let ((socket (claude-manager-channel-ensure))
          (received nil)
          (events 0)
          (stranger "11111111-2222-4333-8444-555555555555"))
      (add-hook 'claude-manager-session-event-functions
                (lambda (&rest _) (cl-incf events)))
      (advice-add 'claude-manager-events-receive :around
                  (lambda (orig id event)
                    (push id received)
                    (funcall orig id event))
                  '((name . cm-test-spy)))
      (unwind-protect
          (progn
            (should (= 0 (claude-manager-pipeline-test--run-script
                          stranger socket "user-prompt-submit")))
            (should (claude-manager-test-wait-until (lambda () received) 5))
            (claude-manager-core-test-flush)
            (should (equal (list stranger) received))
            (should-not (claude-manager-sessions))
            (should (= 0 events)))
        (advice-remove 'claude-manager-events-receive 'cm-test-spy)))))

(ert-deftest claude-manager-a-local-pipeline-never-starts-the-emacs-server ()
  "T110: the states follow the events within 1 s and server.el never runs."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let* ((server-process nil)
           (s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-pipeline-test--exists "ready")) 10))
      (claude-manager-pipeline-test--touch "go-1")
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-pipeline-test--exists "done-1")) 10))
      (let ((returned (float-time)))
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (and (eq 'working (claude-manager-session-state s))
                        (equal "WORKING"
                               (nth 0 (claude-manager-core-test-row id)))))
                 1.0))
        (should (< (- (float-time) returned) 1.1)))
      (should-not (and (processp server-process) (process-live-p server-process)))
      (should (file-exists-p (claude-manager-channel-socket)))
      ;; The stub honours `exit' only after its four steps.
      (dolist (step '(2 3 4))
        (claude-manager-pipeline-test--touch (format "go-%d" step))
        (should (claude-manager-test-wait-until
                 (lambda () (claude-manager-pipeline-test--exists
                             (format "done-%d" step)))
                 10)))
      (claude-manager-pipeline-test--touch "exit")
      (should (claude-manager-core-test-wait-state s 'dead 10)))))

;;; Context window from the captured Stop

(ert-deftest claude-manager-pipeline-shows-the-context-against-the-window-of-the-captured-stop ()
  "C20: the captured Stop, through the real script and channel, gives 5% of 1M."
  :tags '(:integration)
  (let ((claude-manager-context-window-default 200000))
    (claude-manager-core-test-with
      (claude-manager-startup)
      (claude-manager-panel-open)
      (let* ((claude-manager-events-visible-function (lambda (_s) nil))
             (s (claude-manager-core-test-create "proj"))
             (id (claude-manager-session-id s))
             (socket (claude-manager-channel-ensure))
             (payload (replace-regexp-in-string
                       "\"transcript_path\": *\"[^\"]*\""
                       (concat "\"transcript_path\": "
                               (json-serialize
                                claude-manager-core-test-usage-transcript))
                       (claude-manager-test-fixture "stop" id)
                       t t)))
        (should (string-search claude-manager-core-test-usage-transcript payload))
        (should (eql 0 (plist-get (claude-manager-hook-test-run-script
                                   id socket payload)
                                  :code)))
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (equal "5%" (nth 6 (claude-manager-core-test-row id))))
                 5))))))

;;; Pending background work (show-pending-background-work)

(ert-deftest claude-manager-pipeline-shows-the-pending-work-of-the-captured-stops ()
  "B29: the captured Stops go through the real script and channel.
A subagent keeps the row WORKING and a command marks it DONE +1."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let ((claude-manager-events-visible-function (lambda (_s) nil))
          (seen nil))
      (add-hook 'claude-manager-session-event-functions
                (lambda (session event)
                  (push (cons (claude-manager-session-id session)
                              (plist-get event :name))
                        seen)))
      (pcase-dolist (`(,dir ,fixture ,label)
                     '(("sub" "stop-with-subagent" "WORKING")
                       ("cmd" "stop-with-shell" "DONE +1")))
        (ert-info (fixture)
          (let* ((s (claude-manager-core-test-create dir))
                 (id (claude-manager-session-id s))
                 (socket (claude-manager-channel-ensure))
                 (send (lambda (name)
                         (should (eql 0 (plist-get
                                         (claude-manager-hook-test-run-script
                                          id socket
                                          (claude-manager-test-fixture name id))
                                         :code))))))
            (funcall send "user-prompt-submit")
            (should (claude-manager-core-test-wait-state s 'working))
            (funcall send fixture)
            (should (claude-manager-test-wait-until
                     (lambda () (member (cons id "Stop") seen))
                     5))
            (claude-manager-core-test-flush 2)
            (should (equal label
                           (substring-no-properties
                            (nth 0 (claude-manager-core-test-row id)))))))))))

;;; T34 terminal buffer name

(ert-deftest claude-manager-local-session-terminal-buffer-is-named-after-its-directory-and-visit-shows-it ()
  "T34: a session in proj has the buffer *claude-manager:proj*, and visiting its row shows it."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (should (buffer-live-p buf))
      (should (equal "*claude-manager:proj*" (buffer-name buf)))
      (claude-manager-core-test-flush 2)
      (with-current-buffer (claude-manager-panel-buffer)
        (goto-char (point-min))
        (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
          (forward-line 1))
        (should (equal id (tabulated-list-get-id)))
        (set-window-buffer (selected-window) (current-buffer))
        (claude-manager-visit))
      (should (eq buf (window-buffer (selected-window)))))))

;;; T115 responsiveness

(ert-deftest claude-manager-emacs-stays-responsive-while-four-sessions-send-events ()
  "T113: with 4 sessions fed by the real script for 3 s, no timer gap reaches 100 ms and all end DONE."
  :tags '(:integration)
  (claude-manager-core-test-with
   (claude-manager-test-with-real-timers
    (claude-manager-startup)
    (claude-manager-panel-open)
    (set-window-buffer (selected-window) (claude-manager-panel-buffer))
    (let* ((sessions (cl-loop for i below 4
                              collect (claude-manager-core-test-create
                                       (format "proj%d" i))))
           (received 0)
           (max-gap 0.0)
           (last nil)
           (fixtures (mapcar (lambda (n)
                               (expand-file-name (concat n ".json")
                                                 claude-manager-test-fixtures-dir))
                             '("user-prompt-submit" "permission-request"
                               "post-tool-use")))
           (programs (claude-manager-hook-test-programs))
           (stop (expand-file-name "stop.json" claude-manager-test-fixtures-dir))
           (loop-script
            (concat "hook=$1; sock=$2; jq=$3; to=$4; nc=$5; "
                    "f0=$6; f1=$7; f2=$8; fs=$9; shift 9; "
                    "end=$(( $(date +%s) + 3 )); i=0; "
                    "while [ \"$(date +%s)\" -lt \"$end\" ]; do "
                    "  for id in \"$@\"; do "
                    "    case $((i % 3)) in 0) f=$f0;; 1) f=$f1;; *) f=$f2;; esac; "
                    "    \"$hook\" \"$id\" \"$sock\" \"$jq\" \"$to\" \"$nc\" < \"$f\"; "
                    "  done; i=$((i+1)); sleep 0.05; "
                    "done; "
                    "for id in \"$@\"; do "
                    "  \"$hook\" \"$id\" \"$sock\" \"$jq\" \"$to\" \"$nc\" < \"$fs\"; "
                    "done")))
      (advice-add 'claude-manager-events-receive :before
                  (lambda (&rest _) (cl-incf received))
                  '((name . cm-test-count)))
      (unwind-protect
          (let* ((proc (make-process
                        :name "cm-event-feeder"
                        :command (append (list "sh" "-c" loop-script "sh"
                                               claude-manager-pipeline-test-script
                                               (claude-manager-channel-socket))
                                         programs
                                         fixtures (list stop)
                                         (mapcar #'claude-manager-session-id sessions))
                        :noquery t))
                 (timer nil))
            (setq last (float-time))
            (setq timer (run-with-timer
                         0.01 0.01
                         (lambda ()
                           (let ((now (float-time)))
                             (setq max-gap (max max-gap (- now last))
                                   last now)))))
            (unwind-protect
                (while (process-live-p proc) (accept-process-output nil 0.01))
              (cancel-timer timer))
            ;; Let the events still queued in the channel land; not measured.
            (should (claude-manager-test-wait-until
                     (lambda ()
                       (claude-manager-core-test-flush 1)
                       (cl-every (lambda (x) (eq 'done (claude-manager-session-state x)))
                                 sessions))
                     5)))
        (advice-remove 'claude-manager-events-receive 'cm-test-count))
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (cl-every (lambda (x)
                             (equal "DONE"
                                    (nth 0 (claude-manager-core-test-row
                                            (claude-manager-session-id x)))))
                           sessions))
               5))
      (message "claude-manager T115: largest 10 ms-timer gap %.1f ms with %d events"
               (* 1000 max-gap) received)
      (should (> received 20))
      (should (< max-gap 0.1))))))

;;; Buffer name follows the title (descriptive-session-names, T27)

(ert-deftest claude-manager-a-real-terminal-title-renames-the-buffer-and-leaves-the-process-running ()
  "T27: the title the program prints becomes the buffer name; the terminal and the hooks still work."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let ((title-file (claude-manager-pipeline-test--ctl "title"))
          (coding-system-for-write 'utf-8-unix))
      (make-directory (file-name-directory title-file) t)
      (write-region "✳ Lentitud del CI en synapse" nil title-file nil 'silent)
      (let* ((s (claude-manager-core-test-create "proj"))
             (id (claude-manager-session-id s))
             (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
        (should (claude-manager-test-wait-until
                 (lambda () (claude-manager-pipeline-test--exists "ready")) 10))
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (equal "Lentitud del CI en synapse"
                          (claude-manager-session-title s)))
                 10))
        (should (equal "*claude-manager:proj* Lentitud del CI en synapse"
                       (buffer-name buf)))
        (should (eq buf (claude-manager-host-buffer (claude-manager-session-handle s))))
        (should (claude-manager-host-live-p (claude-manager-session-handle s)))
        (with-current-buffer buf
          (should (derived-mode-p 'eat-mode))
          (should (process-live-p (get-buffer-process buf))))
        ;; The hooks still reach the manager after the rename.
        (claude-manager-pipeline-test--touch "go-1")
        (should (claude-manager-test-wait-until
                 (lambda () (claude-manager-pipeline-test--exists "done-1")) 10))
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (and (eq 'working (claude-manager-session-state s))
                        (equal "WORKING"
                               (nth 0 (claude-manager-core-test-row id)))))
                 5))
        ;; The stub reaches its exit loop only after steps 2-4.
        (dolist (step '(2 3 4))
          (claude-manager-pipeline-test--touch (format "go-%d" step))
          (should (claude-manager-test-wait-until
                   (lambda () (claude-manager-pipeline-test--exists
                               (format "done-%d" step)))
                   10)))
        (claude-manager-pipeline-test--touch "exit")
        (should (claude-manager-core-test-wait-state s 'dead 10))))))


;;; Background sessions (ignore-background-copy-events)

(ert-deftest claude-manager-events-of-a-local-session-arrive-when-emacs-has-claude-job-dir ()
  "background-copy T6: with a fork's CLAUDE_JOB_DIR in Emacs, a new session reaches the panel."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let ((process-environment
           (cons (concat "CLAUDE_JOB_DIR="
                         (claude-manager-hook-test-job-dir
                          "jobs/fork" claude-manager-hook-test-fork-state))
                 process-environment)))
      (let* ((s (claude-manager-core-test-create "proj")))
        (should (claude-manager-test-wait-until
                 (lambda () (claude-manager-pipeline-test--exists "ready")) 10))
        (cl-flet ((step (n)
                    (claude-manager-pipeline-test--touch (format "go-%d" n))
                    (should (claude-manager-test-wait-until
                             (lambda () (claude-manager-pipeline-test--exists
                                         (format "done-%d" n)))
                             10)))
                  (reaches (state)
                    (claude-manager-test-wait-until
                     (lambda ()
                       (claude-manager-core-test-flush 1)
                       (eq state (claude-manager-session-state s)))
                     5)))
          (step 1)
          (should (reaches 'working))
          (step 2)
          (step 3)
          ;; The Stop must not find the terminal in the selected window.
          (set-window-buffer (selected-window) (get-buffer-create "*cm-other*"))
          (step 4)
          (should (reaches 'done)))
        (claude-manager-pipeline-test--touch "exit")
        (should (claude-manager-core-test-wait-state s 'dead 10))))))

(ert-deftest claude-manager-a-session-back-from-the-agent-view-keeps-updating-its-row ()
  "background-copy T9: hooks run with the job directory of a session that is no fork.
The row goes to working and then done, and the new conversation is stored."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (new "33333333-4444-4555-8666-777777777777")
           (socket (claude-manager-channel-ensure))
           (process-environment
            (cons (concat "CLAUDE_JOB_DIR="
                          (claude-manager-hook-test-job-dir
                           "jobs/bg" claude-manager-hook-test-job-state))
                  process-environment)))
      (cl-loop
       for (fixture state label) in '(("user-prompt-submit" working "WORKING")
                                      ("stop" done "DONE"))
       do
       (ert-info (fixture)
         (should (= 0 (claude-manager-pipeline-test--run-script
                       id socket fixture new)))
         (should (claude-manager-test-wait-until
                  (lambda ()
                    (claude-manager-core-test-flush 1)
                    (and (eq state (claude-manager-session-state s))
                         (equal label (nth 0 (claude-manager-core-test-row id)))))
                  5))))
      (should (equal new (claude-manager-session-claude-session-id s))))))

;;; Agents launched from the agent view (ignore-agent-view-events)

(ert-deftest claude-manager-events-of-an-agent-leave-the-row-of-its-session-unchanged ()
  "agent-view T5: an agent's events change neither state, label nor conversation.
The later events of the session still update the row."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (claude-manager-panel-open)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (agent-id "44444444-5555-4666-8777-888888888888")
           (socket (claude-manager-channel-ensure))
           (session-dir (claude-manager-hook-test-job-dir
                         "jobs/session" claude-manager-hook-test-returned-state))
           (agent-dir (claude-manager-hook-test-job-dir
                       "jobs/agent" claude-manager-hook-test-agent-state)))
      (cl-labels
          ((run (dir fixture claude-id)
             (let ((process-environment
                    (cons (concat "CLAUDE_JOB_DIR=" dir) process-environment)))
               (should (= 0 (claude-manager-pipeline-test--run-script
                             id socket fixture claude-id)))))
           (row ()
             (list (claude-manager-session-state s)
                   (nth 0 (claude-manager-core-test-row id))
                   (claude-manager-session-claude-session-id s)))
           (leaves-row-unchanged (fixture)
             (claude-manager-core-test-flush)
             (let ((before (row)))
               (run agent-dir fixture agent-id)
               ;; The script writes detached: give a wrong event time to arrive.
               (claude-manager-test-settle 0.5)
               (claude-manager-core-test-flush)
               (should (equal before (row)))))
           (session-reaches (fixture state label)
             (run session-dir fixture id)
             (should (claude-manager-test-wait-until
                      (lambda ()
                        (claude-manager-core-test-flush 1)
                        (equal (list state label id) (row)))
                      5))))
        (ert-info ("agent user-prompt-submit")
          (leaves-row-unchanged "user-prompt-submit"))
        (ert-info ("session user-prompt-submit")
          (session-reaches "user-prompt-submit" 'working "WORKING"))
        (ert-info ("agent stop")
          (leaves-row-unchanged "stop"))
        (ert-info ("session stop")
          (session-reaches "stop" 'done "DONE"))))))

;;; A permission that was answered (clear-permission-on-approval)

(ert-deftest claude-manager-pipeline-leaves-permission-when-the-terminal-title-resumes-work ()
  "P37: the titles go through the real terminal; no hook runs until the tool ends."
  :tags '(:integration)
  (claude-manager-pipeline-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (proc (get-buffer-process
                  (claude-manager-host-buffer (claude-manager-session-handle s)))))
      (should (claude-manager-test-wait-until
               (lambda () (claude-manager-pipeline-test--exists "ready")) 10))
      (cl-flet ((step (n)
                  (claude-manager-pipeline-test--touch (format "go-%d" n))
                  (should (claude-manager-test-wait-until
                           (lambda () (claude-manager-pipeline-test--exists
                                       (format "done-%d" n)))
                           10)))
                (title (text)
                  (funcall (process-filter proc) proc (format "\e]0;%s\a" text)))
                (shows (state label)
                  (claude-manager-test-wait-until
                   (lambda ()
                     (claude-manager-core-test-flush 1)
                     (and (eq state (claude-manager-session-state s))
                          (equal label (nth 0 (claude-manager-core-test-row id)))))
                   1.0)))
        (step 1)
        (step 2)
        (should (shows 'needs-permission "PERMISSION"))
        (title "✳ T")
        (should (claude-manager-test-wait-until
                 (lambda ()
                   (claude-manager-core-test-flush 1)
                   (equal "T" (claude-manager-session-title s)))
                 5))
        (should (eq 'needs-permission (claude-manager-session-state s)))
        (title "◐ T")
        (should (shows 'working "WORKING"))
        (should-not (claude-manager-pipeline-test--exists "done-3"))
        (step 3)
        ;; The Stop must not find the terminal in the selected window.
        (set-window-buffer (selected-window) (get-buffer-create "*cm-other*"))
        (step 4))
      (claude-manager-pipeline-test--touch "exit")
      (should (claude-manager-core-test-wait-state s 'dead 10)))))

(provide 'claude-manager-pipeline-test)
;;; claude-manager-pipeline-test.el ends here
