APP_NAME := hello-devops
VERSION  := $(shell cat VERSION)

.PHONY: help test lint fmt build run

help:
	@grep -E '^[a-z0-9-]+:.*##' $(MAKEFILE_LIST) | sed 's/:.*## /\t/'

test: ## run unit tests with the race detector and coverage
	cd app && go test -race -coverprofile=coverage.out -covermode=atomic ./...
	cd app && go tool cover -func=coverage.out | tail -1

lint: ## gofmt check and golangci-lint
	@test -z "$$(gofmt -l app)" || { echo "gofmt needed:"; gofmt -l app; exit 1; }
	cd app && golangci-lint run ./...

fmt: ## format Go sources
	gofmt -w app

build: ## build the binary with the version baked in
	cd app && go build -trimpath -ldflags "-s -w -X main.version=$(VERSION)" -o $(APP_NAME) .

run: build ## run the binary locally
	./app/$(APP_NAME)
