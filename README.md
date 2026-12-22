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
curl -H "Host: app.localhost" 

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

## Observability

Six services, all pinned: Prometheus v3.17.0, Grafana 13.4.0, Loki 3.7.11, Alloy v1.23.0,
Node Exporter v1.13.1 and cAdvisor v0.55.1. Prometheus scrapes six targets every 15 seconds
(the app, Node Exporter, cAdvisor, and Prometheus, Loki and Alloy themselves) and keeps 15
days or 2GB, whichever comes first. Loki keeps 168 hours, enforced by a compactor with
`retention_enabled: true`.

### Dashboards

All three are provisioned from JSON in `monitoring/grafana/dashboards/`, with datasources
referenced by fixed UID so they work on a fresh volume.

| Dashboard | Panels | Screenshot |
|---|---|---|
| Application | req/s, error %, p95 and instances up as stats; requests/s by path; error rate %; latency p50/p95/p99; a Loki logs panel beside the error rate | `docs/images/dashboard-application.png` |
| Host | CPU %, load average, memory used %, disk used % per mount, disk I/O, network rx/tx | `docs/images/dashboard-host.png` |
| Containers | CPU per container, memory working set per container, memory as % of limit with a dashed line at 90% | `docs/images/dashboard-containers.png` |

![Application dashboard](docs/images/dashboard-application.png)

Every panel was checked by querying Grafana's `/api/ds/query` for each one: all 18 returned
data and none returned an error.

### Alerts

Six rules, each with unit tests in `monitoring/prometheus/rules/alerts_test.yml` that
`promtool test rules` runs in CI.

| Alert | Condition | for | Severity | Why that threshold and window |
|---|---|---|---|---|
| AppDown | `up{job="app"} == 0` | 1m | critical | Four consecutive missed scrapes at 15s. A restart blip does not page, a dead process does |
| AppHighErrorRate | 5xx ratio > 5% and > 0.1 req/s | 5m | critical | 5% sustained for 5m burns a 99% monthly budget fast. The rate floor stops one failure in three requests on an idle service from paging |
| AppHighLatencyP95 | p95 > 500ms | 10m | warning | Sustained latency matters. A single slow GC does not survive 10 minutes |
| HostDiskUsageHigh | > 80% used | 15m | warning | Disks fill slowly, so a long window keeps a build or a log rotation from flapping it |
| HostDiskUsageCritical | > 90% used | 5m | critical | Short on purpose. This needs acting on before writes start failing |
| ContainerMemoryNearLimit | working set / limit > 90%, limit > 0 | 5m | warning | Working set is what the OOM killer looks at. 5m skips short GC peaks |

Two of those tests are negative cases, and they are the ones worth having: a 50% failure
ratio on an idle service must *not* page, and a container with no memory limit must not
fire. An unlimited container reports a limit of 0, and dividing by it gives `+Inf`, which
would otherwise fire on every unlimited container in the stack.

I fired two of them for real rather than trusting the expressions. With `ERROR_RATE=0.5` and
7 minutes of traffic, AppHighErrorRate went from inactive to firing. Stopping the app
container and waiting past the 1 minute window fired AppDown, and restarting it cleared.
Both captured in `docs/evidence/alerts-fired.txt`, with a screenshot in
`docs/images/alerts-firing.png`.

### Log labels

Alloy discovers containers through the Docker socket, parses the app's JSON logs, and
promotes exactly one field to a stream label.

| Field | Where it goes | Why |
|---|---|---|
| `service`, `container` | stream label | Bounded by the number of containers |
| `level` | stream label | Five possible values, and the field you filter on first |
| `path` | structured metadata | The route is bounded, but combined with the others it multiplies streams |
| `method`, `status` | structured metadata | Same reason |
| `request_id` | structured metadata | Unbounded by definition. One stream per request would be pathological |

Every distinct label combination is a separate Loki stream with its own chunks, so labels
are a storage decision, not a convenience. Structured metadata keeps the dropped fields
filterable in Explore without fragmenting storage. Verified against the running stack:

```
$ wget -qO- http://loki:3100/loki/api/v1/labels
{"status":"success","data":["__stream_shard__","container","level","service"]}
```

