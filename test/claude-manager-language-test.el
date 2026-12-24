;;; claude-manager-language-test.el --- Static guard: the package speaks English  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Hector Orellana
;; SPDX-License-Identifier: GPL-3.0-or-later

;; translate-ui-to-english (plan T12, T13).  Every string literal of the
;; package, docstrings included, is read with the Lisp reader and checked for
;; Spanish letters, punctuation and words.  Comments are not checked: the
;; reader drops them.  The project files outside the package are checked as
;; raw text, comments included.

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

;;; Project files outside the Lisp package (translate bench, CI and Makefile)

;; The bench, the CI, the Makefile and the other support files are read as raw
;; text, comments included.  The words above do not serve here, as several are
;; ordinary in code ("de_DE", "del x"), so these have their own list.

(defconst claude-manager-language-test--raw-words
  '("que" "los" "las" "una" "para" "por" "como" "cuando" "pero" "porque"
    "cada" "sobre" "hasta" "desde" "donde" "nunca" "siempre" "uso" "archivo"
    "carpeta" "prueba" "pruebas" "fallo" "falla" "ronda" "rondas" "banco"
    "fotograma" "teclas" "escenario" "oculta" "quieto" "empeora" "arranque"
    "medicion" "lecturas" "dibujos" "nuevo" "estado")
  "Spanish words that do not occur in English text or in code.")

(defconst claude-manager-language-test--raw-spanish
  (concat "[áéíóúñÁÉÍÓÚÑ¿¡«»]"
          "\\|\\(?:^\\|[^[:alnum:]]\\)"
          (regexp-opt claude-manager-language-test--raw-words)
          "\\(?:$\\|[^[:alnum:]]\\)")
  "What a line of a project file must not contain, whatever the case.
An underscore separates words, so that names like test_banco are caught.")

(defconst claude-manager-language-test--raw-roots
  '("bench" ".github" "bin" "Makefile" "manifest.scm" ".gitignore"
    "docs/screenshots/render.el")
  "Files and directories read as raw text, relative to the repository.")

(defun claude-manager-language-test--raw-files ()
  "Files under the raw roots, found on disk so that no git data is needed.
Compiled and backup files are left out."
  (cl-remove-if
   (lambda (file)
     (string-match-p "/__pycache__/\\|\\.\\(?:pyc\\|elc\\)\\'\\|~\\'\\|/\\.?#"
                     file))
   (mapcan (lambda (root)
             (let ((path (expand-file-name
                          root claude-manager-language-test--root)))
               (cond ((file-directory-p path)
                      (directory-files-recursively path ""))
                     ((file-exists-p path) (list path)))))
           claude-manager-language-test--raw-roots)))

(defun claude-manager-language-test--raw-hits (text)
  "Return (LINE-NUMBER . LINE) for each line of TEXT that is not English."
  (let ((case-fold-search t)
        (number 0)
        found)
    (dolist (line (split-string text "\n"))
      (cl-incf number)
      (when (string-match-p claude-manager-language-test--raw-spanish line)
        (push (cons number line) found)))
    (nreverse found)))

(ert-deftest claude-manager-no-project-file-outside-the-package-is-in-spanish ()
  "A hit names file, line and text."
  (let ((files (mapcar (lambda (f)
                         (file-relative-name
                          f claude-manager-language-test--root))
                       (claude-manager-language-test--raw-files)))
        offenders)
    ;; The scan is not vacuous.
    (dolist (name '("bench/bench.py" "bench/bisect_regression.py"
                    "bench/test_bench.py" "bench/fake-program" "bench/bench.el"
                    ".github/workflows/bench.yml" ".github/scripts/bench-base"
                    ".github/ci-allowed-skips" "bin/claude-manager-hook"
                    "Makefile" "manifest.scm" ".gitignore"
                    "docs/screenshots/render.el"))
      (should (member name files)))
    (dolist (file files)
      (dolist (hit (claude-manager-language-test--raw-hits
                    (with-temp-buffer
                      (insert-file-contents
                       (expand-file-name
                        file claude-manager-language-test--root))
                      (buffer-string))))
        (push (format "%s:%d: %s" file (car hit) (cdr hit)) offenders)))
    (should (equal nil (nreverse offenders)))))

(ert-deftest claude-manager-the-language-guard-rejects-spanish-project-text ()
  "Comments, code and messages alike, with or without accents."
  (dolist (line '("# Banco de rendimiento" "# Compara los dos árboles"
                  "echo 'uso: make bench' >&2" "header = [\"escenario\"]"
                  ";; cada ronda" "def test_banco_roto(self):"
                  "name: Sin regresión" "die \"no existe la carpeta: $1\""
                  "Para medir con otro Emacs" "Falla: hacen falta"))
    (ert-info (line)
      (should (equal (list (cons 2 line))
                     (claude-manager-language-test--raw-hits
                      (concat "# fine\n" line "\n")))))))

(ert-deftest claude-manager-the-language-guard-accepts-english-project-text ()
  "Code and English that look like Spanish words are not rejected."
  (dolist (line '("del sys.modules[name]" "LANG=de_DE.UTF-8 en_US" "ls -la *.el"
                  "usage: check-skips OUTPUT_FILE ALLOWLIST_FILE"
                  "portable porous cadastral lost" "MESSAGE = \"Thinking…\" ─ ❯"
                  "for sale: a solo run, no problem"))
    (ert-info (line)
      (should-not (claude-manager-language-test--raw-hits line)))))

(provide 'claude-manager-language-test)
;;; claude-manager-language-test.el ends here
