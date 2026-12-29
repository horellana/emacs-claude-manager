;;; claude-manager-host.el --- Host backend contract  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Generic functions every terminal host backend implements.  Backends live
;; in their own files; this one defines only the contract.

;;; Code:

(require 'cl-lib)

(cl-defgeneric claude-manager-host-start (backend id dir args)
  "Start a Claude process with BACKEND for session ID in directory DIR.
ARGS is a list of command-line arguments.  Return an opaque handle.")

(cl-defgeneric claude-manager-host-buffer (handle)
  "Return the live terminal buffer of HANDLE, or nil if there is none.")

(cl-defgeneric claude-manager-host-last-buffer (handle)
  "Return the terminal buffer of HANDLE, live or dead, or nil.
nil when the buffer is gone or, once the process ended, was put to
another use.  Optional: by default only a live terminal has one."
  (claude-manager-host-buffer handle))

(cl-defgeneric claude-manager-host-restart (backend previous id dir args)
  "Start like `claude-manager-host-start', in the buffer of PREVIOUS if possible.
PREVIOUS is the handle of an earlier run of session ID.  On success it no
longer acts on a buffer that was taken over.  Optional: by default it is a
plain start with BACKEND, DIR and ARGS."
  (ignore previous)
  (claude-manager-host-start backend id dir args))

(cl-defgeneric claude-manager-host-live-p (handle)
  "Return non-nil if the process of HANDLE is still running.")

(cl-defgeneric claude-manager-host-kill (handle)
  "Terminate the process of HANDLE.
Idempotent: killing an already ended process is not an error.")

(cl-defgeneric claude-manager-host-on-exit (handle fn)
  "Arrange for FN to be called with HANDLE when its process ends.
FN is called exactly once, also when the process has already ended
by the time this is called.")

(cl-defgeneric claude-manager-host-exit-status (handle)
  "Return the exit code of the process of HANDLE, or nil while it lives.
Once the process has ended the code is already set when the functions
registered with `claude-manager-host-on-exit' run.")

(cl-defgeneric claude-manager-host-on-title (handle fn)
  "Arrange for FN to be called with the raw terminal title of HANDLE.
FN is called every time the terminal sets its title, with the title as
the program wrote it.  A backend without titles never calls it.")

(cl-defgeneric claude-manager-host-answer-prompt (handle regexp text seconds)
  "Type TEXT once in the terminal of HANDLE when its output matches REGEXP.
REGEXP is matched against the end of what the process has written, and
TEXT is followed by a carriage return.  TEXT is a secret: forget it when
it has been typed, when the terminal sends any other input, when SECONDS
pass or when the process ends, whichever comes first.  Optional: by
default nothing is typed, and the user answers the prompt."
  (ignore handle regexp text seconds))

(provide 'claude-manager-host)
;;; claude-manager-host.el ends here
