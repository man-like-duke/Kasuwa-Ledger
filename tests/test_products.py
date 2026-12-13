from __future__ import annotations

from decimal import Decimal

from fastapi.testclient import TestClient

from tests.utils import to_decimal


def test_product_crud(client: TestClient) -> None:
    created = client.post(
        "/products",
        json={"name": "  Rice  ", "sku": "rice-50", "unit_price": "5000.50", "stock_qty": 7},
    )
    assert created.status_code == 201, created.text
    product = created.json()
    assert product["name"] == "Rice"
    assert product["sku"] == "RICE-50"
    assert to_decimal(product["unit_price"]) == Decimal("5000.50")
    assert product["stock_qty"] == 7

    product_id = product["id"]
    listed = client.get("/products")
    assert listed.status_code == 200
    assert [item["id"] for item in listed.json()] == [product_id]

    patched = client.patch(f"/products/{product_id}", json={"unit_price": "5100.00"})
    assert patched.status_code == 200
    assert to_decimal(patched.json()["unit_price"]) == Decimal("5100.00")

    fetched = client.get(f"/products/{product_id}")
    assert fetched.status_code == 200

    deleted = client.delete(f"/products/{product_id}")
    assert deleted.status_code == 204
    assert client.get(f"/products/{product_id}").status_code == 404


def test_duplicate_sku_is_a_conflict(client: TestClient, make_product) -> None:
    make_product(sku="RICE-50")
    response = client.post(
        "/products",
        json={"name": "Another rice", "sku": "rice-50", "unit_price": "4000.00", "stock_qty": 1},
    )
    assert response.status_code == 409
    assert response.json()["code"] == "conflict"


def test_product_cannot_be_deleted_with_sales_history(client: TestClient, make_product) -> None:
    product = make_product(stock_qty=5)
    sale = client.post(
        "/sales",
        json={
            "paid_amount": "25000.00",
            "items": [{"product_id": product["id"], "quantity": 5}],
        },
    )
    assert sale.status_code == 201

    response = client.delete(f"/products/{product['id']}")
    assert response.status_code == 409


def test_negative_price_is_rejected(client: TestClient) -> None:
    response = client.post(
        "/products",
        json={"name": "Bad", "sku": "BAD-1", "unit_price": "-1.00", "stock_qty": 1},
    )
    assert response.status_code == 422


def test_missing_product_is_404(client: TestClient) -> None:
    assert client.get("/products/9999").status_code == 404


def test_search_filters_products(client: TestClient, make_product) -> None:
    make_product(name="Rice", sku="RICE-50")
    make_product(name="Oil", sku="OIL-5L")
    response = client.get("/products", params={"search": "oil"})
    assert response.status_code == 200
    assert [item["sku"] for item in response.json()] == ["OIL-5L"]
