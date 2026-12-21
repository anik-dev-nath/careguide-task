# careguide-task

A small Go web service taken from source to a scanned container, deployed two ways: to EC2
with Terraform and GitHub Actions, and to a local Kubernetes cluster with Kustomize. It is
observed with Prometheus, Grafana, Loki, Alloy, Node Exporter and cAdvisor, and the host it
runs on is checked by a Bash script.

Everything in this README was run on the machine described under Prerequisites. Where
something could not be run, it says so.

## Repository layout

```
.
├── app/                      Go module: main.go, server.go, metrics.go, config.go, tests
├── Dockerfile                multi-stage, distroless runtime
├── docker-compose.yml        app, plus the monitoring profile
├── Makefile                  test, lint, image, up, monitoring, k8s-*, health, rules
├── VERSION
├── .github/workflows/
│   ├── ci.yml                pull requests
│   ├── release.yml           push to main: build, push, scan, deploy staging
│   ├── deploy.yml            reusable deploy, smoke test, rollback
│   └── promote.yml           manual promotion of a tag to production
├── terraform/
│   ├── bootstrap/            S3 state bucket, local state
│   ├── shared/               ECR, GitHub OIDC provider, CI roles
│   ├── modules/app_host/     security group, instance profile, log group, EC2, EIP
│   └── envs/{staging,production}/
├── k8s/
│   ├── k3d-cluster.yaml
│   ├── base/                 namespace, deployment, service, ingress, hpa, pdb
│   └── overlays/local/
├── monitoring/
│   ├── prometheus/           prometheus.yml, rules/alerts.yml, rules/alerts_test.yml
│   ├── loki/loki.yml
│   ├── alloy/config.alloy
│   └── grafana/              provisioning and three dashboards
├── scripts/
│   ├── system_health.sh      the host health check
│   ├── deploy-app.sh         installed on the instance as /usr/local/bin/deploy-app
│   ├── load.sh               traffic generator
│   └── k8s-rollout-demo.sh   rolling update and rollback, with a request counter
├── ops/{systemd,cron}/       timer and cron entry for the health script
└── docs/{images,evidence}/
```

## Prerequisites

These are the versions I tested with, not minimums. The host is Windows 11 with WSL2
(Ubuntu 24.04); every Linux command below ran inside WSL.

| Tool | Version | Needed for |
|---|---|---|
| Go | 1.27.5 | building and testing the app |
| Docker Engine | 29.10.2 | images and compose |
| Docker Compose | v2 plugin | the local stack |
| Terraform | 1.15.8 | infrastructure |
| k3d | 5.9.0 | the local Kubernetes cluster |
| kubectl | 1.37.4 | Kubernetes |
| golangci-lint | 2.16.0 | Go linting |
| hadolint | 2.16.1 | Dockerfile linting |
| Trivy | 0.77.0 | image scanning |
| shellcheck | 0.12.0 | shell linting |
| shfmt | 3.15.0 | shell formatting |
| kubeconform | 0.8.0 | manifest validation |
| promtool | 3.17.0 | alert rule tests |
| jq | 1.7 | reading `--json` health output |
| AWS CLI | 2.44.1 | Terraform and SSM |

hadolint, shellcheck, trivy, promtool and kubeconform can all run from their Docker images
if you would rather not install them.

## Quick start

```sh
cp .env.example .env
# set GF_SECURITY_ADMIN_USER and GF_SECURITY_ADMIN_PASSWORD, Grafana will not start without them
docker compose --profile monitoring up -d --build
```

Then:

- The app is on http://localhost:8080 (`/`, `/health`, `/metrics`).
- Grafana is on http://localhost:3000, with the credentials you put in `.env`.
- The dashboards are provisioned into the "DevOps Task" folder: Application, Host and
  Containers. Datasources are provisioned too, so there is nothing to click through.

Grafana is the only service with a published port. Prometheus, Loki, Alloy, Node Exporter
and cAdvisor sit on an internal Docker network and are not reachable from the host.

To run the app on its own, without the monitoring stack, `docker compose up -d --build` or
`make up`.

To generate traffic so the dashboards have something to show:

```sh
./scripts/load.sh --duration 120 --rate 8
```

Stop everything and remove the volumes with `make down`.

## Running the pieces

### Tests

```sh
make test     # go test -race with coverage, prints the total
make lint     # gofmt check and golangci-lint
```

Coverage is 81.7% of statements. CI fails under 70%, which is a floor against regression
rather than a target.

### The image

```sh
make image         # build with the version baked in
make image-size    # print the final size
make scan          # fail on CRITICAL, then list HIGH and CRITICAL
```

The final image is 20.3MB.

### The health script

```sh
./scripts/system_health.sh --help
./scripts/system_health.sh --cpu 90 --mem 85 --disk 80
./scripts/system_health.sh --json --log-file /tmp/health.txt
```

Linux only, because it reads `/proc`. Exit codes are 0 healthy, 1 warning, 2 critical,
3 unknown. `ops/systemd/` has a service and timer that run it every 5 minutes, and
`ops/cron/system-health` is the cron equivalent.

### Terraform

Run the roots in this order. Each one needs the previous.

```sh
cd terraform/bootstrap && terraform init && terraform apply    # creates the state bucket
cd ../shared && terraform init -backend-config=backend.hcl && terraform apply
cd ../envs/staging && terraform init -backend-config=backend.hcl && terraform apply
```

`backend.hcl` holds the state bucket name, which contains the AWS account ID, so it is
gitignored. Copy `backend.hcl.example` and fill it in.

`terraform/bootstrap` keeps its state locally and is the documented exception: it creates
the bucket every other root stores state in, so it cannot store its state there itself.

### Kubernetes

```sh
make k8s-up       # create the k3d cluster
cp k8s/overlays/local/secrets.env.example k8s/overlays/local/secrets.env
make k8s-deploy   # build, import into the cluster, apply the overlay
make k8s-status
curl -H "Host: app.localhost" http://localhost:8088/
make k8s-down
```
