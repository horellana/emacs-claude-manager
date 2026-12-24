;;; claude-manager-naming-test.el --- Tests for tags and names  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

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

(defun claude-manager-naming-test--title (path)
  "Title of the transcript at PATH, through the combined reader."
  (plist-get (claude-manager-naming-read-transcript path) :title))

(defun claude-manager-naming-test--usage (path)
  "Usage plist of the transcript at PATH, through the combined reader."
  (plist-get (claude-manager-naming-read-transcript path) :usage))

(defun claude-manager-naming-test--usage-line (input &optional cache-creation cache-read sidechain)
  "One main (or SIDECHAIN) assistant transcript line with the given usage."
  (format "{\"type\":\"assistant\",\"isSidechain\":%s,\"message\":{\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":%d,\"cache_creation_input_tokens\":%d,\"cache_read_input_tokens\":%d,\"output_tokens\":5}}}\n"
          (if sidechain "true" "false") input (or cache-creation 0) (or cache-read 0)))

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
                 (claude-manager-naming-test--title
                  (claude-manager-naming-test--fixture "single-title.jsonl")))))

(ert-deftest claude-manager-naming-title-last-of-several-is-returned ()
  (should (equal "Titulo final"
                 (claude-manager-naming-test--title
                  (claude-manager-naming-test--fixture "several-titles.jsonl")))))

(ert-deftest claude-manager-naming-title-absent-is-nil ()
  (should-not (claude-manager-naming-test--title
               (claude-manager-naming-test--fixture "no-title.jsonl"))))

(ert-deftest claude-manager-naming-title-missing-file-is-nil-without-error ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-test--title
                 (expand-file-name "nope.jsonl" claude-manager-test-root)))))

(ert-deftest claude-manager-naming-title-unreadable-file-is-nil-without-error ()
  (claude-manager-test-with-env
    (when (zerop (user-uid)) (ert-skip "root can read any file"))
    (let ((f (claude-manager-naming-test--tmpfile
              (claude-manager-naming-test--title-line "Oculto"))))
      (set-file-modes f #o000)
      (unwind-protect
          (should-not (claude-manager-naming-test--title f))
        (set-file-modes f #o600)))))

(ert-deftest claude-manager-naming-title-empty-file-is-nil ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-test--title
                 (claude-manager-naming-test--tmpfile "")))))

(ert-deftest claude-manager-naming-title-broken-json-lines-are-nil ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-test--title
                 (claude-manager-naming-test--tmpfile
                  "{not json\n{\"type\":\"ai-title\",\"aiTitle\":\nplain garbage\n[1,2\n")))))

(ert-deftest claude-manager-naming-title-non-string-or-empty-is-nil ()
  (claude-manager-test-with-env
    (dolist (line '("{\"type\":\"ai-title\",\"aiTitle\":42}\n"
                    "{\"type\":\"ai-title\",\"aiTitle\":null}\n"
                    "{\"type\":\"ai-title\",\"aiTitle\":[\"x\"]}\n"
                    "{\"type\":\"ai-title\",\"aiTitle\":\"\"}\n"
                    "{\"type\":\"ai-title\"}\n"))
      (should-not (claude-manager-naming-test--title
                   (claude-manager-naming-test--tmpfile line))))))

(ert-deftest claude-manager-naming-title-directory-path-is-nil ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-test--title
                 (claude-manager-naming-test--dir "adir")))))

(ert-deftest claude-manager-naming-title-only-before-the-2-mib-window-is-nil ()
  (claude-manager-test-with-env
    (let ((text (concat (claude-manager-test-title-line "Viejo")
                        (claude-manager-test-attachments 2200000))))
      (should (> (string-bytes text) claude-manager-test-transcript-window))
      (should-not (claude-manager-naming-test--title
                   (claude-manager-naming-test--tmpfile text))))))

