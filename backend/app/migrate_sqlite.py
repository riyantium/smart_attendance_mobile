"""Copy a consistent SQLite snapshot into an empty, migrated PostgreSQL database.

Connection credentials are read only from IMPORT_DATABASE_URL. No source writes.
"""
import argparse
import os
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path

from sqlalchemy import create_engine, func, inspect, select, text

from .config import Settings
from .db import Base, engine_options
from . import models  # noqa: F401

COPY_TABLES = ("users", "attendance_sessions", "attendance_records", "fallback_codes", "audit_logs")
EPHEMERAL = {"refresh_tokens", "revoked_access_tokens", "proximity_challenges", "login_attempts"}


def source_engine(path: Path):
    path = path.resolve(strict=True)
    uri = path.as_uri() + "?mode=ro"
    return create_engine("sqlite://", creator=lambda: sqlite3.connect(uri, uri=True), hide_parameters=True)


def backup_database(source: Path, backup: Path) -> None:
    # Exclusive creation avoids overwriting any existing backup.
    backup.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(backup, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.close(fd)
    with sqlite3.connect(source.resolve(strict=True).as_uri() + "?mode=ro", uri=True) as src:
        with sqlite3.connect(backup) as dst:
            src.backup(dst)


def validate_source(conn) -> None:
    if conn.exec_driver_sql("PRAGMA integrity_check").scalar_one() != "ok":
        raise ValueError("Source integrity check failed")
    if conn.exec_driver_sql("PRAGMA foreign_key_check").first():
        raise ValueError("Source foreign key check failed")
    if conn.exec_driver_sql("SELECT version_num FROM alembic_version").scalar_one() not in {"0003_real_authentication", "0004_academic"}:
        raise ValueError("Upgrade the source to the current Alembic revision first")


def transfer(source, target, dry_run=False) -> dict[str, int]:
    """Run inside one target transaction. Caller commits only on success."""
    validate_source(source)
    if target.dialect.name == "postgresql":
        target.execute(text("SELECT pg_advisory_xact_lock(648203916)"))
    if target.exec_driver_sql("SELECT version_num FROM alembic_version").scalar_one() not in {"0003_real_authentication", "0004_academic"}:
        raise ValueError("Target must be at the current Alembic revision")
    if target.exec_driver_sql("SELECT version_num FROM alembic_version").scalar_one() != source.exec_driver_sql(
            "SELECT version_num FROM alembic_version").scalar_one():
        raise ValueError("Source and target revisions must match")
    for table in Base.metadata.tables.values():
        if table.name.startswith("academic_") and table.name in inspect(target).get_table_names():
            if target.scalar(select(func.count()).select_from(table)):
                raise ValueError("Target contains academic data")
            if table.name in inspect(source).get_table_names() and source.scalar(select(func.count()).select_from(table)):
                raise ValueError("Academic data import requires a separate reviewed migration")
    expected = set(COPY_TABLES) | EPHEMERAL
    inspector = inspect(target)
    if not expected.issubset(set(inspector.get_table_names())):
        raise ValueError("Target schema is incomplete")
    for name in expected:
        table = Base.metadata.tables[name]
        actual = {(tuple(f["constrained_columns"]), f["referred_table"], tuple(f["referred_columns"]))
                  for f in inspector.get_foreign_keys(name)}
        required = {((fk.parent.name,), fk.column.table.name, (fk.column.name,)) for fk in table.foreign_keys}
        if not required.issubset(actual):
            raise ValueError("Target foreign key constraints are incomplete")
    unique = {tuple(c["column_names"]) for c in inspector.get_unique_constraints("attendance_records")}
    if ("session_id", "student_id") not in unique:
        raise ValueError("Target attendance uniqueness constraint is missing")
    for name in expected:
        table = Base.metadata.tables[name]
        if target.scalar(select(func.count()).select_from(table)):
            raise ValueError("Target contains application data; import refused")
    counts = {}
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    for name in COPY_TABLES:
        table = Base.metadata.tables[name]
        rows = [dict(row) for row in source.execute(select(table)).mappings()]
        counts[name] = len(rows)
        for row in rows:
            if name == "attendance_sessions" and row["closed_at"] is None:
                row["closed_at"] = min(row["expires_at"], now)
                row["faculty_public_key"] = None
                row["gatt_key_registered_at"] = None
            if name == "fallback_codes" and row["status"] in {"ACTIVE", "PENDING_INSPECTION"}:
                row["status"] = "CANCELLED"
        if rows and not dry_run:
            target.execute(table.insert(), rows)
    if not dry_run:
        for name, count in counts.items():
            table = Base.metadata.tables[name]
            if target.scalar(select(func.count()).select_from(table)) != count:
                raise ValueError("Imported row count differs")
            for fk in table.foreign_keys:
                parent = fk.column.table
                missing = select(func.count()).select_from(
                    table.outerjoin(parent, fk.parent == fk.column)
                ).where(fk.parent.is_not(None), fk.column.is_(None))
                if target.scalar(missing):
                    raise ValueError("Imported foreign key violation")
        if target.dialect.name == "postgresql":
            for name in ("attendance_records", "audit_logs"):
                table = Base.metadata.tables[name]
                maximum = target.scalar(select(func.max(table.c.id)))
                target.execute(text(
                    "SELECT setval(pg_get_serial_sequence(:name, 'id'), :value, :called)"
                ), {"name": name, "value": maximum or 1, "called": maximum is not None})
        elif target.exec_driver_sql("PRAGMA foreign_key_check").first():
            raise ValueError("Imported foreign key check failed")
    return counts


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--backup", type=Path, help="New backup path, required for import")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    url = os.environ.get("IMPORT_DATABASE_URL")
    if not url or (not args.dry_run and not args.backup):
        parser.error("Set IMPORT_DATABASE_URL and supply --backup for an import")
    try:
        settings = Settings(DATABASE_URL=url)
        if not settings.sqlalchemy_url.startswith("postgresql+psycopg://"):
            raise ValueError("Target must be PostgreSQL")
        if not args.dry_run:
            backup_database(args.source, args.backup)
        src = source_engine(args.backup if not args.dry_run else args.source)
        dst = create_engine(settings.sqlalchemy_url, **engine_options(settings.sqlalchemy_url))
        try:
            with src.connect() as source, dst.begin() as target:
                counts = transfer(source, target, args.dry_run)
        finally:
            src.dispose()
            dst.dispose()
        print(("Dry run" if args.dry_run else "Import complete") + ": " + str(counts))
        return 0
    except Exception as error:
        # Driver exceptions can contain connection credentials and row values.
        print(f"Migration refused or failed ({type(error).__name__}). Check paths, schema and target state.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
