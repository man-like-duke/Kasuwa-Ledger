"""Customer debt: balances, payments and the debtor list."""

from __future__ import annotations

import logging
from decimal import Decimal

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.errors import NotFoundError, OverpaymentError
from app.models import Customer, DebtPayment, Sale, utcnow
from app.schemas import CustomerBalanceRead, DebtorRead, DebtPaymentCreate
from app.services.money import money

logger = logging.getLogger(__name__)


def _totals(session: Session, customer_id: int) -> tuple[Decimal, Decimal]:
    unpaid = session.scalar(
        select(func.coalesce(func.sum(Sale.total - Sale.paid_amount), 0)).where(
            Sale.customer_id == customer_id
        )
    )
    paid = session.scalar(
        select(func.coalesce(func.sum(DebtPayment.amount), 0)).where(
            DebtPayment.customer_id == customer_id
        )
    )
    return money(unpaid), money(paid)


def customer_balance(session: Session, customer_id: int) -> CustomerBalanceRead:
    customer = session.get(Customer, customer_id)
    if customer is None:
        raise NotFoundError(f"Customer {customer_id} not found")

    unpaid, paid = _totals(session, customer_id)
    return CustomerBalanceRead(
        customer_id=customer.id,
        customer_name=customer.name,
        total_unpaid=unpaid,
        total_payments=paid,
        balance=money(unpaid - paid),
        updated_at=utcnow(),
    )


def record_payment(session: Session, payload: DebtPaymentCreate) -> tuple[DebtPayment, Decimal]:
    """Apply a payment to a customer's debt.

    The customer row is locked so two concurrent payments cannot both pass the balance check.
    Overpayment is rejected instead of being stored as a credit.
    """
    customer = session.scalars(
        select(Customer).where(Customer.id == payload.customer_id).with_for_update()
    ).first()
    if customer is None:
        raise NotFoundError(f"Customer {payload.customer_id} not found")

    unpaid, paid = _totals(session, customer.id)
    outstanding = money(unpaid - paid)
    amount = money(payload.amount)
    if amount > outstanding:
        raise OverpaymentError(str(amount), str(outstanding))

    payment = DebtPayment(customer_id=customer.id, amount=amount)
    session.add(payment)
    session.commit()

    logger.info(
        "debt payment recorded",
        extra={
            "event": "debt.payment",
            "customer_id": customer.id,
            "payment_id": payment.id,
        },
    )
    return payment, money(outstanding - amount)


def list_debtors(session: Session) -> list[DebtorRead]:
    unpaid = (
        select(
            Sale.customer_id.label("customer_id"),
            func.sum(Sale.total - Sale.paid_amount).label("unpaid"),
        )
        .where(Sale.customer_id.is_not(None))
        .group_by(Sale.customer_id)
        .subquery()
    )
    payments = (
        select(
            DebtPayment.customer_id.label("customer_id"),
            func.sum(DebtPayment.amount).label("paid"),
        )
        .group_by(DebtPayment.customer_id)
        .subquery()
    )

    statement = (
        select(
            Customer.id,
            Customer.name,
            Customer.phone,
            func.coalesce(unpaid.c.unpaid, 0),
            func.coalesce(payments.c.paid, 0),
        )
        .outerjoin(unpaid, unpaid.c.customer_id == Customer.id)
        .outerjoin(payments, payments.c.customer_id == Customer.id)
    )

    debtors: list[DebtorRead] = []
    now = utcnow()
    for customer_id, name, phone, unpaid_total, paid_total in session.execute(statement):
        balance = money(money(unpaid_total) - money(paid_total))
        if balance <= 0:
            continue
        debtors.append(
            DebtorRead(
                customer_id=customer_id,
                customer_name=name,
                phone=phone,
                balance=balance,
                updated_at=now,
            )
        )
    debtors.sort(key=lambda debtor: debtor.balance, reverse=True)
    return debtors


def total_outstanding(session: Session) -> Decimal:
    unpaid = session.scalar(select(func.coalesce(func.sum(Sale.total - Sale.paid_amount), 0)))
    paid = session.scalar(select(func.coalesce(func.sum(DebtPayment.amount), 0)))
    return money(money(unpaid) - money(paid))
