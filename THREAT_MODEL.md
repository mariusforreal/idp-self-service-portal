# Threat Model (STRIDE)

## Scope and assets

In scope: the portal, the GitHub repo and workflow, the self-hosted runner, K3s, ArgoCD, Kyverno
and preview environments. Key assets: the GitHub PATs, the runner host (which has Docker and
cluster access), the cluster, and the integrity of what gets merged and deployed.

## Trust boundaries and attack surfaces

| # | Surface | Boundary |
|---|---|---|
| A1 | Portal HTTP form (`/scaffold`) | Internet/LAN to portal |
| A2 | Portal to GitHub API (PAT) | Portal to GitHub |
| A3 | Pull requests, including forks | Contributor to CI |
| A4 | Self-hosted runner (Docker + kubeconfig) | CI to host and cluster |
| A5 | Container images and dependencies | Registry/PyPI to cluster |
| A6 | Preview environments (public URLs) | Internet to workloads |
| A7 | ArgoCD (admin credentials, PAT) | Operator to cluster |

## STRIDE

| Threat | Example | Mitigation | Residual |
|---|---|---|---|
| **S**poofing | Forged cross-site POST to `/scaffold`; stolen PAT | Same-origin check on POST; PATs are fine-grained and repo-scoped; ArgoCD initial admin secret must be rotated | Portal has no user auth yet |
| **T**ampering | Malicious manifests in a PR; tampered image or action | Branch protection plus required `gate` check; Kyverno admission; Trivy image gate before push; actions pinned by SHA; pinned scanner images | Same-repo contributors can still edit workflows |
| **R**epudiation | Who requested a scaffold? | Every scaffold is a PR with an author and audit trail in GitHub; ArgoCD sync history | Portal logs do not record a user identity |
| **I**nformation disclosure | Secrets in git; verbose errors; secret leak in logs | gitleaks on full history; no secrets in chart (Secret referenced by name); UI shows generic GitHub errors only; `--redact`; CSP and `no-store` | Preview URLs are unauthenticated |
| **D**enial of service | Resource exhaustion on a single 8 GB node; PR spam creates many previews | Kyverno requires limits; small defaults; workflow `concurrency` cancels superseded runs; ZAP and builds have timeouts | No per-user quota on previews |
| **E**levation of privilege | Fork PR runs code on the runner; root or privileged pod; container escape | Fork PRs skipped by `if:` on every job; `permissions: contents: read`; non-root, read-only rootfs, dropped caps, seccomp RuntimeDefault, no SA token; AppProject limits previews to `pr-*` namespaces | The runner user is in the `docker` group, which is root-equivalent on the host |

## Controls added after the first version

| Surface | Control |
|---|---|
| A1 Portal exposure | Cloudflare Tunnel (outbound only) behind Cloudflare Access; unauthenticated requests get a 302 to the login page |
| A4 Runner availability | Per-step timeouts, labelled scanner containers removed on every run, runs cancelled when a PR closes, fail-fast scaffold layout check |
| A7 Platform drift | ArgoCD app of apps applies `gitops/` from `main`; the `gitops-system` project is limited to Argo CD kinds in the `argocd` namespace |
| Admin bypass | `enforce_admins` is on, so the `gate` requirement and PR rule apply to the repo owner too |
| Release path | The release bot only edits `image.tag` in `gitops/platform.yaml` and only runs for portal-image changes (loop guard); its PAT lives in a repository secret |

## Accepted risks

- **Runner trust.** Anyone who can push a branch to this repo can run code on the VM.
  Keep the repo private or restrict collaborators; use an ephemeral or isolated runner for more.
- **Checkov skips:** `CKV_K8S_21` (namespace set by ArgoCD), `CKV_K8S_43` and `CKV_K8S_15`
  (immutable SHA tags; Kyverno blocks `:latest`), `CKV_K8S_35` (DB password via Secret env),
  `CKV_K8S_40` (upstream Postgres image needs uid 70).
- **HTTP only** for previews; no TLS on the NodePort.
- **ZAP baseline** is passive and fails only on HIGH alerts; it does not replace a full active scan.
- **Single node:** no HA, no network-level isolation beyond NetworkPolicy.
- **Public repository with a self-hosted runner.** Fork PRs are skipped by `if:` guards, but a
  mistake in a workflow guard would expose the VM. Making the repository private is recommended.
- **Long-lived PATs** (ArgoCD, portal, release bot) expire and must be rotated; a leaked token
  grants write access to this repository only, because each is fine-grained and repo-scoped.
- **Preview pull secret** is created from the workflow token and is short-lived (expires with the job).

## Recommended hardening (not yet implemented)

1. SSO or OAuth in front of the portal and previews.
2. Rootless Docker or ephemeral runners (for example actions-runner-controller) in place of the host runner.
3. cosign image signing plus a Kyverno `ImageValidatingPolicy`.
4. TLS via cert-manager and a real domain.
5. Default-deny NetworkPolicy and egress restrictions in preview namespaces.
