# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only

GO ?= $(shell command -v go 2>/dev/null || echo "$(HOME)/.local/go/bin/go")
CGO_ENABLED := 0
export CGO_ENABLED

BIN_DIR := bin
GUI_BIN := $(BIN_DIR)/obelisk-mygo
TUI_BIN := $(BIN_DIR)/obelisk-tui
LDFLAGS := -s -w

.PHONY: all test test-race vet bench build build-gui build-tui build-darwin bundle-macos e2e iterate clean

all: vet test build

test:
	$(GO) test -count=1 ./...

test-race:
	$(GO) test -count=1 -v ./...

vet:
	$(GO) tool mygo vet .

bench:
	$(GO) test -run '^$$' -bench . -benchmem ./store/... ./uiapp/...

build: build-gui build-tui

build-gui:
	@mkdir -p $(BIN_DIR)
	$(GO) build -trimpath -tags mygo_noinspector -ldflags "$(LDFLAGS)" -o $(GUI_BIN) ./cmd/obelisk-mygo

build-tui:
	@mkdir -p $(BIN_DIR)
	$(GO) build -trimpath -ldflags "$(LDFLAGS)" -o $(TUI_BIN) ./cmd/obelisk-tui

build-darwin:
	@mkdir -p $(BIN_DIR)
	GOOS=darwin GOARCH=arm64 $(GO) build -trimpath -tags mygo_noinspector -ldflags "$(LDFLAGS)" -o $(BIN_DIR)/obelisk-mygo-darwin-arm64 ./cmd/obelisk-mygo
	GOOS=darwin GOARCH=arm64 $(GO) build -trimpath -ldflags "$(LDFLAGS)" -o $(BIN_DIR)/obelisk-tui-darwin-arm64 ./cmd/obelisk-tui
	GOOS=darwin GOARCH=amd64 $(GO) build -trimpath -tags mygo_noinspector -ldflags "$(LDFLAGS)" -o $(BIN_DIR)/obelisk-mygo-darwin-amd64 ./cmd/obelisk-mygo
	GOOS=darwin GOARCH=amd64 $(GO) build -trimpath -ldflags "$(LDFLAGS)" -o $(BIN_DIR)/obelisk-tui-darwin-amd64 ./cmd/obelisk-tui

bundle-macos:
	$(GO) tool mygo build -platform darwin/arm64 -skip-dmg .

e2e:
	./scripts/e2e-live.sh

iterate:
	./scripts/iterate.sh

clean:
	rm -rf $(BIN_DIR) dist
