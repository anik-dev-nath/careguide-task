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

## CI/CD

### On a pull request

`ci.yml` runs eight jobs in parallel. Every action is pinned to a full commit SHA with the
tag in a trailing comment, because tags move and a tag is a supply-chain hole.

| Job | What it does |
|---|---|
| `go` | golangci-lint, `go test -race` with coverage, total written to the step summary, fails under 70% |
| `dockerfile` | hadolint |
| `shell` | shellcheck over every `*.sh` |
| `image` | buildx build with GHA cache, then Trivy on the image |
| `terraform` | `fmt -check`, `init -backend=false`, `validate` and tflint for every root |
| `k8s` | renders the overlay, kubeconform `-strict`, then asserts the securityContext survived |
| `monitoring` | `promtool check config`, `check rules`, `test rules`, and `compose config -q` |
| `workflows` | actionlint |

The Trivy gate fails on CRITICAL with `ignore-unfixed: true`, so it only blocks on findings
the author can act on. A second Trivy run that cannot fail the build writes a HIGH and
CRITICAL table to the step summary, so unfixed problems stay visible instead of being
silently dropped.

I proved the gate rather than trusting it. On a throwaway branch I swapped the runtime base
for an old point release of a supported distro, opened a PR, and the `image` job failed with
`Total: 5 (CRITICAL: 5)` and exit code 1. The log is in `docs/evidence/trivy-gate.txt` and
that branch was closed unmerged. Picking a base for that test took three tries: `alpine:3.14`,
`debian:11-slim` and `ubuntu:20.04` all reported zero criticals under `--ignore-unfixed`,
because those releases are end-of-life and their CVEs have no fix to point at.

The `k8s` job asserts the hardening because a Kustomize overlay can drop a field and still
render valid YAML that kubeconform accepts. It checks `runAsNonRoot`, `readOnlyRootFilesystem`,
`allowPrivilegeEscalation: false`, dropped capabilities, both resource blocks and both probes.

### On a push to main

1. `build` assumes the `ci-push` role through OIDC, builds `linux/amd64` and `linux/arm64`
   with `cache-from/to: type=gha,mode=max`, pushes both tags and outputs the digest.
2. `scan` runs Trivy against the pushed digest, not a rebuild, and fails on CRITICAL. A
   rebuild would be a different artifact, so scanning the digest means the thing that was
   cleared is the thing that ships.
3. `deploy-staging` calls `deploy.yml` with the `sha-` tag.

Production is never built again. `promote.yml` is a `workflow_dispatch` that takes an
`image_tag` and calls the same `deploy.yml` against the `production` environment, which
requires a manual approval.

### Variables

There are no long-lived secrets. Every value below is a GitHub Actions *variable*, not a
secret, and none of them is sensitive on its own.

| Variable | Level | Why it is not a secret |
|---|---|---|
| `AWS_REGION` | repository | `ap-south-1` is in this README |
| `ECR_REPOSITORY` | repository | A registry URL. Pushing to it still needs the role |
| `AWS_PUSH_ROLE_ARN` | repository | An ARN is an identifier. Assuming it requires a token whose subject matches `ref:refs/heads/main` |
| `AWS_DEPLOY_ROLE_ARN` | environment | Same, scoped to `environment:staging` or `environment:production` |
| `APP_URL` | environment | The public URL the smoke test hits |

The ARNs contain the account ID, which is why they are variables rather than hardcoded in
the workflow files of a public repository. An account ID is not a credential, but there is
no reason to publish it either.

## Deployment and rollback

A release reaches staging automatically on merge and production only when I dispatch
`promote.yml` and approve the environment. The approval rule is backed by IAM, not just by
GitHub: the `ci-deploy` trust policy keys on the `environment:production` subject claim, so
both layers have to agree before a production deploy can get a token.

On the instance, `deploy-app <tag>` pulls the new image **before** it touches the running
container, so a bad tag or a registry outage fails while the current container is still
serving. Then it replaces the container, waits up to 30 seconds for `/health` on localhost,
and rolls back to the previous tag if that never goes green. State is two files,
`/var/lib/app/current` and `/var/lib/app/previous`.

The workflow adds a second check from outside: it curls `/health` and confirms `/` reports
the expected version, with retries. If that fails it sends `deploy-app --rollback` and fails
the job naming the tag it rolled back to.

