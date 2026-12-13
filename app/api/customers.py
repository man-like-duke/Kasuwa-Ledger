from __future__ import annotations

from fastapi import APIRouter, Query, status

from app.api.deps import DbSession
from app.schemas import CustomerCreate, CustomerRead, CustomerUpdate
from app.services import customers as service

router = APIRouter(prefix="/customers", tags=["customers"])


@router.get("", response_model=list[CustomerRead])
def list_customers(
    session: DbSession,
    limit: int = Query(default=100, ge=1, le=500),
    offset: int = Query(default=0, ge=0),
    search: str | None = Query(default=None, max_length=120),
) -> list[CustomerRead]:
    return [
        CustomerRead.model_validate(customer)
        for customer in service.list_customers(session, limit=limit, offset=offset, search=search)
    ]


@router.post("", response_model=CustomerRead, status_code=status.HTTP_201_CREATED)
def create_customer(payload: CustomerCreate, session: DbSession) -> CustomerRead:
    return CustomerRead.model_validate(service.create_customer(session, payload))


@router.get("/{customer_id}", response_model=CustomerRead)
def get_customer(customer_id: int, session: DbSession) -> CustomerRead:
    return CustomerRead.model_validate(service.get_customer(session, customer_id))


@router.patch("/{customer_id}", response_model=CustomerRead)
def update_customer(customer_id: int, payload: CustomerUpdate, session: DbSession) -> CustomerRead:
    return CustomerRead.model_validate(service.update_customer(session, customer_id, payload))


@router.delete("/{customer_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_customer(customer_id: int, session: DbSession) -> None:
    service.delete_customer(session, customer_id)
