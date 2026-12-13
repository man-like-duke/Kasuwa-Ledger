from __future__ import annotations

from fastapi.testclient import TestClient


def test_customer_crud(client: TestClient) -> None:
    created = client.post("/customers", json={"name": "  Mama Ngozi ", "phone": " 0803 "})
    assert created.status_code == 201, created.text
    customer = created.json()
    assert customer["name"] == "Mama Ngozi"
    assert customer["phone"] == "0803"

    listed = client.get("/customers")
    assert [item["id"] for item in listed.json()] == [customer["id"]]

    patched = client.patch(f"/customers/{customer['id']}", json={"phone": None})
    assert patched.status_code == 200
    assert patched.json()["phone"] is None

    assert client.delete(f"/customers/{customer['id']}").status_code == 204
    assert client.get(f"/customers/{customer['id']}").status_code == 404


def test_customer_search_by_name_and_phone(client: TestClient, make_customer) -> None:
    make_customer(name="Alhaji Musa", phone="08030000002")
    make_customer(name="Blessing Okoro", phone="08030000003")

    by_name = client.get("/customers", params={"search": "musa"}).json()
    assert [item["name"] for item in by_name] == ["Alhaji Musa"]

    by_phone = client.get("/customers", params={"search": "000003"}).json()
    assert [item["name"] for item in by_phone] == ["Blessing Okoro"]


def test_blank_customer_name_is_rejected(client: TestClient) -> None:
    response = client.post("/customers", json={"name": "   "})
    assert response.status_code == 422


def test_unknown_customer_is_404(client: TestClient) -> None:
    assert client.get("/customers/9999").status_code == 404
