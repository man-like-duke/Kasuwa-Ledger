"""Domain exceptions and their HTTP representation."""

from __future__ import annotations


class AppError(Exception):
    """Base class for expected, user-facing failures."""

    status_code = 400
    code = "bad_request"

    def __init__(self, message: str) -> None:
        super().__init__(message)
        self.message = message


class NotFoundError(AppError):
    status_code = 404
    code = "not_found"


class ConflictError(AppError):
    status_code = 409
    code = "conflict"


class BusinessRuleError(AppError):
    status_code = 422
    code = "business_rule"


class InsufficientStockError(BusinessRuleError):
    code = "insufficient_stock"

    def __init__(self, product: str, requested: int, available: int) -> None:
        super().__init__(
            f"Not enough stock for {product}: requested {requested}, available {available}"
        )
        self.product = product
        self.requested = requested
        self.available = available


class OverpaymentError(BusinessRuleError):
    code = "overpayment"

    def __init__(self, amount: str, outstanding: str) -> None:
        super().__init__(f"Payment of {amount} exceeds outstanding balance of {outstanding}")
