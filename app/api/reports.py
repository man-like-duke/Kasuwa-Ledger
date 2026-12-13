from __future__ import annotations

from datetime import UTC, date, datetime

from fastapi import APIRouter, Query
from fastapi.responses import Response

from app.api.deps import DbSession
from app.schemas import DailyReportRead
from app.services import reports as service

router = APIRouter(prefix="/reports", tags=["reports"])


@router.get("/daily", response_model=DailyReportRead)
def daily_report(
    session: DbSession,
    day: date | None = Query(default=None, alias="date"),
) -> DailyReportRead:
    target = day or datetime.now(UTC).date()
    return service.daily_report(session, target)


@router.get("/export.csv", response_class=Response)
def export_csv(session: DbSession) -> Response:
    body = service.sales_csv(session)
    filename = f"kasuwa-sales-{datetime.now(UTC).date().isoformat()}.csv"
    return Response(
        content=body,
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )
