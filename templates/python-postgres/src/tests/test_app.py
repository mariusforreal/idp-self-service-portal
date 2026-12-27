from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_healthz():
    assert client.get("/healthz").json() == {"status": "ok"}


def test_index_reports_service_and_headers():
    r = client.get("/")
    assert r.status_code == 200
    assert {"service", "environment", "database"} <= set(r.json())
    assert r.headers["x-content-type-options"] == "nosniff"
    assert "frame-ancestors 'none'" in r.headers["content-security-policy"]
