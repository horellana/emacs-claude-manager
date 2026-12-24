;;; claude-manager-chain-test-helper.el --- Transcripts of continued conversations  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Task group 6 of resume-background-session: `/background' continues a
;; conversation under another id, and the transcript of the old one gets a
;; `continued-in' entry.  This file holds the ids, the transcript writers and
;; the table of cases T610-T632 that both the local function
;; (claude-manager-conversation-chain-test.el) and the preflight script
;; (claude-manager-remote-chain-test.el) must satisfy.
;;
;; Conversations are named by a letter.  A is the id a session has stored; B is
;; `claude-manager-test-bg-claude-id', so the agents fixtures and the question
;; texts of the background tests describe the copy.  Transcripts are written to
;; BASE/projects/proj/ID.jsonl, BASE being the configuration directory of a
;; temporary HOME, never the real one.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'claude-manager-test-helper)

;;; Ids

(defun claude-manager-chain-test-id (letter)
  "The conversation id of LETTER (a one-letter string), per Emacs process.
The preflight looks ids up in the host-wide process table, so test processes
running in parallel must not share them."
  (if (equal letter "B")
      claude-manager-test-bg-claude-id
    (let ((h (md5 (format "claude-manager-test-chain-%s-%d" letter (emacs-pid)))))
      (format "%s-%s-4%s-8%s-%s"
              (substring h 0 8) (substring h 8 12) (substring h 13 16)
              (substring h 17 20) (substring h 20 32)))))

(defun claude-manager-chain-test-ids (letters)
  "The ids of the conversations named by the characters of LETTERS, in order."
  (mapcar (lambda (c) (claude-manager-chain-test-id (string c))) letters))

;;; Lines

(defun claude-manager-chain-test-line (object)
  "The transcript line of OBJECT, an alist, newline included."
  (concat (decode-coding-string (json-serialize object) 'utf-8) "\n"))

(defun claude-manager-chain-test-turn (letter &optional type text)
  "A `user' (or TYPE) entry of conversation LETTER saying TEXT."
  (let ((type (or type "user")))
    (claude-manager-chain-test-line
     `((type . ,type)
       (sessionId . ,(claude-manager-chain-test-id letter))
       (message . ((role . ,type) (content . ,(or text "hello"))))))))

(defun claude-manager-chain-test-continued (from to)
  "The `continued-in' entry written in conversation FROM, naming TO."
  (claude-manager-chain-test-line
   `((type . "continued-in")
     (sessionId . ,(claude-manager-chain-test-id from))
     (continuedInSessionId . ,(claude-manager-chain-test-id to)))))

(defun claude-manager-chain-test-entry (letter type)
  "An entry of TYPE, neither a turn nor a continuation, of conversation LETTER."
  (claude-manager-chain-test-line
   `((type . ,type) (sessionId . ,(claude-manager-chain-test-id letter)))))

;;; Files

(defun claude-manager-chain-test-base (&optional home)
  "The default configuration directory of HOME (default: the current HOME)."
  (expand-file-name ".claude" (or home (getenv "HOME"))))

(defun claude-manager-chain-test-file (base letter)
  "The transcript file of conversation LETTER under configuration BASE."
  (expand-file-name (format "projects/proj/%s.jsonl"
                            (claude-manager-chain-test-id letter))
                    base))

(defun claude-manager-chain-test-write (base letter &rest lines)
  "Write LINES as the transcript of LETTER under BASE, replacing it."
  (claude-manager-test-write-transcript
   (claude-manager-chain-test-file base letter) (apply #'concat lines)))

(defun claude-manager-chain-test-append (base letter &rest lines)
  "Add LINES at the end of the transcript of LETTER under BASE."
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region (apply #'concat lines) nil
                  (claude-manager-chain-test-file base letter) t 'silent)))

(defun claude-manager-chain-test-worked (base letter)
  "Conversation LETTER under BASE has turns and was never continued."
  (claude-manager-chain-test-write
   base letter
   (claude-manager-chain-test-turn letter "user")
   (claude-manager-chain-test-turn letter "assistant")))

(defun claude-manager-chain-test-copy (base letter)
  "Conversation LETTER under BASE is a copy nobody has worked in: no turns."
  (claude-manager-chain-test-write
   base letter
   (claude-manager-chain-test-line
    `((type . "ai-title") (aiTitle . "Copy")
      (sessionId . ,(claude-manager-chain-test-id letter))))
   (claude-manager-chain-test-line
    `((type . "agent-name") (agentName . "Copy")
      (sessionId . ,(claude-manager-chain-test-id letter))))))

(defun claude-manager-chain-test-moved (base from to)
  "Conversation FROM under BASE has a turn and was then continued in TO."
  (claude-manager-chain-test-write
   base from
   (claude-manager-chain-test-turn from)
   (claude-manager-chain-test-continued from to)))

(defun claude-manager-chain-test-walk (base letters)
  "Each of LETTERS under BASE has a turn and is continued in the next one.
The last one has turns only."
  (cl-loop for (from to) on (mapcar #'string letters)
           do (if to
                  (claude-manager-chain-test-moved base from to)
                (claude-manager-chain-test-worked base from))))

;;; The case table
;;
;; Each row is (ID NAME DOC CHAIN TARGET . VARIANTS).  CHAIN and TARGET are
;; letters.  A variant is a function of HOME that writes the transcripts and
;; returns the environment entries the code under test must see (usually nil).

(defmacro claude-manager-chain-test--variant (&rest body)
  "A variant that runs BODY with `base' bound to the default configuration."
  (declare (indent 0))
  `(lambda (home)
     (let ((base (claude-manager-chain-test-base home)))
       ,@body
       nil)))

(defun claude-manager-chain-test--bad-value (json)
  "A variant whose `continued-in' of A carries JSON as continuedInSessionId.
JSON nil leaves the field out.  B has turns, so a wrong reading shows."
  (lambda (home)
    (let ((base (claude-manager-chain-test-base home)))
      (claude-manager-chain-test-write
       base "A"
       (claude-manager-chain-test-turn "A")
       (format "{\"type\":\"continued-in\",\"sessionId\":\"%s\"%s}\n"
               (claude-manager-chain-test-id "A")
               (if json (format ",\"continuedInSessionId\":%s" json) "")))
      (claude-manager-chain-test-worked base "B")
      nil)))

(defconst claude-manager-chain-test-cases
  (list
   (list 'T610 "keeps-a-conversation-that-was-never-continued"
         "T610: turns and no `continued-in': A, resume A."
         "A" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-worked base "A")))
   (list 'T611 "follows-a-copy-that-has-turns"
         "T611: A continued in B, B has turns: resume B."
         "AB" "B"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "AB")))
   (list 'T612 "resumes-the-previous-one-when-the-copy-has-no-turns"
         "T612: B has only `ai-title' and `agent-name': resume A."
         "AB" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "B")
           (claude-manager-chain-test-copy base "B")))
   (list 'T613 "resumes-the-previous-one-when-the-copy-has-no-transcript"
         "T613: B has no file, or an empty one: resume A."
         "AB" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "B"))
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "B")
           (claude-manager-chain-test-write base "B")))
   (list 'T614 "follows-two-continuations"
         "T614: A, B, C, all with turns: resume C."
         "ABC" "C"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "ABC")))
   (list 'T615 "resumes-the-last-one-with-turns-when-the-end-has-none"
         "T615: C has no turns, B does: resume B."
         "ABC" "B"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "AB")
           (claude-manager-chain-test-moved base "B" "C")
           (claude-manager-chain-test-copy base "C")))
   (list 'T616 "goes-through-a-copy-that-only-holds-its-own-continuation"
         "T616: B has only its `continued-in', C has turns: resume C."
         "ABC" "C"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "B")
           (claude-manager-chain-test-write
            base "B" (claude-manager-chain-test-continued "B" "C"))
           (claude-manager-chain-test-worked base "C")))
   (list 'T617 "ignores-a-continuation-followed-by-a-turn"
         "T617: a `user' or `assistant' entry after `continued-in' voids it."
         "A" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "AB")
           (claude-manager-chain-test-append
            base "A" (claude-manager-chain-test-turn "A" "user")))
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "AB")
           (claude-manager-chain-test-append
            base "A" (claude-manager-chain-test-turn "A" "assistant"))))
   (list 'T618 "keeps-a-continuation-followed-by-entries-that-are-not-turns"
         "T618: the other entry types Claude Code writes later do not void it.
One of them is an attachment with a nested \"type\":\"user\"."
         "AB" "B"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "AB")
           (apply #'claude-manager-chain-test-append
                  base "A"
                  (append
                   (mapcar (lambda (type)
                             (claude-manager-chain-test-entry "A" type))
                           '("ai-title" "agent-name" "last-prompt"
                             "api-request-route" "cost-state"
                             "data-flow-records"))
                   (list (claude-manager-chain-test-line
                          '((type . "attachment")
                            (attachment . ((type . "user")
                                           (content . "x"))))))))))
   (list 'T619 "follows-the-newest-of-two-continuations"
         "T619: A continued in B, worked, then continued in C: resume C."
         "AC" "C"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "B")
           (claude-manager-chain-test-append
            base "A"
            (claude-manager-chain-test-turn "A")
            (claude-manager-chain-test-continued "A" "C"))
           (claude-manager-chain-test-worked base "B")
           (claude-manager-chain-test-worked base "C")))
   (list 'T620 "is-not-fooled-by-a-turn-that-quotes-a-continuation"
         "T620: a turn whose text, or nested object, says `continued-in'."
         "A" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-write
            base "A"
            (claude-manager-chain-test-turn
             "A" "user"
             (format "{\"type\":\"continued-in\",\"continuedInSessionId\":\"%s\"}"
                     (claude-manager-chain-test-id "B"))))
           (claude-manager-chain-test-worked base "B"))
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-write
            base "A"
            (claude-manager-chain-test-line
             `((type . "user")
               (message . ((role . "user") (content . "x")))
               (toolUseResult
                . ((type . "continued-in")
                   (continuedInSessionId
                    . ,(claude-manager-chain-test-id "B")))))))
           (claude-manager-chain-test-worked base "B")))
   (list 'T621 "ignores-a-continuation-whose-id-is-not-a-uuid"
         "T621: path, option, empty, number, null, missing, UUID plus a line."
         "A" "A"
         (claude-manager-chain-test--bad-value "\"../../x\"")
         (claude-manager-chain-test--bad-value "\"--all\"")
         (claude-manager-chain-test--bad-value "\"\"")
         (claude-manager-chain-test--bad-value "7")
         (claude-manager-chain-test--bad-value "null")
         (claude-manager-chain-test--bad-value nil)
         (claude-manager-chain-test--bad-value
          (format "\"%s\\nrm -rf x\"" (claude-manager-chain-test-id "B"))))
   (list 'T622 "stops-at-a-cycle"
         "T622: A, B and back to A, all with turns: A B, resume B."
         "AB" "B"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "B")
           (claude-manager-chain-test-moved base "B" "A")))
   (list 'T623 "stops-at-a-conversation-continued-in-itself"
         "T623: A continued in A."
         "A" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-moved base "A" "A")))
   (list 'T624 "follows-ten-continuations"
         "T624: exactly 10 hops: 11 ids, resume the 11th."
         "ABCDEFGHIJK" "K"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "ABCDEFGHIJK")))
   (list 'T625 "stops-after-ten-continuations"
         "T625: 12 hops: the first 11 ids, resume the 11th."
         "ABCDEFGHIJK" "K"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-walk base "ABCDEFGHIJKLM")))
   (list 'T626 "skips-broken-lines-and-lines-that-are-not-objects"
         "T626: broken JSON, a cut last line, 42, null, [] and a string."
         "AB" "B"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-write
            base "A"
            (claude-manager-chain-test-turn "A")
            "{broken\n" "42\n" "null\n" "[]\n" "\"x\"\n"
            (claude-manager-chain-test-continued "A" "B")
            "{\"type\":\"user\",\"mess")
           (claude-manager-chain-test-worked base "B")))
   (list 'T627 "keeps-the-stored-id-without-a-transcript"
         "T627: no transcript of A, or no `projects' directory at all."
         "A" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-worked base "B"))
         (claude-manager-chain-test--variant
           (ignore base)))
   (list 'T628 "keeps-the-stored-id-when-the-transcript-cannot-be-read"
         "T628: the transcript of A is a directory."
         "A" "A"
         (claude-manager-chain-test--variant
           (make-directory (claude-manager-chain-test-file base "A") t)))
   (list 'T629 "finds-the-continuation-at-the-end-of-a-big-transcript"
         "T629: over 2 MiB, the window starting mid-line."
         "AB" "B"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-write
            base "A"
            (claude-manager-test-attachments
             (+ claude-manager-test-transcript-window 50000))
            (claude-manager-chain-test-turn "A")
            (claude-manager-chain-test-continued "A" "B"))
           (claude-manager-chain-test-worked base "B")))
   (list 'T630 "keeps-the-stored-id-when-no-conversation-of-the-chain-has-turns"
         "T630: A holds only its `continued-in' and B has no file."
         "AB" "A"
         (claude-manager-chain-test--variant
           (claude-manager-chain-test-write
            base "A" (claude-manager-chain-test-continued "A" "B"))))
   (list 'T631 "reads-the-configuration-directory-of-claude-config-dir"
         "T631: CLAUDE_CONFIG_DIR with spaces and brackets; ~/.claude ignored."
         "AB" "B"
         (lambda (home)
           (let ((base (expand-file-name "conf dir [x]" home))
                 (decoy (claude-manager-chain-test-base home)))
             (claude-manager-chain-test-walk base "AB")
             (claude-manager-chain-test-walk decoy "AC")
             (list (concat "CLAUDE_CONFIG_DIR=" base)))))
   (list 'T632 "takes-an-empty-claude-config-dir-as-unset"
         "T632: CLAUDE_CONFIG_DIR=\"\" reads ~/.claude."
         "AB" "B"
         (lambda (home)
           (claude-manager-chain-test-walk
            (claude-manager-chain-test-base home) "AB")
           (list "CLAUDE_CONFIG_DIR="))))
  "The cases of the chain of a conversation; see the comment above.")

