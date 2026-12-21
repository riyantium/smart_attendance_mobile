from pathlib import Path
from functools import lru_cache

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


BACKEND_DIR = Path(__file__).resolve().parents[1]


class Settings(BaseSettings):
    app_env: str = Field(default="development", alias="APP_ENV")
    database_url: str = Field(default="sqlite:///./backend/data/attendance.db", alias="DATABASE_URL")
    secret_key: str = Field(default="development-only-change-this-secret", alias="SECRET_KEY")
    qr_ttl_seconds: int = Field(default=30, alias="QR_TTL_SECONDS")
    session_ttl_seconds: int = Field(default=3600, alias="SESSION_TTL_SECONDS")
    fallback_ttl_seconds: int = Field(default=300, alias="FALLBACK_TTL_SECONDS")
    ble_verification_mode: str = Field(default="prototype", alias="BLE_VERIFICATION_MODE")
    cors_origins: str = Field(default="", alias="CORS_ORIGINS")
    auto_create_db: bool = Field(default=True, alias="AUTO_CREATE_DB")
    allow_demo_login: bool = Field(default=False, alias="ALLOW_DEMO_LOGIN")
    access_token_ttl_seconds: int = Field(default=600, alias="ACCESS_TOKEN_TTL_SECONDS")
    refresh_token_ttl_seconds: int = Field(default=2592000, alias="REFRESH_TOKEN_TTL_SECONDS")
    login_rate_limit_attempts: int = Field(default=5, alias="LOGIN_RATE_LIMIT_ATTEMPTS")
    login_rate_limit_window_seconds: int = Field(default=300, alias="LOGIN_RATE_LIMIT_WINDOW_SECONDS")
    login_rate_limit_block_seconds: int = Field(default=60, alias="LOGIN_RATE_LIMIT_BLOCK_SECONDS")

    # Resolve the backend .env beside this module so starting from the
    # repository root and starting from backend/ load the same configuration.
    model_config = SettingsConfigDict(
        env_file=BACKEND_DIR / ".env", extra="ignore", populate_by_name=True
    )

    @property
    def cors_origin_list(self) -> list[str]:
        return [origin.strip() for origin in self.cors_origins.split(",") if origin.strip()]

    @property
    def database_path(self) -> Path | None:
        if not self.database_url.startswith("sqlite:///"):
            return None
        return Path(self.database_url.removeprefix("sqlite:///"))

    def validate_runtime(self) -> None:
        if self.app_env.lower() in {"production", "prod"} and self.secret_key.startswith("development-only"):
            raise RuntimeError("SECRET_KEY must be configured outside development.")
        if self.app_env.lower() in {"production", "prod"} and self.allow_demo_login:
            raise RuntimeError("ALLOW_DEMO_LOGIN must be false in production.")
        if self.ble_verification_mode not in {"prototype", "secure_gatt"}:
            raise RuntimeError("BLE_VERIFICATION_MODE must be prototype or secure_gatt.")


@lru_cache
def get_settings() -> Settings:
    settings = Settings()
    settings.validate_runtime()
    return settings

