# Runs directly on the driver machine against the pinned inference server
# (dgx:8888, sglang). Every target below runs in place against this checkout.

TRIALS ?= 10

.DEFAULT_GOAL := help

.PHONY: help build test run-tests preflight config-smoke anchor-selftest trial run-all score clean

help:
	@echo "Targets (run directly on the driver):"
	@echo "  preflight       verify every experimental control, write results/preflight.json"
	@echo "  config-smoke    prove each agent routes to the pinned provider/model"
	@echo "  anchor-selftest build the reference pngdec and run the frozen anchor suite against it"
	@echo "  trial           run one trial: make trial AGENT=hax N=1  (N=0 is a shakedown, never scored)"
	@echo "  run-all         TRIALS=$(TRIALS) trials per agent, alternating order"
	@echo "  score           anchor + cross-matrix + catch rate + time-to-finished (builds the reference first)"
	@echo "  build           build the reference pngdec binary"
	@echo "  test            alias for anchor-selftest"
	@echo "  run-tests       alias for anchor-selftest"
	@echo "  clean           remove generated build artifacts and agent workspaces"

build:
	go build -C spec/reference -o "$(CURDIR)/spec/reference/pngdec-reference" .

anchor-selftest: build
	PNGDEC_BIN="$(CURDIR)/spec/reference/pngdec-reference" go test -C spec/anchor -count=1 -v ./...

test: anchor-selftest

run-tests: anchor-selftest

preflight:
	bash harness/preflight.sh

config-smoke:
	bash harness/config-smoke.sh

trial:
	@test -n "$(AGENT)" || (echo "usage: make trial AGENT=hax N=1" && exit 1)
	bash harness/trial.sh $(AGENT) $(N)

run-all:
	bash harness/run-all.sh $(TRIALS)

# Depends on anchor-selftest so the reference binary score.py needs for its
# over-strict check always exists first -- scoring without it would silently
# report every trial's suite as over-strict instead of failing.
score: anchor-selftest
	python3 harness/score.py

clean:
	rm -rf spec/reference/pngdec-reference worktrees "$(HOME)/.cache/compare-agents/worktrees"
