;;; claude-manager-naming.el --- Tags and names for sessions  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Project tags (via project.el), the effective display name of a session, a
;; best-effort reader for the `ai-title' and the token usage of a Claude Code
;; transcript, and the chain of ids a conversation was continued in.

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

(defun claude-manager-naming-title-mark (title)
  "Return the status TITLE, a terminal title, is marked with by Claude Code.
`idle', `working', or nil without a known mark."
  (when-let* ((text (claude-manager-naming--sanitize title)))
    (cond ((string-match-p "\\`✳\\( \\|\\'\\)" text) 'idle)
          ((string-match-p "\\`[◐◑◒◓]\\( \\|\\'\\)" text) 'working))))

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

(defcustom claude-manager-context-windows
  '(("\\[1m\\]" . 1000000)
    ("claude-3-" . 200000)
    ("claude-haiku-4-5" . 200000)
    ("claude-\\(?:opus\\|sonnet\\)-4\\(?:-[015]\\)?\\(?:[-@][0-9]\\{8\\}\\|\\'\\)"
     . 200000))
  "Context window sizes by model, as a list of (REGEXP . TOKENS).
Used only when Claude Code has not reported the window of the session.
REGEXP is matched against the requested model of the transcript, or against
the model when there is none; the first match wins."
  :type '(alist :key-type regexp :value-type integer)
  :group 'claude-manager)

(defcustom claude-manager-context-window-default 1000000
  "Context window in tokens for a model matching no entry of the list.
The list is `claude-manager-context-windows'.  Like the list, it is used only
when Claude Code has not reported the window of the session."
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

(defun claude-manager-naming--read-tail (path)
  "Return the final `claude-manager-naming--tail-bytes' of the file PATH.
The result is a unibyte string.  Signal if PATH cannot be read or is not a
regular file, after following symbolic links.  PATH is taken literally: no
file name handler is used."
  ;; The path comes from an event: a remote name must not open a connection,
  ;; nor a FIFO block Emacs.
  (let ((file-name-handler-alist nil))
    (unless (file-regular-p path)
      (error "Not a regular file: %s" path))
    (let* ((size (file-attribute-size (file-attributes (file-truename path))))
           (start (max 0 (- size claude-manager-naming--tail-bytes))))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally path nil start size)
        (buffer-string)))))

(defun claude-manager-naming-read-transcript (transcript-path)
  "Read the tail of TRANSCRIPT-PATH: (:title TITLE :usage USAGE), or nil.
TITLE is the last `ai-title'; USAGE the usage of the last main-chain
assistant entry, as (:tokens N :requested-model M :model M).  Either may be
nil.  Return nil when the file cannot be read or is not a regular file.
TRANSCRIPT-PATH is taken literally, with no file name handler.  Best effort:
never signals."
  (ignore-errors
    (claude-manager-naming-parse-tail
     (claude-manager-naming--read-tail transcript-path))))

;;; Continued conversations

(defconst claude-manager-naming--uuid-regexp
  "\\`[0-9a-fA-F]\\{8\\}-[0-9a-fA-F]\\{4\\}-[0-9a-fA-F]\\{4\\}-[0-9a-fA-F]\\{4\\}-[0-9a-fA-F]\\{12\\}\\'"
  "Shape of a conversation id.")

(defconst claude-manager-naming--chain-hops 10
  "How many `continued-in' entries are followed from a conversation.")

(defun claude-manager-naming--transcript-file (claude-id)
  "Return the readable transcript of conversation CLAUDE-ID, or nil.
It is looked for in every project of the configuration directory of Claude
Code: CLAUDE_CONFIG_DIR, or ~/.claude when that is unset or empty."
  (let* ((config (getenv "CLAUDE_CONFIG_DIR"))
         (projects (expand-file-name
                    "projects"
                    (if (member config '(nil ""))
                        (expand-file-name ".claude" (getenv "HOME"))
                      config))))
    (cl-some (lambda (project)
               (let ((file (expand-file-name (concat claude-id ".jsonl")
                                             project)))
                 (and (file-regular-p file) (file-readable-p file) file)))
             (and (file-directory-p projects)
                  (directory-files projects t "\\`[^.]")))))

(defun claude-manager-naming--scan-conversation (claude-id)
  "Return (TURNS . NEXT) from the end of the transcript of CLAUDE-ID.
TURNS is non-nil when it holds a `user' or `assistant' entry.  NEXT is the id
it was continued in, when a `continued-in' entry follows the last turn, else
nil.  Best effort: nil for both when there is nothing to read."
  (let (turns next)
    (ignore-errors
      (when-let* ((file (claude-manager-naming--transcript-file claude-id)))
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (insert (claude-manager-naming--read-tail file))
          (while (and (not turns) (not (bobp)))
            (forward-line -1)
            (let ((line (buffer-substring-no-properties
                         (point) (line-end-position))))
              (when (string-match-p "\"\\(?:user\\|assistant\\|continued-in\\)\"" line)
                (ignore-errors
                  (let* ((obj (json-parse-string
                               (decode-coding-string line 'utf-8)
                               :object-type 'alist))
                         (type (alist-get 'type obj))
                         (to (alist-get 'continuedInSessionId obj)))
                    (cond
                     ((member type '("user" "assistant")) (setq turns t))
                     ((and (not next)
                           (equal type "continued-in")
                           (stringp to)
                           (string-match-p claude-manager-naming--uuid-regexp to))
                      (setq next to)))))))))))
    (cons turns next)))

(defun claude-manager-naming-conversation-chain (claude-id)
  "Return (:chain (ID...) :target ID) for conversation CLAUDE-ID.
The chain starts with CLAUDE-ID and follows the continuations of its
transcripts, as `/background' leaves them, up to a repeated id or
`claude-manager-naming--chain-hops'.  The target, the conversation to resume,
is the last one of the chain with a turn, else CLAUDE-ID.  Never signals; an
id that is not a UUID is its own chain."
  (let ((chain (list claude-id))
        (target claude-id)
        (current (and (stringp claude-id)
                      (string-match-p claude-manager-naming--uuid-regexp claude-id)
                      claude-id)))
    (while current
      (pcase-let ((`(,turns . ,next)
                   (claude-manager-naming--scan-conversation current)))
        (when turns (setq target current))
        (setq current (and next
                           (<= (length chain) claude-manager-naming--chain-hops)
                           (not (member next chain))
                           next))
        (when current (push current chain))))
    (list :chain (nreverse chain) :target target)))

(defun claude-manager-naming-context-window (usage)
  "Return the context window in tokens for the model of USAGE."
  (let ((model (let ((r (plist-get usage :requested-model)))
                 (if (stringp r) r (plist-get usage :model)))))
    (or (and (stringp model)
             (cl-some (lambda (entry)
                        (and (string-match-p (car entry) model) (cdr entry)))
                      claude-manager-context-windows))
        claude-manager-context-window-default)))

(defun claude-manager-naming-context-percent (usage &optional window)
  "Return the percentage of the context window USAGE fills, 0 to 100, or nil.
WINDOW is the size in tokens reported by Claude Code; nil takes the one
configured for the model of USAGE."
  (ignore-errors
    (let ((tokens (plist-get usage :tokens))
          (window (or window (claude-manager-naming-context-window usage))))
      (and (numberp tokens) (numberp window) (> window 0)
           (max 0 (min 100 (round (* 100.0 (/ (float tokens) window)))))))))

(provide 'claude-manager-naming)
;;; claude-manager-naming.el ends here
