;;; claude-manager-sh-portability-test.el --- The sh scripts under the macOS /bin/sh  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T703-T706: the /bin/sh of macOS is bash 3.2.57, which finds the end of a
;; `$(...)' by counting parentheses, so a `case' pattern written `x)' inside
;; one is a syntax error there; `(x)' is not.  dash and bash 5 accept both, so
;; no shell at hand reproduces it: the check is static.  It cuts every
;; substitution where bash 3.2 would and asks `dash -n' whether the text is a
;; complete script.  A missing dash fails the test (it never skips): add it to
;; manifest.scm.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-worktrees nil t)
(require 'claude-manager-remote nil t)
(require 'claude-manager-core nil t)
(require 'claude-manager-hooks nil t)

(declare-function claude-manager-worktrees-command "claude-manager-worktrees")
(declare-function claude-manager-remote--filter-command "claude-manager-remote")
(declare-function claude-manager-core--remote-script "claude-manager-core")
(declare-function claude-manager-core--end-orphan-script "claude-manager-core")
(declare-function claude-manager-core--stop-background-script "claude-manager-core")

(defvar claude-manager-remote--preflight-script)
(defvar claude-manager-hooks-script)

;;; The check

(defun claude-manager-sh-portability-test--dash ()
  "Return the absolute path of dash, or fail the test."
  (or (executable-find "dash")
      (ert-fail "dash not found: add it to manifest.scm")))

(defun claude-manager-sh-portability-test--substitutions (script)
  "Return the body of every `$(...)' of SCRIPT, cut where bash 3.2 would.
A body ends at the `)' that balances its `$(' by counting the parentheses
outside quotes and comments.  Arithmetic `$((...))' is not a substitution."
  (let ((len (length script))
        (pos 0)
        (bodies nil))
    (cl-labels
        ((looking (text)
           (let ((end (+ pos (length text))))
             (and (<= end len) (string= text (substring script pos end)))))
         (substitution-p ()
           (and (looking "$(") (not (looking "$(("))))
         (substitution ()
           (cl-incf pos 2)
           (let ((start pos))
             (if (code t)
                 (progn (push (substring script start pos) bodies)
                        (cl-incf pos))
               (push (substring script start) bodies))))
         (double-quoted ()
           (cl-incf pos)
           (while (and (< pos len) (/= (aref script pos) ?\"))
             (cond ((= (aref script pos) ?\\) (cl-incf pos 2))
                   ((substitution-p) (substitution))
                   (t (cl-incf pos))))
           (cl-incf pos))
         (code (inside)
           ;; Non-nil when INSIDE and `pos' is left on the closing `)'.
           (let ((depth 0)
                 (closed nil))
             (while (and (not closed) (< pos len))
               (pcase (aref script pos)
                 (?\\ (cl-incf pos 2))
                 (?\' (let ((end (cl-position ?\' script :start (1+ pos))))
                        (setq pos (if end (1+ end) len))))
                 (?\" (double-quoted))
                 ((and ?# (guard (or (= pos 0)
                                     (memq (aref script (1- pos))
                                           '(?\s ?\t ?\n ?\; ?& ?| ?\( ?\))))))
                  (setq pos (or (cl-position ?\n script :start pos) len)))
                 ((guard (substitution-p)) (substitution))
                 (?\( (cl-incf depth) (cl-incf pos))
                 (?\) (if (and inside (= depth 0))
                          (setq closed t)
                        (cl-decf depth)
                        (cl-incf pos)))
                 (_ (cl-incf pos))))
             closed)))
      (code nil))
    (nreverse bodies)))

(defun claude-manager-sh-portability-test--check (script)
  "Return (:bad BODIES :count N) for the command substitutions of SCRIPT.
N is how many there are and BODIES those that are not a complete script."
  (let ((dash (claude-manager-sh-portability-test--dash))
        (bodies (claude-manager-sh-portability-test--substitutions script)))
    (list :bad (cl-remove-if
                (lambda (body)
                  (eql 0 (call-process dash nil nil nil "-n" "-c" body)))
                bodies)
          :count (length bodies))))

(defun claude-manager-sh-portability-test--unquote (word)
  "Return the string that the shell word WORD stands for, as dash reads it."
  (let ((dash (claude-manager-sh-portability-test--dash)))
    (with-temp-buffer
      (should (eql 0 (call-process dash nil t nil "-c"
                                   (concat "printf %s " word))))
      (buffer-string))))

;;; The worktrees script

(ert-deftest claude-manager-sh-portability-worktrees-script-parses-in-bash-3-2-substitutions ()
  "T703: no substitution of the worktrees script is cut by bash 3.2."
  :tags '(:integration)
  (dolist (resolve '(nil t))
    (ert-info ((if resolve "resolve" "measure") :prefix "mode: ")
      (let ((result (claude-manager-sh-portability-test--check
                     (claude-manager-worktrees-command "/tmp/repo" resolve))))
        (should (> (plist-get result :count) 0))
        (should (equal nil (plist-get result :bad)))))))

;;; The check itself

(ert-deftest claude-manager-sh-portability-check-flags-an-unparenthesised-case-pattern-in-a-substitution ()
  "T704: `x)' inside `$(...)' is reported, however the substitution is placed."
  :tags '(:integration)
  (dolist (script '("v=$(case $x in a) echo 1 ;; esac)"
                    "v=\"$(case $x in a) echo 1 ;; esac)\""
                    "v=$(echo \"$(case $x in a) echo 1 ;; esac)\")"
                    "v=$(case $x in (a) echo 1 ;; b) echo 2 ;; esac)"))
    (ert-info (script :prefix "script: ")
      (should (plist-get (claude-manager-sh-portability-test--check script)
                         :bad)))))

(ert-deftest claude-manager-sh-portability-check-accepts-portable-scripts ()
  "T705: constructs that bash 3.2 parses are not reported."
  :tags '(:integration)
  (pcase-dolist (`(,script ,count)
                 '(("v=$(case $x in (a) echo 1 ;; esac)" 1)
                   ("case $x in a) echo 1 ;; esac" 0)
                   ("v=$(printf %s ')')" 1)
                   ("i=$((i + 1))" 0)
                   ("# it's a comment\nv=$(echo 1)" 1)))
    (ert-info (script :prefix "script: ")
      (should (equal (list :bad nil :count count)
                     (claude-manager-sh-portability-test--check script))))))

;;; The other scripts that run on the host

(defun claude-manager-sh-portability-test--launch-script ()
  "The launch script of a host with `security' and a password waiting."
  (claude-manager-core--remote-script
   "/home/u/.cache/claude-manager/s.sock"
   '(:security "/usr/bin/security" :timeout "/usr/bin/timeout"
     :nc "/usr/bin/nc" :jq "/usr/bin/jq" :claude "/usr/bin/claude")
   "/home/u/repo" '("--resume" "id") "0123abcd" "secret"))

(defun claude-manager-sh-portability-test--stop-background-body ()
  "The script that the stop-background command gives to its `sh -c'."
  (let* ((command (claude-manager-core--stop-background-script
                   "/usr/bin/claude" "/usr/bin/jq" "/usr/bin/timeout"
                   "abc123" "claude-id" "root-id"))
         (marker (string-search "sh -c " command)))
    (should marker)
    (claude-manager-sh-portability-test--unquote
     (substring command (+ marker (length "sh -c "))))))

(ert-deftest claude-manager-sh-portability-other-host-scripts-parse-in-bash-3-2-substitutions ()
  "T706: the other scripts of the host have no substitution cut by bash 3.2."
  :tags '(:integration)
  ;; Each entry is (NAME SCRIPT MINIMUM EXACT): EXACT nil checks MINIMUM only.
  (pcase-dolist
      (`(,name ,script ,minimum ,exact)
       (list
        (list "preflight" claude-manager-remote--preflight-script 1 nil)
        (list "launch" (claude-manager-sh-portability-test--launch-script) 1 nil)
        (list "stop-background"
              (claude-manager-sh-portability-test--stop-background-body) 1 2)
        (list "end-orphan" (claude-manager-core--end-orphan-script 12345) 0 nil)
        (list "transcript filter"
              (claude-manager-remote--filter-command "/home/u/t.jsonl") 0 nil)
        (list "bin/claude-manager-hook"
              (with-temp-buffer
                (insert-file-contents claude-manager-hooks-script)
                (buffer-string))
              1 nil)))
    (ert-info (name :prefix "script: ")
      (let ((result (claude-manager-sh-portability-test--check script)))
        (should (>= (plist-get result :count) minimum))
        (when exact
          (should (= exact (plist-get result :count))))
        (should (equal nil (plist-get result :bad)))))))

(provide 'claude-manager-sh-portability-test)
;;; claude-manager-sh-portability-test.el ends here
