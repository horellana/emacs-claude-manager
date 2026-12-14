;;; claude-manager-naming.el --- Tags and names for sessions  -*- lexical-binding: t; -*-

;;; Commentary:

;; Project tags (via project.el), the effective display name of a session and
;; a best-effort reader for the `ai-title' entry of a Claude Code transcript.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'project)
(require 'claude-manager-model)

(defconst claude-manager-naming--tail-bytes (* 64 1024)
  "How many bytes at the end of a transcript are searched for a title.")

(defun claude-manager-naming--leaf (dir)
  "Return the last component of directory name DIR."
  (file-name-nondirectory (directory-file-name dir)))

(defun claude-manager-naming-tags (dir)
  "Return the tags for a session launched in DIR.
The project root name, plus the name of DIR when it is not the root.
Outside a project, only the name of DIR."
  (let* ((dir (directory-file-name (expand-file-name dir)))
         (project (project-current nil dir))
         (root (and project
                    (directory-file-name
                     (expand-file-name (project-root project))))))
    (if (and root (not (equal root dir)))
        (list (claude-manager-naming--leaf root)
              (claude-manager-naming--leaf dir))
      (list (claude-manager-naming--leaf (or root dir))))))

(defun claude-manager-naming-effective-name (session)
  "Return the name to show for SESSION: manual name, title, or directory name."
  (let ((name (claude-manager-session-name session))
        (title (claude-manager-session-title session)))
    (cond ((and (stringp name) (not (string-empty-p name))) name)
          ((and (stringp title) (not (string-empty-p title))) title)
          (t (claude-manager-naming--leaf
              (or (claude-manager-session-dir session) ""))))))

(defun claude-manager-naming--line-title (line)
  "Return the non-empty `ai-title' string in the JSON LINE, or nil."
  (ignore-errors
    (let ((obj (json-parse-string line :object-type 'alist)))
      (when (equal (alist-get 'type obj) "ai-title")
        (let ((title (alist-get 'aiTitle obj)))
          (and (stringp title) (not (string-empty-p title)) title))))))

(defun claude-manager-naming-read-title (transcript-path)
  "Return the last `ai-title' in the tail of TRANSCRIPT-PATH, or nil.
Best effort: never signals."
  (ignore-errors
    (let* ((size (file-attribute-size (file-attributes transcript-path)))
           (start (max 0 (- size claude-manager-naming--tail-bytes)))
           (lines
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally transcript-path nil start size)
              (split-string (buffer-string) "\n" t))))
      ;; A window starting mid-line yields a broken first line: drop it.
      (when (> start 0) (pop lines))
      (cl-some (lambda (line)
                 (claude-manager-naming--line-title
                  (decode-coding-string line 'utf-8)))
               (nreverse lines)))))

(provide 'claude-manager-naming)
;;; claude-manager-naming.el ends here
