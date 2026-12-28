# Microshop: DevOps documentation

This document explains how I containerized, secured, shipped and deployed Microshop, and why I made each decision.

| Part | Where to look |
|---|---|
| Docker | [`Dockerfile`](../Dockerfile), [`docker-compose.yml`](../docker-compose.yml) |
| Kubernetes | [`helm/microshop`](../helm/microshop), [`k8s`](../k8s) |
| Secrets | [`scripts/gen-secrets.sh`](../scripts/gen-secrets.sh), [`scripts/k8s-secrets.sh`](../scripts/k8s-secrets.sh) |
| Pipeline | [`ci.yml`](../.github/workflows/ci.yml), [`codeql.yml`](../.github/workflows/codeql.yml), [`dependabot.yml`](../.github/dependabot.yml) |
| Evidence | [Section 9](#9-evidence) |

## 1. Architecture and design decisions

```mermaid
flowchart TB
  user([Browser]) -->|HTTPS| traefik[Traefik, in its own namespace]
  traefik --> gateway
  subgraph cluster[Namespace: microshop]
    gateway[gateway :8080]
    gateway --> users[user-service :3001]
    gateway --> products[product-service :3002]
    gateway --> orders[order-service :3003]
    gateway --> notifications[notification-service :3004]
    orders -->|reserve stock| products
    users & products & orders & notifications --> pg[(Postgres)]
    gateway & users & products & orders & notifications --> redis[(Redis)]
  end
  ghcr[(Private GHCR)] -. imagePullSecret .-> cluster
```

With Docker Compose the picture is the same, but without Traefik: the browser talks directly to the gateway on port 8080.

| Decision | Why | Alternative |
|---|---|---|
| Distroless runtime images | No shell or package manager for an attacker to use | Alpine: small, but it has a shell and uses musl |
| One Dockerfile for five services | They are built the same way, so a fix happens once | Five files: better if services had different languages or owners |
| Secrets as mounted files | They don't appear in `docker inspect` or in a manifest | Environment variables |
| Helm | One template for five similar services | Kustomize or plain YAML: a lot of repetition |
| Traefik | Maintained and simple | ingress-nginx: retired in March 2026 |
| kind | Free, and it works the same on a laptop and in GitHub Actions | EKS: costs money and is harder for a reviewer to reproduce |

### The startup wrapper

[`docker/bootstrap.js`](../docker/bootstrap.js) starts every service. I added it because I could not change the application.

1. It reads the secret files and passes them to the app, which only reads environment variables.
2. It takes a Postgres advisory lock before the app creates its tables and demo data. Without it, two replicas starting together can both find an empty table and insert the products twice.
3. It starts the original `src/index.js`.

It is written in Node because distroless has no shell to run an `entrypoint.sh`.

## 2. Run with Docker

You need Docker with Compose, and `openssl`. No registry login is needed, because the images are built locally.

```bash
./scripts/gen-secrets.sh                 # creates random passwords in ./secrets
docker compose up -d --build --wait
docker compose ps
curl http://localhost:8080/api/health    # every service must be "up"
```

Open http://localhost:8080 and log in as `admin@shop.local`. The password is in `secrets/admin_password`.

Run the 21 integration tests. They run inside the Docker networks, so Postgres and Redis never need a published port:

```bash
docker compose -f docker-compose.yml -f docker-compose.test.yml run --rm --build tests
```

Stop with `docker compose down`. Add `-v` to delete the data as well.

**Networks.** Only `edge` has a route to the outside, and only the gateway publishes a port.

| Network | Members |
|---|---|
| `edge` | gateway |
| `app` | gateway and the 4 services |
| `cache` | gateway, the 4 services, Redis |
| `db` | the 4 services, Postgres |

## 3. Run with Kubernetes

You need `kubectl`, `helm` and `kind`. Ports 80 and 443 must be free.

**Step 1. Create the cluster and the Ingress controller**

```bash
kind create cluster --config k8s/kind-config.yaml --wait 120s
helm install traefik traefik --repo https://traefik.github.io/charts --version 43.4.0 \
  -n traefik --create-namespace -f k8s/traefik-values.yaml --wait
```

**Step 2. Provide the images.** The registry is private, so choose one option.

*Option A: without registry access.* Build the images and copy them into kind:

```bash
export REG=ghcr.io/local TAG=dev GHCR_USER=none GHCR_TOKEN=none
docker compose build && docker compose pull postgres redis
docker tag postgres:17-alpine $REG/microshop-postgres:$TAG
docker tag redis:8-alpine $REG/microshop-redis:$TAG
for s in gateway user-service product-service order-service notification-service; do
  docker tag local/microshop-$s:dev $REG/microshop-$s:$TAG
done
for s in gateway user-service product-service order-service notification-service postgres redis; do
  docker save $REG/microshop-$s:$TAG | docker exec -i microshop-control-plane ctr -n k8s.io images import -
done
```

*Option B: with registry access.* Use a token that has only `read:packages`:

```bash
export REG=ghcr.io/mostafamedhat1983 TAG=<commit SHA> GHCR_USER=<user>
read -rs GHCR_TOKEN && export GHCR_TOKEN
```

**Step 3. Create the secrets and install the chart**

```bash
./scripts/k8s-secrets.sh
helm upgrade --install microshop helm/microshop -n microshop \
  --set image.registry=$REG --set image.tag=$TAG --wait --timeout 5m
```

**Step 4. Check it**

```bash
kubectl get pods -n microshop                          # 12 pods, all 1/1
curl -k https://microshop.localhost/api/health
./scripts/netpol-test.sh                               # proves the NetworkPolicies are enforced
```

Open https://microshop.localhost. The browser warns you because the certificate is self-signed. Remove everything with `kind delete cluster --name microshop`.

**How the workloads behave**

- **Probes.** Readiness uses `/health`, which checks Postgres and Redis. Liveness checks only the port, because restarting a service cannot repair the database.
- **Replicas.** The HPA keeps 2 to 5 pods per service. A PodDisruptionBudget keeps at least one running.
- **Updates.** A new pod must be ready before an old one stops. A 5-second `preStop` delay lets traffic move away first.
- **NetworkPolicies.** Everything is denied by default. The allowed connections are listed under `flows` in [`values.yaml`](../helm/microshop/values.yaml).
- **Pod security.** The namespace enforces the `restricted` standard, so Kubernetes refuses an unsafe pod.

## 4. Registry, secrets and pipeline

### Private registry

Images are stored in private GHCR packages and tagged with the full commit SHA. Postgres and Redis are copied there too.

- Docker pulls after `docker login ghcr.io`.
- Kubernetes pulls with the `ghcr-pull` imagePullSecret.
- The pipeline uses one token to push and a separate read-only token to pull.

My first run created **public** packages, because a package created with the workflow's `GITHUB_TOKEN` copies the visibility of the repository. I deleted them, switched to a dedicated token, and added a pipeline step that fails if any image can be read without a login.

### Secrets

| Secret | Used by |
|---|---|
| `db_password` | the 4 services, Postgres |
| `redis_password` | gateway, the 4 services, Redis |
| `jwt_secret` | gateway, user-service |
| `internal_token` | gateway, the 4 services |
| `admin_password` | user-service |

`gen-secrets.sh` creates them with `openssl rand`. The folder is ignored by git, and `.dockerignore` is an allow-list, so they cannot enter an image. Each service receives only the secrets it needs.

**Changing the database password:** Postgres reads the file only when it creates the database. Run `ALTER USER app PASSWORD '...'`, update the secret, then restart the services.

**In production** I would use External Secrets with AWS Secrets Manager, plus encryption at rest and strict RBAC, because a Kubernetes Secret is only base64-encoded. Sealed Secrets fits a GitOps setup without a cloud. Vault fits a larger team that needs short-lived credentials.

### Pipeline

```mermaid
flowchart LR
  A[Static checks] --> B[Build 5 images] --> C[21 tests on the real stack] --> D[Trivy scan]
  D -->|main only| E[Push to private GHCR] --> F[SBOM and signature] --> G[Deploy to kind] --> H[Smoke test]
  D -->|fixable HIGH or CRITICAL| X[Stop]
```

- **Build once.** The image that was tested and scanned is the one that is pushed.
- **Deployment.** GitHub cannot reach a cluster on my PC, so the job creates a temporary kind cluster and installs the chart from the private registry.
- **Supply chain.** Actions are pinned to a commit SHA, and tools are verified by checksum.
- **Credentials.** Registry tokens are GitHub Secrets. The application passwords are random and exist only during the run.

| Tool | Checks | Runs |
|---|---|---|
| gitleaks | Secrets in the git history | before a commit, and in CI |
| hadolint, actionlint | Dockerfile, workflows | before a commit, and in CI |
| Trivy | Packages and images | before a push, and in CI |
| kubeconform, kube-linter | Kubernetes manifests | before a push, and in CI |
| CodeQL | Source code | in CI |
| Dependabot | Outdated packages, images and actions | weekly |

Install the local hooks with `./scripts/install-tools.sh` and `pre-commit install --hook-type pre-commit --hook-type pre-push`.

## 5. Security controls

| Risk | Control | How to verify it |
|---|---|---|
| Attacker opens a shell | Distroless image | `docker exec microshop-gateway-1 sh` fails |
| Attacker changes the app | Read-only filesystem | Writing to `/app` returns `EROFS` |
| Process gains root rights | Non-root user, no capabilities, no privilege escalation | `kubectl run bad --image=nginx -n microshop` is refused |
| One hacked pod reaches everything | Separate networks, NetworkPolicies | `./scripts/netpol-test.sh` |
| Leaked password | Ignore rules, gitleaks | `gitleaks git .` |
| Vulnerable image | Trivy blocks the push | [Rejected pull request](https://github.com/mostafamedhat1983/Micro-service-project-route/pull/1) |
| Replaced image | cosign signature | Section 6 |

## 6. Bonus items

| Item | How |
|---|---|
| Helm chart | [`helm/microshop`](../helm/microshop) |
| Autoscaling | HPA at 70% CPU. It needs [metrics-server](https://github.com/kubernetes-sigs/metrics-server), with `--kubelet-insecure-tls` on kind |
| TLS | On the Ingress (self-signed), and on GHCR |
| Signing and SBOM | cosign keyless signature and a CycloneDX SBOM for each of the 5 images |
| Monitoring | kube-prometheus-stack with [`monitoring-values.yaml`](../k8s/monitoring-values.yaml) |

Verify a signature (this needs read access to the registry):

```bash
cosign verify ghcr.io/mostafamedhat1983/microshop-gateway:<commit SHA> \
  --certificate-identity https://github.com/mostafamedhat1983/Micro-service-project-route/.github/workflows/ci.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Install the monitoring:

```bash
kubectl create namespace monitoring
kubectl create secret generic grafana-admin -n monitoring \
  --from-literal=admin-user=admin --from-literal=admin-password="$(openssl rand -hex 16)"
helm install monitoring kube-prometheus-stack \
  --repo https://prometheus-community.github.io/helm-charts --version 96.10.0 \
  -n monitoring -f k8s/monitoring-values.yaml --wait --timeout 10m
```

## 7. Docker vs Kubernetes

| Topic | Docker Compose | Kubernetes |
|---|---|---|
| Runs on | One machine | Many machines |
| A container dies | Restarted on the same machine | Replaced, on another node if needed |
| The machine dies | Everything is down | Pods move to other nodes |
| Scaling | By hand | Automatic, with the HPA |
| Updates | Short downtime | Rolling update of the services |
| Network rules | Separate networks | NetworkPolicies per pod and port |
| Secrets | Files on the host | Secret objects with RBAC |
| Security rules | Set on each container | Also enforced for the whole namespace |
| Effort | Low | High |
| Best for | Development, tests, small tools | Production that must stay available |

## 8. Known limits

- **One Postgres and one Redis.** They are not highly available, and they restart when a new image tag is deployed. In production I would use managed services such as RDS and ElastiCache.
- **One database user for all four databases.** Each service should have its own.
- **Traffic between pods is not encrypted.** A service mesh would add that.
- **Self-signed certificate.** In production, cert-manager would issue real ones.
- **No application metrics.** The app has no `/metrics` page, so Grafana shows CPU and memory but not request rates or errors.
- **Vulnerabilities without a fix** remain in the reports. The pipeline stops only for fixable HIGH and CRITICAL ones in the images I build. The Postgres and Redis images are scanned but don't block.
- **Old demo password.** `admin123` remains in the original git history, in `run-local.sh` and in the tests. The deployed stacks never use it.
- **Browser tests are skipped.** They need Playwright and contain that old password.

## 9. Evidence

**The stack is healthy**
![Health check](images/health-check.jpg)

**A successful pipeline run** ([all runs](https://github.com/mostafamedhat1983/Micro-service-project-route/actions/workflows/ci.yml))
![Pipeline](images/pipelines.jpg)

**The images in the private registry**
![Private packages](images/registry-private.jpg)

**Security scan reports:** [`docs/scan-reports`](scan-reports). A pull request with a vulnerable package [was stopped by the scan](https://github.com/mostafamedhat1983/Micro-service-project-route/actions/runs/52316532876).

<details>
<summary>More screenshots</summary>

**21 integration tests pass**
![Tests](images/tests.jpg)

**Docker running from the private registry**
![Compose with the private registry](images/compose-private-registry.jpg)

**Kubernetes pods**
![Pods](images/pods.jpg)

**NetworkPolicies and Pod Security**
![Kubernetes security](images/k8s-security.jpg)

**No shell, and a read-only filesystem**
![Hardening](images/hardening.jpg)

**Autoscaling from 2 to 5 pods**
![Autoscaling](images/hpa-scaling.jpg)

**Signature and SBOM verified**
![cosign](images/cosign-verified.jpg)

**Grafana**
![Grafana](images/grafana.jpg)

**The shop**
![Microshop](images/microshop.jpg)

</details>

## 10. AI assistance

I used Claude heavily. I set the requirements, such as distroless images, non-root containers and the same security rules in Kubernetes. Claude wrote most of the configuration, the scripts and the first draft of this documentation.

I ran the steps on my own machine and checked the results with the tests, scans and screenshots above.
