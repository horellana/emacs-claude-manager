# Usage: guix shell --pure -m manifest.scm -- make -j4 test
#   make test         one Emacs per test/*-test.el file (in parallel with -j);
#                     logs in test/.logs/<file>.log, joined in test/.logs/all.log
#   make test-serial  all the tests in a single Emacs
# Performance benchmark, inside guix shell -m bench/manifest.scm:
#   make bench        compare the current tree with REF (default origin/main);
#                     takes EMACS= and, in BENCH_ARGS, options of bench/bench.py
#   make bench-bisect GOOD=commit [BAD=HEAD]  find the commit that introduced a
#                     regression; takes EMACS= and, in BENCH_ARGS, options of
#                     bench/bisect_regression.py
#   make bench-test   benchmark tests that do not measure: no display or Emacs
#   make bench-test-integration  benchmark tests with weston and a PGTK Emacs
EMACS ?= emacs
BATCH  = $(EMACS) -Q --batch -L . -L test

SRCS   = $(filter-out %-autoloads.el,$(wildcard *.el))
TESTS  = $(wildcard test/*-test.el)
LOAD_TESTS = $(foreach t,$(TESTS),-l $(t))
LOGDIR = test/.logs
LOGS   = $(patsubst test/%.el,$(LOGDIR)/%.log,$(TESTS))

# ERT selectors: integration tests carry :tags '(:integration);
# slow or measuring ones, :slow or :bench.
UNIT_SELECTOR = '(not (or (tag :integration) (tag :slow) (tag :bench)))
ALL_SELECTOR  = '(not (tag :bench))

# Performance benchmark (bench/).
REF ?= origin/main
BAD ?= HEAD
BENCH_ARGS ?=
BENCH_TESTS = python3 -B -m unittest discover -s bench -p

.PHONY: test test-serial test-unit test-bench test-ssh compile lint clean
.PHONY: bench bench-bisect bench-test bench-test-integration

bench:
	EMACS='$(EMACS)' python3 -B bench/bench.py '$(REF)' . $(BENCH_ARGS)

bench-bisect:
	@test -n '$(GOOD)' || { echo 'usage: make bench-bisect GOOD=commit [BAD=HEAD]' >&2; exit 1; }
	EMACS='$(EMACS)' python3 -B bench/bisect_regression.py '$(GOOD)' '$(BAD)' $(BENCH_ARGS)

bench-test:
	$(BENCH_TESTS) test_bench.py
	$(BENCH_TESTS) test_bisect_regression.py

bench-test-integration:
	EMACS='$(EMACS)' $(BENCH_TESTS) test_bench_integration.py

test-serial:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(ALL_SELECTOR))"

# Each file runs in its own Emacs.  A failing file does not stop the others: it
# leaves <log>.fail and `test' exits with an error at the end, with a complete
# all.log.
.PHONY: FORCE
FORCE:

$(LOGDIR)/%.log: test/%.el FORCE
	@mkdir -p $(LOGDIR)
	@rm -f $@ $@.fail
	@$(BATCH) -l ert -l $< --eval "(ert-run-tests-batch-and-exit $(ALL_SELECTOR))" > $@ 2>&1 || touch $@.fail

test: $(LOGS)
	@mkdir -p $(LOGDIR)
	@rm -f $(LOGDIR)/all.log
	@for f in $(LOGS); do cat $$f; done > $(LOGDIR)/all.log
	@cat $(LOGDIR)/all.log
	@failed=; for f in $(LOGS); do \
	  if [ -e $$f.fail ]; then failed="$$failed $$f"; fi; done; \
	if [ -n "$$failed" ]; then echo "make: files with failures:$$failed" >&2; exit 1; fi

test-unit:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(UNIT_SELECTOR))"

test-bench:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit '(tag :bench))"

# Against a real host: CLAUDE_MANAGER_TEST_SSH_HOST=mac make test-ssh
test-ssh:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit '(tag :ssh))"

compile:
	@test -z "$(SRCS)" || $(BATCH) --eval "(setq byte-compile-error-on-warn t)" -f batch-byte-compile $(SRCS)

# checkdoc-file reports through `display-warning'; if the *Warnings* buffer
# exists at the end, there were findings and the target fails.  `cl-defmethod'
# methods do not repeat the docstring of the generic, so a docstring is not
# required of everything.
CHECKDOC = (progn (require (quote checkdoc)) \
  (setq checkdoc-force-docstrings-flag nil) \
  (dolist (f (quote ($(foreach f,$(SRCS),"$(f)")))) (checkdoc-file f)) \
  (when (get-buffer "*Warnings*") (kill-emacs 1)))

lint:
	@test -z "$(SRCS)" || $(BATCH) --eval '$(CHECKDOC)' 2>&1

clean:
	rm -f *.elc test/*.elc
	rm -rf test/.logs
