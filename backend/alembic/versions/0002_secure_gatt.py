"""secure GATT key and challenge binding

Revision ID: 0002_secure_gatt
Revises: 0001_initial
"""
from alembic import op
import sqlalchemy as sa

revision = "0002_secure_gatt"
down_revision = "0001_initial"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("attendance_sessions", sa.Column("faculty_public_key", sa.String(length=200), nullable=True))
    op.add_column("attendance_sessions", sa.Column("gatt_key_registered_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("proximity_challenges", sa.Column("nonce", sa.String(length=128), nullable=True))
    op.add_column("proximity_challenges", sa.Column("qr_token_digest", sa.String(length=128), nullable=True))
    op.add_column("proximity_challenges", sa.Column("protocol_version", sa.Integer(), nullable=True))
    op.execute("UPDATE proximity_challenges SET nonce = challenge_digest, qr_token_digest = challenge_digest, protocol_version = 1")
    op.alter_column("proximity_challenges", "nonce", nullable=False)
    op.alter_column("proximity_challenges", "qr_token_digest", nullable=False)
    op.alter_column("proximity_challenges", "protocol_version", nullable=False)


def downgrade() -> None:
    op.drop_column("proximity_challenges", "protocol_version")
    op.drop_column("proximity_challenges", "qr_token_digest")
    op.drop_column("proximity_challenges", "nonce")
    op.drop_column("attendance_sessions", "gatt_key_registered_at")
    op.drop_column("attendance_sessions", "faculty_public_key")
