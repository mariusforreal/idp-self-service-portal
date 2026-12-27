# IDP Self-Service Portal

A single-VM Internal Developer Platform: developers pick a **Golden Path** blueprint in a
FastAPI + HTMX/Tailwind portal, and the platform opens a **Pull Request** with hardened
Kubernetes manifests. Every PR gets an **ephemeral preview** on K3s, is scanned (secrets,
IaC, image, DAST), and policy is enforced at admission by **Kyverno**.

## Architecture

```mermaid
flowchart LR
  Dev([Developer]) -->|1. pick blueprint| Portal[FastAPI + HTMX Portal]
  Portal -->|2. branch + commit + PR via PyGithub| GH[(GitHub repo)]
  GH -->|3. pull_request| CI[Self-hosted runner]
  subgraph Pipeline[devsecops-pipeline.yml]
    direction TB
    S1[gitleaks] --> S3[build image]
    S2[trivy config + checkov] --> S3
    S3 --> S4[trivy image: fail CRITICAL/HIGH]
    S4 --> S5[push to GHCR]
    S5 --> S6[OWASP ZAP baseline]
  end
  CI --> Pipeline
  GH -->|4. PR generator polls| Argo[ArgoCD ApplicationSet]
  Argo -->|5. sync pr-N| K3s
  subgraph K3s[K3s cluster]
    Kyv{{Kyverno admission policies}} --> NS[namespace pr-N]
  end
  S6 -->|DAST target| NS
  GH -.->|PR closed: app pruned, ns deleted| Argo
```

| Layer | Choice |
|---|---|
| Portal | FastAPI, Jinja2, HTMX (vendored), Tailwind (precompiled), strict CSP |
| Scaffolding | Helm blueprint in `templates/`, rendered by `app/services/scaffold.py` |
| Policy | Kyverno v1.20 `ValidatingPolicy` (CEL) in `policies/` |
| Previews | ArgoCD `ApplicationSet` PR generator in `gitops/` |
| CI/CD | `.github/workflows/devsecops-pipeline.yml` on `[self-hosted, linux]` |

## What the portal generates

Submitting the form opens a PR (branch `scaffold/<app>`) containing `apps/<app>/`:

- `src/`: a starter FastAPI service, a hardened non-root `Dockerfile`, and pytest tests
- Helm chart files (`Chart.yaml`, `values.yaml`, `templates/`) that satisfy the Kyverno policies

On that PR the pipeline detects the app and: runs the app's tests, scans its rendered manifests and
Dockerfile (Trivy config + Checkov), **builds `ghcr.io/<owner>/<app>:<sha7>`**, fails on
CRITICAL/HIGH CVEs (Trivy), pushes, then ArgoCD deploys it to `pr-<n>` and ZAP scans the live URL.
Previews pull the image with a short-lived secret the pipeline creates from the workflow token.
Other PRs build and preview the portal itself. Previews run without Postgres.

## Repository layout

```
app/        FastAPI portal (routers, services, templates, static)
templates/  Golden Path blueprints (Helm charts)
policies/   Kyverno policies: non-root, read-only rootfs, limits, no :latest
gitops/     ArgoCD ApplicationSet (PR previews) + AppProject
scripts/    setup-vm.sh (K3s, ArgoCD, Kyverno, runner)
tests/      pytest suite
```

## Setup

1. **Bootstrap the VM** (Ubuntu, arm64 or amd64, 8 GB RAM, 40 GB disk recommended):
   ```bash
   export GH_REPO=<owner>/idp-self-service-portal
   export RUNNER_TOKEN=<token from Settings > Actions > Runners > New>
   ./scripts/setup-vm.sh
   ```
   Check the clock is synced (`timedatectl`); a skewed clock stops the runner authenticating.
2. **Apply the policies** (scoped to namespaces labelled `idp/managed=true`):
   ```bash
   kubectl apply -f policies/
   ```
3. **Give ArgoCD read access to PRs**, then apply the previews:
   ```bash
   read -rsp "GitHub PAT: " PAT; echo
   kubectl -n argocd create secret generic github-token --from-literal=token="$PAT" \
     --dry-run=client -o yaml | kubectl apply -f -
   unset PAT
   kubectl apply -f gitops/applicationset-previews.yaml
   ```
