;; Development and test environment: guix shell --pure -m manifest.scm -- make test

(use-modules (guix packages)
             (gnu packages emacs)
             (gnu packages emacs-xyz)
             (gnu packages base)
             (gnu packages bash)
             (gnu packages admin)
             (gnu packages web)
             (gnu packages linux)
             (gnu packages ssh)
             (gnu packages perl)
             (gnu packages version-control)
             (gnu packages shells))

(packages->manifest
 (list emacs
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
       perl
       dash
       git))
