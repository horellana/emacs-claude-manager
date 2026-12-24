# Tasks

- [x] 1.1 Change the default of the name option and stop setting it at startup (decision 1). Verify that a function set before the first start is used, and the names without configuration.
- [x] 1.2 Set the backend function only if it is nil (decision 2). Verify by loading the file with and without a function set.
- [x] 1.3 Run `make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
