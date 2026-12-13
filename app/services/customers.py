"""Customer operations."""

from __future__ import annotations

import logging

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.errors import ConflictError, NotFoundError
from app.models import Customer
from app.schemas import CustomerCreate, CustomerUpdate

logger = logging.getLogger(__name__)


def list_customers(
    session: Session, *, limit: int = 100, offset: int = 0, search: str | None = None
) -> list[Customer]:
    statement = select(Customer).order_by(Customer.name, Customer.id).limit(limit).offset(offset)
    if search:
        pattern = f"%{search.strip()}%"
        statement = statement.where(Customer.name.ilike(pattern) | Customer.phone.ilike(pattern))
    return list(session.scalars(statement))


def get_customer(session: Session, customer_id: int) -> Customer:
    customer = session.get(Customer, customer_id)
    if customer is None:
        raise NotFoundError(f"Customer {customer_id} not found")
    return customer


def create_customer(session: Session, payload: CustomerCreate) -> Customer:
    customer = Customer(name=payload.name, phone=payload.phone)
    session.add(customer)
    session.commit()
    logger.info("customer created", extra={"event": "customer.created", "customer_id": customer.id})
    return customer


def update_customer(session: Session, customer_id: int, payload: CustomerUpdate) -> Customer:
    customer = get_customer(session, customer_id)
    changes = payload.model_dump(exclude_unset=True)
    for field, value in changes.items():
        setattr(customer, field, value)
    session.commit()
    logger.info(
        "customer updated",
        extra={"event": "customer.updated", "customer_id": customer.id, "fields": sorted(changes)},
    )
    return customer


def delete_customer(session: Session, customer_id: int) -> None:
    customer = get_customer(session, customer_id)
    session.delete(customer)
    try:
        session.commit()
    except IntegrityError as exc:
        session.rollback()
        raise ConflictError(
            f"Customer {customer_id} has sales or payments and cannot be deleted"
        ) from exc
    logger.info("customer deleted", extra={"event": "customer.deleted", "customer_id": customer_id})
