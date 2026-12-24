# Tasks

## 1. Headers

- [x] 1.1 Add the `URL` header to `claude-manager.el`. Verify that `package-buffer-info` returns the URL, version 0.1.0 and the dependencies.
- [x] 1.2 Add `.elpaignore`. Verified with `package-vc-install` in a clean home on Emacs 31.1 and 30.2: 17 files compiled, none failed, and the package loads.

## Workflow follow-up

- Once everything is in `main` with the CI green, create the annotated tag `v0.1.0` on that commit and push it.
- Verify that the package installs from the tag in a clean Emacs.
