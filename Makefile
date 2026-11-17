SHELL := /usr/bin/env bash
DEVICE ?= supermini-relay
PORT ?= $(DEVICE).local
ESPHOME = nix run --no-update-lock-file .\#esphome --

.PHONY: validate compile flash logs fmt check eval build secrets-edit deploy deploy-dry

validate: ; $(ESPHOME) config "esphome/$(DEVICE).yaml"
compile: ; umask 077; $(ESPHOME) compile "esphome/$(DEVICE).yaml"
flash: compile ; $(ESPHOME) upload "esphome/$(DEVICE).yaml" --device "$(PORT)"
logs: ; $(ESPHOME) logs "esphome/$(DEVICE).yaml" --device "$(PORT)"
