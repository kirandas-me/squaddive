# SquadDive: common tasks. Run `make help` for the list.
APP := app/build/SquadDive.app

.PHONY: help app debug run test selftest prompt-check hands-probe cursors-probe windows-probe drops-probe bench screenshots lint dmg smoke release-check release-draft clean

help: ## Show this list
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-14s %s\n", $$1, $$2}'

app: ## Build and sign app/build/SquadDive.app (release)
	cd app && ./scripts/build-app.sh

debug: ## Build a debug app bundle
	cd app && ./scripts/build-app.sh debug

run: ## Open the built app
	open $(APP)

test: ## Unit tests (no permissions, network or model calls)
	cd app && ./scripts/test.sh

selftest: ## On-device checks of the hands and the sandbox (no model calls)
	app/scripts/probe.sh --selftest

prompt-check: ## Check every agent's system prompt and tools (free token count, no model calls)
	app/scripts/probe.sh --scratch --prompt-check

hands-probe: ## Background hands against real apps (TextEdit, Calculator; no model calls)
	app/scripts/probe.sh --hands-probe

cursors-probe: ## Three agents in three real apps at once, each with its own cursor (no model calls)
	app/scripts/probe.sh --scratch --cursors-probe

windows-probe: ## Two agents in overlapping Chrome windows keep to their own, whatever the user does (no model calls)
	app/scripts/probe.sh --scratch --windows-probe

drops-probe: ## Drag agents onto a folder, a file and a window, alone and as a group (no model calls)
	app/scripts/probe.sh --scratch --drops-probe

bench: ## Time real jobs on real models and check the results (model calls; make bench MODELS="claude-haiku-5-5")
	app/bench/bench.py $(or $(MODELS),claude-haiku-5-5)

screenshots: ## Retake docs/ui-shots with sample data in a scratch folder (no model calls)
	app/scripts/probe.sh --scratch --demo-ui | tee /dev/stderr | awk '/^dir /{print $$2}' | xargs -I{} sh -c 'cp {}/*.png docs/ui-shots/'

lint: ## Check the scripts, the workflows, the docs' links, and that nothing private is in the repository
	app/scripts/lint.sh
	python3 app/scripts/check-repo.py

dmg: ## Build the download: app/build/dist with SquadDive.dmg, its SBOM and checksums
	app/scripts/dmg.sh

smoke: ## Install the built download into a scratch folder with install.sh and check it (run make dmg first)
	app/scripts/smoke.sh

release-check: ## Everything to check before pushing a release tag (docs/RELEASING.md)
	app/scripts/release-check.sh

release-draft: ## Build the download, check it, and put it on a draft GitHub release (not public until you publish it)
	app/scripts/dmg.sh
	app/scripts/smoke.sh
	app/scripts/draft.sh

clean: ## Remove build outputs
	rm -rf app/.build app/build
