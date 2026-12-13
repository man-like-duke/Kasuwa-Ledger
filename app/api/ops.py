"""Operational endpoints: liveness, readiness and Prometheus metrics."""

from __future__ import annotations

import logging

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from app.db import get_session

logger = logging.getLogger(__name__)

router = APIRouter(tags=["ops"])


@router.get("/health")
def health() -> dict[str, str]:
    """Process liveness only: never touches the database."""
    return {"status": "ok"}


@router.get("/ready")
def ready(request: Request, session: Session = Depends(get_session)) -> Response:
    """Readiness: 503 when the database is unreachable, 500 when the demo flag is set."""
    if request.app.state.settings.break_release:
        logger.error(
            "readiness forced to 500 by BREAK_RELEASE",
            extra={"event": "readiness.break_release"},
        )
        raise HTTPException(
            status_code=500, detail="BREAK_RELEASE enabled: this release is intentionally unhealthy"
        )

    try:
        session.execute(text("SELECT 1"))
    except SQLAlchemyError:
        logger.exception(
            "database readiness check failed", extra={"event": "readiness.db_unreachable"}
        )
        return JSONResponse(
            status_code=503,
            content={"status": "unavailable", "database": "unreachable"},
        )

    return JSONResponse(status_code=200, content={"status": "ready", "database": "ok"})


@router.get("/metrics")
def metrics(request: Request) -> Response:
    return Response(
        content=generate_latest(request.app.state.metrics.registry),
        media_type=CONTENT_TYPE_LATEST,
    )
