"""Add secure GATT key and challenge binding.

This migration is deliberately rerunnable after an interrupted SQLite upgrade.
SQLite persists some ALTER TABLE ADD COLUMN operations even when a later
statement fails, so every addition is guarded by schema inspection.
"""
from alembic import op
import sqlalchemy as sa
from sqlalchemy import inspect

revision = "0002_secure_gatt"
down_revision = "0001_initial"
branch_labels = None
depends_on = None


SESSION_COLUMNS = {
    "faculty_public_key": sa.Column("faculty_public_key", sa.String(length=200), nullable=True),
    "gatt_key_registered_at": sa.Column(
        "gatt_key_registered_at", sa.DateTime(timezone=True), nullable=True
    ),
}
CHALLENGE_COLUMNS = {
    "nonce": sa.Column("nonce", sa.String(length=128), nullable=True),
    "qr_token_digest": sa.Column("qr_token_digest", sa.String(length=128), nullable=True),
    "protocol_version": sa.Column("protocol_version", sa.Integer(), nullable=True),
}


def _column_names(connection, table_name: str) -> set[str]:
    return {column["name"] for column in inspect(connection).get_columns(table_name)}


def _add_missing_columns(connection, table_name: str, columns: dict[str, sa.Column]) -> None:
    existing = _column_names(connection, table_name)
    for name, column in columns.items():
        if name not in existing:
            op.add_column(table_name, column)
            existing.add(name)


def _backfill_challenges() -> None:
    # Existing rows predate secure GATT fields. New rows receive independent
    # nonce and QR digests from the application.
    op.execute(
        sa.text(
            "UPDATE proximity_challenges "
            "SET nonce = COALESCE(nonce, challenge_digest), "
            "qr_token_digest = COALESCE(qr_token_digest, challenge_digest), "
            "protocol_version = COALESCE(protocol_version, 1)"
        )
    )


def _make_challenge_fields_required(connection) -> None:
    columns = {
        column["name"]: column
        for column in inspect(connection).get_columns("proximity_challenges")
    }
    required = ("nonce", "qr_token_digest", "protocol_version")
    if not any(columns[name]["nullable"] for name in required):
        return

    types = {
        "nonce": sa.String(length=128),
        "qr_token_digest": sa.String(length=128),
        "protocol_version": sa.Integer(),
    }
    if connection.dialect.name == "sqlite":
        # SQLite has no ALTER COLUMN. Batch mode rebuilds the table while
        # retaining its primary key, foreign keys and unique constraints.
        with op.batch_alter_table("proximity_challenges", recreate="always") as batch:
            for name in required:
                if columns[name]["nullable"]:
                    batch.alter_column(name, existing_type=types[name], nullable=False)
    else:
        for name in required:
            if columns[name]["nullable"]:
                op.alter_column("proximity_challenges", name, existing_type=types[name], nullable=False)


def upgrade() -> None:
    connection = op.get_bind()
    _add_missing_columns(connection, "attendance_sessions", SESSION_COLUMNS)
    _add_missing_columns(connection, "proximity_challenges", CHALLENGE_COLUMNS)
    _backfill_challenges()
    _make_challenge_fields_required(connection)


def downgrade() -> None:
    connection = op.get_bind()
    for table_name, columns in (
        ("proximity_challenges", CHALLENGE_COLUMNS),
        ("attendance_sessions", SESSION_COLUMNS),
    ):
        existing = _column_names(connection, table_name)
        if not any(name in existing for name in columns):
            continue
        if connection.dialect.name == "sqlite":
            with op.batch_alter_table(table_name, recreate="always") as batch:
                for name in columns:
                    if name in existing:
                        batch.drop_column(name)
        else:
            for name in columns:
                if name in existing:
                    op.drop_column(table_name, name)
