;;; claude-manager-registry-test.el --- Tests for the persistent registry  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)
(require 'claude-manager-registry nil t)

(defvar claude-manager-registry-file)
(defvar claude-manager-test-pwned)

(defun claude-manager-registry-test--dir ()
  (expand-file-name "reg/" claude-manager-test-root))

(defun claude-manager-registry-test--path ()
  (expand-file-name "sessions.eld" (claude-manager-registry-test--dir)))

(defmacro claude-manager-registry-test--with-file (&rest body)
  "Run BODY in a temp env with the registry file under a fresh directory.
The directory is created; the file is not."
  (declare (indent 0))
  `(claude-manager-test-with-env
     (make-directory (claude-manager-registry-test--dir) t)
     (let ((claude-manager-registry-file (claude-manager-registry-test--path)))
       ,@body)))

(defun claude-manager-registry-test--write (file text &optional binary)
  (let ((coding-system-for-write (if binary 'no-conversion 'utf-8-unix)))
    (write-region text nil file nil 'silent)))

(defun claude-manager-registry-test--bytes (file)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(defun claude-manager-registry-test--bad-files ()
  (directory-files (claude-manager-registry-test--dir) t
                   "\\`sessions\\.eld\\.bad-"))

(defmacro claude-manager-registry-test--capturing-warnings (var &rest body)
  "Run BODY with VAR bound to a list collecting `display-warning' messages."
  (declare (indent 1))
  `(let ((,var nil))
     (cl-letf (((symbol-function 'display-warning)
                (lambda (_type message &rest _) (push message ,var))))
       ,@body)))

(defun claude-manager-registry-test--session (id &rest args)
  (apply #'make-claude-manager-session :id id args))

(defun claude-manager-registry-test--fields (s)
  (list (claude-manager-session-id s)
        (claude-manager-session-claude-session-id s)
        (claude-manager-session-dir s)
        (claude-manager-session-name s)
        (claude-manager-session-title s)
        (claude-manager-session-tags s)
        (claude-manager-session-created s)))

(defun claude-manager-registry-test--sample ()
  (list (claude-manager-registry-test--session
         "e1" :claude-session-id "c1" :dir "/home/u/uno" :name nil
         :title "Titulo auto" :tags '("uno" "urgente") :created 1700000000.5
         :state 'working)
        (claude-manager-registry-test--session
         "e2" :claude-session-id "c2" :dir "/home/u/dos/sub"
         :name "diseño-estados" :title nil :tags '("dos" "sub")
         :created 1700000100.25 :state 'idle)))

(defun claude-manager-registry-test--sorted (sessions)
  (sort (mapcar #'claude-manager-registry-test--fields sessions)
        (lambda (a b) (string< (car a) (car b)))))

(defun claude-manager-registry-test--assert-quarantined (content &optional binary)
  "Write CONTENT as the registry, load it and check the quarantine behavior."
  (claude-manager-registry-test--with-file
    (let ((path (claude-manager-registry-test--path)))
      (claude-manager-registry-test--write path content binary)
      (let ((original (claude-manager-registry-test--bytes path)))
        (claude-manager-registry-test--capturing-warnings warnings
          (should (null (claude-manager-registry-load)))
          (should (= 1 (length warnings)))
          (should (string-match-p "sessions\\.eld\\.bad-" (car warnings))))
        (should-not (file-exists-p path))
        (let ((bad (claude-manager-registry-test--bad-files)))
          (should (= 1 (length bad)))
          (should (equal original
                         (claude-manager-registry-test--bytes (car bad)))))))))

;;; Round trip and creation

(ert-deftest claude-manager-registry-roundtrip-keeps-persistent-fields ()
  (claude-manager-registry-test--with-file
    (let ((sessions (claude-manager-registry-test--sample)))
      (claude-manager-registry-save sessions)
      (should (equal (claude-manager-registry-test--sorted sessions)
                     (claude-manager-registry-test--sorted
                      (claude-manager-registry-load)))))))

(ert-deftest claude-manager-registry-save-writes-versioned-format ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-save (claude-manager-registry-test--sample))
    (let ((data (with-temp-buffer
                  (let ((coding-system-for-read 'utf-8))
                    (insert-file-contents (claude-manager-registry-test--path)))
                  (read (current-buffer)))))
      (should (equal 1 (plist-get data :version)))
      (let ((entry (car (plist-get data :sessions))))
        (should (equal "e1" (plist-get entry :id)))
        (should (equal "c1" (plist-get entry :claude-session-id)))
        (should (equal '("uno" "urgente") (plist-get entry :tags)))))))

(ert-deftest claude-manager-registry-missing-file-loads-empty-without-warning ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-test--capturing-warnings warnings
      (should (null (claude-manager-registry-load)))
      (should (null warnings)))
    (should-not (claude-manager-registry-test--bad-files))))

(ert-deftest claude-manager-registry-first-save-creates-directory-and-file ()
  (claude-manager-test-with-env
    (let* ((file (expand-file-name "fresh/nested/sessions.eld"
                                   claude-manager-test-root))
           (claude-manager-registry-file file))
      (claude-manager-registry-save (claude-manager-registry-test--sample))
      (should (file-regular-p file))
      (should (= 2 (length (claude-manager-registry-load)))))))

(ert-deftest claude-manager-registry-zero-byte-file-is-empty-and-not-moved ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-test--write (claude-manager-registry-test--path) "")
    (claude-manager-registry-test--capturing-warnings warnings
      (should (null (claude-manager-registry-load)))
      (should (null warnings)))
    (should (file-exists-p (claude-manager-registry-test--path)))
    (should-not (claude-manager-registry-test--bad-files))))

;;; Unknown keys

(ert-deftest claude-manager-registry-unknown-keys-survive-load-modify-save ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-test--write
     (claude-manager-registry-test--path)
     (concat "(:version 1 :future-top (1 2 \"x\") :sessions\n"
             " ((:id \"e1\" :claude-session-id \"c1\" :dir \"/a\" :name nil"
             " :title nil :tags (\"a\") :created 1.0 :future-entry \"keep\")\n"
             "  (:id \"e2\" :claude-session-id \"c2\" :dir \"/b\" :name nil"
             " :title nil :tags nil :created 2.0 :other (:deep t))))\n"))
    (let ((sessions (claude-manager-registry-load)))
      (should (= 2 (length sessions)))
      (dolist (s sessions)
        (when (equal "e1" (claude-manager-session-id s))
          (setf (claude-manager-session-name s) "renombrada")))
      (claude-manager-registry-save sessions))
    (let ((data (with-temp-buffer
                  (insert-file-contents (claude-manager-registry-test--path))
                  (read (current-buffer)))))
      (should (equal 1 (plist-get data :version)))
      (should (equal '(1 2 "x") (plist-get data :future-top)))
      (let ((e1 (cl-find "e1" (plist-get data :sessions)
                         :key (lambda (e) (plist-get e :id)) :test #'equal))
            (e2 (cl-find "e2" (plist-get data :sessions)
                         :key (lambda (e) (plist-get e :id)) :test #'equal)))
        (should (equal "renombrada" (plist-get e1 :name)))
        (should (equal "keep" (plist-get e1 :future-entry)))
        (should (equal '(:deep t) (plist-get e2 :other)))))))

;;; Quarantine of unusable files

(ert-deftest claude-manager-registry-unbalanced-file-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   "(:version 1 :sessions ((:id \"e1\""))

(ert-deftest claude-manager-registry-trailing-garbage-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   "(:version 1 :sessions nil)\n(:more garbage)\n"))

(ert-deftest claude-manager-registry-binary-file-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   (unibyte-string 0 255 254 128 1 2 0 200) t))

(ert-deftest claude-manager-registry-unknown-version-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   "(:version 2 :sessions ((:id \"e1\")))\n"))

(ert-deftest claude-manager-registry-missing-version-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   "(:sessions ((:id \"e1\")))\n"))

(ert-deftest claude-manager-registry-sessions-not-a-list-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   "(:version 1 :sessions \"nope\")\n"))

(ert-deftest claude-manager-registry-entry-without-string-id-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined
   "(:version 1 :sessions ((:name \"x\")))\n")
  (claude-manager-registry-test--assert-quarantined
   "(:version 1 :sessions ((:id 5 :dir \"/a\")))\n"))

(ert-deftest claude-manager-registry-non-plist-top-level-is-quarantined ()
  (claude-manager-registry-test--assert-quarantined "42\n"))

(ert-deftest claude-manager-registry-file-contents-are-never-evaluated ()
  (makunbound 'claude-manager-test-pwned)
  (unwind-protect
      (progn
        (claude-manager-registry-test--assert-quarantined
         "(progn (setq claude-manager-test-pwned t))\n")
        (claude-manager-registry-test--assert-quarantined
         "(:version 1 :sessions #.(setq claude-manager-test-pwned t))\n")
        (should-not (boundp 'claude-manager-test-pwned)))
    (makunbound 'claude-manager-test-pwned)))

(ert-deftest claude-manager-registry-save-after-quarantine-writes-fresh-file ()
  (claude-manager-registry-test--with-file
    (let ((path (claude-manager-registry-test--path))
          (junk "(:version 9 :sessions nil)"))
      (claude-manager-registry-test--write path junk)
      (claude-manager-registry-test--capturing-warnings _w
        (should (null (claude-manager-registry-load))))
      (let ((bad (car (claude-manager-registry-test--bad-files))))
        (claude-manager-registry-save (claude-manager-registry-test--sample))
        (should (= 2 (length (claude-manager-registry-load))))
        (should (equal junk (claude-manager-registry-test--bytes bad)))
        (should (= 1 (length (claude-manager-registry-test--bad-files))))))))

;;; Type validation of entries (T142-T144)

(defun claude-manager-registry-test--entry (&rest overrides)
  "A valid entry plist; OVERRIDES is a plist, the value `:absent' drops the key."
  (let ((entry (list :id "e1" :claude-session-id "c1" :dir "/home/u/a"
                     :name "n" :title "t" :tags '("a" "b") :created 1.5)))
    (cl-loop for (k v) on overrides by #'cddr
             do (setq entry (cl-loop for (ek ev) on entry by #'cddr
                                     unless (eq ek k) append (list ek ev)))
             unless (eq v :absent)
             do (setq entry (append entry (list k v))))
    entry))

(defun claude-manager-registry-test--file-text (&rest entries)
  (prin1-to-string (list :version 1 :sessions entries)))

(ert-deftest claude-manager-registry-entry-with-a-wrongly-typed-field-is-quarantined ()
  "T142: every required field must be present with its type; otherwise the file is moved aside."
  (dolist (case '((:dir :absent) (:dir nil) (:dir 5)
                  (:claude-session-id :absent) (:claude-session-id nil)
                  (:claude-session-id 5)
                  (:name 5) (:name ("x"))
                  (:title 5) (:title sym)
                  (:tags "a") (:tags ("a" 1)) (:tags ("a" . "b")) (:tags (a b))
                  (:created :absent) (:created nil) (:created "1.0")))
    (ert-info ((format "%S" case))
      (claude-manager-registry-test--assert-quarantined
       (claude-manager-registry-test--file-text
        (claude-manager-registry-test--entry (car case) (cadr case)))))))

(ert-deftest claude-manager-registry-one-invalid-entry-quarantines-the-whole-file ()
  "T143: valid neighbours do not save a file that holds an invalid entry."
  (claude-manager-registry-test--assert-quarantined
   (claude-manager-registry-test--file-text
    (claude-manager-registry-test--entry :id "e1")
    (claude-manager-registry-test--entry :id "e2" :created "yesterday")
    (claude-manager-registry-test--entry :id "e3"))))

(ert-deftest claude-manager-registry-valid-edge-entries-load-without-warning ()
  "T144: nil or absent name/title/tags, an empty name, created 0 and a float are all fine."
  (claude-manager-registry-test--with-file
    (let ((path (claude-manager-registry-test--path)))
      (claude-manager-registry-test--write
       path
       (claude-manager-registry-test--file-text
        (claude-manager-registry-test--entry :id "e1" :name nil :title nil)
        (claude-manager-registry-test--entry :id "e2" :name :absent :title :absent)
        (claude-manager-registry-test--entry :id "e3" :name "")
        (claude-manager-registry-test--entry :id "e4" :tags nil)
        (claude-manager-registry-test--entry :id "e5" :tags :absent)
        (claude-manager-registry-test--entry :id "e6" :created 0)
        (claude-manager-registry-test--entry :id "e7" :created 1700000000.25)))
      (claude-manager-registry-test--capturing-warnings warnings
        (let ((sessions (claude-manager-registry-load)))
          (should (equal '("e1" "e2" "e3" "e4" "e5" "e6" "e7")
                         (mapcar #'claude-manager-session-id sessions)))
          (should (null warnings))))
      (should (file-exists-p path))
      (should-not (claude-manager-registry-test--bad-files)))))

;;; Unreadable file is not corruption (T145, T146)

(defmacro claude-manager-registry-test--with-unreadable-file (original &rest body)
  "Run BODY with a valid registry file of mode 000 at the registry path.
ORIGINAL is bound to the bytes of the file.  The mode is restored and a load
that succeeds is done afterwards, so no \"unreadable\" state leaks out."
  (declare (indent 1))
  `(claude-manager-registry-test--with-file
     (when (zerop (user-uid)) (ert-skip "root reads files whatever their mode"))
     (let ((path (claude-manager-registry-test--path)))
       (claude-manager-registry-save (claude-manager-registry-test--sample))
       (let ((,original (claude-manager-registry-test--bytes path)))
         (set-file-modes path #o000)
         (unwind-protect (progn ,@body)
           (dolist (f (directory-files (claude-manager-registry-test--dir) t
                                       "\\`sessions\\.eld"))
             (ignore-errors (set-file-modes f #o600)))
           (claude-manager-registry-test--capturing-warnings _ignored
             (ignore-errors (claude-manager-registry-load))))))))

(ert-deftest claude-manager-registry-permission-error-warns-with-the-cause-and-keeps-the-file ()
  "T145: no read permission: load gives nil, one warning naming the cause, file stays put."
  (claude-manager-registry-test--with-unreadable-file original
    (let ((path (claude-manager-registry-test--path)))
      (claude-manager-registry-test--capturing-warnings warnings
        (should (null (claude-manager-registry-load)))
        (should (= 1 (length warnings)))
        (let ((case-fold-search t))
          (should (string-match-p "permission" (car warnings))))
        (should-not (string-match-p "\\.bad-" (car warnings))))
      (should (file-exists-p path))
      (should-not (claude-manager-registry-test--bad-files))
      (set-file-modes path #o600)
      (should (equal original (claude-manager-registry-test--bytes path))))))

(ert-deftest claude-manager-registry-saves-are-skipped-until-a-load-succeeds ()
  "T146: after a read error the unreadable file keeps its bytes; saves resume after a good load."
  (claude-manager-registry-test--with-unreadable-file original
    (let* ((path (claude-manager-registry-test--path))
           (other (list (claude-manager-registry-test--session
                         "zz" :claude-session-id "cz" :dir "/zzz" :created 9.0))))
      (claude-manager-registry-test--capturing-warnings _ignored
        (should (null (claude-manager-registry-load))))
      (claude-manager-registry-test--capturing-warnings warnings
        (should-not (condition-case err
                        (progn (claude-manager-registry-save other) nil)
                      (error err)))
        (should (>= (length warnings) 1)))
      (set-file-modes path #o600)
      (should (equal original (claude-manager-registry-test--bytes path)))
      (should-not (cl-remove-if-not
                   (lambda (f) (string-match-p "\\.tmp" f))
                   (directory-files (claude-manager-registry-test--dir) nil
                                    directory-files-no-dot-files-regexp)))
      ;; Permission fixed: a load that succeeds re-enables saving.
      (should (= 2 (length (claude-manager-registry-load))))
      (claude-manager-registry-save other)
      (should (equal '("zz")
                     (mapcar #'claude-manager-session-id
                             (claude-manager-registry-load)))))))

;;; Atomic writes

(ert-deftest claude-manager-registry-failed-rename-keeps-previous-file-intact ()
  (claude-manager-registry-test--with-file
    (let ((path (claude-manager-registry-test--path)))
      (claude-manager-registry-save (claude-manager-registry-test--sample))
      (let ((before (claude-manager-registry-test--bytes path)))
        (cl-letf (((symbol-function 'rename-file)
                   (lambda (&rest _) (error "Simulated rename failure"))))
          (let ((err (should-error (claude-manager-registry-save
                                    (list (claude-manager-registry-test--session
                                           "e9" :dir "/zzz"))))))
            (should (string-match-p "Simulated" (format "%S" err)))))
        (should (equal before (claude-manager-registry-test--bytes path)))))))

(ert-deftest claude-manager-registry-failed-first-save-leaves-no-registry-file ()
  (claude-manager-registry-test--with-file
    (cl-letf (((symbol-function 'rename-file)
               (lambda (&rest _) (error "Simulated rename failure"))))
      (let ((err (should-error (claude-manager-registry-save
                                (claude-manager-registry-test--sample)))))
        (should (string-match-p "Simulated" (format "%S" err)))))
    (should-not (file-exists-p (claude-manager-registry-test--path)))))

(ert-deftest claude-manager-registry-stale-temp-file-is-ignored-on-load ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-save (claude-manager-registry-test--sample))
    (let ((stale (expand-file-name "sessions.eld.tmp123"
                                   (claude-manager-registry-test--dir))))
      (claude-manager-registry-test--write stale "(:version 1 :sessions (")
      (claude-manager-registry-test--capturing-warnings warnings
        (should (= 2 (length (claude-manager-registry-load))))
        (should (null warnings)))
      (should-not (claude-manager-registry-test--bad-files)))))

(ert-deftest claude-manager-registry-unwritable-directory-signals-and-keeps-file ()
  (claude-manager-registry-test--with-file
    (when (zerop (user-uid)) (ert-skip "root ignores directory permissions"))
    (let ((path (claude-manager-registry-test--path))
          (dir (claude-manager-registry-test--dir)))
      (claude-manager-registry-save (claude-manager-registry-test--sample))
      (let ((before (claude-manager-registry-test--bytes path)))
        (set-file-modes dir #o555)
        (unwind-protect
            (should-error (claude-manager-registry-save
                           (list (claude-manager-registry-test--session
                                  "e9" :dir "/zzz"))))
          (set-file-modes dir #o755))
        (should (equal before (claude-manager-registry-test--bytes path)))))))

;;; Loaded state

(ert-deftest claude-manager-registry-loaded-sessions-are-dead-and-keep-names-and-tags ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-save (claude-manager-registry-test--sample))
    (let* ((sessions (claude-manager-registry-load))
           (s (cl-find "e2" sessions :key #'claude-manager-session-id
                       :test #'equal)))
      (should (= 2 (length sessions)))
      (dolist (x sessions)
        (should (eq 'dead (claude-manager-session-state x))))
      (should (equal "diseño-estados" (claude-manager-session-name s)))
      (should (equal '("dos" "sub") (claude-manager-session-tags s))))
    (let ((s1 (cl-find "e1" (claude-manager-registry-load)
                       :key #'claude-manager-session-id :test #'equal)))
      (should (member "urgente" (claude-manager-session-tags s1))))))

(ert-deftest claude-manager-registry-state-is-not-persisted ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-save (claude-manager-registry-test--sample))
    (let ((text (with-temp-buffer
                  (insert-file-contents (claude-manager-registry-test--path))
                  (buffer-string))))
      (should-not (string-match-p ":state" text))
      (should-not (string-match-p "working" text)))))

(ert-deftest claude-manager-registry-automatic-title-survives-restart ()
  (claude-manager-registry-test--with-file
    (claude-manager-registry-save
     (list (claude-manager-registry-test--session
            "e1" :claude-session-id "c1" :dir "/a" :name nil
            :title "Diseño automático" :created 1.0)))
    (let ((s (car (claude-manager-registry-load))))
      (should (equal "Diseño automático" (claude-manager-session-title s)))
      (should (null (claude-manager-session-name s))))))

;;; Cross-process

(ert-deftest claude-manager-registry-data-survives-across-emacs-processes ()
  :tags '(:integration)
  (claude-manager-registry-test--with-file
    (let* ((repo (expand-file-name ".." claude-manager-test-dir))
           (emacs (expand-file-name invocation-name invocation-directory))
           (path (claude-manager-registry-test--path))
           (out (expand-file-name "out.eld" claude-manager-test-root))
           (save-script (expand-file-name "save.el" claude-manager-test-root))
           (load-script (expand-file-name "load.el" claude-manager-test-root))
           (expected '(("e1" "c1" "/home/u/uno" nil "Titulo ñandú 日本"
                        ("uno" "urgente") 1700000000.5)
                       ("e2" "c2" "/home/u/dos" "diseño-estados" nil
                        ("dos") 1700000100.25))))
      (claude-manager-registry-test--write
       save-script
       (concat
        (format "(setq claude-manager-registry-file %S)\n" path)
        (format "(claude-manager-registry-save\n (mapcar (lambda (f) (make-claude-manager-session :id (nth 0 f) :claude-session-id (nth 1 f) :dir (nth 2 f) :name (nth 3 f) :title (nth 4 f) :tags (nth 5 f) :created (nth 6 f) :state 'working))\n '%S))\n"
                expected)))
      (claude-manager-registry-test--write
       load-script
       (concat
        (format "(setq claude-manager-registry-file %S)\n" path)
        (format "(let ((coding-system-for-write 'utf-8-unix))
  (write-region
   (prin1-to-string
    (cons (mapcar #'claude-manager-session-state (claude-manager-registry-load))
          (sort (mapcar (lambda (s) (list (claude-manager-session-id s) (claude-manager-session-claude-session-id s) (claude-manager-session-dir s) (claude-manager-session-name s) (claude-manager-session-title s) (claude-manager-session-tags s) (claude-manager-session-created s)))
                        (claude-manager-registry-load))
                (lambda (a b) (string< (car a) (car b))))))
   nil %S nil 'silent))\n" out)))
      (dolist (script (list save-script load-script))
        (let ((status (call-process emacs nil nil nil "-Q" "--batch"
                                    "-L" repo "-l" "claude-manager-registry"
                                    "-l" script)))
          (should (eql 0 status))))
      (let ((result (with-temp-buffer
                      (let ((coding-system-for-read 'utf-8-unix))
                        (insert-file-contents out))
                      (read (current-buffer)))))
        (should (equal '(dead dead) (car result)))
        (should (equal expected (cdr result)))))))

(provide 'claude-manager-registry-test)
(ert-deftest claude-manager-registry-does-not-persist-tool-subagents-or-context ()
  (claude-manager-registry-test--with-file
    (let* ((plain (claude-manager-registry-test--session
                   "r1" :claude-session-id "c1" :dir "/home/u/p" :tags '("p")
                   :created 1.0 :state 'working))
           (rich (claude-manager-registry-test--session
                  "r1" :claude-session-id "c1" :dir "/home/u/p" :tags '("p")
                  :created 1.0 :state 'working
                  :tool "Bash" :subagents '("a1") :context 40
                  :context-window 200000 :pending-tasks 2))
           (file (claude-manager-registry-test--path))
           (other (expand-file-name "other.eld" (claude-manager-registry-test--dir))))
      (claude-manager-registry-save (list plain))
      (let ((claude-manager-registry-file other))
        (claude-manager-registry-save (list rich)))
      (should (equal (claude-manager-registry-test--bytes file)
                     (claude-manager-registry-test--bytes other)))
      (let ((loaded (car (let ((claude-manager-registry-file other))
                           (claude-manager-registry-load)))))
        (should-not (claude-manager-session-tool loaded))
        (should-not (claude-manager-session-subagents loaded))
        (should-not (claude-manager-session-context loaded))
        (should-not (claude-manager-session-context-window loaded))
        (should-not (claude-manager-session-pending-tasks loaded))))))

;;; claude-manager-registry-test.el ends here

;;; Remote sessions (task 6.2)

(ert-deftest claude-manager-registry-roundtrip-keeps-a-tramp-directory ()
  "T74: a /ssh:HOST:PATH :dir, name and tags survive save and load; :version stays 1."
  (claude-manager-registry-test--with-file
    (let ((s (claude-manager-registry-test--session
              "r1" :claude-session-id "c1"
              :dir "/ssh:mac:/Users/hector/proyecto" :name "api"
              :tags '("proyecto" "lisp") :created 1700000000.0 :state 'idle)))
      (claude-manager-registry-save (list s))
      (let ((data (with-temp-buffer
                    (let ((coding-system-for-read 'utf-8))
                      (insert-file-contents (claude-manager-registry-test--path)))
                    (read (current-buffer)))))
        (should (equal 1 (plist-get data :version))))
      (let ((loaded (claude-manager-registry-load)))
        (should (= 1 (length loaded)))
        (should (equal (claude-manager-registry-test--fields s)
                       (claude-manager-registry-test--fields (car loaded))))
        (should (eq 'dead (claude-manager-session-state (car loaded))))))))

(ert-deftest claude-manager-registry-does-not-persist-the-lost-connection-mark ()
  "T73: the lost-connection mark is not saved, and a loaded session is unmarked."
  (claude-manager-registry-test--with-file
    (let ((s (claude-manager-registry-test--session
              "r1" :claude-session-id "c1" :dir "/ssh:mac:/x" :tags nil
              :created 1.0 :state 'dead)))
      (setf (claude-manager-session-lost-connection s) t)
      (claude-manager-registry-save (list s))
      (let ((data (with-temp-buffer
                    (let ((coding-system-for-read 'utf-8))
                      (insert-file-contents (claude-manager-registry-test--path)))
                    (read (current-buffer)))))
        (should (equal 1 (plist-get data :version)))
        (should-not (string-match-p
                     "lost-connection"
                     (prin1-to-string data)))
        (should-not (plist-member (car (plist-get data :sessions))
                                  :lost-connection)))
      (should-not (claude-manager-session-lost-connection
                   (car (claude-manager-registry-load)))))))
