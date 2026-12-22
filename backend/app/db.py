from collections.abc import Generator
from datetime import datetime, timezone

from sqlalchemy import DateTime, create_engine, event
from sqlalchemy.pool import NullPool
from sqlalchemy.types import TypeDecorator
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from .config import Settings


class Base(DeclarativeBase):
    pass


class UTCDateTime(TypeDecorator):
    """Use naive UTC in application code on both SQLite and PostgreSQL."""
    impl = DateTime
    cache_ok = True

    def __init__(self, timezone=True):
        super().__init__(timezone=timezone)

    def process_bind_param(self, value, dialect):
        if value is None:
            return None
        value = value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)
        return value.replace(tzinfo=None) if dialect.name == "sqlite" else value

    def process_result_value(self, value, dialect):
        if value is None:
            return None
        return value.astimezone(timezone.utc).replace(tzinfo=None) if value.tzinfo else value


def engine_options(url: str) -> dict:
    if url.startswith("sqlite"):
        return {"connect_args": {"check_same_thread": False}, "pool_pre_ping": True, "hide_parameters": True}
    # Supabase transaction poolers do not support prepared statements.
    return {
        "connect_args": {"prepare_threshold": None},
        "pool_pre_ping": True, "pool_size": 3, "max_overflow": 2,
        "pool_recycle": 300, "hide_parameters": True,
    }


def create_session_factory(settings: Settings):
    engine = create_engine(settings.sqlalchemy_url, **engine_options(settings.sqlalchemy_url))
    if engine.dialect.name == "sqlite":
        @event.listens_for(engine, "connect")
        def enable_foreign_keys(connection, _):
            connection.execute("PRAGMA foreign_keys=ON")
    return engine, sessionmaker(bind=engine, autoflush=False, autocommit=False, expire_on_commit=False)


def create_database(settings: Settings, create_tables: bool = True):
    if settings.database_path is not None:
        settings.database_path.parent.mkdir(parents=True, exist_ok=True)
    engine, factory = create_session_factory(settings)
    if create_tables:
        Base.metadata.create_all(bind=engine)
    return engine, factory


def get_db() -> Generator[Session, None, None]:
    raise RuntimeError("get_db must be replaced by the application session dependency")
