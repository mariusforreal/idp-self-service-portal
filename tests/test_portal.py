import pytest
import yaml
from fastapi.testclient import TestClient

from app.config import load_settings
from app.main import app
from app.services import scaffold
from app.services.blueprints import ValidationError, validate

client = TestClient(app)


@pytest.fixture(autouse=True)
def _no_token(monkeypatch):
    monkeypatch.delenv("GITHUB_TOKEN", raising=False)


def test_healthz():
    assert client.get("/healthz").json() == {"status": "ok"}


def test_index_and_security_headers():
    r = client.get("/")
    assert r.status_code == 200
    assert "Hardened Python Microservice" in r.text
    assert "script-src 'self'" in r.headers["content-security-policy"]
    assert r.headers["x-frame-options"] == "DENY"
    assert r.headers["x-content-type-options"] == "nosniff"


@pytest.mark.parametrize("name", ["", "ab", "Bad_Name", "-lead", "trail-", "x" * 40, "a/../b"])
def test_invalid_names_rejected(name):
    with pytest.raises(ValidationError):
        validate(name, "dev", "python-postgres")


def test_invalid_env_and_blueprint():
    with pytest.raises(ValidationError):
        validate("good-app", "qa", "python-postgres")
    with pytest.raises(ValidationError):
        validate("good-app", "dev", "nope")


def test_render_generates_compliant_values():
    files = scaffold.render(load_settings(), "payments-api", "dev", "python-postgres")
    assert "apps/payments-api/Chart.yaml" in files
    assert "apps/payments-api/templates/deployment.yaml" in files
    values = yaml.safe_load(files["apps/payments-api/values.yaml"])
    assert values["app"]["name"] == "payments-api"
    assert not values["image"]["tag"] == "latest"
    assert values["resources"]["limits"]["memory"]
    assert yaml.safe_load(files["apps/payments-api/Chart.yaml"])["name"] == "payments-api"


def test_render_includes_buildable_app_source():
    files = scaffold.render(load_settings(), "payments-api", "dev", "python-postgres")
    for path in (
        "apps/payments-api/src/Dockerfile",
        "apps/payments-api/src/app/main.py",
        "apps/payments-api/src/requirements.txt",
        "apps/payments-api/src/tests/test_app.py",
        "apps/payments-api/.helmignore",
    ):
        assert path in files, path
    assert not any(
        "__pycache__" in p or ".pytest_cache" in p or p.endswith(".pyc") for p in files
    )
    values = yaml.safe_load(files["apps/payments-api/values.yaml"])
    assert values["image"]["repository"] == "ghcr.io/mariusforreal/payments-api"
    assert values["image"]["tag"] != "latest"
    dockerfile = files["apps/payments-api/src/Dockerfile"]
    assert "USER 10001" in dockerfile


def test_scaffold_endpoint_dry_run():
    r = client.post("/scaffold", data={"name": "orders-svc", "environment": "dev",
                                       "blueprint": "python-postgres"})
    assert r.status_code == 200
    assert "Dry run" in r.text and "apps/orders-svc/values.yaml" in r.text


def test_empty_env_vars_fall_back_to_defaults(monkeypatch):
    """CI exports unset repo variables as empty strings; defaults must still apply."""
    monkeypatch.setenv("PREVIEW_DOMAIN", "")
    monkeypatch.setenv("PREVIEW_PORT", "")
    s = load_settings()
    assert s.preview_domain == "192-168-134-11.nip.io"
    assert s.preview_port == "31886"


def test_result_page_shows_verification_links(monkeypatch):
    """With a token the result page links to the checks, preview URL and image."""
    from app.services.github_pr import PullRequestResult

    monkeypatch.delenv("PREVIEW_DOMAIN", raising=False)
    monkeypatch.delenv("PREVIEW_PORT", raising=False)
    monkeypatch.setenv("GITHUB_TOKEN", "test-token")
    monkeypatch.setattr(
        "app.main.open_pull_request",
        lambda *a, **k: PullRequestResult(
            number=42, url="https://github.com/o/r/pull/42", branch="scaffold/shop-api"
        ),
    )
    r = client.post("/scaffold", data={"name": "shop-api", "environment": "dev",
                                       "blueprint": "python-postgres"})
    assert r.status_code == 200
    assert "https://github.com/o/r/pull/42/checks" in r.text
    assert "pr-42.192-168-134-11.nip.io:31886" in r.text
    assert "ghcr.io/mariusforreal/shop-api" in r.text


def test_scaffold_endpoint_rejects_bad_input_and_escapes():
    r = client.post("/scaffold", data={"name": "<script>x</script>", "environment": "dev",
                                       "blueprint": "python-postgres"})
    assert r.status_code == 422
    assert "<script>x" not in r.text


def test_cross_origin_post_blocked():
    r = client.post("/scaffold", headers={"origin": "https://evil.example"},
                    data={"name": "orders-svc", "environment": "dev", "blueprint": "python-postgres"})
    assert r.status_code == 403