`__stream_shard__` is Loki's own. The other three are the only labels Alloy sets.

### Privileged mounts

Collecting host and container metrics needs access that is worth being explicit about.

| Service | Access | Why it needs it | What it means |
|---|---|---|---|
| cAdvisor | `privileged: true` | Reads cgroups, namespaces and the Docker state directory | Effectively root on the host. The narrower path is dropping to specific capabilities and `/sys` mounts, which upstream does not support cleanly |
| cAdvisor | `/dev/kmsg` | OOM kill detection | Kernel log read access |
| cAdvisor | `/:/rootfs:ro`, `/var/run:/var/run:ro`, `/sys:/sys:ro`, `/var/lib/docker:/var/lib/docker:ro` | Container discovery and per-container stats | Read access to the whole host filesystem |
| Node Exporter | `pid: host` | Process and filesystem metrics from the host namespace | Can see every process on the host |
| Node Exporter | `/proc`, `/sys`, `/` read-only | The metrics themselves | Read access to the whole host filesystem |
| Alloy | `/var/run/docker.sock:ro` | Container discovery and log streaming | **Read-only on the socket file does not restrict the API.** Anything that can talk to the Docker socket can start a privileged container, which is root on the host |

The honest fix for the last one is a socket proxy that allows only container list and logs
endpoints, and nothing else. I did not add one, so it stays a known gap rather than a
pretend mitigation.

Node Exporter deliberately has no published port. It reports from inside the internal
network only. One caveat specific to this machine: the "host" it measures is the WSL2 VM,
not Windows. The filesystem collector excludes `9p` and `drvfs`, which is how WSL2 exposes
the Windows drives, because without that exclusion Node Exporter reports the laptop's C:
drive as a host filesystem and the disk alerts sit in pending forever on space nobody can
reclaim from the server.

### Walking an error spike

This is the path I actually followed, with the numbers from that run. Reproduce it by
setting `ERROR_RATE=0.2` in `.env`, restarting the app and running
`./scripts/load.sh --duration 120 --rate 8`.

1. **The Application dashboard shows the spike.** The error rate panel lifts off zero and
   the stat row shows the 5-minute ratio. In my run it read 11.9%. Requests/s by path shows
   which route is failing: `/` had 73 of its 329 requests return 500, while `/health` and
   `/metrics` stayed clean. That already rules out "everything is broken" and points at one
   handler.
2. **The logs panel beside it shows why.** It queries `{service="app", level="error"}` over
   the same time range, so the lines and the graph move together. Each line carries a
   `request_id` in structured metadata. I picked `76167906ac4a2d93`, a `GET /` that returned
   500 in 0.053ms.
3. **Explore follows that one request.** `{service="app"} | json | request_id = "76167906ac4a2d93"`
   pulls every line for it. The duration says it failed immediately rather than timing out,
   which means the handler decided to fail, not that something downstream was slow. (In this
   case that is exactly right: `ERROR_RATE` makes the handler return 500 on purpose.)
4. **The Containers dashboard rules out resources.** CPU and memory working set per
   container, and memory as a percentage of the limit with a dashed line at 90%. If the app
   were near its 128M limit this is where it would show, and it was not.
5. **The Host dashboard rules out the machine.** CPU, load, memory, disk per mount and
   network. Also clean, which is what you want before you go back to the code.

Left running, AppHighErrorRate moves to `pending` as soon as the ratio crosses 5% and fires
once it stays there for 5 minutes. Seeing `pending` is a useful intermediate state: the rule
is matching, the window has not elapsed.

## Security considerations

**Secrets.** There are no long-lived credentials anywhere in this repository. CI gets
short-lived AWS tokens through OIDC, scoped by branch for pushes and by GitHub environment
for deploys. The instance pulls from ECR with its instance profile. Grafana's password comes
from a gitignored `.env` and the container refuses to start without it. `git diff --cached`
was read before each commit, and the history carries no `.env`, state file, kubeconfig or
webhook URL.

**Image supply chain.** Both base images are pinned by digest, not tag, so a rebuild cannot
silently pick up a different base. Every GitHub Action is pinned to a full commit SHA. Trivy
runs twice: a gate that fails the build on fixable CRITICAL findings, and a report that
shows everything at HIGH and above without blocking.

