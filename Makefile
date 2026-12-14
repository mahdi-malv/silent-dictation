APPLICATIONS_DIR ?= /Applications
APP := SilentDictation.app

.PHONY: build install
build:
	@bash build-app.sh

install: build
	@mkdir -p "$(APPLICATIONS_DIR)"
	@ditto ".build/$(APP)" "$(APPLICATIONS_DIR)/$(APP)"
	@echo "Installed $(APPLICATIONS_DIR)/$(APP)"
