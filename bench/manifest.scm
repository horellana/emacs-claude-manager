;; Entorno del banco de rendimiento.  Desde la raíz del repo:
;;
;;   guix shell -m bench/manifest.scm -- nice -n 20 make bench REF=origin/main
;;
;; Con --pure, Emacs es el de este manifiesto: el PGTK de Guix con
;; pgtk-damage.patch, que Guix compila la primera vez (tarda).  Para medir con
;; otro Emacs PGTK ya instalado, pasa EMACS=/ruta/al/emacs a `make'.
;;
;; El parche se añade al final de los de Guix.  Si deja de aplicar en una
;; versión nueva de Emacs, la compilación falla: no hay vuelta a un Emacs sin
;; parche.

(use-modules (guix gexp)
             (guix packages)
             (gnu packages base)
             (gnu packages bash)
             (gnu packages emacs)
             (gnu packages emacs-xyz)
             (gnu packages fontutils)
             (gnu packages fonts)
             (gnu packages freedesktop)
             (gnu packages python)
             (gnu packages version-control))

(define emacs-pgtk-damage
  (package
    (inherit emacs-pgtk)
    (source
     (origin
       (inherit (package-source emacs-pgtk))
       (patches
        (append (origin-patches (package-source emacs-pgtk))
                (list (local-file "pgtk-damage.patch"))))))))

(packages->manifest
 (list emacs-pgtk-damage
       emacs-eat
       emacs-transient
       weston
       python
       git
       gnu-make
       coreutils
       bash
       grep
       sed
       fontconfig
       font-dejavu))
