"""Application configuration sourced from environment variables."""

from __future__ import annotations

from functools import lru_cache

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Runtime configuration.

    Every field can be overridden by an environment variable of the same name
    (case-insensitive), for example ``DATABASE_URL`` or ``BREAK_RELEASE``.
    """

    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    app_name: str = "kasuwa-ledger"
    environment: str = Field(default="development", description="development, test or production")
    database_url: str = Field(
        default="sqlite+pysqlite:///./kasuwa.db",
        description="SQLAlchemy URL. Production uses PostgreSQL via postgresql+psycopg://",
    )
    db_echo: bool = False
    log_level: str = "INFO"
    break_release: bool = Field(
        default=False,
        description="Demo flag: when true /ready returns 500 to trigger automatic rollback.",
    )


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return Settings()