(ert-deftest claude-manager-naming-title-in-tail-found-despite-mid-line-multibyte-window ()
  (claude-manager-test-with-env
    ;; Lines of 3-byte chars: the 2 MiB window starts inside a line and,
    ;; depending on alignment, inside a character.
    (let (mid-char)
      (dolist (pad '("" "a" "ab"))
        (let* ((filler (concat pad (make-string 997 ?日) "\n"))
               (text (concat (claude-manager-test-title-line "Viejo")
                             (apply #'concat (make-list 750 filler))
                             (claude-manager-test-title-line "Reciente")
                             (apply #'concat (make-list 5 filler))))
               (bytes (encode-coding-string text 'utf-8))
               (start (- (length bytes) claude-manager-test-transcript-window)))
          (should (> start 0))
          (when (= #x80 (logand (aref bytes start) #xC0)) (setq mid-char t))
          (should (equal "Reciente"
                         (claude-manager-naming-test--title
                          (claude-manager-naming-test--tmpfile text))))))
      ;; At least one alignment really cut a character in half.
      (should mid-char))))

(ert-deftest claude-manager-naming-title-with-non-ascii-is-decoded ()
  (should (equal "Diseño de estados 日本"
                 (claude-manager-naming-test--title
                  (claude-manager-naming-test--fixture "non-ascii-title.jsonl")))))

(ert-deftest claude-manager-naming-title-partial-last-line-is-ignored ()
  (claude-manager-test-with-env
    (let ((text (concat (claude-manager-naming-test--title-line "Completo")
                        "{\"type\":\"ai-title\",\"aiTitle\":\"Nue")))
      (should (equal "Completo"
                     (claude-manager-naming-test--title
                      (claude-manager-naming-test--tmpfile text)))))))

;;; Transcript reader: usage

(ert-deftest claude-manager-naming-reader-returns-title-and-last-main-usage-in-one-read ()
  (let* ((r (claude-manager-naming-read-transcript
             (claude-manager-naming-test--fixture "usage-main.jsonl")))
         (u (plist-get r :usage)))
    (should (equal "Titulo con uso" (plist-get r :title)))
    (should (= 50000 (plist-get u :tokens)))
    (should (equal "claude-opus-5-5" (plist-get u :requested-model)))
    (should (equal "claude-opus-5-5" (plist-get u :model)))))

(ert-deftest claude-manager-naming-reader-ignores-sidechain-entries-after-the-main-one ()
  (let ((r (claude-manager-naming-read-transcript
            (claude-manager-naming-test--fixture "usage-sidechain-last.jsonl"))))
    (should (= 50000 (plist-get (plist-get r :usage) :tokens)))
    (should (equal "Titulo con uso" (plist-get r :title)))))

(ert-deftest claude-manager-naming-reader-gives-no-usage-for-sidechain-only-transcript ()
  (should-not (claude-manager-naming-test--usage
               (claude-manager-naming-test--fixture "usage-sidechain-only.jsonl"))))

(ert-deftest claude-manager-naming-reader-gives-no-usage-without-usage-entries-but-keeps-title ()
  (let ((r (claude-manager-naming-read-transcript
            (claude-manager-naming-test--fixture "single-title.jsonl"))))
    (should (equal "Unico titulo" (plist-get r :title)))
    (should-not (plist-get r :usage))))

(ert-deftest claude-manager-naming-reader-skips-a-truncated-last-line ()
  (should (= 50000
             (plist-get (claude-manager-naming-test--usage
                         (claude-manager-naming-test--fixture "usage-truncated.jsonl"))
                        :tokens))))

(ert-deftest claude-manager-naming-reader-missing-file-or-directory-gives-nothing-without-error ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-read-transcript
                 (expand-file-name "nope.jsonl" claude-manager-test-root)))
    (should-not (claude-manager-naming-read-transcript
                 (claude-manager-naming-test--dir "adir")))))

(ert-deftest claude-manager-naming-reader-usage-before-the-tail-window-is-not-found ()
  (claude-manager-test-with-env
    (let ((text (concat (claude-manager-test-main-line 1000)
                        (claude-manager-test-attachments 2200000))))
      (should (> (string-bytes text) claude-manager-test-transcript-window))
      (should-not (claude-manager-naming-test--usage
                   (claude-manager-naming-test--tmpfile text))))))

(defun claude-manager-naming-test--tokens (text)
  "Main usage tokens the reader finds in a transcript with TEXT, or nil."
  (plist-get (claude-manager-naming-test--usage
              (claude-manager-naming-test--tmpfile text))
             :tokens))

(ert-deftest claude-manager-naming-reader-finds-usage-behind-a-large-attachment-after-the-reply ()
  (claude-manager-test-with-env
    (let* ((text (concat (claude-manager-test-title-line "Con adjuntos")
                         (claude-manager-test-main-line 50000)
                         (claude-manager-test-attachments 100000)
                         (claude-manager-test-attachments 20000)))
           (r (claude-manager-naming-read-transcript
               (claude-manager-naming-test--tmpfile text))))
      (should (equal 50000 (plist-get (plist-get r :usage) :tokens)))
      (should (equal "Con adjuntos" (plist-get r :title))))))

(ert-deftest claude-manager-naming-reader-never-uses-the-line-cut-by-the-window-start ()
  (claude-manager-test-with-env
    (dolist (offset '(0 1 2))
      ;; Only the cut line has usage: nothing is found.
      (should-not (claude-manager-naming-test--tokens
                   (claude-manager-test-straddling-transcript 999 offset "")))
      ;; A later main line wins.
      (should (equal 111 (claude-manager-naming-test--tokens
                      (claude-manager-test-straddling-transcript
                       999 offset (claude-manager-test-main-line 111))))))))

(ert-deftest claude-manager-naming-reader-finds-a-line-two-bytes-after-the-window-start ()
  (claude-manager-test-with-env
    (let* ((first-lines (concat "x\n" (claude-manager-test-main-line 111)))
           (text (concat "zzzz" first-lines
                         (claude-manager-test-attachments
                          (- claude-manager-test-transcript-window
                             (string-bytes first-lines))))))
      (should (= (+ 4 claude-manager-test-transcript-window) (string-bytes text)))
      (should (equal 111 (claude-manager-naming-test--tokens text))))))

(ert-deftest claude-manager-naming-reader-finds-a-line-right-after-a-window-that-starts-on-a-newline ()
  (claude-manager-test-with-env
    (let* ((first-lines (concat "\n" (claude-manager-test-main-line 111)))
           (text (concat "zzzz" first-lines
                         (claude-manager-test-attachments
                          (- claude-manager-test-transcript-window
                             (string-bytes first-lines))))))
      (should (= (+ 4 claude-manager-test-transcript-window) (string-bytes text)))
      (should (equal 111 (claude-manager-naming-test--tokens text))))))

(ert-deftest claude-manager-naming-reader-ignores-nested-assistant-text-in-other-entries ()
  (claude-manager-test-with-env
    (let ((text (concat (claude-manager-test-main-line 111)
                        (claude-manager-test-progress-line 7777)
                        "{\"type\":\"attachment\",\"content\":\"\\\"type\\\":\\\"assistant\\\"\"}\n"
                        (claude-manager-test-attachments 100000))))
      (should (equal 111 (claude-manager-naming-test--tokens text))))))

(ert-deftest claude-manager-naming-reader-keeps-title-and-last-usage-among-many-entries ()
  (claude-manager-test-with-env
    (let* ((mains (mapconcat #'claude-manager-test-main-line
                             (number-sequence 1 100) ""))
           (attachment (claude-manager-test-attachments 100000))
           (before (claude-manager-naming-read-transcript
                    (claude-manager-naming-test--tmpfile
                     (concat (claude-manager-test-title-line "Antes")
                             mains attachment))))
           (after (claude-manager-naming-read-transcript
                   (claude-manager-naming-test--tmpfile
                    (concat mains (claude-manager-test-title-line "Despues")
                            attachment)))))
      (should (equal "Antes" (plist-get before :title)))
      (should (equal 100 (plist-get (plist-get before :usage) :tokens)))
      (should (equal "Despues" (plist-get after :title)))
      (should (equal 100 (plist-get (plist-get after :usage) :tokens))))))

(ert-deftest claude-manager-naming-reader-treats-missing-is-sidechain-as-main ()
  (claude-manager-test-with-env
    (let ((text (concat "{\"type\":\"assistant\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":777}}}\n")))
      (should (= 777 (plist-get (claude-manager-naming-test--usage
                                 (claude-manager-naming-test--tmpfile text))
                                :tokens))))))

(ert-deftest claude-manager-naming-reader-counts-missing-cache-fields-as-zero ()
  (claude-manager-test-with-env
    (let ((text "{\"type\":\"assistant\",\"isSidechain\":false,\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":1234,\"output_tokens\":99}}}\n"))
      (should (= 1234 (plist-get (claude-manager-naming-test--usage
                                  (claude-manager-naming-test--tmpfile text))
                                 :tokens))))))

(ert-deftest claude-manager-naming-reader-takes-requested-model-and-model-separately ()
  (let ((u (claude-manager-naming-test--usage
            (claude-manager-naming-test--fixture "usage-1m.jsonl"))))
    (should (= 500000 (plist-get u :tokens)))
    (should (equal "claude-opus-5-5[1m]" (plist-get u :requested-model)))
    (should (equal "claude-opus-5-5" (plist-get u :model))))
  (claude-manager-test-with-env
    (let ((text "{\"type\":\"assistant\",\"isSidechain\":false,\"requestedModel\":null,\"message\":{\"model\":\"claude-x\",\"usage\":{\"input_tokens\":5}}}\n"))
      (let ((u (claude-manager-naming-test--usage
                (claude-manager-naming-test--tmpfile text))))
        (should-not (plist-get u :requested-model))
        (should (equal "claude-x" (plist-get u :model)))))))

(ert-deftest claude-manager-naming-reader-skips-synthetic-zero-usage-entries ()
  (let ((u (claude-manager-naming-test--usage
            (claude-manager-naming-test--fixture "usage-synthetic-last.jsonl"))))
    (should (= 50000 (plist-get u :tokens)))
    (should (equal "claude-opus-5-5" (plist-get u :model)))))

;;; Transcript reader: what it opens

(ert-deftest claude-manager-naming-reader-returns-promptly-for-a-fifo-and-a-link-to-one ()
  "In a child Emacs under a hard timeout: opening a FIFO never returns."
  :tags '(:integration)
  (claude-manager-test-with-env
    (let* ((dir (claude-manager-naming-test--dir "fifo"))
           (fifo (expand-file-name "pipe.jsonl" dir))
           (link (expand-file-name "link.jsonl" dir)))
      (should (eql 0 (call-process "mkfifo" nil nil nil fifo)))
      (should (eq ?p (aref (file-attribute-modes (file-attributes fifo)) 0)))
      (make-symbolic-link fifo link)
      (with-temp-buffer
        (let* ((form (format "(progn (require 'claude-manager-naming)
  (message \"CONTROL: %%S\" (plist-get (claude-manager-naming-read-transcript %S) :title))
  (message \"FIFO: %%S\" (claude-manager-naming-read-transcript %S))
  (message \"LINK: %%S\" (claude-manager-naming-read-transcript %S)))"
                             (claude-manager-naming-test--fixture "single-title.jsonl")
                             fifo link))
               (status (call-process
                        "timeout" nil t nil "-k" "2" "10"
                        (expand-file-name invocation-name invocation-directory)
                        "-Q" "--batch"
                        "-L" (directory-file-name
                              (expand-file-name ".." claude-manager-test-dir))
                        "--eval" form))
               (output (buffer-string)))
          (ert-info ((format "child output: %s" output))
            (should (eql 0 status))
            (should (string-match-p "^CONTROL: \"Unico titulo\"$" output))
            (should (string-match-p "^FIFO: nil$" output))
            (should (string-match-p "^LINK: nil$" output))))))))

(defun claude-manager-naming-test--read-watching (regexp path)
  "Read the transcript at PATH with a file name handler for names like REGEXP.
The handler records the operation and signals.  Return (RESULT . OPERATIONS)."
  (let* ((operations nil)
         (handler (lambda (operation &rest _)
                    (push operation operations)
                    (error "File name handler called for %s" operation)))
         (result (let ((file-name-handler-alist (list (cons regexp handler))))
                   (claude-manager-naming-read-transcript path))))
    (cons result (nreverse operations))))

(ert-deftest claude-manager-naming-reader-calls-no-file-name-handler-for-a-remote-looking-path ()
  (let ((read (claude-manager-naming-test--read-watching "\\`/ssh:" "/ssh:h:/x.jsonl")))
    (should-not (cdr read))
    (should-not (car read))))

(ert-deftest claude-manager-naming-reader-takes-a-name-that-a-handler-matches-literally ()
  (claude-manager-test-with-env
    (let* ((file (claude-manager-naming-test--tmpfile
                  (claude-manager-naming-test--title-line "Literal")))
           (read (claude-manager-naming-test--read-watching
                  (concat "\\`" (regexp-quote file) "\\'") file)))
      (should-not (cdr read))
      (should (equal "Literal" (plist-get (car read) :title))))))

(defun claude-manager-naming-test--link (target)
  "Return a new symbolic link to TARGET, named like a transcript."
  (let ((link (expand-file-name "link.jsonl"
                                (claude-manager-naming-test--dir "links"))))
    (make-symbolic-link target link)
    link))

(ert-deftest claude-manager-naming-reader-follows-a-symbolic-link-to-a-transcript ()
  (claude-manager-test-with-env
    (let ((r (claude-manager-naming-read-transcript
              (claude-manager-naming-test--link
               (claude-manager-naming-test--fixture "usage-main.jsonl")))))
      (should (equal "Titulo con uso" (plist-get r :title)))
      (should (equal 50000 (plist-get (plist-get r :usage) :tokens))))))

(ert-deftest claude-manager-naming-reader-reads-the-end-of-a-large-transcript-behind-a-symbolic-link ()
  (claude-manager-test-with-env
    (let ((text (concat (claude-manager-test-attachments 2200000)
                        (claude-manager-test-title-line "At the end"))))
      (should (> (string-bytes text) claude-manager-test-transcript-window))
      (should (equal "At the end"
                     (claude-manager-naming-test--title
                      (claude-manager-naming-test--link
                       (claude-manager-naming-test--tmpfile text))))))))

(ert-deftest claude-manager-naming-reader-gives-nothing-for-a-dangling-symbolic-link ()
  (claude-manager-test-with-env
    (should-not (claude-manager-naming-read-transcript
                 (claude-manager-naming-test--link
                  (expand-file-name "gone.jsonl" claude-manager-test-root))))))

;;; Context percentage

(defun claude-manager-naming-test--pct (tokens &optional requested model)
  (claude-manager-naming-context-percent
   (list :tokens tokens :requested-model requested :model model)))

(ert-deftest claude-manager-naming-context-percent-uses-the-1m-default-window ()
  (should (= 5 (claude-manager-naming-test--pct 50000 nil "claude-opus-5-5"))))

(ert-deftest claude-manager-naming-context-percent-rounds-to-nearest ()
  (should (= 50 (claude-manager-naming-test--pct 504999 nil "m")))
  (should (= 51 (claude-manager-naming-test--pct 505001 nil "m")))
  (should (= 0 (claude-manager-naming-test--pct 1 nil "m"))))

(ert-deftest claude-manager-naming-context-percent-is-clamped-to-0-100 ()
  (should (= 100 (claude-manager-naming-test--pct 1250000 nil "m")))
  (should (= 25 (claude-manager-naming-test--pct 250000 nil "m")))
  (should (= 0 (claude-manager-naming-test--pct 0 nil "m"))))

(ert-deftest claude-manager-naming-context-window-1m-requested-model-gives-a-1m-window ()
  (should (= 50 (claude-manager-naming-test--pct 500000 "claude-opus-5-5[1m]" "claude-opus-5-5")))
  (should (= 1000000 (claude-manager-naming-context-window
                      (list :tokens 1 :requested-model "claude-opus-5-5[1m]")))))

(ert-deftest claude-manager-naming-context-window-falls-back-to-the-model-without-requested-model ()
  (should (= 1000000 (claude-manager-naming-context-window
                      (list :tokens 1 :requested-model nil :model "x[1m]")))))

(ert-deftest claude-manager-naming-context-window-uses-default-when-nothing-matches-and-first-match-wins ()
  (should (= 1000000 (claude-manager-naming-context-window
                      (list :tokens 1 :requested-model "plain" :model "plain"))))
  (let ((claude-manager-context-window-default 100000))
    (should (= 50 (claude-manager-naming-test--pct 50000 "plain" "plain"))))
  (let ((claude-manager-context-windows '(("opus" . 500000) ("claude" . 300000))))
    (should (= 500000 (claude-manager-naming-context-window
                       (list :tokens 1 :requested-model "claude-opus-5-5"))))))

(ert-deftest claude-manager-naming-context-percent-is-nil-without-usable-data ()
  (should-not (claude-manager-naming-context-percent nil))
  (should-not (claude-manager-naming-context-percent
               (list :tokens "50000" :model "m")))
  (should-not (claude-manager-naming-context-percent (list :model "m")))
  (dolist (bad '(0 "x" nil -5))
    (let ((claude-manager-context-window-default bad))
      (should-not (condition-case err
                      (claude-manager-naming-test--pct 100 nil "m")
                    (error (list 'signaled err)))))))

(ert-deftest claude-manager-naming-context-window-defaults-are-the-documented-ones ()
  (let ((windows (default-value 'claude-manager-context-windows)))
    (should (equal '("\\[1m\\]" . 1000000) (car windows)))
    (dolist (entry (cdr windows))
      (should (= 200000 (cdr entry)))))
  (should (= 1000000 (default-value 'claude-manager-context-window-default)))
  (should (custom-variable-p 'claude-manager-context-windows))
  (should (custom-variable-p 'claude-manager-context-window-default)))

(defun claude-manager-naming-test--window (model)
  "The window of MODEL under the default options."
  (let ((claude-manager-context-windows
         (default-value 'claude-manager-context-windows))
        (claude-manager-context-window-default
         (default-value 'claude-manager-context-window-default)))
    (claude-manager-naming-context-window
     (list :tokens 1 :requested-model model :model model))))

(ert-deftest claude-manager-naming-older-models-have-a-200k-window-by-default ()
  "C22: Claude 3, Haiku 4.5, and Opus and Sonnet 4, 4.1 and 4.5, dated or not."
  (dolist (model (append
                  '("claude-3-opus-20240229" "claude-3-5-sonnet-20241022"
                    "claude-3-7-sonnet-latest" "claude-3-haiku-20240307"
                    "claude-haiku-4-5" "claude-haiku-4-5-20251001"
                    ;; Bedrock and Vertex names.
                    "us.anthropic.claude-sonnet-4-5-20250929-v1:0"
                    "claude-opus-4-1@20250805")
                  (cl-loop for family in '("opus" "sonnet")
                           nconc (mapcar (lambda (version)
                                           (format "claude-%s-%s" family version))
                                         '("4" "4-20250514" "4-1" "4-1-20250805"
                                           "4-5" "4-5-20250929")))))
    (ert-info (model)
      (should (= 200000 (claude-manager-naming-test--window model)))))
  (should (= 25 (claude-manager-naming-test--pct 50000 nil "claude-haiku-4-5"))))

(ert-deftest claude-manager-naming-current-and-unknown-models-have-a-1m-window-by-default ()
  "C23: later versions, bare aliases and unknown names."
  (dolist (model '("claude-opus-5-5" "claude-haiku-5" "claude-sonnet-5"
                   "claude-opus-4-6" "claude-sonnet-4-6" "claude-opus-4-7"
                   "opus" "some-unknown-model"))
    (ert-info (model)
      (should (= 1000000 (claude-manager-naming-test--window model))))))

(ert-deftest claude-manager-naming-the-1m-mark-wins-over-an-older-model-name ()
  "C24: an older model asked for with [1m] has the large window."
  (dolist (model '("claude-sonnet-4-5[1m]" "claude-sonnet-4-20250514[1m]"))
    (ert-info (model)
      (should (= 1000000 (claude-manager-naming-test--window model))))))

(ert-deftest claude-manager-naming-the-4-0-aliases-have-a-200k-window-by-default ()
  "C25."
  (dolist (model '("claude-opus-4-0" "claude-sonnet-4-0"))
    (ert-info (model)
      (should (= 200000 (claude-manager-naming-test--window model))))))

;;; Terminal title cleaning (descriptive-session-names, task 1.1)

(ert-deftest claude-manager-naming-clean-title-drops-the-status-mark-at-the-start ()
  "T1: the idle mark and a spinner glyph are removed, whatever the glyph."
  (should (equal "Fix parser" (claude-manager-naming-clean-title "✳ Fix parser")))
  (should (equal "Fix parser" (claude-manager-naming-clean-title "◑ Fix parser")))
  (should (equal "Fix parser" (claude-manager-naming-clean-title "◐ Fix parser")))
  (should (equal "Lentitud del CI en synapse"
                 (claude-manager-naming-clean-title
                  "✳ Lentitud del CI en synapse"))))

(ert-deftest claude-manager-naming-clean-title-of-nothing-but-a-mark-or-blanks-is-nil ()
  "T2: an empty title, a lone mark, a mark with a space and only blanks give nil."
  (should-not (claude-manager-naming-clean-title ""))
  (should-not (claude-manager-naming-clean-title "✳ "))
  (should-not (claude-manager-naming-clean-title "✳"))
  (should-not (claude-manager-naming-clean-title "   "))
  (should-not (claude-manager-naming-clean-title "✳ \n\t ")))

(ert-deftest claude-manager-naming-clean-title-keeps-a-title-without-a-mark ()
  "T3: with no mark nothing is removed; a letter that is not ASCII is no mark."
  (should (equal "Fix parser" (claude-manager-naming-clean-title "Fix parser")))
  (should (equal "Ñandú roto" (claude-manager-naming-clean-title "Ñandú roto")))
  (should (equal "日本語 notas" (claude-manager-naming-clean-title "日本語 notas")))
  (should (equal "42 cosas" (claude-manager-naming-clean-title "42 cosas"))))

(ert-deftest claude-manager-naming-clean-title-puts-the-title-on-one-line ()
  "T4: newlines, CRLF, tabs and repeated spaces collapse to one space; the ends are trimmed."
  (should (equal "Fix parser"
                 (claude-manager-naming-clean-title "✳ Fix\n  parser\r\n")))
  (should (equal "Fix parser" (claude-manager-naming-clean-title "✳ Fix\tparser")))
  (should (equal "Fix parser" (claude-manager-naming-clean-title "✳    Fix     parser   ")))
  (should (equal "a b c" (claude-manager-naming-clean-title "✳ a\r\nb\n\nc"))))

(ert-deftest claude-manager-naming-clean-title-removes-control-characters ()
  "T4b: C0, DEL and C1 controls are removed (not turned into spaces) from a title."
  (should (equal "ab" (claude-manager-naming-clean-title "✳ a\eb")))
  (should (equal "ab" (claude-manager-naming-clean-title (concat "✳ a" (string 0) "b"))))
  (should (equal "ab" (claude-manager-naming-clean-title (concat "✳ a" (string ?\x7f) "b"))))
  (should (equal "ab" (claude-manager-naming-clean-title (concat "✳ a" (string #x85) "b"))))
  (should (equal "ab" (claude-manager-naming-clean-title (concat "✳ a" (string #x9b) "b")))))

(ert-deftest claude-manager-naming-clean-title-removes-bidirectional-controls ()
  "T4b: the bidi embedding, override and isolate controls are removed."
  (should (equal "ab" (claude-manager-naming-clean-title (concat "✳ a" (string #x202e) "b"))))
  (dolist (c (append (number-sequence #x202a #x202e) (number-sequence #x2066 #x2069)))
    (should (equal "ab" (claude-manager-naming-clean-title
                         (concat "✳ a" (string c) "b"))))))

(ert-deftest claude-manager-naming-clean-title-of-only-controls-is-nil ()
  "T4b: a title that is nothing but removable characters gives nil."
  (should-not (claude-manager-naming-clean-title (concat "✳ " (string #x202e) "\e")))
  (should-not (claude-manager-naming-clean-title (string 0 #x85))))

(ert-deftest claude-manager-naming-clean-title-strips-only-one-mark ()
  "T5: a second mark is part of the title."
  (should (equal "◑ X" (claude-manager-naming-clean-title "✳ ◑ X"))))

(ert-deftest claude-manager-naming-clean-title-of-nil-is-nil-and-does-not-signal ()
  "T5: a nil title is no title."
  (should-not (condition-case err
                  (claude-manager-naming-clean-title nil)
                (error (list 'signaled err)))))

;;; Buffer name (task 1.2)

(defconst claude-manager-naming-test--long-name
  (concat "Lentitud del CI en synapse-platform con un nombre muy largo "
          "que no cabe en sesenta caracteres")
  "A name of more than 60 characters.")

(defun claude-manager-naming-test--name-part (buffer-name place)
  "Return what BUFFER-NAME has after the prefix of PLACE and a space, or nil."
  (let ((prefix (format "*claude-manager:%s* " place)))
    (and (string-prefix-p prefix buffer-name)
         (substring buffer-name (length prefix)))))

(ert-deftest claude-manager-naming-buffer-name-of-a-local-session-without-a-name-is-the-bare-prefix ()
  "T6: no name, or an empty one, leaves *claude-manager:PLACE* with nothing after it."
  (should (equal "*claude-manager:cv-maker*"
                 (claude-manager-naming-buffer-name "cv-maker" nil)))
  (should (equal "*claude-manager:cv-maker*"
                 (claude-manager-naming-buffer-name "cv-maker" ""))))

(ert-deftest claude-manager-naming-buffer-name-appends-the-name-after-the-prefix ()
  "T6: with a name, it follows the prefix after one space."
  (should (equal "*claude-manager:cv-maker* Fix parser"
                 (claude-manager-naming-buffer-name "cv-maker" "Fix parser")))
  (should (equal "*claude-manager:cv-maker* diseño-estados"
                 (claude-manager-naming-buffer-name "cv-maker" "diseño-estados"))))

(ert-deftest claude-manager-naming-buffer-name-of-a-remote-session-carries-the-host ()
  "T7: the place of a remote session is HOST:DIR, with or without a name."
  (should (equal "*claude-manager:mac:synapse-platform*"
                 (claude-manager-naming-buffer-name "mac:synapse-platform" nil)))
  (should (equal "*claude-manager:mac:synapse-platform* Lentitud del CI en synapse"
                 (claude-manager-naming-buffer-name
                  "mac:synapse-platform" "Lentitud del CI en synapse"))))

(ert-deftest claude-manager-naming-buffer-name-puts-a-multiline-name-on-one-line ()
  "T8: newlines and tabs of the name never reach the buffer name."
  (let ((name (claude-manager-naming-buffer-name "cv-maker" "Fix\nparser\r\n\tnow")))
    (should (equal "*claude-manager:cv-maker* Fix parser now" name))
    (should-not (string-match-p "[\n\r\t]" name))))

(ert-deftest claude-manager-naming-buffer-name-cuts-a-long-name-with-an-ellipsis ()
  "T8: a name over 60 characters is cut to 60 (ellipsis included), keeping its start."
  (let* ((long claude-manager-naming-test--long-name)
         (result (claude-manager-naming-buffer-name "cv-maker" long))
         (part (claude-manager-naming-test--name-part result "cv-maker")))
    (should (> (length long) 60))
    (should part)
    (should (<= (length result) (+ (length "*claude-manager:cv-maker* ") 60)))
    (should (string-suffix-p "…" result))
    (should (string-prefix-p (string-remove-suffix "…" part) long))
    (should (> (length part) 40))))

(ert-deftest claude-manager-naming-buffer-name-keeps-a-name-of-exactly-the-limit ()
  "T8: 60 characters fit as they are, without an ellipsis; 61 do not."
  (let* ((sixty (make-string 60 ?x))
         (kept (claude-manager-naming-buffer-name "cv-maker" sixty))
         (cut (claude-manager-naming-buffer-name "cv-maker" (concat sixty "y"))))
    (should (equal (concat "*claude-manager:cv-maker* " sixty) kept))
    (should-not (string-search "…" kept))
    (should (string-suffix-p "…" cut))
    (should (<= (length cut) (+ (length "*claude-manager:cv-maker* ") 60)))))

(ert-deftest claude-manager-naming-buffer-name-cuts-a-long-multiline-name-on-one-line ()
  "T8: a name that is both long and multiline is one line and within the limit."
  (let* ((name (concat "uno\ndos\n" claude-manager-naming-test--long-name))
         (result (claude-manager-naming-buffer-name "cv-maker" name)))
    (should-not (string-match-p "[\n\r]" result))
    (should (<= (length result) (+ (length "*claude-manager:cv-maker* ") 60)))
    (should (string-prefix-p "*claude-manager:cv-maker* uno dos " result))))

(ert-deftest claude-manager-naming-buffer-name-limit-is-a-customizable-length ()
  "T9: `claude-manager-buffer-name-max-length' moves the cut; its default is 60."
  (should (custom-variable-p 'claude-manager-buffer-name-max-length))
  (should (= 60 (default-value 'claude-manager-buffer-name-max-length)))
  (let* ((claude-manager-buffer-name-max-length 10)
         (result (claude-manager-naming-buffer-name "p" "abcdefghijklmnop"))
         (part (claude-manager-naming-test--name-part result "p")))
    (should (<= (length part) 10))
    (should (string-suffix-p "…" part))
    (should (string-prefix-p (string-remove-suffix "…" part) "abcdefghijklmnop"))
    (should (equal "*claude-manager:p* abcdefghij"
                   (let ((claude-manager-buffer-name-max-length 10))
                     (claude-manager-naming-buffer-name "p" "abcdefghij")))))
  (let ((claude-manager-buffer-name-max-length 100))
    (should (equal (concat "*claude-manager:p* " claude-manager-naming-test--long-name)
                   (claude-manager-naming-buffer-name
                    "p" claude-manager-naming-test--long-name)))))

(ert-deftest claude-manager-naming-buffer-name-removes-control-characters-of-a-manual-name ()
  "T4b: a manual name with an escape or a bidi override gets them removed."
  (should (equal "*claude-manager:cv-maker* ab"
                 (claude-manager-naming-buffer-name "cv-maker" "a\eb")))
  (should (equal "*claude-manager:cv-maker* ab"
                 (claude-manager-naming-buffer-name
                  "cv-maker" (concat "a" (string #x202e) "b"))))
  (should (equal "*claude-manager:cv-maker* ab"
                 (claude-manager-naming-buffer-name
                  "cv-maker" (concat "a" (string #x85) "b")))))

(ert-deftest claude-manager-naming-buffer-name-never-matches-the-prefix-of-the-old-terminal-package-buffers ()
  "T10: whatever the name or place, the result does not start with *claude: (the prefix an earlier terminal package recognises), even ignoring case."
  (let ((case-fold-search t))
    (dolist (args '(("cv-maker" nil)
                    ("cv-maker" "")
                    ("cv-maker" "Fix parser")
                    ("cv-maker" "Claude: x")
                    ("mac:synapse-platform" nil)
                    ("mac:synapse-platform" "Lentitud del CI")
                    ("CLAUDE:odd" "Claude: x")))
      (let ((result (apply #'claude-manager-naming-buffer-name args)))
        (should (stringp result))
        (should-not (string-match-p "\\`\\*claude:" result))
        (should (string-prefix-p "*claude-manager:" result))))))

(provide 'claude-manager-naming-test)
;;; claude-manager-naming-test.el ends here
