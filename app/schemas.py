"""Pydantic request and response models."""

from __future__ import annotations

from datetime import date, datetime
from decimal import Decimal
from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, field_validator

Money = Annotated[Decimal, Field(ge=0, max_digits=12, decimal_places=2)]
NonEmptyText = Annotated[str, Field(min_length=1, max_length=120)]


class OrmModel(BaseModel):
    model_config = ConfigDict(from_attributes=True)


# --------------------------------------------------------------------------- products


class ProductCreate(BaseModel):
    name: NonEmptyText
    sku: Annotated[str, Field(min_length=1, max_length=64)]
    unit_price: Money
    stock_qty: Annotated[int, Field(ge=0)] = 0

    @field_validator("sku")
    @classmethod
    def _normalise_sku(cls, value: str) -> str:
        return value.strip().upper()

    @field_validator("name")
    @classmethod
    def _strip_name(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("name must not be blank")
        return cleaned


class ProductUpdate(BaseModel):
    name: NonEmptyText | None = None
    unit_price: Money | None = None
    stock_qty: Annotated[int, Field(ge=0)] | None = None


class ProductRead(OrmModel):
    id: int
    name: str
    sku: str
    unit_price: Money
    stock_qty: int
    created_at: datetime
    updated_at: datetime


# -------------------------------------------------------------------------- customers


class CustomerCreate(BaseModel):
    name: NonEmptyText
    phone: Annotated[str | None, Field(max_length=32)] = None

    @field_validator("name")
    @classmethod
    def _strip_name(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("name must not be blank")
        return cleaned

    @field_validator("phone")
    @classmethod
    def _strip_phone(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = value.strip()
        return cleaned or None


class CustomerUpdate(BaseModel):
    name: NonEmptyText | None = None
    phone: Annotated[str | None, Field(max_length=32)] = None


class CustomerRead(OrmModel):
    id: int
    name: str
    phone: str | None
    created_at: datetime


# ------------------------------------------------------------------------------ sales


class SaleItemCreate(BaseModel):
    product_id: int
    quantity: Annotated[int, Field(gt=0)]


class SaleCreate(BaseModel):
    customer_id: int | None = None
    paid_amount: Annotated[Decimal, Field(ge=0, max_digits=12, decimal_places=2)] = Decimal("0.00")
    items: Annotated[list[SaleItemCreate], Field(min_length=1)]


class SaleItemRead(OrmModel):
    id: int
    product_id: int
    product_name: str
    quantity: int
    unit_price: Money
    line_total: Money


class SaleRead(OrmModel):
    id: int
    customer_id: int | None
    customer_name: str | None
    total: Money
    paid_amount: Money
    balance_due: Money
    created_at: datetime
    items: list[SaleItemRead]


# ------------------------------------------------------------------------------ debts


class DebtPaymentCreate(BaseModel):
    customer_id: int
    amount: Annotated[Decimal, Field(gt=0, max_digits=12, decimal_places=2)]


class DebtPaymentRead(OrmModel):
    id: int
    customer_id: int
    amount: Money
    created_at: datetime


class CustomerBalanceRead(BaseModel):
    customer_id: int
    customer_name: str
    total_unpaid: Money
    total_payments: Money
    balance: Money
    updated_at: datetime


# ---------------------------------------------------------------------------- reports


class DailyReportRead(BaseModel):
    date: date
    sales_count: int
    items_sold: int
    revenue: Money
    cash_collected: Money
    outstanding_debt: Money


class DebtorRead(BaseModel):
    customer_id: int
    customer_name: str
    phone: str | None
    balance: Money
    updated_at: datetime


__all__ = [
    "CustomerBalanceRead",
    "CustomerCreate",
    "CustomerRead",
    "CustomerUpdate",
    "DailyReportRead",
    "DebtPaymentCreate",
    "DebtPaymentRead",
    "DebtorRead",
    "ProductCreate",
    "ProductRead",
    "ProductUpdate",
    "SaleCreate",
    "SaleItemCreate",
    "SaleItemRead",
    "SaleRead",
]
