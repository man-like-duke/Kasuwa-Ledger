from __future__ import annotations

from decimal import Decimal


def to_decimal(value: object) -> Decimal:
    """Normalise JSON money values, which may be strings or numbers."""
    return Decimal(str(value))