Those two rollback paths overlap, and getting it wrong is easy. If `deploy-app` itself
failed, it has *already* rolled back and written the previous tag into `current`. Sending
`--rollback` on top of that would read `previous`, which now points one version further
back, and quietly deploy the wrong thing. So the workflow only sends `--rollback` when the
deploy step succeeded and the external smoke test failed. When the deploy step itself
failed, it reports what the instance already did.

Manual paths, in order of how much I would trust them under pressure:

1. `gh workflow run promote.yml -f image_tag=sha-<older>` to put a known-good image back.
2. `deploy-app --rollback` over SSM, which flips to the previous tag on that instance.
3. `kubectl rollout undo deployment/hello-devops -n hello-devops` on Kubernetes.

**One instance means a few seconds of downtime on every EC2 deploy.** The container is
stopped and replaced in place. Production would put the instances in an autoscaling group
behind an ALB and replace them with an instance refresh, or move to ECS or EKS and get
rolling updates from the scheduler. The Kubernetes side of this repo already behaves that
way, which is part of why it is here.

## Kubernetes

The local cluster is k3d: one server, two agents, port 8088 on the load balancer. k3s
bundles Traefik and metrics-server, so the Ingress and the HPA work without installing
anything extra. `servicelb` is left enabled on purpose, because k3d reaches Traefik through
it and disabling it leaves port 8088 answering with an empty reply.

Zero downtime is three settings working together, not one:

- `maxUnavailable: 0` with `maxSurge: 1`, so two pods stay in service throughout.
- `minReadySeconds: 5`, so a container that crashes right after its first successful probe
  fails the rollout instead of passing it.
- A `preStop` sleep of 5 seconds, because endpoint removal and SIGTERM race each other.
  Without it Traefik can still route to a pod that is already shutting down. It uses the
  native `sleep` lifecycle action rather than `exec sleep 5`, since distroless has no shell.
  That action needs Kubernetes 1.29 or newer; this cluster runs v1.35.5+k3s1.

### Rolling update and rollback, measured

`scripts/k8s-rollout-demo.sh` probes through the ingress every 100ms while it rolls forward
to a new version and then undoes it, so "zero downtime" is a count rather than a claim. Full
output is in `docs/evidence/k8s-rollout.txt`. Trimmed:

```
== rolling update to 1.1.0
deployment.apps/hello-devops image updated
Waiting for deployment "hello-devops" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "hello-devops" rollout to finish: 1 old replicas are pending termination...
deployment "hello-devops" successfully rolled out
after roll forward: 136 requests, 0 not 200

== rolling back
deployment.apps/hello-devops rolled back
deployment "hello-devops" successfully rolled out
after rollback: 276 requests, 0 not 200

== rollout history
REVISION  CHANGE-CAUSE
3         roll forward to 1.1.0
4         <none>

== running image after the rollback
hello-devops:1.0.0

== result
total across both operations: 294 requests, 0 not 200
zero failed requests through the ingress
```

### Autoscaling, measured

Load through the ingress took the HPA from 2 replicas to 5. Full output in
`docs/evidence/k8s-hpa.txt`:

```
NAME           REFERENCE                 TARGETS         MINPODS   MAXPODS   REPLICAS
hello-devops   Deployment/hello-devops   cpu: 216%/70%   2         5         2
hello-devops   Deployment/hello-devops   cpu: 5%/70%     2         5         5
```

216% looks dramatic until you notice what it is a percentage of. Utilization is measured
against the CPU *request* of 50m, not the 250m limit, so the HPA adds a pod at about 35m per
pod. If you want it to scale near the limit, raise the request.

### On EKS

What changes when this stops being a laptop:

- Traefik becomes an ALB through the AWS Load Balancer Controller, with the Ingress
  annotated for it.
- The Secret comes from Secrets Manager through the External Secrets Operator, instead of
  from a file next to the manifests.
- Nodes come from Karpenter, or a Cluster Autoscaler if the node shapes are fixed.
- Pod IAM comes from EKS Pod Identity or IRSA, not from an instance profile shared by
  everything on the node.
- Images are pulled from ECR by digest, and pods spread across AZs with a
  `topologySpreadConstraint` on `topology.kubernetes.io/zone` as well as hostname.
- NetworkPolicies, which this cluster has none of. Right now any pod can reach any pod.
- Argo CD or Flux reconciles the manifests, so `kubectl apply` stops being how things change.
- Metrics go to kube-prometheus-stack or Amazon Managed Prometheus rather than a single
  Prometheus container.
