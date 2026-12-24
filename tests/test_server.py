"""Check the MCP tools by calling them as ordinary functions."""

import pytest
from mcp.server.mcpserver.exceptions import ToolError

from server import describe_table, list_tables


def test_list_tables_returns_the_five_mart_tables():
    assert list_tables() == [
        "mart.dim_country",
        "mart.dim_customer",
        "mart.dim_date",
        "mart.dim_product",
        "mart.fact_sales",
    ]


def test_describe_table_returns_columns_and_types_in_order():
    assert describe_table("mart.dim_country") == [
        {"column": "country_key", "type": "smallint"},
        {"column": "country_name", "type": "text"},
        {"column": "market", "type": "text"},
    ]


@pytest.mark.parametrize(
    "name", ["mart.sales", "fact_sales", "staging.transactions", "x' OR '1'='1"]
)
def test_unknown_table_error_lists_valid_names(name):
    with pytest.raises(ToolError, match="mart.fact_sales"):
        describe_table(name)


def test_unreachable_database_gives_a_clear_error(monkeypatch):
    monkeypatch.setenv("PGPORT", "1")  # nothing listens here
    with pytest.raises(ToolError, match="unavailable"):
        list_tables()
