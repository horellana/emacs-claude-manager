;;; claude-manager-remote-test-helper.el --- Fake remote host for tests  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Test infrastructure for remote sessions: `claude-manager-remote-test-with'
;; builds a fake "remote" host (a HOME directory plus a PATH of symlinks) that
;; test/bin/ssh-stub runs commands in, points `claude-manager-ssh-program' at
;; the stub and logs every stub call.  See the header of test/bin/ssh-stub for
;; what the stub does.
;;
;; Usage:
;;
;;   (claude-manager-remote-test-with
;;     :hide '("jq")                  ; programs missing on the remote
;;     :programs '("uname" "claude" "git" "security")  ; fakes on remote PATH
;;     :login-programs '("claude")    ; fakes only on the login PATH
;;     :env '("SSH_STUB_UNAME=Darwin" "SSH_STUB_AUTH")  ; extra stub env
;;     BODY...)
;;
;; The keywords are optional and come first.  Defaults: the remote PATH
;; mirrors the local one minus emacs, emacsclient, ssh and claude (and :hide),
;; with the fake `uname', `claude' and `git' of test/bin/remote/ in front;
;; SSH_STUB_AUTH=ok (an `:env' entry of the same variable wins; a bare name
;; such as \"SSH_STUB_AUTH\" unsets it).  A program named in :programs or
;; :login-programs is looked up in test/bin/remote/, then in
;; test/bin/remote-nc-no-unix/ (so \"nc\" there is the nc without -U).
;;
;; Inside BODY the specials `claude-manager-remote-test-home' (the remote
;; HOME, a short /tmp/cm-* path so Unix socket paths fit), `-log' (the stub
;; log), `-bin' and `-login-bin' (directories of fakes) are bound.  Everything
;; started on the "remote" with HOME there is killed when BODY ends.
;; Runs inside `claude-manager-test-with-env' unless already inside one.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defvar claude-manager-ssh-program)

(defconst claude-manager-remote-test-stub
  (expand-file-name "ssh-stub" claude-manager-test-bin-dir)
  "Absolute path of the ssh stub.")

(defconst claude-manager-remote-test-fakes-dirs
  (list (expand-file-name "remote/" claude-manager-test-bin-dir)
        (expand-file-name "remote-nc-no-unix/" claude-manager-test-bin-dir))
  "Directories searched, in order, for fake remote programs.")

(defconst claude-manager-remote-test-always-hidden
  '("emacs" "emacsclient" "ssh" "claude")
  "Programs never visible on the fake remote PATH unless a fake is linked.")

(defvar claude-manager-remote-test-home nil
  "HOME of the fake remote host inside `claude-manager-remote-test-with'.")

(defvar claude-manager-remote-test-log nil
  "Absolute path of the ssh-stub log directory inside `claude-manager-remote-test-with'.")

(defvar claude-manager-remote-test-bin nil
  "Directory of fake programs on the remote PATH.")

(defvar claude-manager-remote-test-login-bin nil
  "Directory of fake programs only on the remote login PATH.")

(defvar claude-manager-remote-test--orphans nil
  "Process group ids spawned by `claude-manager-remote-test-spawn-orphan'.")

;;; Building the fake remote

(defun claude-manager-remote-test--fake (name)
  "Return the path of fake program NAME, or signal an error."
  (or (cl-some (lambda (dir)
                 (let ((f (expand-file-name name dir)))
                   (and (file-executable-p f) f)))
               claude-manager-remote-test-fakes-dirs)
      (error "No fake remote program %s" name)))

(defun claude-manager-remote-test--link-fakes (dir names)
  "Create DIR with a symlink to the fake program of each of NAMES."
  (make-directory dir t)
  (dolist (name names)
    (make-symbolic-link (claude-manager-remote-test--fake name)
                        (expand-file-name name dir)))
  dir)