**Runtime.** The container runs as UID 65532 on a read-only root filesystem with all
capabilities dropped and `no-new-privileges`. On Kubernetes it adds `runAsNonRoot`,
`seccompProfile: RuntimeDefault` and `automountServiceAccountToken: false`, since the app
never calls the API server.

**Network exposure.** The EC2 security group allows inbound 80 from the configured CIDR and
nothing else. No port 22, no key pair. Outbound is 443 for ECR, SSM and CloudWatch, plus 53
to the VPC resolver. That last rule is not decoration: the instinct is "outbound 443 only",
and an instance with only 443 outbound resolves nothing and fails every AWS call.

**IMDS.** IMDSv2 is required with a hop limit of 1. A container on the bridge network is one
hop away from the instance, so a compromised container cannot read instance credentials from
the metadata service. The deploy script runs on the host, so it still can.

**IAM.** The `ci-push` role can push to one ECR repository. The `ci-deploy` role can send one
SSM document to instances tagged `App=hello-devops` and read the results. The instance
profile can pull from one repository and write to one log group. The exception I would flag
in a review is `AmazonSSMManagedInstanceCore`, which is AWS-managed and broader than this
instance needs; replacing it with a hand-written policy is on the list below.

**What is still open.** The Docker socket mount described above, no NetworkPolicies on the
Kubernetes side, and a single instance with no WAF in front of it.

## Cost estimate

This is what a production shape would cost, not what this repository provisions. Staging is
one `t3.micro` with an Elastic IP and no load balancer, which is a fraction of the below.

Assumptions: two `t3.small` instances across two AZs behind an ALB, 730 hours in a month,
20GB gp3 root volume each, four public IPv4 addresses (two for the ALB, two for the
instances), an average of 1 LCU, 5GB of logs a month into CloudWatch with 30-day retention,
1GB in ECR, and 50GB of data transfer out. On-demand, no Savings Plan, no free tier, taxes
excluded.

Prices checked 2026-12-21 for `ap-south-1` (Asia Pacific, Mumbai) from the AWS Price List
API bulk files at `pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<service>/current/ap-south-1/index.csv`.

| Unit price | Value |
|---|---|
| t3.small, Linux, on-demand | $0.0224 per hour |
| gp3 provisioned storage | $0.0912 per GB-month |
| Application Load Balancer | $0.0239 per ALB-hour |
| ALB capacity unit | $0.008 per LCU-hour |
| Public IPv4 address, in use | $0.005 per hour |
| CloudWatch Logs ingestion, Standard class | $0.67 per GB |
| CloudWatch Logs storage | $0.03 per GB-month |
| ECR storage | $0.10 per GB-month |
| Data transfer out, first 10TB | $0.1093 per GB |

| Line item | Calculation | Monthly |
|---|---|---|
| EC2, 2 × t3.small | 2 × 0.0224 × 730 | $32.70 |
| Root volumes, 2 × 20GB gp3 | 40 × 0.0912 | $3.65 |
| ALB hours | 0.0239 × 730 | $17.45 |
| ALB LCUs | 1 × 0.008 × 730 | $5.84 |
| Public IPv4, 4 addresses | 4 × 0.005 × 730 | $14.60 |
| CloudWatch Logs ingestion, 5GB | 5 × 0.67 | $3.35 |
| CloudWatch Logs storage, 5GB | 5 × 0.03 | $0.15 |
| ECR storage, 1GB | 1 × 0.10 | $0.10 |
| Data transfer out, 50GB | 50 × 0.1093 | $5.47 |
| | | **$83.31** |

Two things stand out. The load balancer and its addresses cost more than the compute does at
this size, which is the usual shape of a small deployment and the argument for putting
several services behind one ALB. And CloudWatch Logs ingestion at $0.67/GB is the line that
grows fastest if the app ever gets chatty: switching that log group to the Essentials class
halves it to $0.335/GB, and debug logging in production would dominate the bill long before
the instances did.

## Evidence

### What I checked, and what I did not

Every row here ran on the commit this README ships with. The last two rows are the honest
part: they never ran, so nothing in this repository should be read as proving them.

