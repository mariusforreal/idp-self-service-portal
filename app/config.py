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


def load_settings() -> Settings:
    return Settings(
        github_token=os.environ.get("GITHUB_TOKEN", ""),
        gitops_repo=os.environ.get("GITOPS_REPO", "mariusforreal/idp-self-service-portal"),
        base_branch=os.environ.get("GITOPS_BASE_BRANCH", "main"),
        preview_domain=os.environ.get("PREVIEW_DOMAIN", "192-168-134-11.nip.io"),
        preview_port=os.environ.get("PREVIEW_PORT", "31886"),
        blueprint_dir=Path(os.environ.get("BLUEPRINT_DIR", str(ROOT / "templates"))),
        apps_path=os.environ.get("APPS_PATH", "apps"),
    )
