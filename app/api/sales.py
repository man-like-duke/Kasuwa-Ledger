from __future__ import annotations

from fastapi import APIRouter, Query, status

from app.api.deps import DbSession
from app.schemas import SaleCreate, SaleRead
from app.services import sales as service

router = APIRouter(prefix="/sales", tags=["sales"])


@router.get("", response_model=list[SaleRead])
def list_sales(
    session: DbSession,
    limit: int = Query(default=50, ge=1, le=500),
    offset: int = Query(default=0, ge=0),
) -> list[SaleRead]:
    return [
        SaleRead.model_validate(sale)
        for sale in service.list_sales(session, limit=limit, offset=offset)
    ]


@router.post("", response_model=SaleRead, status_code=status.HTTP_201_CREATED)
def create_sale(payload: SaleCreate, session: DbSession) -> SaleRead:
    return SaleRead.model_validate(service.create_sale(session, payload))


@router.get("/{sale_id}", response_model=SaleRead)
def get_sale(sale_id: int, session: DbSession) -> SaleRead:
    return SaleRead.model_validate(service.get_sale(session, sale_id))
