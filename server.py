"""RetailQ MCP server: read-only tools over a Postgres warehouse.

Which warehouse is set by RETAILQ_DB, RETAILQ_SCHEMA and RETAILQ_ROLE, so
nothing here is specific to one dataset.

The host starts this file and talks to it over stdin and stdout, so nothing
here may print to stdout. Logs go to stderr.
"""

import logging
import os

import psycopg
from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

logger = logging.getLogger("retailq")
mcp = MCPServer("retailq")

DATABASE = os.environ.get("RETAILQ_DB", "retailq")
SCHEMA = os.environ.get("RETAILQ_SCHEMA", "mart")
ROLE = os.environ.get("RETAILQ_ROLE", "retailq_reader")


def connect():
    """Open a new connection as the read-only role."""
    try:
        return psycopg.connect(dbname=DATABASE, user=ROLE, connect_timeout=5)
    except psycopg.OperationalError:
        logger.exception("could not connect to the warehouse")
        raise ToolError(
            "The warehouse is unavailable. Do not retry; tell the user."
        ) from None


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


if __name__ == "__main__":
    mcp.run()
