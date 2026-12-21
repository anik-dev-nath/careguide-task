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

## Architecture

From a commit to a running container on EC2:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"background": "#FFFFFF", "primaryColor": "#FFFFFF", "primaryTextColor": "#000000", "primaryBorderColor": "#000000", "lineColor": "#000000", "secondaryColor": "#E5E5E5", "tertiaryColor": "#E5E5E5", "clusterBkg": "#E5E5E5", "clusterBorder": "#000000", "fontFamily": "monospace"}}}%%
flowchart LR
  dev[commit] --> pr[pull request]
  pr --> ci[ci.yml<br/>lint, test, scan]
  ci --> merge[merge to main]
  merge --> rel[release.yml<br/>build amd64 + arm64]
  rel --> ecr[(ECR<br/>sha-abc1234<br/>1.0.0)]
  rel --> scan[trivy on the digest]
  scan --> dep[deploy.yml]
  dep -->|ssm send-command| ec2[EC2 instance<br/>deploy-app tag]
  ec2 --> health{smoke test<br/>/health}
  health -->|pass| done[done]
  health -->|fail| rb[deploy-app --rollback]
  ec2 -->|awslogs| cw[(CloudWatch Logs)]
```

The same image on Kubernetes:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"background": "#FFFFFF", "primaryColor": "#FFFFFF", "primaryTextColor": "#000000", "primaryBorderColor": "#000000", "lineColor": "#000000", "secondaryColor": "#E5E5E5", "tertiaryColor": "#E5E5E5", "clusterBkg": "#E5E5E5", "clusterBorder": "#000000", "fontFamily": "monospace"}}}%%
flowchart LR
  client[curl<br/>Host: app.localhost] --> lb[k3d load balancer<br/>:8088]
  lb --> tr[Traefik Ingress]
  tr --> svc[Service<br/>ClusterIP]
  svc --> p1[pod]
  svc --> p2[pod]
  subgraph cfg[config]
    cm[ConfigMap]
    sec[Secret]
  end
  cfg -.envFrom.-> p1
  cfg -.envFrom.-> p2
  hpa[HPA<br/>cpu 70%, 2-5] -.scales.-> svc
  pdb[PodDisruptionBudget<br/>minAvailable 1] -.guards.-> svc
```

Metrics and logs:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"background": "#FFFFFF", "primaryColor": "#FFFFFF", "primaryTextColor": "#000000", "primaryBorderColor": "#000000", "lineColor": "#000000", "secondaryColor": "#E5E5E5", "tertiaryColor": "#E5E5E5", "clusterBkg": "#E5E5E5", "clusterBorder": "#000000", "fontFamily": "monospace"}}}%%
flowchart LR
  app[app<br/>/metrics] --> prom[Prometheus<br/>15s, 15d]
  ne[Node Exporter<br/>host cpu, mem, disk] --> prom
  ca[cAdvisor<br/>per container] --> prom
  sock[/docker.sock/] --> alloy[Alloy<br/>discovery + json parse]
  alloy --> loki[(Loki<br/>168h)]
  prom --> graf[Grafana<br/>:3000]
  loki --> graf
  prom --> rules[alert rules<br/>6 rules]
```

## Design decisions

| Area | Choice | Main alternative | Why this one |
|---|---|---|---|
| Language | Go, standard library only | Node, Python | Static binary, no runtime in the image, `net/http` covers all of it |
| Runtime image | distroless static | Alpine | No shell, no package manager, smaller attack surface |
| Registry | ECR | GHCR | The deploy target is AWS, so the instance role can pull without a credential |
| Deploy mechanism | SSM Run Command | SSH | No port 22, no key pair, no secret to rotate |
| Compute | EC2 | ECS, EKS | The brief asked for EC2, and one instance is honest about what it is |
| State locking | S3 `use_lockfile` | DynamoDB table | Native since 2024, one fewer resource to create and destroy |
| Local Kubernetes | k3d | kind | k3s bundles Traefik and metrics-server, so Ingress and the HPA work out of the box |
| Config layering | Kustomize | Helm | Two environments and no templating needed, so the plain manifests stay readable |

### distroless over Alpine

The final stage is `gcr.io/distroless/static-debian12:nonroot`, pinned by digest. It has no
shell, no package manager and no libc beyond what a static binary needs, which takes a whole
class of container escapes off the table. The cost is debugging: there is no `sh` to exec
into. I accepted that because `kubectl debug` and an ephemeral container solve it when it
matters, and because the alternative is shipping a shell to production for the convenience
of the person debugging it.

It is also what makes the 20.3MB image possible. Most of that is the Go binary.

The same decision is why the Docker `HEALTHCHECK` calls `/app healthcheck`, a subcommand of
the binary, instead of curl. There is no curl in the image.

### Go and the standard library

`net/http` with 1.22+ routing patterns handles the three endpoints, `log/slog` handles
structured logging and `prometheus/client_golang` is the only dependency that is not in the
standard library. A framework would add a dependency tree to audit for a service with three
routes.

### SSM over SSH

The instance has no inbound port 22, no key pair and no bastion. Deploys arrive as an SSM
Run Command from GitHub Actions, which means the audit trail is in CloudTrail and the
permission is an IAM policy rather than a private key somebody has to hold. The `ci-deploy`
role can only call `ssm:SendCommand` with the `AWS-RunShellScript` document, and only
against instances tagged `App=hello-devops`.

### Image tags

Two tags per build, and never `latest`:

- `sha-<7 chars>` is written once and is what a deploy actually references.
- The `VERSION` file value (`1.0.0`) moves to the newest build of that version, so someone
  browsing ECR can find the current 1.0.0 without reading commit hashes.

The ECR repository allows mutable tags because of that second one. The trade-off is real:
a mutable tag means `1.0.0` is not reproducible. That is why deploys use the immutable
`sha-` tag and the semver tag is for humans.

### Secrets

There are none, and that is the point. GitHub Actions assumes an AWS role through OIDC, so
there is no access key in the repository. The instance pulls from ECR with its instance
profile. Grafana's admin password comes from `.env`, which is gitignored, and Grafana
refuses to start if it is empty. The Kubernetes Secret carries a sample value only, to show
the wiring, and `secrets.env` is gitignored with an example committed next to it.

### A compose profile instead of a second file

The monitoring stack lives in the main `docker-compose.yml` under `profiles: [monitoring]`
rather than in a `docker-compose.monitoring.yml`. One file means the app and the things
watching it share one network definition and one set of names, and the difference between
"just the app" and "the app plus monitoring" is one flag.
