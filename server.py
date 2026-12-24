"""RetailQ MCP server: read-only tools over a Postgres warehouse.

Which warehouse is set by RETAILQ_DB, RETAILQ_SCHEMA and RETAILQ_ROLE, so
nothing here is specific to one dataset.

The host starts this file and talks to it over stdin and stdout, so nothing
here may print to stdout. Logs go to stderr.
"""

import logging
import os
from typing import Any

import psycopg
import sqlglot
from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from psycopg.types.numeric import FloatLoader
from sqlglot import exp
from sqlglot.errors import ANSI_RESET, ANSI_UNDERLINE

logger = logging.getLogger("retailq")
mcp = MCPServer("retailq")

DATABASE = os.environ.get("RETAILQ_DB", "retailq")
SCHEMA = os.environ.get("RETAILQ_SCHEMA", "mart")
ROLE = os.environ.get("RETAILQ_ROLE", "retailq_reader")

MAX_ROWS = 200
TIMEOUT_SECONDS = 10
UNAVAILABLE = "The warehouse is unavailable. Do not retry; tell the user."


def connect():
    """Open a new connection as the read-only role."""
    try:
        return psycopg.connect(dbname=DATABASE, user=ROLE, connect_timeout=5)
    except psycopg.OperationalError:
        logger.exception("could not connect to the warehouse")
        raise ToolError(UNAVAILABLE) from None


def check_sql(sql):
    """Raise a ToolError unless sql is one SELECT query that changes nothing.

    This gives the model an early, clear message. It is not the security
    boundary: the database role and read-only transaction are.
    """
    try:
        parsed = sqlglot.parse(sql, read="postgres")
    except sqlglot.errors.SqlglotError as error:
        # sqlglot underlines the problem with terminal codes. Strip them.
        message = str(error).replace(ANSI_UNDERLINE, "").replace(ANSI_RESET, "")
        raise ToolError(f"Could not parse the SQL: {message}") from None

    # A comment after the last semicolon is parsed as an extra, empty statement.
    statements = [s for s in parsed if s and not isinstance(s, exp.Semicolon)]
    if len(statements) != 1:
        raise ToolError("Send exactly one SQL statement per call.")

    query = statements[0]
    # exp.Query covers SELECT, UNION and queries that start with WITH.
    if not isinstance(query, exp.Query):
        raise ToolError("Only SELECT queries are allowed.")

    # Search the whole query, because a write can be hidden inside WITH.
    # exp.DML is INSERT, UPDATE, DELETE, MERGE and COPY. exp.Into is SELECT INTO.
    if query.find(exp.DML, exp.Into):
        raise ToolError("Only SELECT queries are allowed, including inside WITH.")

    # sqlglot labels functions it has no class for as Anonymous.
    for function in query.find_all(exp.Anonymous):
        if function.name.lower() == "set_config":
            raise ToolError("set_config is not allowed. Remove it from the query.")


@mcp.tool()
def list_tables() -> list[str]:
    """List all available tables in the warehouse.

    Call this first to discover available data. Use the returned
    schema-qualified table names when writing SQL.
    """
    with connect() as conn:
        rows = conn.execute(
            """
            SELECT table_schema || '.' || table_name
            FROM information_schema.tables
            WHERE table_schema = %s
            ORDER BY table_name
            """,
            (SCHEMA,),
        ).fetchall()
    return [row[0] for row in rows]


@mcp.tool()
def describe_table(name: str) -> list[dict[str, str]]:
    """Show the columns and data types of an available warehouse table.

    Call this before writing SQL that references the table.
    """
    valid_names = list_tables()
    if name not in valid_names:
        raise ToolError(
            f"Unknown table '{name}'. Valid tables: {', '.join(valid_names)}"
        )

    with connect() as conn:
        rows = conn.execute(
            """
            SELECT column_name, data_type
            FROM information_schema.columns
            WHERE table_schema || '.' || table_name = %s
            ORDER BY ordinal_position
            """,
            (name,),
        ).fetchall()
    return [{"column": column, "type": data_type} for column, data_type in rows]


@mcp.tool()
def run_query(sql: str) -> dict[str, Any]:
    """Run a single read-only PostgreSQL SELECT query against the warehouse.

    Returns at most 200 rows. Aggregate or filter in SQL when the data is large.
    If truncated is true, more rows exist than were returned.
    """
    check_sql(sql)

    try:
        with connect() as conn:
            conn.read_only = True
            # Return numeric columns as floats, so they become JSON numbers.
            conn.adapters.register_loader("numeric", FloatLoader)

            # force_rollback undoes the transaction even when the query succeeds.
            with conn.transaction(force_rollback=True):
                conn.execute(f"SET LOCAL statement_timeout = '{TIMEOUT_SECONDS}s'")

                # A named cursor keeps the result in Postgres, so only the rows
                # we fetch are sent here. The extra row shows whether more exist.
                with conn.cursor(name="model_query") as cursor:
                    cursor.execute(sql)
                    columns = [column.name for column in cursor.description]
                    rows = cursor.fetchmany(MAX_ROWS + 1)
    except psycopg.errors.QueryCanceled:
        raise ToolError(
            f"Query exceeded the {TIMEOUT_SECONDS}-second limit. Try filtering "
            "earlier, reducing the date range or aggregating before joining."
        ) from None
    except psycopg.OperationalError:
        logger.exception("lost the warehouse while running a query")
        raise ToolError(UNAVAILABLE) from None
    except psycopg.DatabaseError as error:
        raise ToolError(
            f"{error}\nFix the query and try again. Use list_tables and "
            "describe_table to check table and column names."
        ) from None

    truncated = len(rows) > MAX_ROWS
    result = {
        "columns": columns,
        "rows": rows[:MAX_ROWS],
        "returned_row_count": min(len(rows), MAX_ROWS),
        "truncated": truncated,
    }
    if truncated:
        result["message"] = (
            f"Additional rows exist. Results were capped at {MAX_ROWS} rows. "
            "Aggregate the results or apply more specific filters."
        )
    return result


if __name__ == "__main__":
    mcp.run()
