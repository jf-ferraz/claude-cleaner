SHELL := /usr/bin/env bash

.PHONY: syntax smoke hardening wizard test doctor

syntax:
	for f in claude-cleaner.sh lib/*.sh tests/*.sh bin/claude-cleaner; do bash -n "$$f"; done
	python3 -m py_compile scripts/*.py

smoke:
	bash tests/smoke.sh

hardening:
	bash tests/hardening.sh

wizard:
	bash tests/config_wizard.sh

test: syntax smoke hardening wizard

doctor:
	bash claude-cleaner.sh doctor
