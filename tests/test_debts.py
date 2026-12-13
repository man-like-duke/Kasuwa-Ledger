from __future__ import annotations

from decimal import Decimal

from fastapi.testclient import TestClient

from tests.utils import to_decimal


def _credit_sale(
    client: TestClient, product: dict, customer: dict, quantity: int, paid: str
) -> dict:
    response = client.post(
        "/sales",
        json={
            "customer_id": customer["id"],
            "paid_amount": paid,
            "items": [{"product_id": product["id"], "quantity": quantity}],
        },
    )
    assert response.status_code == 201, response.text
    return response.json()


def test_partial_sale_creates_debt_and_payment_reduces_it(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="1000.00", stock_qty=10)
    customer = make_customer()

    sale = _credit_sale(client, product, customer, quantity=1, paid="300.00")
    assert to_decimal(sale["balance_due"]) == Decimal("700.00")

    balance = client.get(f"/customers/{customer['id']}/balance")
    assert balance.status_code == 200
    assert to_decimal(balance.json()["balance"]) == Decimal("700.00")
    assert to_decimal(balance.json()["total_unpaid"]) == Decimal("700.00")
    assert to_decimal(balance.json()["total_payments"]) == Decimal("0.00")

    payment = client.post(
        "/debts/payments", json={"customer_id": customer["id"], "amount": "200.00"}
    )
    assert payment.status_code == 201, payment.text

    balance = client.get(f"/customers/{customer['id']}/balance").json()
    assert to_decimal(balance["balance"]) == Decimal("500.00")
    assert to_decimal(balance["total_payments"]) == Decimal("200.00")


def test_multiple_sales_accumulate(client: TestClient, make_product, make_customer) -> None:
    product = make_product(unit_price="500.00", stock_qty=10)
    customer = make_customer()

    _credit_sale(client, product, customer, quantity=2, paid="200.00")  # debt 800
    _credit_sale(client, product, customer, quantity=1, paid="0.00")  # debt 500

    balance = client.get(f"/customers/{customer['id']}/balance").json()
    assert to_decimal(balance["balance"]) == Decimal("1300.00")
    assert to_decimal(balance["total_unpaid"]) == Decimal("1300.00")


def test_overpayment_is_rejected_and_balance_unchanged(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="1000.00", stock_qty=5)
    customer = make_customer()
    _credit_sale(client, product, customer, quantity=1, paid="0.00")

    response = client.post(
        "/debts/payments", json={"customer_id": customer["id"], "amount": "1000.01"}
    )
    assert response.status_code == 422
    assert response.json()["code"] == "overpayment"

    balance = client.get(f"/customers/{customer['id']}/balance").json()
    assert to_decimal(balance["balance"]) == Decimal("1000.00")


def test_paying_exactly_the_balance_is_allowed(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="1000.00", stock_qty=5)
    customer = make_customer()
    _credit_sale(client, product, customer, quantity=1, paid="0.00")

    response = client.post(
        "/debts/payments", json={"customer_id": customer["id"], "amount": "1000.00"}
    )
    assert response.status_code == 201

    balance = client.get(f"/customers/{customer['id']}/balance").json()
    assert to_decimal(balance["balance"]) == Decimal("0.00")


def test_payment_for_unknown_customer_is_404(client: TestClient) -> None:
    response = client.post("/debts/payments", json={"customer_id": 4242, "amount": "10.00"})
    assert response.status_code == 404


def test_balance_for_unknown_customer_is_404(client: TestClient) -> None:
    assert client.get("/customers/4242/balance").status_code == 404


def test_debtor_list_only_contains_outstanding_balances(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="1000.00", stock_qty=20)
    owing = make_customer(name="Owing Customer", phone="08030000001")
    settled = make_customer(name="Settled Customer", phone="08030000002")

    _credit_sale(client, product, owing, quantity=3, paid="0.00")  # 3000
    _credit_sale(client, product, settled, quantity=1, paid="1000.00")  # 0

    response = client.get("/debts/outstanding")
    assert response.status_code == 200
    debtors = response.json()
    assert [item["customer_name"] for item in debtors] == ["Owing Customer"]
    assert to_decimal(debtors[0]["balance"]) == Decimal("3000.00")


def test_debtor_list_is_sorted_by_balance_descending(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="1000.00", stock_qty=20)
    small = make_customer(name="Small", phone=None)
    large = make_customer(name="Large", phone=None)

    _credit_sale(client, product, small, quantity=1, paid="0.00")
    _credit_sale(client, product, large, quantity=5, paid="0.00")

    debtors = client.get("/debts/outstanding").json()
    assert [item["customer_name"] for item in debtors] == ["Large", "Small"]


def test_customer_delete_blocked_by_debt_history(
    client: TestClient, make_product, make_customer
) -> None:
    product = make_product(unit_price="1000.00", stock_qty=5)
    customer = make_customer()
    _credit_sale(client, product, customer, quantity=1, paid="0.00")

    assert client.delete(f"/customers/{customer['id']}").status_code == 409
