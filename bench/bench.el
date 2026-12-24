;;; bench.el --- The Emacs side of the benchmarks  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; bench.py starts `emacs -Q' with this file and the package of the tree in
;; BENCH_TREE, and then talks to it with emacsclient, through the server
;; socket BENCH_SOCKET.  The `bench-' commands that it calls return JSON.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'server)

(set-language-environment "UTF-8")
(setq native-comp-jit-compilation nil
      ;; Garbage collections would add noise to the measurements.
      gc-cons-threshold 100000000
      read-process-output-max (* 10 1024 1024)
      inhibit-startup-message t
      ring-bell-function #'ignore
      frame-resize-pixelwise t)
(add-to-list 'load-path (getenv "BENCH_TREE"))
(menu-bar-mode -1)
(tool-bar-mode -1)
(scroll-bar-mode -1)
(blink-cursor-mode -1)
(global-hl-line-mode 1)
(set-fringe-mode 0)
(load-theme 'modus-vivendi t)
(add-to-list 'default-frame-alist '(undecorated . t))
(add-to-list 'default-frame-alist '(font . "DejaVu Sans Mono 18"))
(set-frame-font "DejaVu Sans Mono 18" nil t)

(require 'claude-manager-host-eat)

(defvar bench-reads 0 "Reads from the terminals.")
(defvar bench-draws 0 "Times that eat drew a terminal.")
(defvar bench-handles nil "Terminals of the scenario, oldest first.")

(advice-add 'eat--filter :before (lambda (&rest _) (cl-incf bench-reads)))
(add-hook 'eat-update-hook (lambda () (cl-incf bench-draws)))

(defun bench--buffers ()
  "The buffers of the terminals."
  (mapcar #'claude-manager-host-eat-handle-buffer bench-handles))

(defun bench-reset ()
  "Kill the terminals."
  (switch-to-buffer "*scratch*")
  (delete-other-windows)
  (mapc #'claude-manager-host-kill bench-handles)
  (setq bench-handles nil)
  (garbage-collect)
  (json-encode t))

(defun bench-start (program directory hz history counters visible)
  "Start in DIRECTORY a terminal running PROGRAM for each file of COUNTERS.
HZ, HISTORY and the file are the arguments of PROGRAM.  Show the first
terminal if VISIBLE, none otherwise."
  (dolist (counter counters)
    (let ((host (claude-manager-host-eat-create
                 :program program :label (file-name-nondirectory counter))))
      (setq bench-handles
            (append bench-handles
                    (list (claude-manager-host-start
                           host "bench" directory
                           (list (number-to-string hz)
                                 (number-to-string history)
                                 counter)))))))
  (switch-to-buffer (if visible (car (bench--buffers)) "*scratch*"))
  (delete-other-windows)
  (json-encode t))

(defun bench--shown-frame (buffer)
  "The number of the frame that BUFFER shows, or -1."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-max))
      (if (re-search-backward "(frame \\([0-9]+\\))" nil t)
          (string-to-number (match-string 1))
        -1))))

(defun bench-status ()
  "The time, the counters, the frame size and what each terminal shows."
  (json-encode
   `((time . ,(float-time))
     (reads . ,bench-reads)
     (draws . ,bench-draws)
     (graphic . ,(if (display-graphic-p) t :json-false))
     (width . ,(frame-pixel-width))
     (height . ,(frame-pixel-height))
     (shown . ,(vconcat (mapcar #'bench--shown-frame (bench--buffers)))))))

;;; Echo of a key

(defvar bench--echo-sent nil "When each key not yet echoed was sent.")
(defvar bench--echo-seen 0 "Keys on the prompt that were already timed.")
(defvar bench--echo-times nil "Milliseconds of each echo.")

(defun bench--prompt-keys ()
  "The number of keys that the prompt of the current terminal shows."
  (save-excursion
    (goto-char (point-max))
    (if (re-search-backward "^❯ \\(z*\\)" nil t)
        (length (match-string 1))
      0)))

(defun bench--echo-check ()
  "Time the keys that the terminal has just drawn."
  (let ((keys (bench--prompt-keys)))
    (while (and bench--echo-sent (< bench--echo-seen keys))
      (push (* 1000 (- (float-time) (pop bench--echo-sent)))
            bench--echo-times)
      (cl-incf bench--echo-seen))))

(defun bench--echo-key ()
  "Type a key in the first terminal."
  (with-current-buffer (car (bench--buffers))
    (setq bench--echo-sent (append bench--echo-sent (list (float-time))))
    (eat-term-send-string eat-terminal "z")))

(defun bench-echo-start (keys gap)
  "Type KEYS keys in the first terminal, one every GAP seconds."
  (setq bench--echo-sent nil
        bench--echo-seen 0
        bench--echo-times nil)
  (with-current-buffer (car (bench--buffers))
    (add-hook 'eat-update-hook #'bench--echo-check nil t))
  (dotimes (i keys)
    (run-at-time (* gap (1+ i)) nil #'bench--echo-key))
  (json-encode t))

(defun bench-echo-results ()
  "The milliseconds of each echo so far."
  (json-encode (vconcat bench--echo-times)))

(setq server-name (getenv "BENCH_SOCKET"))
(server-start)

(provide 'bench)
;;; bench.el ends here