(defun claude-manager-remote-test--mirror-path (hidden)
  "Return a PATH string mirroring the local `exec-path' without names in HIDDEN.
The test/bin directory is left out entirely (it holds the guards)."
  (let (mirrors)
    (dolist (dir exec-path)
      (when (and (stringp dir) (file-directory-p dir)
                 (not (file-equal-p dir claude-manager-test-bin-dir)))
        (let ((mirror (claude-manager-test-make-socket-dir)))
          (dolist (name (directory-files dir nil
                                         directory-files-no-dot-files-regexp))
            (unless (member name hidden)
              (make-symbolic-link (expand-file-name name dir)
                                  (expand-file-name name mirror))))
          (push mirror mirrors))))
    (mapconcat #'identity (nreverse mirrors) ":")))

(defun claude-manager-remote-test--env-name (entry)
  "Return the variable name of process-environment ENTRY."
  (car (split-string entry "=")))

(defun claude-manager-remote-test--run (options thunk)
  "Run THUNK in a fake remote configured by plist OPTIONS (see the header)."
  (let ((call (lambda ()
                (claude-manager-remote-test--run-1 options thunk))))
    (if claude-manager-test-root
        (funcall call)
      (claude-manager-test-with-env (funcall call)))))

(defun claude-manager-remote-test--run-1 (options thunk)
  (let* ((hide (append claude-manager-remote-test-always-hidden
                       (plist-get options :hide)))
         (programs (if (plist-member options :programs)
                       (plist-get options :programs)
                     '("uname" "claude" "git")))
         (login-programs (plist-get options :login-programs))
         (extra-env (plist-get options :env))
         (home (claude-manager-test-make-socket-dir))
         (aux (claude-manager-test-make-socket-dir))
         (claude-manager-remote-test-home home)
         (claude-manager-remote-test-bin
          (claude-manager-remote-test--link-fakes
           (expand-file-name "bin" aux) programs))
         (claude-manager-remote-test-login-bin
          (claude-manager-remote-test--link-fakes
           (expand-file-name "login-bin" aux) login-programs))
         (claude-manager-remote-test-log
          (let ((d (expand-file-name "ssh-stub-log" aux)))
            (make-directory d t)
            d))
         (path (concat claude-manager-remote-test-bin ":"
                       (claude-manager-remote-test--mirror-path hide)))
         (process-environment
          (append extra-env
                  (list (concat "SSH_STUB_HOME=" home)
                        (concat "SSH_STUB_PATH=" path)
                        (concat "SSH_STUB_LOG=" claude-manager-remote-test-log)
                        (concat "SSH_STUB_LOGIN_PATH="
                                claude-manager-remote-test-login-bin)
                        "SSH_STUB_AUTH=ok")
                  process-environment))
         (claude-manager-ssh-program claude-manager-remote-test-stub)
         (claude-manager-remote-test--orphans nil))
    (unwind-protect (funcall thunk)
      (claude-manager-remote-test--cleanup home))))

(defmacro claude-manager-remote-test-with (&rest body)
  "Run BODY with a fake remote host; see the file header for the keywords."
  (declare (indent 0))
  (let (options)
    (while (keywordp (car body))
      (push (pop body) options)
      (push (pop body) options))
    `(claude-manager-remote-test--run (list ,@(nreverse options))
                                      (lambda () ,@body))))

;;; Processes

(defun claude-manager-remote-test--read-file (file)
  "Return the contents of FILE as a unibyte string, or nil."
  (ignore-errors
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (buffer-string))))

(defun claude-manager-remote-test--home-pids (home)
  "Pids of live processes whose environment has HOME=HOME, except Emacs."
  (let ((needle (regexp-quote (concat "HOME=" home "\0")))
        pids)
    (dolist (pid (list-system-processes))
      (let ((env (claude-manager-remote-test--read-file
                  (format "/proc/%d/environ" pid))))
        (when (and env (not (= pid (emacs-pid)))
                   (string-match-p needle (concat env "\0")))
          (push pid pids))))
    pids))

(defun claude-manager-remote-test--cleanup (home)
  "Kill orphans and every process whose environment has HOME=HOME.
Whole process groups go first, and the scan repeats until nothing is left,
so a process that forks during the scan cannot escape."
  (dolist (pgid claude-manager-remote-test--orphans)
    (ignore-errors (signal-process (- pgid) 9)))
  (let ((deadline (+ (float-time) 5)) pids)
    (while (and (setq pids (claude-manager-remote-test--home-pids home))
                (< (float-time) deadline))
      (dolist (pid pids)
        (let ((pgrp (alist-get 'pgrp (ignore-errors (process-attributes pid)))))
          (when (and pgrp (> pgrp 1) (not (= pgrp (alist-get 'pgrp (process-attributes (emacs-pid))))))
            (ignore-errors (signal-process (- pgrp) 9))))
        (ignore-errors (signal-process pid 9)))
      (sleep-for 0.02)
      ;; Zombies keep their environment: only live ones count.
      (setq pids (cl-remove-if-not #'claude-manager-remote-test-process-alive-p
                                   (claude-manager-remote-test--home-pids home)))
      (unless pids (setq deadline 0)))))

(defun claude-manager-remote-test-group-alive-p (pgid)
  "Non-nil if some live (non-zombie) process belongs to process group PGID."
  (cl-some (lambda (pid)
             (let ((attrs (ignore-errors (process-attributes pid))))
               (and attrs
                    (eql (alist-get 'pgrp attrs) pgid)
                    (not (equal (alist-get 'state attrs) "Z")))))
           (list-system-processes)))

(defun claude-manager-remote-test-process-alive-p (pid)
  "Non-nil if process PID exists and is not a zombie."
  (let ((attrs (ignore-errors (process-attributes pid))))
    (and attrs (not (equal (alist-get 'state attrs) "Z")))))

(defun claude-manager-remote-test--cmdline (pid)
  (let ((raw (claude-manager-remote-test--read-file
              (format "/proc/%d/cmdline" pid))))
    (and raw (split-string raw "\0" t))))

(defun claude-manager-remote-test-spawn-orphan (id &rest options)
  "Start a detached fake remote claude for conversation ID; return its pgid.
It is `setsid sh -c LOOP claude --resume ID' (its argv is what `pgrep -f'
sees), in its own session and group, with the remote HOME.  Non-nil
`:ignore-term' in OPTIONS makes it ignore SIGTERM.  Killed when the
enclosing `claude-manager-remote-test-with' ends."
  (let* ((script (concat (if (plist-get options :ignore-term) "trap '' TERM; " "")
                         "while :; do sleep 0.2; done"))
         (process-environment
          (cons (concat "HOME=" claude-manager-remote-test-home)
                process-environment)))
    (call-process "sh" nil nil nil "-c"
                  "setsid \"$@\" </dev/null >/dev/null 2>&1 &"
                  "spawn" "sh" "-c" script "claude" "--resume" id)
    (let ((deadline (+ (float-time) 3)) pgid)
      (while (and (not pgid) (< (float-time) deadline))
        (dolist (pid (list-system-processes))
          (let ((cl (claude-manager-remote-test--cmdline pid)))
            (when (and cl (equal (last cl 3) (list "claude" "--resume" id))
                       (equal (car cl) "sh"))
              (setq pgid (alist-get 'pgrp (process-attributes pid))))))
        (unless pgid (sleep-for 0.02)))
      (unless pgid (error "Orphan for %s did not start" id))
      (push pgid claude-manager-remote-test--orphans)
      pgid)))

(defun claude-manager-remote-test-spawn (&rest args)
  "Start a detached fake process whose command line ends in ARGS.
It is `setsid sh -c LOOP ARGS...', in its own session and group, with the
remote HOME.  Return (PID . PGID).  Killed when the enclosing
`claude-manager-remote-test-with' ends."
  (let ((process-environment
         (cons (concat "HOME=" claude-manager-remote-test-home)
               process-environment)))
    (apply #'call-process "sh" nil nil nil "-c"
           "setsid \"$@\" </dev/null >/dev/null 2>&1 &"
           "spawn" "sh" "-c" "while :; do sleep 0.2; done" args))
  (let ((deadline (+ (float-time) 3)) found)
    (while (and (not found) (< (float-time) deadline))
      (dolist (pid (list-system-processes))
        (let ((cl (claude-manager-remote-test--cmdline pid)))
          (when (and cl (equal (car cl) "sh")
                     (equal (last cl (length args)) args))
            (setq found (cons pid (alist-get 'pgrp (process-attributes pid)))))))
      (unless found (sleep-for 0.02)))
    (unless found (error "Fake process %S did not start" args))
    (push (cdr found) claude-manager-remote-test--orphans)
    found))

;;; Stub log

(defun claude-manager-remote-test--record-files (suffix)
  "Record files of the stub log ending in SUFFIX, sorted by name (ns, pid)."
  (let ((files (and claude-manager-remote-test-log
                    (file-directory-p claude-manager-remote-test-log)
                    (directory-files claude-manager-remote-test-log t
                                     (concat "\\`[^.].*-" suffix "\\'") t))))
    ;; Equal-width ns values make string order the numeric order; the pid
    ;; breaks ties.
    (sort files
          (lambda (a b)
            (let ((na (file-name-nondirectory a))
                  (nb (file-name-nondirectory b)))
              (if (string-match "\\`\\([0-9]+\\)-\\([0-9]+\\)-" na)
                  (let ((ta (string-to-number (match-string 1 na)))
                        (pa (string-to-number (match-string 2 na))))
                    (if (string-match "\\`\\([0-9]+\\)-\\([0-9]+\\)-" nb)
                        (let ((tb (string-to-number (match-string 1 nb)))
                              (pb (string-to-number (match-string 2 nb))))
                          (or (< ta tb) (and (= ta tb) (< pa pb))))
                      (string< na nb)))
                (string< na nb)))))))

(defun claude-manager-remote-test--parse-call (text)
  "Parse call record TEXT into a plist (:pid :argv :exit), or nil."
  (let (cur done)
    (dolist (line (split-string text "\n"))
      (cond
       ((string-match "\\`CALL \\([0-9]+\\)\\'" line)
        (setq cur (list :pid (string-to-number (match-string 1 line))
                        :argv nil :open t :exit nil)))
       ((and cur (plist-get cur :open) (equal line "END"))
        (setq cur (plist-put cur :open nil))
        (setq cur (plist-put cur :argv (nreverse (plist-get cur :argv))))
        (setq done cur))
       ((and cur (plist-get cur :open))
        (setq cur (plist-put cur :argv
                             (cons (decode-coding-string
                                    (base64-decode-string line) 'utf-8)
                                   (plist-get cur :argv)))))))
    done))

(defun claude-manager-remote-test-calls ()
  "Return every stub call logged so far, oldest first.
Each is a plist (:pid PID :argv (STRING...) :exit CODE-or-nil)."
  (let (calls)
    (dolist (file (claude-manager-remote-test--record-files "call"))
      (let ((call (claude-manager-remote-test--parse-call
                   (or (claude-manager-remote-test--read-file file) ""))))
        (when call (push call calls))))
    (setq calls (nreverse calls))
    (dolist (file (claude-manager-remote-test--record-files "exit"))
      (let ((text (or (claude-manager-remote-test--read-file file) "")))
        (when (string-match "\\`EXIT \\([0-9]+\\) \\([0-9]+\\)" text)
          (let ((call (cl-find (string-to-number (match-string 1 text)) calls
                               :key (lambda (c) (plist-get c :pid)))))
            (when call
              (plist-put call :exit (string-to-number (match-string 2 text))))))))
    calls))

(defun claude-manager-remote-test-launch-calls ()
  "Stub calls that allocate a terminal (argv has -tt)."
  (cl-remove-if-not (lambda (c) (member "-tt" (plist-get c :argv)))
                    (claude-manager-remote-test-calls)))

(defun claude-manager-remote-test-preflight-calls ()
  "Stub calls that do not allocate a terminal (no -tt)."
  (cl-remove-if (lambda (c) (member "-tt" (plist-get c :argv)))
                (claude-manager-remote-test-calls)))

;;; Background sessions on the fake remote
;;
;; test/bin/remote/claude hands `agents' and `stop' to test/bin/claude-agents-stub,
;; whose state is in the remote HOME.  The `claude-manager-test-agents-*'
;; helpers of claude-manager-test-helper.el do the work; these just fill in HOME.

(defun claude-manager-remote-test-agents-install (fixture)
  "Make the fake remote list agents fixture FIXTURE."
  (claude-manager-test-agents-install claude-manager-remote-test-home fixture))

(defun claude-manager-remote-test-agents-write (text)
  "Make the fake remote answer `claude agents --json' with TEXT."
  (claude-manager-test-agents-write claude-manager-remote-test-home text))

(defun claude-manager-remote-test-agents-flag (flag &optional content)
  "Switch the stub FLAG on in the remote HOME."
  (claude-manager-test-agents-flag claude-manager-remote-test-home flag content))

(defun claude-manager-remote-test-agents-log ()
  "Calls `claude agents'/`claude stop' received on the fake remote."
  (claude-manager-test-agents-log claude-manager-remote-test-home))

(defun claude-manager-remote-test-agents-listed-p (short-id)
  "Non-nil if the fake remote still lists background id SHORT-ID."
  (claude-manager-test-agents-listed-p claude-manager-remote-test-home short-id))

;;; Delay of the stub

(defun claude-manager-remote-test-set-delay (secs)
  "Make every call of the ssh stub wait SECS seconds before it answers.
Nil removes the delay.  The stub reads the file $HOME/.ssh-stub-delay of the
fake remote at each call (see the header of test/bin/ssh-stub); it dies with
its process group while it waits."
  (let ((file (claude-manager-remote-test-file ".ssh-stub-delay")))
    (if secs
        (write-region (format "%s\n" secs) nil file nil 'silent)
      (ignore-errors (delete-file file)))))

;;; Remote files

(defun claude-manager-remote-test-file (name)
  "Absolute path of NAME inside the remote HOME."
  (expand-file-name name claude-manager-remote-test-home))

(defun claude-manager-remote-test-read (name)
  "Contents of file NAME in the remote HOME, or nil."
  (let ((s (claude-manager-remote-test--read-file
            (claude-manager-remote-test-file name))))
    (and s (decode-coding-string s 'utf-8))))

(defun claude-manager-remote-test-make-repo (name &optional subdirs)
  "Create a fake repository NAME under the remote HOME; return its path.
NAME may contain spaces and quotes.  SUBDIRS are created inside it."
  (let ((root (claude-manager-remote-test-file name)))
    (make-directory (expand-file-name ".git" root) t)
    (dolist (sub subdirs)
      (make-directory (expand-file-name sub root) t))
    root))

(provide 'claude-manager-remote-test-helper)
;;; claude-manager-remote-test-helper.el ends here
