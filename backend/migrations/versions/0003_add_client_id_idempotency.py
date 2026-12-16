"""Add client_id idempotency columns to sticky_notes and calendar_events

Revision ID: 0003_add_client_id_idempotency
Revises: 0002_add_monthly_covers
Create Date: 2026-12-16 07:15:00.000000

"""
from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision = '0003_add_client_id_idempotency'
down_revision = '0002_add_monthly_covers'
branch_labels = None
depends_on = None


def upgrade():
    with op.batch_alter_table('sticky_notes', schema=None) as batch_op:
        batch_op.add_column(sa.Column('client_id', sa.String(length=64), nullable=True))
        batch_op.create_unique_constraint('uq_sticky_note_user_client_id', ['user_id', 'client_id'])

    with op.batch_alter_table('calendar_events', schema=None) as batch_op:
        batch_op.add_column(sa.Column('client_id', sa.String(length=64), nullable=True))
        batch_op.create_unique_constraint('uq_calendar_event_user_client_id', ['user_id', 'client_id'])


def downgrade():
    with op.batch_alter_table('calendar_events', schema=None) as batch_op:
        batch_op.drop_constraint('uq_calendar_event_user_client_id', type_='unique')
        batch_op.drop_column('client_id')

    with op.batch_alter_table('sticky_notes', schema=None) as batch_op:
        batch_op.drop_constraint('uq_sticky_note_user_client_id', type_='unique')
        batch_op.drop_column('client_id')
