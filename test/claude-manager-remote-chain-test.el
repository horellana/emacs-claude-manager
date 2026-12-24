;;; claude-manager-remote-chain-test.el --- The preflight follows continued conversations  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Tasks 6.3 and 6.4 of resume-background-session.
;;
;; T610-T632, the table of claude-manager-chain-test-helper.el, run the text of
;; `claude-manager-remote--preflight-script' with `dash' and `bash' in the HOME
;; and PATH of the fake remote.  With resume=1 it prints one `chain=ID' line per
;; id, in order, and one `target=ID' line.
;;
;; T644-T646 and T650-T656 run the whole preflight over test/bin/ssh-stub and
;; check the plist: `:chain', `:target', `:background', `:background-claude-id'
;; and `:orphan'.  The orphan cases need real processes: `pgrep' and `ps' are
;; the behaviour under test.  Every process started is registered for cleanup.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-remote-test-helper)
(require 'claude-manager-chain-test-helper)
(require 'claude-manager-remote nil t)

(defun claude-manager-remote-chain-test--script (shell resume env)
  "Run the preflight script with SHELL for conversation A, ENV added.
RESUME is 0 or 1.  Return the lines of its output."
  (let ((id (claude-manager-remote--quote (claude-manager-chain-test-id "A")))
        (path (or (executable-find shell)
                  (ert-fail (format "%s not found: add it to manifest.scm" shell))))
        (stub-path (getenv "SSH_STUB_PATH")))
    (with-temp-buffer
      (let ((status (apply #'call-process "timeout" nil (list t nil) nil
                           "20" "env" "-i"
                           (concat "HOME=" claude-manager-remote-test-home)
                           (concat "PATH=" stub-path)
                           "SSH_STUB_AUTH=ok"
                           (append
                            env
                            (list path "-c"
                                  (concat
                                   (format "dir=; id=%s; sid=%s; resume=%d\n"
                                           id id resume)
                                   claude-manager-remote--preflight-script))))))
        (should (eql 0 status)))
      (split-string (buffer-string) "\n" t))))

(defun claude-manager-remote-chain-test--values (key lines)
  "The values of the `KEY=' lines of LINES, in order."
  (let ((prefix (concat key "=")))
    (cl-loop for line in lines
             when (string-prefix-p prefix line)
             collect (substring line (length prefix)))))

(defun claude-manager-remote-chain-test--row (id)
  (claude-manager-remote-test-with
    (dolist (shell '("dash" "bash"))
      (ert-info (shell :prefix "shell: ")
        (claude-manager-chain-test-run-row
         id claude-manager-remote-test-home
         (lambda (_claude-id env)
           (let* ((lines (claude-manager-remote-chain-test--script shell 1 env))
                  (targets (claude-manager-remote-chain-test--values
                            "target" lines)))
             (should (= 1 (length targets)))
             (list :chain (claude-manager-remote-chain-test--values "chain" lines)
                   :target (car targets)))))))))

(claude-manager-chain-test-define-cases
 claude-manager-remote-chain claude-manager-remote-chain-test--row)

;;; The whole preflight

(defun claude-manager-remote-chain-test--preflight (&optional resume)
  "Preflight conversation A over the stub (RESUME as in `--preflight').
Return the plist; fail on an error."
  (let (calls)
    (claude-manager-remote--preflight
     (list :user nil :host "testhost" :port nil
           :path claude-manager-remote-test-home)
     (claude-manager-chain-test-id "A") resume nil
     (lambda (&rest args) (push args calls)))
    (should (claude-manager-test-wait-until (lambda () calls) 30))
    (should (null (cadr (car calls))))
    (car (car calls))))

(defun claude-manager-remote-chain-test--base ()
  (claude-manager-chain-test-base claude-manager-remote-test-home))

(defun claude-manager-remote-chain-test--moved ()
  "A was continued in B, which has turns."
  (claude-manager-chain-test-walk (claude-manager-remote-chain-test--base) "AB"))

(defun claude-manager-remote-chain-test--agents (&rest entries)
  (claude-manager-remote-test-agents-write
   (apply #'claude-manager-test-agents-list entries)))

(defun claude-manager-remote-chain-test--bg-entry (&optional pid)
  "The background entry of conversation B, with PID or none."
  (claude-manager-test-agents-entry
   "background" claude-manager-test-bg-short-id
   (claude-manager-chain-test-id "B") "working" pid))

(ert-deftest claude-manager-remote-preflight-emits-no-chain-when-not-resuming ()
  "T644 (guard): resume=0: no `chain=' or `target=' line, both keys nil."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (dolist (shell '("dash" "bash"))
      (ert-info (shell :prefix "shell: ")
        (let ((lines (claude-manager-remote-chain-test--script shell 0 nil)))
          (should (claude-manager-remote-chain-test--values "home" lines))
          (should-not (claude-manager-remote-chain-test--values "chain" lines))
          (should-not (claude-manager-remote-chain-test--values "target" lines)))))
    (let ((pre (claude-manager-remote-chain-test--preflight nil)))
      (should-not (plist-get pre :chain))
      (should-not (plist-get pre :target)))))

(ert-deftest claude-manager-remote-preflight-finds-the-continuation-in-background-in-one-call ()
  "T645: A continued in B, B in background: the four keys, one ssh call."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (claude-manager-remote-chain-test--agents
     (claude-manager-remote-chain-test--bg-entry))
    (let ((pre (claude-manager-remote-chain-test--preflight t)))
      (should (equal (claude-manager-chain-test-ids "AB") (plist-get pre :chain)))
      (should (equal (claude-manager-chain-test-id "B") (plist-get pre :target)))
      (should (equal claude-manager-test-bg-short-id (plist-get pre :background)))
      (should (equal (claude-manager-chain-test-id "B")
                     (plist-get pre :background-claude-id))))
    (should (= 1 (length (claude-manager-remote-test-calls))))))

(ert-deftest claude-manager-remote-preflight-follows-the-continuation-on-a-claude-without-agents ()
  "T646: `agents' unsupported: no background session, the target is still B."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (claude-manager-remote-test-agents-flag "agents-unsupported")
    (let ((pre (claude-manager-remote-chain-test--preflight t)))
      (should-not (plist-get pre :background))
      (should (equal (claude-manager-chain-test-id "B") (plist-get pre :target))))))

;;; Orphans (6.4)

(ert-deftest claude-manager-remote-preflight-reports-a-live-process-of-the-continuation-as-orphan ()
  "T650: a live `--resume B' or `--session-id B' is the orphan."
  :tags '(:integration)
  (dolist (option '("--resume" "--session-id"))
    (ert-info (option)
      (claude-manager-remote-test-with
        (claude-manager-remote-chain-test--moved)
        (let ((orphan (claude-manager-remote-test-spawn
                       "claude" option (claude-manager-chain-test-id "B"))))
          (should (equal (cdr orphan)
                         (plist-get (claude-manager-remote-chain-test--preflight t)
                                    :orphan))))))))

(ert-deftest claude-manager-remote-preflight-reports-a-live-process-of-a-middle-conversation-as-orphan ()
  "T651: chain A, B, C and a live process of B."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-chain-test-walk (claude-manager-remote-chain-test--base) "ABC")
    (let ((orphan (claude-manager-remote-test-spawn
                   "claude" "--resume" (claude-manager-chain-test-id "B"))))
      (should (equal (cdr orphan)
                     (plist-get (claude-manager-remote-chain-test--preflight t)
                                :orphan))))))

(ert-deftest claude-manager-remote-preflight-does-not-count-the-process-of-a-background-entry-as-orphan ()
  "T652: a forked background process whose pid is in a `background' entry."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (let ((bg (claude-manager-remote-test-spawn
               "claude" "--session-id" (claude-manager-chain-test-id "B")
               "--fork-session" "--resume" "/x")))
      (claude-manager-remote-chain-test--agents
       (claude-manager-remote-chain-test--bg-entry (car bg)))
      (let ((pre (claude-manager-remote-chain-test--preflight t)))
        (should (equal claude-manager-test-bg-short-id (plist-get pre :background)))
        (should-not (plist-get pre :orphan))))))

