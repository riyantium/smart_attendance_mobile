"""Add academic entities without associating legacy attendance."""
from alembic import op
from app.academics import metadata

revision = "0004_academic"
down_revision = "0003_real_authentication"
branch_labels = None
depends_on = None

def upgrade():
    bind = op.get_bind()
    for table in metadata.sorted_tables:
        if table.name.startswith("academic_"):
            table.create(bind, checkfirst=True)

def downgrade():
    raise RuntimeError("Academic downgrade requires a reviewed backup and recovery plan.")
