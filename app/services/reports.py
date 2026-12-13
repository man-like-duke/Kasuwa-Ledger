"""Reporting: daily aggregates and CSV export."""

from __future__ import annotations

import csv
import io
from datetime import UTC, date, datetime, time, timedelta

from sqlalchemy import func, select
from sqlalchemy.orm import Session, joinedload, selectinload

from app.models import DebtPayment, Sale, SaleItem
from app.schemas import DailyReportRead
from app.services.debts import total_outstanding
from app.services.money import money

CSV_HEADER = (
    "sale_id",
    "created_at",
    "customer",
    "total",
    "paid_amount",
    "balance_due",
    "items",
)


def _window(day: date) -> tuple[datetime, datetime]:
    start = datetime.combine(day, time.min, tzinfo=UTC)
    return start, start + timedelta(days=1)


def daily_report(session: Session, day: date) -> DailyReportRead:
    start, end = _window(day)

    sales_count, revenue, sale_cash = session.execute(
        select(
            func.count(Sale.id),
            func.coalesce(func.sum(Sale.total), 0),
            func.coalesce(func.sum(Sale.paid_amount), 0),
        ).where(Sale.created_at >= start, Sale.created_at < end)
    ).one()

    items_sold = session.scalar(
        select(func.coalesce(func.sum(SaleItem.quantity), 0))
        .join(Sale, Sale.id == SaleItem.sale_id)
        .where(Sale.created_at >= start, Sale.created_at < end)
    )

    debt_cash = session.scalar(
        select(func.coalesce(func.sum(DebtPayment.amount), 0)).where(
            DebtPayment.created_at >= start, DebtPayment.created_at < end
        )
    )

    return DailyReportRead(
        date=day,
        sales_count=int(sales_count or 0),
        items_sold=int(items_sold or 0),
        revenue=money(revenue),
        cash_collected=money(money(sale_cash) + money(debt_cash)),
        outstanding_debt=total_outstanding(session),
    )


def _safe_csv_cell(value: object) -> str:
    """Neutralise spreadsheet formula injection while keeping the value readable."""
    text = "" if value is None else str(value)
    if text and text[0] in ("=", "+", "-", "@", "\t", "\r"):
        return f"'{text}"
    return text


def sales_csv(session: Session) -> str:
    sales = session.scalars(
        select(Sale)
        .options(joinedload(Sale.customer), selectinload(Sale.items).joinedload(SaleItem.product))
        .order_by(Sale.created_at, Sale.id)
    ).all()

    buffer = io.StringIO()
    writer = csv.writer(buffer, lineterminator="\n")
    writer.writerow(CSV_HEADER)
    for sale in sales:
        items = "; ".join(f"{item.product_name} x{item.quantity}" for item in sale.items)
        writer.writerow(
            [
                sale.id,
                sale.created_at.isoformat(),
                _safe_csv_cell(sale.customer_name or ""),
                f"{sale.total:.2f}",
                f"{sale.paid_amount:.2f}",
                f"{sale.balance_due:.2f}",
                _safe_csv_cell(items),
            ]
        )

    # BOM keeps Excel happy with UTF-8 names.
    return "\ufeff" + buffer.getvalue()
