;;; claude-manager-worktrees.el --- Claude worktrees of the repo of a session  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The WT column: how many git worktrees Claude Code created under
;; `<repo>/.claude/worktrees/' for the repo of a session and how much disk they
;; use.  One POSIX `sh' script, the same locally and over ssh, answers in two
;; modes: `resolve' (only the git common dir, cheap) and `measure' (the
;; worktrees and one `du').  The value is cached per repo, keyed by host and
;; git common dir, and recomputed by a scheduler: at most once per interval
;; and per repo, never two at the same time, and only after an event or a
;; manual refresh.  Hook events only mark the repo and arm a timer; every
;; process starts from a timer or from the refresh command.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-model)
(require 'claude-manager-faces)
(require 'claude-manager-remote)

(declare-function claude-manager-events-schedule-redraw "claude-manager-events")

(defcustom claude-manager-worktrees-timeout 30
  "Seconds after which the computation of the worktrees of a repo is killed."
  :type 'number
  :group 'claude-manager)

(defcustom claude-manager-worktrees-interval 60
  "Minimum seconds between two computations of the worktrees of one repo."
  :type 'number
  :group 'claude-manager)

;;; The script

(defconst claude-manager-worktrees-script
  (mapconcat
   #'identity
   '("case $dir in"
     "  '~') dir=$HOME ;;"
     "  '~/'*) dir=$HOME/${dir#??} ;;"
     "esac"
     "cd \"$dir\" 2>/dev/null || exit 3"
     "command -v git >/dev/null 2>&1 || exit 4"
     "[ \"$(git rev-parse --is-inside-work-tree 2>/dev/null)\" = true ] ||"
     "  { echo NOREPO; exit 0; }"
     "common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 5"
     "[ -n \"$common\" ] || exit 5"
     "printf 'COMMON %s\\n' \"$common\""
     "[ \"$mode\" = resolve ] && exit 0"
     "here=$(pwd -P)"
     "case $common in"
     "  */.git) top=${common%/.git} ;;"
     "  *) top=$(git worktree list --porcelain 2>/dev/null |"
     "       while IFS= read -r l; do"
     "         case $l in ('worktree '*) printf '%s\\n' \"${l#worktree }\"; break ;; esac"
     "       done) ;;"
     "esac"
     "paths=$(git worktree list --porcelain 2>/dev/null | {"
     "  p=; pr="
     "  while IFS= read -r l; do"
     "    case $l in"
     "      ('worktree '*) p=${l#worktree }; pr= ;;"
     "      (prunable*) pr=1 ;;"
     "      ('') case $p in"
     "             (\"$top\"/.claude/worktrees/?*)"
     "               if [ -z \"$pr\" ] && [ -d \"$p\" ]; then printf '%s\\n' \"$p\"; fi ;;"
     "           esac"
     "           p=; pr= ;;"
     "    esac"
     "  done"
     "  case $p in"
     "    (\"$top\"/.claude/worktrees/?*)"
     "      if [ -z \"$pr\" ] && [ -d \"$p\" ]; then printf '%s\\n' \"$p\"; fi ;;"
     "  esac"
     "})"
     "nl='"
     "'"
     "oifs=$IFS; IFS=$nl; set -f; set -- $paths; set +f; IFS=$oifs"
     "if [ $# -gt 0 ]; then"
     "  sizes=$(du -sk -- \"$@\" 2>/dev/null |"
     "    while IFS= read -r l; do printf '%s\\n' \"${l%%[!0-9]*}\"; done)"
     "  n=$(printf '%s\\n' \"$sizes\" | grep -c '^[0-9][0-9]*$')"
     "  [ \"$n\" -eq $# ] || exit 6"
     "  printf '%s\\n' \"$sizes\" |"
     "    while IFS= read -r kb; do printf 'WT %s %s\\n' \"$kb\" \"$1\"; shift; done"
     "  for p in \"$@\"; do"
     "    case $here in"
     "      \"$p\"|\"$p\"/*) printf 'INSIDE %s\\n' \"$p\" ;;"
     "    esac"
     "  done"
     "fi"
     "exit 0")
   "\n")
  "Body of the worktrees `sh' script; DIR and MODE are set before it.
