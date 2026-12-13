from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


def test_health_is_independent_of_the_database(client: TestClient) -> None:
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_ready_checks_the_database(client: TestClient) -> None:
    response = client.get("/ready")
    assert response.status_code == 200
    assert response.json() == {"status": "ready", "database": "ok"}


def test_ready_returns_503_when_database_is_unreachable(tmp_path: Path) -> None:
    missing = tmp_path / "missing" / "kasuwa.db"
    application = create_app(
        Settings(
            database_url=f"sqlite+pysqlite:///{missing.as_posix()}",
            log_level="CRITICAL",
        )
    )

    with TestClient(application) as client:
        response = client.get("/ready")

    assert response.status_code == 503
    assert response.json()["database"] == "unreachable"


def test_break_release_forces_ready_to_500(tmp_path: Path) -> None:
    application = create_app(
        Settings(
            database_url=f"sqlite+pysqlite:///{(tmp_path / 'ready.db').as_posix()}",
            break_release=True,
            log_level="CRITICAL",
        )
    )

    with TestClient(application) as client:
        ready = client.get("/ready")
        health = client.get("/health")

    assert ready.status_code == 500
    assert "BREAK_RELEASE" in ready.json()["detail"]
    assert health.status_code == 200


def test_metrics_expose_requests_errors_and_latency(client: TestClient) -> None:
    client.get("/products/999999")  # records a 404

    response = client.get("/metrics")
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/plain")
    body = response.text
    assert "# HELP http_requests_total" in body
    assert 'path="/products/{product_id}"' in body
    assert 'http_errors_total{status_class="4xx"}' in body
    assert "http_request_duration_seconds_bucket" in body


def test_docs_and_security_headers(client: TestClient) -> None:
    index = client.get("/")
    assert index.status_code == 200
    assert index.headers["x-content-type-options"] == "nosniff"
    assert "frame-ancestors 'none'" in index.headers["content-security-policy"]
    assert index.headers["x-request-id"]
