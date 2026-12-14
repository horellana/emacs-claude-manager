;; Entorno de desarrollo y pruebas: guix shell --pure -m manifest.scm -- make test
;;
;; emacs-claude-code de Guix (0.10.1) empaqueta otro código, sin la API que
;; usa este proyecto (claude-code-program-switches, claude-code-event-hook).
;; Se fija aquí la rama principal de stevemolitor/claude-code.el.

(use-modules (guix packages)
             (guix git-download)
             (guix build-system emacs)
             ((guix licenses) #:prefix license:)
             (gnu packages emacs)
             (gnu packages emacs-xyz)
             (gnu packages base)
             (gnu packages bash)
             (gnu packages admin)
             (gnu packages web)
             (gnu packages linux)
             (gnu packages ssh)
             (gnu packages perl))

(define emacs-claude-code-pinned
  (let ((commit "03199df8b3a1e9cd4857f0851f7a912ba524aff3")
        (revision "0"))
    (package
      (name "emacs-claude-code-pinned")
      (version (git-version "0.4.5" revision commit))
      (source
       (origin
         (method git-fetch)
         (uri (git-reference
               (url "https://github.com/stevemolitor/claude-code.el")
               (commit commit)))
         (file-name (git-file-name name version))
         (sha256
          (base32 "1yd5h2zb47nc4s9fdx48nv3l346qxidc537af33hj4mqidc6n0p5"))))
      (build-system emacs-build-system)
      (arguments (list #:tests? #f))
      (propagated-inputs (list emacs-transient emacs-eat emacs-inheritenv))
      (home-page "https://github.com/stevemolitor/claude-code.el")
      (synopsis "Claude Code integration for Emacs")
      (description "Runs the Claude Code CLI in an Emacs terminal buffer.")
      (license license:asl2.0))))

(packages->manifest
 (list emacs
       emacs-claude-code-pinned
       emacs-eat
       emacs-transient
       coreutils
       bash
       gnu-make
       grep
       sed
       jq
       netcat-openbsd
       openssh
       procps
       util-linux
       perl))
