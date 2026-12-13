"""Insert sample products and customers. Idempotent: existing SKUs/phones are skipped."""

from __future__ import annotations

import logging
from decimal import Decimal

from sqlalchemy import select

from app.config import Settings
from app.db import build_engine, build_session_factory
from app.logging import configure_logging
from app.models import Customer, Product

logger = logging.getLogger("app.seed")

PRODUCTS = (
    {"name": "Bag of rice (50kg)", "sku": "RICE-50", "unit_price": "62000.00", "stock_qty": 12},
    {"name": "Vegetable oil (5L)", "sku": "OIL-5L", "unit_price": "9500.00", "stock_qty": 24},
    {
        "name": "Tomato paste (carton)",
        "sku": "TOMATO-CTN",
        "unit_price": "18000.00",
        "stock_qty": 8,
    },
    {"name": "Indomie (carton)", "sku": "INDOMIE-CTN", "unit_price": "7800.00", "stock_qty": 30},
    {"name": "Detergent (1kg)", "sku": "DETERGENT-1KG", "unit_price": "2200.00", "stock_qty": 40},
)

CUSTOMERS = (
    {"name": "Mama Ngozi", "phone": "08030000001"},
    {"name": "Alhaji Musa", "phone": "08030000002"},
    {"name": "Blessing Okoro", "phone": None},
)


def main() -> None:
    settings = Settings()
    configure_logging(settings.log_level)

    engine = build_engine(settings)
    session_factory = build_session_factory(engine)

    created_products = 0
    created_customers = 0

    with session_factory() as session:
        for item in PRODUCTS:
            exists = session.scalar(select(Product.id).where(Product.sku == item["sku"]))
            if exists is not None:
                continue
            session.add(
                Product(
                    name=item["name"],
                    sku=item["sku"],
                    unit_price=Decimal(item["unit_price"]),
                    stock_qty=item["stock_qty"],
                )
            )
            created_products += 1

        for item in CUSTOMERS:
            exists = session.scalar(select(Customer.id).where(Customer.name == item["name"]))
            if exists is not None:
                continue
            session.add(Customer(name=item["name"], phone=item["phone"]))
            created_customers += 1

        session.commit()

    engine.dispose()
    logger.info(
        "seed complete",
        extra={
            "event": "seed.complete",
            "status": f"products={created_products} customers={created_customers}",
        },
    )


if __name__ == "__main__":
    main()
