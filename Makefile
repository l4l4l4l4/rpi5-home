SHELL := /usr/bin/env bash
.DELETE_ON_ERROR:
DEVICE ?= supermini-relay
PORT ?= $(DEVICE).local
ESPHOME = nix run --no-update-lock-file .\#esphome --
SOPS = nix run --no-update-lock-file .\#sops --

.PHONY: validate compile flash logs fmt check eval build secrets-edit deploy deploy-dry

esphome/secrets.yaml: secrets/rpi5-home.yaml
	umask 077; $(SOPS) --decrypt --extract '["esphome_device_secrets"]' --output $@ $<

validate: esphome/secrets.yaml ; $(ESPHOME) config "esphome/$(DEVICE).yaml"
compile: esphome/secrets.yaml ; umask 077; $(ESPHOME) compile "esphome/$(DEVICE).yaml"
flash: compile ; $(ESPHOME) upload "esphome/$(DEVICE).yaml" --device "$(PORT)"
logs: esphome/secrets.yaml ; $(ESPHOME) logs "esphome/$(DEVICE).yaml" --device "$(PORT)"
