;;; claude-manager-naming-test.el --- Tests for tags and names  -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-manager-test-helper)
(require 'claude-manager-naming nil t)

(defconst claude-manager-naming-test--fixtures
  (expand-file-name "fixtures/transcripts/" claude-manager-test-dir))

(defun claude-manager-naming-test--fixture (name)
  (expand-file-name name claude-manager-naming-test--fixtures))

(defun claude-manager-naming-test--dir (&rest parts)
  "Create and return a directory under the test root made of PARTS."
  (let ((dir (apply #'expand-file-name
                    (mapconcat #'identity parts "/") (list claude-manager-test-root))))
    (make-directory dir t)
    dir))

(defun claude-manager-naming-test--git (&rest parts)
  "Create a directory PARTS with an empty .git inside; return it."
  (let ((dir (apply #'claude-manager-naming-test--dir parts)))
    (make-directory (expand-file-name ".git" dir) t)
    dir))

(defun claude-manager-naming-test--write (file text)
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region text nil file nil 'silent)
    file))

(defun claude-manager-naming-test--tmpfile (text)
  (claude-manager-naming-test--write
   (expand-file-name "t.jsonl" (claude-manager-naming-test--dir "tr")) text))

(defun claude-manager-naming-test--title-line (title)
  (format "{\"type\":\"ai-title\",\"aiTitle\":%s}\n" (json-serialize title)))

;;; Tags

(ert-deftest claude-manager-naming-tags-root-launch-gives-only-project-name ()
  (claude-manager-test-with-env
    (let ((root (claude-manager-naming-test--git "root")))
      (should (equal '("root") (claude-manager-naming-tags root))))))

(ert-deftest claude-manager-naming-tags-subfolder-adds-its-name ()
  (claude-manager-test-with-env
    (claude-manager-naming-test--git "root")
    (let ((sub (claude-manager-naming-test--dir "root" "sub")))
      (should (equal '("root" "sub") (claude-manager-naming-tags sub))))))

(ert-deftest claude-manager-naming-tags-deep-folder-keeps-root-and-leaf-only ()
  (claude-manager-test-with-env
    (claude-manager-naming-test--git "root")
    (let ((deep (claude-manager-naming-test--dir "root" "a" "b")))
      (should (equal '("root" "b") (claude-manager-naming-tags deep))))))

(ert-deftest claude-manager-naming-tags-outside-project-is-dir-name ()
  (claude-manager-test-with-env
    (let ((dir (claude-manager-naming-test--dir "plain")))
      (should (equal '("plain") (claude-manager-naming-tags dir))))))

(ert-deftest claude-manager-naming-tags-ignore-path-spelling ()
  (claude-manager-test-with-env
    (let ((root (claude-manager-naming-test--git "home" "proj")))
      (claude-manager-naming-test--dir "home" "proj" "sub")
      (let ((expected '("proj" "sub")))
        (should (equal expected (claude-manager-naming-tags
                                 (concat root "/sub/"))))
        (should (equal expected (claude-manager-naming-tags "~/proj/sub")))
        (should (equal expected (claude-manager-naming-tags
                                 (concat root "/other/../sub/./"))))
        (should (equal '("proj") (claude-manager-naming-tags root)))
        (should (equal '("proj") (claude-manager-naming-tags "~/proj/")))))))

(ert-deftest claude-manager-naming-tags-nested-repo-uses-innermost-root ()
  (claude-manager-test-with-env
    (claude-manager-naming-test--git "outer")
    (claude-manager-naming-test--git "outer" "inner")
    (let ((dir (claude-manager-naming-test--dir "outer" "inner" "x")))
      (should (equal '("inner" "x") (claude-manager-naming-tags dir))))))

;;; Effective name

(ert-deftest claude-manager-naming-name-prefers-manual-then-title-then-dir ()
  (let ((s (make-claude-manager-session :id "e" :dir "/home/u/cv-maker/"
                                        :name "manual" :title "auto")))
    (should (equal "manual" (claude-manager-naming-effective-name s)))
    (setf (claude-manager-session-name s) nil)
    (should (equal "auto" (claude-manager-naming-effective-name s)))
    (setf (claude-manager-session-title s) nil)
    (should (equal "cv-maker" (claude-manager-naming-effective-name s)))))

(ert-deftest claude-manager-naming-name-dir-basename-without-trailing-slash ()
  (should (equal "cv-maker"
                 (claude-manager-naming-effective-name
                  (make-claude-manager-session :id "e" :dir "/x/cv-maker")))))

(ert-deftest claude-manager-naming-manual-name-wins-when-title-changes ()
  (let ((s (make-claude-manager-session :id "e" :dir "/x/p" :name "mio"
                                        :title "uno")))
    (should (equal "mio" (claude-manager-naming-effective-name s)))
    (setf (claude-manager-session-title s) "dos")
    (should (equal "mio" (claude-manager-naming-effective-name s)))))

(ert-deftest claude-manager-naming-empty-manual-name-falls-back-to-title ()
  (let ((s (make-claude-manager-session :id "e" :dir "/x/p" :name ""
                                        :title "auto")))
    (should (equal "auto" (claude-manager-naming-effective-name s)))
    (setf (claude-manager-session-title s) nil)
    (should (equal "p" (claude-manager-naming-effective-name s)))))

;;; Title reader

(ert-deftest claude-manager-naming-title-single-ai-title-is-returned ()
  (should (equal "Unico titulo"
                 (claude-manager-naming-read-title
                  (claude-manager-naming-test--fixture "single-title.jsonl")))))

(ert-deftest claude-manager-naming-title-last-of-several-is-returned ()
  (should (equal "Titulo final"
                 (claude-manager-naming-read-title
                  (claude-manager-naming-test--fixture "several-titles.jsonl")))))

(ert-deftest claude-manager-naming-title-absent-is-nil ()
  (should-not (claude-manager-naming-read-title
               (claude-manager-naming-test--fixture "no-title.jsonl"))))

(ert-deftest claude-manager-naming-title-missing-file-is-nil-without-error ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-read-title
                 (expand-file-name "nope.jsonl" claude-manager-test-root)))))

(ert-deftest claude-manager-naming-title-unreadable-file-is-nil-without-error ()
  (claude-manager-test-with-env
    (when (zerop (user-uid)) (ert-skip "root can read any file"))
    (let ((f (claude-manager-naming-test--tmpfile
              (claude-manager-naming-test--title-line "Oculto"))))
      (set-file-modes f #o000)
      (unwind-protect
          (should-not (claude-manager-naming-read-title f))
        (set-file-modes f #o600)))))

(ert-deftest claude-manager-naming-title-empty-file-is-nil ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-read-title
                 (claude-manager-naming-test--tmpfile "")))))

(ert-deftest claude-manager-naming-title-broken-json-lines-are-nil ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-read-title
                 (claude-manager-naming-test--tmpfile
                  "{not json\n{\"type\":\"ai-title\",\"aiTitle\":\nplain garbage\n[1,2\n")))))

(ert-deftest claude-manager-naming-title-non-string-or-empty-is-nil ()
  (claude-manager-test-with-env
    (dolist (line '("{\"type\":\"ai-title\",\"aiTitle\":42}\n"
                    "{\"type\":\"ai-title\",\"aiTitle\":null}\n"
                    "{\"type\":\"ai-title\",\"aiTitle\":[\"x\"]}\n"
                    "{\"type\":\"ai-title\",\"aiTitle\":\"\"}\n"
                    "{\"type\":\"ai-title\"}\n"))
      (should-not (claude-manager-naming-read-title
                   (claude-manager-naming-test--tmpfile line))))))

(ert-deftest claude-manager-naming-title-directory-path-is-nil ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-read-title
                 (claude-manager-naming-test--dir "adir")))))

(ert-deftest claude-manager-naming-title-only-near-start-of-large-file-is-nil ()
  (claude-manager-test-with-env
    (let* ((filler (concat (make-string 200 ?x) "\n"))
           (text (concat (claude-manager-naming-test--title-line "Viejo")
                         (apply #'concat
                                (make-list 600 filler)))))
      (should (> (string-bytes text) (* 100 1024)))
      (should-not (claude-manager-naming-read-title
                   (claude-manager-naming-test--tmpfile text))))))

(ert-deftest claude-manager-naming-title-in-tail-found-despite-mid-line-multibyte-window ()
  (claude-manager-test-with-env
    ;; Lines of 3-byte chars: the 64 KiB window starts inside a line and,
    ;; depending on alignment, inside a character.
    (dolist (pad '("" "a" "ab"))
      (let* ((filler (concat pad (make-string 997 ?日) "\n"))
             (text (concat (claude-manager-naming-test--title-line "Viejo")
                           (apply #'concat (make-list 60 filler))
                           (claude-manager-naming-test--title-line "Reciente")
                           (apply #'concat (make-list 5 filler)))))
        (should (> (string-bytes text) (* 100 1024)))
        (should (equal "Reciente"
                       (claude-manager-naming-read-title
                        (claude-manager-naming-test--tmpfile text))))))))

(ert-deftest claude-manager-naming-title-with-non-ascii-is-decoded ()
  (should (equal "Diseño de estados 日本"
                 (claude-manager-naming-read-title
                  (claude-manager-naming-test--fixture "non-ascii-title.jsonl")))))

(ert-deftest claude-manager-naming-title-partial-last-line-is-ignored ()
  (claude-manager-test-with-env
    (let ((text (concat (claude-manager-naming-test--title-line "Completo")
                        "{\"type\":\"ai-title\",\"aiTitle\":\"Nue")))
      (should (equal "Completo"
                     (claude-manager-naming-read-title
                      (claude-manager-naming-test--tmpfile text)))))))

(provide 'claude-manager-naming-test)
;;; claude-manager-naming-test.el ends here
