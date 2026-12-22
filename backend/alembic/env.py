from logging.config import fileConfig

from alembic import context
from sqlalchemy import create_engine, pool, text

from app.config import Settings
from app.db import Base
from app import models  # noqa: F401
from app import academics  # noqa: F401

config = context.config
if config.config_file_name is not None:
    fileConfig(config.config_file_name)
settings = Settings()
config.set_main_option("sqlalchemy.url", settings.sqlalchemy_url.replace("%", "%%"))
target_metadata = Base.metadata


def run_migrations_offline() -> None:
    context.configure(url=config.get_main_option("sqlalchemy.url"), target_metadata=target_metadata, literal_binds=True, dialect_opts={"paramstyle": "named"})
    with context.begin_transaction():
        context.run_migrations()


def run_migrations_online() -> None:
    args = {"prepare_threshold": None} if settings.sqlalchemy_url.startswith("postgresql") else {}
    connectable = create_engine(settings.sqlalchemy_url, poolclass=pool.NullPool, connect_args=args, hide_parameters=True)
    with connectable.connect() as connection:
        context.configure(connection=connection, target_metadata=target_metadata)
        with context.begin_transaction():
            if connection.dialect.name == "postgresql":
                connection.execute(text("SELECT pg_advisory_xact_lock(648203915)"))
            context.run_migrations()


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
