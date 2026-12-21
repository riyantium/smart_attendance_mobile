"""Add password authentication, refresh tokens and login throttling.

The users table already contains production data from the prototype. New
columns are added as nullable, existing rows are backfilled from their stable
IDs, and SQLite uses a batch rebuild for the final NOT NULL constraints.
"""
from datetime import datetime, timezone

from alembic import op
import sqlalchemy as sa
from sqlalchemy import inspect


revision = "0003_real_authentication"
down_revision = "0002_secure_gatt"
branch_labels = None
depends_on = None


def _tables(connection) -> set[str]:
    return set(inspect(connection).get_table_names())


def _columns(connection, table_name: str) -> set[str]:
    return {column["name"] for column in inspect(connection).get_columns(table_name)}


def _add_missing_columns(connection, table_name: str, columns: dict[str, sa.Column]) -> None:
    existing = _columns(connection, table_name)
    for name, column in columns.items():
        if name not in existing:
            op.add_column(table_name, column)
            existing.add(name)


USER_COLUMNS = {
    "username": sa.Column("username", sa.String(length=100), nullable=True),
    "email": sa.Column("email", sa.String(length=320), nullable=True),
    "password_hash": sa.Column("password_hash", sa.String(length=255), nullable=True),
    "created_at": sa.Column("created_at", sa.DateTime(timezone=True), nullable=True),
    "updated_at": sa.Column("updated_at", sa.DateTime(timezone=True), nullable=True),
    "failed_login_attempts": sa.Column("failed_login_attempts", sa.Integer(), nullable=True),
    "locked_until": sa.Column("locked_until", sa.DateTime(timezone=True), nullable=True),
}


def _make_user_required_fields(connection) -> None:
    columns = {column["name"]: column for column in inspect(connection).get_columns("users")}
    required = {
        "username": sa.String(length=100),
        "created_at": sa.DateTime(timezone=True),
        "updated_at": sa.DateTime(timezone=True),
        "failed_login_attempts": sa.Integer(),
    }
    if connection.dialect.name == "sqlite":
        with op.batch_alter_table("users", recreate="always") as batch:
            for name, column_type in required.items():
                if columns[name]["nullable"]:
                    batch.alter_column(name, existing_type=column_type, nullable=False)
    else:
        for name, column_type in required.items():
            if columns[name]["nullable"]:
                op.alter_column("users", name, existing_type=column_type, nullable=False)


def _create_table_if_missing(connection, name: str, *elements) -> None:
    if name not in _tables(connection):
        op.create_table(name, *elements)


def _create_index_if_missing(connection, name: str, table: str, columns: list[str], unique: bool = False) -> None:
    if name not in {index["name"] for index in inspect(connection).get_indexes(table)}:
        op.create_index(name, table, columns, unique=unique)


def upgrade() -> None:
    connection = op.get_bind()
    _add_missing_columns(connection, "users", USER_COLUMNS)
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    op.execute(
        sa.text(
            "UPDATE users SET username = COALESCE(username, id), "
            "created_at = COALESCE(created_at, :now), "
            "updated_at = COALESCE(updated_at, :now), "
            "failed_login_attempts = COALESCE(failed_login_attempts, 0)"
        ).bindparams(now=now)
    )
    _make_user_required_fields(connection)
    connection = op.get_bind()
    _create_index_if_missing(connection, "ix_users_username", "users", ["username"], unique=True)
    _create_index_if_missing(connection, "ix_users_email", "users", ["email"], unique=True)

    _create_table_if_missing(
        connection,
        "refresh_tokens",
        sa.Column("id", sa.String(length=100), primary_key=True),
        sa.Column("user_id", sa.String(length=100), sa.ForeignKey("users.id"), nullable=False),
        sa.Column("token_hash", sa.String(length=128), nullable=False, unique=True),
        sa.Column("family_id", sa.String(length=100), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("last_used_at", sa.DateTime(timezone=True)),
        sa.Column("revoked_at", sa.DateTime(timezone=True)),
        sa.Column("replaced_by_id", sa.String(length=100)),
    )
    _create_table_if_missing(
        connection,
        "revoked_access_tokens",
        sa.Column("jti", sa.String(length=100), primary_key=True),
        sa.Column("user_id", sa.String(length=100), sa.ForeignKey("users.id"), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("revoked_at", sa.DateTime(timezone=True), nullable=False),
    )
    _create_table_if_missing(
        connection,
        "login_attempts",
        sa.Column("id", sa.Integer(), primary_key=True, autoincrement=True),
        sa.Column("identifier", sa.String(length=320), nullable=False),
        sa.Column("ip_address", sa.String(length=64), nullable=False),
        sa.Column("failed_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("window_started_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("blocked_until", sa.DateTime(timezone=True)),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.UniqueConstraint("identifier", "ip_address", name="uq_login_attempt_identifier_ip"),
    )
    connection = op.get_bind()
    for name, table, columns in (
        ("ix_refresh_tokens_user_id", "refresh_tokens", ["user_id"]),
        ("ix_refresh_tokens_family_id", "refresh_tokens", ["family_id"]),
        ("ix_revoked_access_tokens_user_id", "revoked_access_tokens", ["user_id"]),
    ):
        _create_index_if_missing(connection, name, table, columns)


def downgrade() -> None:
    connection = op.get_bind()
    for table in ("login_attempts", "revoked_access_tokens", "refresh_tokens"):
        if table in _tables(connection):
            op.drop_table(table)
    for name in ("ix_users_email", "ix_users_username"):
        if name in {index["name"] for index in inspect(connection).get_indexes("users")}:
            op.drop_index(name, table_name="users")
    if connection.dialect.name == "sqlite":
        with op.batch_alter_table("users", recreate="always") as batch:
            for name in USER_COLUMNS:
                batch.drop_column(name)
    else:
        for name in USER_COLUMNS:
            op.drop_column("users", name)

