# Uso: guix shell --pure -m manifest.scm -- make test
EMACS ?= emacs
BATCH  = $(EMACS) -Q --batch -L . -L test

SRCS   = $(filter-out %-autoloads.el,$(wildcard *.el))
TESTS  = $(wildcard test/*-test.el)
LOAD_TESTS = $(foreach t,$(TESTS),-l $(t))

# Selectores ERT: los tests de integración llevan :tags '(:integration);
# los lentos o de medición, :slow o :bench.
UNIT_SELECTOR = '(not (or (tag :integration) (tag :slow) (tag :bench)))
ALL_SELECTOR  = '(not (tag :bench))

.PHONY: test test-unit test-bench compile lint clean

test:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(ALL_SELECTOR))"

test-unit:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(UNIT_SELECTOR))"

test-bench:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit '(tag :bench))"

compile:
	@test -z "$(SRCS)" || $(BATCH) --eval "(setq byte-compile-error-on-warn t)" -f batch-byte-compile $(SRCS)

lint:
	@test -z "$(SRCS)" || $(BATCH) --eval "(checkdoc-file-list (quote ($(foreach f,$(SRCS),\"$(f)\"))))" 2>&1

clean:
	rm -f *.elc test/*.elc
