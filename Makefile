# devops-automation-toolkit - developer convenience targets
#
# Lint targets shell out to standard tools. Each `which` guard prints a clear
# hint instead of a cryptic "command not found" if a linter is missing.

SHELL      := /usr/bin/env bash
PY_FILES   := $(wildcard python/*.py)
SH_FILES   := $(wildcard bash/*.sh)
PS_FILES   := $(wildcard powershell/*.ps1)

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show this help.
	@grep -hE '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

.PHONY: lint
lint: lint-python lint-shell lint-powershell ## Run all linters.

.PHONY: lint-python
lint-python: ## Lint Python with ruff (falls back to flake8).
	@if command -v ruff >/dev/null 2>&1; then \
		echo ">> ruff check"; ruff check python/; \
	elif command -v flake8 >/dev/null 2>&1; then \
		echo ">> flake8"; flake8 --max-line-length=120 python/; \
	else \
		echo "ruff/flake8 not found. Install: pip install -r python/requirements.txt"; exit 1; \
	fi

.PHONY: format
format: ## Auto-format & auto-fix Python with ruff.
	@command -v ruff >/dev/null 2>&1 || { echo "ruff not found"; exit 1; }
	ruff check --fix python/
	ruff format python/

.PHONY: lint-shell
lint-shell: ## Lint Bash scripts with shellcheck.
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck not found. See https://www.shellcheck.net"; exit 1; }
	@echo ">> shellcheck"; shellcheck -x $(SH_FILES)

.PHONY: lint-powershell
lint-powershell: ## Lint PowerShell with PSScriptAnalyzer (skipped if pwsh absent).
	@if command -v pwsh >/dev/null 2>&1; then \
		echo ">> Invoke-ScriptAnalyzer"; \
		pwsh -NoProfile -Command "Invoke-ScriptAnalyzer -Path powershell -Recurse -EnableExit"; \
	else \
		echo "pwsh not found; skipping PowerShell lint."; \
	fi

.PHONY: syntax
syntax: ## Quick syntax check (py_compile + bash -n) with no external linters.
	@for f in $(PY_FILES); do python3 -m py_compile "$$f" && echo "OK $$f"; done
	@for f in $(SH_FILES); do bash -n "$$f" && echo "OK $$f"; done

.PHONY: clean
clean: ## Remove caches and generated reports.
	rm -rf python/__pycache__ .ruff_cache .pytest_cache reports/ out/
	find . -name '*.pyc' -delete
