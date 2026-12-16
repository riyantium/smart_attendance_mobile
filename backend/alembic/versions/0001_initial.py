"""Initial independent attendance schema."""
from alembic import op
import sqlalchemy as sa

revision = "0001_initial"
down_revision = None
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table("users", sa.Column("id", sa.String(100), primary_key=True), sa.Column("name", sa.String(200), nullable=False), sa.Column("role", sa.String(20), nullable=False), sa.Column("active", sa.Boolean(), nullable=False, server_default=sa.true()))
    op.create_table("attendance_sessions", sa.Column("id", sa.String(100), primary_key=True), sa.Column("subject", sa.String(100), nullable=False), sa.Column("faculty_id", sa.String(100), sa.ForeignKey("users.id"), nullable=False), sa.Column("nonce", sa.String(200), nullable=False), sa.Column("ble_id", sa.String(100), nullable=False, unique=True), sa.Column("opened_at", sa.DateTime(timezone=True), nullable=False), sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False), sa.Column("closed_at", sa.DateTime(timezone=True)))
    op.create_table("attendance_records", sa.Column("id", sa.Integer(), primary_key=True), sa.Column("session_id", sa.String(100), sa.ForeignKey("attendance_sessions.id"), nullable=False), sa.Column("student_id", sa.String(100), sa.ForeignKey("users.id"), nullable=False), sa.Column("method", sa.String(50), nullable=False), sa.Column("marked_at", sa.DateTime(timezone=True), nullable=False), sa.UniqueConstraint("session_id", "student_id", name="uq_attendance_session_student"))
    op.create_table("fallback_codes", sa.Column("id", sa.String(100), primary_key=True), sa.Column("session_id", sa.String(100), sa.ForeignKey("attendance_sessions.id"), nullable=False), sa.Column("student_id", sa.String(100), sa.ForeignKey("users.id"), nullable=False), sa.Column("faculty_id", sa.String(100), sa.ForeignKey("users.id"), nullable=False), sa.Column("code_digest", sa.String(128), nullable=False), sa.Column("status", sa.String(30), nullable=False), sa.Column("attempts", sa.Integer(), nullable=False, server_default="0"), sa.Column("created_at", sa.DateTime(timezone=True), nullable=False), sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False))
    op.create_table("audit_logs", sa.Column("id", sa.Integer(), primary_key=True), sa.Column("actor_id", sa.String(100), nullable=False), sa.Column("action", sa.String(100), nullable=False), sa.Column("target", sa.String(100), nullable=False), sa.Column("result", sa.String(100), nullable=False), sa.Column("created_at", sa.DateTime(timezone=True), nullable=False))
    op.create_table("proximity_challenges", sa.Column("id", sa.String(100), primary_key=True), sa.Column("session_id", sa.String(100), sa.ForeignKey("attendance_sessions.id"), nullable=False), sa.Column("student_id", sa.String(100), sa.ForeignKey("users.id"), nullable=False), sa.Column("challenge_digest", sa.String(128), nullable=False), sa.Column("issued_at", sa.DateTime(timezone=True), nullable=False), sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False), sa.Column("used_at", sa.DateTime(timezone=True)))


def downgrade() -> None:
    op.drop_table("proximity_challenges")
    op.drop_table("audit_logs")
    op.drop_table("fallback_codes")
    op.drop_table("attendance_records")
    op.drop_table("attendance_sessions")
    op.drop_table("users")
