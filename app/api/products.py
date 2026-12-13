from __future__ import annotations

from fastapi import APIRouter, Query, status

from app.api.deps import DbSession
from app.schemas import ProductCreate, ProductRead, ProductUpdate
from app.services import products as service

router = APIRouter(prefix="/products", tags=["products"])


@router.get("", response_model=list[ProductRead])
def list_products(
    session: DbSession,
    limit: int = Query(default=100, ge=1, le=500),
    offset: int = Query(default=0, ge=0),
    search: str | None = Query(default=None, max_length=120),
) -> list[ProductRead]:
    return [
        ProductRead.model_validate(product)
        for product in service.list_products(session, limit=limit, offset=offset, search=search)
    ]


@router.post("", response_model=ProductRead, status_code=status.HTTP_201_CREATED)
def create_product(payload: ProductCreate, session: DbSession) -> ProductRead:
    return ProductRead.model_validate(service.create_product(session, payload))


@router.get("/{product_id}", response_model=ProductRead)
def get_product(product_id: int, session: DbSession) -> ProductRead:
    return ProductRead.model_validate(service.get_product(session, product_id))


@router.patch("/{product_id}", response_model=ProductRead)
def update_product(product_id: int, payload: ProductUpdate, session: DbSession) -> ProductRead:
    return ProductRead.model_validate(service.update_product(session, product_id, payload))


@router.delete("/{product_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_product(product_id: int, session: DbSession) -> None:
    service.delete_product(session, product_id)
