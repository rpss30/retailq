"""Check that retailq_reader can read the mart tables and do nothing else.

These use a normal connection, not a read-only transaction, so a refusal comes
from the role's own permissions. Run after scripts/build_database.sh.
"""

import os

import psycopg
import pytest

DATABASE = os.environ.get("RETAILQ_DB", "retailq")

MART_TABLES = [
    "mart.fact_sales",
    "mart.dim_date",
    "mart.dim_product",
    "mart.dim_customer",
    "mart.dim_country",
]

# WHERE false means these change nothing even if the role is set up wrongly.
FORBIDDEN = [
    "INSERT INTO mart.dim_country (country_name, market) SELECT 'Test', 'International' WHERE false",
    "UPDATE mart.dim_country SET market = 'International' WHERE false",
    "DELETE FROM mart.dim_country WHERE false",
    "CREATE TABLE mart.test_table (id integer)",
    "SELECT 1 FROM staging.transactions LIMIT 1",
]


@pytest.fixture
def connection():
    conn = psycopg.connect(dbname=DATABASE, user="retailq_reader")
    yield conn
    conn.rollback()
    conn.close()


@pytest.mark.parametrize("table", MART_TABLES)
def test_can_read_mart_tables(connection, table):
    row = connection.execute(f"SELECT 1 FROM {table} LIMIT 1").fetchone()
    assert row == (1,)


@pytest.mark.parametrize("sql", FORBIDDEN)
def test_everything_else_is_refused(connection, sql):
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        connection.execute(sql)
