"""Per-application Prometheus metrics.

A dedicated registry keeps application instances independent (tests create many) and avoids
duplicate timeseries registration against the global default registry.
"""

from __future__ import annotations

from prometheus_client import (
    CollectorRegistry,
    Counter,
    Histogram,
    PlatformCollector,
    ProcessCollector,
)

LATENCY_BUCKETS = (
    0.005,
    0.01,
    0.025,
    0.05,
    0.1,
    0.25,
    0.5,
    1.0,
    2.5,
    5.0,
    10.0,
)


class AppMetrics:
    def __init__(self) -> None:
        self.registry = CollectorRegistry(auto_describe=True)
        ProcessCollector(registry=self.registry)
        PlatformCollector(registry=self.registry)

        self.requests_total = Counter(
            "http_requests_total",
            "Total HTTP requests handled.",
            labelnames=("method", "path", "status"),
            registry=self.registry,
        )
        self.request_duration_seconds = Histogram(
            "http_request_duration_seconds",
            "HTTP request latency in seconds.",
            labelnames=("method", "path"),
            buckets=LATENCY_BUCKETS,
            registry=self.registry,
        )
        self.errors_total = Counter(
            "http_errors_total",
            "HTTP responses grouped by status class.",
            labelnames=("status_class",),
            registry=self.registry,
        )

    def observe(
        self,
        *,
        method: str,
        path: str,
        status: int,
        duration_seconds: float,
    ) -> None:
        self.requests_total.labels(method=method, path=path, status=str(status)).inc()
        self.request_duration_seconds.labels(method=method, path=path).observe(duration_seconds)
        if status >= 400:
            self.errors_total.labels(status_class=f"{status // 100}xx").inc()