(defmacro claude-manager-chain-test-define-cases (prefix runner)
  "Define one test per row of `claude-manager-chain-test-cases'.
Its name is PREFIX-NAME and it calls the function RUNNER with the row id."
  `(progn
     ,@(mapcar (lambda (row)
                 (pcase-let ((`(,id ,name ,doc . ,_) row))
                   `(ert-deftest ,(intern (format "%s-%s" prefix name)) ()
                      ,doc
                      :tags '(:integration)
                      (,runner ',id))))
               claude-manager-chain-test-cases)))

(defun claude-manager-chain-test-run-row (id home chain-of)
  "Check every variant of row ID, writing in the temporary HOME.
CHAIN-OF is called with the stored id and the environment entries of the
variant; it returns (:chain (ID...) :target ID)."
  (pcase-let ((`(,_ ,_ ,_ ,chain ,target . ,variants)
               (assq id claude-manager-chain-test-cases))
              (n 0))
    (dolist (variant variants)
      (ert-info ((format "variant %d of %s" (cl-incf n) id))
        (dolist (dir '(".claude" "conf dir [x]"))
          (let ((path (expand-file-name dir home)))
            (when (file-exists-p path) (delete-directory path t))))
        (let* ((env (funcall variant home))
               (got (funcall chain-of (claude-manager-chain-test-id "A") env)))
          (should (equal (claude-manager-chain-test-ids chain)
                         (plist-get got :chain)))
          (should (equal (claude-manager-chain-test-id target)
                         (plist-get got :target))))))))

(provide 'claude-manager-chain-test-helper)
;;; claude-manager-chain-test-helper.el ends here
