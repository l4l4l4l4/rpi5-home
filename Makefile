SHELL := /usr/bin/env bash
.DELETE_ON_ERROR:
DEVICE ?= supermini-relay
PORT ?= $(DEVICE).local
ESPHOME = nix run --no-update-lock-file .\#esphome --
SOPS = nix run --no-update-lock-file .\#sops --
ESPHOME_SECRETS = esphome/secrets.yaml $(patsubst secrets/esphome-%.yaml,esphome/.credentials/%.key,$(wildcard secrets/esphome-$(DEVICE).yaml))

.PHONY: validate compile flash logs fmt check eval build secrets-edit deploy deploy-dry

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
