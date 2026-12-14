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

.PHONY: test test-unit test-bench test-ssh compile lint clean

test:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(ALL_SELECTOR))"

test-unit:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(UNIT_SELECTOR))"

test-bench:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit '(tag :bench))"

# Contra un host real: CLAUDE_MANAGER_TEST_SSH_HOST=mac make test-ssh
test-ssh:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit '(tag :ssh))"

compile:
	@test -z "$(SRCS)" || $(BATCH) --eval "(setq byte-compile-error-on-warn t)" -f batch-byte-compile $(SRCS)

# checkdoc-file avisa por `display-warning'; si el buffer *Warnings* existe al
# final, hubo hallazgos y el objetivo falla.  Los métodos `cl-defmethod' no
# repiten el docstring del genérico, así que no se exige docstring a todo.
CHECKDOC = (progn (require (quote checkdoc)) \
  (setq checkdoc-force-docstrings-flag nil) \
  (dolist (f (quote ($(foreach f,$(SRCS),"$(f)")))) (checkdoc-file f)) \
  (when (get-buffer "*Warnings*") (kill-emacs 1)))

lint:
	@test -z "$(SRCS)" || $(BATCH) --eval '$(CHECKDOC)' 2>&1

clean:
	rm -f *.elc test/*.elc
