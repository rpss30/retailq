"""Check run_query and each of its guardrails, without an LLM."""

import pytest
from mcp.server.mcpserver.exceptions import ToolError

import server
from server import run_query


def setting(name):
    """Read a Postgres setting as a query sent through run_query sees it."""
    return run_query(f"SELECT current_setting('{name}')")["rows"][0][0]


def test_select_returns_columns_and_rows():
    result = run_query(
        "SELECT country_name, market FROM mart.dim_country "
        "WHERE country_name = 'Germany'"
    )
    assert result["columns"] == ["country_name", "market"]
    assert [list(row) for row in result["rows"]] == [["Germany", "International"]]
    assert result["returned_row_count"] == 1
    assert result["truncated"] is False


@pytest.mark.parametrize(
    "sql",
    [
        "WITH a AS (SELECT 1 AS n) SELECT n FROM a",
        "SELECT 1 UNION SELECT 1",
        "SELECT 1;",
        "SELECT 1; -- a comment",
        "SELECT 1 WHERE 'delete' LIKE 'd%'",
    ],
)
def test_other_valid_queries_are_allowed(sql):
    assert run_query(sql)["rows"][0][0] == 1


# --- SQL check ---


@pytest.mark.parametrize(
    "sql, message",
    [
        ("DELETE FROM mart.fact_sales WHERE false", "Only SELECT"),
        ("DROP TABLE mart.no_such_table", "Only SELECT"),
        (
            "WITH d AS (DELETE FROM mart.fact_sales WHERE false RETURNING *) "
            "SELECT * FROM d",
            "inside WITH",
        ),
        ("SELECT 1 AS n INTO mart.new_table", "Only SELECT"),
        ("SELECT 1; SELECT 2", "exactly one"),
        ("", "exactly one"),
        ("SELECT set_config('statement_timeout', '0', false)", "set_config"),
        ("SELECT pg_catalog.SET_CONFIG('a.b', '0', false)", "set_config"),
        ("SELECT FROM WHERE (", "Could not parse"),
    ],
)
def test_sql_check_rejects(sql, message):
    with pytest.raises(ToolError, match=message):
        run_query(sql)


# --- Database layers behind the check ---


def test_hidden_write_is_refused_even_without_the_sql_check(monkeypatch):
    monkeypatch.setattr(server, "check_sql", lambda sql: None)
    with pytest.raises(ToolError, match="WITH"):
        run_query(
            "WITH d AS (DELETE FROM mart.fact_sales WHERE false RETURNING *) "
            "SELECT * FROM d"
        )


def test_queries_run_read_only_with_a_time_limit():
    assert setting("transaction_read_only") == "on"
    assert setting("statement_timeout") == "10s"


def test_staging_cannot_be_read():
    with pytest.raises(ToolError, match="permission denied"):
        run_query("SELECT * FROM staging.transactions")


def test_slow_query_is_stopped(monkeypatch):
    monkeypatch.setattr(server, "TIMEOUT_SECONDS", 1)
    with pytest.raises(ToolError, match="1-second limit"):
        run_query("SELECT pg_sleep(5)")


def test_one_query_cannot_change_settings_for_the_next():
    # query_to_xml runs SQL held in a string, which the SQL check can't see.
    run_query(
        "SELECT query_to_xml("
        "'SELECT set_config(''statement_timeout'', ''0'', false)', "
        "true, true, '')"
    )
    assert setting("statement_timeout") == "10s"


# --- Row limit ---


@pytest.mark.parametrize("available, truncated", [(200, False), (201, True)])
def test_row_limit(available, truncated):
    result = run_query(f"SELECT * FROM generate_series(1, {available})")
    assert result["returned_row_count"] == len(result["rows"]) == 200
    assert result["truncated"] is truncated
    assert ("message" in result) is truncated


# --- Errors the model can act on ---


def test_misspelled_column_is_named_and_the_next_query_works():
    with pytest.raises(ToolError, match='"revenue" does not exist'):
        run_query("SELECT revenue FROM mart.fact_sales")
    assert run_query("SELECT 1")["rows"][0][0] == 1


def test_unreachable_database_gives_a_clear_error(monkeypatch):
    monkeypatch.setenv("PGPORT", "1")  # nothing listens here
    with pytest.raises(ToolError, match="unavailable"):
        run_query("SELECT 1")
