;;; claude-manager-host-eat-test.el --- Tests for the eat terminal backend  -*- lexical-binding: t; -*-

;; The shared host contract (T1), the lifecycle of the buffer (T3, T4), the
;; buffer configuration (T5-T8), the keys (T9-T13), the buffer name (T14-T21),
;; the choice of backend (T30, T31) and the run without the old terminal
;; package (T37).  The program is test/bin/term-stub (or key-recorder), never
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
  (let ((eat-maximum-latency 0)         ; eat draws at once, no timer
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
    "redisplay T1: what Emacs reads from the pty is in the buffer as soon as the filter returns."
  (let ((eat-minimum-latency 5)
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
    "redisplay T2: with the buffer in a window, output is drawn when read and no timer follows."
  (let ((buf (claude-manager-host-eat-test--start-silent)))
    (save-window-excursion
      (switch-to-buffer buf)
      (should (get-buffer-window buf t))
      (claude-manager-host-eat-test--check-drawn-at-once buf))))

(claude-manager-host-eat-test--deftest
    claude-manager-host-eat-hidden-session-draws-output-at-once-and-leaves-nothing-pending
    "redisplay T3: with the buffer in no window, output is drawn when read and no timer follows."
  (let ((buf (claude-manager-host-eat-test--start-silent)))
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
      (should (claude-manager-host-eat-test--wait-for-text buf "FLOOD-END"))
      (should-not (claude-manager-host-eat-test--due-within-a-minute snapshot)))))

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


(provide 'claude-manager-host-eat-test)
;;; claude-manager-host-eat-test.el ends here
