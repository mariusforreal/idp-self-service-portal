# IDP Self-Service Portal

An Internal Developer Platform that runs on a single VM. A developer picks a **Golden Path**
blueprint in a small web portal, and the platform opens a Pull Request containing a hardened,
buildable service. Every PR is tested, scanned, built, deployed to its own **ephemeral preview
namespace**, attacked with OWASP ZAP, and torn down when the PR closes. Policy is enforced at
admission by Kyverno, and the whole platform is driven from Git by ArgoCD.

![The IDP self-service portal](docs/images/portal-ui.png)

> **Stack:** FastAPI, HTMX, Tailwind | K3s | ArgoCD | Kyverno | GitHub Actions (self-hosted runner) |
> Trivy, Checkov, gitleaks, OWASP ZAP | Cloudflare Tunnel + Access

## What you get

| Capability | How it works |
|---|---|
| **Self-service scaffolding** | The portal renders a Helm chart plus a starter FastAPI service and opens a PR (`scaffold/<app>`) through the GitHub API |
| **Secure by default** | Non-root, read-only root filesystem, dropped capabilities, resource limits, NetworkPolicy, no `:latest` |
| **Policy as code** | Four Kyverno `ValidatingPolicy` rules block insecure pods at admission |
| **Preview environments** | An ArgoCD `ApplicationSet` (PR generator) deploys every open PR to `pr-<number>` and prunes it on close |
| **DevSecOps pipeline** | Secret scan, IaC scan, tests, image build, vulnerability gate, DAST, one required merge gate |
| **GitOps everywhere** | An "app of apps" applies the platform manifests from `main`; a bot proposes image bumps |
| **Safe public exposure** | Cloudflare Tunnel (outbound only) behind Cloudflare Access; no inbound port on the VM |

## Architecture

```mermaid
flowchart LR
  Dev([Developer]) -->|HTTPS| CF[Cloudflare Access + Tunnel]
  CF --> Portal[Portal: FastAPI + HTMX]
  Portal -->|branch, commit, PR via PyGithub| GH[(GitHub repo)]

  GH -->|pull_request| Runner[Self-hosted runner]
  subgraph CI[devsecops-pipeline.yml]
    direction TB
    D[detect scaffold app] --> S[gitleaks, trivy config, checkov, tests]
    S --> B[build image]
    B --> T[trivy image: fail on CRITICAL/HIGH]
    T --> P[push to GHCR]
    P --> Z[deploy preview and OWASP ZAP]
  end
  Runner --> CI

  GH -->|polls open PRs| AS[ArgoCD ApplicationSet]
  AS -->|sync| Prev[Namespace pr-N]
  GH -->|main| AoA[ArgoCD app of apps]
  AoA --> Prod[portal-prod + cloudflared]
  Kyv{{Kyverno admission}} -.->|enforces| Prev
  Kyv -.->|enforces| Prod
  P -.-> Prev
  Z -->|target| Prev
  GH -.->|PR closed| Clean[preview-cleanup removes pr-N]
```

### Request flow

1. A developer signs in through Cloudflare Access and submits an app name, environment and blueprint.
2. The portal validates the input, renders `apps/<app>/` (chart and `src/`) in memory and opens a PR.
3. The pipeline detects the `scaffold/<app>` branch, tests the app, scans its manifests and
   Dockerfile, **builds `ghcr.io/<owner>/<app>:<sha7>`**, fails on CRITICAL/HIGH CVEs, then pushes it.
4. ArgoCD creates `pr-<n>`, the pipeline gives it a short-lived image pull secret, and ZAP scans the
   live preview URL.
5. Closing the PR prunes the Application and the `preview-cleanup` workflow deletes the namespace.

Non-scaffold PRs build and preview the portal itself.

## Quick start

**Prerequisites:** an Ubuntu VM (arm64 or amd64; 3 vCPU, 8 GB RAM and 40 GB disk recommended), a GitHub
repository, and optionally a Cloudflare account with a domain for public access.

1. **Bootstrap the VM.** This installs Docker, K3s, ArgoCD, Kyverno and the self-hosted runner.
   ```bash
   export GH_REPO=<owner>/<repo>
   export RUNNER_TOKEN=<token from Settings > Actions > Runners > New self-hosted runner>
   ./scripts/setup-vm.sh
   ```
   Keep the VM clock synced (`timedatectl`). A skewed clock stops the runner authenticating.
2. **Create the secrets** (silent prompts keep tokens out of your shell history):
   ```bash
   read -rsp "ArgoCD PAT (Pull requests: read): " T; echo
   kubectl -n argocd create secret generic github-token --from-literal=token="$T" --dry-run=client -o yaml | kubectl apply -f -; unset T
   ```
3. **Hand the platform to ArgoCD.** Apply the single bootstrap manifest and the policies:
   ```bash
   kubectl apply -f policies/
   kubectl apply -f gitops/bootstrap/app-of-apps.yaml
   ```
   From now on, merging to `main` updates `gitops/applicationset-previews.yaml` and `gitops/platform.yaml`
   automatically. The preview and platform objects are managed by the `platform-gitops` Application.
4. **Protect `main`:** require a PR and the **`gate`** check, block force pushes, and enforce for admins.
5. **Run the portal locally** (dry-run mode unless `GITHUB_TOKEN` is set):
   ```bash
   python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
   .venv/bin/uvicorn app.main:app --port 8080
   ```

## Public access (Cloudflare Tunnel + Access)

The tunnel connector runs in the cluster and only makes outbound connections, so no port is opened.

