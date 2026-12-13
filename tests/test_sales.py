from __future__ import annotations

from decimal import Decimal

from fastapi.testclient import TestClient

from tests.utils import to_decimal


def _sale(client: TestClient, items: list[dict], paid: str = "0", customer_id: int | None = None):
    payload: dict = {"paid_amount": paid, "items": items}
    if customer_id is not None:
        payload["customer_id"] = customer_id
    return client.post("/sales", json=payload)


def test_sale_decrements_stock_and_computes_total(client: TestClient, make_product) -> None:
    product = make_product(unit_price="5000.00", stock_qty=10)

    response = _sale(client, [{"product_id": product["id"], "quantity": 4}], paid="20000.00")
    assert response.status_code == 201, response.text
    sale = response.json()

    assert to_decimal(sale["total"]) == Decimal("20000.00")
    assert to_decimal(sale["paid_amount"]) == Decimal("20000.00")
    assert to_decimal(sale["balance_due"]) == Decimal("0.00")
    assert sale["items"][0]["product_name"] == "Rice (50kg)"
    assert to_decimal(sale["items"][0]["line_total"]) == Decimal("20000.00")

    stock = client.get(f"/products/{product['id']}").json()["stock_qty"]
    assert stock == 6


def test_sale_cannot_exceed_stock_and_leaves_stock_untouched(
    client: TestClient, make_product
) -> None:
    product = make_product(stock_qty=3)

    response = _sale(client, [{"product_id": product["id"], "quantity": 4}], paid="1.00")
    assert response.status_code == 422
    assert response.json()["code"] == "insufficient_stock"

    assert client.get(f"/products/{product['id']}").json()["stock_qty"] == 3
    assert client.get("/sales").json() == []


def test_sale_is_atomic_across_multiple_products(client: TestClient, make_product) -> None:
    rice = make_product(name="Rice", sku="RICE-1", stock_qty=5)
    oil = make_product(name="Oil", sku="OIL-1", stock_qty=1, unit_price="2000.00")

    response = _sale(
        client,
        [
            {"product_id": rice["id"], "quantity": 2},
            {"product_id": oil["id"], "quantity": 2},
        ],
        paid="10.00",
    )
    assert response.status_code == 422

    assert client.get(f"/products/{rice['id']}").json()["stock_qty"] == 5
    assert client.get(f"/products/{oil['id']}").json()["stock_qty"] == 1
    assert client.get("/sales").json() == []


def test_selling_exact_stock_is_allowed(client: TestClient, make_product) -> None:
    product = make_product(unit_price="100.00", stock_qty=2)
    response = _sale(client, [{"product_id": product["id"], "quantity": 2}], paid="200.00")
    assert response.status_code == 201
    assert client.get(f"/products/{product['id']}").json()["stock_qty"] == 0


def test_duplicate_product_lines_are_merged(client: TestClient, make_product) -> None:
    product = make_product(unit_price="1000.00", stock_qty=5)
    response = _sale(
        client,
        [
            {"product_id": product["id"], "quantity": 2},
            {"product_id": product["id"], "quantity": 2},
        ],
        paid="4000.00",
    )
    assert response.status_code == 201
    sale = response.json()
    assert len(sale["items"]) == 1
    assert sale["items"][0]["quantity"] == 4
    assert client.get(f"/products/{product['id']}").json()["stock_qty"] == 1


def test_unpaid_sale_requires_a_customer(client: TestClient, make_product) -> None:
    product = make_product(unit_price="1000.00", stock_qty=1)

    response = _sale(client, [{"product_id": product["id"], "quantity": 1}], paid="400.00")
    assert response.status_code == 422
    assert response.json()["code"] == "business_rule"
    assert client.get(f"/products/{product['id']}").json()["stock_qty"] == 1


def test_overpaying_a_sale_is_rejected(client: TestClient, make_product) -> None:
    product = make_product(unit_price="1000.00", stock_qty=1)
    response = _sale(client, [{"product_id": product["id"], "quantity": 1}], paid="1500.00")
    assert response.status_code == 422
    assert client.get(f"/products/{product['id']}").json()["stock_qty"] == 1


def test_unknown_product_returns_404_and_changes_nothing(client: TestClient, make_product) -> None:
    product = make_product(stock_qty=5)
    response = _sale(
        client,
        [
            {"product_id": product["id"], "quantity": 1},
            {"product_id": 99999, "quantity": 1},
        ],
        paid="1.00",
    )
    assert response.status_code == 404
    assert client.get(f"/products/{product['id']}").json()["stock_qty"] == 5


def test_zero_quantity_is_a_validation_error(client: TestClient, make_product) -> None:
    product = make_product(stock_qty=5)
    response = _sale(client, [{"product_id": product["id"], "quantity": 0}], paid="0")
    assert response.status_code == 422


def test_empty_sale_is_rejected(client: TestClient) -> None:
    response = client.post("/sales", json={"paid_amount": "0", "items": []})
    assert response.status_code == 422
