from __future__ import annotations

from fastapi import APIRouter, status

from app.api.deps import DbSession
from app.schemas import (
    CustomerBalanceRead,
    DebtorRead,
    DebtPaymentCreate,
    DebtPaymentRead,
)
from app.services import debts as service

router = APIRouter(tags=["debts"])


@router.post("/debts/payments", response_model=DebtPaymentRead, status_code=status.HTTP_201_CREATED)
def record_payment(payload: DebtPaymentCreate, session: DbSession) -> DebtPaymentRead:
    payment, _balance = service.record_payment(session, payload)
    return DebtPaymentRead.model_validate(payment)


@router.get("/debts/outstanding", response_model=list[DebtorRead])
def list_debtors(session: DbSession) -> list[DebtorRead]:
    return service.list_debtors(session)


@router.get("/customers/{customer_id}/balance", response_model=CustomerBalanceRead)
def customer_balance(customer_id: int, session: DbSession) -> CustomerBalanceRead:
    return service.customer_balance(session, customer_id)
