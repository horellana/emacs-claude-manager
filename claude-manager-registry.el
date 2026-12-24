;;; claude-manager-registry.el --- Persistent session registry  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Saves and loads the persistent fields of the sessions in a versioned .eld
;; file.  The file is only ever read with `read' (never evaluated), written
;; atomically, and moved aside when unusable.  Keys this version does not know
;; are kept in side tables and written back.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-model)

(defcustom claude-manager-registry-file
  (locate-user-emacs-file "claude-manager/sessions.eld")
  "File where the persistent session registry is stored."
  :type 'file
  :group 'claude-manager)

(defvar read-eval)

(defconst claude-manager-registry--version 1)

(defconst claude-manager-registry--known-keys
  '(:id :claude-session-id :dir :name :title :tags :created))

(defvar claude-manager-registry--top-extras nil
  "Unknown top-level keys of the last loaded file, as a plist.")

(defvar claude-manager-registry--entry-extras (make-hash-table :test 'equal)
  "Hash table from session id to the unknown keys of its last loaded entry.")

(defun claude-manager-registry--plist-extras (plist known)
  "Return the pairs of PLIST whose key is not in KNOWN, as a plist."
  (cl-loop for (k v) on plist by #'cddr
           unless (memq k known) append (list k v)))

(defvar claude-manager-registry--skip-saves nil
  "Non-nil after the file could not be read; saves are skipped until a load works.")

(defun claude-manager-registry--entry-valid-p (e)
  "Non-nil if E is a registry entry whose fields all have their type."
  (and (proper-list-p e)
       (cl-evenp (length e))
       (cl-loop for (k) on e by #'cddr always (keywordp k))
       (stringp (plist-get e :id))
       (stringp (plist-get e :claude-session-id))
       (stringp (plist-get e :dir))
       (cl-every (lambda (key) (let ((v (plist-get e key))) (or (null v) (stringp v))))
                 '(:name :title))
       (let ((tags (plist-get e :tags)))
         (and (proper-list-p tags) (cl-every #'stringp tags)))
       (numberp (plist-get e :created))))

(defun claude-manager-registry--valid-p (data)
  "Non-nil if DATA has the shape of a version 1 registry."
  (and (proper-list-p data)
       (cl-evenp (length data))
       (cl-loop for (k) on data by #'cddr always (keywordp k))
       (eql (plist-get data :version) claude-manager-registry--version)
       (let ((entries (plist-get data :sessions)))
         (and (proper-list-p entries)
              (cl-every #'claude-manager-registry--entry-valid-p entries)))))

(defun claude-manager-registry--read ()
  "Return the data read from the registry file, or signal on bad syntax."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix))
      (insert-file-contents claude-manager-registry-file))
    (goto-char (point-min))
    (let* ((read-eval nil)
           (data (read (current-buffer))))
      (skip-chars-forward " \t\n\r")
      (unless (eobp) (error "Trailing data after registry"))
      data)))

(defun claude-manager-registry--quarantine ()
  "Move the unusable registry file aside and warn about it."
  (let ((bad (concat claude-manager-registry-file ".bad-"
                     (format-time-string "%Y%m%dT%H%M%S%3N"))))
    (rename-file claude-manager-registry-file bad t)
    (display-warning 'claude-manager
                     (format "Unusable session registry moved to %s" bad)
                     :warning)
    nil))

(defun claude-manager-registry--entry-session (entry)
  "Return a dead session built from registry ENTRY."
  (make-claude-manager-session
   :id (plist-get entry :id)
   :claude-session-id (plist-get entry :claude-session-id)
   :dir (plist-get entry :dir)
   :name (plist-get entry :name)
   :title (plist-get entry :title)
   :tags (plist-get entry :tags)
   :created (plist-get entry :created)
   :state 'dead))

(defun claude-manager-registry-load ()
  "Return the sessions stored in `claude-manager-registry-file', all dead.
A missing or empty file gives nil.  An unusable file is moved aside with
a warning and also gives nil.  A file that cannot be read (permissions, for
instance) stays in place: it warns, gives nil and makes saves be skipped
until a later load succeeds."
  (setq claude-manager-registry--skip-saves nil)
  (clrhash claude-manager-registry--entry-extras)
  (setq claude-manager-registry--top-extras nil)
  (let ((attrs (file-attributes claude-manager-registry-file)))
    (when (and attrs (> (file-attribute-size attrs) 0))
      (let* ((read-error nil)
             (data (condition-case err
                       (claude-manager-registry--read)
                     (file-error (setq read-error err) nil)
                     (error nil))))
        (cond
         (read-error
          (setq claude-manager-registry--skip-saves t)
          (display-warning
           'claude-manager
           (format "Cannot read the session registry %s (%s); it is left as is and not overwritten"
                   claude-manager-registry-file
                   (error-message-string read-error))
           :warning)
          nil)
         ((not (claude-manager-registry--valid-p data))
          (claude-manager-registry--quarantine))
         (t
          (setq claude-manager-registry--top-extras
                (claude-manager-registry--plist-extras
                 data '(:version :sessions)))
          (mapcar (lambda (entry)
                    (puthash (plist-get entry :id)
                             (claude-manager-registry--plist-extras
                              entry claude-manager-registry--known-keys)
                             claude-manager-registry--entry-extras)
                    (claude-manager-registry--entry-session entry))
                  (plist-get data :sessions))))))))

(defun claude-manager-registry--entry (session)
  "Return the registry entry plist for SESSION, with its preserved extras."
  (append (list :id (claude-manager-session-id session)
                :claude-session-id (claude-manager-session-claude-session-id session)
                :dir (claude-manager-session-dir session)
                :name (claude-manager-session-name session)
                :title (claude-manager-session-title session)
                :tags (claude-manager-session-tags session)
                :created (claude-manager-session-created session))
          (gethash (claude-manager-session-id session)
                   claude-manager-registry--entry-extras)))

(defun claude-manager-registry-save (sessions)
  "Write the persistent fields of SESSIONS to `claude-manager-registry-file'.
The write is atomic; on failure the error is signaled and the previous file
is left untouched.  After an unreadable file the save is skipped with a
warning."
  (if claude-manager-registry--skip-saves
      (display-warning 'claude-manager
                       "Session registry not saved: its file could not be read"
                       :warning)
    (claude-manager-registry--write sessions)))

(defun claude-manager-registry--write (sessions)
  "Write SESSIONS atomically to `claude-manager-registry-file'."
  (let* ((file claude-manager-registry-file)
         (data (append (list :version claude-manager-registry--version)
                       claude-manager-registry--top-extras
                       (list :sessions
                             (mapcar #'claude-manager-registry--entry sessions))))
         (tmp nil))
    (make-directory (file-name-directory file) t)
    (unwind-protect
        (progn
          (setq tmp (make-temp-file (concat file ".tmp")))
          (let ((coding-system-for-write 'utf-8-unix)
                (write-region-inhibit-fsync nil)
                (print-length nil)
                (print-level nil))
            (write-region (concat (prin1-to-string data) "\n") nil tmp nil 'silent))
          (rename-file tmp file t)
          (setq tmp nil))
      (when tmp (ignore-errors (delete-file tmp))))))

(provide 'claude-manager-registry)
;;; claude-manager-registry.el ends here