1. **Create a tunnel** in Cloudflare Zero Trust (Networks > Tunnels) and copy its token.
2. **Add a public hostname** pointing at `http://portal.idp-portal.svc.cluster.local:80`.
3. **Put Cloudflare Access in front of it before sharing the link.** The portal has no login of its
   own. Allow only the emails you trust.
4. **Create the secrets and deploy:**
   ```bash
   kubectl create ns idp-portal --dry-run=client -o yaml | kubectl apply -f -
   read -rsp "Cloudflare tunnel token: " T; echo
   kubectl -n idp-portal create secret generic cloudflared-token --from-literal=token="$T" --dry-run=client -o yaml | kubectl apply -f -; unset T
   read -rsp "Portal GitHub PAT: " T; echo
   kubectl -n idp-portal create secret generic portal-github --from-literal=token="$T" --dry-run=client -o yaml | kubectl apply -f -; unset T
   ```
   The portal PAT must be fine-grained, limited to this repository, with **Contents: Read and write** and
   **Pull requests: Read and write**. Without it the portal stays in dry-run mode.
   Test a token before saving it by creating a blob and a PR with a fake branch (expect `201` and `422`).

## GitHub configuration

| Kind | Name | Purpose |
|---|---|---|
| Secret | `BUMP_TOKEN` | Optional. Fine-grained PAT (Contents and Pull requests write) so the release bot can open the image-bump PR. Without it that job is skipped |
| Variable | `PREVIEW_PORT` | Optional. Overrides the Traefik NodePort that the pipeline otherwise reads from the cluster |
| Built in | `GITHUB_TOKEN` | Pushes images to GHCR and backs the short-lived preview pull secret |
| Cluster secret | `argocd/github-token` | PAT with Pull requests: read, used by the PR generator |
| Cluster secret | `idp-portal/portal-github` | PAT the live portal uses to open PRs |
| Cluster secret | `idp-portal/cloudflared-token` | Cloudflare tunnel token |

## Day-2 operations

| Task | How |
|---|---|
| Ship a new portal version | Merge to `main`. CI builds and scans the image, then the release bot opens a bump PR for `gitops/platform.yaml`. Merging it makes ArgoCD roll `portal-prod` |
| Change platform manifests | Edit `gitops/` and merge a PR. `platform-gitops` applies it. Never `kubectl apply` by hand |
| Add a blueprint | Add `templates/<id>/chart` (and optional `src`) and an entry in `app/services/blueprints.py` |
| Clean up a preview | Close the PR. The Application is pruned and `preview-cleanup` removes `pr-<n>` |
| Rotate a token | Create a new fine-grained PAT, test it, replace the secret, restart the deployment |
| Check the preview queue | The runner runs one job at a time. Step timeouts stop a stuck scan from blocking it |

### Troubleshooting

| Symptom | Likely cause |
|---|---|
| Runner shows offline, journal says the registration was deleted | VM clock drift. Fix time sync, re-register the runner |
| `preview-dast` fails at "Wait for ArgoCD" | ApplicationSet error. Run `kubectl -n argocd get applicationset pr-previews -o yaml` and read the conditions |
| ArgoCD logs `401 Bad credentials` | The `github-token` PAT expired or is wrong |
| Form returns 502 | The portal PAT lacks Contents or Pull requests write |
| PR shows "branch out of date" | Branch protection requires up-to-date branches. Use "Update branch" |
| A scaffold PR has no `src/` | It was generated by an older portal. Close it and re-scaffold |


## Security controls

| Layer | Control |
|---|---|
| Admission | Kyverno `ValidatingPolicy` rules for `idp/managed=true` namespaces: non-root, read-only root filesystem, CPU/memory requests and limits, no `:latest` or untagged images |
| Workloads | `runAsNonRoot`, UID 10001, `readOnlyRootFilesystem`, all capabilities dropped, seccomp `RuntimeDefault`, no service account token, per-app NetworkPolicy |
| Supply chain | Actions pinned by commit SHA, scanner images pinned by version, image scanned before it is pushed, package manager removed from runtime images |
| Pipeline | Full-history gitleaks, Trivy config, Checkov, Trivy image gate (CRITICAL/HIGH), ZAP baseline, one `gate` job required to merge |
| CI isolation | Fork PRs never run on the self-hosted runner. Every job has a timeout. Scanner containers are labelled and removed |
| Portal | Strict CSP, same-origin POST check, input validation, no secrets rendered, generic upstream errors |
| Access | Cloudflare Access in front of the portal, outbound-only tunnel, `main` protected for admins too |
| GitOps | Secrets live in the cluster, never in git. The app-of-apps project can only manage Argo CD kinds |

Details and residual risks are in [THREAT_MODEL.md](THREAT_MODEL.md).

## Repository layout

```
app/                    FastAPI portal (services render and open PRs)
templates/<blueprint>/  Golden Path blueprint: chart/ (Helm) and src/ (starter service)
policies/               Kyverno policies
gitops/                 ApplicationSet (previews), platform apps, cloudflared, bootstrap/app-of-apps.yaml
scripts/setup-vm.sh     VM bootstrap: K3s, ArgoCD, Kyverno, runner
.github/workflows/      devsecops-pipeline.yml, preview-cleanup.yml
tests/                  Portal test suite
docs/images/            README screenshots
```

## Known limitations

- Single node and a single runner: no high availability, and pipelines run one job at a time.
- Previews are plain HTTP on a NodePort, and they run without Postgres.
- The repository is public, so the fork-PR guards in the workflows are essential. Prefer a private
  repository for anything real; ArgoCD would then need a repository credential.
- ZAP runs a passive baseline scan, not an active scan.
- The portal has no login of its own and relies on Cloudflare Access.

