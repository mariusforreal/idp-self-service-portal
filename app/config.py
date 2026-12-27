"""Runtime configuration, read from environment variables only (12-factor)."""
import os
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


@dataclass(frozen=True)
class Settings:
    github_token: str
    gitops_repo: str
    base_branch: str
    preview_domain: str
    preview_port: str
    blueprint_dir: Path
    apps_path: str

    @property
    def dry_run(self) -> bool:
        """Without a token the portal only renders manifests (no PR)."""
        return not self.github_token


def _env(name: str, default: str) -> str:
    """Env var with a default that also applies when the variable is set but empty.

    CI and Kubernetes often export unset repo variables as empty strings, which
    os.environ.get(name, default) would return instead of the default.
    """
    return os.environ.get(name) or default


def load_settings() -> Settings:
    return Settings(
        github_token=os.environ.get("GITHUB_TOKEN", ""),
        gitops_repo=_env("GITOPS_REPO", "mariusforreal/idp-self-service-portal"),
        base_branch=_env("GITOPS_BASE_BRANCH", "main"),
        preview_domain=_env("PREVIEW_DOMAIN", "192-168-134-11.nip.io"),
        preview_port=_env("PREVIEW_PORT", "31886"),
        blueprint_dir=Path(_env("BLUEPRINT_DIR", str(ROOT / "templates"))),
        apps_path=_env("APPS_PATH", "apps"),
    )
