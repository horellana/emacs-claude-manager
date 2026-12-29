;;; claude-manager-commands-test.el --- Tests for the panel commands  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; T93-T99, T105 (command level), T107-T111.  The readers
;; `claude-manager--read-directory', `--read-name', `--read-tags' and
;; `--confirm' are stubbed with `cl-letf'; sessions run on the fake backend.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'transient)
(require 'claude-manager-test-helper)
(require 'claude-manager-core-test-helper)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-commands nil t)

(defvar claude-manager-panel-mode-map)

(defconst claude-manager-commands-test-root
  (file-name-directory (directory-file-name claude-manager-test-dir))
  "Root of the checkout under test.")

(defmacro claude-manager-commands-test-with (&rest body)
  "Run BODY with startup done and the panel buffer open, in the core harness."
  (declare (indent 0))
  `(claude-manager-core-test-with
     (claude-manager-startup)
     (claude-manager-panel-open)
     ,@body))

(defun claude-manager-commands-test--row-ids ()
  (mapcar #'car (claude-manager-core-test-rows)))

(defun claude-manager-commands-test--goto (id)
  "Put point of the panel on the row of session ID (after pending redraws)."
  (claude-manager-core-test-flush)
  (with-current-buffer (claude-manager-panel-buffer)
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal (tabulated-list-get-id) id)))
      (forward-line 1))
    (should (equal id (tabulated-list-get-id)))))

(defun claude-manager-commands-test--run (command id)
  "Run COMMAND interactively from the panel with point on session ID's row."
  (claude-manager-commands-test--goto id)
  (with-current-buffer (claude-manager-panel-buffer)
    (call-interactively command)))

(defun claude-manager-commands-test--two-sessions ()
  "Create sessions \"a\" then \"b\" (a is older); return (A B), panel flushed."
  (let* ((a (claude-manager-core-test-create "a"))
         (_ (claude-manager-test-set-clock 1001.0))
         (b (claude-manager-core-test-create "b")))
    (ignore _)
    (claude-manager-core-test-flush)
    (should (equal (list (claude-manager-session-id a) (claude-manager-session-id b))
                   (claude-manager-commands-test--row-ids)))
    (list a b)))

(defun claude-manager-commands-test--reorder (session)
  "Make SESSION need permission and redraw, so it becomes the first row."
  (claude-manager-test-set-clock 1002.0)
  (claude-manager-core-test-hook session "permission-request")
  (claude-manager-core-test-flush)
  (should (equal (claude-manager-session-id session)
                 (car (claude-manager-commands-test--row-ids))))
  (with-current-buffer (claude-manager-panel-buffer)
    (goto-char (point-min))))

;;; Autoload

(ert-deftest claude-manager-command-is-autoloaded ()
  "The entry point `claude-manager' carries an autoload cookie."
  (should (commandp 'claude-manager))
  (let ((file (expand-file-name "claude-manager-commands.el"
                                claude-manager-commands-test-root)))
    (should (file-exists-p file))
    (with-temp-buffer
      (insert-file-contents file)
      (should (re-search-forward
               "^;;;###autoload\n(\\(?:cl-\\)?defun claude-manager\\_>" nil t)))))

;;; T93, T94 rename and tags act on the row under point at command start

(ert-deftest claude-manager-rename-acts-on-the-row-that-was-under-point-when-it-started ()
  "T93: rows reordering while the name is being read do not change the target."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (pcase-let ((`(,a ,b) (claude-manager-commands-test--two-sessions)))
      (cl-letf (((symbol-function 'claude-manager--read-name)
                 (lambda (&rest _)
                   (claude-manager-commands-test--reorder b)
                   "renombrada")))
        (claude-manager-commands-test--run #'claude-manager-rename-session
                                           (claude-manager-session-id a)))
      (should (equal "renombrada" (claude-manager-session-name a)))
      (should-not (claude-manager-session-name b))
      (should (equal "renombrada"
                     (plist-get (claude-manager-core-test-saved-entry
                                 (claude-manager-session-id a))
                                :name))))))

(ert-deftest claude-manager-edit-tags-acts-on-the-row-that-was-under-point-when-it-started ()
  "T93: same for tags."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (pcase-let ((`(,a ,b) (claude-manager-commands-test--two-sessions)))
      (let ((b-tags (claude-manager-session-tags b)))
        (cl-letf (((symbol-function 'claude-manager--read-tags)
                   (lambda (&rest _)
                     (claude-manager-commands-test--reorder b)
                     '("guix" "urgente"))))
          (claude-manager-commands-test--run #'claude-manager-edit-tags
                                             (claude-manager-session-id a)))
        (should (equal '("guix" "urgente") (claude-manager-session-tags a)))
        (should (equal b-tags (claude-manager-session-tags b)))))))

(ert-deftest claude-manager-edit-tags-shows-exactly-the-new-tags-in-the-row ()
  "T94: the row shows `guix urgente' and the file keeps the list."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--read-tags)
                 (lambda (&rest _) '("guix" "urgente"))))
        (claude-manager-commands-test--run #'claude-manager-edit-tags id))
      (claude-manager-core-test-flush)
      (should (equal '("guix" "urgente") (claude-manager-session-tags s)))
      (should (equal "guix urgente" (nth 2 (claude-manager-core-test-row id))))
      (should (equal '("guix" "urgente")
                     (plist-get (claude-manager-core-test-saved-entry id) :tags))))))

(ert-deftest claude-manager-rename-command-with-empty-input-clears-the-manual-name ()
  "T92: an empty answer returns the row to its automatic name."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "manual")
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--read-name)
                 (lambda (&rest _) "")))
        (claude-manager-commands-test--run #'claude-manager-rename-session id))
      (claude-manager-core-test-flush)
      (should (equal "proj" (nth 1 (claude-manager-core-test-row id)))))))

;;; Create from the panel (T86)

(ert-deftest claude-manager-create-command-starts-a-session-in-the-chosen-directory ()
  "T86: `c' reads a directory and the new session appears in the panel."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let ((dir (claude-manager-core-test-mkdir "cv-maker")))
      (cl-letf (((symbol-function 'claude-manager--read-directory)
                 (lambda (&rest _) dir)))
        (with-current-buffer (claude-manager-panel-buffer)
          (call-interactively #'claude-manager-create-session)))
      (claude-manager-core-test-flush)
      (let ((s (car (claude-manager-sessions))))
        (should (= 1 (length (claude-manager-sessions))))
        (should (equal (expand-file-name dir) (claude-manager-session-dir s)))
        (should (claude-manager-host-live-p (claude-manager-session-handle s)))
        (should (equal "cv-maker"
                       (nth 1 (claude-manager-core-test-row
                               (claude-manager-session-id s)))))))))

;;; T95 kill

(ert-deftest claude-manager-kill-command-confirms-then-ends-the-process ()
  "T95: confirmed, the process is killed and the row turns dead."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (h (claude-manager-session-handle s))
           (asked 0))
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--confirm)
                 (lambda (&rest _) (cl-incf asked) t)))
        (claude-manager-commands-test--run #'claude-manager-kill-session id))
      (should (= 1 asked))
      (should (claude-manager-core-test-wait-state s 'dead))
      (should-not (claude-manager-host-live-p h))
      (claude-manager-core-test-flush)
      (should (equal "DEAD" (nth 0 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-kill-command-cancelled-changes-nothing ()
  "T95: when the user does not confirm, the session carries on."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (asked 0))
      (cl-letf (((symbol-function 'claude-manager--confirm)
                 (lambda (&rest _) (cl-incf asked) nil)))
        (claude-manager-commands-test--run #'claude-manager-kill-session id))
      (should (= 1 asked))
      (claude-manager-test-settle 0.3)
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (eq 'idle (claude-manager-session-state s))))))

;;; T96

(ert-deftest claude-manager-kill-command-on-a-dead-row-is-a-user-error ()
  "T96: nothing to kill in a dead session."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--confirm) (lambda (&rest _) t)))
        (should-error (claude-manager-commands-test--run
                       #'claude-manager-kill-session (claude-manager-session-id s))
                      :type 'user-error)))))

(ert-deftest claude-manager-kill-command-survives-the-session-dying-during-the-confirmation ()
  "T96: the process ends while the question is open; confirming gives no error."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (dead-events 0))
      (add-hook 'claude-manager-session-event-functions
                (lambda (sess _e)
                  (when (eq 'dead (claude-manager-session-state sess))
                    (cl-incf dead-events))))
      (cl-letf (((symbol-function 'claude-manager--confirm)
                 (lambda (&rest _)
                   (claude-manager-core-test-die s)
                   t)))
        (claude-manager-commands-test--run
         #'claude-manager-kill-session (claude-manager-session-id s)))
      (claude-manager-test-settle 0.3)
      (should (eq 'dead (claude-manager-session-state s)))
      (should (= 1 dead-events)))))

;;; T97, T98 forget

(ert-deftest claude-manager-forget-command-confirmed-removes-the-dead-session-everywhere ()
  "T97: the row, the table entry and the file entry disappear."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--confirm) (lambda (&rest _) t)))
        (claude-manager-commands-test--run #'claude-manager-forget-session id))
      (claude-manager-core-test-flush)
      (should-not (claude-manager-session-get id))
      (should-not (claude-manager-core-test-row id))
      (should-not (claude-manager-core-test-saved-entry id)))))

(ert-deftest claude-manager-forget-command-cancelled-changes-nothing ()
  "T97: without confirmation the dead session stays."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--confirm) (lambda (&rest _) nil)))
        (claude-manager-commands-test--run #'claude-manager-forget-session id))
      (claude-manager-core-test-flush)
      (should (claude-manager-session-get id))
      (should (claude-manager-core-test-row id))
      (should (claude-manager-core-test-saved-entry id)))))

(ert-deftest claude-manager-forget-command-refuses-a-live-session ()
  "T98: a live row cannot be forgotten and its process is untouched."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-flush)
      (cl-letf (((symbol-function 'claude-manager--confirm) (lambda (&rest _) t)))
        (should-error (claude-manager-commands-test--run
                       #'claude-manager-forget-session id)
                      :type 'user-error))
      (should (claude-manager-session-get id))
      (should (claude-manager-host-live-p (claude-manager-session-handle s)))
      (should (eq 'idle (claude-manager-session-state s))))))

;;; T100, T102 resume from the panel

(ert-deftest claude-manager-resume-command-relaunches-a-dead-session ()
  "T100: `R' on a dead row starts claude with --resume and the row goes to IDLE."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-rename id "mio")
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (claude-manager-commands-test--run #'claude-manager-resume-session id)
      ;; The resume goes on after the command returned: wait for the launch.
      (should (claude-manager-test-wait-until
               (lambda ()
                 (claude-manager-core-test-flush 1)
                 (equal "IDLE" (nth 0 (claude-manager-core-test-row id))))
               5))
      (claude-manager-core-test-flush)
      (let ((args (plist-get (cadr (claude-manager-core-test--starts)) :args)))
        (should (equal "--resume" (nth 0 args)))
        (should (equal (claude-manager-session-claude-session-id s) (nth 1 args)))
        (should (equal '("--name" "mio") (last args 2))))
      (should (equal "IDLE" (nth 0 (claude-manager-core-test-row id))))
      (should (equal "mio" (nth 1 (claude-manager-core-test-row id)))))))

(ert-deftest claude-manager-resume-command-refuses-a-live-row ()
  "T102: `R' on a live row is a user-error and no second process starts."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-flush)
      (should-error (claude-manager-commands-test--run
                     #'claude-manager-resume-session (claude-manager-session-id s))
                    :type 'user-error)
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 1 (claude-manager-core-test--live-count))))))

;;; T105 first `claude-manager' loads the registry

(ert-deftest claude-manager-command-first-run-shows-saved-sessions-as-dead ()
  "T105: opening the panel for the first time loads the registry, every row DEAD."
  (claude-manager-core-test-with
    (claude-manager-registry-save
     (list (make-claude-manager-session
            :id "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
            :claude-session-id "c1a0de00-0000-4000-8000-00000000000a" :dir "/tmp/a"
            :name "diseño-estados" :tags '("urgente") :created 1.0 :state 'working)
           (make-claude-manager-session
            :id "1a1b2c3d-4e5f-4a6b-8c7d-0123456789ab"
            :claude-session-id "c1a0de00-0000-4000-8000-00000000000b" :dir "/tmp/b"
            :title "Fix parser" :tags '("b") :created 2.0 :state 'idle)))
    (call-interactively #'claude-manager)
    (let ((rows (claude-manager-core-test-rows)))
      (should (= 2 (length rows)))
      (should (cl-every (lambda (r) (equal "DEAD" (nth 1 r))) rows))
      (let ((a (cdr (assoc "0a1b2c3d-4e5f-4a6b-8c7d-0123456789ab" rows)))
            (b (cdr (assoc "1a1b2c3d-4e5f-4a6b-8c7d-0123456789ab" rows))))
        (should (equal "diseño-estados" (nth 1 a)))
        (should (equal "urgente" (nth 2 a)))
        (should (equal "Fix parser" (nth 1 b)))))))

(ert-deftest claude-manager-command-with-a-corrupt-registry-opens-an-empty-panel ()
  "T105: an unreadable registry gives an empty panel and a quarantined copy."
  (claude-manager-core-test-with
    (make-directory (file-name-directory claude-manager-registry-file) t)
    (with-temp-file claude-manager-registry-file (insert "garbage ((("))
    (cl-letf (((symbol-function 'display-warning) (lambda (&rest _) nil)))
      (call-interactively #'claude-manager))
    (should-not (claude-manager-core-test-rows))
    (should-not (file-exists-p claude-manager-registry-file))
    (let ((bad (file-expand-wildcards (concat claude-manager-registry-file ".bad-*"))))
      (should (= 1 (length bad)))
      (should (equal "garbage ((("
                     (with-temp-buffer (insert-file-contents (car bad))
                                       (buffer-string)))))))

;;; T107 visit

(ert-deftest claude-manager-visit-shows-the-buffer-of-a-live-session ()
  "T107: RET on a live row displays that session's terminal buffer."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s))
           (buf (claude-manager-host-buffer (claude-manager-session-handle s))))
      (should (buffer-live-p buf))
      (claude-manager-core-test-flush)
      (claude-manager-commands-test--run #'claude-manager-visit id)
      (should (get-buffer-window buf 'visible))
      (should (eq buf (window-buffer (selected-window)))))))

(ert-deftest claude-manager-visit-turns-a-done-session-into-idle ()
  "T107: after the visit the installed window handler sees the buffer and marks it idle."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (set-window-buffer (selected-window) (get-buffer-create "*cm-other*"))
      (claude-manager-core-test-hook s "stop")
      (should (eq 'done (claude-manager-session-state s)))
      (claude-manager-core-test-flush)
      (claude-manager-commands-test--run #'claude-manager-visit id)
      ;; Redisplay does not run in batch: call what it would call.
      (run-hook-with-args 'window-buffer-change-functions (selected-window))
      (run-hook-with-args 'window-selection-change-functions (selected-frame))
      (should (eq 'idle (claude-manager-session-state s))))))

(ert-deftest claude-manager-visit-on-a-dead-row-starts-nothing ()
  "T107: RET on a dead session without a buffer does not relaunch it."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (condition-case nil
          (claude-manager-commands-test--run #'claude-manager-visit id)
        (user-error nil))
      (should (= 1 (length (claude-manager-core-test--starts))))
      (should (= 0 (claude-manager-core-test--live-count)))
      (should (eq 'dead (claude-manager-session-state s))))))

;;; Opening a dead session without a terminal buffer

(defun claude-manager-commands-test--should-say-how-to-resume (id)
  "Press RET on the row of ID; it must only say that the session is dead."
  (claude-manager-commands-test--goto id)
  (let* ((shown (window-buffer (selected-window)))
         (starts (length (claude-manager-core-test--starts)))
         (err (should-error (claude-manager-core-test-command-on-row
                             id #'claude-manager-visit)
                            :type 'user-error))
         (text (error-message-string err))
         (case-fold-search nil))
    (should (string-match-p "dead" text))
    (should (string-match-p "\\_<R\\_>" text))
    (should (eq shown (window-buffer (selected-window))))
    (should (= starts (length (claude-manager-core-test--starts))))))

(ert-deftest claude-manager-visit-on-a-dead-row-without-a-buffer-says-how-to-resume ()
  "reuse T30: the process ended and its buffer is gone."
  :tags '(:integration)
  (claude-manager-commands-test-with
    (let ((s (claude-manager-core-test-create "proj")))
      (claude-manager-core-test-die s)
      (claude-manager-core-test-flush)
      (claude-manager-commands-test--should-say-how-to-resume
       (claude-manager-session-id s)))))

(ert-deftest claude-manager-visit-on-a-session-loaded-from-disk-says-how-to-resume ()
  "reuse T30: a session loaded from the registry has no terminal at all."
  :tags '(:integration)
  (claude-manager-core-test-with
    (let ((id (claude-manager-uuid)))
      (claude-manager-registry-save
       (list (make-claude-manager-session
              :id id :claude-session-id id
              :dir (claude-manager-core-test-mkdir "proj")
              :created 1.0 :state 'idle)))
      (claude-manager-startup)
      (claude-manager-panel-open)
      (claude-manager-commands-test--should-say-how-to-resume id))))

;;; T108 empty panel

(ert-deftest claude-manager-session-commands-on-an-empty-panel-are-user-errors ()
  "T108: without a row, every command that needs a session says so, without prompting."
  (claude-manager-commands-test-with
    (let ((boom (lambda (&rest _) (ert-fail "prompted although there is no session"))))
      (cl-letf (((symbol-function 'claude-manager--read-name) boom)
                ((symbol-function 'claude-manager--read-tags) boom)
                ((symbol-function 'claude-manager--read-directory) boom)
                ((symbol-function 'claude-manager--confirm) boom))
        (dolist (command '(claude-manager-visit claude-manager-rename-session
                           claude-manager-edit-tags claude-manager-kill-session
                           claude-manager-forget-session
                           claude-manager-resume-session))
          (ert-info ((symbol-name command))
            (should-error (with-current-buffer (claude-manager-panel-buffer)
                            (call-interactively command))
                          :type 'user-error)))))))

;;; T109 keymap

(ert-deftest claude-manager-panel-keymap-binds-the-documented-keys ()
  "T109: one key per command, as in the design."
  (dolist (binding '(("RET" . claude-manager-visit)
                     ("c" . claude-manager-create-session)
                     ("r" . claude-manager-rename-session)
                     ("t" . claude-manager-edit-tags)
                     ("k" . claude-manager-kill-session)
                     ("x" . claude-manager-forget-session)
                     ("R" . claude-manager-resume-session)
                     ("g" . claude-manager-refresh)
                     ("a" . claude-manager-next-waiting)
                     ("n" . next-line)
                     ("p" . previous-line)
                     ("?" . claude-manager-dispatch)))
    (ert-info ((car binding))
      (should (eq (cdr binding)
                  (lookup-key claude-manager-panel-mode-map (kbd (car binding)))))
      (should (commandp (cdr binding))))))

(ert-deftest claude-manager-panel-buffer-uses-the-command-keymap ()
  "T109: the open panel buffer resolves the keys through that keymap."
  (claude-manager-commands-test-with
    (with-current-buffer (claude-manager-panel-buffer)
      (should (eq 'claude-manager-create-session (key-binding (kbd "c"))))
      (should (eq 'claude-manager-kill-session (key-binding (kbd "k"))))
      (should (eq 'claude-manager-resume-session (key-binding (kbd "R")))))))

;;; T110 transient

(defun claude-manager-commands-test--suffixes (prefix)
  "Return an alist (COMMAND . KEY) of the suffixes in the layout of PREFIX."
  (let (found)
    (cl-labels ((walk (x depth)
                  (when (< depth 24)
                    (cond ((vectorp x) (mapc (lambda (e) (walk e (1+ depth))) x))
                          ((and (consp x) (proper-list-p x))
                           (let ((cmd (cadr (memq :command x)))
                                 (key (cadr (memq :key x))))
                             (when (and cmd (symbolp cmd) (stringp key))
                               (push (cons cmd key) found)))
                           (dolist (e x) (walk e (1+ depth))))))))
      (walk (get prefix 'transient--layout) 0))
    found))

(ert-deftest claude-manager-dispatch-menu-lists-every-command-with-its-key ()
  "T110: `?' opens a transient that shows each panel command under its key."
  (should (commandp 'claude-manager-dispatch))
  (should (get 'claude-manager-dispatch 'transient--prefix))
  (let ((suffixes (claude-manager-commands-test--suffixes 'claude-manager-dispatch)))
    (dolist (binding '(("RET" . claude-manager-visit)
                       ("c" . claude-manager-create-session)
                       ("r" . claude-manager-rename-session)
                       ("t" . claude-manager-edit-tags)
                       ("k" . claude-manager-kill-session)
                       ("x" . claude-manager-forget-session)
                       ("R" . claude-manager-resume-session)
                       ("g" . claude-manager-refresh)
                       ("a" . claude-manager-next-waiting)))
      (ert-info ((car binding))
        (should (equal (car binding) (alist-get (cdr binding) suffixes)))))))

;;; T111 one panel, refresh

(ert-deftest claude-manager-command-run-twice-leaves-one-panel ()
  "T111: `M-x claude-manager' again reuses the panel buffer and its window."
  (claude-manager-core-test-with
    (call-interactively #'claude-manager)
    (call-interactively #'claude-manager)
    (let ((panels (cl-remove-if-not
                   (lambda (b) (with-current-buffer b
                                 (derived-mode-p 'claude-manager-panel-mode)))
                   (buffer-list))))
      (should (= 1 (length panels)))
      (should (= 1 (length (get-buffer-window-list (car panels) nil t)))))))

(ert-deftest claude-manager-refresh-redraws-the-current-state ()
  "T111: `g' brings the rows up to date without any event."
  :tags '(:integration)
  (claude-manager-core-test-with
    (claude-manager-startup)
    (let* ((s (claude-manager-core-test-create "proj"))
           (id (claude-manager-session-id s)))
      (call-interactively #'claude-manager)
      (should (equal "IDLE" (nth 0 (claude-manager-core-test-row id))))
      (setf (claude-manager-session-state s) 'working)
      (should (equal "IDLE" (nth 0 (claude-manager-core-test-row id))))
      (with-current-buffer (claude-manager-panel-buffer)
        (call-interactively (key-binding (kbd "g"))))
      (should (equal "WORKING" (nth 0 (claude-manager-core-test-row id)))))))

;;; The directory prompt never connects to a remote host

(defun claude-manager-commands-test--completing-ui (input)
  "Return a `read-file-name-function' that behaves like a completion UI.
It probes INPUT the way vertico or the default UI do while the user types
\(completions, existence) and, like `read-file-name-default', refuses to
exit on a non-matching INPUT when REQUIRE-MATCH is non-nil."
  (lambda (_prompt _dir _default mustmatch _initial predicate)
    (ignore-errors (file-name-all-completions "" (file-name-directory input)))
    (ignore-errors (funcall (or predicate #'file-exists-p) input))
    (when (and mustmatch (not (ignore-errors (file-directory-p input))))
      (user-error "[No match]"))
    input))

(ert-deftest claude-manager-the-directory-prompt-accepts-a-remote-path-without-connecting ()
  "Typing /ssh:HOST:PATH starts no process (no TRAMP connection) and the path is returned as typed, even if HOST is unreachable."
  (require 'tramp)
  (let ((connections 0)
        (path "/ssh:unreachable-host.invalid:/home/u/proj"))
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest _) (cl-incf connections)
                 (signal 'file-error '("process started"))))
              ((symbol-function 'start-process)
               (lambda (&rest _) (cl-incf connections)
                 (signal 'file-error '("process started"))))
              (read-file-name-function
               (claude-manager-commands-test--completing-ui path)))
      (should (equal path (claude-manager--read-directory))))
    (should (= 0 connections))))

(ert-deftest claude-manager-the-directory-prompt-still-returns-local-directories ()
  "A local directory typed at the prompt is returned unchanged."
  (let ((dir (file-name-as-directory (make-temp-file "cmt-dir-" t))))
    (unwind-protect
        (let ((read-file-name-function
               (claude-manager-commands-test--completing-ui dir)))
          (should (equal dir (claude-manager--read-directory))))
      (delete-directory dir t))))

;;; T215, T216 `g' recomputes the worktrees of the live sessions

(defun claude-manager-commands-test--repo-dirs (n)
  "Return N fresh real directories."
  (cl-loop repeat n collect (claude-manager-test-make-socket-dir)))

(ert-deftest claude-manager-refresh-measures-each-live-repo-once-and-skips-dead-sessions ()
  "T215 (a): two live sessions of one resolved repo and a dead session of another: one measure."
  (claude-manager-core-test-with
    (claude-manager-worktrees-test-with-runner
      (let* ((dirs (claude-manager-commands-test--repo-dirs 3))
             (live-1 (claude-manager-worktrees-test-session (nth 0 dirs)))
             (live-2 (claude-manager-worktrees-test-session (nth 1 dirs)))
             (doomed (claude-manager-worktrees-test-session (nth 2 dirs)))
             (wts '((100 . "/r/.claude/worktrees/a"))))
        (claude-manager-worktrees-test-prime live-1 "/r/.git" wts)
        (claude-manager-worktrees-test-prime live-2 "/r/.git" wts)
        (claude-manager-worktrees-test-prime doomed "/q/.git" wts)
        (setf (claude-manager-session-state doomed) 'dead)
        (let ((resolves (length (claude-manager-worktrees-test-calls 'resolve)))
              (measures (length (claude-manager-worktrees-test-calls 'measure))))
          (should (= 0 (length (claude-manager-worktrees-test-pending))))
          (claude-manager-refresh)
          (claude-manager-worktrees-test-fire)
          (should (= resolves (length (claude-manager-worktrees-test-calls 'resolve))))
          (should (= (1+ measures) (length (claude-manager-worktrees-test-calls 'measure))))
          (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
          (should (member (directory-file-name
                           (plist-get (car (claude-manager-worktrees-test-pending 'measure))
                                      :dir))
                          (list (nth 0 dirs) (nth 1 dirs)))))))))

(ert-deftest claude-manager-refresh-resolves-each-new-directory-and-then-measures-the-repo-once ()
  "T215 (b): two never-computed sessions of one repo: first `g' gives two resolves, one measure."
  (claude-manager-core-test-with
    (claude-manager-worktrees-test-with-runner
      (let ((dirs (claude-manager-commands-test--repo-dirs 2)))
        (claude-manager-worktrees-test-session (nth 0 dirs))
        (claude-manager-worktrees-test-session (nth 1 dirs))
        (claude-manager-refresh)
        (claude-manager-worktrees-test-fire)
        (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve))))
        (should (= 0 (length (claude-manager-worktrees-test-calls 'measure))))
        (dolist (c (claude-manager-worktrees-test-pending 'resolve))
          (claude-manager-worktrees-test-answer-resolve c "/r/.git"))
        (claude-manager-worktrees-test-fire)
        (should (= 1 (length (claude-manager-worktrees-test-calls 'measure))))
        (should (= 2 (length (claude-manager-worktrees-test-calls 'resolve))))))))

(ert-deftest claude-manager-refresh-returns-while-the-computation-is-still-running ()
  "T216: `g' returns although the runner still holds its callback; the row says `…'."
  (claude-manager-core-test-with
    (claude-manager-worktrees-test-with-runner
      (let* ((s (claude-manager-worktrees-test-session
                 (car (claude-manager-commands-test--repo-dirs 1)))))
        (claude-manager-worktrees-test-prime
         s "/r/.git" '((100 . "/r/.claude/worktrees/a")))
        (claude-manager-refresh)
        (claude-manager-worktrees-test-fire)
        (should (= 1 (length (claude-manager-worktrees-test-pending 'measure))))
        (should (plist-get (claude-manager-worktrees-state s) :running))
        (should (equal "1 100K" (claude-manager-worktrees-cell s)))))))

(provide 'claude-manager-commands-test)
;;; claude-manager-commands-test.el ends here
