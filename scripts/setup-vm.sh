#!/usr/bin/env bash
# =============================================================================
# setup-vm.sh - Bootstrap the IDP platform on a single Ubuntu VM (arch-aware).
#
# Installs: swap, base tools, Docker, kubectl, Helm, gh, K3s, ArgoCD, Kyverno,
#           and a GitHub Actions self-hosted runner (systemd service).
#
# Usage (as the normal user, NOT root; the script calls sudo where needed):
#   export GH_REPO="mariusforreal/idp-self-service-portal"
#   export RUNNER_TOKEN="<registration token>"   # optional, see below
#   ./scripts/setup-vm.sh
#
# Get RUNNER_TOKEN (expires in ~1h) at:
#   GitHub repo -> Settings -> Actions -> Runners -> New self-hosted runner
# If RUNNER_TOKEN is unset, the runner step is skipped (re-run later).
#
# Idempotent: safe to re-run.
# =============================================================================
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

# ---- Tunables ---------------------------------------------------------------
GH_REPO="${GH_REPO:-mariusforreal/idp-self-service-portal}"
RUNNER_TOKEN="${RUNNER_TOKEN:-}"
RUNNER_NAME="${RUNNER_NAME:-$(hostname)-idp}"
RUNNER_LABELS="${RUNNER_LABELS:-self-hosted,linux,arm64}"
RUNNER_DIR="${RUNNER_DIR:-$HOME/actions-runner}"
SWAP_SIZE_GB="${SWAP_SIZE_GB:-2}"
ARGOCD_VERSION="${ARGOCD_VERSION:-stable}"         # pin e.g. v2.13.3 for prod
KYVERNO_CHART_VERSION="${KYVERNO_CHART_VERSION:-}" # empty = latest chart

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[warn] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[error] %s\033[0m\n' "$*" >&2; exit 1; }
trap 'die "failed at line $LINENO"' ERR

# ---- Pre-flight -------------------------------------------------------------
[[ $EUID -ne 0 ]] || die "Run as a normal user (not root). The runner must not run as root."
command -v sudo >/dev/null || die "sudo is required"

ARCH_RAW="$(uname -m)"
case "$ARCH_RAW" in
  aarch64|arm64) ARCH="arm64"; RUNNER_ARCH="arm64" ;;
  x86_64|amd64)  ARCH="amd64"; RUNNER_ARCH="x64" ;;
  *) die "Unsupported architecture: $ARCH_RAW" ;;
esac
log "Detected architecture: $ARCH_RAW -> $ARCH"
MIN_FREE_GB="${MIN_FREE_GB:-8}"
FREE_GB="$(df -BG --output=avail / | tail -1 | tr -dc '0-9')"
if (( FREE_GB < MIN_FREE_GB )); then
  die "Only ${FREE_GB}G free on /; need >= ${MIN_FREE_GB}G (K3s, images, Trivy DB). Grow the disk or set MIN_FREE_GB to override."
fi
sudo -v   # prompt for sudo password once

# ---- 1. Swap (low-RAM VM) ---------------------------------------------------
log "Configuring swap"
if [[ -n "$(swapon --show --noheadings)" ]]; then
  echo "swap already active, skipping:"; swapon --show
else
  sudo fallocate -l "${SWAP_SIZE_GB}G" /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

# ---- 2. Base packages -------------------------------------------------------
log "Installing base packages"
sudo apt-get update -y
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  ca-certificates curl git jq gnupg unzip tar python3-pip python3-venv \
  docker.io
sudo systemctl enable --now docker
sudo usermod -aG docker "$USER"

# ---- 3. kubectl -------------------------------------------------------------
if ! command -v kubectl >/dev/null; then
  log "Installing kubectl ($ARCH)"
  KVER="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
  curl -fsSLo /tmp/kubectl "https://dl.k8s.io/release/${KVER}/bin/linux/${ARCH}/kubectl"
  curl -fsSLo /tmp/kubectl.sha256 "https://dl.k8s.io/release/${KVER}/bin/linux/${ARCH}/kubectl.sha256"
  echo "$(cat /tmp/kubectl.sha256)  /tmp/kubectl" | sha256sum --check
  sudo install -o root -g root -m 0755 /tmp/kubectl /usr/local/bin/kubectl
  rm -f /tmp/kubectl /tmp/kubectl.sha256
fi

