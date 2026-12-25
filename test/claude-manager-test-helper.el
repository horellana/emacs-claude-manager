;;; claude-manager-test-helper.el --- Shared test helpers  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Wire format of the private event channel (design D2), used here only to
;; build test input:
;;
;;   {"v":1,"op":"event","emacs_id":"EMACS-ID","event":{...}}\n
;;
;; The event object keeps only hook_event_name, session_id, notification_type,
;; reason, transcript_path, tool_name and agent_id (nulls dropped), plus a flat
;; context_window_size taken from context_window when it is a number, and the
;; numbers pending_agents and pending_tasks counted from background_tasks when
;; it is a list, as the hook script does.
;; `claude-manager-test-event-line' builds that line,
;; `claude-manager-test-fixture-line' builds it from a fixture and
;; `claude-manager-test-deliver' pushes a line through the receiver.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'json)
(require 'subr-x)

;; Soft requires: a missing production file must fail the tests that use it,
;; not abort loading of the whole suite.
(require 'claude-manager-model nil t)
(require 'claude-manager-host nil t)

(defvar claude-manager-clock-function)

(declare-function claude-manager-hooks-nc-record "claude-manager-hooks"
                  (nc mtime exit output))

(defconst claude-manager-test-dir
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory of the test files.")

(defconst claude-manager-test-bin-dir
  (expand-file-name "bin/" claude-manager-test-dir)
  "Directory holding the `claude' stub and the fake process script.")

(defconst claude-manager-test-fixtures-dir
  (expand-file-name "fixtures/hooks/" claude-manager-test-dir))

(defconst claude-manager-test-real-home (getenv "HOME")
  "The HOME of the user running the suite, captured at load time.")

(defconst claude-manager-test-fixture-session-id
  "00000000-0000-4000-8000-000000000001"
  "Session id used inside the fixture files.")

(defvar claude-manager-test-root nil
  "Temporary root directory of the current test, or nil outside one.")

(defvar claude-manager-test--cleanup-dirs nil)

(defun claude-manager-test-register-cleanup (dir)
  "Have DIR deleted when the enclosing `claude-manager-test-with-env' ends.
Outside one, delete it when Emacs exits."
  (if claude-manager-test-root
      (push dir claude-manager-test--cleanup-dirs)
    (add-hook 'kill-emacs-hook
              (lambda () (ignore-errors (delete-directory dir t)))))
  dir)

(defun claude-manager-test-make-socket-dir ()
  "Return a fresh, short directory under /tmp (Unix socket paths are ~108 bytes)."
  (claude-manager-test-register-cleanup (make-temp-file "/tmp/cm-" t)))

