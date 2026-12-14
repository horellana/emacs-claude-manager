;;; claude-manager-core.el --- Session lifecycle  -*- lexical-binding: t; -*-

;;; Commentary:

;; Creates, resumes, kills, forgets and edits sessions, and wires the
;; modules together at startup.  Talks to the terminal only through the host
;; backend in `claude-manager-backend'.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'server)
(require 'claude-manager-model)
(require 'claude-manager-host)
(require 'claude-manager-state)
(require 'claude-manager-events)
(require 'claude-manager-naming)
(require 'claude-manager-registry)
(require 'claude-manager-hooks)
(require 'claude-manager-panel)

(defvar claude-manager-backend nil
  "The host backend object; nil means the default one, made on first use.")

(defvar claude-manager-default-backend-function nil
  "Function of no arguments making the default host backend.
The default adapter sets it when it is loaded.")

(defvar claude-manager-core--started nil
  "Non-nil once `claude-manager-startup' has run.")

(defvar claude-manager-core--save-timer nil
  "The pending deferred registry save timer, or nil.")

(defconst claude-manager-core--title-delay 0.5
  "Seconds of idle time before a transcript is read for its title.")

(defun claude-manager-core--backend ()
  "Return the host backend, making the default one if there is none yet."
  (or claude-manager-backend
      (progn
        (unless claude-manager-default-backend-function
          (require 'claude-manager-host-claude-code))
        (setq claude-manager-backend
              (funcall claude-manager-default-backend-function)))))

(defun claude-manager-core--session (id)
  "Return the session with ID, or signal a `user-error'."
  (or (claude-manager-session-get id)
      (user-error "Unknown session")))

(defun claude-manager-core--live-p (session)
  "Return non-nil if the process of SESSION is running."
  (let ((handle (claude-manager-session-handle session)))
    (and handle (claude-manager-host-live-p handle))))

(defun claude-manager-core--save ()
  "Write every session to the registry file."
  (claude-manager-registry-save (claude-manager-sessions)))

(defun claude-manager-core--save-now ()
  "Write the registry as it is now, for the deferred save timer."
  (setq claude-manager-core--save-timer nil)
  (condition-case err
      (claude-manager-core--save)
    (error (display-warning 'claude-manager
                            (format "Cannot save the session registry: %s"
                                    (error-message-string err))
                            :warning))))

(defun claude-manager-core--schedule-save ()
  "Save the registry from a timer; do nothing if one is already pending."
  (unless (and claude-manager-core--save-timer
               (memq claude-manager-core--save-timer timer-list))
    (setq claude-manager-core--save-timer
          (run-with-timer 0 nil #'claude-manager-core--save-now))))

(defun claude-manager-core--manual-name-p (session)
  "Return non-nil if the user gave SESSION a name."
  (let ((name (claude-manager-session-name session)))
    (and (stringp name) (not (string-empty-p name)))))

(defun claude-manager-ensure-server ()
  "Make sure this Emacs runs a server, saying so when it starts one."
  (unless (process-live-p server-process)
    (server-start)
    (message "Started the Emacs server (servidor) for Claude hooks")))

(defun claude-manager-core--launch (session programs args &optional extra)
  "Start SESSION's process with ARGS, the hook settings, then EXTRA.
PROGRAMS is the plist of `claude-manager-hooks-programs'.
Wire its exit; signal `user-error' if it cannot start."
  (let* ((id (claude-manager-session-id session))
         (all (append args (list "--settings"
                                 (claude-manager-hooks-settings-json
                                  id (claude-manager-hooks-socket)
                                  programs))
                      extra))
         (handle (condition-case err
                     (claude-manager-host-start
                      (claude-manager-core--backend) id
                      (claude-manager-session-dir session) all)
                   (error (user-error "Cannot start claude: %s"
                                      (error-message-string err))))))
    (setf (claude-manager-session-handle session) handle)
    (claude-manager-host-on-exit
     handle
     (lambda (_)
       ;; The handle of an earlier run must not end the current one.
       (when (eq handle (claude-manager-session-handle session))
         (claude-manager-events-apply session (list :name 'process-exit)))))
    handle))

(defun claude-manager-create (dir)
  "Start a new Claude session in directory DIR and return it."
  (let ((dir (directory-file-name (expand-file-name dir))))
    (unless (file-directory-p dir)
      (user-error "No such directory: %s" dir))
    (let* ((programs (claude-manager-hooks-programs))
           (id (claude-manager-uuid))
           (now (claude-manager-now))
           (session (make-claude-manager-session
                     :id id :claude-session-id id :dir dir
                     :tags (claude-manager-naming-tags dir)
                     :state 'idle :changed-at now :created now)))
      (claude-manager-ensure-server)
      (claude-manager-core--launch session programs (list "--session-id" id))
      (claude-manager-session-register session)
      (claude-manager-core--save)
      (claude-manager-events-schedule-redraw)
      session)))

(defun claude-manager-resume (id)
  "Relaunch the dead session with ID, continuing its conversation."
  (let* ((session (claude-manager-core--session id))
         (claude-id (claude-manager-session-claude-session-id session)))
    (unless (eq 'dead (claude-manager-session-state session))
      (user-error "Session is not dead"))
    (unless claude-id
      (user-error "Session has no conversation to resume"))
    (unless (file-directory-p (or (claude-manager-session-dir session) ""))
      (error "Directory no longer exists: %s" (claude-manager-session-dir session)))
    (claude-manager-core--launch
     session (claude-manager-hooks-programs)
     (list "--resume" claude-id)
     (and (claude-manager-core--manual-name-p session)
          (list "--name" (claude-manager-session-name session))))
    (claude-manager-events-apply session (list :name 'resume))
    session))

(defun claude-manager-kill (id)
  "Terminate the process of the live session with ID."
  (let ((session (claude-manager-core--session id)))
    (unless (claude-manager-core--live-p session)
      (user-error "Session is not running"))
    (claude-manager-host-kill (claude-manager-session-handle session))))

(defun claude-manager-forget (id)
  "Remove the dead session with ID from the registry and the disk."
  (let ((session (claude-manager-core--session id)))
    (when (claude-manager-core--live-p session)
      (user-error "Session is still running; kill it first"))
    (claude-manager-session-remove id)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-rename (id name)
  "Give the session with ID the manual NAME; an empty NAME clears it."
  (let ((session (claude-manager-core--session id)))
    (setf (claude-manager-session-name session)
          (and (stringp name) (not (string-empty-p name)) name))
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-set-tags (id tags)
  "Replace the tags of the session with ID by the list TAGS."
  (let ((session (claude-manager-core--session id)))
    (setf (claude-manager-session-tags session) tags)
    (claude-manager-core--save)
    (claude-manager-events-schedule-redraw)))

(defun claude-manager-core--update-title (session path)
  "Read the title of SESSION from transcript PATH and keep it if new."
  (when (and (eq session (claude-manager-session-get
                          (claude-manager-session-id session)))
             (not (claude-manager-core--manual-name-p session)))
    (let ((title (ignore-errors (claude-manager-naming-read-title path))))
      (when (and title (not (equal title (claude-manager-session-title session))))
        (setf (claude-manager-session-title session) title)
        (claude-manager-core--save)
        (claude-manager-events-schedule-redraw)))))

(defun claude-manager-core--on-event (session event)
  "Follow EVENT of SESSION: persist a new Claude id, schedule a title read."
  (let ((path (plist-get event :transcript-path)))
    (when (plist-get event :claude-id-changed)
      (claude-manager-core--schedule-save))
    (when (and (member (plist-get event :name) '("Stop" "StopFailure"))
               (stringp path)
               (not (claude-manager-core--manual-name-p session)))
      (run-with-idle-timer claude-manager-core--title-delay nil
                           #'claude-manager-core--update-title session path))))

(defun claude-manager-startup ()
  "Load the registry and wire the modules together; do it only once."
  (unless claude-manager-core--started
    (setq claude-manager-core--started t)
    (dolist (s (claude-manager-registry-load))
      (claude-manager-session-register s))
    (setq claude-manager-panel-name-function #'claude-manager-naming-effective-name)
    (add-hook 'claude-manager-session-event-functions #'claude-manager-core--on-event)
    (claude-manager-events-install)))

(provide 'claude-manager-core)
;;; claude-manager-core.el ends here
