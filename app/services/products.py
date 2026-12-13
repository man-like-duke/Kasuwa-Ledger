"""Product catalogue operations."""

from __future__ import annotations

import logging

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.errors import ConflictError, NotFoundError
from app.models import Product
from app.schemas import ProductCreate, ProductUpdate

logger = logging.getLogger(__name__)


def list_products(
    session: Session, *, limit: int = 100, offset: int = 0, search: str | None = None
) -> list[Product]:
    statement = select(Product).order_by(Product.name, Product.id).limit(limit).offset(offset)
    if search:
        pattern = f"%{search.strip()}%"
        statement = statement.where(Product.name.ilike(pattern) | Product.sku.ilike(pattern))
    return list(session.scalars(statement))


def get_product(session: Session, product_id: int) -> Product:
    product = session.get(Product, product_id)
    if product is None:
        raise NotFoundError(f"Product {product_id} not found")
    return product


def _commit(session: Session, product: Product) -> Product:
    try:
        session.commit()
    except IntegrityError as exc:
        session.rollback()
        raise ConflictError(f"SKU {product.sku} already exists") from exc
    return product


def create_product(session: Session, payload: ProductCreate) -> Product:
    product = Product(
        name=payload.name,
        sku=payload.sku,
        unit_price=payload.unit_price,
        stock_qty=payload.stock_qty,
    )
    session.add(product)
    _commit(session, product)
    logger.info("product created", extra={"event": "product.created", "product_id": product.id})
    return product


def update_product(session: Session, product_id: int, payload: ProductUpdate) -> Product:
    product = get_product(session, product_id)
    changes = payload.model_dump(exclude_unset=True)
    for field, value in changes.items():
        setattr(product, field, value)
    session.commit()
    logger.info(
        "product updated",
        extra={"event": "product.updated", "product_id": product.id, "fields": sorted(changes)},
    )
    return product


def delete_product(session: Session, product_id: int) -> None:
    product = get_product(session, product_id)
    session.delete(product)
    try:
        session.commit()
    except IntegrityError as exc:
        session.rollback()
        raise ConflictError(
            f"Product {product_id} has sales history and cannot be deleted"
        ) from exc
    logger.info("product deleted", extra={"event": "product.deleted", "product_id": product_id})