Output lines: `COMMON PATH', `WT KB PATH', `INSIDE PATH' and `NOREPO'.  Exit 3
for a missing directory, 4 for no git, 5 when git cannot tell its common
dir and 6 when du did not measure every worktree.
The `case' patterns inside `$(...)' open with `(': the /bin/sh of macOS is
bash 3.2, which would otherwise end the substitution at their `)'.")

(defun claude-manager-worktrees-command (dir &optional resolve)
  "Return the script text that measures the worktrees of the repo of DIR.
RESOLVE non-nil only asks for the git common dir (mode `resolve')."
  (concat (format "dir=%s; mode=%s\n"
                  (claude-manager-remote--quote dir)
                  (if resolve "resolve" "measure"))
          claude-manager-worktrees-script))

;;; Parsing

(defun claude-manager-worktrees--lines (exit stdout)
  "Return the complete lines of STDOUT when EXIT is 0 and it ends in a newline."
  (and (eql exit 0) (stringp stdout)
       (string-suffix-p "\n" stdout)
       (split-string stdout "\n" t)))

(defun claude-manager-worktrees-parse-resolve (exit stdout)
  "Return (:common C) or (:norepo t) from the resolve run (EXIT STDOUT), or nil."
  (let ((lines (claude-manager-worktrees--lines exit stdout)))
    (if-let* ((common (cl-find-if (lambda (l) (string-prefix-p "COMMON " l))
                                  lines)))
        (list :common (substring common 7))
      (and (member "NOREPO" lines) (list :norepo t)))))

(defun claude-manager-worktrees-parse (exit stdout)
  "Return the result of the measure run (EXIT STDOUT), or nil if it failed.
The result is (:common C :count N :kb KB :paths PATHS :inside-paths PATHS), or
\(:norepo t) when the directory is not in a git repository."
  (let ((lines (claude-manager-worktrees--lines exit stdout))
        common paths inside (kb 0) (bad nil))
    (dolist (l lines)
      (cond
       ((string-prefix-p "COMMON " l)
        (unless common (setq common (substring l 7))))
       ((string-prefix-p "WT " l)
        (if (string-match "\\`WT \\([0-9]+\\) \\(.+\\)\\'" l)
            (progn (cl-incf kb (string-to-number (match-string 1 l)))
                   (push (match-string 2 l) paths))
          (setq bad t)))
       ((string-prefix-p "INSIDE " l)
        (push (substring l 7) inside))))
    (cond (bad nil)
          (common (list :common common :count (length paths) :kb kb
                        :paths (nreverse paths)
                        :inside-paths (nreverse inside)))
          ((member "NOREPO" lines) (list :norepo t)))))

;;; Format

(defun claude-manager-worktrees-format-size (kb)
  "Return KB kibibytes as a short text such as \"340M\" or \"1.2G\".
The value is rounded before the format and the unit are chosen."
  (let ((v (float kb)) (unit 0))
    (while (and (>= v 1024) (< unit 3))
      (setq v (/ v 1024) unit (1+ unit)))
    (when (and (>= (round v) 1024) (< unit 3))
      (setq v (/ (round v) 1024.0) unit (1+ unit)))
    (concat (if (< (/ (round (* v 10)) 10.0) 10)
                (format "%.1f" (/ (round (* v 10)) 10.0))
              (format "%d" (round v)))
            (substring "KMGT" unit (1+ unit)))))

