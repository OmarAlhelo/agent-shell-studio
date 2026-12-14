EMACS ?= emacs
ELPA ?= $(HOME)/.config/emacs/elpa
DEPS = agent-shell shell-maker acp nerd-icons
LOAD = $(foreach d,$(DEPS),-L "$(lastword $(sort $(wildcard $(ELPA)/$(d)-2*)))")
BATCH = $(EMACS) -Q --batch -L . $(LOAD)

.PHONY: all compile test clean

all: compile test

compile: ## Byte-compile, treating warnings as errors
	$(BATCH) --eval "(setq byte-compile-error-on-warn t)" -f batch-byte-compile agent-shell-studio.el

test: ## Run the tests, with a fake agent (needs python3)
	$(BATCH) -l test/agent-shell-studio-test.el -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc
