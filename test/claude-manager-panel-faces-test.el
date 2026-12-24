;;; claude-manager-panel-faces-test.el --- Tests for the panel faces  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Tests of the change add-panel-faces (T1-T34).  They look at the `face' and
;; `help-echo' text properties of the cells, never at colors, so they do not
;; depend on the theme.  Text properties are ignored by `equal', so every check
;; reads them with `get-text-property'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'cus-edit)
(require 'wid-edit)
(require 'claude-manager-test-helper)
(require 'claude-manager-worktrees-test-helper)
(require 'claude-manager-model nil t)
(require 'claude-manager-panel nil t)

(defvar claude-manager-panel-context-thresholds)
(defvar claude-manager-panel-attention-delay)

(declare-function claude-manager-panel--cell-face "claude-manager-panel")
(declare-function claude-manager-worktrees-format-cell "claude-manager-worktrees")
(declare-function claude-manager-worktrees-cell "claude-manager-worktrees")

(defconst claude-manager-panel-faces-test--t0 100000.0 "Fixed clock origin.")

(defconst claude-manager-panel-faces-test--faces
  '(claude-manager-state-needs-permission claude-manager-state-done
    claude-manager-state-working claude-manager-state-idle
    claude-manager-state-dead claude-manager-state-lost-connection
    claude-manager-name-attention claude-manager-dead-row
    claude-manager-tags claude-manager-elapsed claude-manager-elapsed-overdue
    claude-manager-tool claude-manager-tool-permission
    claude-manager-context-high claude-manager-context-critical
    claude-manager-host-local claude-manager-host-remote
    claude-manager-worktree-inside claude-manager-unknown claude-manager-empty)
  "The faces the package defines.")

;;; Helpers

(defun claude-manager-panel-faces-test--mk (id state ago &rest args)
  "Register session ID in STATE that changed AGO seconds before the clock.
ARGS are more slots for the session; a :dir in them wins over the default."
  (claude-manager-session-register
   (apply #'make-claude-manager-session
          (append args
                  (list :id id :dir (format "/tmp/proj-%s" id) :state state
                        :changed-at (- claude-manager-panel-faces-test--t0 ago))))))

(defmacro claude-manager-panel-faces-test--with (&rest body)
  "Run BODY with an empty registry, a fixed clock and a clean panel."
  (declare (indent 0))
  `(let ((claude-manager--registry (make-hash-table :test 'equal))
         (claude-manager-redraw-functions nil)
         (window-buffer-change-functions
          (default-value 'window-buffer-change-functions))
         (window-selection-change-functions
          (default-value 'window-selection-change-functions)))
     (claude-manager-test-with-clock claude-manager-panel-faces-test--t0
       (unwind-protect (progn ,@body)
         (when-let* ((b (get-buffer "*claude-manager*")))
           (let ((kill-buffer-query-functions nil)) (kill-buffer b)))
         (when (and (boundp 'claude-manager-panel--tick-timer)
                    (timerp claude-manager-panel--tick-timer))
           (cancel-timer claude-manager-panel--tick-timer))))))

(defun claude-manager-panel-faces-test--rows ()
  "Return the panel rows as a list of (ID . COLUMN-VECTOR-AS-LIST)."
  (with-current-buffer (claude-manager-panel-buffer)
    (save-excursion
      (goto-char (point-min))
      (let (rows)
        (while (not (eobp))
          (when-let* ((id (tabulated-list-get-id)))
            (push (cons id (append (tabulated-list-get-entry) nil)) rows))
          (forward-line 1))
        (nreverse rows)))))

(defun claude-manager-panel-faces-test--cells-of (id)
  "Return the nine cells of the row of session ID in the open panel."
  (cdr (assoc id (claude-manager-panel-faces-test--rows))))

(defun claude-manager-panel-faces-test--render (state ago &rest args)
  "Render a panel with one session s1 and return its nine cells.
STATE, AGO and ARGS are as in `claude-manager-panel-faces-test--mk'."
  (claude-manager-panel-faces-test--with
    (apply #'claude-manager-panel-faces-test--mk "s1" state ago args)
    (claude-manager-panel-open)
    (claude-manager-panel-faces-test--cells-of "s1")))

(defun claude-manager-panel-faces-test--faces-at (string pos &optional object)
  "Return the `face' of STRING at POS as a list.
nil gives (), a symbol gives (SYMBOL), a list of symbols is returned as is and
a plist is wrapped.  With OBJECT, read it (a buffer) instead of STRING."
  (let ((f (if object
               (get-text-property pos 'face object)
             (get-text-property pos 'face string))))
    (cond ((null f) nil)
          ((symbolp f) (list f))
          ((keywordp (car f)) (list f))
          (t f))))

(defun claude-manager-panel-faces-test--positions (cell)
  "Return the positions of the characters of CELL."
  (number-sequence 0 (1- (length cell))))

(defun claude-manager-panel-faces-test--has (cell face)
  "Assert that CELL is not empty and FACE is on every one of its characters."
  (should (> (length cell) 0))
  (dolist (i (claude-manager-panel-faces-test--positions cell))
    (ert-info ((format "cell %S position %d wants %s" cell i face))
      (should (memq face (claude-manager-panel-faces-test--faces-at cell i))))))

(defun claude-manager-panel-faces-test--lacks (cell &rest faces)
  "Assert that none of FACES is on any character of CELL."
  (dolist (i (claude-manager-panel-faces-test--positions cell))
    (dolist (face faces)
      (ert-info ((format "cell %S position %d must not have %s" cell i face))
        (should-not (memq face (claude-manager-panel-faces-test--faces-at cell i)))))))

(defun claude-manager-panel-faces-test--has-at (cell positions face)
  "Assert that FACE is on CELL at each of POSITIONS."
  (dolist (i positions)
    (ert-info ((format "cell %S position %d wants %s" cell i face))
      (should (memq face (claude-manager-panel-faces-test--faces-at cell i))))))

(defun claude-manager-panel-faces-test--lacks-at (cell positions &rest faces)
  "Assert that none of FACES is on CELL at any of POSITIONS."
  (dolist (i positions)
    (dolist (face faces)
      (ert-info ((format "cell %S position %d must not have %s" cell i face))
        (should-not (memq face (claude-manager-panel-faces-test--faces-at cell i)))))))

(defun claude-manager-panel-faces-test--help-echoes (cell)
  "Return the `help-echo' of CELL at its first and last position."
  (list (get-text-property 0 'help-echo cell)
        (get-text-property (1- (length cell)) 'help-echo cell)))

(defun claude-manager-panel-faces-test--spec-attrs (entry)
  "Return the attribute plist of one display ENTRY of a face spec."
  (let ((attrs (cdr entry)))
    (if (and (consp attrs) (null (cdr attrs)) (consp (car attrs)))
        (car attrs)
      attrs)))

(defun claude-manager-panel-faces-test--inherits (face)
  "Return the faces FACE inherits from in its default spec, as a list."
  (let ((acc nil))
    (dolist (entry (face-default-spec face))
      (let ((inh (plist-get (claude-manager-panel-faces-test--spec-attrs entry)
                            :inherit)))
        (setq acc (append acc (if (listp inh) inh (list inh))))))
    acc))

(defun claude-manager-panel-faces-test--group-faces (group)
  "Return the names of the faces that are members of GROUP."
  (cl-loop for m in (custom-group-members group nil)
           when (eq (cadr m) 'custom-face) collect (car m)))

(defun claude-manager-panel-faces-test--matches-p (symbol value)
  "Return non-nil if VALUE matches the :type of the option SYMBOL."
  (let ((type (get symbol 'custom-type)))
    (should type)
    (and (widget-apply (widget-convert type) :match value) t)))

;;; Face definitions (T1-T4)

(ert-deftest claude-manager-panel-faces-group-holds-the-twenty-faces ()
  "T1."
  (let ((members (claude-manager-panel-faces-test--group-faces
                  'claude-manager-faces)))
    (dolist (f claude-manager-panel-faces-test--faces)
      (ert-info ((symbol-name f))
        (should (memq f members))
        (should (facep f))))))

(ert-deftest claude-manager-panel-faces-inherit-and-never-fix-colors ()
  "T2."
  (let ((members (claude-manager-panel-faces-test--group-faces
                  'claude-manager-faces)))
    (should (>= (length members) 20))
    (dolist (f members)
      (ert-info ((symbol-name f))
        (let ((spec (face-default-spec f)))
          (should spec)
          (dolist (entry spec)
            (let ((attrs (claude-manager-panel-faces-test--spec-attrs entry)))
              (should (plist-member attrs :inherit))
              (should-not (plist-member attrs :foreground))
              (should-not (plist-member attrs :background)))))))))

(ert-deftest claude-manager-panel-faces-inherit-from-the-standard-faces-of-the-design ()
  "T3."
  (dolist (row '((claude-manager-state-needs-permission error bold)
                 (claude-manager-state-done success bold)
                 (claude-manager-state-working default)
                 (claude-manager-state-idle shadow)
                 (claude-manager-state-dead shadow)
                 (claude-manager-state-lost-connection warning)
                 (claude-manager-name-attention bold)
                 (claude-manager-dead-row shadow)
                 (claude-manager-tags font-lock-doc-face)
                 (claude-manager-elapsed shadow)
                 (claude-manager-elapsed-overdue warning)
                 (claude-manager-tool font-lock-function-name-face)
                 (claude-manager-tool-permission error)
                 (claude-manager-context-high warning)
                 (claude-manager-context-critical error)
                 (claude-manager-host-local shadow)
                 (claude-manager-host-remote font-lock-constant-face)
                 (claude-manager-worktree-inside bold)
                 (claude-manager-unknown warning)
                 (claude-manager-empty shadow)))
    (ert-info ((symbol-name (car row)))
      (let ((inherits (claude-manager-panel-faces-test--inherits (car row))))
        (should inherits)
        (dolist (parent (cdr row))
          (should (memq parent inherits)))))))

(ert-deftest claude-manager-panel-faces-group-is-a-subgroup-of-claude-manager-and-faces ()
  "T4."
  (dolist (parent '(claude-manager faces))
    (ert-info ((symbol-name parent))
      (should (assq 'claude-manager-faces
                    (custom-group-members parent t))))))

;;; Options (T5, T6)

(ert-deftest claude-manager-panel-options-have-their-defaults-and-belong-to-the-group ()
  "T5."
  (should (equal '(70 . 90)
                 (eval (car (get 'claude-manager-panel-context-thresholds
                                 'standard-value))
                       t)))
  (should (equal 300
                 (eval (car (get 'claude-manager-panel-attention-delay
                                 'standard-value))
                       t)))
  (let ((names (mapcar #'car (custom-group-members 'claude-manager nil))))
    (should (memq 'claude-manager-panel-context-thresholds names))
    (should (memq 'claude-manager-panel-attention-delay names))))

(ert-deftest claude-manager-panel-context-thresholds-type-accepts-only-a-pair-of-integers ()
  "T6: the :type of the thresholds."
  (dolist (ok '((70 . 90) (50 . 80)))
    (ert-info ((format "%S" ok))
      (should (claude-manager-panel-faces-test--matches-p
               'claude-manager-panel-context-thresholds ok))))
  (dolist (bad '((70) "70" (70 . "x") nil))
    (ert-info ((format "%S" bad))
      (should-not (claude-manager-panel-faces-test--matches-p
                   'claude-manager-panel-context-thresholds bad)))))

(ert-deftest claude-manager-panel-attention-delay-type-accepts-only-a-number-of-seconds ()
  "T6: the :type of the delay."
  (dolist (ok '(300 60))
    (ert-info ((format "%S" ok))
      (should (claude-manager-panel-faces-test--matches-p
               'claude-manager-panel-attention-delay ok))))
  (dolist (bad '("300" nil))
    (ert-info ((format "%S" bad))
      (should-not (claude-manager-panel-faces-test--matches-p
                   'claude-manager-panel-attention-delay bad)))))

;;; State and name (T7-T11)

(ert-deftest claude-manager-panel-faces-permission-state-is-error-and-name-is-bold ()
  "T7."
  (let ((cells (claude-manager-panel-faces-test--render
                'needs-permission 5 :name "n")))
    (claude-manager-panel-faces-test--has
     (nth 0 cells) 'claude-manager-state-needs-permission)
    (claude-manager-panel-faces-test--has (nth 1 cells) 'claude-manager-name-attention)))

(ert-deftest claude-manager-panel-faces-done-state-is-success-and-name-is-bold ()
  "T8."
  (let ((cells (claude-manager-panel-faces-test--render 'done 5 :name "n")))
    (claude-manager-panel-faces-test--has (nth 0 cells) 'claude-manager-state-done)
    (claude-manager-panel-faces-test--has (nth 1 cells) 'claude-manager-name-attention)))

(ert-deftest claude-manager-panel-faces-working-and-idle-have-their-state-face-and-plain-name ()
  "T9."
  (let ((w (claude-manager-panel-faces-test--render 'working 5 :name "n"))
        (i (claude-manager-panel-faces-test--render 'idle 5 :name "n")))
    (claude-manager-panel-faces-test--has (nth 0 w) 'claude-manager-state-working)
    (claude-manager-panel-faces-test--has (nth 0 i) 'claude-manager-state-idle)
    (claude-manager-panel-faces-test--lacks (nth 1 w) 'claude-manager-name-attention)
    (claude-manager-panel-faces-test--lacks (nth 1 i) 'claude-manager-name-attention)))

(ert-deftest claude-manager-panel-faces-lost-connection-state-is-a-warning-not-dimmed ()
  "T10."
  (let ((cells (claude-manager-panel-faces-test--render
                'dead 5 :name "n" :lost-connection t :dir "/ssh:build:/x")))
    (claude-manager-panel-faces-test--has
     (nth 0 cells) 'claude-manager-state-lost-connection)
    (claude-manager-panel-faces-test--lacks (nth 0 cells) 'claude-manager-dead-row)))

(ert-deftest claude-manager-panel-faces-plain-dead-state-has-state-dead-and-dead-row ()
  "T11."
  (let ((cells (claude-manager-panel-faces-test--render 'dead 5 :name "n")))
    (claude-manager-panel-faces-test--has (nth 0 cells) 'claude-manager-state-dead)
    (claude-manager-panel-faces-test--has (nth 0 cells) 'claude-manager-dead-row)))

;;; Dead rows (T12, T13, T14)

(ert-deftest claude-manager-panel-faces-dead-row-dims-every-cell-and-replaces-column-faces ()
  "T12."
  (let ((cells (claude-manager-panel-faces-test--render
                'dead 1200 :name "n" :tags '("guix" "urgente") :subagents '("a1")
                :context 92 :dir "/ssh:build:/x")))
    (dolist (cell cells)
      (when (> (length cell) 0)
        (claude-manager-panel-faces-test--has cell 'claude-manager-dead-row)
        (claude-manager-panel-faces-test--lacks
         cell 'claude-manager-name-attention 'claude-manager-tags
         'claude-manager-elapsed 'claude-manager-elapsed-overdue
         'claude-manager-context-critical 'claude-manager-host-remote))))
  (let* ((tramp-mode t)
         (cells (claude-manager-panel-faces-test--render
                 'dead 5 :name "n" :dir "/sudo:root@box:/etc"))
         (host (nth 8 cells)))
    (should (equal "?" (substring-no-properties host)))
    (claude-manager-panel-faces-test--has host 'claude-manager-dead-row)
    (claude-manager-panel-faces-test--lacks host 'claude-manager-unknown)))

(ert-deftest claude-manager-panel-faces-lost-connection-row-dims-all-but-the-state-cell ()
  "T13."
  (let ((cells (claude-manager-panel-faces-test--render
                'dead 600 :name "n" :tags '("guix") :context 50
                :lost-connection t :dir "/ssh:build:/x")))
    (dolist (cell (cdr cells))
      (when (> (length cell) 0)
        (claude-manager-panel-faces-test--has cell 'claude-manager-dead-row)))))

(ert-deftest claude-manager-panel-faces-cell-face-marks-empty-values-with-the-empty-face ()
  "T14: the pure function."
  (let* ((s (make-claude-manager-session
             :id "p" :dir "/tmp/p" :state 'working
             :changed-at (- claude-manager-panel-faces-test--t0 5)))
         (now claude-manager-panel-faces-test--t0))
    (dolist (case '((tags . "") (tool . "") (subagents . "") (context . "—")))
      (ert-info ((symbol-name (car case)))
        (should (memq 'claude-manager-empty
                      (ensure-list (claude-manager-panel--cell-face
                                    (car case) s (cdr case) now))))))))

;;; Other columns (T15-T18)

(ert-deftest claude-manager-panel-faces-host-local-remote-and-unknown ()
  "T15."
  (let ((tramp-mode t))
    (let ((host (nth 8 (claude-manager-panel-faces-test--render
                        'working 5 :name "n" :dir "/tmp/x"))))
      (claude-manager-panel-faces-test--has host 'claude-manager-host-local))
    (let ((host (nth 8 (claude-manager-panel-faces-test--render
                        'working 5 :name "n" :dir "/ssh:build:/x"))))
      (claude-manager-panel-faces-test--has host 'claude-manager-host-remote))
    (let ((host (nth 8 (claude-manager-panel-faces-test--render
                        'working 5 :name "n" :dir "/sudo:root@box:/etc"))))
      (should (equal "?" (substring-no-properties host)))
      (claude-manager-panel-faces-test--has host 'claude-manager-unknown)
      (claude-manager-panel-faces-test--lacks
       host 'claude-manager-host-local 'claude-manager-host-remote))))

(ert-deftest claude-manager-panel-faces-tool-is-error-only-while-waiting-for-permission ()
  "T16."
  (let ((p (nth 4 (claude-manager-panel-faces-test--render
                   'needs-permission 5 :name "n" :tool "Bash")))
        (w (nth 4 (claude-manager-panel-faces-test--render
                   'working 5 :name "n" :tool "Bash"))))
    (claude-manager-panel-faces-test--has p 'claude-manager-tool-permission)
    (claude-manager-panel-faces-test--lacks p 'claude-manager-tool)
    (claude-manager-panel-faces-test--has w 'claude-manager-tool)
    (claude-manager-panel-faces-test--lacks w 'claude-manager-tool-permission)))

(ert-deftest claude-manager-panel-faces-tags-have-a-face-and-subagent-count-has-none ()
  "T17."
  (let ((cells (claude-manager-panel-faces-test--render
                'working 5 :name "n" :tags '("guix" "urgente")
                :subagents '("a" "b"))))
    (claude-manager-panel-faces-test--has (nth 2 cells) 'claude-manager-tags)
    (should (equal "2" (substring-no-properties (nth 5 cells))))
    (dolist (i (claude-manager-panel-faces-test--positions (nth 5 cells)))
      (should-not (cl-some (lambda (f)
                             (string-prefix-p "claude-manager-" (symbol-name f)))
                           (claude-manager-panel-faces-test--faces-at
                            (nth 5 cells) i))))))

(ert-deftest claude-manager-panel-faces-missing-context-dash-is-empty ()
  "T18."
  (let ((ctx (nth 6 (claude-manager-panel-faces-test--render 'working 5 :name "n"))))
    (should (equal "—" (substring-no-properties ctx)))
    (claude-manager-panel-faces-test--has ctx 'claude-manager-empty)))

;;; Thresholds (T19-T23)

(ert-deftest claude-manager-panel-faces-context-follows-the-default-thresholds ()
  "T19."
  (dolist (case '((45 nil nil) (69 nil nil) (70 t nil) (89 t nil)
                  (90 nil t) (100 nil t)))
    (ert-info ((format "context %d" (car case)))
      (let ((ctx (nth 6 (claude-manager-panel-faces-test--render
                         'working 5 :name "n" :context (car case)))))
        (if (nth 1 case)
            (claude-manager-panel-faces-test--has ctx 'claude-manager-context-high)
          (claude-manager-panel-faces-test--lacks ctx 'claude-manager-context-high))
        (if (nth 2 case)
            (claude-manager-panel-faces-test--has ctx 'claude-manager-context-critical)
          (claude-manager-panel-faces-test--lacks
           ctx 'claude-manager-context-critical))))))

(ert-deftest claude-manager-panel-faces-context-follows-custom-thresholds ()
  "T20."
  (let ((claude-manager-panel-context-thresholds '(50 . 80)))
    (let ((c60 (nth 6 (claude-manager-panel-faces-test--render
                       'working 5 :name "n" :context 60)))
          (c80 (nth 6 (claude-manager-panel-faces-test--render
                       'working 5 :name "n" :context 80)))
          (c49 (nth 6 (claude-manager-panel-faces-test--render
                       'working 5 :name "n" :context 49))))
      (claude-manager-panel-faces-test--has c60 'claude-manager-context-high)
      (claude-manager-panel-faces-test--has c80 'claude-manager-context-critical)
      (claude-manager-panel-faces-test--lacks
       c49 'claude-manager-context-high 'claude-manager-context-critical))))

(ert-deftest claude-manager-panel-faces-changed-options-apply-on-the-next-refresh ()
  "T21."
  (claude-manager-panel-faces-test--with
    (claude-manager-panel-faces-test--mk "a" 'working 5 :name "n" :context 60)
    (claude-manager-panel-faces-test--mk "b" 'needs-permission 60 :name "m")
    (claude-manager-panel-open)
    (let ((a (nth 6 (claude-manager-panel-faces-test--cells-of "a")))
          (b (nth 3 (claude-manager-panel-faces-test--cells-of "b"))))
      (claude-manager-panel-faces-test--lacks a 'claude-manager-context-high)
      (claude-manager-panel-faces-test--has b 'claude-manager-elapsed))
    (let ((claude-manager-panel-context-thresholds '(50 . 80))
          (claude-manager-panel-attention-delay 60))
      (claude-manager-panel-refresh))
    (claude-manager-panel-faces-test--has
     (nth 6 (claude-manager-panel-faces-test--cells-of "a"))
     'claude-manager-context-high)
    (claude-manager-panel-faces-test--has
     (nth 3 (claude-manager-panel-faces-test--cells-of "b"))
     'claude-manager-elapsed-overdue)))

(ert-deftest claude-manager-panel-faces-elapsed-turns-overdue-after-the-attention-delay ()
  "T22."
  (dolist (case '((needs-permission 30 nil) (needs-permission 299 nil)
                  (needs-permission 300 t) (needs-permission 360 t)
                  (done 300 t) (done 299 nil)
                  (working 1200 nil) (idle 1200 nil)))
    (ert-info ((format "%S" case))
      (let ((cell (nth 3 (claude-manager-panel-faces-test--render
                          (nth 0 case) (nth 1 case) :name "n"))))
        (if (nth 2 case)
            (progn
              (claude-manager-panel-faces-test--has cell 'claude-manager-elapsed-overdue)
              (claude-manager-panel-faces-test--lacks cell 'claude-manager-elapsed))
          (claude-manager-panel-faces-test--has cell 'claude-manager-elapsed)
          (claude-manager-panel-faces-test--lacks
           cell 'claude-manager-elapsed-overdue))))))

(ert-deftest claude-manager-panel-faces-visible-panel-turns-overdue-on-the-tick ()
  "T23."
  (claude-manager-panel-faces-test--with
    (claude-manager-panel-faces-test--mk "a" 'needs-permission 299 :name "n")
    (claude-manager-panel-open)
    (set-window-buffer (selected-window) (claude-manager-panel-buffer))
    (claude-manager-panel-open)
    (claude-manager-panel-faces-test--has
     (nth 3 (claude-manager-panel-faces-test--cells-of "a")) 'claude-manager-elapsed)
    (claude-manager-test-set-clock (+ claude-manager-panel-faces-test--t0 1))
    (let ((tm claude-manager-panel--tick-timer))
      (apply (timer--function tm) (timer--args tm)))
    (let ((cell (nth 3 (claude-manager-panel-faces-test--cells-of "a"))))
      (claude-manager-panel-faces-test--has cell 'claude-manager-elapsed-overdue)
      (claude-manager-panel-faces-test--lacks cell 'claude-manager-elapsed))))

;;; WT cell (T24-T26, T29)

(ert-deftest claude-manager-panel-faces-wt-cell-marks-each-part-with-its-own-face ()
  "T24."
  (let ((all '(claude-manager-worktree-inside claude-manager-unknown
               claude-manager-empty)))
    (let ((c (claude-manager-worktrees-format-cell 2 640000)))
      (should (equal "2 625M" (substring-no-properties c)))
      (apply #'claude-manager-panel-faces-test--lacks c all))
    (let ((c (claude-manager-worktrees-format-cell 2 640000 t)))
      (should (equal "2 625M*" (substring-no-properties c)))
      (claude-manager-panel-faces-test--has-at c '(6) 'claude-manager-worktree-inside)
      (claude-manager-panel-faces-test--lacks-at
       c '(0 1 2 3 4 5) 'claude-manager-worktree-inside))
    (let ((c (claude-manager-worktrees-format-cell 2 640000 nil t)))
      (should (equal "2 625M?" (substring-no-properties c)))
      (claude-manager-panel-faces-test--has-at c '(6) 'claude-manager-unknown)
      (claude-manager-panel-faces-test--lacks-at
       c '(0 1 2 3 4 5) 'claude-manager-unknown))
    (let ((c (claude-manager-worktrees-format-cell 2 640000 t t)))
      (should (equal "2 625M*?" (substring-no-properties c)))
      (claude-manager-panel-faces-test--has-at c '(6) 'claude-manager-worktree-inside)
      (claude-manager-panel-faces-test--lacks-at c '(6) 'claude-manager-unknown)
      (claude-manager-panel-faces-test--has-at c '(7) 'claude-manager-unknown)
      (claude-manager-panel-faces-test--lacks-at c '(7) 'claude-manager-worktree-inside))
    (let ((c (claude-manager-worktrees-format-cell nil nil nil t)))
      (should (equal "?" (substring-no-properties c)))
      (claude-manager-panel-faces-test--has c 'claude-manager-unknown))
    (let ((c (claude-manager-worktrees-format-cell nil nil nil nil t)))
      (should (equal "…" (substring-no-properties c)))
      (claude-manager-panel-faces-test--has c 'claude-manager-empty))
    (should (equal "" (substring-no-properties
                       (claude-manager-worktrees-format-cell nil nil))))))

(ert-deftest claude-manager-panel-faces-wt-cell-while-resolving-or-after-a-failed-resolve ()
  "T25."
  (claude-manager-panel-faces-test--with
    (claude-manager-worktrees-test-with-runner
      (let ((s (claude-manager-worktrees-test-session "/tmp/faces-wt-a" 'idle))
            (f (claude-manager-worktrees-test-session "/tmp/faces-wt-b" 'idle)))
        (claude-manager-worktrees-note-event s)
        (claude-manager-worktrees-test-fire)
        (let ((c (claude-manager-worktrees-cell s)))
          (should (equal "…" (substring-no-properties c)))
          (claude-manager-panel-faces-test--has c 'claude-manager-empty))
        (dolist (call (claude-manager-worktrees-test-pending 'resolve))
          (claude-manager-worktrees-test-fail call))
        (claude-manager-worktrees-note-event f)
        (claude-manager-worktrees-test-fire)
        (dolist (call (claude-manager-worktrees-test-pending 'resolve))
          (claude-manager-worktrees-test-fail call))
        (claude-manager-worktrees-test-fire)
        (let ((c (claude-manager-worktrees-cell f)))
          (should (equal "?" (substring-no-properties c)))
          (claude-manager-panel-faces-test--has c 'claude-manager-unknown))))))

(ert-deftest claude-manager-panel-faces-wt-inside-mark-in-the-panel-is-bold-and-the-value-plain ()
  "T26."
  (claude-manager-panel-faces-test--with
    (claude-manager-worktrees-test-with-runner
      (let ((s (claude-manager-worktrees-test-session
                "/repo/.claude/worktrees/a/src" 'working)))
        (claude-manager-worktrees-test-prime
         s "/repo/.git" '((320000 . "/repo/.claude/worktrees/a")
                          (320000 . "/repo/.claude/worktrees/b")))
        (claude-manager-panel-open)
        (let ((cell (nth 7 (claude-manager-panel-faces-test--cells-of
                            (claude-manager-session-id s)))))
          (should (equal "2 625M*" (substring-no-properties cell)))
          (claude-manager-panel-faces-test--has-at cell '(6) 'claude-manager-worktree-inside)
          (claude-manager-panel-faces-test--lacks-at
           cell '(0 1 2 3 4 5 6) 'claude-manager-dead-row)
          (claude-manager-panel-faces-test--lacks-at
           cell '(0 1 2 3 4 5) 'claude-manager-worktree-inside
           'claude-manager-unknown 'claude-manager-empty))))))

;;; Tooltips (T27-T30)

(ert-deftest claude-manager-panel-faces-context-tooltip-explains-the-percentage ()
  "T27."
  (let ((cell (nth 6 (claude-manager-panel-faces-test--render
                      'working 5 :name "n" :context 62))))
    (should (equal "62%" (substring-no-properties cell)))
    (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
      (should (stringp tip))
      (should (string-search "62" tip))
      (should (string-search "context" (downcase tip))))))

(ert-deftest claude-manager-panel-faces-wt-failed-tooltip-says-the-last-computation-failed ()
  "T28."
  (let ((cell (claude-manager-worktrees-format-cell 2 640000 nil t)))
    (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
      (should (stringp tip))
      (should (string-search "failed" (downcase tip)))
      (should (string-search "last" (downcase tip))))))

(ert-deftest claude-manager-panel-faces-wt-inside-tooltip-says-the-session-is-inside-a-worktree ()
  "T29."
  (let ((cell (claude-manager-worktrees-format-cell 2 640000 t)))
    (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
      (should (stringp tip))
      (should (string-search "inside" (downcase tip))))))

(ert-deftest claude-manager-panel-faces-every-state-cell-has-a-tooltip ()
  "T30."
  (dolist (case '((needs-permission) (done) (working) (idle) (dead)
                  (dead :lost-connection t :dir "/ssh:build:/x")))
    (ert-info ((format "%S" case))
      (let ((cell (nth 0 (apply #'claude-manager-panel-faces-test--render
                                (car case) 5 :name "n" (cdr case)))))
        (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
          (should (stringp tip))
          (should (> (length tip) 0)))))))

;;; Exact English wording of the tooltips

(ert-deftest claude-manager-panel-faces-state-tooltips-say-what-each-state-and-step-means-in-english ()
  "The `help-echo' of the State cell, for each state, a lost connection and each step."
  (dolist (case '((needs-permission nil nil "Waiting for your answer to a permission or a form")
                  (done nil nil "Finished its turn and waits for your next instruction")
                  (working nil nil "Working")
                  (idle nil nil "Idle, with no turn in progress")
                  (dead nil nil "The session ended")
                  (dead nil (:lost-connection t :dir "/ssh:build:/x")
                        "The session ended because the connection to the host was lost")
                  (dead starting nil "Starting the session")
                  (dead resuming nil "Resuming the session")
                  (idle stopping nil "Stopping what is still active of the conversation")
                  (dead confirm nil "Waiting for your answer: press R to answer or k to cancel")))
    (pcase-let ((`(,state ,step ,args ,expected) case))
      (ert-info ((format "state %s step %s args %S" state step args))
        (unwind-protect
            (progn
              (claude-manager-operation-set-step "s1" step)
              (let ((cell (nth 0 (apply #'claude-manager-panel-faces-test--render
                                        state 5 :name "n" args))))
                (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
                  (should (equal expected tip)))))
          (claude-manager-operation-set-step "s1" nil))))))

(ert-deftest claude-manager-panel-faces-context-tooltip-is-in-english-with-and-without-data ()
  "The `help-echo' of the Ctx cell."
  (dolist (case '((62 "Context used: 62%")
                  (nil "Context used: no data yet")))
    (pcase-let ((`(,context ,expected) case))
      (ert-info ((format "context %S" context))
        (let ((cell (nth 6 (claude-manager-panel-faces-test--render
                            'working 5 :name "n" :context context))))
          (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
            (should (equal expected tip))))))))

(ert-deftest claude-manager-panel-faces-wt-tooltips-say-what-the-cell-shows-in-english ()
  "The `help-echo' of the WT cell; the arguments are those of `format-cell'."
  (dolist (case '(((2 640000)
                   "Claude worktrees: count and size on disk")
                  ((2 640000 t)
                   "Claude worktrees: count and size on disk; the session is inside a worktree")
                  ((2 640000 nil t)
                   "Claude worktrees: count and size on disk; the last computation failed, showing the last value")
                  ((2 640000 t t)
                   "Claude worktrees: count and size on disk; the session is inside a worktree; the last computation failed, showing the last value")
                  ((nil nil nil nil t)
                   "Computing the Claude worktrees")
                  ((nil nil nil t)
                   "The last worktrees computation failed")))
    (pcase-let ((`(,args ,expected) case))
      (ert-info ((format "args %S" args))
        (let ((cell (apply #'claude-manager-worktrees-format-cell args)))
          (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
            (should (equal expected tip))))))))

;;; Text unchanged (T31)

(ert-deftest claude-manager-panel-faces-text-of-the-cells-is-unchanged ()
  "T31: regression guard, the text is the one the panel showed before faces."
  (let ((cells (claude-manager-panel-faces-test--render
                'needs-permission 10 :name "Fix parser" :tags '("aoc")
                :tool "Bash" :subagents '("a") :context 92)))
    (should (equal '("PERMISSION" "Fix parser" "aoc" "10s" "Bash" "1" "92%" "" "local")
                   (mapcar #'substring-no-properties cells))))
  (let ((cells (claude-manager-panel-faces-test--render
                'dead 5 :name "n" :lost-connection t :dir "/ssh:build:/x")))
    (should (equal "DEAD (connection)" (substring-no-properties (nth 0 cells))))
    (should (equal "build" (substring-no-properties (nth 8 cells))))))

;;; Buffer (T32)

(ert-deftest claude-manager-panel-faces-survive-printing-in-the-buffer-including-truncation ()
  "T32."
  (claude-manager-panel-faces-test--with
    (claude-manager-panel-faces-test--mk
     "a" 'needs-permission 5 :name (make-string 40 ?n) :context 95)
    (claude-manager-panel-open)
    (with-current-buffer (claude-manager-panel-buffer)
      (let (state name ctx)
        (goto-char (point-min))
        (search-forward "PERMISSION")
        (setq state (match-beginning 0))
        (goto-char (point-min))
        (search-forward "nnnnn")
        (setq name (match-beginning 0))
        (goto-char (point-min))
        (search-forward "95%")
        (setq ctx (match-beginning 0))
        (should (memq 'claude-manager-state-needs-permission
                      (claude-manager-panel-faces-test--faces-at
                       nil state (current-buffer))))
        (should (memq 'claude-manager-name-attention
                      (claude-manager-panel-faces-test--faces-at
                       nil name (current-buffer))))
        (should (memq 'claude-manager-context-critical
                      (claude-manager-panel-faces-test--faces-at
                       nil ctx (current-buffer))))))))

;;; Only named faces (T33) and no shared mutation (T34)

(ert-deftest claude-manager-panel-faces-only-use-named-package-faces ()
  "T33."
  (let ((tramp-mode t)
        (cells nil))
    (claude-manager-panel-faces-test--with
      (dolist (spec '(("a" needs-permission 400 :name "a" :tool "Bash" :context 95
                       :tags ("t") :subagents ("x"))
                      ("b" done 400 :name "b" :context 75)
                      ("c" working 5 :name "c" :dir "/ssh:build:/x")
                      ("d" idle 5 :name "d" :dir "/sudo:root@box:/etc")
                      ("e" dead 5 :name "e")
                      ("f" dead 5 :name "f" :lost-connection t
                       :dir "/ssh:build:/x")))
        (apply #'claude-manager-panel-faces-test--mk spec))
      (claude-manager-panel-open)
      (dolist (row (claude-manager-panel-faces-test--rows))
        (setq cells (append cells (cdr row)))))
    (dolist (c (list (claude-manager-worktrees-format-cell 2 640000)
                     (claude-manager-worktrees-format-cell 2 640000 t t)
                     (claude-manager-worktrees-format-cell nil nil nil t)
                     (claude-manager-worktrees-format-cell nil nil nil nil t)))
      (push c cells))
    (should cells)
    (should (cl-some (lambda (cell)
                       (cl-some (lambda (i)
                                  (claude-manager-panel-faces-test--faces-at cell i))
                                (claude-manager-panel-faces-test--positions cell)))
                     cells))
    (dolist (cell cells)
      (dolist (i (claude-manager-panel-faces-test--positions cell))
        (dolist (f (claude-manager-panel-faces-test--faces-at cell i))
          (ert-info ((format "cell %S position %d face %S" cell i f))
            (should (symbolp f))
            (should (facep f))
            (should (string-prefix-p "claude-manager-" (symbol-name f)))))))))

(ert-deftest claude-manager-panel-faces-do-not-touch-session-strings-or-share-literals ()
  "T34."
  (let ((name (copy-sequence "Fix parser"))
        (tool (copy-sequence "Bash"))
        (tag (copy-sequence "aoc")))
    (claude-manager-panel-faces-test--render
     'needs-permission 5 :name name :tool tool :tags (list tag))
    (dolist (str (list name tool tag))
      (should-not (text-properties-at 0 str))))
  (let ((dead (claude-manager-panel-faces-test--render 'dead 5 :name "n"))
        (live (claude-manager-panel-faces-test--render 'working 5 :name "n")))
    (claude-manager-panel-faces-test--has (nth 8 dead) 'claude-manager-dead-row)
    (claude-manager-panel-faces-test--has (nth 6 dead) 'claude-manager-dead-row)
    (claude-manager-panel-faces-test--lacks
     (nth 8 live) 'claude-manager-dead-row)
    (claude-manager-panel-faces-test--lacks
     (nth 6 live) 'claude-manager-dead-row)))

;;; Pending background work (show-pending-background-work)

(ert-deftest claude-manager-panel-faces-state-tooltip-says-how-many-background-tasks-run ()
  "B25: singular and plural, in DONE and IDLE."
  (pcase-dolist (`(,state ,tasks ,expected)
                 '((done 1 "Finished its turn and waits for your next instruction\n1 background task is still running")
                   (done 3 "Finished its turn and waits for your next instruction\n3 background tasks are still running")
                   (idle 1 "Idle, with no turn in progress\n1 background task is still running")
                   (idle 3 "Idle, with no turn in progress\n3 background tasks are still running")))
    (ert-info ((format "%s with %d pending" state tasks))
      (let ((cell (nth 0 (claude-manager-panel-faces-test--render
                          state 5 :name "n" :pending-tasks tasks))))
        (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
          (should (equal expected tip)))))))

(ert-deftest claude-manager-panel-faces-operation-error-follows-the-background-tasks-in-the-tooltip ()
  "B25: the error is the last line."
  (unwind-protect
      (progn
        (claude-manager-operation-set-error "s1" "It did not work")
        (let ((cell (nth 0 (claude-manager-panel-faces-test--render
                            'done 5 :name "n" :pending-tasks 1))))
          (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
            (should (equal (concat "Finished its turn and waits for your next instruction\n"
                                   "1 background task is still running\n"
                                   "It did not work")
                           tip)))))
    (claude-manager-operation-set-error "s1" nil)))

(ert-deftest claude-manager-panel-faces-working-tooltip-does-not-mention-background-tasks ()
  "B25."
  (let ((cell (nth 0 (claude-manager-panel-faces-test--render
                      'working 5 :name "n" :pending-tasks 1))))
    (dolist (tip (claude-manager-panel-faces-test--help-echoes cell))
      (should (equal "Working" tip)))))

(ert-deftest claude-manager-panel-faces-mark-of-pending-tasks-has-the-face-of-the-state ()
  "B26."
  (pcase-dolist (`(,state ,label ,face)
                 '((done "DONE +1" claude-manager-state-done)
                   (idle "IDLE +1" claude-manager-state-idle)))
    (ert-info (label)
      (let ((cell (nth 0 (claude-manager-panel-faces-test--render
                          state 5 :name "n" :pending-tasks 1))))
        (should (equal label (substring-no-properties cell)))
        (claude-manager-panel-faces-test--has cell face)))))

(provide 'claude-manager-panel-faces-test)
;;; claude-manager-panel-faces-test.el ends here
