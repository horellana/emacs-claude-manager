;;; Render the panel with demo sessions and export PNG screenshots.

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Needs a graphical Emacs built with Cairo and an X display, e.g. from the
;; repository root:
;;   guix shell -m manifest.scm xorg-server font-dejavu fontconfig -- sh -c \
;;     'Xvfb :99 & sleep 4; env -u WAYLAND_DISPLAY GDK_BACKEND=x11 DISPLAY=:99 \
;;      SHOT_OUT=docs/screenshots emacs -Q -L . -l docs/screenshots/render.el'
;; The sessions below are fake: no claude process is started.
(require 'claude-manager)
(require 'ibuffer)
(setq ibuffer-formats '((mark " " (name 72 72 :left :elide) " " (mode 5 5 :left))))
(load-theme 'modus-vivendi t)
(set-face-attribute 'default nil :family "DejaVu Sans Mono" :height 130)
(setq inhibit-startup-screen t)
(menu-bar-mode -1) (tool-bar-mode -1) (scroll-bar-mode -1)
(defvar shot-out (getenv "SHOT_OUT"))
(defvar shot-now 1000000.0)
(setq claude-manager-clock-function (lambda () shot-now))
;; Fake worktree measurements: no git or du is run.
(defun shot-worktrees (remote dir mode callback)
  (let* ((api (expand-file-name "~/proj/shop/api"))
         (out (cond
               (remote (concat "COMMON /srv/infra/.git\n"
                               (if (eq mode 'measure)
                                   "WT 1258291 /srv/infra/.claude/worktrees/rotation\n" "")))
               ((string-prefix-p api dir)
                (concat "COMMON " api "/.git\n"
                        (if (eq mode 'measure)
                            (format "WT 348160 %s/.claude/worktrees/pagination\nWT 291840 %s/.claude/worktrees/uuid\n" api api)
                          "")))
               ((string-match-p "shop/web" dir)
                (concat "COMMON " dir "/.git\n"))
               (t "NOREPO\n"))))
    (run-at-time 0 nil callback 0 out "")
    nil))
(setq claude-manager-worktrees-runner-function #'shot-worktrees)
(let ((n 0))
  ;; (STATE TITLE DIR TAGS AGE TOOL SUBAGENTS CONTEXT [LOST [TASKS]])
  (dolist (s '((needs-permission "Migrate the orders table to UUID" "~/proj/shop/api" ("shop" "api") 42 "Bash" nil 38)
               (needs-permission "Rotate the bucket credentials" "/ssh:build:/srv/infra" ("infra") 310 "Edit" nil 61)
               (done "Fix the flaky login test" "~/proj/shop/web" ("shop" "web") 95 nil nil 24 nil 1)
               (working "Add pagination to the listing" "~/proj/shop/api/.claude/worktrees/pagination" ("shop" "api") 18 "Agent" ("a1" "a2") 47)
               (working "Document the deployment flow" "/ssh:build:/srv/infra" ("infra") 260 "Read" nil 93)
               (idle "Explore the invoice parser" "~/proj/invoices" ("invoices") 1500 nil nil 83)
               (dead "Review vulnerable dependencies" "~/proj/shop/web" ("shop" "web") 7200 nil nil nil)
               (dead "Update the TLS certificates" "/ssh:build:/srv/infra" ("infra") 900 nil nil 55 lost)))
    (setq n (1+ n))
    (claude-manager-session-register
     (make-claude-manager-session
      :id (format "demo-%d" n) :claude-session-id (format "c-%d" n)
      :dir (if (string-prefix-p "/ssh:" (nth 2 s)) (nth 2 s) (expand-file-name (nth 2 s)))
      :title (nth 1 s) :tags (nth 3 s)
      :state (nth 0 s) :changed-at (- shot-now (nth 4 s)) :created (- shot-now 9000 n)
      :tool (nth 5 s) :subagents (nth 6 s) :context (nth 7 s)
      :lost-connection (and (nth 8 s) t) :pending-tasks (nth 9 s)))))
;; Two dead sessions being resumed: one paused on a question, one working.
(claude-manager-operation-set-step "demo-8" 'confirm)
(claude-manager-operation-set-step "demo-7" 'resuming)
(claude-manager-worktrees-refresh)
;; Terminal buffers named as live sessions are (no process: plain buffers that
;; ibuffer lists as Eat).
(dolist (s (claude-manager-sessions))
  (unless (eq (claude-manager-session-state s) 'dead)
    (let* ((dir (claude-manager-session-dir s))
           (leaf (file-name-nondirectory (directory-file-name
                                          (if (string-prefix-p "/ssh:" dir)
                                              (file-remote-p dir 'localname)
                                            dir))))
           (place (if (string-prefix-p "/ssh:" dir)
                      (concat (file-remote-p dir 'host) ":" leaf)
                    leaf)))
      (with-current-buffer
          (generate-new-buffer
           (claude-manager-naming-buffer-name
            place (claude-manager-naming-effective-name s)))
        (insert (make-string 1200 ?x))
        (setq mode-name "Eat")
        (setq default-directory (file-name-as-directory
                                 (if (string-prefix-p "/ssh:" dir) "~/" dir)))))))
(defun shot-export (name)
  (redisplay t)
  (with-temp-file (expand-file-name name shot-out)
    (set-buffer-multibyte nil)
    (insert (x-export-frames nil 'png))))
(run-at-time 1 nil
  (lambda ()
    (set-frame-size nil 112 14)
    (switch-to-buffer (claude-manager-panel-open))
    (delete-other-windows)
    (goto-char (point-min))
    (run-at-time 1 nil
      (lambda ()
        (message nil) (shot-export "panel.png") (set-frame-size nil 112 20)
        (claude-manager-dispatch)
        (run-at-time 1 nil
          (lambda ()
            (message nil) (shot-export "dispatch.png")
            (transient-quit-all)
            (set-frame-size nil 112 12)
            (ibuffer nil "*Ibuffer*" '((name . "^\\*claude-manager:")))
            (delete-other-windows)
            (run-at-time 1 nil
              (lambda ()
                (message nil) (shot-export "buffers.png")
                ;; The indicator, while another file is edited.
                (claude-manager-mode-line-mode 1)
                (set-frame-size nil 112 8)
                (switch-to-buffer (generate-new-buffer "invoices.py"))
                (insert "def total(lines):\n"
                        "    \"\"\"Add up the amounts of an invoice.\"\"\"\n"
                        "    return sum(line.amount for line in lines)\n")
                (python-mode)
                (set-buffer-modified-p nil)
                (delete-other-windows)
                (run-at-time 1 nil
                  (lambda ()
                    (message nil) (shot-export "mode-line.png")
                    ;; The panel of someone who has just installed the package.
                    (claude-manager-mode-line-mode -1)
                    (mapc #'claude-manager-session-remove
                          (mapcar #'claude-manager-session-id
                                  (claude-manager-sessions)))
                    (switch-to-buffer (claude-manager-panel-open))
                    (delete-other-windows)
                    (run-at-time 1 nil
                      (lambda ()
                        (message nil) (shot-export "empty-panel.png")
                        (kill-emacs 0)))))))))))))
