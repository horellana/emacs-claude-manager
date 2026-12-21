;;; claude-manager-naming.el --- Tags and names for sessions  -*- lexical-binding: t; -*-

;;; Commentary:

;; Project tags (via project.el), the effective display name of a session and
;; a best-effort reader for the `ai-title' and the token usage of a Claude Code
;; transcript.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'project)
(require 'claude-manager-model)

(defconst claude-manager-naming--tail-bytes (* 2 1024 1024)
  "How many bytes at the end of a transcript are searched for title and usage.")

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

(defcustom claude-manager-buffer-name-max-length 60
  "Longest part of a session buffer name that follows `*claude-manager:...*'.
A longer name is cut and ends in an ellipsis."
  :type 'integer
  :group 'claude-manager)

(defun claude-manager-naming--sanitize (text)
  "Return TEXT on one line, without control or bidi characters, or nil if empty.
Whitespace runs become one space; C0, C1 and DEL controls and the bidi
controls U+202A-U+202E and U+2066-U+2069 are removed."
  (when (stringp text)
    (let* ((text (replace-regexp-in-string "[[:space:]]+" " " text))
           (text (replace-regexp-in-string
                  "[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]" ""
                  text))
           (text (string-trim text)))
      (and (not (string-empty-p text)) text))))

(defun claude-manager-naming-clean-title (title)
  "Return TITLE, a terminal title, as a session title, or nil if it is empty.
Drops the status mark Claude Code puts in front (one character that is not
alphanumeric, followed by a space), collapses whitespace and removes control
and bidi characters."
  (when-let* ((text (claude-manager-naming--sanitize title)))
    (claude-manager-naming--sanitize
     (replace-regexp-in-string
      "\\`[^[:alnum:][:space:]]\\( \\|\\'\\)" "" text))))

(defun claude-manager-naming-buffer-name (place name)
  "Return the buffer name of a session in PLACE with display name NAME.
PLACE is the host label or directory name.  NAME is nil or empty for the
bare `*claude-manager:PLACE*'; otherwise it follows, on one line and cut
to `claude-manager-buffer-name-max-length'."
  (let ((base (format "*claude-manager:%s*" place))
        (name (claude-manager-naming--sanitize name))
        (max claude-manager-buffer-name-max-length))
    (cond ((null name) base)
          ((> (length name) max)
           (concat base " " (string-trim-right (substring name 0 (max 0 (1- max)))) "…"))
          (t (concat base " " name)))))

(defcustom claude-manager-context-windows '(("\\[1m\\]" . 1000000))
  "Context window sizes by model, as a list of (REGEXP . TOKENS).
REGEXP is matched against the requested model of the transcript, or against
the model when there is none; the first match wins."
  :type '(alist :key-type regexp :value-type integer)
  :group 'claude-manager)

(defcustom claude-manager-context-window-default 200000
  "Context window in tokens for a model matching no entry of the list.
The list is `claude-manager-context-windows'."
  :type 'integer
  :group 'claude-manager)

(defun claude-manager-naming--line-info (line)
  "Return what the JSON LINE of a transcript offers, or nil.
A plist (:title TITLE) for a non-empty `ai-title', a plist (:usage USAGE) for
a main-chain `assistant' entry with token usage (see
`claude-manager-naming-context-percent'); synthetic entries, written after
API errors with all-zero usage, offer nothing."
  (ignore-errors
    (let* ((obj (json-parse-string line :object-type 'alist))
           (type (alist-get 'type obj)))
      (cond
       ((equal type "ai-title")
        (let ((title (alist-get 'aiTitle obj)))
          (and (stringp title) (not (string-empty-p title))
               (list :title title))))
       ((and (equal type "assistant")
             (not (eq (alist-get 'isSidechain obj) t)))
        (let* ((message (alist-get 'message obj))
               (usage (alist-get 'usage message))
               (model (alist-get 'model message))
               (requested (alist-get 'requestedModel obj)))
          (when (and (consp usage) (not (equal model "<synthetic>")))
            (cl-flet ((n (key) (let ((v (alist-get key usage)))
                              (if (numberp v) v 0))))
              (list :usage
                    (list :tokens (+ (n 'input_tokens)
                                     (n 'cache_creation_input_tokens)
                                     (n 'cache_read_input_tokens))
                          :requested-model (and (stringp requested) requested)
                          :model (and (stringp model) model)))))))))))

(defun claude-manager-naming--candidate-p (line)
  "Return non-nil when the unibyte LINE may be an `assistant' or `ai-title' entry."
  (or (string-search "\"type\":\"assistant\"" line)
      (string-search "\"type\":\"ai-title\"" line)))

(defun claude-manager-naming-parse-tail (output)
  "Return (:title TITLE :usage USAGE) from OUTPUT, the tail of a transcript.
OUTPUT is a unibyte string; when it filled the tail window it starts
mid-line, so everything up to and including its first newline is dropped.
Lines are scanned from the end and only the ones that may hold a title or a
usage are parsed; the scan stops once both are found."
  (let (title usage)
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert output)
      (goto-char (point-min))
      (when (>= (string-bytes output) claude-manager-naming--tail-bytes)
        (if (search-forward "\n" nil t)
            (delete-region (point-min) (point))
          (erase-buffer)))
      (goto-char (point-max))
      (while (and (not (and title usage)) (not (bobp)))
        (forward-line -1)
        (let ((line (buffer-substring-no-properties
                     (point) (line-end-position))))
          (when (claude-manager-naming--candidate-p line)
            (let ((info (claude-manager-naming--line-info
                         (decode-coding-string line 'utf-8))))
              (when (and (plist-get info :title) (not title))
                (setq title (plist-get info :title)))
              (when (and (plist-get info :usage) (not usage))
                (setq usage (plist-get info :usage))))))))
    (list :title title :usage usage)))

(defun claude-manager-naming-read-transcript (transcript-path)
  "Read the tail of TRANSCRIPT-PATH: (:title TITLE :usage USAGE), or nil.
TITLE is the last `ai-title'; USAGE the usage of the last main-chain
assistant entry, as (:tokens N :requested-model M :model M).  Either may be
nil.  Return nil when the file cannot be read.  Best effort: never signals."
  (ignore-errors
    (let* ((size (file-attribute-size (file-attributes transcript-path)))
           (start (max 0 (- size claude-manager-naming--tail-bytes)))
           (output
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally transcript-path nil start size)
              (buffer-string))))
      (claude-manager-naming-parse-tail
       output))))

(defun claude-manager-naming-context-window (usage)
  "Return the context window in tokens for the model of USAGE."
  (let ((model (let ((r (plist-get usage :requested-model)))
                 (if (stringp r) r (plist-get usage :model)))))
    (or (and (stringp model)
             (cl-some (lambda (entry)
                        (and (string-match-p (car entry) model) (cdr entry)))
                      claude-manager-context-windows))
        claude-manager-context-window-default)))

(defun claude-manager-naming-context-percent (usage)
  "Return the percentage of the context window USAGE fills, 0 to 100, or nil."
  (ignore-errors
    (let ((tokens (plist-get usage :tokens))
          (window (claude-manager-naming-context-window usage)))
      (and (numberp tokens) (numberp window) (> window 0)
           (max 0 (min 100 (round (* 100.0 (/ (float tokens) window)))))))))

(provide 'claude-manager-naming)
;;; claude-manager-naming.el ends here