| Check | How | Result |
|---|---|---|
| Go tests | `go test -race -covermode=atomic ./...` in CI | pass, 81.7% of statements |
| Go formatting and lint | `gofmt -l`, golangci-lint | clean |
| Dockerfile, shell, workflows | hadolint, shellcheck, actionlint | clean |
| Image build and scan | buildx build, then Trivy `--severity CRITICAL --ignore-unfixed` | pass, and the gate itself is proven in `trivy-gate.txt` |
| Terraform, all four roots | `fmt -check`, `validate`, tflint | clean |
| Kubernetes manifests | rendered overlay through kubeconform `-strict` | clean |
| Alert rules and compose | `promtool check config`, `check rules`, `test rules`, `compose config -q` | pass |
| Rolling update and rollback | `scripts/k8s-rollout-demo.sh` on the k3d cluster | 294 requests, 0 non-200s |
| Autoscaling | load against the ingress | HPA scaled 2 to 5 |
| Alerts | stopped the app, then `ERROR_RATE=0.2` | AppDown and AppHighErrorRate fired, then cleared |
| `terraform plan` and `apply` | not run | no AWS credentials on this machine |
| Release pipeline, SSM deploy, rollback on EC2 | not run | same reason |

The eight pull request jobs above all pass on this branch. They are the same jobs that have
gated every merge in this repository, so the history is green rather than the tip only.

### Measured artifacts

Everything claimed above that was measured rather than designed:

| File | What it shows |
|---|---|
| `docs/evidence/k8s-rollout.txt` | A rolling update and `rollout undo` with 294 requests and 0 non-200s through the ingress |
| `docs/evidence/k8s-hpa.txt` | The HPA scaling from 2 to 5 replicas under load |
| `docs/evidence/alerts-fired.txt` | AppHighErrorRate and AppDown driven to firing against the running stack, then cleared |
| `docs/evidence/trivy-gate.txt` | The CI image job failing on 5 CRITICAL findings, proving the gate |
| `docs/images/dashboard-application.png` | The Application dashboard with traffic and an error spike |
| `docs/images/dashboard-host.png` | The Host dashboard |
| `docs/images/dashboard-containers.png` | The Containers dashboard |
| `docs/images/alerts-firing.png` | Grafana's alert list with a rule firing |

**No AWS resources were ever created, so there is nothing to destroy and no bill.** The
Terraform in this repository has not been applied. See the gap below.

## What I would improve with more time

The real gaps, in the order I would fix them.

1. **Apply the Terraform.** This is the big one. I had no working AWS credentials on this
   machine, so `terraform plan`, `terraform apply`, the SSM deploy, the release pipeline end
   to end and the rollback demo have never run. The code is formatted, validated and
   tflint-clean across all four roots, and the workflows are actionlint-clean, but validated
   is not applied. A reviewer should treat the EC2 path as unproven.
2. **Put a socket proxy in front of Alloy.** Read-only on `docker.sock` mitigates nothing.
   A proxy allowing only container list and logs turns root-on-the-host into something
   closer to the access it actually needs.
3. **Replace `AmazonSSMManagedInstanceCore`** with a hand-written policy covering the SSM
   actions this instance uses, instead of an AWS-managed policy that covers many it does not.
4. **Make the EC2 path zero-downtime.** An autoscaling group behind the ALB with an instance
   refresh, rather than stopping and replacing a container on one box.
5. **NetworkPolicies on Kubernetes.** Right now any pod can reach any pod. Default-deny plus
   explicit allows for ingress to the app and egress to DNS.
6. **Stop duplicating the image tag.** The local overlay pins `newTag: 1.0.0` independently
   of the `VERSION` file, so bumping a version means editing both. Fine for a local overlay,
   wrong anywhere the tag should come from CI.
7. **SBOM and signing.** Syft for an SBOM attached to the release and Cosign keyless signing,
   so what ran through the scanner can be verified later.
8. **Loki is single-binary on a filesystem.** That is right for a laptop and wrong for
   production, where it would be S3-backed with the read and write paths split.
9. **A webhook on the health script.** `HEALTH_WEBHOOK_URL` posting a line when the status is
   not 0, so the script is useful without someone reading the log.

## AI usage

