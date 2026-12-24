# Uso: guix shell --pure -m manifest.scm -- make -j4 test
#   make test         un Emacs por archivo test/*-test.el (en paralelo con -j);
#                     logs en test/.logs/<archivo>.log, unidos en test/.logs/all.log
#   make test-serial  todos los tests en un solo Emacs
# Banco de rendimiento, dentro de guix shell -m bench/manifest.scm:
#   make bench        compara el árbol actual con REF (por defecto origin/main);
#                     acepta EMACS= y, en BENCH_ARGS, opciones de bench/bench.py
#   make bench-bisect GOOD=commit [BAD=HEAD]  busca el commit que introdujo una
#                     regresión; acepta EMACS= y, en BENCH_ARGS, opciones de
#                     bench/bisect_regression.py
#   make bench-test   tests del banco que no miden: sin pantalla ni Emacs
#   make bench-test-integration  tests del banco con weston y un Emacs PGTK
EMACS ?= emacs
BATCH  = $(EMACS) -Q --batch -L . -L test

SRCS   = $(filter-out %-autoloads.el,$(wildcard *.el))
TESTS  = $(wildcard test/*-test.el)
LOAD_TESTS = $(foreach t,$(TESTS),-l $(t))
LOGDIR = test/.logs
LOGS   = $(patsubst test/%.el,$(LOGDIR)/%.log,$(TESTS))

# Selectores ERT: los tests de integración llevan :tags '(:integration);
# los lentos o de medición, :slow o :bench.
UNIT_SELECTOR = '(not (or (tag :integration) (tag :slow) (tag :bench)))
ALL_SELECTOR  = '(not (tag :bench))

# Banco de rendimiento (bench/).
REF ?= origin/main
BAD ?= HEAD
BENCH_ARGS ?=
BENCH_TESTS = python3 -B -m unittest discover -s bench -p

.PHONY: test test-serial test-unit test-bench test-ssh compile lint clean
.PHONY: bench bench-bisect bench-test bench-test-integration

bench:
	EMACS='$(EMACS)' python3 -B bench/bench.py '$(REF)' . $(BENCH_ARGS)

bench-bisect:
	@test -n '$(GOOD)' || { echo 'uso: make bench-bisect GOOD=commit [BAD=HEAD]' >&2; exit 1; }
	EMACS='$(EMACS)' python3 -B bench/bisect_regression.py '$(GOOD)' '$(BAD)' $(BENCH_ARGS)

bench-test:
	$(BENCH_TESTS) test_bench.py
	$(BENCH_TESTS) test_bisect_regression.py

bench-test-integration:
	EMACS='$(EMACS)' $(BENCH_TESTS) test_bench_integration.py

test-serial:
	$(BATCH) -l ert $(LOAD_TESTS) --eval "(ert-run-tests-batch-and-exit $(ALL_SELECTOR))"

# Cada archivo corre en su propio Emacs.  Un archivo que falla no detiene a los
# demás: deja <log>.fail y `test' sale con error al final, con all.log completo.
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
	if [ -n "$$failed" ]; then echo "make: archivos con fallos:$$failed" >&2; exit 1; fi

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
	rm -rf test/.logs