# ---- 4. Helm ----------------------------------------------------------------
if ! command -v helm >/dev/null; then
  log "Installing Helm"
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

# ---- 5. GitHub CLI ----------------------------------------------------------
if ! command -v gh >/dev/null; then
  log "Installing GitHub CLI"
  sudo mkdir -p -m 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
  sudo apt-get update -y && sudo apt-get install -y gh
fi

# ---- 6. K3s -----------------------------------------------------------------
if ! command -v k3s >/dev/null; then
  log "Installing K3s (servicelb + metrics-server disabled, Traefik kept)"
  curl -sfL https://get.k3s.io | \
    INSTALL_K3S_EXEC="server --disable servicelb --disable metrics-server --write-kubeconfig-mode 600" sh -
fi
log "Configuring kubeconfig for $USER"
mkdir -p "$HOME/.kube"
sudo cp /etc/rancher/k3s/k3s.yaml "$HOME/.kube/config"
sudo chown "$USER":"$USER" "$HOME/.kube/config"
chmod 600 "$HOME/.kube/config"
export KUBECONFIG="$HOME/.kube/config"

log "Waiting for node to register and become Ready"
for _ in $(seq 1 60); do
  [[ -n "$(kubectl get nodes --no-headers 2>/dev/null)" ]] && break
  sleep 5
done
kubectl wait --for=condition=Ready node --all --timeout=300s


# ---- 7. ArgoCD (includes ApplicationSet controller) -------------------------
log "Installing ArgoCD ($ARGOCD_VERSION)"
kubectl get ns argocd >/dev/null 2>&1 || kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl -n argocd rollout status deploy/argocd-server --timeout=600s
kubectl -n argocd rollout status deploy/argocd-applicationset-controller --timeout=300s

# ---- 8. Kyverno -------------------------------------------------------------
log "Installing Kyverno (single replica, low-memory)"
helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install kyverno kyverno/kyverno \
  --namespace kyverno --create-namespace \
  ${KYVERNO_CHART_VERSION:+--version "$KYVERNO_CHART_VERSION"} \
  --set admissionController.replicas=1 \
  --set backgroundController.replicas=1 \
  --set cleanupController.replicas=1 \
  --set reportsController.replicas=1 \
  --wait --timeout 10m

# ---- 9. GitHub Actions self-hosted runner -----------------------------------
if [[ -z "$RUNNER_TOKEN" ]]; then
  warn "RUNNER_TOKEN not set - skipping runner registration."
  warn "Re-run with: RUNNER_TOKEN=<token> ./scripts/setup-vm.sh"
else
  log "Installing GitHub Actions runner ($RUNNER_ARCH) for $GH_REPO"
  mkdir -p "$RUNNER_DIR"
  cd "$RUNNER_DIR"
  if [[ ! -f .runner ]]; then
    RVER="$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')"
    TARBALL="actions-runner-linux-${RUNNER_ARCH}-${RVER}.tar.gz"
    curl -fsSLO "https://github.com/actions/runner/releases/download/v${RVER}/${TARBALL}"
    tar xzf "$TARBALL" && rm -f "$TARBALL"
    sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a ./bin/installdependencies.sh </dev/null
    ./config.sh --unattended --replace \
      --url "https://github.com/${GH_REPO}" \
      --token "$RUNNER_TOKEN" \
      --name "$RUNNER_NAME" \
      --labels "$RUNNER_LABELS" \
      --work _work
  else
    echo "runner already configured"
  fi
  sudo ./svc.sh install "$USER" || true
  sudo ./svc.sh start || true
  sudo ./svc.sh status | head -5 || true
  cd - >/dev/null
fi

# ---- Summary ----------------------------------------------------------------
ARGO_PW="$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"
log "Bootstrap complete"
cat <<EOF
  Node         : $(kubectl get nodes --no-headers | awk '{print $1" "$2}')
  ArgoCD admin : user=admin  password=${ARGO_PW:-<unavailable>}
  ArgoCD UI    : kubectl -n argocd port-forward svc/argocd-server 8443:443  -> https://localhost:8443
  Runner       : $RUNNER_DIR (systemd: actions.runner.*)

  IMPORTANT: log out/in (or run 'newgrp docker') so the docker group applies,
  then restart the runner: cd $RUNNER_DIR && sudo ./svc.sh stop && sudo ./svc.sh start
  Change the ArgoCD admin password and delete argocd-initial-admin-secret.
EOF

