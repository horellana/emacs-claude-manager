;; Environment of the performance benchmark.  From the root of the repo:
;;
;;   guix shell -m bench/manifest.scm -- nice -n 20 make bench REF=origin/main
;;
;; With --pure, Emacs is the one of this manifest: Guix's PGTK with
;; pgtk-damage.patch, which Guix compiles the first time (it takes a while).  To
;; measure with another PGTK Emacs already installed, pass
;; EMACS=/path/to/emacs to `make'.
;;
;; The patch is added after those of Guix.  If it stops applying to a new
;; version of Emacs, the build fails: there is no falling back to an unpatched
;; Emacs.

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
