# hello-api-02

Blueprint: `python-postgres`  
Environment: `dev`

Scaffolded by the IDP self-service portal.

- `src/` is a starter FastAPI service with a hardened non-root Dockerfile and tests.
- The PR pipeline tests, builds, scans (Trivy) and pushes `ghcr.io/mariusforreal/hello-api-02:<sha7>`,
  then ArgoCD deploys it to an ephemeral `pr-<number>` preview (Postgres is off in
  previews; create the `hello-api-02-db` Secret to enable it elsewhere).
- The `image.tag` in `values.yaml` is a placeholder until a release build exists.
