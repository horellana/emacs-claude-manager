;;; claude-manager-host-eat-test.el --- Tests for the eat terminal backend  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; The shared host contract (T1), the lifecycle of the buffer (T3, T4), the
;; buffer configuration (T5-T8), the keys (T9-T13), the buffer name (T14-T21),
;; the choice of backend (T30, T31) and the run without the old terminal
;; package (T37), how output is grouped while the user does not interact
;; (batch-idle T1-T27) and the answer to a prompt of the program (at the end).
;; It ends with restarting a session in its buffer (reuse T4-T15, T37).
;; The program is test/bin/term-stub (or key-recorder, or prompt-stub), never
;; the real `claude'.  The backend is built with
;; (claude-manager-host-eat-create :program PATH [:label LABEL]).
;;
;; What these tests assume of the backend beyond the host contract:
;; - the constructor `claude-manager-host-eat-create' with `:program' and
;;   `:label', and a struct type of the same name (`type-of' gives it);
;; - the terminal buffer is the one `claude-manager-host-buffer' returns while
;;   the session lives, and `claude-manager-host-kill' kills it;
;; - `claude-manager-default-backend-function' is set when the feature
;;   `claude-manager-host-eat' is loaded, and `claude-manager' loads it;
;; - the terminal pid ($$ of the stub) is `process-id' of the buffer process.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-host-contract)
(require 'claude-manager-host-eat nil t)
(require 'eat nil t)

(defvar eat-mode-hook)
(defvar eat-term-name)
(defvar eat-term-scrollback-size)
(defvar eat-enable-directory-tracking)
(defvar eat-minimum-latency)
(defvar eat-maximum-latency)
(defvar eat-shell-prompt-annotation-correction-delay)
(defvar claude-manager-idle-output-interval)

(defconst claude-manager-host-eat-test-root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defconst claude-manager-host-eat-test-stub
  (expand-file-name "term-stub" claude-manager-test-bin-dir))

(defconst claude-manager-host-eat-test-key-recorder
  (expand-file-name "key-recorder" claude-manager-test-bin-dir))

(defun claude-manager-host-eat-test--make (&rest args)
  "Return a backend pointed at the stub; ARGS are more constructor keywords."
  (apply #'claude-manager-host-eat-create
         :program claude-manager-host-eat-test-stub args))

(defun claude-manager-host-eat-test--rec-dir (handle)
  "Return the stub record directory of HANDLE's process, or nil."
  (when-let* ((buf (claude-manager-host-buffer handle))
              (proc (get-buffer-process buf)))
    (expand-file-name (format "stub-rec/%d" (process-id proc))
                      (getenv "HOME"))))

(defun claude-manager-host-eat-test--rec-file (handle name &optional timeout)
  "Return the text of record file NAME of HANDLE once it exists, else nil."
  (let ((rec (claude-manager-host-eat-test--rec-dir handle)))
    (when (and rec
               (claude-manager-test-wait-until
                (lambda () (file-exists-p (expand-file-name name rec)))
                (or timeout 5)))
      (with-temp-buffer
        (insert-file-contents-literally (expand-file-name name rec))
        (buffer-string)))))

;;; Contract support (test-only generics), defined once the backend exists.

(defun claude-manager-host-eat-test--emit-title (handle title &optional file)
  "Make the stub of HANDLE print TITLE as a terminal title; return when it did.
FILE is the record file the stub watches: `title' (OSC 0, the default) or
`title-osc2' (OSC 2).  The stub removes the file once it printed the title, so
a following call keeps the order."
  (let ((rec (claude-manager-host-eat-test--rec-dir handle))
        (file (or file "title")))
    (should rec)
    (should (claude-manager-test-wait-until
             (lambda () (file-directory-p rec))))
    (let ((tmp (expand-file-name (concat file ".tmp") rec))
          (coding-system-for-write 'utf-8-unix))
      (write-region title nil tmp nil 'silent)
      (rename-file tmp (expand-file-name file rec) t))
    (should (claude-manager-test-wait-until
             (lambda () (not (file-exists-p (expand-file-name file rec))))))))

(when (featurep 'claude-manager-host-eat)
  (cl-defmethod claude-manager-host-contract-recorded
    ((_b claude-manager-host-eat) handle)
    (let ((rec (claude-manager-host-eat-test--rec-dir handle)))
      (when (and rec
                 (claude-manager-test-wait-until
                  (lambda () (and (file-exists-p (expand-file-name "cwd" rec))
                                  (file-exists-p (expand-file-name "args" rec))))))
        (list :cwd (string-trim-right
                    (with-temp-buffer
                      (insert-file-contents (expand-file-name "cwd" rec))
                      (buffer-string)))
              :args (with-temp-buffer
                      (insert-file-contents-literally (expand-file-name "args" rec))
                      (mapcar (lambda (l)
                                (decode-coding-string (base64-decode-string l) 'utf-8))
                              (split-string (buffer-string) "\n" t)))))))

  (cl-defmethod claude-manager-host-contract-finish
    ((_b claude-manager-host-eat) handle code)
    (let ((rec (claude-manager-host-eat-test--rec-dir handle)))
      (should rec)
      (should (claude-manager-test-wait-until
               (lambda () (file-directory-p rec))))
      (let ((tmp (expand-file-name "exit.tmp" rec)))
        (with-temp-file tmp (insert (number-to-string code)))
        (rename-file tmp (expand-file-name "exit" rec) t))))

  (cl-defmethod claude-manager-host-contract-emit-title
    ((_b claude-manager-host-eat) handle title)
    (claude-manager-host-eat-test--emit-title handle title))

  (cl-defmethod claude-manager-host-contract-start-exiting
    ((b claude-manager-host-eat) id dir args)
    (let ((process-environment (cons "CM_STUB_IMMEDIATE=0" process-environment)))
      (claude-manager-host-start b id dir args))))

;; T1
(claude-manager-host-contract-define claude-manager-host-eat
  (claude-manager-host-eat-test--make))

;;; Helpers

(defun claude-manager-host-eat-test--start (backend id dir args)
  "Start via BACKEND, remember the handle for cleanup."
  (claude-manager-host-contract--start backend id dir args))

(defmacro claude-manager-host-eat-test--deftest (name doc &rest body)
  "Define an integration test NAME with DOC running BODY in a temp env."
  (declare (indent 2))
  `(ert-deftest ,name ()
     ,doc
     :tags '(:integration)
     (claude-manager-test-with-env
       (let ((claude-manager-host-contract--started nil)
             (kill-buffer-query-functions nil))
         (should (featurep 'claude-manager-host))
         (claude-manager-test-kill-terminal-buffers)
         (unwind-protect (progn ,@body)
           (dolist (h claude-manager-host-contract--started)
             (ignore-errors (claude-manager-host-kill h)))
           (claude-manager-test-kill-terminal-buffers)
           (dolist (b (buffer-list))
             (when (string-prefix-p "*cm-test-" (buffer-name b))
               (kill-buffer b))))))))

(defun claude-manager-host-eat-test--name (backend dir)
  "Start a session of BACKEND in DIR; return the name of its buffer."
  (let ((h (claude-manager-host-eat-test--start backend "id" dir nil)))
    (buffer-name (claude-manager-host-buffer h))))

(defun claude-manager-host-eat-test--buffer-text (buf)
  (with-current-buffer buf (buffer-substring-no-properties (point-min) (point-max))))

;;; T3, T4

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-kill-leaves-no-terminal-buffer-behind
    "T3: after host-kill the terminal buffer is gone, not just its process."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id-1"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h)))
    (should (buffer-live-p buf))
    (claude-manager-host-kill h)
    (should (claude-manager-test-wait-until (lambda () (not (buffer-live-p buf)))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-back-to-back-starts-keep-their-own-argv-and-cwd
    "T4: two starts with different dirs and args each record only their own."
  (let* ((backend (claude-manager-host-eat-test--make))
         (dir-a (claude-manager-host-contract--workdir "dir a"))
         (dir-b (claude-manager-host-contract--workdir "dir b"))
         (args-a (list "--session-id" "id-a" "--settings" "{\"a\":1}"))
         (args-b (list "--resume" "id-b" "--name" "B  b"))
         (ha (claude-manager-host-eat-test--start backend "id-a" dir-a args-a))
         (hb (claude-manager-host-eat-test--start backend "id-b" dir-b args-b))
         (ra (claude-manager-host-contract-recorded backend ha))
         (rb (claude-manager-host-contract-recorded backend hb)))
    (should (equal args-a (plist-get ra :args)))
    (should (equal args-b (plist-get rb :args)))
    (should (equal (file-truename dir-a) (file-truename (plist-get ra :cwd))))
    (should (equal (file-truename dir-b) (file-truename (plist-get rb :cwd))))))

;;; T5-T8 buffer configuration

(defun claude-manager-host-eat-test--term-of (backend)
  "Start a session of BACKEND; return the TERM its process saw."
  (let ((h (claude-manager-host-eat-test--start
            backend "id" (claude-manager-host-contract--workdir) nil)))
    (claude-manager-host-eat-test--rec-file h "term")))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-process-gets-xterm-256color-whatever-eat-is-configured-to
    "T5: TERM is xterm-256color, also with a global eat-term-name of another value or a function."
  (let ((backend (claude-manager-host-eat-test--make)))
    (should (equal "xterm-256color"
                   (claude-manager-host-eat-test--term-of backend)))
    (let ((eat-term-name "eat-truecolor"))
      (should (equal "xterm-256color"
                     (claude-manager-host-eat-test--term-of backend))))
    (let ((eat-term-name (lambda () "eat-color")))
      (should (equal "xterm-256color"
                     (claude-manager-host-eat-test--term-of backend))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-start-leaves-the-global-eat-settings-alone
    "T6: eat-term-name, eat-term-scrollback-size and eat-enable-directory-tracking keep their global values.
redisplay T7: so do the two latencies and the prompt correction delay."
  (let* ((options '(eat-term-name
                    eat-term-scrollback-size
                    eat-enable-directory-tracking))
         (redraw-options '(eat-minimum-latency
                           eat-maximum-latency
                           eat-shell-prompt-annotation-correction-delay))
         (all (append options redraw-options))
         (toplevel (mapcar #'default-toplevel-value all))
         (before (mapcar #'default-value options)))
    ;; Values no session uses: an earlier test may already have left the
    ;; session's own values in the globals.
    (let ((eat-minimum-latency 5)
          (eat-maximum-latency 10)
          (eat-shell-prompt-annotation-correction-delay 7))
      (claude-manager-host-eat-test--start
       (claude-manager-host-eat-test--make) "id"
       (claude-manager-host-contract--workdir) nil)
      (should (equal before (mapcar #'default-value options)))
      (should (equal '(5 10 7) (mapcar #'default-value redraw-options)))
      (should (equal toplevel (mapcar #'default-toplevel-value all))))))

(defun claude-manager-host-eat-test--wait-for-text (buf text &optional timeout)
  "Wait until BUF contains TEXT; non-nil if it does."
  (claude-manager-test-wait-until
   (lambda () (with-current-buffer buf
                (save-excursion (goto-char (point-min))
                                (search-forward text nil t))))
   (or timeout 15)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-keeps-the-first-output-of-a-long-session
    "T7: after more than 128 KiB of output, the first line is still in the buffer."
  (let* ((process-environment (cons "CM_STUB_FLOOD=3000" process-environment))
         (h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--wait-for-text buf "FLOOD-END"))
    (should (claude-manager-host-eat-test--wait-for-text buf "L03000 "))
    (should (string-search "L00001 " (claude-manager-host-eat-test--buffer-text buf)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-ignores-the-directory-the-program-reports
    "T8: an OSC 7 sequence does not change the buffer's default-directory nor make it remote."
  (let* ((process-environment
          (cons "CM_STUB_OSC7=file://otherhost/elsewhere" process-environment))
         (dir (claude-manager-host-contract--workdir))
         (h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id" dir nil))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--wait-for-text buf "OSC7-DONE"))
    (claude-manager-test-settle 0.3)
    (with-current-buffer buf
      (should-not (file-remote-p default-directory))
      (should (equal (file-name-as-directory dir)
                     (file-name-as-directory default-directory))))))

;;; T9-T13 keys

(defun claude-manager-host-eat-test--start-recorder (&rest args)
  "Start a session on the key recorder; return (BACKEND HANDLE) once it listens."
  (let* ((backend (apply #'claude-manager-host-eat-create
                         :program claude-manager-host-eat-test-key-recorder args))
         (h (claude-manager-host-eat-test--start
             backend "id" (claude-manager-host-contract--workdir) nil)))
    (should (claude-manager-host-eat-test--rec-file h "ready" 10))
    (list backend h)))

(defun claude-manager-host-eat-test--send-keys (buf keys)
  "Type KEYS (a `kbd' string) with BUF shown and selected."
  (save-window-excursion
    (switch-to-buffer buf)
    (ignore-errors (execute-kbd-macro (kbd keys)))))

(defun claude-manager-host-eat-test--keys-received (h)
  "Hex of the bytes the recorder got, after waiting for any to arrive."
  (let ((rec (claude-manager-host-eat-test--rec-dir h)))
    (claude-manager-test-wait-until
     (lambda () (not (string-empty-p
                      (with-temp-buffer
                        (insert-file-contents-literally
                         (expand-file-name "keys" rec))
                        (buffer-string)))))
     3)
    (claude-manager-test-settle 0.5)
    (with-temp-buffer
      (insert-file-contents-literally (expand-file-name "keys" rec))
      (buffer-string))))

(defun claude-manager-host-eat-test--typed (keys)
  "Start a recorder session, type KEYS in its buffer and return the hex received."
  (let* ((started (claude-manager-host-eat-test--start-recorder))
         (h (cadr started)))
    (claude-manager-host-eat-test--send-keys (claude-manager-host-buffer h) keys)
    (claude-manager-host-eat-test--keys-received h)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-shift-return-sends-escape-return
    "T9: S-RET sends exactly ESC CR."
  (should (equal "1b0d" (claude-manager-host-eat-test--typed "S-<return>"))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-control-g-sends-escape-and-does-not-quit
    "T10: C-g sends exactly ESC, no BEL, and does not signal quit."
  (should (equal "1b" (claude-manager-host-eat-test--typed "C-g"))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-return-sends-carriage-return
    "T11: RET sends exactly CR."
  (should (equal "0d" (claude-manager-host-eat-test--typed "RET"))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-shift-return-between-letters-keeps-the-order
    "T12: a b S-RET c d reaches the program as ab ESC CR cd."
  (should (equal "61621b0d6364"
                 (claude-manager-host-eat-test--typed "a b S-<return> c d"))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-plain-eat-buffers-do-not-get-the-session-keys
    "T13: an eat buffer not started by the backend does not send ESC CR on S-RET."
  (let ((buf (generate-new-buffer "*cm-test-plain-eat*"))
        (dir (claude-manager-host-contract--workdir)))
    (with-current-buffer buf
      (setq default-directory (file-name-as-directory dir))
      (eat-mode)
      (eat-exec buf "plain" claude-manager-host-eat-test-key-recorder nil nil))
    (let ((rec (expand-file-name
                (format "stub-rec/%d" (process-id (get-buffer-process buf)))
                (getenv "HOME"))))
      (should (claude-manager-test-wait-until
               (lambda () (file-exists-p (expand-file-name "ready" rec))) 10))
      (claude-manager-host-eat-test--send-keys buf "S-<return>")
      (claude-manager-test-settle 0.8)
      (should-not (string-prefix-p
                   "1b0d"
                   (with-temp-buffer
                     (insert-file-contents-literally (expand-file-name "keys" rec))
                     (buffer-string)))))))

;;; A full-screen program (session-tui-fullscreen)

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-wheel-reaches-a-fullscreen-program
    "A wheel-up over a full-screen program with mouse reporting reaches it as SGR button 64."
  (let* ((process-environment
          (cons "CM_STUB_FULLSCREEN=1" process-environment))
         (h (cadr (claude-manager-host-eat-test--start-recorder)))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--wait-for-text buf "FULLSCREEN-READY"))
    (save-window-excursion
      (switch-to-buffer buf)
      (execute-kbd-macro
       (vector (list 'wheel-up (list (selected-window) (point) '(0 . 0) 0)))))
    (let ((received (claude-manager-host-eat-test--keys-received h)))
      (should (string-match-p
               "\\`\e\\[<64;[0-9]+;[0-9]+M\\'"
               (apply #'string
                      (cl-loop for i below (length received) by 2
                               collect (string-to-number
                                        (substring received i (+ i 2)) 16))))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-page-keys-reach-the-program
    "Page up and page down reach the program as their terminal sequences."
  (should (equal "1b5b357e1b5b367e"
                 (claude-manager-host-eat-test--typed "<prior> <next>"))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-keeps-the-earlier-output-after-a-fullscreen-program-returns
    "Output longer than the window is back once a program leaves the alternate screen."
  (let* ((process-environment
          (append '("CM_STUB_FLOOD=200" "CM_STUB_ALT_SCREEN=1")
                  process-environment))
         (h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--wait-for-text buf "ALT-SCREEN"))
    (write-region "" nil (expand-file-name
                          "leave" (claude-manager-host-eat-test--rec-dir h))
                  nil 'silent)
    (should (claude-manager-host-eat-test--wait-for-text buf "ALT-DONE"))
    (let ((text (claude-manager-host-eat-test--buffer-text buf)))
      (should (string-search "L00001 " text))
      (should (string-search "L00200 " text)))))

;;; T14-T21 buffer name

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-buffer-is-named-after-the-directory
    "T14: ~/work/cv-maker, with or without trailing slash, gives *claude-manager:cv-maker*."
  (let ((dir (claude-manager-host-contract--workdir "work/cv-maker"))
        (backend (claude-manager-host-eat-test--make)))
    (let ((h (claude-manager-host-eat-test--start backend "a" dir nil)))
      (should (equal "*claude-manager:cv-maker*"
                     (buffer-name (claude-manager-host-buffer h))))
      (claude-manager-host-kill h))
    (let ((h (claude-manager-host-eat-test--start
              backend "b" (file-name-as-directory dir) nil)))
      (should (equal "*claude-manager:cv-maker*"
                     (buffer-name (claude-manager-host-buffer h)))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-second-session-in-a-directory-gets-another-name-without-asking
    "T15: a second session in the same dir has a distinct name starting with the base, and nothing is read from the user."
  (let* ((asked nil)
         (backend (claude-manager-host-eat-test--make))
         (dir (claude-manager-host-contract--workdir "work/cv-maker")))
    (cl-letf (((symbol-function 'read-string)
               (lambda (&rest _) (setq asked t) "x"))
              ((symbol-function 'completing-read)
               (lambda (&rest _) (setq asked t) "x"))
              ((symbol-function 'read-from-minibuffer)
               (lambda (&rest _) (setq asked t) "x"))
              ((symbol-function 'y-or-n-p) (lambda (&rest _) (setq asked t) t))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) (setq asked t) t)))
      (let* ((ha (claude-manager-host-eat-test--start backend "a" dir nil))
             (hb (claude-manager-host-eat-test--start backend "b" dir nil)))
        (should-not asked)
        (should (claude-manager-host-live-p ha))
        (should (claude-manager-host-live-p hb))
        (should-not (eq (claude-manager-host-buffer ha) (claude-manager-host-buffer hb)))
        (should (equal "*claude-manager:cv-maker*"
                       (buffer-name (claude-manager-host-buffer ha))))
        (should-not (equal (buffer-name (claude-manager-host-buffer ha))
                           (buffer-name (claude-manager-host-buffer hb))))
        (should (string-prefix-p "*claude-manager:cv-maker"
                                 (buffer-name (claude-manager-host-buffer hb))))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-buffer-names-never-match-the-old-package-pattern
    "T16: with case-fold-search on, no session buffer name matches ^\\*claude: (local, labelled, odd dir)."
  (let* ((case-fold-search t)
         (names (list
                 (claude-manager-host-eat-test--name
                  (claude-manager-host-eat-test--make)
                  (claude-manager-host-contract--workdir "work/cv-maker"))
                 (claude-manager-host-eat-test--name
                  (claude-manager-host-eat-test--make :label "mac:proj")
                  (claude-manager-host-contract--workdir "work/proj"))
                 (claude-manager-host-eat-test--name
                  (claude-manager-host-eat-test--make)
                  (claude-manager-host-contract--workdir "work/Claude:")))))
    (should (= 3 (length names)))
    (dolist (n names)
      (should (string-prefix-p "*claude-manager:" n))
      (should-not (string-match-p "^\\*claude:" n)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-name-comes-from-the-session-directory-not-the-current-one
    "T17: with default-directory bound elsewhere, the name still comes from DIR."
  (let ((dir (claude-manager-host-contract--workdir "work/cv-maker"))
        (other (claude-manager-host-contract--workdir "somewhere/else")))
    (should (equal "*claude-manager:cv-maker*"
                   (let ((default-directory (file-name-as-directory other)))
                     (claude-manager-host-eat-test--name
                      (claude-manager-host-eat-test--make) dir))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-never-takes-over-an-existing-buffer-with-the-name
    "T18: a plain buffer already named *claude-manager:cv-maker* keeps its text and mode; the session gets another name."
  (let ((dir (claude-manager-host-contract--workdir "work/cv-maker"))
        (old (get-buffer-create "*claude-manager:cv-maker*")))
    (with-current-buffer old
      (text-mode)
      (insert "precious text"))
    (let* ((h (claude-manager-host-eat-test--start
               (claude-manager-host-eat-test--make) "id" dir nil))
           (new (claude-manager-host-buffer h)))
      (should-not (eq old new))
      (should (string-prefix-p "*claude-manager:cv-maker" (buffer-name new)))
      (should-not (equal "*claude-manager:cv-maker*" (buffer-name new)))
      (should (buffer-live-p old))
      (should (equal "precious text"
                     (claude-manager-host-eat-test--buffer-text old)))
      (with-current-buffer old
        (should (eq 'text-mode major-mode)))
      (should-not (get-buffer-process old)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-keeps-spaces-and-accents-of-the-directory-name
    "T19: dirs `work dir' and `ñandú' appear verbatim in the buffer name."
  (let ((backend (claude-manager-host-eat-test--make)))
    (should (equal "*claude-manager:work dir*"
                   (claude-manager-host-eat-test--name
                    backend (claude-manager-host-contract--workdir "work dir"))))
    (should (equal "*claude-manager:ñandú*"
                   (claude-manager-host-eat-test--name
                    backend (claude-manager-host-contract--workdir "ñandú"))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-label-replaces-the-directory-in-the-name
    "T20: :label \"mac:synapse-platform\" gives *claude-manager:mac:synapse-platform*."
  (should (equal "*claude-manager:mac:synapse-platform*"
                 (claude-manager-host-eat-test--name
                  (claude-manager-host-eat-test--make
                   :label "mac:synapse-platform")
                  (claude-manager-host-contract--workdir "elsewhere")))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-name-is-free-again-after-the-session-is-killed
    "T21: start, kill, start again in the same dir gives the base name, with no suffix."
  (let ((backend (claude-manager-host-eat-test--make))
        (dir (claude-manager-host-contract--workdir "work/cv-maker")))
    (let ((h (claude-manager-host-eat-test--start backend "a" dir nil)))
      (should (equal "*claude-manager:cv-maker*"
                     (buffer-name (claude-manager-host-buffer h))))
      (claude-manager-host-kill h))
    (should (equal "*claude-manager:cv-maker*"
                   (claude-manager-host-eat-test--name backend dir)))))

;;; T30 the default backend

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-is-what-the-default-backend-function-builds
    "T30: after requiring claude-manager, the default function builds eat backends and :program is honored."
  (require 'claude-manager)
  (should claude-manager-default-backend-function)
  (should (eq 'claude-manager-host-eat
              (type-of (funcall claude-manager-default-backend-function))))
  (let ((b (funcall claude-manager-default-backend-function
                    :program claude-manager-host-eat-test-stub)))
    (should (eq 'claude-manager-host-eat (type-of b)))
    (let* ((args (list "--probe" "x y"))
           (h (claude-manager-host-eat-test--start
               b "id" (claude-manager-host-contract--workdir) args))
           (rec (claude-manager-host-contract-recorded b h)))
      (should (equal args (plist-get rec :args))))))

;;; Child Emacs runs (T31, T37)

(defun claude-manager-host-eat-test--child (forms &optional env)
  "Run FORMS (a string) in a batch Emacs; return (STATUS . OUTPUT).
ENV is a list of VAR=VALUE entries added to the child's environment."
  (let ((process-environment (append env process-environment)))
    (with-temp-buffer
      (let ((status (call-process
                     "timeout" nil t nil "90"
                     (expand-file-name invocation-name invocation-directory)
                     "-Q" "--batch"
                     "-L" claude-manager-host-eat-test-root
                     "-L" (directory-file-name claude-manager-test-dir)
                     "--eval" forms)))
        (cons status (buffer-string))))))

(defun claude-manager-host-eat-test--child-result (output)
  "Return the form printed after the marker RESULT: in OUTPUT, or nil."
  (when (string-match "^RESULT: \\(.*\\)$" output)
    (read (match-string 1 output))))

(defconst claude-manager-host-eat-test--child-prelude
  "(progn
     (setq server-socket-dir (make-temp-file \"/tmp/cm-srv-\" t)
           server-name \"cmchild\" server-use-tcp nil)
     (defun cm-child-wait (pred secs)
       (let ((end (+ (float-time) secs)) v)
         (while (and (not (setq v (funcall pred))) (< (float-time) end))
           (accept-process-output nil 0.05))
         v)))"
  "Helper definitions evaluated first in child Emacs processes.")

(ert-deftest claude-manager-host-eat-is-used-when-nothing-chose-a-backend ()
  "T31: with only claude-manager-core loaded and no backend chosen, creating a session uses eat."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-host-contract--workdir "proj"))
           (res (claude-manager-host-eat-test--child
                 (format
                  "(progn %s
                     (require 'claude-manager-core)
                     (setq claude-manager-default-backend-function nil
                           claude-manager-backend nil)
                     (claude-manager-startup)
                     (let* ((status nil)
                            (made nil)
                            (s (condition-case err
                                   (progn
                                     (claude-manager-create
                                      %S
                                      (lambda (st session _err)
                                        (setq status st made session)))
                                     (cm-child-wait (lambda () status) 10)
                                     (and (eq status 'ok) made))
                                 (error (princ (format \"ERROR: %%S\\n\" err)) nil))))
                       (princ (format \"RESULT: %%S\\n\"
                                      (list (and s t)
                                            (and claude-manager-backend
                                                 (type-of claude-manager-backend)))))
                       (kill-emacs 0)))"
                  claude-manager-host-eat-test--child-prelude dir)))
           (result (claude-manager-host-eat-test--child-result (cdr res))))
      (unless result (ert-fail (list "The child Emacs gave no result" res)))
      (should (equal (list t 'claude-manager-host-eat) result)))))

(ert-deftest claude-manager-sessions-run-when-the-old-terminal-package-cannot-be-loaded ()
  "T37: create, open, kill and resume work with the old package unavailable, and it stays unloaded."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((old (intern (concat "claude" "-code")))
           (old-name (symbol-name old))
           (dir (claude-manager-host-contract--workdir "proj"))
           (res (claude-manager-host-eat-test--child
                 (format
                  "(progn %s
                     (advice-add 'require :around
                                 (lambda (f feature &rest r)
                                   (if (eq feature '%s)
                                       (error \"Package %s is not available\")
                                     (apply f feature r))))
                     (require 'claude-manager)
                     (claude-manager-startup)
                     (setq claude-manager-backend
                           (claude-manager-host-eat-create :program %S))
                     (let* ((made-status nil)
                            (resumed-status nil)
                            (made nil)
                            (s (progn
                                 (claude-manager-create
                                  %S
                                  (lambda (st session _err)
                                    (setq made-status st made session)))
                                 (cm-child-wait (lambda () made-status) 10)
                                 (and (eq made-status 'ok) made)))
                            (id (claude-manager-session-id s))
                            (buf (claude-manager-host-buffer
                                  (claude-manager-session-handle s)))
                            (created (and (buffer-live-p buf) t))
                            (opened (progn (switch-to-buffer buf)
                                           (eq buf (window-buffer (selected-window)))))
                            (killed (progn (claude-manager-kill id)
                                           (and (cm-child-wait
                                                 (lambda () (eq 'dead (claude-manager-session-state s)))
                                                 10)
                                                t)))
                            (resumed (progn (claude-manager-resume
                                                    id
                                                    (lambda (st _session _err)
                                                      (setq resumed-status st)))
                                            (and (cm-child-wait
                                                  (lambda ()
                                                    (and (eq resumed-status 'ok)
                                                         (claude-manager-session-handle s)
                                                         (claude-manager-host-live-p
                                                          (claude-manager-session-handle s))))
                                                  10)
                                                 t))))
                       (ignore-errors (claude-manager-kill id))
                       (princ (format \"RESULT: %%S\\n\"
                                      (list created opened killed resumed
                                            (featurep '%s))))
                       (kill-emacs 0)))"
                  claude-manager-host-eat-test--child-prelude old old-name
                  claude-manager-host-eat-test-stub dir old)))
           (result (claude-manager-host-eat-test--child-result (cdr res))))
      (unless result (ert-fail (list "The child Emacs gave no result" res)))
      (should (equal '(t t t t nil) result)))))

(declare-function claude-manager-host-eat--resync-later "claude-manager-host-eat")
(declare-function claude-manager-host-eat--sync-size "claude-manager-host-eat")

(defmacro claude-manager-host-eat-test--recording-sync (var &rest body)
  "Run BODY with `--sync-size' recording (BUFFER . NOW) into VAR, oldest last."
  (declare (indent 1))
  `(let ((,var nil))
     (cl-letf (((symbol-function 'claude-manager-host-eat--sync-size)
                (lambda () (push (cons (current-buffer) (claude-manager-now)) ,var))))
       ,@body)))

(ert-deftest claude-manager-host-eat-resyncs-the-size-after-0.3-and-2-seconds-of-the-fake-clock ()
  "T83: the first sync is due at 0.3 s and the second at 2 s, each inside the terminal buffer."
  (with-timeout (10 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (let ((buf (generate-new-buffer " *cm-resync-test*")))
        (unwind-protect
            (claude-manager-host-eat-test--recording-sync calls
              (claude-manager-host-eat--resync-later buf)
              (claude-manager-test-advance-clock 0.29)
              (should (= 0 (length calls)))
              (claude-manager-test-advance-clock (- (+ 1000.0 0.3) (claude-manager-now)))
              (should (= 1 (length calls)))
              (should (eq buf (car (car calls))))
              (should (< (abs (- 1000.3 (cdr (car calls)))) 1e-6))
              (claude-manager-test-advance-clock (- (+ 1000.0 2) (claude-manager-now)))
              (should (= 2 (length calls)))
              (should (eq buf (car (car calls))))
              (should (< (abs (- 1002.0 (cdr (car calls)))) 1e-6)))
          (kill-buffer buf))))))

(ert-deftest claude-manager-host-eat-resync-of-a-killed-buffer-does-nothing-and-signals-nothing ()
  "T83: a terminal killed before the second sync is due gets no call and no error."
  (with-timeout (10 (ert-fail "hang"))
    (claude-manager-test-with-clock 1000.0
      (let ((buf (generate-new-buffer " *cm-resync-test*")) (messages nil))
        (claude-manager-host-eat-test--recording-sync calls
          (claude-manager-host-eat--resync-later buf)
          (claude-manager-test-advance-clock 0.5)
          (should (= 1 (length calls)))
          (kill-buffer buf)
          (cl-letf (((symbol-function 'message)
                     (lambda (fmt &rest args)
                       (push (and fmt (apply #'format fmt args)) messages))))
            (claude-manager-test-advance-clock 5))
          (should (= 1 (length calls)))
          (should (null messages)))))))

;;; Terminal title (descriptive-session-names, tasks 2.1 and 2.2)

(defun claude-manager-host-eat-test--titles-of (handle)
  "Register a function on HANDLE; return a function giving the titles it got, oldest first."
  (let ((got nil))
    (claude-manager-host-on-title handle (lambda (title) (push title got)))
    (lambda () (reverse got))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-hands-the-terminal-title-to-on-title-exactly-as-the-program-set-it
    "T13: an OSC 0 title reaches the function untouched, with its mark and non-ASCII text."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (titles (claude-manager-host-eat-test--titles-of h)))
    (claude-manager-host-eat-test--emit-title h "✳ Fix parser")
    (should (claude-manager-test-wait-until
             (lambda () (funcall titles))))
    (should (equal '("✳ Fix parser") (funcall titles)))
    (claude-manager-host-eat-test--emit-title h "◑ Ñandú — 日本語")
    (should (claude-manager-test-wait-until
             (lambda () (= 2 (length (funcall titles))))))
    (should (equal '("✳ Fix parser" "◑ Ñandú — 日本語") (funcall titles)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-hands-an-osc-2-window-title-to-on-title-too
    "T14: OSC 2 (window title) also reaches the function."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (titles (claude-manager-host-eat-test--titles-of h)))
    (claude-manager-host-eat-test--emit-title h "✳ Via OSC 2" "title-osc2")
    (should (claude-manager-test-wait-until
             (lambda () (funcall titles))))
    (should (equal '("✳ Via OSC 2") (funcall titles)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-keeps-showing-output-and-running-with-on-title-installed
    "T15: with a function on on-title, the terminal still shows the output and the process lives."
  (let* ((process-environment
          (cons "CM_STUB_TITLE=✳ Visible" process-environment))
         (h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h)))
    (claude-manager-host-on-title h #'ignore)
    (should (claude-manager-host-eat-test--wait-for-text buf "TITLE-DONE"))
    (claude-manager-host-eat-test--emit-title h "✳ Otro")
    (claude-manager-test-settle 0.3)
    (should (claude-manager-host-live-p h))
    (should (eq buf (claude-manager-host-buffer h)))
    (with-current-buffer buf
      (should (derived-mode-p 'eat-mode))
      (should (process-live-p (get-buffer-process buf))))
    (should (claude-manager-host-eat-test--wait-for-text buf "TITLE-DONE"))))

;;; Cursor moves that carry only the row (fix-eat-row-only-cursor)

;; The tests give the process filter exact chunks, as Emacs would after reading
;; them from the program, and compare the screen of the terminal.

(defvar eat-maximum-latency)
(defvar eat-terminal)
(declare-function eat-term-display-beginning "eat")
(declare-function eat-term-end "eat")
(declare-function eat-term-resize "eat")
(declare-function eat-term-make "eat")
(declare-function eat-term-delete "eat")
(declare-function eat-term-process-output "eat")
(declare-function eat-term-redisplay "eat")

(defun claude-manager-host-eat-test--feed (buf &rest chunks)
  "Hand CHUNKS, one call each, to the filter of the process of BUF."
  (let ((claude-manager-idle-output-interval nil) ; no grouping
        (eat-maximum-latency 0)         ; eat draws at once, no timer
        (p (get-buffer-process buf)))
    (dolist (c chunks)
      (funcall (process-filter p) p c))))

(defun claude-manager-host-eat-test--screen (buf)
  "Return ((ROW . TEXT) ...) for the non-blank rows of the terminal of BUF.
ROW counts from 1 and TEXT is trimmed on the right."
  (with-current-buffer buf
    (let ((row 0) (rows nil))
      (dolist (line (split-string (buffer-substring-no-properties
                                   (eat-term-display-beginning eat-terminal)
                                   (eat-term-end eat-terminal))
                                  "\n"))
        (setq row (1+ row))
        (let ((text (string-trim-right line)))
          (unless (string-empty-p text)
            (push (cons row text) rows))))
      (nreverse rows))))

(defun claude-manager-host-eat-test--silent-session ()
  "Start a session whose program prints nothing; return its buffer."
  (let ((h (claude-manager-host-eat-test--start
            (claude-manager-host-eat-test--make) "id"
            (claude-manager-host-contract--workdir) nil)))
    (should (claude-manager-host-eat-test--rec-file h "args" 10))
    (claude-manager-host-buffer h)))

(defun claude-manager-host-eat-test--check (buf chunks expected)
  "Reset the terminal of BUF, feed it CHUNKS and expect the screen EXPECTED."
  (claude-manager-host-eat-test--feed buf "\ec")
  (apply #'claude-manager-host-eat-test--feed buf chunks)
  (ert-info ((format "chunks: %S" chunks))
    (should (equal expected (claude-manager-host-eat-test--screen buf)))))

(defun claude-manager-host-eat-test--whole-and-split (text)
  "Return TEXT as one chunk list, then as every split of it in two."
  (cons (list text)
        (cl-loop for i from 1 below (length text)
                 collect (list (substring text 0 i) (substring text i)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-row-only-cursor-move-writes-at-the-first-column-of-that-row
    "fix-eat-row-only-cursor T1: ESC[50H puts the text on row 50 and leaves the other rows alone."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (eat-term-resize eat-terminal 80 60)))
    (claude-manager-host-eat-test--feed
     buf "\e[?1049h\e[1;1Hone\e[49;1Hprev\e[50HROW50")
    (should (equal '((1 . "one") (49 . "prev") (50 . "ROW50"))
                   (claude-manager-host-eat-test--screen buf)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-row-only-moves-with-h-and-f-reach-the-row-for-any-row-number
    "fix-eat-row-only-cursor T2: ESC[nH and ESC[nf reach row n, column 1, for n past the screen, 1 and 0 too."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (pcase-dolist (`(,sequence ,row) '(("\e[5HX" 5)
                                       ("\e[5fX" 5)
                                       ("\e[12HX" 12)
                                       ("\e[999HX" 24)
                                       ("\e[1HX" 1)
                                       ("\e[0HX" 1)))
      (claude-manager-host-eat-test--check
       buf (list sequence) (list (cons row "X"))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-several-row-only-moves-in-one-read-each-reach-their-row
    "fix-eat-row-only-cursor T3: every row-only move of one chunk is honoured."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (claude-manager-host-eat-test--check
     buf '("\e[2HA\e[4HB\e[6fC") '((2 . "A") (4 . "B") (6 . "C")))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-row-only-move-split-anywhere-lands-like-the-whole-one
    "fix-eat-row-only-cursor T4: split in two at any point, or a character per read, the move reaches row 12."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (dolist (text '("\e[12HX" "\e[12fX"))
      (dolist (chunks (append
                       (cdr (claude-manager-host-eat-test--whole-and-split text))
                       (list (mapcar #'char-to-string text))))
        (claude-manager-host-eat-test--check buf chunks '((12 . "X")))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-held-prefix-that-becomes-another-sequence-is-not-lost
    "fix-eat-row-only-cursor T5: a cut start of a sequence that is not a row-only move still takes effect."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (claude-manager-host-eat-test--check
     buf '("\e[5" ";3HX") '((5 . "  X")))
    (claude-manager-host-eat-test--check
     buf '("\e[3" "1mX") '((1 . "X")))
    (claude-manager-host-eat-test--check
     buf '("abc\e" "7\e[4;4HX\e8Y") '((1 . "abcY") (4 . "   X")))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-text-before-an-incomplete-sequence-shows-at-once
    "fix-eat-row-only-cursor T6: the text ahead of a cut sequence is not held back with it."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (claude-manager-host-eat-test--feed buf "abc\e[5")
    (should (equal '((1 . "abc")) (claude-manager-host-eat-test--screen buf)))
    (claude-manager-host-eat-test--feed buf "HZ")
    (should (equal '((1 . "abc") (5 . "Z"))
                   (claude-manager-host-eat-test--screen buf)))))

(defun claude-manager-host-eat-test--plain-screen (text)
  "Return the screen a terminal of eat alone, with no process, shows for TEXT."
  (with-temp-buffer
    (setq-local eat-terminal (eat-term-make (current-buffer) (point)))
    (unwind-protect
        (progn
          (eat-term-process-output eat-terminal text)
          (eat-term-redisplay eat-terminal)
          (claude-manager-host-eat-test--screen (current-buffer)))
      (eat-term-delete eat-terminal))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-other-cursor-and-private-sequences-act-as-in-plain-eat
    "fix-eat-row-only-cursor T7: sequences other than a row-only move do what they always did.
This holds whatever `case-fold-search' is: ESC[nF and ESC[nh are not ESC[nf
and ESC[nH."
  (let ((buf (claude-manager-host-eat-test--silent-session))
        ;; The one-parameter F is compared with eat alone, not with a fixed
        ;; row: eat 0.9.4 moves down where the standard says up.
        (previous-line "\e[5;5H\e[2FX"))
    (dolist (fold '(nil t))
      (let ((case-fold-search fold))
        (ert-info ((format "case-fold-search: %S" fold))
          (pcase-dolist (`(,text ,row ,column) '(("\e[3;3H\e[HX" 1 1)
                                                 ("\e[5;3HX" 5 3)
                                                 ("\e[;7HX" 1 7)
                                                 ("\e[5;HX" 5 1)
                                                 ("\e[3;3H\e[?5HX" 3 3)
                                                 ("\e[3;3H\e[5GX" 3 5)
                                                 ("\e[5dX" 5 1)
                                                 ("\e[3;3H\e[2CX" 3 5)))
            (dolist (chunks (claude-manager-host-eat-test--whole-and-split text))
              (claude-manager-host-eat-test--check
               buf chunks
               (list (cons row (concat (make-string (1- column) ?\s) "X"))))))
          (let ((plain (claude-manager-host-eat-test--plain-screen
                        previous-line)))
            (should plain)
            (dolist (chunks (claude-manager-host-eat-test--whole-and-split
                             previous-line))
              (claude-manager-host-eat-test--check buf chunks plain)))
          ;; ESC[4h turns insert mode on: X pushes "abc" to the right.
          (dolist (chunks (claude-manager-host-eat-test--whole-and-split
                           "abc\e[1;1H\e[4hX"))
            (claude-manager-host-eat-test--check
             buf chunks '((1 . "Xabc")))))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-accented-text-around-row-only-moves-stays-intact
    "fix-eat-row-only-cursor T8: non-ASCII text around row-only moves arrives whole, wherever a read ends."
  (let ((buf (claude-manager-host-eat-test--silent-session)))
    (dolist (chunks (claude-manager-host-eat-test--whole-and-split
                     "ñandú\e[3H— é\e[5H✳"))
      (claude-manager-host-eat-test--check
       buf chunks '((1 . "ñandú") (3 . "— é") (5 . "✳"))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-title-split-between-reads-still-reaches-on-title
    "fix-eat-row-only-cursor T9: a title cut across reads, next to a row-only move, reaches on-title."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (titles (claude-manager-host-eat-test--titles-of h))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--rec-file h "args" 10))
    (claude-manager-host-eat-test--feed
     buf "\e]0;✳ Ti" "tle\e" "\\\e[3HX" "\e]0;two\a")
    (should (equal '("✳ Title" "two") (funcall titles)))
    (should (equal '((3 . "X")) (claude-manager-host-eat-test--screen buf)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-sequence-cut-in-one-session-does-not-leak-into-another
    "fix-eat-row-only-cursor T10: what one session has pending never reaches the output of another."
  (let ((a (claude-manager-host-eat-test--silent-session))
        (b (claude-manager-host-eat-test--silent-session)))
    (claude-manager-host-eat-test--feed a "\e[5")
    (claude-manager-host-eat-test--feed b "HB")
    (claude-manager-host-eat-test--feed a "HA")
    (should (equal '((1 . "HB")) (claude-manager-host-eat-test--screen b)))
    (should (equal '((5 . "A")) (claude-manager-host-eat-test--screen a)))))

(defconst claude-manager-host-eat-test--child-terminal-helpers
  "(require 'eat)
   (defun cm-child-plain (name stub)
     (let ((buf (generate-new-buffer name)))
       (with-current-buffer buf
         (eat-mode)
         (eat-exec buf name stub nil nil))
       (let ((args (expand-file-name
                    (format \"stub-rec/%d/args\"
                            (process-id (get-buffer-process buf)))
                    (getenv \"HOME\"))))
         (unless (cm-child-wait (lambda () (file-exists-p args)) 10)
           (error \"The stub of %s did not start\" name)))
       buf))
   (defun cm-child-screen (buf)
     (with-current-buffer buf
       (let ((row 0) (rows nil))
         (dolist (line (split-string (buffer-substring-no-properties
                                      (eat-term-display-beginning eat-terminal)
                                      (eat-term-end eat-terminal))
                                     \"\\n\"))
           (setq row (1+ row))
           (unless (string-match-p \"\\\\`[ \\t]*\\\\'\" line)
             (push (cons row (replace-regexp-in-string \" +\\\\'\" \"\" line))
                   rows)))
         (nreverse rows))))
   (defun cm-child-screens (buf)
     (mapcar (lambda (chunks)
               (let ((eat-maximum-latency 0)
                     (p (get-buffer-process buf)))
                 (dolist (c (cons \"\\ec\" chunks))
                   (funcall (process-filter p) p c))
                 (cm-child-screen buf)))
             '((\"\\e[5HX\") (\"\\e[5\" \"HX\") (\"\\e[5;3HX\"))))"
  "Plain eat terminals and their screens, for a child Emacs.")

(ert-deftest claude-manager-host-eat-plain-eat-terminals-behave-the-same-with-sessions-alive ()
  "fix-eat-row-only-cursor T11: a terminal that is not a session reads its output as without claude-manager."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-host-contract--workdir "proj"))
           (res (claude-manager-host-eat-test--child
                 (format
                  "(progn %s
                     %s
                     (when (featurep 'claude-manager-host-eat)
                       (error \"The backend was loaded too early\"))
                     (let* ((old (cm-child-plain \"*plain-old*\" %S))
                            (before (cm-child-screens old)))
                       (require 'claude-manager-host-eat)
                       (let* ((handle (claude-manager-host-start
                                       (claude-manager-host-eat-create :program %S)
                                       \"id\" %S nil))
                              (same (cm-child-screens old))
                              (new (cm-child-screens
                                    (cm-child-plain \"*plain-new*\" %S)))
                              (live (claude-manager-host-live-p handle)))
                         (claude-manager-host-kill handle)
                         (princ (format \"RESULT: %%S\\n\"
                                        (let ((print-escape-newlines t))
                                          (list live before same new))))
                         (kill-emacs 0))))"
                  claude-manager-host-eat-test--child-prelude
                  claude-manager-host-eat-test--child-terminal-helpers
                  claude-manager-host-eat-test-stub
                  claude-manager-host-eat-test-stub dir
                  claude-manager-host-eat-test-stub)))
           (result (claude-manager-host-eat-test--child-result (cdr res))))
      (unless result (ert-fail (list "The child Emacs gave no result" res)))
      (pcase-let ((`(,live ,before ,same ,new) result))
        (should live)
        (should (= 3 (length before)))
        (should (cl-every #'consp before))
        (should (equal before same))
        (should (equal before new))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-the-first-output-of-a-program-already-honours-row-only-moves
    "fix-eat-row-only-cursor T12: what the program prints as soon as it starts lands on its row."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-create :program "sh") "id"
             (claude-manager-host-contract--workdir)
             (list "-c" "printf '\\033[?1049h\\033[20HROW-ñ'; exec sleep 60")))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--wait-for-text buf "ROW-ñ"))
    (should (equal '((20 . "ROW-ñ"))
                   (claude-manager-host-eat-test--screen buf)))))

;;; No redisplay work left over (fix-eat-redundant-redisplays)
;;
;; eat's own timers are found by difference against a snapshot of
;; `timer-list', never by the names of its functions.

(defun claude-manager-host-eat-test--timers-since (snapshot)
  "Seconds until due of each timer in `timer-list' that is not in SNAPSHOT."
  (mapcar (lambda (timer)
            (float-time (time-subtract (timer--time timer) nil)))
          (cl-set-difference timer-list snapshot)))

(defun claude-manager-host-eat-test--due-within-a-minute (snapshot)
  "Those of `--timers-since' SNAPSHOT that are due within 60 seconds."
  (cl-remove-if-not (lambda (secs) (< secs 60))
                    (claude-manager-host-eat-test--timers-since snapshot)))

(defun claude-manager-host-eat-test--drawn-p (buf text)
  "Non-nil when TEXT is in the buffer BUF."
  (and (string-search text (claude-manager-host-eat-test--buffer-text buf)) t))

(defun claude-manager-host-eat-test--read (buf string)
  "Hand STRING to the process filter of BUF, as if Emacs had just read it."
  (let ((proc (get-buffer-process buf)))
    (funcall (process-filter proc) proc string)))

(defun claude-manager-host-eat-test--start-silent ()
  "Start a session; return its buffer once the stub waits without printing."
  (let ((h (claude-manager-host-eat-test--start
            (claude-manager-host-eat-test--make) "id"
            (claude-manager-host-contract--workdir) nil)))
    (should (claude-manager-host-eat-test--rec-file h "args"))
    (claude-manager-host-buffer h)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-output-is-in-the-buffer-when-the-read-that-brought-it-ends
    "redisplay T1: with grouping off, what Emacs reads from the pty is in the buffer as soon as the filter returns."
  (let ((claude-manager-idle-output-interval nil)
        (eat-minimum-latency 5)
        (eat-maximum-latency 10)
        (process-environment (cons "CM_STUB_FLOOD=5" process-environment)))
    (let* ((h (claude-manager-host-eat-test--start
               (claude-manager-host-eat-test--make) "id"
               (claude-manager-host-contract--workdir) nil))
           (buf (claude-manager-host-buffer h))
           (read "")
           (at-read nil))
      (add-function
       :after (process-filter (get-buffer-process buf))
       (lambda (_proc string)
         (setq read (concat read string))
         (when (and (not at-read) (string-search "FLOOD-END" read))
           (setq at-read
                 (if (string-search
                      "FLOOD-END"
                      (claude-manager-host-eat-test--buffer-text buf))
                     'in-the-buffer
                   'not-in-the-buffer)))))
      (should (claude-manager-test-wait-until (lambda () at-read) 15))
      (should (eq 'in-the-buffer at-read)))))

(defun claude-manager-host-eat-test--check-drawn-at-once (buf)
  "Feed BUF some output; check it is drawn and no drawing is left for later."
  (let ((snapshot (copy-sequence timer-list)))
    (claude-manager-host-eat-test--read buf "HELLO")
    (let ((shown (and (string-search
                       "HELLO" (claude-manager-host-eat-test--buffer-text buf))
                      t))
          (due (claude-manager-host-eat-test--due-within-a-minute snapshot)))
      (should (equal '(:shown t :timers-due nil)
                     (list :shown shown :timers-due due))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-visible-session-draws-output-at-once-and-leaves-nothing-pending
    "redisplay T2: with grouping off and the buffer in a window, output is drawn when read and no timer follows."
  (let ((claude-manager-idle-output-interval nil)
        (buf (claude-manager-host-eat-test--start-silent)))
    (save-window-excursion
      (switch-to-buffer buf)
      (should (get-buffer-window buf t))
      (claude-manager-host-eat-test--check-drawn-at-once buf))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-hidden-session-draws-output-at-once-and-leaves-nothing-pending
    "redisplay T3: with grouping off and the buffer in no window, output is drawn when read and no timer follows."
  (let ((claude-manager-idle-output-interval nil)
        (buf (claude-manager-host-eat-test--start-silent)))
    (should-not (get-buffer-window buf t))
    (claude-manager-host-eat-test--check-drawn-at-once buf)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-quiet-session-has-no-timer-due-soon-after-its-output
    "redisplay T4: once real output is drawn, nothing is due within a minute, whatever the global correction delay."
  (claude-manager-test-with-clock 1000.0
    (let* ((eat-shell-prompt-annotation-correction-delay 5)
           (process-environment (cons "CM_STUB_FLOOD=5" process-environment))
           (snapshot (copy-sequence timer-list))
           (h (claude-manager-host-eat-test--start
               (claude-manager-host-eat-test--make) "id"
               (claude-manager-host-contract--workdir) nil))
           (buf (claude-manager-host-buffer h)))
      (should (claude-manager-test-wait-until
               (lambda ()
                 (and (claude-manager-host-eat-test--drawn-p buf "FLOOD-END")
                      (not (claude-manager-host-eat-test--due-within-a-minute
                            snapshot))))
               15)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-output-split-into-reads-ends-up-the-same-as-whole
    "redisplay T5: a long output fed one character at a time leaves the same text as fed whole."
  (let* ((output
          (concat
           "\e[2J\e[H"
           (mapconcat (lambda (i)
                        (format "\e[3%dmlínea %d ñandú 日本語 ✳\e[0m\r\n" (% i 8) i))
                      (number-sequence 1 60) "")
           "\e[10;5HMID\e[K"
           "\e[24;1HEND-MARK"))
         (whole (claude-manager-host-eat-test--start-silent))
         (split (claude-manager-host-eat-test--start-silent)))
    (claude-manager-host-eat-test--read whole output)
    (mapc (lambda (char)
            (claude-manager-host-eat-test--read split (string char)))
          output)
    (should (claude-manager-host-eat-test--wait-for-text whole "END-MARK"))
    (should (claude-manager-host-eat-test--wait-for-text split "END-MARK"))
    (should (string-search "MID" (claude-manager-host-eat-test--buffer-text whole)))
    (should (equal (claude-manager-host-eat-test--buffer-text whole)
                   (claude-manager-host-eat-test--buffer-text split)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-plain-eat-terminals-keep-the-configured-latency
    "redisplay T6: beside a live session, a plain eat buffer still waits the user's latency to draw."
  (let* ((eat-minimum-latency 5)
         (eat-maximum-latency 10)
         (eat-shell-prompt-annotation-correction-delay 7)
         (session (claude-manager-host-eat-test--start-silent))
         (buf (generate-new-buffer "*cm-test-plain-eat-latency*")))
    (with-current-buffer buf
      (eat-mode)
      (eat-exec buf "plain" "sleep" nil '("30")))
    (should (process-live-p (get-buffer-process session)))
    (let ((snapshot (copy-sequence timer-list)))
      (claude-manager-host-eat-test--read buf "HELLO")
      (should-not (string-search
                   "HELLO" (claude-manager-host-eat-test--buffer-text buf)))
      (let ((new (claude-manager-host-eat-test--timers-since snapshot)))
        (should (= 1 (length new)))
        (should (< 4 (car new) 5.1))))))

;;; Environment of the launched process (ignore-background-copy-events)

(defun claude-manager-host-eat-test--environment-seen ()
  "Start a `sh' session; return \"JOB-DIR|CM_KEEP|HOME\" as its process saw them.
JOB-DIR is \"unset\" when CLAUDE_JOB_DIR is not in its environment."
  (let ((out (expand-file-name "environment-seen" (getenv "HOME"))))
    (claude-manager-host-eat-test--start
     (claude-manager-host-eat-create :program "sh")
     "id" (claude-manager-host-contract--workdir)
     (list "-c"
           (concat "printf %s \"${CLAUDE_JOB_DIR-unset}|$CM_KEEP|$HOME\" >\"$1.tmp\""
                   " && mv \"$1.tmp\" \"$1\"; exec sleep 60")
           "sh" out))
    (should (claude-manager-test-wait-until (lambda () (file-exists-p out))))
    (with-temp-buffer
      (insert-file-contents out)
      (buffer-string))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-process-does-not-get-claude-job-dir-and-emacs-keeps-it
    "background-copy T5: the process lacks CLAUDE_JOB_DIR, keeps the rest; Emacs's environment is unchanged."
  (let* ((process-environment
          (append (list "CLAUDE_JOB_DIR=/tmp/jobs/abc" "CM_KEEP=kept")
                  process-environment))
         (before (copy-sequence process-environment)))
    (should (equal (concat "unset|kept|" (getenv "HOME"))
                   (claude-manager-host-eat-test--environment-seen)))
    (should (equal "/tmp/jobs/abc" (getenv "CLAUDE_JOB_DIR")))
    (should (equal before process-environment))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-process-does-not-get-a-buffer-local-claude-job-dir
    "background-copy T7: nor when it comes from a buffer-local environment of the terminal buffer."
  (let ((eat-mode-hook
         (list (lambda ()
                 (setq-local process-environment
                             (append (list "CLAUDE_JOB_DIR=/tmp/jobs/abc"
                                           "CM_KEEP=kept")
                                     process-environment))))))
    (should (equal (concat "unset|kept|" (getenv "HOME"))
                   (claude-manager-host-eat-test--environment-seen)))))

;;; Output grouped while idle (batch-idle-terminal-output)
;;
;; The idle rig: a fake clock, which dates the last input and holds the resync
;; timers, and an interval of 30 s, so no timer of eat fires by itself.  Output
;; is handed to the process filter; "drawn" means it is in the buffer.  A test
;; that expects output at once first checks, in the same state, that plain
;; output is not drawn: without that control it would pass with no grouping.
;; A reply to a terminal query is input too, so the clock moves 2 s after any
;; input or query before the session counts as idle again.

(declare-function eat-term-parameter "eat")
(declare-function eat-term-send-string "eat")
(declare-function eat-term-display-cursor "eat")
(declare-function eat--send-input "eat")

(defun claude-manager-host-eat-test--flush ()
  "Draw what the sessions still have pending, while their programs live.
A query left pending would be answered from the sentinel of eat, to a dead
process, and that error ends a batch Emacs instead of failing the test."
  (let ((claude-manager-idle-output-interval nil))
    (dolist (handle claude-manager-host-contract--started)
      (when-let* ((buf (claude-manager-host-buffer handle)))
        (claude-manager-host-eat-test--read buf "")))))

(defmacro claude-manager-host-eat-test--idle-deftest (name doc &rest body)
  "Define test NAME with DOC running BODY in the idle rig."
  (declare (indent 2))
  `(claude-manager-host-eat-test--deftest ,name ,doc
     (claude-manager-test-with-clock 1000.0
       (let ((claude-manager-idle-output-interval 30))
         (unwind-protect (progn ,@body)
           (claude-manager-host-eat-test--flush))))))

(defun claude-manager-host-eat-test--later (secs)
  "Move the fake clock SECS forward without firing any timer."
  (claude-manager-test-set-clock (+ (claude-manager-now) secs)))

(defun claude-manager-host-eat-test--new-timers (snapshot)
  "Timers of `timer-list' not in SNAPSHOT, without the undo boundary of Emacs.
Emacs adds that one when the sentinel of eat writes in the buffer; it is not a
timer of the terminal."
  (cl-remove 'undo-auto--boundary-timer
             (cl-set-difference timer-list snapshot)
             :key #'timer--function))

(defun claude-manager-host-eat-test--soon (snapshot)
  "Those of `--new-timers' since SNAPSHOT due within 60 seconds."
  (cl-remove-if-not
   (lambda (timer) (< (float-time (time-subtract (timer--time timer) nil)) 60))
   (claude-manager-host-eat-test--new-timers snapshot)))

(defun claude-manager-host-eat-test--fire-pending (snapshot)
  "Run now the timers added since SNAPSHOT that are due within 60 seconds."
  (mapc #'timer-event-handler (claude-manager-host-eat-test--soon snapshot)))

(defun claude-manager-host-eat-test--idle-read (buf text &optional marker)
  "Read TEXT in BUF and require that it is not drawn yet (the idle control).
MARKER is the text to look for when TEXT holds escape sequences."
  (claude-manager-host-eat-test--read buf text)
  (let ((shown (or marker text)))
    (ert-info ((format "idle control: %S must not be drawn yet" shown))
      (should-not (claude-manager-host-eat-test--drawn-p buf shown)))))

(defun claude-manager-host-eat-test--recorder-buffer ()
  "Start a session on the key recorder and return its buffer."
  (claude-manager-host-buffer
   (cadr (claude-manager-host-eat-test--start-recorder))))

(defun claude-manager-host-eat-test--record-inputs (buf)
  "Record what the terminal of BUF sends to its program from now on.
Return a function giving what was sent since its last call, oldest first."
  (let ((sent nil))
    (with-current-buffer buf
      (let ((send (eat-term-parameter eat-terminal 'input-function)))
        (setf (eat-term-parameter eat-terminal 'input-function)
              (lambda (terminal input)
                (push input sent)
                (funcall send terminal input)))))
    (lambda () (prog1 (nreverse sent) (setq sent nil)))))

(defconst claude-manager-host-eat-test--padding
  (apply #'concat (make-list 20 "\e[0m"))
  "Output that draws nothing, longer than any terminal query.")

(defun claude-manager-host-eat-test--clear (buf)
  "Erase the terminal of BUF and its scrollback, and make the session idle."
  (let ((claude-manager-idle-output-interval nil))
    (claude-manager-host-eat-test--read
     buf (concat claude-manager-host-eat-test--padding "\ec\e[3J")))
  (claude-manager-host-eat-test--later 2))

(defun claude-manager-host-eat-test--send-events (buf &rest events)
  "Hand EVENTS to the key lookup with BUF shown and selected."
  (save-window-excursion
    (switch-to-buffer buf)
    (dolist (event events)
      (execute-kbd-macro
       (vector (list event (list (selected-window) (point) '(0 . 0) 0)))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-idle-output-waits-for-one-timer-whether-the-buffer-is-shown-or-not
    "batch-idle T1: idle output is not drawn; one timer draws it and leaves nothing pending."
  (dolist (shown '(nil t))
    (let ((buf (claude-manager-host-eat-test--start-silent)))
      (save-window-excursion
        (when shown (switch-to-buffer buf))
        (ert-info ((format "buffer shown: %S" shown))
          (should (eq shown (and (get-buffer-window buf t) t)))
          (let ((snapshot (copy-sequence timer-list)))
            (claude-manager-host-eat-test--idle-read buf "HELLO")
            (should (= 1 (length (claude-manager-host-eat-test--soon snapshot))))
            (claude-manager-host-eat-test--fire-pending snapshot)
            (should (claude-manager-host-eat-test--drawn-p buf "HELLO"))
            (should-not (claude-manager-host-eat-test--soon snapshot))))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-idle-output-waits-two-tenths-of-a-second-by-default
    "batch-idle T2: the option is a custom variable of default 0.2, and that is what idle output waits."
  (should (boundp 'claude-manager-idle-output-interval))
  (should (custom-variable-p 'claude-manager-idle-output-interval))
  (should (equal 0.2 (default-value 'claude-manager-idle-output-interval)))
  (claude-manager-test-with-clock 1000.0
    (let ((buf (claude-manager-host-eat-test--start-silent))
          (snapshot (copy-sequence timer-list))
          (before (float-time)))
      (claude-manager-host-eat-test--read buf "HELLO")
      (let ((after (float-time))
            (pending (claude-manager-host-eat-test--soon snapshot)))
        (should-not (claude-manager-host-eat-test--drawn-p buf "HELLO"))
        (should (= 1 (length pending)))
        (let ((due (float-time (timer--time (car pending)))))
          (should (<= (+ before 0.2 -0.001) due (+ after 0.2 0.001))))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-idle-reads-within-one-interval-do-not-postpone-the-drawing
    "batch-idle T3: later reads keep the timer of the first; it draws them all, in order, in one update."
  (let ((buf (claude-manager-host-eat-test--start-silent))
        (updates 0))
    (with-current-buffer buf
      (add-hook 'eat-update-hook (lambda () (setq updates (1+ updates))) nil t))
    (let ((snapshot (copy-sequence timer-list)))
      (claude-manager-host-eat-test--idle-read buf "F1")
      (let ((first (float-time)))
        (sleep-for 0.05)
        (claude-manager-host-eat-test--read buf "F2")
        (sleep-for 0.05)
        (claude-manager-host-eat-test--read buf "F3")
        (let ((pending (claude-manager-host-eat-test--soon snapshot)))
          (should (= 1 (length pending)))
          (should (<= (float-time (timer--time (car pending)))
                      (+ first 30 0.001)))
          (should (= 0 updates))
          (claude-manager-host-eat-test--fire-pending snapshot)
          (should (claude-manager-host-eat-test--drawn-p buf "F1F2F3"))
          (should (= 1 updates)))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-an-animated-indicator-is-drawn-about-once-per-interval
    "batch-idle T4: 20 frames 50 ms apart give at most one update per 0.2 s, and the last one shows."
  (let* ((start (float-time))
         (h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-create :program "sh") "id"
             (claude-manager-host-contract--workdir)
             (list "-c" (concat "i=1; while [ $i -le 20 ]; do"
                                " printf '\\rframe-%02d' $i; sleep 0.05;"
                                " i=$((i+1)); done; exec sleep 60"))))
         (buf (claude-manager-host-buffer h))
         (updates 0))
    (with-current-buffer buf
      (add-hook 'eat-update-hook (lambda () (setq updates (1+ updates))) nil t))
    (should (claude-manager-test-wait-until
             (lambda () (claude-manager-host-eat-test--drawn-p buf "frame-20"))
             15))
    (let ((bound (+ (/ (- (float-time) start) 0.2) 2)))
      (should (<= updates bound)))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-key-makes-the-echo-and-the-pending-output-show-at-once
    "batch-idle T5: after a, C-g or S-RET, the next read draws what was pending and then itself."
  (let ((buf (claude-manager-host-eat-test--recorder-buffer)))
    (dolist (key '("a" "C-g" "S-<return>"))
      (ert-info ((format "key: %s" key))
        (claude-manager-host-eat-test--clear buf)
        (let ((snapshot (copy-sequence timer-list)))
          (claude-manager-host-eat-test--idle-read buf "PEND")
          (claude-manager-host-eat-test--send-keys buf key)
          (claude-manager-host-eat-test--read buf "ECHO")
          (should (claude-manager-host-eat-test--drawn-p buf "PENDECHO"))
          (should-not (claude-manager-host-eat-test--soon snapshot)))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-paste-or-a-click-makes-the-answer-show-at-once
    "batch-idle T6: after C-y, a mouse button or the wheel, the next read is drawn with what was pending."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf))
         (kill-ring nil)
         (kill-ring-yank-pointer nil)
         (interprogram-cut-function nil)
         (interprogram-paste-function nil))
    (kill-new "PASTED")
    (dolist (input '(paste down-mouse-1 mouse-1 wheel-up))
      (ert-info ((format "input: %s" input))
        (claude-manager-host-eat-test--clear buf)
        ;; The program asks for mouse reports, in SGR encoding.
        (let ((claude-manager-idle-output-interval nil))
          (claude-manager-host-eat-test--read buf "\e[?1000h\e[?1006h"))
        (let ((snapshot (copy-sequence timer-list)))
          (claude-manager-host-eat-test--idle-read buf "PEND")
          (funcall sent)
          (if (eq input 'paste)
              (claude-manager-host-eat-test--send-keys buf "C-y")
            (claude-manager-host-eat-test--send-events buf input))
          ;; Premise: the event did reach the program.
          (should (funcall sent))
          (claude-manager-host-eat-test--read buf "ECHO")
          (should (claude-manager-host-eat-test--drawn-p buf "PENDECHO"))
          (should-not (claude-manager-host-eat-test--soon snapshot)))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-an-echo-read-while-the-key-is-still-being-sent-shows-at-once
    "batch-idle T7: eat reads output inside the send; an echo read there is drawn."
  (let ((buf (claude-manager-host-eat-test--recorder-buffer))
        (echoed nil))
    (claude-manager-host-eat-test--idle-read buf "PEND")
    (cl-letf (((symbol-function 'eat--send-string)
               (lambda (_process _string)
                 (setq echoed t)
                 (claude-manager-host-eat-test--read buf "ECHO"))))
      (claude-manager-host-eat-test--send-keys buf "a"))
    (should echoed)
    (should (claude-manager-host-eat-test--drawn-p buf "PENDECHO"))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-output-is-grouped-again-a-second-after-the-last-input
    "batch-idle T8: output is drawn at once up to a second after the last input, and grouped later."
  (let ((buf (claude-manager-host-eat-test--recorder-buffer)))
    (claude-manager-host-eat-test--idle-read buf "IDLE")
    (claude-manager-host-eat-test--send-keys buf "a")
    (claude-manager-test-set-clock 1000.99)
    (claude-manager-host-eat-test--read buf "SOON")
    (should (claude-manager-host-eat-test--drawn-p buf "SOON"))
    (claude-manager-test-set-clock 1001.01)
    (claude-manager-host-eat-test--idle-read buf "LATE")
    (claude-manager-host-eat-test--send-keys buf "a")
    (claude-manager-test-set-clock 1001.9)
    (claude-manager-host-eat-test--read buf "AGAIN")
    (should (claude-manager-host-eat-test--drawn-p buf "LATEAGAIN"))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-typing-in-one-session-leaves-another-one-grouped
    "batch-idle T9: a key in one session draws its output at once, not that of another."
  (let ((a (claude-manager-host-eat-test--recorder-buffer))
        (b (claude-manager-host-eat-test--recorder-buffer)))
    (claude-manager-host-eat-test--idle-read a "IDLE-A")
    (claude-manager-host-eat-test--send-keys a "a")
    (claude-manager-host-eat-test--read a "ECHO-A")
    (should (claude-manager-host-eat-test--drawn-p a "ECHO-A"))
    (claude-manager-host-eat-test--idle-read b "OUT-B")))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-changing-the-option-applies-to-a-session-already-open
    "batch-idle T10: nil or 0 draw the next read at once, pending output first; a number groups again."
  (let ((buf (claude-manager-host-eat-test--start-silent)))
    (claude-manager-host-eat-test--idle-read buf "P1")
    (setq claude-manager-idle-output-interval nil)
    (claude-manager-host-eat-test--read buf "P2")
    (should (claude-manager-host-eat-test--drawn-p buf "P1P2"))
    (setq claude-manager-idle-output-interval 30)
    (claude-manager-host-eat-test--idle-read buf "P3")
    (setq claude-manager-idle-output-interval 0)
    (claude-manager-host-eat-test--read buf "P4")
    (should (claude-manager-host-eat-test--drawn-p buf "P1P2P3P4"))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-grouping-leaves-other-terminals-and-the-global-latencies-alone
    "batch-idle T11: idle, input and query reads change no global latency, nor a plain eat buffer."
  (let* ((options '(eat-minimum-latency eat-maximum-latency))
         (toplevel (mapcar #'default-toplevel-value options)))
    (let ((eat-minimum-latency 5)
          (eat-maximum-latency 10)
          (session (claude-manager-host-eat-test--recorder-buffer))
          (plain (generate-new-buffer "*cm-test-plain-eat-idle*")))
      (let ((sent (claude-manager-host-eat-test--record-inputs session)))
        (claude-manager-host-eat-test--idle-read session "IDLE")
        (claude-manager-host-eat-test--send-keys session "a")
        (claude-manager-host-eat-test--read session "ECHO")
        (should (claude-manager-host-eat-test--drawn-p session "ECHO"))
        (claude-manager-host-eat-test--later 2)
        (funcall sent)
        (claude-manager-host-eat-test--read session "\e[5n")
        (should (equal '("\e[0n") (funcall sent))))
      (should (equal '(5 10) (mapcar #'default-value options)))
      (should (equal toplevel (mapcar #'default-toplevel-value options)))
      (with-current-buffer plain
        (eat-mode)
        (eat-exec plain "plain" "sleep" nil '("30")))
      (let ((snapshot (copy-sequence timer-list)))
        (claude-manager-host-eat-test--read plain "HELLO")
        (should-not (claude-manager-host-eat-test--drawn-p plain "HELLO"))
        (let ((new (claude-manager-host-eat-test--timers-since snapshot)))
          (should (= 1 (length new)))
          (should (< 4 (car new) 5.1))))
      (with-current-buffer plain
        (should (eq #'eat--send-input
                    (eat-term-parameter eat-terminal 'input-function)))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-value-that-is-not-an-interval-draws-output-at-once
    "batch-idle T27: a string, t, a symbol or a negative number draw at once; a number groups again."
  (let ((got
         (cl-loop
          for value in '("0.2" t often -1)
          collect
          (let ((buf (claude-manager-host-eat-test--start-silent))
                (signalled nil))
            (claude-manager-host-eat-test--idle-read buf "PEND")
            ;; `setq', as `setopt' only warns about a value of the wrong type.
            (setq claude-manager-idle-output-interval value)
            (condition-case err
                (claude-manager-host-eat-test--read buf "ODD")
              (error (setq signalled (car err))))
            (let ((drawn (claude-manager-host-eat-test--drawn-p buf "PENDODD")))
              (setq claude-manager-idle-output-interval 30)
              (claude-manager-host-eat-test--read buf "MORE")
              (list value
                    :signalled signalled
                    :drawn-at-once drawn
                    :grouped-again
                    (not (claude-manager-host-eat-test--drawn-p buf "MORE"))))))))
    (should (equal (cl-loop for value in '("0.2" t often -1)
                            collect (list value :signalled nil
                                          :drawn-at-once t :grouped-again t))
                   got))))

;;; Terminal queries of an idle session

(defconst claude-manager-host-eat-test--queries
  (append
   '(("\e[5n" . "\\`\e\\[0n\\'")
     ("\e[6n" . "\\`\e\\[[0-9]+;[0-9]+R\\'")
     ("\e[c" . "\\`\e\\[\\?12;4c\\'")
     ("\e[0c" . "\\`\e\\[\\?12;4c\\'")
     ("\e[>c" . "\\`\e\\[>0;0;0c\\'")
     ("\e[>0c" . "\\`\e\\[>0;0;0c\\'")
     ("\e[?1;1;0S" . "\\`\e\\[\\?1;")
     ("\e[?2;1;0S" . "\\`\e\\[\\?2;"))
   (cl-loop for (body . prefix) in '(("10;?" . "\\`\e\\]10;")
                                     ("11;?" . "\\`\e\\]11;")
                                     ("52;c;?" . "\\`\e\\]52;")
                                     ("52;;?" . "\\`\e\\]52;"))
            append (list (cons (concat "\e]" body "\a") prefix)
                         (cons (concat "\e]" body "\e\\") prefix))))
  "Every kind of query eat 0.9.4 answers, with a regexp its reply matches.")

(defun claude-manager-host-eat-test--reference-reply (buf sent before query)
  "Return what BUF sends for QUERY, read after BEFORE with grouping off.
SENT is the function of `--record-inputs'."
  (claude-manager-host-eat-test--clear buf)
  (funcall sent)
  (let ((claude-manager-idle-output-interval nil))
    (claude-manager-host-eat-test--read buf (concat before query)))
  (prog1 (funcall sent)
    (claude-manager-host-eat-test--later 2)))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-terminal-query-is-answered-when-read-even-when-idle
    "batch-idle T12: each query is answered once during its read, and the pending output is drawn."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf)))
    (pcase-dolist (`(,query . ,reply) claude-manager-host-eat-test--queries)
      (ert-info ((format "query: %S" query))
        (let ((expected (claude-manager-host-eat-test--reference-reply
                         buf sent "abc" query)))
          (should (= 1 (length expected)))
          (should (string-match-p reply (car expected)))
          (claude-manager-host-eat-test--clear buf)
          (claude-manager-host-eat-test--idle-read buf "abc")
          (funcall sent)
          (claude-manager-host-eat-test--read buf (concat query "xyz"))
          (should (equal expected (funcall sent)))
          (should (claude-manager-host-eat-test--drawn-p buf "abc")))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-query-split-in-two-reads-is-answered-with-the-second
    "batch-idle T13: split at any point, each query is answered once, no later than its last read."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf))
         ;; Longer than any query: a tail must come from the end of the read.
         (before (concat claude-manager-host-eat-test--padding "abc")))
    (pcase-dolist (`(,query . ,reply) claude-manager-host-eat-test--queries)
      (let ((expected (claude-manager-host-eat-test--reference-reply
                       buf sent (concat "k" before) query)))
        (ert-info ((format "query: %S" query))
          (should (= 1 (length expected)))
          (should (string-match-p reply (car expected))))
        (cl-loop
         for i from 1 below (length query) do
         (ert-info ((format "query %S split at %d" query i))
           (claude-manager-host-eat-test--clear buf)
           (claude-manager-host-eat-test--idle-read buf "k")
           (funcall sent)
           (claude-manager-host-eat-test--read
            buf (concat before (substring query 0 i)))
           (claude-manager-host-eat-test--read buf (substring query i))
           (should (equal expected (funcall sent)))))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-query-next-to-a-held-escape-is-answered-and-no-text-is-lost
    "batch-idle T14: a query after an escape sequence held from the previous read is answered once."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf)))
    (pcase-dolist (`(,reads ,reply ,text)
                   '((("abc\e" "7\e[6n") "\e[1;5R" "kabc")
                     (("x\e[3" "1m\e[6n") "\e[1;3R" "kx")
                     (("\e[6n\e" "[31mZ") "\e[1;2R" "kZ")))
      (ert-info ((format "reads: %S" reads))
        (claude-manager-host-eat-test--clear buf)
        (let ((snapshot (copy-sequence timer-list)))
          (claude-manager-host-eat-test--idle-read buf "k")
          (funcall sent)
          (dolist (chunk reads)
            (claude-manager-host-eat-test--read buf chunk))
          (should (equal (list reply) (funcall sent)))
          (claude-manager-host-eat-test--fire-pending snapshot)
          (should (equal text (string-trim-right
                               (claude-manager-host-eat-test--buffer-text
                                buf)))))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-query-read-a-character-at-a-time-is-answered-with-the-last
    "batch-idle T15: a query read one character at a time is answered once, at the last one."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf)))
    (dolist (query '("\e[6n" "\e]11;?\e\\" "\e]52;c;?\a"))
      (ert-info ((format "query: %S" query))
        (claude-manager-host-eat-test--clear buf)
        (claude-manager-host-eat-test--idle-read buf "k")
        (funcall sent)
        (mapc (lambda (char)
                (claude-manager-host-eat-test--read buf (string char)))
              (substring query 0 -1))
        (should-not (funcall sent))
        (claude-manager-host-eat-test--read buf (substring query -1))
        (should (= 1 (length (funcall sent))))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-the-position-reported-counts-the-pending-output
    "batch-idle T16: the cursor position answered is the one after the output not yet drawn."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf)))
    (claude-manager-host-eat-test--clear buf)
    (claude-manager-host-eat-test--read buf "\e[3;5Hhey")
    (ert-info ("idle control: \"hey\" must not be drawn yet")
      (should-not (claude-manager-host-eat-test--drawn-p buf "hey")))
    (should-not (funcall sent))
    (claude-manager-host-eat-test--read buf "\e[6n")
    (should (equal '("\e[3;8R") (funcall sent)))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-ordinary-output-is-not-taken-for-a-query
    "batch-idle T17: colours, moves, modes, scrolls and titles stay pending like any output."
  (let ((buf (claude-manager-host-eat-test--start-silent)))
    (pcase-dolist (`(,marker ,output)
                   '(("mark-a" "\e[31m\e[2;3Hcan Scan\e[0m\e[5Cnone S c n")
                     ("mark-b" "\e[?2026h")
                     ("mark-c" "\e[2S")
                     ("mark-d" "\e[?25l")
                     ("mark-e" "\e]0;Scan in Sync\a")))
      (ert-info ((format "output: %S" output))
        (let ((snapshot (copy-sequence timer-list)))
          (claude-manager-host-eat-test--idle-read buf (concat output marker)
                                               marker)
          (claude-manager-host-eat-test--fire-pending snapshot)
          (should (claude-manager-host-eat-test--drawn-p buf marker)))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-an-answered-query-counts-as-input-for-a-second-only
    "batch-idle T18: 2 s after a reply output is grouped again; 0.5 s after one it is not."
  (let* ((buf (claude-manager-host-eat-test--recorder-buffer))
         (sent (claude-manager-host-eat-test--record-inputs buf)))
    (claude-manager-host-eat-test--idle-read buf "IDLE")
    (claude-manager-host-eat-test--read buf "\e[5n")
    (should (equal '("\e[0n") (funcall sent)))
    (claude-manager-host-eat-test--later 2)
    ;; The read right after the query: nothing of the query may match again.
    (claude-manager-host-eat-test--idle-read buf "LATER")
    (claude-manager-host-eat-test--read buf "\e[5n")
    (should (equal '("\e[0n") (funcall sent)))
    (claude-manager-host-eat-test--later 0.5)
    (claude-manager-host-eat-test--read buf "SOON")
    (should (claude-manager-host-eat-test--drawn-p buf "SOON"))))

;;; The same result with and without grouping

(defun claude-manager-host-eat-test--pick (list)
  "Return a random element of LIST."
  (nth (random (length list)) list))

(defun claude-manager-host-eat-test--random-output (round)
  "Return about 60 lines of terminal output for ROUND, with no terminal query."
  (mapconcat
   (lambda (line)
     (concat
      (mapconcat
       (lambda (_)
         (claude-manager-host-eat-test--pick
          (list "word " "can Scan " "ñandú " "日本語 " "✳ " "x" "\t"
                (format "\e[3%dm" (random 8))
                (format "\e[1;4%dm" (random 8))
                "\e[0m" "\e[K" "\e[2C" "\e[3D" "\e[A"
                (format "\e[%dG" (1+ (random 40)))
                (format "\e[%dH" (1+ (random 24)))
                (format "\e[%df" (1+ (random 24)))
                (format "\e[%d;%dH" (1+ (random 24)) (1+ (random 60)))
                (format "\e]0;title %d.%d ✳\a" round line))))
       (number-sequence 1 (1+ (random 6))) "")
      "\r\n"))
   (number-sequence 1 60) ""))

(defun claude-manager-host-eat-test--cut (text)
  "Cut TEXT at random points; return the list of chunks."
  (let ((start 0)
        (chunks nil))
    (while (< start (length text))
      (let ((end (min (length text) (+ start 1 (random 60)))))
        (push (substring text start end) chunks)
        (setq start end)))
    (nreverse chunks)))

(defun claude-manager-host-eat-test--cells (buf)
  "Return the text of BUF as a list of (CHAR . FACE)."
  (with-current-buffer buf
    (cl-loop for pos from (point-min) below (point-max)
             collect (cons (char-after pos) (get-text-property pos 'face)))))

(defun claude-manager-host-eat-test--cursor-offset (buf)
  "Return where the cursor of the terminal of BUF is, from the start of BUF."
  (with-current-buffer buf
    (- (eat-term-display-cursor eat-terminal) (point-min))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-grouped-output-ends-up-the-same-as-ungrouped
    "batch-idle T19: random chunks leave the same text, faces, titles and cursor in a grouped session."
  (let* ((seed "batch-idle-T19")
         (ha (claude-manager-host-eat-test--start
              (claude-manager-host-eat-test--make) "a"
              (claude-manager-host-contract--workdir) nil))
         (a (claude-manager-host-buffer ha))
         (titles-a (claude-manager-host-eat-test--titles-of ha))
         (hb (cadr (claude-manager-host-eat-test--start-recorder)))
         (b (claude-manager-host-buffer hb))
         (titles-b (claude-manager-host-eat-test--titles-of hb))
         (seen-a 0)
         (seen-b 0)
         (updates 0))
    (should (claude-manager-host-eat-test--rec-file ha "args"))
    (with-current-buffer b
      (add-hook 'eat-update-hook (lambda () (setq updates (1+ updates))) nil t))
    (random seed)
    (unwind-protect
        (dotimes (round 15)
          (ert-info ((format "seed: %S, round: %d" seed round))
            (claude-manager-host-eat-test--clear a)
            (claude-manager-host-eat-test--clear b)
            (let ((snapshot (copy-sequence timer-list))
                  (waited 0))
              (dolist (chunk (claude-manager-host-eat-test--cut
                              (claude-manager-host-eat-test--random-output
                               round)))
                (pcase (random 4)
                  (1 (claude-manager-host-eat-test--fire-pending snapshot))
                  (2 (with-current-buffer b
                       (eat-term-send-string eat-terminal "a")))
                  (3 (claude-manager-host-eat-test--later 2)))
                (let ((claude-manager-idle-output-interval nil))
                  (claude-manager-host-eat-test--read a chunk))
                (let ((before updates))
                  (claude-manager-host-eat-test--read b chunk)
                  (when (= before updates)
                    (setq waited (1+ waited)))))
              (claude-manager-host-eat-test--fire-pending snapshot)
              (should (> waited 0)))
            (should (equal (claude-manager-host-eat-test--cells a)
                           (claude-manager-host-eat-test--cells b)))
            (should (= (claude-manager-host-eat-test--cursor-offset a)
                       (claude-manager-host-eat-test--cursor-offset b)))
            (let ((new-a (nthcdr seen-a (funcall titles-a)))
                  (new-b (nthcdr seen-b (funcall titles-b))))
              (should new-a)
              (should (equal new-a new-b))
              (setq seen-a (+ seen-a (length new-a))
                    seen-b (+ seen-b (length new-b))))))
      (random t))))

;;; Ending with grouping on

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-output-pending-when-the-process-ends-is-in-the-buffer
    "batch-idle T20: what the program writes just before exiting is drawn before the exit line."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-create :program "sh") "id"
             (claude-manager-host-contract--workdir)
             ;; The two bytes of "ñ" arrive in separate reads.
             (list "-c" (concat "sleep 0.1; printf '\\033]0;bye\\007';"
                                " printf 'n\\303'; sleep 0.1; printf '\\261';"
                                " sleep 0.1; printf 'LAST'"))))
         (buf (claude-manager-host-buffer h))
         (titles (claude-manager-host-eat-test--titles-of h))
         (seen nil))
    (claude-manager-host-on-exit
     h (lambda (_)
         (setq seen (list (claude-manager-host-eat-test--buffer-text buf)
                          (funcall titles)))))
    (should (claude-manager-test-wait-until (lambda () seen) 15))
    (pcase-let ((`(,text ,got) seen))
      (should (string-match-p "nñLAST[ \n]*\nProcess " text))
      (should (equal '("bye") got)))))

(defun claude-manager-host-eat-test--exit-flag (handle)
  "Return a function telling whether the on-exit functions of HANDLE ran."
  (let ((exited nil))
    (claude-manager-host-on-exit handle (lambda (_) (setq exited t)))
    (lambda () exited)))

(defun claude-manager-host-eat-test--leftovers (output end)
  "Start a session, give it OUTPUT, end it with END; describe what is left.
OUTPUT is `pending' or `drawn'.  END is a function of the handle and the
buffer.  Return (WAS-PENDING TIMERS), TIMERS counting every timer left."
  (let* ((snapshot (copy-sequence timer-list))
         (h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h))
         (exited (claude-manager-host-eat-test--exit-flag h)))
    (should (claude-manager-host-eat-test--rec-file h "args"))
    (claude-manager-host-eat-test--read buf "HELLO")
    (when (eq output 'drawn)
      (claude-manager-host-eat-test--fire-pending snapshot))
    (let ((was-pending (not (claude-manager-host-eat-test--drawn-p buf "HELLO"))))
      (funcall end h buf)
      (should (claude-manager-test-wait-until exited))
      (list was-pending
            (length (claude-manager-host-eat-test--new-timers snapshot))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-an-ended-session-leaves-no-terminal-timer
    "batch-idle T21: after the program exits or host-kill, pending or drawn, no timer is left."
  (let* ((exit (lambda (h _buf)
                 (claude-manager-host-contract-finish
                  (claude-manager-host-eat-test--make) h 0)))
         (kill (lambda (h _buf) (claude-manager-host-kill h)))
         (got (cl-loop
               for (name end) in (list (list 'exit exit) (list 'host-kill kill))
               append (cl-loop
                       for output in '(pending drawn)
                       collect (cons (list name output)
                                     (claude-manager-host-eat-test--leftovers
                                      output end))))))
    (should (equal '(((exit pending) t 0)
                     ((exit drawn) nil 0)
                     ((host-kill pending) t 0)
                     ((host-kill drawn) nil 0))
                   got))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-killing-the-buffer-leaves-no-terminal-timer
    "batch-idle T22: after kill-buffer, with output pending or drawn, no timer is left."
  (let ((got (cl-loop for output in '(pending drawn)
                      collect (cons output
                                    (claude-manager-host-eat-test--leftovers
                                     output
                                     (lambda (_h buf) (kill-buffer buf)))))))
    (should (equal '((pending t 0) (drawn nil 0)) got))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-stopped-process-keeps-its-pending-output
    "batch-idle T23: a stop signal does not cancel the drawing of the pending output."
  (let* ((buf (claude-manager-host-eat-test--start-silent))
         (proc (get-buffer-process buf))
         (events nil)
         (snapshot (copy-sequence timer-list)))
    (add-function :after (process-sentinel proc)
                  (lambda (_process event) (push event events)))
    (claude-manager-host-eat-test--idle-read buf "HELLO")
    (unwind-protect
        (progn
          (signal-process proc 'SIGSTOP)
          ;; The sentinel has run for the stop, not only the status changed.
          (should (claude-manager-test-wait-until
                   (lambda () (and events (eq 'stop (process-status proc))))))
          (should (= 1 (length (claude-manager-host-eat-test--soon snapshot))))
          (claude-manager-host-eat-test--fire-pending snapshot)
          (should (claude-manager-host-eat-test--drawn-p buf "HELLO")))
      (signal-process proc 'SIGCONT))))

(defun claude-manager-host-eat-test--sentinel-errors (buf)
  "Catch the errors of the process sentinel of BUF from now on.
Return a function giving those caught.  Uncaught, one would end a batch Emacs."
  (let ((errors nil))
    (add-function :around (process-sentinel (get-buffer-process buf))
                  (lambda (sentinel &rest args)
                    (condition-case err
                        (apply sentinel args)
                      (error (push err errors)))))
    (lambda () errors)))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-ending-a-session-with-odd-eat-internals-signals-nothing
    "batch-idle T24: no error ending a session that never printed, or without eat's timer variables."
  ;; Exits by itself, having printed nothing.
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h))
         (errors (claude-manager-host-eat-test--sentinel-errors buf))
         (exited (claude-manager-host-eat-test--exit-flag h)))
    (should (claude-manager-host-eat-test--rec-file h "args"))
    (claude-manager-host-contract-finish
     (claude-manager-host-eat-test--make) h 0)
    (claude-manager-test-wait-until
     (lambda () (or (funcall exited) (funcall errors))))
    (should-not (funcall errors))
    (should (funcall exited))
    (should (claude-manager-host-eat-test--drawn-p buf "\nProcess "))
    (kill-buffer buf))
  ;; Killed with the variables as they are, unbound, or holding no timer.
  ;; `kill-buffer' is called directly: `host-kill' would hide an error.
  (dolist (odd '(nil unbound symbol))
    (ert-info ((format "timer variables: %s" (or odd "untouched")))
      (let* ((h (claude-manager-host-eat-test--start
                 (claude-manager-host-eat-test--make) "id"
                 (claude-manager-host-contract--workdir) nil))
             (buf (claude-manager-host-buffer h))
             (errors (claude-manager-host-eat-test--sentinel-errors buf))
             (exited (claude-manager-host-eat-test--exit-flag h)))
        (should (claude-manager-host-eat-test--rec-file h "args"))
        (with-current-buffer buf
          (dolist (variable '(eat--process-output-queue-timer
                              eat--shell-prompt-annotation-correction-timer))
            (pcase odd
              ('unbound (makunbound variable))
              ('symbol (set variable 'not-a-timer)))))
        (kill-buffer buf)
        (should-not (buffer-live-p buf))
        (claude-manager-test-wait-until
         (lambda () (or (funcall exited) (funcall errors))))
        (should-not (funcall errors))
        (should (funcall exited))))))

(claude-manager-host-eat-test--idle-deftest
    claude-manager-host-eat-a-late-read-for-a-killed-buffer-signals-nothing
    "batch-idle T25: the process filter, called after the buffer is gone, does nothing wrong."
  (let* ((buf (claude-manager-host-eat-test--start-silent))
         (proc (get-buffer-process buf))
         (filter (process-filter proc)))
    (kill-buffer buf)
    (funcall filter proc "late")
    (should-not (buffer-live-p buf))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-session-ended-at-once-leaves-no-resize-timer
    "batch-idle T26: ended or killed right after the start, a session leaves no resync scheduled."
  (let ((got
         (cl-loop
          for end in '(exit host-kill kill-buffer)
          collect
          (claude-manager-test-with-clock 1000.0
            (let* ((process-environment
                    (if (eq end 'exit)
                        (cons "CM_STUB_IMMEDIATE=0" process-environment)
                      process-environment))
                   (h (claude-manager-host-eat-test--start
                       (claude-manager-host-eat-test--make) "id"
                       (claude-manager-host-contract--workdir) nil))
                   (buf (claude-manager-host-buffer h))
                   (exited (claude-manager-host-eat-test--exit-flag h)))
              (pcase end
                ('host-kill
                 (should (claude-manager-test-fake-timers))
                 (claude-manager-host-kill h))
                ('kill-buffer
                 (should (claude-manager-test-fake-timers))
                 (kill-buffer buf)))
              (should (claude-manager-test-wait-until exited))
              (list end (length (claude-manager-test-fake-timers))))))))
    (should (equal '((exit 0) (host-kill 0) (kill-buffer 0)) got))))

;;; Answering a prompt of the program (type-keychain-password)
;;
;; The program is test/bin/prompt-stub: it prints what the test hands it and
;; records, byte for byte, what is typed into its terminal.  Output is drawn at
;; once unless a test says otherwise, so the buffer tells what was read.

(defconst claude-manager-host-eat-test-prompt-stub
  (expand-file-name "prompt-stub" claude-manager-test-bin-dir))

(defconst claude-manager-host-eat-test--prompt "password to unlock default: ")

(defconst claude-manager-host-eat-test--prompt-regexp
  "password to unlock [^\r\n]*: \\'")

(defun claude-manager-host-eat-test--prompt-start ()
  "Start a session on the prompt stub; return (HANDLE . RECORD-DIR) once ready."
  (let ((h (claude-manager-host-eat-test--start
            (claude-manager-host-eat-create
             :program claude-manager-host-eat-test-prompt-stub)
            "id" (claude-manager-host-contract--workdir) nil)))
    (should (claude-manager-host-eat-test--rec-file h "ready" 10))
    (cons h (claude-manager-host-eat-test--rec-dir h))))

(defun claude-manager-host-eat-test--control (session name text)
  "Create the control file NAME holding TEXT for the prompt stub of SESSION."
  (let ((tmp (expand-file-name (concat name ".tmp") (cdr session)))
        (coding-system-for-write 'utf-8-unix))
    (write-region text nil tmp nil 'silent)
    (rename-file tmp (expand-file-name name (cdr session)) t)))

(defun claude-manager-host-eat-test--print (session text)
  "Make the program of SESSION print TEXT; return when it has."
  (claude-manager-host-eat-test--control session "say" text)
  (should (claude-manager-test-wait-until
           (lambda ()
             (not (file-exists-p (expand-file-name "say" (cdr session)))))
           15)))

(defun claude-manager-host-eat-test--answer (session text &optional seconds)
  "Arm SESSION to type TEXT on the prompt, for SECONDS (default 30)."
  (claude-manager-host-answer-prompt
   (car session) claude-manager-host-eat-test--prompt-regexp text
   (or seconds 30)))

(defun claude-manager-host-eat-test--input (session)
  "The bytes typed so far into the terminal of SESSION."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally (expand-file-name "keys" (cdr session)))
    (buffer-string)))

(defun claude-manager-host-eat-test--typed-line (text)
  "The bytes a terminal program gets when TEXT and Enter are typed."
  (encode-coding-string (concat text "\r") 'utf-8))

(defun claude-manager-host-eat-test--wait-input (session)
  "Wait for something to be typed into SESSION, and for any more to arrive."
  (should (claude-manager-test-wait-until
           (lambda ()
             (> (length (claude-manager-host-eat-test--input session)) 0))
           5))
  (claude-manager-test-settle 0.5)
  (claude-manager-host-eat-test--input session))

(defun claude-manager-host-eat-test--occurrences (buf text)
  "How many times TEXT is in the buffer BUF."
  (with-current-buffer buf
    (save-excursion
      (goto-char (point-min))
      (let ((n 0))
        (while (search-forward text nil t) (setq n (1+ n)))
        n))))

(defun claude-manager-host-eat-test--wait-drawn (session text &optional times)
  "Wait until the buffer of SESSION shows TEXT TIMES times (default once)."
  (should (claude-manager-test-wait-until
           (lambda ()
             (>= (claude-manager-host-eat-test--occurrences
                  (claude-manager-host-buffer (car session)) text)
                 (or times 1)))
           15)))

(defmacro claude-manager-host-eat-test--prompt-deftest (name doc &rest body)
  "Define test NAME with DOC running BODY, with output drawn as it is read."
  (declare (indent 2))
  `(claude-manager-host-eat-test--deftest ,name ,doc
     (let ((claude-manager-idle-output-interval nil))
       ,@body)))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-types-the-text-and-enter-once-when-the-prompt-appears
    "The program gets the bytes of the text plus one Enter, also in a buffer not shown with output grouped."
  (dolist (interval '(nil 60))
    (ert-info ((format "idle output interval %S" interval))
      (let ((claude-manager-idle-output-interval interval)
            (text "p\u00e4ss \u00f1 \"q\" 'a' $HOME `x` $(y) \\n \\\\ \u65e5\u672c")
            (s (claude-manager-host-eat-test--prompt-start)))
        (should-not (get-buffer-window (claude-manager-host-buffer (car s)) t))
        (claude-manager-host-eat-test--answer s text)
        (claude-manager-test-settle 0.2)
        (should (equal "" (claude-manager-host-eat-test--input s)))
        (claude-manager-host-eat-test--print
         s claude-manager-host-eat-test--prompt)
        (should (equal (claude-manager-host-eat-test--typed-line text)
                       (claude-manager-host-eat-test--wait-input s)))))))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-answers-a-prompt-split-over-several-reads-after-much-output
    "200 KiB of earlier output, then the prompt in three reads: nothing before it is whole, one answer after."
  (let ((s (claude-manager-host-eat-test--prompt-start)))
    (claude-manager-host-eat-test--answer s "secret")
    (claude-manager-host-eat-test--print
     s (concat (apply #'concat
                      (make-list 3200 (concat (make-string 62 ?x) "\r\n")))
               "EARLIER-END\r\n"))
    (claude-manager-host-eat-test--wait-drawn s "EARLIER-END")
    (claude-manager-host-eat-test--print s "pass")
    (claude-manager-host-eat-test--wait-drawn s "pass")
    (claude-manager-host-eat-test--print s "word to unlock def")
    (claude-manager-host-eat-test--wait-drawn s "password to unlock def")
    (claude-manager-test-settle 0.3)
    (should (equal "" (claude-manager-host-eat-test--input s)))
    (claude-manager-host-eat-test--print s "ault: ")
    (should (equal (claude-manager-host-eat-test--typed-line "secret")
                   (claude-manager-host-eat-test--wait-input s)))))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-types-nothing-when-the-prompt-appears-again
    "A second identical prompt gets nothing, also one read while the answer is being sent."
  (let* ((s (claude-manager-host-eat-test--prompt-start))
         (proc (get-buffer-process (claude-manager-host-buffer (car s))))
         (again nil)
         (feed (lambda (send process string)
                 (when (and (eq process proc) (not again)
                            (string-search "secret" string))
                   (setq again t)
                   (funcall (process-filter proc) proc
                            (concat "\r\n" claude-manager-host-eat-test--prompt)))
                 (funcall send process string))))
    (claude-manager-host-eat-test--answer s "secret")
    (unwind-protect
        (progn
          (advice-add 'process-send-string :around feed)
          (claude-manager-host-eat-test--print
           s claude-manager-host-eat-test--prompt)
          (should (equal (claude-manager-host-eat-test--typed-line "secret")
                         (claude-manager-host-eat-test--wait-input s)))
          ;; The prompt did come back in the middle of the send.
          (should again)
          (claude-manager-host-eat-test--print
           s (concat "\r\nAGAIN\r\n" claude-manager-host-eat-test--prompt))
          (claude-manager-host-eat-test--wait-drawn s "AGAIN")
          (claude-manager-test-settle 0.5)
          (should (equal (claude-manager-host-eat-test--typed-line "secret")
                         (claude-manager-host-eat-test--input s))))
      (advice-remove 'process-send-string feed))))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-forgets-the-text-when-the-prompt-does-not-appear-in-time
    "A prompt just before the time ends is answered; once it ended, no prompt is."
  (claude-manager-test-with-clock 1000.0
    (let ((early (claude-manager-host-eat-test--prompt-start)))
      (claude-manager-host-eat-test--answer early "secret" 30)
      (claude-manager-test-advance-clock 29.9)
      (claude-manager-host-eat-test--print
       early claude-manager-host-eat-test--prompt)
      (should (equal (claude-manager-host-eat-test--typed-line "secret")
                     (claude-manager-host-eat-test--wait-input early))))
    (let ((late (claude-manager-host-eat-test--prompt-start)))
      (claude-manager-host-eat-test--answer late "secret" 30)
      (claude-manager-test-advance-clock 30)
      (dolist (times '(1 2))
        (claude-manager-host-eat-test--print
         late claude-manager-host-eat-test--prompt)
        (claude-manager-host-eat-test--wait-drawn
         late "password to unlock default:" times)
        (claude-manager-test-settle 0.5)
        (should (equal "" (claude-manager-host-eat-test--input late)))
        (claude-manager-test-advance-clock 30)))))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-end-of-the-process-drops-the-pending-answer-without-error
    "The process ends before the prompt, right after it, after the answer or by a kill: no error, on-exit once, no timer left."
  (claude-manager-test-with-clock 1000.0
    (dolist (case '(before right-after-prompt after-answer killed))
      (ert-info ((symbol-name case))
        (claude-manager-core-test-capturing-messages messages
          (let* ((snapshot (copy-sequence timer-list))
                 (s (claude-manager-host-eat-test--prompt-start))
                 (h (car s))
                 (ends 0))
            (claude-manager-host-on-exit h (lambda (_) (setq ends (1+ ends))))
            (claude-manager-host-eat-test--answer s "secret" 30)
            (pcase case
              ('before
               (claude-manager-host-eat-test--control s "exit" "7"))
              ('right-after-prompt
               (claude-manager-host-eat-test--control
                s "last" claude-manager-host-eat-test--prompt)
               ;; Blocks without reading: the program is gone when Emacs
               ;; reads its prompt.
               (call-process "sleep" nil nil nil "0.5"))
              ('after-answer
               (claude-manager-host-eat-test--print
                s claude-manager-host-eat-test--prompt)
               (claude-manager-host-eat-test--wait-input s)
               (claude-manager-host-eat-test--control s "exit" "7"))
              ('killed
               (claude-manager-host-kill h)))
            (should (claude-manager-test-wait-until (lambda () (> ends 0)) 10))
            (claude-manager-test-settle 0.5)
            (should (= 1 ends))
            (unless (eq case 'killed)
              (should (eql 7 (claude-manager-host-exit-status h))))
            (should-not (claude-manager-test-fake-timers))
            (should-not (claude-manager-host-eat-test--soon snapshot))
            (should-not (cl-remove-if-not
                         (lambda (m)
                           (string-match-p
                            "error in process\\|Error running\\|writing to process"
                            m))
                         messages))))))))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-each-session-is-answered-with-its-own-text
    "Two sessions armed with different texts each get only their own."
  (let ((a (claude-manager-host-eat-test--prompt-start))
        (b (claude-manager-host-eat-test--prompt-start)))
    (claude-manager-host-eat-test--answer a "text of a")
    (claude-manager-host-eat-test--answer b "text of b")
    (claude-manager-host-eat-test--print b claude-manager-host-eat-test--prompt)
    (should (equal (claude-manager-host-eat-test--typed-line "text of b")
                   (claude-manager-host-eat-test--wait-input b)))
    (should (equal "" (claude-manager-host-eat-test--input a)))
    (claude-manager-host-eat-test--print a claude-manager-host-eat-test--prompt)
    (should (equal (claude-manager-host-eat-test--typed-line "text of a")
                   (claude-manager-host-eat-test--wait-input a)))
    (should (equal (claude-manager-host-eat-test--typed-line "text of b")
                   (claude-manager-host-eat-test--input b)))))

;; What the user types goes through the terminal emulator, unlike the answer.
(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-typing-in-the-session-drops-the-pending-answer
    "The user types before any prompt: the prompt that follows gets nothing and no answer timer is left."
  (claude-manager-test-with-clock 1000.0
    (let ((s (claude-manager-host-eat-test--prompt-start)))
      (cl-flet ((answer-timers ()
                  ;; The others of a session are due within seconds.
                  (cl-remove-if (lambda (timer) (< (car timer) 1010.0))
                                (claude-manager-test-fake-timers))))
        (claude-manager-host-eat-test--answer s "secret" 30)
        ;; Control: the answer is pending.
        (should (answer-timers))
        (claude-manager-host-eat-test--send-keys
         (claude-manager-host-buffer (car s)) "a b")
        (should (equal "ab" (claude-manager-host-eat-test--wait-input s)))
        ;; Looked at before the prompt, which would end a pending answer too.
        (let ((left (length (answer-timers))))
          (claude-manager-host-eat-test--print
           s claude-manager-host-eat-test--prompt)
          (claude-manager-host-eat-test--wait-drawn
           s "password to unlock default:")
          (claude-manager-test-settle 0.5)
          (should (equal "ab" (claude-manager-host-eat-test--input s)))
          (should (= 0 left)))))))

;;; Restarting in the same buffer (reuse-terminal-buffer)

(defvar eat-exec-hook)
(defvar eat-terminal)

(defun claude-manager-host-eat-test--restart (backend previous &optional dir args)
  "Restart PREVIOUS with BACKEND in DIR with ARGS; remember it for cleanup."
  (claude-manager-host-contract--restart
   backend previous "id" (or dir (claude-manager-host-contract--workdir)) args))

(defun claude-manager-host-eat-test--end (handle)
  "Let the stub of HANDLE exit and wait until Emacs handled its end."
  (let ((exited (claude-manager-host-eat-test--exit-flag handle)))
    (claude-manager-host-contract-finish
     (claude-manager-host-eat-test--make) handle 0)
    (should (claude-manager-test-wait-until exited 10))))

(defun claude-manager-host-eat-test--run (&optional output)
  "Start a session, hand it OUTPUT once its stub waits; return (HANDLE . BUFFER)."
  (let* ((h (claude-manager-host-eat-test--start
             (claude-manager-host-eat-test--make) "id"
             (claude-manager-host-contract--workdir) nil))
         (buf (claude-manager-host-buffer h)))
    (should (claude-manager-host-eat-test--rec-file h "args" 10))
    (when output (claude-manager-host-eat-test--read buf output))
    (cons h buf)))

(defun claude-manager-host-eat-test--dead-run (&optional output)
  "Like `claude-manager-host-eat-test--run', with the process already ended."
  (let ((run (claude-manager-host-eat-test--run output)))
    (claude-manager-host-eat-test--end (car run))
    (should (buffer-live-p (cdr run)))
    run))

(defun claude-manager-host-eat-test--session-buffers ()
  "The buffers named like a session."
  (cl-remove-if-not
   (lambda (b) (string-prefix-p "*claude-manager:" (buffer-name b)))
   (buffer-list)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-restarting-several-times-keeps-one-buffer
    "reuse T4: three restarts, always the same buffer under the same name."
  (let* ((backend (claude-manager-host-eat-test--make))
         (run (claude-manager-host-eat-test--run))
         (h (car run))
         (first (cdr run))
         (name (buffer-name first)))
    (dotimes (round 3)
      (ert-info ((format "restart %d" (1+ round)))
        (claude-manager-host-eat-test--end h)
        (setq h (claude-manager-host-eat-test--restart backend h))
        (should (eq first (claude-manager-host-buffer h)))
        (should (eq first (claude-manager-host-last-buffer h)))
        (should (equal name (buffer-name first)))
        (should (equal (list first) (claude-manager-host-eat-test--session-buffers)))
        (should (process-live-p (get-buffer-process first)))
        (should (claude-manager-host-eat-test--rec-file h "args" 10))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-restart-leaves-only-the-output-of-the-new-run
    "reuse T5: untouched, narrowed, read-only or typed in, the dead buffer ends up as a fresh one."
  (let* ((claude-manager-idle-output-interval nil)
         (backend (claude-manager-host-eat-test--make))
         (fresh (claude-manager-host-eat-test--run "NEW-RUN\r\n")))
    ;; Control: the fresh terminal shows what it was handed.
    (should (string-search "NEW-RUN"
                           (claude-manager-core-test-text (cdr fresh))))
    (dolist (change '(untouched narrowed read-only typed))
      (ert-info ((format "dead buffer: %s" change))
        (pcase-let ((`(,old . ,buf)
                     (claude-manager-host-eat-test--dead-run
                      "OLD-CONVERSATION\r\nsecond line\r\n")))
          (should (string-search "OLD-CONVERSATION"
                                 (claude-manager-core-test-text buf)))
          (with-current-buffer buf
            (pcase change
              ('narrowed
               (goto-char (point-min))
               (narrow-to-region (point) (line-end-position)))
              ('read-only (read-only-mode 1))
              ('typed
               (goto-char (point-max))
               (insert "typed by the user"))))
          (let ((new (claude-manager-host-eat-test--restart backend old)))
            (should (eq buf (claude-manager-host-buffer new)))
            (should (claude-manager-host-eat-test--rec-file new "args" 10))
            (claude-manager-host-eat-test--read buf "NEW-RUN\r\n")
            (should (equal (claude-manager-core-test-text (cdr fresh))
                           (claude-manager-core-test-text buf)))
            (should-not (string-search "Process "
                                       (claude-manager-core-test-text buf)))
            (claude-manager-host-kill new)))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-restarted-terminal-keeps-directory-term-and-history
    "reuse T6: after `cd' in the dead buffer, the new run has its own directory, TERM and history."
  (let* ((run (claude-manager-host-eat-test--dead-run))
         (buf (cdr run))
         (dir (claude-manager-host-contract--workdir))
         (elsewhere (claude-manager-host-contract--workdir "elsewhere")))
    (with-current-buffer buf (cd elsewhere))
    (let* ((process-environment (cons "CM_STUB_FLOOD=3000" process-environment))
           (new (claude-manager-host-eat-test--restart
                 (claude-manager-host-eat-test--make) (car run) dir)))
      (should (eq buf (claude-manager-host-buffer new)))
      (should (equal (file-name-as-directory dir)
                     (file-name-as-directory
                      (buffer-local-value 'default-directory buf))))
      (should (equal "xterm-256color"
                     (claude-manager-host-eat-test--rec-file new "term" 10)))
      (should (claude-manager-host-eat-test--wait-for-text buf "L03000 "))
      (should (string-search "L00001 "
                             (claude-manager-host-eat-test--buffer-text buf))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-restarted-terminal-has-the-session-keys
    "reuse T6: S-RET and C-g reach the program of the new run."
  (let* ((run (claude-manager-host-eat-test--dead-run))
         (new (claude-manager-host-eat-test--restart
               (claude-manager-host-eat-create
                :program claude-manager-host-eat-test-key-recorder)
               (car run))))
    (should (eq (cdr run) (claude-manager-host-buffer new)))
    (should (claude-manager-host-eat-test--rec-file new "ready" 10))
    (claude-manager-host-eat-test--send-keys (cdr run) "S-<return> C-g")
    (should (equal "1b0d1b" (claude-manager-host-eat-test--keys-received new)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-restarted-process-does-not-get-claude-job-dir
    "reuse T6: the CLAUDE_JOB_DIR of Emacs does not reach the new run either."
  (let* ((run (claude-manager-host-eat-test--dead-run))
         (out (expand-file-name "environment-seen" (getenv "HOME")))
         (process-environment (cons "CLAUDE_JOB_DIR=/tmp/jobs/abc"
                                    process-environment))
         (new (claude-manager-host-eat-test--restart
               (claude-manager-host-eat-create :program "sh") (car run) nil
               (list "-c"
                     (concat "printf %s \"${CLAUDE_JOB_DIR-unset}\" >\"$1.tmp\""
                             " && mv \"$1.tmp\" \"$1\"; exec sleep 60")
                     "sh" out))))
    (should (eq (cdr run) (claude-manager-host-buffer new)))
    (should (claude-manager-test-wait-until (lambda () (file-exists-p out))))
    (should (equal "unset" (with-temp-buffer
                             (insert-file-contents out)
                             (buffer-string))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-last-buffer-outlives-the-process-but-not-the-buffer
    "reuse T7: a dead terminal is still the last buffer until it is killed, by hand or by host-kill."
  (pcase-let ((`(,h . ,buf) (claude-manager-host-eat-test--dead-run)))
    (should-not (claude-manager-host-buffer h))
    (should (eq buf (claude-manager-host-last-buffer h)))
    (kill-buffer buf)
    (should-not (claude-manager-host-last-buffer h)))
  (pcase-let ((`(,h . ,buf) (claude-manager-host-eat-test--dead-run)))
    (claude-manager-host-kill h)
    (should-not (buffer-live-p buf))
    (should-not (claude-manager-host-last-buffer h))))

(defun claude-manager-host-eat-test--state (buf)
  "What must not change in a buffer that is not the session's."
  (list (claude-manager-core-test-text buf)
        (buffer-local-value 'major-mode buf)
        (buffer-name buf)
        (let ((p (get-buffer-process buf)))
          (and p (process-live-p p) p))))

(defun claude-manager-host-eat-test--repurpose (buf use)
  "Put BUF, a dead terminal, to another USE: `text-mode' or `program'."
  (with-current-buffer buf
    (pcase use
      ('text-mode
       (let ((inhibit-read-only t))
         (text-mode)
         (goto-char (point-max))
         (insert "a note of the user")))
      ('program
       (make-process :name "cm-cat" :buffer buf :command '("cat"))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-dead-buffer-put-to-another-use-is-no-longer-the-sessions
    "reuse T7: in another mode or with another program, host-kill leaves it alone and it is no last buffer."
  (dolist (use '(text-mode program))
    (ert-info ((format "other use: %s" use))
      (pcase-let ((`(,h . ,buf) (claude-manager-host-eat-test--dead-run)))
        (claude-manager-host-eat-test--repurpose buf use)
        (let ((before (claude-manager-host-eat-test--state buf)))
          (claude-manager-host-kill h)
          (should (buffer-live-p buf))
          (should (equal before (claude-manager-host-eat-test--state buf)))
          (should-not (claude-manager-host-last-buffer h)))
        (kill-buffer buf)))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-buffer-that-cannot-be-reused-is-left-alone
    "reuse T8: killed, in another mode, running another program or still live: the restart uses another buffer."
  (let ((backend (claude-manager-host-eat-test--make)))
    (dolist (case '(killed text-mode program still-live))
      (ert-info ((format "previous buffer: %s" case))
        (pcase-let ((`(,old . ,buf)
                     (if (eq case 'still-live)
                         (claude-manager-host-eat-test--run "PREVIOUS\r\n")
                       (claude-manager-host-eat-test--dead-run "PREVIOUS\r\n"))))
          (pcase case
            ('killed (kill-buffer buf))
            ((or 'text-mode 'program)
             (claude-manager-host-eat-test--repurpose buf case)))
          (let* ((before (and (buffer-live-p buf)
                              (claude-manager-host-eat-test--state buf)))
                 (new (claude-manager-host-eat-test--restart backend old))
                 (new-buf (claude-manager-host-buffer new)))
            (should (buffer-live-p new-buf))
            (should-not (eq buf new-buf))
            (should (claude-manager-host-live-p new))
            (should (claude-manager-host-eat-test--rec-file new "args" 10))
            (unless (eq case 'killed)
              (should (buffer-live-p buf))
              (should (equal before (claude-manager-host-eat-test--state buf))))
            (when (eq case 'still-live)
              (should (claude-manager-host-live-p old)))
            (claude-manager-host-kill new))
          (when (buffer-live-p buf) (kill-buffer buf)))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-renamed-buffer-is-reused-with-its-name
    "reuse T9: the backend reuses a buffer the user renamed and does not name it."
  (pcase-let ((`(,old . ,buf) (claude-manager-host-eat-test--dead-run)))
    (with-current-buffer buf (rename-buffer "mine"))
    (unwind-protect
        (let ((new (claude-manager-host-eat-test--restart
                    (claude-manager-host-eat-test--make) old)))
          (should (eq buf (claude-manager-host-buffer new)))
          (should (equal "mine" (buffer-name buf))))
      (when (buffer-live-p buf) (kill-buffer buf)))))

(defun claude-manager-host-eat-test--type (buf)
  "Type a key in BUF; an error it causes is signalled."
  (save-window-excursion
    (switch-to-buffer buf)
    (execute-kbd-macro (kbd "a"))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-restart-that-signals-keeps-the-buffer-for-the-next-one
    "reuse T10: whether or not the process got to exist, the buffer stays as a dead terminal."
  (claude-manager-test-with-clock 1000.0
    (let ((backend (claude-manager-host-eat-test--make)))
      (dolist (failure '(missing-directory after-the-process-exists))
        (ert-info ((format "failure: %s" failure))
          (let ((snapshot (copy-sequence timer-list)))
            (pcase-let ((`(,old . ,buf)
                         (claude-manager-host-eat-test--dead-run "OLD\r\n")))
              ;; Control: a key in a normal dead terminal signals nothing.
              (claude-manager-host-eat-test--type buf)
              (if (eq failure 'missing-directory)
                  (should-error
                   (claude-manager-host-eat-test--restart
                    backend old (expand-file-name "missing" (getenv "HOME")))
                   :type 'file-error)
                (let ((eat-exec-hook
                       (list (lambda (_proc) (error "Refused after the start")))))
                  (should (equal '(error "Refused after the start")
                                 (should-error
                                  (claude-manager-host-eat-test--restart
                                   backend old))))))
              (claude-manager-test-settle 0.3)
              (should (buffer-live-p buf))
              (should (eq buf (claude-manager-host-last-buffer old)))
              (should-not (claude-manager-host-buffer old))
              (should-not (let ((p (get-buffer-process buf)))
                            (and p (process-live-p p))))
              (should-not (buffer-local-value 'eat-terminal buf))
              (claude-manager-host-eat-test--type buf)
              (should-not (claude-manager-test-fake-timers))
              (should-not (claude-manager-host-eat-test--new-timers snapshot))
              (let ((new (claude-manager-host-eat-test--restart backend old)))
                (should (eq buf (claude-manager-host-buffer new)))
                (should (claude-manager-host-live-p new))
                (claude-manager-host-kill new)))))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-failed-plain-start-leaves-no-buffer
    "reuse T11: a start that signals leaves no session buffer behind."
  (should-error (claude-manager-host-eat-test--start
                 (claude-manager-host-eat-test--make) "id"
                 (expand-file-name "missing" (getenv "HOME")) nil)
                :type 'file-error)
  (should-not (claude-manager-host-eat-test--session-buffers)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-failed-restart-in-a-new-buffer-leaves-only-the-old-one
    "reuse T11: the old buffer has another use and the new start fails: only the new buffer is killed."
  (pcase-let ((`(,old . ,buf) (claude-manager-host-eat-test--dead-run)))
    (claude-manager-host-eat-test--repurpose buf 'text-mode)
    (let ((before (claude-manager-host-eat-test--state buf)))
      (should-error (claude-manager-host-eat-test--restart
                     (claude-manager-host-eat-test--make) old
                     (expand-file-name "missing" (getenv "HOME")))
                    :type 'file-error)
      (should (equal (list buf) (claude-manager-host-eat-test--session-buffers)))
      (should (equal before (claude-manager-host-eat-test--state buf))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-a-restart-with-a-missing-program-ends-with-127-and-stays-reusable
    "reuse T12: no error is signalled; the shell says what failed, in the same buffer."
  (pcase-let ((`(,old . ,buf) (claude-manager-host-eat-test--dead-run)))
    (let* ((new (claude-manager-host-eat-test--restart
                 (claude-manager-host-eat-create :program "/nonexistent/claude")
                 old))
           (ends 0))
      (claude-manager-host-on-exit new (lambda (_) (cl-incf ends)))
      (should (claude-manager-test-wait-until (lambda () (> ends 0)) 10))
      (claude-manager-test-settle 0.3)
      (should (= 1 ends))
      (should (eql 127 (claude-manager-host-exit-status new)))
      (should (eq buf (claude-manager-host-last-buffer new)))
      (should (string-search "/nonexistent/claude"
                             (claude-manager-core-test-text buf)))
      (let ((again (claude-manager-host-eat-test--restart
                    (claude-manager-host-eat-test--make) new)))
        (should (eq buf (claude-manager-host-buffer again)))
        (should (claude-manager-host-live-p again))))))

(defun claude-manager-host-eat-test--filter-errors (buf)
  "Catch the errors of the process filter of BUF from now on.
Return a function giving those caught.  Uncaught, one would end a batch Emacs."
  (let ((errors nil))
    (add-function :around (process-filter (get-buffer-process buf))
                  (lambda (filter &rest args)
                    (condition-case err
                        (apply filter args)
                      (error (push err errors)))))
    (lambda () errors)))

(claude-manager-host-eat-test--prompt-deftest
    claude-manager-host-eat-the-late-end-of-the-old-process-does-not-touch-the-new-one
    "reuse T13: restarted before Emacs handled the end of the old process."
  (claude-manager-test-with-clock 1000.0
    (let* ((backend (claude-manager-host-eat-create
                     :program claude-manager-host-eat-test-prompt-stub))
           (fresh-snapshot (copy-sequence timer-list))
           (fresh (claude-manager-host-eat-test--prompt-start))
           (timers (lambda (snapshot)
                     (list (length (claude-manager-test-fake-timers))
                           (length (claude-manager-host-eat-test--new-timers
                                    snapshot)))))
           fresh-timers)
      (claude-manager-test-settle 0.3)
      (setq fresh-timers (funcall timers fresh-snapshot))
      (claude-manager-host-kill (car fresh))
      (claude-manager-test-settle 0.3)
      (let* ((snapshot (copy-sequence timer-list))
             (s (claude-manager-host-eat-test--prompt-start))
             (old (car s))
             (buf (claude-manager-host-buffer old))
             (errors (claude-manager-host-eat-test--sentinel-errors buf))
             (old-ends nil)
             (new-ends nil))
        (claude-manager-host-on-exit old (lambda (h) (push h old-ends)))
        (claude-manager-host-eat-test--answer s "secret" 30)
        (signal-process (get-buffer-process buf) 'SIGKILL)
        ;; Blocks without reading: the process is dead, its sentinel pending.
        (call-process "sleep" nil nil nil "0.5")
        ;; Control: Emacs has not handled the end yet.
        (should-not old-ends)
        (let* ((new (claude-manager-host-eat-test--restart backend old))
               (filter-errors
                (progn (should (eq buf (claude-manager-host-buffer new)))
                       (claude-manager-host-eat-test--filter-errors buf))))
          (claude-manager-host-on-exit new (lambda (h) (push h new-ends)))
          (should (claude-manager-host-eat-test--rec-file new "ready" 10))
          (claude-manager-test-settle 0.5)
          (should-not (funcall errors))
          (should-not (funcall filter-errors))
          ;; The new terminal is still there.
          (should (buffer-local-value 'eat-terminal buf))
          (should (claude-manager-host-live-p new))
          (should (equal (list old) old-ends))
          (should-not new-ends)
          (should (equal fresh-timers (funcall timers snapshot)))
          (let ((session (cons new (claude-manager-host-eat-test--rec-dir new))))
            (claude-manager-host-eat-test--print
             session (concat "LATER\r\n" claude-manager-host-eat-test--prompt))
            (claude-manager-host-eat-test--wait-drawn session "LATER")
            (claude-manager-host-eat-test--wait-drawn
             session "password to unlock default:")
            (claude-manager-test-settle 0.5)
            (should (equal "" (claude-manager-host-eat-test--input session)))
            (should-not (string-search
                         "Process " (claude-manager-core-test-text buf)))))))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-killing-the-old-handle-does-not-kill-the-new-run
    "reuse T14: the old handle has let go of the buffer that the new run uses."
  (pcase-let ((`(,old . ,buf) (claude-manager-host-eat-test--dead-run)))
    (let ((new (claude-manager-host-eat-test--restart
                (claude-manager-host-eat-test--make) old)))
      (should (eq buf (claude-manager-host-buffer new)))
      (should (claude-manager-host-eat-test--rec-file new "args" 10))
      (claude-manager-host-kill old)
      (claude-manager-host-kill old)
      (claude-manager-test-settle 0.3)
      (should (claude-manager-host-live-p new))
      (should (buffer-live-p buf))
      (should (eq buf (claude-manager-host-buffer new)))
      (should-not (claude-manager-host-last-buffer old))
      (should-not (claude-manager-host-buffer old))
      (should-not (claude-manager-host-live-p old))
      (claude-manager-host-kill new)
      (should-not (buffer-live-p buf)))))

(defun claude-manager-host-eat-test--leftover-counts (buf snapshot)
  "Count the cleanups of BUF, the fake timers and the timers since SNAPSHOT."
  (list :cleanups (length (buffer-local-value 'kill-buffer-hook buf))
        :fake-timers (length (claude-manager-test-fake-timers))
        :timers (length (claude-manager-host-eat-test--new-timers snapshot))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-restarts-do-not-accumulate-cleanups-or-timers
    "reuse T15: after three restarts a buffer holds what a fresh one does, and killing it ends only the last run."
  (claude-manager-test-with-clock 1000.0
    (let* ((backend (claude-manager-host-eat-test--make))
           (snapshot (copy-sequence timer-list))
           (fresh (claude-manager-host-eat-test--run))
           (expected (claude-manager-host-eat-test--leftover-counts
                      (cdr fresh) snapshot))
           (counters nil))
      (claude-manager-host-kill (car fresh))
      (claude-manager-test-settle 0.3)
      (setq snapshot (copy-sequence timer-list))
      (pcase-let ((`(,h . ,buf) (claude-manager-host-eat-test--run)))
        (push (claude-manager-host-contract--counter h) counters)
        (dotimes (_ 3)
          (claude-manager-host-eat-test--end h)
          (setq h (claude-manager-host-eat-test--restart backend h))
          (should (eq buf (claude-manager-host-buffer h)))
          (should (claude-manager-host-eat-test--rec-file h "args" 10))
          (push (claude-manager-host-contract--counter h) counters))
        (claude-manager-test-settle 0.3)
        (should (equal expected (claude-manager-host-eat-test--leftover-counts
                                 buf snapshot)))
        (kill-buffer buf)
        (should (claude-manager-test-wait-until
                 (lambda () (= 1 (car (funcall (car counters)))))))
        (claude-manager-test-settle 0.3)
        (should (equal '(1 1 1 1)
                       (mapcar (lambda (c) (car (funcall c))) counters)))
        (should-not (claude-manager-test-fake-timers))
        (should-not (claude-manager-host-eat-test--new-timers snapshot))))))

(defun claude-manager-host-eat-test--undo-everything (buf)
  "Undo in BUF, as the user would, until there is nothing left to undo."
  (with-current-buffer buf
    (let ((inhibit-read-only t)
          (last-command nil)
          (steps 0))
      (condition-case nil
          (while (< steps 200)
            (undo)
            (setq last-command 'undo
                  steps (1+ steps)))
        (error nil)))))

(defun claude-manager-host-eat-test--should-have-forgotten (buf text)
  "Fail if the undo history of BUF holds TEXT, or if undoing brings it back."
  (with-current-buffer buf
    (let ((print-circle t)
          (print-length nil)
          (print-level nil))
      (should-not (and (string-search text (prin1-to-string buffer-undo-list))
                       t))))
  (claude-manager-host-eat-test--undo-everything buf)
  (should-not (and (string-search text (claude-manager-core-test-text buf)) t)))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-undo-does-not-bring-back-the-previous-run
    "reuse T37: neither after a restart nor after the new run ends is the old text undoable."
  (let ((claude-manager-idle-output-interval nil))
    (dolist (moment '(running ended))
      (ert-info ((format "new run: %s" moment))
        (pcase-let ((`(,old . ,buf)
                     (claude-manager-host-eat-test--dead-run
                      "OLD-CONVERSATION\r\n")))
          (should (string-search "OLD-CONVERSATION"
                                 (claude-manager-core-test-text buf)))
          (let ((new (claude-manager-host-eat-test--restart
                      (claude-manager-host-eat-test--make) old)))
            (should (eq buf (claude-manager-host-buffer new)))
            (should (claude-manager-host-eat-test--rec-file new "args" 10))
            (claude-manager-host-eat-test--read buf "NEW-RUN\r\n")
            (when (eq moment 'ended)
              (claude-manager-host-eat-test--end new))
            (claude-manager-host-eat-test--should-have-forgotten
             buf "OLD-CONVERSATION")
            (claude-manager-host-kill new)))))))

(provide 'claude-manager-host-eat-test)
;;; claude-manager-host-eat-test.el ends here
