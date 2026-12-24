;;; claude-manager-language-test.el --- Static guard: the package speaks English  -*- lexical-binding: t; -*-

;; translate-ui-to-english (plan T12, T13).  Every string literal of the
;; package, docstrings included, is read with the Lisp reader and checked for
;; Spanish letters, punctuation and words.  Comments are not checked: the
;; reader drops them.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'claude-manager-test-helper)

(defconst claude-manager-language-test--root
  (file-name-directory (directory-file-name claude-manager-test-dir)))

(defconst claude-manager-language-test--words
  '("permiso" "trabajando" "espera" "muerta" "iniciando" "retomando"
    "deteniendo" "confirmar" "estado" "nombre" "tiempo" "herr" "preguntar"
    "detener" "retomar" "terminar" "cancelar" "responder" "pulsa" "segundo"
    "segundos" "usuario" "puerto" "directorio" "llavero" "faltan" "contexto"
    "ninguna" "nunca" "agrupar" "que" "los" "las" "una" "para" "por" "con"
    "sin" "de" "en")
  "Spanish words that are not also English ones or parts of the code.")

(defconst claude-manager-language-test--spanish
  (concat "[áéíóúñÁÉÍÓÚÑ¿¡«»]"
          "\\|\\(?:\\`\\|[^[:alnum:]_]\\)"
          (regexp-opt claude-manager-language-test--words)
          "\\(?:\\'\\|[^[:alnum:]_]\\)")
  "What a string of the package must not contain, whatever the case.")

;;; The scanner

(defun claude-manager-language-test--strings (x)
  "Return every string inside X: conses, dotted tails and vectors included."
  (cond ((stringp x) (list x))
        ((consp x)
         (let (found)
           (while (consp x)
             (setq found (nconc found (claude-manager-language-test--strings
                                       (car x)))
                   x (cdr x)))
           (nconc found (claude-manager-language-test--strings x))))
        ((vectorp x)
         (mapcan #'claude-manager-language-test--strings (append x nil)))))

(defun claude-manager-language-test--form-name (form)
  "Name of the top-level FORM: the defined symbol, else its head."
  (cond ((and (consp form) (consp (cdr form))
              (symbolp (cadr form)) (cadr form))
         (cadr form))
        ((consp form) (car form))
        (t form)))

(defun claude-manager-language-test--source-strings (text)
  "Return (FORM-NAME . STRING) for each string literal of the Lisp source TEXT."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (let (found)
      (condition-case nil
          (while t
            (let* ((form (read (current-buffer)))
                   (name (claude-manager-language-test--form-name form)))
              (dolist (string (claude-manager-language-test--strings form))
                (push (cons name string) found))))
        (end-of-file nil))
      (nreverse found))))

(defun claude-manager-language-test--hits (strings)
  "Return the members of STRINGS, (FORM-NAME . STRING), that are not English."
  (let ((case-fold-search t))
    (cl-remove-if-not
     (lambda (entry)
       (string-match-p claude-manager-language-test--spanish (cdr entry)))
     strings)))

(defun claude-manager-language-test--production-files ()
  "Root *.el of the package, without autoloads and package descriptors."
  (cl-remove-if (lambda (f) (string-match-p "-\\(?:autoloads\\|pkg\\)\\.el\\'" f))
                (directory-files claude-manager-language-test--root t
                                 "\\.el\\'")))

;;; The guard (T12)

(ert-deftest claude-manager-no-string-of-the-package-is-in-spanish ()
  "A hit names file, form and string."
  (let ((files (claude-manager-language-test--production-files))
        (count 0)
        offenders)
    (dolist (file files)
      (let ((strings (with-temp-buffer
                       (insert-file-contents file)
                       (claude-manager-language-test--source-strings
                        (buffer-string)))))
        (cl-incf count (length strings))
        (dolist (hit (claude-manager-language-test--hits strings))
          (push (format "%s: %s: %S" (file-name-nondirectory file)
                        (car hit) (cdr hit))
                offenders))))
    ;; The scan is not vacuous.
    (should (>= (length files) 10))
    (dolist (name '("panel" "core" "remote" "worktrees" "hooks" "host-eat"))
      (should (member (format "claude-manager-%s.el" name)
                      (mapcar #'file-name-nondirectory files))))
    (should (> count 500))
    (should (equal nil (nreverse offenders)))))

;;; Controls of the guard (T13)

(defun claude-manager-language-test--flagged (source)
  "Return the strings of the Lisp text SOURCE that the guard rejects."
  (mapcar #'cdr (claude-manager-language-test--hits
                 (claude-manager-language-test--source-strings source))))

(ert-deftest claude-manager-the-language-guard-rejects-spanish-strings ()
  "The old labels, headers and texts, wherever the string is in a form."
  (dolist (string '("PERMISO" "TERMINÓ" "TRABAJANDO" "ESPERA" "MUERTA"
                    "INICIANDO" "RETOMANDO" "DETENIENDO" "CONFIRMAR"
                    "Estado" "Nombre" "Tiempo" "Herr." " en %s"))
    (ert-info (string)
      (should (equal (list string)
                     (claude-manager-language-test--flagged
                      (format "(defconst x %S)" string))))))
  (dolist (case '(("(defun f () \"Devuelve la sesión.\" nil)" "Devuelve la sesión.")
                  ("(defconst x [\"ok\" \"MUERTA\"])" "MUERTA")
                  ("(defconst x '(a . \"MUERTA\"))" "MUERTA")))
    (pcase-let ((`(,source ,string) case))
      (ert-info (source)
        (should (equal (list string)
                       (claude-manager-language-test--flagged source)))))))

(ert-deftest claude-manager-the-language-guard-accepts-english-strings-and-spanish-comments ()
  "Comments, look-alike words and the new labels are not rejected."
  (should-not (claude-manager-language-test--flagged
               ";; La sesión está MUERTA.\n(defconst x \"ok\") ; ¿sin de en?\n"))
  (dolist (string '("C1 and DEL" "claude-manager.el" "PERMISSION" "DONE"
                    "WORKING" "IDLE" "DEAD" "DEAD (connection)" "STARTING"
                    "RESUMING" "STOPPING" "CONFIRM" "State" "Name" "Tags"
                    "Time" "Tool" "Sub" "Ctx" "WT" "Host"))
    (ert-info (string)
      (should-not (claude-manager-language-test--flagged
                   (format "(defconst x %S)" string))))))

(provide 'claude-manager-language-test)
;;; claude-manager-language-test.el ends here
