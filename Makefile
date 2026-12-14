SHELL := /usr/bin/env bash
.DELETE_ON_ERROR:
DEVICE ?= plant-relay
PORT ?= $(DEVICE).local
TARGET ?= boobay@rpi5-home.local
ESPHOME = nix run --no-update-lock-file .\#esphome --
SOPS = nix run --no-update-lock-file .\#sops --
ESPHOME_SECRETS = esphome/secrets.yaml $(patsubst secrets/esphome-%.yaml,esphome/.credentials/%.key,$(wildcard secrets/esphome-$(DEVICE).yaml))

.PHONY: validate compile flash logs fmt check eval build secrets-edit deploy

define extract-secret
	set -eu; umask 077; mkdir -p esphome/.credentials; \
	tmp=$$(mktemp esphome/.credentials/.sops.XXXXXX); trap 'rm -f -- "$$tmp"' EXIT; \
	$(SOPS) --decrypt --extract '["$(1)"]' --output "$$tmp" "$<"; \
	mv -fT -- "$$tmp" "$@"
endef

esphome/secrets.yaml: secrets/rpi5-home.yaml
	$(call extract-secret,esphome_device_secrets)

esphome/.credentials/%.key: secrets/esphome-%.yaml
	$(call extract-secret,api_encryption_key)

validate: $(ESPHOME_SECRETS) ; $(ESPHOME) config "esphome/$(DEVICE).yaml"
compile: $(ESPHOME_SECRETS) ; umask 077; $(ESPHOME) compile "esphome/$(DEVICE).yaml"
flash: compile ; $(ESPHOME) upload "esphome/$(DEVICE).yaml" --device "$(PORT)"
logs: $(ESPHOME_SECRETS) ; $(ESPHOME) logs "esphome/$(DEVICE).yaml" --device "$(PORT)"

fmt: ; nix fmt --no-update-lock-file
check: ; nix flake check --no-update-lock-file
eval: ; nix eval --no-update-lock-file .#nixosConfigurations.rpi5-home.config.system.build.toplevel.drvPath
build: ; nix build --no-update-lock-file --no-link .#nixosConfigurations.rpi5-home.config.system.build.toplevel
secrets-edit: ; $(SOPS) secrets/rpi5-home.yaml
deploy: ; nixos-rebuild switch --flake .#rpi5-home --build-host "$(TARGET)" --target-host "$(TARGET)" --elevate=sudo
