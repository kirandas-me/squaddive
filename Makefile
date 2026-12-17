# SquadDive: common tasks. Run `make help` for the list.
APP := app/build/SquadDive.app

.PHONY: help app debug run test selftest prompt-check hands-probe cursors-probe windows-probe drops-probe screenshots dmg release-draft clean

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

screenshots: ## Retake docs/ui-shots with sample data in a scratch folder (no model calls)
	app/scripts/probe.sh --scratch --demo-ui | tee /dev/stderr | awk '/^dir /{print $$2}' | xargs -I{} sh -c 'cp {}/*.png docs/ui-shots/'

dmg: ## Build the download: app/build/dist/SquadDive.dmg and its checksum
	app/scripts/dmg.sh

release-draft: ## Build the download and put it on a draft GitHub release (not public until you publish it)
	app/scripts/dmg.sh --draft

clean: ## Remove build outputs
	rm -rf app/.build app/build
