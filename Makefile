SHELL := /usr/bin/env bash
.DELETE_ON_ERROR:
DEVICE ?= plant-relay
PORT ?= $(DEVICE).local
TARGET ?= boobay@rpi5-home.local
ESPHOME_SECRETS = esphome/secrets.yaml $(patsubst secrets/esphome-%.yaml,esphome/.credentials/%.key,$(wildcard secrets/esphome-$(DEVICE).yaml))

.PHONY: validate compile flash logs fmt check eval build secrets-edit deploy

define extract-secret
	set -eu; umask 077; mkdir -p esphome/.credentials; \
	sops_bin="$$(nix-build --no-out-link -A sops)/bin/sops"; \
	tmp=$$(mktemp esphome/.credentials/.sops.XXXXXX); trap 'rm -f -- "$$tmp"' EXIT; \
	"$$sops_bin" --decrypt --extract '["$(1)"]' --output "$$tmp" "$<"; \
	mv -fT -- "$$tmp" "$@"
endef

esphome/secrets.yaml: secrets/rpi5-home.yaml
	$(call extract-secret,esphome_device_secrets)

esphome/.credentials/%.key: secrets/esphome-%.yaml
	$(call extract-secret,api_encryption_key)

validate: $(ESPHOME_SECRETS)
	"$$(nix-build --no-out-link -A esphome)/bin/esphome" config "esphome/$(DEVICE).yaml"

compile: $(ESPHOME_SECRETS)
	umask 077; "$$(nix-build --no-out-link -A esphome)/bin/esphome" compile "esphome/$(DEVICE).yaml"

flash: compile
	"$$(nix-build --no-out-link -A esphome)/bin/esphome" upload "esphome/$(DEVICE).yaml" --device "$(PORT)"

logs: $(ESPHOME_SECRETS)
	"$$(nix-build --no-out-link -A esphome)/bin/esphome" logs "esphome/$(DEVICE).yaml" --device "$(PORT)"

fmt:
	"$$(nix-build --no-out-link -A fmt)/bin/rpi5-home-format"

check:
	nix-build --no-out-link -A allChecks

eval:
	nix-instantiate system.nix -A config.system.build.toplevel

build:
	nix-build --no-out-link system.nix -A config.system.build.toplevel

secrets-edit:
	"$$(nix-build --no-out-link -A sops)/bin/sops" secrets/rpi5-home.yaml

deploy:
	nixos-rebuild switch --no-flake --file ./system.nix \
		--build-host "$(TARGET)" --target-host "$(TARGET)" --elevate=sudo
