from __future__ import annotations

from datetime import UTC, datetime
from decimal import Decimal

from fastapi.testclient import TestClient

from tests.utils import to_decimal


def _today() -> str:
    return datetime.now(UTC).date().isoformat()


def test_daily_report_totals(client: TestClient, make_product, make_customer) -> None:
    product = make_product(name="Rice", sku="RICE-50", unit_price="1000.00", stock_qty=10)
    customer = make_customer()

    sale = client.post(
        "/sales",
        json={
            "customer_id": customer["id"],
            "paid_amount": "500.00",
            "items": [{"product_id": product["id"], "quantity": 2}],
        },
    )
    assert sale.status_code == 201

    payment = client.post(
        "/debts/payments", json={"customer_id": customer["id"], "amount": "300.00"}
    )
    assert payment.status_code == 201

    response = client.get("/reports/daily", params={"date": _today()})
    assert response.status_code == 200, response.text
    report = response.json()

    assert report["sales_count"] == 1
    assert report["items_sold"] == 2
    assert to_decimal(report["revenue"]) == Decimal("2000.00")
    assert to_decimal(report["cash_collected"]) == Decimal("800.00")
    assert to_decimal(report["outstanding_debt"]) == Decimal("1200.00")


def test_daily_report_defaults_to_today(client: TestClient) -> None:
    report = client.get("/reports/daily").json()
    assert report["date"] == _today()


def test_daily_report_for_empty_day_is_zero(client: TestClient) -> None:
    report = client.get("/reports/daily", params={"date": "2020-01-01"}).json()
    assert report["sales_count"] == 0
    assert report["items_sold"] == 0
    assert to_decimal(report["revenue"]) == Decimal("0.00")
    assert to_decimal(report["cash_collected"]) == Decimal("0.00")


def test_csv_export_contains_sales(client: TestClient, make_product, make_customer) -> None:
    product = make_product(name="Rice", sku="RICE-50", unit_price="1000.00", stock_qty=5)
    customer = make_customer(name="Mama Ngozi")
    client.post(
        "/sales",
        json={
            "customer_id": customer["id"],
            "paid_amount": "1000.00",
            "items": [{"product_id": product["id"], "quantity": 3}],
        },
    )

    response = client.get("/reports/export.csv")
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/csv")
    assert "attachment" in response.headers["content-disposition"]

    body = response.text
    lines = body.lstrip("\ufeff").strip().splitlines()
    assert lines[0] == "sale_id,created_at,customer,total,paid_amount,balance_due,items"
    assert "Mama Ngozi" in body
    assert "Rice x3" in body
    assert ",3000.00,1000.00,2000.00," in body


def test_csv_export_neutralises_formula_injection(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="100.00", stock_qty=5)
    customer = make_customer(name="=1+1")
    client.post(
        "/sales",
        json={
            "customer_id": customer["id"],
            "paid_amount": "100.00",
            "items": [{"product_id": product["id"], "quantity": 1}],
        },
    )

    body = client.get("/reports/export.csv").text
    assert "'=1+1" in body


def test_csv_export_with_no_sales_has_only_the_header(client: TestClient) -> None:
    body = client.get("/reports/export.csv").text
    lines = body.lstrip("\ufeff").strip().splitlines()
    assert len(lines) == 1
    assert lines[0].startswith("sale_id,")