(defun claude-manager-worktrees-format-cell (count kb &optional inside failed running)
  "Return the text of the WT cell for COUNT worktrees using KB kibibytes.
COUNT nil means never computed.  INSIDE adds `*', FAILED adds `?' and RUNNING
without a value shows an ellipsis.  The marks carry their own face and the
whole cell a `help-echo' saying what it means."
  (cond
   ((and (null count) running)
    (propertize "…" 'face 'claude-manager-empty
                'help-echo "Computing the Claude worktrees"))
   ((or (null count) (<= count 0))
    (if failed
        (propertize "?" 'face 'claude-manager-unknown
                    'help-echo "The last worktrees computation failed")
      ""))
   (t (propertize
       (concat (format "%d %s" count (claude-manager-worktrees-format-size kb))
               (and inside (propertize "*" 'face 'claude-manager-worktree-inside))
               (and failed (propertize "?" 'face 'claude-manager-unknown)))
       'help-echo
       (string-join
        (delq nil
              (list "Claude worktrees: count and size on disk"
                    (and inside "the session is inside a worktree")
                    (and failed "the last computation failed, showing the last value")))
        "; ")))))

;;; State

(defvar claude-manager-worktrees--dirs (make-hash-table :test 'equal)
  "(HOST . DIR) -> plist (:status :common :force :proc) of the resolution.
STATUS is `resolving', `ok', `norepo' or `failed'.")

(defvar claude-manager-worktrees--repos (make-hash-table :test 'equal)
  "(HOST . COMMON-DIR) -> plist of the repo, see `claude-manager-worktrees-state'.")

(defvar claude-manager-worktrees--timers (make-hash-table :test 'equal)
  "Key -> the timer that will call the scheduler for it.")

(defvar claude-manager-worktrees--targets (make-hash-table :test 'equal)
  "Session directory text -> (REMOTE DIR TRUENAME) or `none'; a parse cache.")

(defvar claude-manager-worktrees--generation 0
  "Counter bumped by reset, so that callbacks of older runs are ignored.")

(defun claude-manager-worktrees-reset ()
  "Forget every cached value, cancel the timers and kill the running processes."
  (cl-incf claude-manager-worktrees--generation)
  (maphash (lambda (_ tm) (claude-manager-cancel-timer tm))
           claude-manager-worktrees--timers)
  (dolist (table (list claude-manager-worktrees--dirs
                       claude-manager-worktrees--repos))
    (maphash (lambda (_ state)
               (when-let* ((proc (plist-get state :proc)))
                 (when (processp proc) (ignore-errors (delete-process proc)))))
             table))
  (dolist (table (list claude-manager-worktrees--dirs
                       claude-manager-worktrees--repos
                       claude-manager-worktrees--timers
                       claude-manager-worktrees--targets))
    (clrhash table)))

(defun claude-manager-worktrees-host-key (remote)
  "Return `local' for a nil REMOTE, else (USER HOST PORT) of the REMOTE plist."
  (if remote
      (list (plist-get remote :user) (plist-get remote :host)
            (plist-get remote :port))
    'local))

(defun claude-manager-worktrees--target (session)
  "Return (REMOTE DIR TRUENAME) for the directory of SESSION, or nil.
REMOTE is the plist of an ssh directory, nil for a local one.  Nil too when
there is no directory or it is not a local or ssh one.  Cached by text."
  (when-let* ((text (claude-manager-session-dir session))
              ((stringp text))
              ((not (string-empty-p text))))
    (let ((hit (gethash text claude-manager-worktrees--targets)))
      (when (null hit)
        (setq hit
              (condition-case nil
                  (if-let* ((remote (claude-manager-remote--parse text)))
                      (list remote (if (string-empty-p (plist-get remote :path))
                                       "~"
                                     (plist-get remote :path))
                            nil)
                    (let ((dir (directory-file-name (expand-file-name text))))
                      (list nil dir nil)))
                (error 'none)))
        (puthash text hit claude-manager-worktrees--targets))
      (and (listp hit) hit))))

(defun claude-manager-worktrees--dkey (target)
  "Return the (HOST . DIR) key of TARGET."
  (cons (claude-manager-worktrees-host-key (nth 0 target)) (nth 1 target)))

(defun claude-manager-worktrees--repo-key (dkey)
  "Return the (HOST . COMMON) key of the resolved directory DKEY, or nil."
  (let ((entry (gethash dkey claude-manager-worktrees--dirs)))
    (and (eq (plist-get entry :status) 'ok)
         (cons (car dkey) (plist-get entry :common)))))

(defun claude-manager-worktrees--live-p (session)
  "Return non-nil if SESSION is not dead."
  (not (eq (claude-manager-session-state session) 'dead)))

(defun claude-manager-worktrees--live-targets ()
  "Return the targets of the live sessions that have one."
  (delq nil (mapcar (lambda (s)
                      (and (claude-manager-worktrees--live-p s)
                           (claude-manager-worktrees--target s)))
                    (claude-manager-sessions))))

(defun claude-manager-worktrees-session-key (session)
  "Return the key under which SESSION is cached, or nil.
It is (HOST . COMMON-DIR) once its directory is resolved, (HOST . DIR) before,
and (HOST . norepo) when the directory is not in a git repository."
  (when-let* ((target (claude-manager-worktrees--target session)))
    (let ((dkey (claude-manager-worktrees--dkey target)))
      (pcase (plist-get (gethash dkey claude-manager-worktrees--dirs) :status)
        ('ok (claude-manager-worktrees--repo-key dkey))
        ('norepo (cons (car dkey) 'norepo))
        (_ dkey)))))

(defun claude-manager-worktrees-state (session)
  "Return the plist of the repo of SESSION, or nil if not computed.
The plist has :count :kb :paths :failed :running :dirty and :last-run."
  (when-let* ((target (claude-manager-worktrees--target session))
              (key (claude-manager-worktrees--repo-key
                    (claude-manager-worktrees--dkey target))))
    (gethash key claude-manager-worktrees--repos)))

;;; Cell

(defun claude-manager-worktrees--inside-p (target paths)
  "Return non-nil if the directory of TARGET is, or is under, one of PATHS."
  (when paths
    (let* ((dir (if (nth 0 target)
                    (nth 1 target)
                  (or (nth 2 target)
                      (setf (nth 2 target)
                            (file-truename (nth 1 target))))))
           (dir (file-name-as-directory dir)))
      (cl-some (lambda (p) (string-prefix-p (file-name-as-directory p) dir))
               paths))))

(defun claude-manager-worktrees-cell (session)
  "Return the text of the WT column of SESSION."
  (or (ignore-errors
        (when-let* (((claude-manager-worktrees--live-p session))
                    (target (claude-manager-worktrees--target session)))
          (let* ((dkey (claude-manager-worktrees--dkey target))
                 (entry (gethash dkey claude-manager-worktrees--dirs)))
            (pcase (plist-get entry :status)
              ('resolving (claude-manager-worktrees-format-cell nil nil nil nil t))
              ('failed (claude-manager-worktrees-format-cell nil nil nil t))
              ('ok (let ((st (gethash (claude-manager-worktrees--repo-key dkey)
                                      claude-manager-worktrees--repos)))
                     (claude-manager-worktrees-format-cell
                      (plist-get st :count) (plist-get st :kb)
                      (claude-manager-worktrees--inside-p
                       target (plist-get st :paths))
                      (plist-get st :failed) (plist-get st :running))))))))
      ""))

;;; Running

(defun claude-manager-worktrees--run (remote dir mode callback)
  "Run the script for DIR on REMOTE (nil: here) in MODE and call CALLBACK.
MODE is `resolve' or `measure'.  CALLBACK gets (EXIT STDOUT STDERR) once;
EXIT is nil if it took more than `claude-manager-worktrees-timeout'."
  (let ((script (claude-manager-worktrees-command dir (eq mode 'resolve))))
    (claude-manager-remote--run-async
     remote
     (if remote (claude-manager-remote--login-command script) script)
     nil claude-manager-worktrees-timeout callback)))

(defvar claude-manager-worktrees-runner-function #'claude-manager-worktrees--run
  "Function (REMOTE DIR MODE CALLBACK) that runs the script of MODE.
MODE is `resolve' or `measure'; CALLBACK is called once with
\(EXIT STDOUT STDERR).  It may return the process.  Tests rebind it.")

(defun claude-manager-worktrees--redraw ()
  "Ask for one redraw of the panel."
  (require 'claude-manager-events)
  (claude-manager-events-schedule-redraw))

(defun claude-manager-worktrees--arm (key delay)
  "Arm the timer that calls the scheduler for KEY after DELAY seconds.
Do nothing if one is pending for KEY."
  (let ((tm (gethash key claude-manager-worktrees--timers)))
    (unless (claude-manager-timer-pending-p tm)
      (puthash key (claude-manager-run-at (max 0 delay)
                                         #'claude-manager-worktrees-schedule key)
               claude-manager-worktrees--timers))))

(defun claude-manager-worktrees--disarm (key)
  "Cancel the pending timer of KEY, if any."
  (when-let* ((tm (gethash key claude-manager-worktrees--timers)))
    (claude-manager-cancel-timer tm)
    (remhash key claude-manager-worktrees--timers)))

(defun claude-manager-worktrees--start (remote dir mode callback)
  "Run the runner on REMOTE and DIR in MODE, with CALLBACK; return its value.
Return `failed' if it signalled, and then CALLBACK is not called."
  (condition-case nil
      (funcall claude-manager-worktrees-runner-function
               remote dir mode callback)
    (error 'failed)))

(defun claude-manager-worktrees--callback (generation handler)
  "Return a runner callback that calls HANDLER with (EXIT STDOUT).
Results of runs started in an older GENERATION, before a reset, are dropped;
errors are contained."
  (lambda (exit stdout &optional _stderr)
    (when (= generation claude-manager-worktrees--generation)
      (condition-case nil
          (funcall handler exit stdout)
        (error nil))
      (claude-manager-worktrees--redraw))))

;;; Resolution of a directory

(defun claude-manager-worktrees--resolved (dkey result)
  "Record RESULT of the resolution of DKEY and measure its repo."
  (let ((entry (gethash dkey claude-manager-worktrees--dirs)))
    (cond
     ((null result) (plist-put entry :status 'failed))
     ((plist-get result :norepo) (plist-put entry :status 'norepo))
     (t (let ((key (cons (car dkey) (plist-get result :common))))
          (plist-put entry :status 'ok)
          (plist-put entry :common (plist-get result :common))
          (let ((state (or (gethash key claude-manager-worktrees--repos)
                           (puthash key (list :count nil :kb nil :paths nil
                                              :failed nil :running nil
                                              :dirty nil :last-run nil
                                              :proc nil)
                                    claude-manager-worktrees--repos))))
            (plist-put state :dirty t))
          (claude-manager-worktrees--schedule-repo
           key (plist-get entry :force) nil))))
    (plist-put entry :proc nil)))

(defun claude-manager-worktrees--start-resolve (dkey force)
  "Resolve the repo of the directory DKEY; FORCE also forces the measure."
  (let ((entry (list :status 'resolving :common nil :force force :proc nil
                      :started (claude-manager-now)))
        (generation claude-manager-worktrees--generation)
        (remote (and (consp (car dkey))
                     (list :user (nth 0 (car dkey)) :host (nth 1 (car dkey))
                           :port (nth 2 (car dkey))))))
    (puthash dkey entry claude-manager-worktrees--dirs)
    (let ((proc (claude-manager-worktrees--start
                 remote (cdr dkey) 'resolve
                 (claude-manager-worktrees--callback
                  generation
                  (lambda (exit stdout)
                    (claude-manager-worktrees--resolved
                     dkey (claude-manager-worktrees-parse-resolve
                           exit stdout)))))))
      (if (eq proc 'failed)
          ;; A runner that could not even start is retried by the next event.
          (progn (plist-put entry :status 'failed)
                 (plist-put entry :started nil)
                 (claude-manager-worktrees--redraw))
        (plist-put entry :proc proc)))
    (claude-manager-worktrees--redraw)))

;;; Measure of a repo

(defun claude-manager-worktrees--finished (key result)
  "Record RESULT (a parsed measure, or nil) for the repo KEY and go on."
  (let ((state (gethash key claude-manager-worktrees--repos)))
    (plist-put state :running nil)
    (plist-put state :proc nil)
    (if (and result (plist-get result :count))
        (progn (plist-put state :count (plist-get result :count))
               (plist-put state :kb (plist-get result :kb))
               (plist-put state :paths (plist-get result :paths))
               (plist-put state :failed nil))
      (plist-put state :failed t))
    (when (plist-get state :dirty)
      (claude-manager-worktrees--schedule-repo key nil nil))))

(defun claude-manager-worktrees--start-measure (key origin)
  "Measure the repo KEY from ORIGIN, a (REMOTE DIR ...) target."
  (let ((state (gethash key claude-manager-worktrees--repos))
        (generation claude-manager-worktrees--generation))
    (plist-put state :running t)
    (plist-put state :dirty nil)
    (plist-put state :last-run (claude-manager-now))
    (let ((proc (claude-manager-worktrees--start
                 (nth 0 origin) (nth 1 origin) 'measure
                 (claude-manager-worktrees--callback
                  generation
                  (lambda (exit stdout)
                    (claude-manager-worktrees--finished
                     key (claude-manager-worktrees-parse exit stdout)))))))
      (if (eq proc 'failed)
          (claude-manager-worktrees--finished key nil)
        (plist-put state :proc proc)))
    (claude-manager-worktrees--redraw)))

(defun claude-manager-worktrees--origin (key)
  "Return the target of a live session whose repo is KEY, or nil."
  (cl-find-if (lambda (target)
                (equal key (claude-manager-worktrees--repo-key
                            (claude-manager-worktrees--dkey target))))
              (claude-manager-worktrees--live-targets)))

(defun claude-manager-worktrees--schedule-repo (key force origin)
  "Measure the repo KEY if it is dirty or FORCE, when the rules allow it.
One measure runs at a time; before the interval has passed a timer is armed.
ORIGIN is the target to run in, or nil to look for a live session's."
  (when-let* ((state (gethash key claude-manager-worktrees--repos))
              ((or force (plist-get state :dirty))))
    (let ((last (plist-get state :last-run))
          (now (claude-manager-now)))
      (cond
       ((plist-get state :running)
        (when force (plist-put state :dirty t)))
       ((and (not force) last (< (- now last) claude-manager-worktrees-interval))
        (claude-manager-worktrees--arm
         key (- (+ last claude-manager-worktrees-interval) now)))
       ((or origin (setq origin (claude-manager-worktrees--origin key)))
        (claude-manager-worktrees--start-measure key origin))))))

;;; Scheduler

(defun claude-manager-worktrees-schedule (key &optional force)
  "Run what is due for KEY, the key of a repo or of an unresolved directory.
FORCE skips the interval and re-resolves a directory without repo."
  (claude-manager-worktrees--disarm key)
  (condition-case nil
      (if (gethash key claude-manager-worktrees--repos)
          (claude-manager-worktrees--schedule-repo key force nil)
        (let* ((entry (gethash key claude-manager-worktrees--dirs))
               (status (plist-get entry :status)))
          (cond
           ((eq status 'resolving))
           ((eq status 'ok)
            (claude-manager-worktrees--schedule-repo
             (claude-manager-worktrees--repo-key key) force nil))
           ((and (eq status 'norepo) (not force)))
           (t (claude-manager-worktrees--start-resolve key force)))))
    (error nil)))

(defun claude-manager-worktrees-note-event (session)
  "Mark the repo of SESSION for recomputation and defer the work to a timer.
Cheap and without processes, to be called from the hook handler.  Nothing
happens for a dead session, one without a usable directory or one known to
be outside git."
  (ignore-errors
    (when (claude-manager-worktrees--live-p session)
      (when-let* ((target (claude-manager-worktrees--target session)))
        (let* ((dkey (claude-manager-worktrees--dkey target))
               (status (plist-get (gethash dkey claude-manager-worktrees--dirs)
                                  :status)))
          (cond
           ((memq status '(resolving norepo)))
           ((eq status 'ok)
            (let ((key (claude-manager-worktrees--repo-key dkey)))
              (plist-put (gethash key claude-manager-worktrees--repos)
                         :dirty t)
              (claude-manager-worktrees--arm key 0)))
           ((eq status 'failed)
            ;; A failed resolve waits out the interval from its start.
            (let ((started (plist-get (gethash dkey claude-manager-worktrees--dirs)
                                      :started)))
              (claude-manager-worktrees--arm
               dkey (if started
                        (- (+ started claude-manager-worktrees-interval)
                           (claude-manager-now))
                      0))))
           (t (claude-manager-worktrees--arm dkey 0))))))))

(defun claude-manager-worktrees-refresh ()
  "Recompute the repos of the live sessions now, each one once.
The interval is skipped, not the rule of one computation at a time.
Directories not resolved, or outside git, are resolved again."
  (let (keys)
    (dolist (target (claude-manager-worktrees--live-targets))
      (let ((dkey (claude-manager-worktrees--dkey target)))
        (cl-pushnew (or (claude-manager-worktrees--repo-key dkey) dkey) keys
                    :test #'equal)))
    (dolist (key (nreverse keys))
      (claude-manager-worktrees-schedule key t))))

(provide 'claude-manager-worktrees)
;;; claude-manager-worktrees.el ends here