4. **Make the image pullable.** After the first pipeline run, set the GHCR package
   `idp-portal` to public, or create an image pull secret in each preview namespace.
5. **Run the portal locally** (dry-run unless `GITHUB_TOKEN` is set):
   ```bash
   python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
   .venv/bin/uvicorn app.main:app --port 8080
   ```

## GitHub configuration

| Kind | Name | Value / purpose |
|---|---|---|
| Variable (optional) | `PREVIEW_DOMAIN` | IP with **dashes**, for example `192-168-134-11.nip.io` (dots break nip.io resolution) |
| Variable (optional) | `PREVIEW_PORT` | Overrides the Traefik NodePort; the pipeline otherwise reads it from the cluster (here `31886`) |
| Secret (portal runtime) | `GITHUB_TOKEN` env var | Fine-grained PAT: Contents + Pull requests write on this repo only |
| Secret (cluster) | `github-token` in ns `argocd` | Fine-grained PAT, Pull requests read |
| Built-in | `GITHUB_TOKEN` | Used by the workflow to push to GHCR (`packages: write`) |

Branch protection on `main`: require PR, require the **`gate`** status check, no force pushes.
Settings > Actions > General: require approval for outside collaborators.

## Public exposure (Cloudflare Tunnel) and enabling PR creation

Previews are temporary. The permanent portal is `gitops/platform.yaml` (ArgoCD Applications
`portal-prod` + `cloudflared`, namespace `idp-portal`). The tunnel is outbound-only, so no
inbound port is opened on the VM. Do this **after the PR is merged to `main`**:

1. **Cloudflare dashboard** (the zone for your domain must be on Cloudflare):
   Zero Trust > Networks > Tunnels > Create a tunnel (Cloudflared) > name it `idp`.
   Copy the connector **token**. Add a **Public hostname**:
   `idp.romiandsons.com` -> Service `HTTP` -> `portal.idp-portal.svc.cluster.local:80`.
   Cloudflare creates the DNS CNAME for you.
2. **Protect it before anything else** (the portal has no login of its own):
   Zero Trust > Access > Applications > Add > Self-hosted > `idp.romiandsons.com`,
   with a policy that allows only your email (one-time PIN is fine).
3. **Create the secrets** on the VM (silent prompts, nothing lands in shell history):
   ```bash
   kubectl create ns idp-portal --dry-run=client -o yaml | kubectl apply -f -
   read -rsp "Cloudflare tunnel token: " CF; echo
   kubectl -n idp-portal create secret generic cloudflared-token --from-literal=token="$CF" \
     --dry-run=client -o yaml | kubectl apply -f -; unset CF
   read -rsp "GitHub PAT (portal): " PAT; echo
   kubectl -n idp-portal create secret generic portal-github --from-literal=token="$PAT" \
     --dry-run=client -o yaml | kubectl apply -f -; unset PAT
   ```
   The portal PAT must be fine-grained, limited to this repo, with **Contents: write** and
   **Pull requests: write**. Without `portal-github` the portal stays in dry-run mode.
4. `kubectl apply -f gitops/platform.yaml`, then
   `kubectl -n idp-portal rollout restart deploy/portal` after changing a secret.

To ship a new portal version, change `image.tag` in `gitops/platform.yaml` to a SHA that CI
built and scanned, and merge that PR.

## Policies

| Policy | Blocks |
|---|---|
| `require-run-as-non-root` | root users and missing `runAsNonRoot` |
| `require-readonly-rootfs` | writable root filesystem |
| `require-resource-limits` | missing CPU/memory requests or limits |
| `disallow-latest-tag` | `:latest` and untagged images |

Kyverno 1.20 no longer accepts the legacy `ClusterPolicy` kind, so these use `ValidatingPolicy`.

## Known limitations

- Single node, no HA. This is a demo-grade platform, not a production one.
- Preview URLs use a NodePort (`:31886`) because ServiceLB is disabled; traffic is HTTP.
- Database secrets are never committed; create `<app>-db` per namespace out of band.
- Never run a public repo with a self-hosted runner without the fork-PR guards in the workflow.

See [THREAT_MODEL.md](THREAT_MODEL.md) for the STRIDE analysis.
