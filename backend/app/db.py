from collections.abc import Generator

from sqlalchemy import create_engine
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from .config import Settings


class Base(DeclarativeBase):
    pass


def create_session_factory(settings: Settings):
    connect_args = {"check_same_thread": False} if settings.database_url.startswith("sqlite") else {}
    engine = create_engine(settings.database_url, connect_args=connect_args, pool_pre_ping=True)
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
