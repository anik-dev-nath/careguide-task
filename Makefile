APP_NAME := hello-devops
VERSION  := $(shell cat VERSION)
REVISION := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
CREATED  := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)

# docker-compose.yml reads VERSION through this.
export APP_VERSION := $(VERSION)

.PHONY: help test lint fmt build run image image-size scan up down logs monitoring load health rules \
	k8s-up k8s-deploy k8s-status k8s-rollout k8s-down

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

image: ## build the container image for this platform
	docker build \
		--build-arg VERSION=$(VERSION) \
		--build-arg REVISION=$(REVISION) \
		--build-arg CREATED=$(CREATED) \
		-t $(APP_NAME):$(VERSION) .

image-size: image ## print the final image size
	@docker image ls $(APP_NAME):$(VERSION) --format '{{.Repository}}:{{.Tag}} {{.Size}}'

scan: image ## fail on CRITICAL findings, then list HIGH and CRITICAL
	trivy image --scanners vuln --severity CRITICAL --exit-code 1 --ignore-unfixed $(APP_NAME):$(VERSION)
	trivy image --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed $(APP_NAME):$(VERSION)

up: ## start the app
	docker compose up -d --build

down: ## stop everything and remove volumes
	docker compose --profile monitoring down -v

logs: ## follow the app logs
	docker compose logs -f app

monitoring: ## start the app plus prometheus, grafana, loki, alloy, node-exporter and cadvisor
	docker compose --profile monitoring up -d --build
	@echo "grafana: http://localhost:3000 (credentials from .env)"

load: ## drive traffic at the local app so the dashboards have data
	./scripts/load.sh --duration 120 --rate 8

health: ## run the system health check against this machine
	./scripts/system_health.sh

rules: ## validate and unit test the prometheus alert rules
	promtool check rules monitoring/prometheus/rules/alerts.yml
	promtool test rules monitoring/prometheus/rules/alerts_test.yml

k8s-up: ## create the local k3d cluster
	k3d cluster create --config k8s/k3d-cluster.yaml

k8s-deploy: image ## import the image and apply the local overlay
	@test -f k8s/overlays/local/secrets.env || \
		{ echo "copy k8s/overlays/local/secrets.env.example to secrets.env first"; exit 1; }
	k3d image import $(APP_NAME):$(VERSION) -c $(APP_NAME)
	kubectl apply -k k8s/overlays/local
	kubectl -n $(APP_NAME) rollout status deployment/$(APP_NAME) --timeout=180s
	@echo "app: curl -H 'Host: app.localhost' http://localhost:8088/"

k8s-status: ## show pods, service, ingress and hpa
	kubectl -n $(APP_NAME) get pods -o wide
	kubectl -n $(APP_NAME) get service,ingress,hpa

k8s-rollout: ## roll forward and undo while counting failed requests
	./scripts/k8s-rollout-demo.sh

k8s-down: ## delete the local cluster
	k3d cluster delete $(APP_NAME)
