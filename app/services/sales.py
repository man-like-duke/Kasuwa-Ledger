"""Sales: price from the catalogue, lock stock, decrement and record atomically."""

from __future__ import annotations

import logging
from decimal import Decimal

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.errors import BusinessRuleError, InsufficientStockError, NotFoundError
from app.models import Customer, Product, Sale, SaleItem
from app.schemas import SaleCreate
from app.services.money import money

logger = logging.getLogger(__name__)


def _merge_quantities(payload: SaleCreate) -> dict[int, int]:
    quantities: dict[int, int] = {}
    for item in payload.items:
        quantities[item.product_id] = quantities.get(item.product_id, 0) + item.quantity
    return quantities


def create_sale(session: Session, payload: SaleCreate) -> Sale:
    """Create a sale in one transaction.

    Products are locked with ``SELECT ... FOR UPDATE`` (PostgreSQL) so concurrent tills cannot
    oversell. Any failure raises before commit and leaves stock untouched.
    """
    quantities = _merge_quantities(payload)

    products = session.scalars(
        select(Product).where(Product.id.in_(quantities)).order_by(Product.id).with_for_update()
    ).all()
    by_id = {product.id: product for product in products}

    missing = sorted(set(quantities) - set(by_id))
    if missing:
        raise NotFoundError(f"Products not found: {missing}")

    total = Decimal("0.00")
    for product_id, quantity in quantities.items():
        product = by_id[product_id]
        if product.stock_qty < quantity:
            raise InsufficientStockError(product.name, quantity, product.stock_qty)
        total += product.unit_price * quantity
    total = money(total)

    paid = money(payload.paid_amount)
    if paid > total:
        raise BusinessRuleError("paid_amount cannot exceed the sale total")

    customer: Customer | None = None
    if payload.customer_id is not None:
        customer = session.get(Customer, payload.customer_id)
        if customer is None:
            raise NotFoundError(f"Customer {payload.customer_id} not found")

    if paid < total and customer is None:
        raise BusinessRuleError("A sale with an unpaid balance requires a customer")

    for product_id, quantity in quantities.items():
        by_id[product_id].stock_qty -= quantity

    sale = Sale(customer_id=customer.id if customer else None, total=total, paid_amount=paid)
    sale.items = [
        SaleItem(
            product_id=product_id,
            quantity=quantity,
            unit_price=by_id[product_id].unit_price,
            line_total=money(by_id[product_id].unit_price * quantity),
        )
        for product_id, quantity in quantities.items()
    ]
    session.add(sale)
    session.commit()

    logger.info(
        "sale recorded",
        extra={
            "event": "sale.created",
            "sale_id": sale.id,
            "customer_id": sale.customer_id,
            "status": "unpaid" if sale.balance_due > 0 else "paid",
        },
    )
    return sale


def list_sales(session: Session, *, limit: int = 50, offset: int = 0) -> list[Sale]:
    statement = (
        select(Sale).order_by(Sale.created_at.desc(), Sale.id.desc()).limit(limit).offset(offset)
    )
    return list(session.scalars(statement))


def get_sale(session: Session, sale_id: int) -> Sale:
    sale = session.get(Sale, sale_id)
    if sale is None:
        raise NotFoundError(f"Sale {sale_id} not found")
    return sale
