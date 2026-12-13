from __future__ import annotations

from collections.abc import Callable, Iterator
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import Engine, create_engine, event
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.config import Settings
from app.db import get_session
from app.main import create_app
from app.models import Base


def _enable_foreign_keys(dbapi_connection: Any, _record: Any) -> None:
    cursor = dbapi_connection.cursor()
    cursor.execute("PRAGMA foreign_keys=ON")
    cursor.close()


@pytest.fixture()
def engine() -> Iterator[Engine]:
    engine = create_engine(
        "sqlite+pysqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    event.listen(engine, "connect", _enable_foreign_keys)
    Base.metadata.create_all(engine)
    yield engine
    Base.metadata.drop_all(engine)
    engine.dispose()


@pytest.fixture()
def session_factory(engine: Engine) -> sessionmaker[Session]:
    return sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)


@pytest.fixture()
def app(session_factory: sessionmaker[Session]) -> Iterator[FastAPI]:
    application = create_app(
        Settings(database_url="sqlite+pysqlite://", log_level="CRITICAL", break_release=False)
    )

    def override_session() -> Iterator[Session]:
        session = session_factory()
        try:
            yield session
        except Exception:
            session.rollback()
            raise
        finally:
            session.close()

    application.dependency_overrides[get_session] = override_session
    yield application
    application.dependency_overrides.clear()


@pytest.fixture()
def client(app: FastAPI) -> Iterator[TestClient]:
    with TestClient(app) as test_client:
        yield test_client


@pytest.fixture()
def make_product(client: TestClient) -> Callable[..., dict[str, Any]]:
    def _make(
        *,
        name: str = "Rice (50kg)",
        sku: str = "RICE-50",
        unit_price: str = "5000.00",
        stock_qty: int = 10,
    ) -> dict[str, Any]:
        response = client.post(
            "/products",
            json={
                "name": name,
                "sku": sku,
                "unit_price": unit_price,
                "stock_qty": stock_qty,
            },
        )
        assert response.status_code == 201, response.text
        return response.json()

    return _make


@pytest.fixture()
def make_customer(client: TestClient) -> Callable[..., dict[str, Any]]:
    def _make(*, name: str = "Mama Ngozi", phone: str | None = "08030000001") -> dict[str, Any]:
        response = client.post("/customers", json={"name": name, "phone": phone})
        assert response.status_code == 201, response.text
        return response.json()

    return _make