(defmacro claude-manager-test-with-env (&rest body)
  "Run BODY with temporary HOME, XDG and Emacs dirs and the `claude' stub first in PATH."
  (declare (indent 0))
  `(let* ((claude-manager-test--cleanup-dirs nil)
          (claude-manager-test-root (make-temp-file "/tmp/cmt-" t))
          (home (expand-file-name "home" claude-manager-test-root))
          (_mk (dolist (d '("home" "home/.config" "home/.local/share"
                            "home/.cache" "home/.local/state" "home/.emacs.d"))
                 (make-directory (expand-file-name d claude-manager-test-root) t)))
          (bin (directory-file-name claude-manager-test-bin-dir))
          (xdg-runtime (expand-file-name "xdg-run" claude-manager-test-root))
          (_mk-xdg (progn (make-directory xdg-runtime t)
                          (set-file-modes xdg-runtime #o700)))
          (process-environment
           (append (list (concat "HOME=" home)
                         (concat "XDG_RUNTIME_DIR=" xdg-runtime)
                         (concat "XDG_CONFIG_HOME=" home "/.config")
                         (concat "XDG_DATA_HOME=" home "/.local/share")
                         (concat "XDG_CACHE_HOME=" home "/.cache")
                         (concat "XDG_STATE_HOME=" home "/.local/state")
                         ;; A bare name unsets it: transcripts are read from
                         ;; the temporary HOME, never the developer's.
                         "CLAUDE_CONFIG_DIR"
                         ;; Set in a background session: from a fork the hook
                         ;; would drop every event of a test run.
                         "CLAUDE_JOB_DIR"
                         (concat "PATH=" bin ":" (getenv "PATH")))
                   process-environment))
          (exec-path (cons bin exec-path))
          (user-emacs-directory (file-name-as-directory
                                 (expand-file-name ".emacs.d" home)))
          (default-directory (file-name-as-directory home)))
     (ignore _mk _mk-xdg)
     (unwind-protect (progn ,@body)
       (dolist (d (cons claude-manager-test-root
                        claude-manager-test--cleanup-dirs))
         (ignore-errors (delete-directory d t))))))

;;; Background sessions: `claude agents' / `claude stop' stub
;;
;; test/bin/claude-agents-stub keeps its state in $HOME (see its header).  The
;; helpers take that HOME explicitly: the local temp HOME of
;; `claude-manager-test-with-env', or the remote HOME of the fake remote.

(defconst claude-manager-test-agents-stub
  (expand-file-name "claude-agents-stub" claude-manager-test-bin-dir)
  "Absolute path of the `claude agents' / `claude stop' stub.")

(defconst claude-manager-test-agents-fixtures-dir
  (expand-file-name "fixtures/agents/" claude-manager-test-dir))

(defconst claude-manager-test--fixture-claude-id
  "51fa75a2-6b1c-4c0e-9d3a-7f2e8a1b0c55"
  "Conversation id written in the agents fixture files.
`claude-manager-test-agents-install' replaces it by the per-process id.")

(defconst claude-manager-test--fixture-short-id "51fa75a2"
  "Short id written in the agents fixture files.")

(defun claude-manager-test-bg-ids-for (pid)
  "Return (CLAUDE-ID . SHORT-ID) of the background session of process PID.
CLAUDE-ID is a v4-shaped UUID derived from PID, SHORT-ID its first 8 chars.
The code looks these ids up in the host-wide process table, so test
processes running in parallel must not share them."
  (let ((h (md5 (format "claude-manager-test-bg-%d" pid))))
    (cons (format "%s-%s-4%s-%c%s-%s"
                  (substring h 0 8) (substring h 8 12) (substring h 13 16)
                  (aref "89ab" (% (aref h 16) 4)) (substring h 17 20)
                  (substring h 20 32))
          (substring h 0 8))))

(defconst claude-manager-test-bg-claude-id
  (car (claude-manager-test-bg-ids-for (emacs-pid)))
  "Conversation id (sessionId) that the agents fixtures run in background.
Differs per Emacs process.")

(defconst claude-manager-test-bg-short-id
  (cdr (claude-manager-test-bg-ids-for (emacs-pid)))
  "Short id of the background session of `claude-manager-test-bg-claude-id'.")

(defun claude-manager-test-agents-fixture (name)
  "Return the text of agents fixture NAME (file name without extension).
The ids written in the file are replaced by the per-process ones."
  (with-temp-buffer
    (insert-file-contents
     (expand-file-name (concat name ".json")
                       claude-manager-test-agents-fixtures-dir))
    (thread-last (buffer-string)
      (string-replace claude-manager-test--fixture-claude-id
                      claude-manager-test-bg-claude-id)
      (string-replace claude-manager-test--fixture-short-id
                      claude-manager-test-bg-short-id))))

(defun claude-manager-test-agents-entry (kind id session-id &optional state pid)
  "One compact JSON agents entry of KIND, short ID and SESSION-ID.
PID is a number or nil (JSON null); STATE defaults to \"working\"."
  (format "{\"kind\":\"%s\",\"id\":\"%s\",\"sessionId\":\"%s\",\"state\":\"%s\",\"pid\":%s}"
          kind id session-id (or state "working") (or pid "null")))

(defun claude-manager-test-agents-list (&rest entries)
  "JSON array text of the ENTRIES (strings of JSON)."
  (concat "[" (mapconcat #'identity entries ",") "]"))

(defun claude-manager-test-agents-write (home text)
  "Make the stub of HOME answer `agents --json' with TEXT."
  (let ((coding-system-for-write 'utf-8))
    (write-region text nil (expand-file-name "agents.json" home) nil 'silent)))

(defun claude-manager-test-agents-install (home fixture)
  "Make the stub of HOME list agents fixture FIXTURE (a name)."
  (claude-manager-test-agents-write
   home (claude-manager-test-agents-fixture fixture)))

(defun claude-manager-test-agents-flag (home flag &optional content)
  "Switch FLAG (see the stub header) on in HOME, with CONTENT as its text."
  (write-region (or content "") nil (expand-file-name flag home) nil 'silent))

(defun claude-manager-test-agents-entries (home)
  "The entries (alists) the stub of HOME currently lists."
  (let ((file (expand-file-name "agents.json" home)))
    (and (file-exists-p file)
         (with-temp-buffer
           (insert-file-contents file)
           (append (json-parse-buffer :object-type 'alist :array-type 'list)
                   nil)))))

(defun claude-manager-test-agents-listed-p (home short-id)
  "Non-nil if the stub of HOME still lists an entry with id SHORT-ID."
  (cl-some (lambda (e) (equal (alist-get 'id e) short-id))
           (claude-manager-test-agents-entries home)))

(defun claude-manager-test-agents-log (home)
  "Calls the stub of HOME received, oldest first, each as a list of arguments."
  (let ((file (expand-file-name "claude-agents.log" home)) calls)
    (when (file-exists-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (dolist (line (split-string (buffer-string) "\n" t))
          (when (string-match "\\`CALL\\(?: \\(.*\\)\\)?\\'" line)
            (push (split-string (or (match-string 1 line) "") " " t) calls)))))
    (nreverse calls)))

(defun claude-manager-test-agents-calls-of (home command)
  "Calls in the stub log of HOME whose first argument is COMMAND."
  (cl-remove-if-not (lambda (c) (equal (car c) command))
                    (claude-manager-test-agents-log home)))

(defmacro claude-manager-test-with-agents-stub (&rest body)
  "Run BODY with the agents stub as the local `claude' (first in PATH).
Must run inside `claude-manager-test-with-env'; the stub state is in HOME."
  (declare (indent 0))
  `(let* ((stub-dir (claude-manager-test-make-socket-dir))
          (_ln (make-symbolic-link claude-manager-test-agents-stub
                                   (expand-file-name "claude" stub-dir)))
          (exec-path (cons stub-dir exec-path))
          (process-environment
           (cons (concat "PATH=" stub-dir ":" (getenv "PATH"))
                 process-environment)))
     (ignore _ln)
     ,@body))

;;; Hiding programs from `exec-path'
;;
;; `executable-find' is never stubbed: the test builds real directories of
;; symlinks, so the code under test sees a genuinely different `exec-path'.

(defconst claude-manager-test-programs '("claude" "jq" "timeout" "nc")
  "The external programs the manager needs, by name.")

(defun claude-manager-test-exec-path-without (hidden)
  "Return a copy of `exec-path' in which the program names in HIDDEN are absent.
Each existing directory of `exec-path' is mirrored by a new directory under
`claude-manager-test-root' holding a symlink to every entry of the original
except the names in HIDDEN.  Must run inside `claude-manager-test-with-env'."
  (let (mirrors)
    (dolist (dir exec-path)
      (when (and (stringp dir) (file-directory-p dir))
        (let ((mirror (make-temp-file
                       (expand-file-name "mirror-" claude-manager-test-root) t)))
          (dolist (name (directory-files dir nil directory-files-no-dot-files-regexp))
            (unless (member name hidden)
              (make-symbolic-link (expand-file-name name dir)
                                  (expand-file-name name mirror))))
          (push mirror mirrors))))
    (nreverse mirrors)))

(defmacro claude-manager-test-with-hidden-programs (hidden &rest body)
  "Run BODY with the program names HIDDEN (a list) invisible to `executable-find'."
  (declare (indent 1))
  `(let ((exec-path (claude-manager-test-exec-path-without ,hidden)))
     ,@body))

(defun claude-manager-test-link-programs (dir &optional names)
  "Create DIR holding a symlink to each program in NAMES (default: all four).
The targets are what `executable-find' returns now.  Return DIR."
  (make-directory dir t)
  (dolist (name (or names claude-manager-test-programs))
    (let ((found (executable-find name)))
      (unless found (error "Test setup: %s is not installed" name))
      (make-symbolic-link found (expand-file-name name dir))))
  dir)

;;; Fake clock and fake timer queue
;;
;; `claude-manager-test-with-clock' installs a queue of fake timers as
;; `claude-manager-run-at-time-function'.  A fake timer is a closure answering
;; `pending' and `cancel' (the protocol of `claude-manager-timer-pending-p' and
;; `claude-manager-cancel-timer').  The queue is only touched from the test's
;; own thread, so it needs no locking.

(defvar claude-manager-test--now 0.0)

(cl-defstruct (claude-manager-test--queue (:constructor claude-manager-test--make-queue))
  "Fake timers of one `claude-manager-test-with-clock' scope."
  (entries nil) (seq 0) (live t))

(defvar claude-manager-test--queue nil
  "The fake timer queue of the enclosing `claude-manager-test-with-clock'.")

(defun claude-manager-test--fake-run-at-time (secs _repeat fn &rest args)
  "Schedule FN with ARGS on the fake queue, SECS after the fake clock."
  (let* ((queue claude-manager-test--queue)
         (entry (list (+ claude-manager-test--now (max 0 secs))
                      (cl-incf (claude-manager-test--queue-seq queue))
                      fn args)))
    (setf (claude-manager-test--queue-entries queue)
          (append (claude-manager-test--queue-entries queue) (list entry)))
    (lambda (op)
      (let ((present (and (claude-manager-test--queue-live queue)
                          (memq entry (claude-manager-test--queue-entries queue)))))
        (pcase op
          ('pending (and present t))
          ('cancel (when present
                     (setf (claude-manager-test--queue-entries queue)
                           (delq entry (claude-manager-test--queue-entries queue))))))))))

(defmacro claude-manager-test-with-clock (time &rest body)
  "Run BODY with `claude-manager-clock-function' fixed at TIME (a float).
Inside BODY, (claude-manager-test-set-clock X) moves the clock and
`claude-manager-run-at' schedules on a fake timer queue, discarded on exit;
`claude-manager-test-advance-clock' fires the due timers."
  (declare (indent 1))
  `(let* ((claude-manager-test--now ,time)
          (claude-manager-clock-function (lambda () claude-manager-test--now))
          (claude-manager-test--queue (claude-manager-test--make-queue))
          (claude-manager-run-at-time-function
           #'claude-manager-test--fake-run-at-time))
     (unwind-protect (progn ,@body)
       (setf (claude-manager-test--queue-live claude-manager-test--queue) nil
             (claude-manager-test--queue-entries claude-manager-test--queue) nil))))

(defmacro claude-manager-test-with-real-timers (&rest body)
  "Run BODY, inside `claude-manager-test-with-clock', scheduling real timers.
The fake clock is unchanged."
  (declare (indent 0))
  `(let ((claude-manager-run-at-time-function #'run-at-time))
     ,@body))

(defun claude-manager-test-set-clock (time)
  "Set the fixed test clock to TIME.  Fires no timer."
  (setq claude-manager-test--now time))

(defun claude-manager-test--fire (entry)
  "Remove fake timer ENTRY from the queue and run it, reporting errors."
  (let ((queue claude-manager-test--queue))
    (setf (claude-manager-test--queue-entries queue)
          (delq entry (claude-manager-test--queue-entries queue)))
    (condition-case err
        (apply (nth 2 entry) (nth 3 entry))
      (error (message "Error running fake timer: %S" err)))))

(defun claude-manager-test--sorted-entries ()
  "Pending fake timers ordered by due time, then by scheduling order."
  (and claude-manager-test--queue
       (sort (copy-sequence (claude-manager-test--queue-entries
                             claude-manager-test--queue))
             (lambda (a b) (or (< (car a) (car b))
                               (and (= (car a) (car b)) (< (cadr a) (cadr b))))))))

(defun claude-manager-test-fake-timers ()
  "Pending fake timers as a list of (DUE FN . ARGS), in firing order."
  (mapcar (lambda (e) (cons (car e) (cons (nth 2 e) (nth 3 e))))
          (claude-manager-test--sorted-entries)))

(defun claude-manager-test-advance-clock (secs)
  "Move the fake clock SECS forward, firing the fake timers due on the way.
Timers fire in due order; inside one, `claude-manager-now' is its due time."
  (when (< secs 0) (error "Cannot move the fake clock back: %s" secs))
  (let ((target (+ claude-manager-test--now secs))
        entry)
    (while (and (setq entry (car (claude-manager-test--sorted-entries)))
                (<= (car entry) target))
      (setq claude-manager-test--now (max claude-manager-test--now (car entry)))
      (claude-manager-test--fire entry))
    (setq claude-manager-test--now target)))

(defun claude-manager-test--run-due-fake-timers ()
  "Fire one round of the fake timers due now, without moving the clock."
  (dolist (entry (cl-remove-if (lambda (e) (> (car e) claude-manager-test--now))
                               (claude-manager-test--sorted-entries)))
    (when (memq entry (claude-manager-test--queue-entries
                       claude-manager-test--queue))
      (claude-manager-test--fire entry))))

(defun claude-manager-test-run-timers ()
  "Run every pending timer that is due (batch never fires them by itself).
Includes one round of the due fake timers; the clock does not move."
  (claude-manager-test--run-due-fake-timers)
  (dolist (tm (copy-sequence timer-list))
    (when (and (memq tm timer-list)
               (not (time-less-p nil (timer--time tm))))
      (timer-event-handler tm))))

(defun claude-manager-test-kill-terminal-buffers ()
  "Kill every session terminal buffer (`*claude-manager:...*') and its process.
A session that ended by itself keeps its buffer, which would give the next
test's buffer a suffixed name."
  (dolist (b (buffer-list))
    (when (string-prefix-p "*claude-manager:" (buffer-name b))
      (let ((kill-buffer-query-functions nil))
        (ignore-errors
          (when-let* ((p (get-buffer-process b))) (delete-process p))
          (kill-buffer b))))))

(defun claude-manager-test-wait-until (pred &optional timeout)
  "Poll PRED (accepting process output) until non-nil or TIMEOUT seconds (default 5).
Return PRED's last value."
  (let ((deadline (+ (float-time) (or timeout 5)))
        (val (funcall pred)))
    (while (and (not val) (< (float-time) deadline))
      (claude-manager-test--run-due-fake-timers)
      (accept-process-output nil 0.02)
      (setq val (funcall pred)))
    val))

(defun claude-manager-test-wait-for-process (proc &optional timeout)
  "Wait until PROC is no longer live; non-nil if it ended within TIMEOUT."
  (claude-manager-test-wait-until (lambda () (not (process-live-p proc)))
                                  timeout))

(defun claude-manager-test-settle (&optional seconds)
  "Let process output and sentinels run for SECONDS (default 0.3)."
  (let ((deadline (+ (float-time) (or seconds 0.3))))
    (while (< (float-time) deadline)
      (claude-manager-test--run-due-fake-timers)
      (accept-process-output nil 0.02))))

(defun claude-manager-test-fixture (name &optional session-id)
  "Return the text of fixture NAME (no extension), with SESSION-ID substituted."
  (let ((text (with-temp-buffer
                (insert-file-contents
                 (expand-file-name (concat name ".json")
                                   claude-manager-test-fixtures-dir))
                (buffer-string))))
    (if session-id
        (string-replace claude-manager-test-fixture-session-id session-id text)
      text)))

(defconst claude-manager-test--kept-fields
  '(hook_event_name session_id notification_type reason transcript_path
    tool_name agent_id pending_agents pending_tasks))

(defun claude-manager-test-pending-counts (payload)
  "Return the flat counts of the `background_tasks' of the alist PAYLOAD.
Tasks of type subagent or workflow count as `pending_agents', any other as
`pending_tasks'.  Return nil when `background_tasks' is not a list (a vector,
as parsed from JSON)."
  (let ((tasks (alist-get 'background_tasks payload)))
    (when (vectorp tasks)
      (let ((agents (cl-count-if
                     (lambda (task)
                       (and (consp task)
                            (member (alist-get 'type task)
                                    '("subagent" "workflow"))))
                     tasks)))
        `((pending_agents . ,agents)
          (pending_tasks . ,(- (length tasks) agents)))))))

(defun claude-manager-test--text (json)
  "JSON as returned by `json-serialize', as a multibyte text string."
  (if (multibyte-string-p json) json (decode-coding-string json 'utf-8)))

(defun claude-manager-test-event-line (emacs-id payload)
  "Return the line the hook script sends for PAYLOAD, ending in a newline.
PAYLOAD is a JSON string or an alist with symbol keys; only the kept fields
survive and null values are dropped.  A numeric
context_window.context_window_size travels flat, as `context_window_size'.
A list in `background_tasks' travels as its two counts (see
`claude-manager-test-pending-counts'); explicit `pending_agents' and
`pending_tasks' go through as they are."
  (let* ((alist (if (stringp payload)
                    (json-parse-string payload :object-type 'alist)
                  payload))
         (window (alist-get 'context_window alist))
         (size (and (consp window) (alist-get 'context_window_size window)))
         (kept (append
                (cl-remove-if-not
                 (lambda (kv) (and (memq (car kv) claude-manager-test--kept-fields)
                                   (not (eq (cdr kv) :null))))
                 alist)
                (and (numberp size) `((context_window_size . ,size)))
                (claude-manager-test-pending-counts alist))))
    (concat (claude-manager-test--text
             (json-serialize `((v . 1) (op . "event") (emacs_id . ,emacs-id)
                               (event . ,kept))))
            "\n")))

(defun claude-manager-test-fixture-line (name emacs-id &optional session-id)
  "Return the event line for fixture NAME addressed to EMACS-ID."
  (claude-manager-test-event-line
   emacs-id (claude-manager-test-fixture name session-id)))

(defun claude-manager-test-deliver (line)
  "Decode LINE and, if it is a valid event, apply it synchronously.
Return nil."
  (let ((msg (claude-manager-events-decode line)))
    (when (eq (plist-get msg :op) 'event)
      (claude-manager-events-receive (plist-get msg :emacs-id)
                                     (plist-get msg :event))))
  nil)

;;; Synthetic transcripts for the 2 MiB window (add-panel-columns, D5)
;;
;; Content is generated inside each test; nothing >= 2 MiB is committed.

(defconst claude-manager-test-transcript-window 2097152
  "Bytes read from the end of a transcript (2 MiB), pinned as a literal.")

(defun claude-manager-test-utf8-bytes (text)
  "Number of bytes of TEXT once written as UTF-8."
  (length (encode-coding-string text 'utf-8)))

(defun claude-manager-test-attachment-line (n)
  "An `attachment' transcript line of exactly N ASCII bytes, newline included."
  (let* ((head "{\"type\":\"attachment\",\"attachment\":{\"type\":\"file\",\"content\":\"")
         (tail "\"}}\n")
         (fill (- n (length head) (length tail))))
    (cl-assert (>= fill 0))
    (concat head (make-string fill ?x) tail)))

(defun claude-manager-test-attachments (total)
  "Attachment lines whose sizes add up to exactly TOTAL bytes (TOTAL >= 100)."
  (let* ((chunk 100000)
         (n (/ total chunk))
         (rest (% total chunk))
         (sizes (make-list n chunk)))
    (cond ((zerop n) (setq sizes (list rest)))
          ((< rest 100) (setcar sizes (+ chunk rest)))
          (t (setq sizes (cons rest sizes))))
    (mapconcat #'claude-manager-test-attachment-line sizes "")))

(defun claude-manager-test-main-line (tokens)
  "A main-chain assistant line whose context is TOKENS input tokens."
  (format "{\"type\":\"assistant\",\"isSidechain\":false,\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":%d}}}\n"
          tokens))

(defun claude-manager-test-title-line (title)
  "An `ai-title' transcript line."
  (format "{\"type\":\"ai-title\",\"aiTitle\":%s}\n" (json-serialize title)))

(defun claude-manager-test-progress-line (tokens)
  "A subagent `progress' line: top-level type progress, nested assistant usage."
  (format "{\"type\":\"progress\",\"data\":{\"message\":{\"type\":\"assistant\",\"isSidechain\":false,\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":%d}}}}}\n"
          tokens))

(defun claude-manager-test-straddling-transcript (tokens offset middle)
  "Transcript text whose first line straddles the start of the 2 MiB window.
The first line is a main assistant line (TOKENS) with a pad of 1000 three-byte
characters before its \"type\".  MIDDLE (ASCII) follows, then attachments, so
that the window starts inside the pad, OFFSET bytes past a character boundary
\(0 to 2; 1 and 2 cut a character in half).  Total length is over 2 MiB."
  (let* ((suffix (format ",\"type\":\"assistant\",\"isSidechain\":false,\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":%d}}}\n"
                         tokens))
         (line (concat "{\"pad\":\"" (make-string 1000 ?日) "\"" suffix))
         ;; Bytes of the line from the cut to its end: 1500 + OFFSET of pad,
         ;; then the closing quote and SUFFIX.
         (cut-to-end (+ (+ 1500 offset) 1 (length suffix)))
         (after (- claude-manager-test-transcript-window cut-to-end)))
    (concat line middle
            (claude-manager-test-attachments
             (- after (claude-manager-test-utf8-bytes middle))))))

(defun claude-manager-test-write-transcript (file text)
  "Write TEXT to FILE as UTF-8, creating its directory; return FILE."
  (make-directory (file-name-directory file) t)
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region text nil file nil 'silent))
  file)

;;; Operations that end in a callback (non-blocking-session-ops)
;;
;; `claude-manager-create', `-resume' and `-kill' take a CALLBACK as last
;; argument and return at once.  `claude-manager-test-start' runs such a call
;; and records what the callback receives; `claude-manager-test-await' also
;; drives the operation to its end.  Neither knows the operations: they only
;; append the callback to the call FORM, a list (FUNCTION ARG...).

(defmacro claude-manager-test-with-fake-timers (&rest body)
  "Run BODY scheduling fake timers: the inverse of `-with-real-timers'.
It must run inside `claude-manager-test-with-clock', whose queue it uses."
  (declare (indent 0))
  `(let ((claude-manager-run-at-time-function
          #'claude-manager-test--fake-run-at-time))
     ,@body))

(defun claude-manager-test-live-helper-processes ()
  "Live processes the manager started to run external programs.
Their name matches `\\`claude-manager-'; terminals of sessions do not."
  (cl-remove-if-not
   (lambda (p) (and (process-live-p p)
                    (string-match-p "\\`claude-manager-" (process-name p))))
   (process-list)))

(defmacro claude-manager-test-start (form)
  "Run FORM, a call (FUNCTION ARG...), with a recording callback appended.
Return a handle, a plist: `:value' is what FORM returned and `:calls' the
list, oldest first, of the argument lists the callback received.  The handle
is updated in place as the callback runs.  A signal from FORM propagates."
  (declare (indent 0))
  (let ((handle (make-symbol "handle")) (args (make-symbol "args")))
    `(let ((,handle (list :value nil :calls nil
                          :processes (process-list)
                          :timers (append timer-list timer-idle-list))))
       (plist-put ,handle :value
                  (,@form (lambda (&rest ,args)
                            (plist-put ,handle :calls
                                       (append (plist-get ,handle :calls)
                                               (list ,args))))))
       ,handle)))

(defun claude-manager-test--new-live-helper-p (handle)
  "Non-nil if a helper process started after HANDLE was made is alive."
  (cl-some (lambda (p) (and (not (memq p (plist-get handle :processes)))
                            (process-live-p p)
                            (string-match-p "\\`claude-manager-" (process-name p))))
           (process-list)))

(defun claude-manager-test--real-timer-pending-p (handle)
  "Non-nil if real timers scheduled after HANDLE was made may still fire."
  (and (eq claude-manager-run-at-time-function #'run-at-time)
       (cl-set-difference (append timer-list timer-idle-list)
                          (plist-get handle :timers))))

(cl-defun claude-manager-test-await-handle (handle &key max-steps real-cap on-step)
  "Drive the operation of HANDLE until its callback ran; return its arguments.
HANDLE comes from `claude-manager-test-start'.  Each step runs the fake timers
that are due, calls ON-STEP (a function of HANDLE) if given, and then:
- if a helper process started since HANDLE is alive, waits for its output
  for 20 ms without moving the fake clock (at most REAL-CAP real seconds in
  all, default 10);
- else moves the fake clock to the next fake timer and fires it;
- else, with real timers, waits for the real timers scheduled since.
After the callback, one more settle must not call it again.  Fail at
MAX-STEPS steps (default 1000), at REAL-CAP, when nothing is pending and no
callback came, and when the callback ran twice."
  (let ((max-steps (or max-steps 1000))
        (real-cap (or real-cap 10))
        (steps 0)
        (pumped 0.0))
    (while (null (plist-get handle :calls))
      (when (>= (cl-incf steps) max-steps)
        (ert-fail (format "claude-manager-test-await: no callback after %d steps (max-steps)"
                          max-steps)))
      (claude-manager-test--run-due-fake-timers)
      (when on-step (funcall on-step handle))
      (unless (plist-get handle :calls)
        (cond
         ((claude-manager-test--new-live-helper-p handle)
          (let ((t0 (float-time)))
            (accept-process-output nil 0.02)
            (cl-incf pumped (- (float-time) t0))
            (when (> pumped real-cap)
              (ert-fail (format "claude-manager-test-await: no callback after %.1f real seconds with a helper process alive (real-cap)"
                                pumped)))))
         ((claude-manager-test-fake-timers)
          ;; A process that just ended has its sentinel run in the next
          ;; round, and the sentinel may start the next one: look again
          ;; before moving the clock.
          (accept-process-output nil 0)
          (accept-process-output nil 0)
          (unless (or (plist-get handle :calls)
                      (claude-manager-test--new-live-helper-p handle))
            (let ((due (car (car (claude-manager-test-fake-timers)))))
              (claude-manager-test-advance-clock
               (max 0 (- due claude-manager-test--now))))))
         ((claude-manager-test--real-timer-pending-p handle)
          (let ((t0 (float-time)))
            (accept-process-output nil 0.02)
            (cl-incf pumped (- (float-time) t0))
            (when (> pumped real-cap)
              (ert-fail "claude-manager-test-await: no callback while real timers were pending (real-cap)"))))
         (t
          (accept-process-output nil 0.05)
          (claude-manager-test--run-due-fake-timers)
          (unless (plist-get handle :calls)
            (ert-fail "claude-manager-test-await: nothing is pending and the callback never came"))))))
    (claude-manager-test-settle 0.02)
    (let ((calls (plist-get handle :calls)))
      (when (cdr calls)
        (ert-fail (format "claude-manager-test-await: the callback ran %d times: %S"
                          (length calls) calls)))
      (car calls))))

(defmacro claude-manager-test-await (form &rest keys)
  "Run FORM, a call (FUNCTION ARG...), with a callback appended and drive it.
Return the arguments of the callback, such as (STATUS SESSION ERR).  KEYS are
`:max-steps' and `:real-cap', see `claude-manager-test-await-handle'.  A
synchronous signal from FORM propagates unchanged."
  (declare (indent 0))
  `(claude-manager-test-await-handle (claude-manager-test-start ,form) ,@keys))

(defmacro claude-manager-test-launched (form)
  "Run FORM, a create or resume call, drive it and return its session.
It is `claude-manager-test-await' on FORM that fails (`ert-fail') unless the
status is `ok'; the failure message holds the status and the error text.  A
synchronous signal from FORM propagates unchanged."
  (declare (indent 0))
  (let ((result (make-symbol "result")))
    `(let ((,result (claude-manager-test-await ,form)))
       (unless (eq 'ok (nth 0 ,result))
         (ert-fail (format "claude-manager-test-launched: status %S, err %S"
                           (nth 0 ,result) (nth 2 ,result))))
       (nth 1 ,result))))

;;; A fake local `nc'
;;
;; `nc -h' prints its help on stderr, as OpenBSD's does.  What it does is read
;; at each run from a control file, so changing the mode keeps the modification
;; time of the program:
;;   `unix'     help that lists -U
;;   `no-unix'  help without -U
;;   `hang'     prints the help with -U, then waits on a child `sleep'
;;   `gate'     waits until the gate is opened, then like `unix'
;;   `killed'   prints the help without -U and is then killed by SIGKILL
;; Every wait is bounded, so nothing outlives a failed test for long.

(defconst claude-manager-test--nc-help-unix
  "usage: nc [-46DdhklNnrStUuvz] [destination] [port]\n\t-U\t\tUse UNIX domain socket")

(defconst claude-manager-test--nc-help-no-unix
  "usage: nc [-46DdhklNnrStvz] [destination] [port]")

(defun claude-manager-test-fake-nc-set-mode (fake mode)
  "Make the fake nc FAKE behave as MODE from its next run on."
  (write-region (format "%s\n" mode) nil (plist-get fake :control) nil 'silent))

(defun claude-manager-test-make-fake-nc (mode)
  "Create a fake `nc' behaving as MODE; return its description.
It is a plist: `:dir' (to put first in `exec-path'; its name has a space and a
quote) and `:nc', the program.  Must run inside `claude-manager-test-with-env'."
  (let* ((dir (make-temp-file
               (expand-file-name "fake nc'" claude-manager-test-root) t))
         (at (lambda (name) (expand-file-name name dir)))
         (fake (list :dir dir :nc (funcall at "nc") :log (funcall at "runs")
                     :pids (funcall at "pids") :control (funcall at "mode")
                     :gate (funcall at "gate")))
         (q (lambda (key) (shell-quote-argument (plist-get fake key))))
         (log (format "printf '%%s\\n' \"$*\" >> %s" (funcall q :log)))
         (help (lambda (text)
                 (format "printf '%%s\\n' %s >&2" (shell-quote-argument text)))))
    (with-temp-file (plist-get fake :nc)
      (insert "#!/bin/sh\n"
              "echo $$ >> " (funcall q :pids) "\n"
              "case $(cat " (funcall q :control) ") in\n"
              "  unix) " log "\n    "
              (funcall help claude-manager-test--nc-help-unix) " ;;\n"
              "  no-unix) " log "\n    "
              (funcall help claude-manager-test--nc-help-no-unix) " ;;\n"
              "  killed) " log "\n    "
              (funcall help claude-manager-test--nc-help-no-unix) "\n"
              "    kill -9 $$ ;;\n"
              "  hang) " (funcall help claude-manager-test--nc-help-unix) "\n"
              "    sleep 30 &\n"
              "    echo $! >> " (funcall q :pids) "\n"
              "    " log "\n"
              "    wait ;;\n"
              "  gate) " log "\n"
              "    i=0\n"
              "    while [ ! -e " (funcall q :gate) " ] && [ $i -lt 1000 ]; do\n"
              "      sleep 0.02; i=$((i + 1))\n"
              "    done\n"
              "    " (funcall help claude-manager-test--nc-help-unix) " ;;\n"
              "esac\n"))
    (set-file-modes (plist-get fake :nc) #o755)
    (claude-manager-test-fake-nc-set-mode fake mode)
    fake))

(defun claude-manager-test--file-lines (file)
  "The non-empty lines of FILE, or nil if there is no such file."
  (and (file-exists-p file)
       (with-temp-buffer
         (insert-file-contents file)
         (split-string (buffer-string) "\n" t))))

(defun claude-manager-test-fake-nc-runs (fake)
  "The arguments of each run of the fake nc FAKE, one string per run."
  (claude-manager-test--file-lines (plist-get fake :log)))

(defun claude-manager-test-fake-nc-alive (fake)
  "Pids of the processes of the fake nc FAKE, children included, still alive."
  (cl-remove-if-not
   (lambda (pid)
     (let ((attrs (process-attributes pid)))
       (and attrs (not (equal (alist-get 'state attrs) "Z")))))
   (mapcar #'string-to-number
           (claude-manager-test--file-lines (plist-get fake :pids)))))

(defun claude-manager-test-fake-nc-wait-runs (fake n)
  "Wait until the fake nc FAKE logged N runs; fail after 10 seconds."
  (should (claude-manager-test-wait-until
           (lambda () (>= (length (claude-manager-test-fake-nc-runs fake)) n))
           10)))

(defun claude-manager-test-fake-nc-open (fake)
  "Open the gate of the fake nc FAKE."
  (write-region "" nil (plist-get fake :gate) nil 'silent))

(defun claude-manager-test-fake-nc-touch (fake)
  "Give the program of the fake nc FAKE a later modification time."
  (let ((nc (plist-get fake :nc)))
    (set-file-times nc (time-add (file-attribute-modification-time
                                  (file-attributes nc))
                                 100))))

(defmacro claude-manager-test-with-fake-nc (spec &rest body)
  "Run BODY with a fake nc first in `exec-path'.
SPEC is (VAR MODE); VAR is bound to the description of the fake nc, see
`claude-manager-test-make-fake-nc'."
  (declare (indent 1))
  `(let* ((,(car spec) (claude-manager-test-make-fake-nc ,(cadr spec)))
          (exec-path (cons (plist-get ,(car spec) :dir) exec-path)))
     (unwind-protect (progn ,@body)
       (claude-manager-test-fake-nc-open ,(car spec)))))

(defun claude-manager-test-record-nc (nc exit output)
  "Record that `NC -h' ended with EXIT and OUTPUT, for NC as it is now."
  (claude-manager-hooks-nc-record
   nc (file-attribute-modification-time (file-attributes nc)) exit output))

(defun claude-manager-test-nc-unusable-text (nc)
  "The error that refuses NC, a program without Unix socket support."
  (format "The program nc (%s) does not support Unix sockets (-U); install netcat-openbsd"
          nc))

(provide 'claude-manager-test-helper)
;;; claude-manager-test-helper.el ends here
