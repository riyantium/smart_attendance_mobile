from pathlib import Path
from functools import lru_cache

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


BACKEND_DIR = Path(__file__).resolve().parents[1]


class Settings(BaseSettings):
    app_env: str = Field(default="development", alias="APP_ENV")
    database_url: str = Field(default="sqlite:///./backend/data/attendance.db", alias="DATABASE_URL", repr=False)
    secret_key: str = Field(default="development-only-change-this-secret", alias="SECRET_KEY", repr=False)
    credentials_rotated: bool = Field(default=False, alias="CREDENTIALS_ROTATED")
    institution_timezone: str = Field(default="Asia/Kolkata", alias="INSTITUTION_TIMEZONE")
    attendance_threshold: float = Field(default=75, ge=1, le=100, alias="ATTENDANCE_THRESHOLD")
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
        raw = self.database_url.removeprefix("sqlite:///")
        if raw == ":memory:":
            return None
        path = Path(raw)
        return path if path.is_absolute() else (BACKEND_DIR.parent / path).resolve()

    @property
    def sqlalchemy_url(self) -> str:
        url = self.database_url
        if self.database_path is not None:
            return "sqlite:///" + self.database_path.as_posix()
        if url.startswith("postgres://"):
            url = "postgresql://" + url.removeprefix("postgres://")
        if url.startswith("postgresql://"):
            url = "postgresql+psycopg://" + url.removeprefix("postgresql://")
        return url

    @property
    def production(self) -> bool:
        return self.app_env.lower() in {"production", "prod"}

    def validate_runtime(self) -> None:
        if self.production and (len(self.secret_key) < 32 or self.secret_key.startswith("development-only")):
            raise RuntimeError("Production requires a strong SECRET_KEY of at least 32 characters.")
        if self.production and self.allow_demo_login:
            raise RuntimeError("ALLOW_DEMO_LOGIN must be false in production.")
        if self.production and (not self.sqlalchemy_url.startswith("postgresql+psycopg://") or self.auto_create_db or self.ble_verification_mode != "secure_gatt"):
            raise RuntimeError("Production requires PostgreSQL, migrations and secure_gatt.")
        if self.production and any(not origin.startswith("https://") for origin in self.cors_origin_list):
            raise RuntimeError("Production CORS origins must use HTTPS.")
        if self.production:
            from sqlalchemy.engine import make_url
            url = make_url(self.sqlalchemy_url)
            if url.query.get("sslmode") not in {"require", "verify-ca", "verify-full"}:
                raise RuntimeError("Production PostgreSQL requires sslmode=require or stronger.")
        if self.ble_verification_mode not in {"prototype", "secure_gatt"}:
            raise RuntimeError("BLE_VERIFICATION_MODE must be prototype or secure_gatt.")


@lru_cache
def get_settings() -> Settings:
    settings = Settings()
    settings.validate_runtime()
    return settings