(ert-deftest claude-manager-remote-preflight-does-not-count-a-pty-host-process-as-orphan ()
  "T653: `--bg-pty-host' far down a long command line, entry without pid."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (claude-manager-remote-test-spawn
     "claude" (make-string 300 ?x) "--bg-pty-host" "/tmp/pty.sock"
     "--resume" (claude-manager-chain-test-id "B"))
    (claude-manager-remote-chain-test--agents
     (claude-manager-remote-chain-test--bg-entry nil))
    (let ((pre (claude-manager-remote-chain-test--preflight t)))
      (should (equal claude-manager-test-bg-short-id (plist-get pre :background)))
      (should-not (plist-get pre :orphan)))))

(ert-deftest claude-manager-remote-preflight-finds-a-real-orphan-next-to-a-background-process ()
  "T654: the background process of B, then an orphan `--resume A'."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (let ((bg (claude-manager-remote-test-spawn
               "claude" "--resume" (claude-manager-chain-test-id "B")))
          (orphan (claude-manager-remote-test-spawn
                   "claude" "--resume" (claude-manager-chain-test-id "A"))))
      (claude-manager-remote-chain-test--agents
       (claude-manager-remote-chain-test--bg-entry (car bg)))
      (let ((pre (claude-manager-remote-chain-test--preflight t)))
        (should (equal claude-manager-test-bg-short-id (plist-get pre :background)))
        (should (equal (cdr orphan) (plist-get pre :orphan)))))))

(ert-deftest claude-manager-remote-preflight-counts-a-process-listed-as-interactive-as-orphan ()
  "T655: only `background' entries exclude a pid."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (let ((orphan (claude-manager-remote-test-spawn
                   "claude" "--resume" (claude-manager-chain-test-id "B"))))
      (claude-manager-remote-chain-test--agents
       (claude-manager-test-agents-entry
        "interactive" "0c3d9e11" (claude-manager-chain-test-id "B")
        "idle" (car orphan)))
      (should (equal (cdr orphan)
                     (plist-get (claude-manager-remote-chain-test--preflight t)
                                :orphan))))))

(ert-deftest claude-manager-remote-preflight-compares-background-pids-whole ()
  "T656: entries whose pids are one digit short of, or longer than, the orphan's."
  :tags '(:integration)
  (claude-manager-remote-test-with
    (claude-manager-remote-chain-test--moved)
    (let ((orphan (claude-manager-remote-test-spawn
                   "claude" "--resume" (claude-manager-chain-test-id "B"))))
      (claude-manager-remote-chain-test--agents
       (claude-manager-remote-chain-test--bg-entry (/ (car orphan) 10))
       (claude-manager-remote-chain-test--bg-entry (1+ (* 10 (car orphan)))))
      (let ((pre (claude-manager-remote-chain-test--preflight t)))
        (should (equal claude-manager-test-bg-short-id (plist-get pre :background)))
        (should (equal (cdr orphan) (plist-get pre :orphan)))))))

(provide 'claude-manager-remote-chain-test)
;;; claude-manager-remote-chain-test.el ends here
