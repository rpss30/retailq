# RetailQ MCP Server — Design

This document describes the proposed design, not a finished implementation. The limits (200 rows, 10 seconds, 10 tool calls) are starting values, to be revisited after evaluation.

## 1. Problem and Purpose

**Problem.** A retail store manager who knows the business but not SQL currently has to navigate predefined dashboards, filter reports by hand or rely on a data analyst to write SQL. Dashboards work for predefined metrics but are less flexible when a manager has an unexpected or specific question.

**Purpose.** RetailQ's agent lets managers ask sales questions in plain English, such as:

- "How do sales trend month to month and year to year?"
- "What were the top-selling products in 2011?"
- "How effectively does the business retain customers?"

An LLM answers by calling three read-only tools exposed through an MCP server. The model decides which tools to call, writes the SQL and explains the results. It never connects to the database directly.

**Data.** UCI Online Retail II in PostgreSQL, as a star schema covering December 2009 to December 9, 2011. The agent can read five tables in the `mart` schema: `mart.fact_sales`, `mart.dim_date`, `mart.dim_product`, `mart.dim_customer` and `mart.dim_country`. The `staging` schema is off limits.

## 2. Architecture

```text
User
  |
  v
RetailQ Agent (MCP host, calls the LLM)
  |
  v
MCP Client
  |
  | stdio (JSON-RPC)
  v
RetailQ MCP Server
  |
  | read-only role
  v
PostgreSQL warehouse
```

### The path of a question

1. The agent sends the user's question and the list of tools to the LLM.
2. The LLM chooses a tool and writes its arguments.
3. The agent's MCP client sends the request to the MCP server.
4. The server checks the request, queries PostgreSQL if needed, and returns the result.
5. The LLM either asks for another tool call or writes a plain-English answer.

### Transport

The host launches the server as a local subprocess. Requests arrive on standard input and responses leave on standard output, as JSON-RPC messages. Logs go to standard error so they don't interfere with the protocol.

`stdio` fits because this is a local, single-user application. A network transport would add deployment and authentication work that isn't needed yet.

## 3. Tools

### 3.1 `list_tables()`

- **Purpose:** lets the model discover which tables exist before writing SQL.
- **Inputs:** none.
- **Output:** the five `mart` tables, e.g. `["mart.fact_sales", "mart.dim_date", ...]`.
- **Description the model sees:** "List all available tables in the RetailQ sales warehouse. Call this first to discover available data. Use the returned schema-qualified table names when writing SQL."

**Design decision:** names include the schema because a bare `fact_sales` fails unless PostgreSQL's `search_path` is changed. Full names work regardless of session settings.

### 3.2 `describe_table(name: str)`

- **Purpose:** shows the model a table's structure before it writes SQL.
- **Inputs:** `name`, a schema-qualified table name such as `mart.fact_sales`.
- **Output, baseline version:** column names and data types.
- **Output, context version:** also a short table description, notes on ambiguous columns and facts about the data.
- **If the table is invalid or not allowed:** an error that lists the valid table names.
- **Description the model sees:** "Show the columns and data types of an available warehouse table. Call this before writing SQL that references the table."

The baseline lets the evaluation measure what business context adds (section 8). The context version includes these facts:

- **`mart.fact_sales`:** one row per product line on an invoice. Contains both sales and returns and cancellations; the latter have negative quantities. Use `line_type = 'sale'` to identify purchases. Include both when calculating net sales.
- **Missing customers:** about 22% of invoice lines have no customer ID. Sales without one are 13.1% of gross sales value. Exclude these lines from customer-level analysis.
- **Coverage:** the data ends on December 9, 2011, so December 2011 is a partial month and 2011 is a partial year.

**No sample rows.** The first three rows of `fact_sales` are all sales from one invoice, so they would never show that returns and cancellations exist. They also cost tokens on every call, and the model can use `run_query` to look at actual values.

### 3.3 `run_query(sql: str)`

- **Purpose:** runs the model's SQL and returns the results.
- **Inputs:** `sql`, a single read-only SELECT query.
- **Output:** `columns`, `rows` (at most 200), `returned_row_count`, `truncated` and an optional `message`.
- **Description the model sees:** "Execute a single read-only SELECT query against the RetailQ warehouse. Returns at most 200 rows. Aggregate or filter data when analysing large datasets."

Example response:

```json
{
  "columns": ["country_name", "net_sales"],
  "rows": [
    ["United Kingdom", 16168905.93],
    ["Germany", 374573.51]
  ],
  "returned_row_count": 2,
  "truncated": false
}
```

`returned_row_count` is the number of rows sent back, not the total number of matching rows. If the model needs a total, it must calculate it in SQL.

## 4. Guardrails

The model writes the SQL, so the server assumes some queries will be wrong, slow or unsafe, either by accident or because a user tries to manipulate the agent. The guardrails are layered so that the system doesn't depend on any single one.

### 4.1 SQL check

`sqlglot` parses the SQL, and the server checks the parsed structure rather than matching text, which is easy to fool. The check:

- Allows one statement per request.
- Allows SELECT queries, including joins, subqueries, `UNION` and `WITH`.
- Rejects any statement that changes data or tables, anywhere in the query.
- Rejects `set_config`, which changes session settings.

Examples it rejects:

```sql
-- two statements
SELECT 1; DROP TABLE mart.fact_sales;

-- a delete hidden inside a query that ends in SELECT
WITH deleted AS (DELETE FROM mart.fact_sales RETURNING *)
SELECT COUNT(*) FROM deleted;

-- a SELECT that changes the timeout setting
SELECT set_config('statement_timeout', '0', false);
```

The check gives the model a clear message early, but it isn't treated as a complete security boundary. Two things are deliberately left out:

- **Which tables a query may use.** The database role decides this. The parser also reports `WITH` names as tables, so a simple check here would reject valid queries.
- **A list of approved functions.** Ordinary analysis uses many functions, so an approved list would reject valid queries.

### 4.2 Read-only transaction

Every query runs inside a read-only transaction that the server controls and always rolls back:

```sql
BEGIN READ ONLY;
SET LOCAL statement_timeout = '10s';
-- the model's query runs here
ROLLBACK;
```

PostgreSQL refuses writes to the warehouse here even if the SQL check misses them.

### 4.3 Read-only database role

The server connects as a dedicated role, `retailq_reader`. It can connect to the database, use the `mart` schema and `SELECT` from the five tables. It can't write, create objects or read `staging`, and it owns nothing.

This is the main security boundary, because PostgreSQL enforces it independently of the SQL check and the LLM. The warehouse build drops and recreates `mart`, which also removes the role's permissions, so the build must grant them again.

### 4.4 Timeout and connection isolation

Each query has a 10-second limit, set with `SET LOCAL statement_timeout`.

Setting the limit on the role wouldn't be enough, because a role setting is only a default that a query can change. What contains this is the connection:

- PostgreSQL starts the timer when a statement begins, so a query that changes the setting is still cancelled at its original limit. The change only affects later statements.
- Each request opens a new connection, runs one model query and closes, so there are no later statements to affect.

The cost is about 2 ms per query to connect to the local database, which is negligible next to the LLM calls. Blocking `set_config` in the SQL check is an extra layer.

On a timeout, the server tells the model what to try next:

> Query exceeded the 10-second execution limit. Try filtering the data earlier, reducing the date range or aggregating before joining.

### 4.5 Row limit

The server returns at most 200 rows. It fetches up to 201 through a cursor. If a 201st row exists, it returns the first 200, sets `truncated` to `true` and adds this message:

> Additional rows exist. Results were capped at 200 rows. Aggregate the results or apply more specific filters.

This limits response size and token use. It doesn't limit how much work PostgreSQL does; the timeout covers that.

### 4.6 Agent step limit

The agent is limited to 10 tool calls per question, including retries. This prevents endless loops and unnecessary cost. If it reaches the limit, it says what it could and couldn't determine.

## 5. Error Handling

When a tool fails, the server raises a `ToolError`. MCP then marks the result as an error (`isError`), so the model can't mistake it for a successful answer. The message says what went wrong and what to try next, for example:

> Column "revenue" does not exist. Use describe_table to see the valid columns.

| Error | Can the model fix it? | Expected behaviour |
|---|---|---|
| Invalid SQL syntax | Yes | Correct the syntax and retry |
| Undefined column or table | Yes | Inspect the tables and correct the query |
| Query timeout | Yes | Simplify or narrow the query |
| Rejected by the SQL check | Sometimes | Rewrite it as a single SELECT if possible |
| Permission denied | Sometimes | Use only the available tables |
| Database unavailable or login failure | No | Stop and tell the user the warehouse is unavailable |
| Unexpected server error | No | Stop and return a generic failure message |

Internal errors are logged. Credentials, connection strings and stack traces are never returned to the model or user.

## 6. Example Flow

**Question:** "How effectively does the business retain customers?"

1. **`list_tables()`** returns the five tables.
2. **`describe_table("mart.fact_sales")`** and **`describe_table("mart.dim_date")`** show the customer, date and line type columns.
3. **Choose a definition.** Retention isn't stored in the warehouse, so the model picks a default: the percentage of customers who made a purchase in 2010 and made another in 2011.
4. **`run_query(...)`** counts distinct customers who purchased in 2010 and how many of them also purchased in 2011. It keeps only `line_type = 'sale'` and leaves out lines without a customer.

| Metric | Value |
|---|---:|
| Customers who purchased in 2010 | 4,205 |
| Customers who purchased in both 2010 and 2011 | 2,656 |
| Retention rate | 63.2% |

5. **Answer:**

> About 63.2% of customers who purchased in 2010 purchased again in 2011: 2,656 of 4,205.
>
> This covers identified customers only; sales without a customer ID are 13.1% of gross sales value. The data ends on December 9, 2011, so purchases later that month aren't included.
>
> Retention could also be measured as the share of customers with more than one order, or month by month.

## 7. Agent Behaviour

These rules are in the agent's instructions, not enforced by the server. They are the same in both evaluation phases.

- **Ambiguous questions:** choose a sensible default, state it, and offer one or two alternatives. The agent answers one question at a time and doesn't ask follow-up questions.
- **No forecasting:** if the data doesn't cover the question, say so. Don't extrapolate.
- **Honest results:** never present truncated results as complete, and never invent results when a query fails.
- **Clear answers:** answer directly in business language, with the numbers, the definitions used and any limits that matter.

Facts about the data, such as partial months, returns and cancellations, and missing customers, are not in these instructions. They come from `describe_table` in the context version.

## 8. Evaluation

Each evaluation question has gold SQL. The agent passes when the rows from its last successful query match the gold rows. Column names are ignored, and so is row order unless the question asks for a ranking. A query that runs without errors can still be wrong, so running successfully doesn't count as passing. The written answer isn't scored.

| Phase | `describe_table` returns | Everything else |
|---|---|---|
| 1. Baseline | Column names and types | Same |
| 2. With context | Column names and types, plus descriptions and data facts | Same |

Only `describe_table` changes between phases, so a difference in accuracy can be linked to the added context.

- **Questions:** 20 to start, covering sales trends, products, countries, retention, repeat purchases, and returns and cancellations. Each states its definition and period, so it has one correct answer.
- **Held-out questions:** 5 of the 20 are not used for tuning, and their score is reported separately.
- **Failures:** each is labelled with a cause: wrong SQL, missing context, unclear question or evaluation bug.

### Guardrail tests

Guardrails are tested without the LLM, by calling the server directly:

- Two statements in one request, a write hidden in `WITH`, and `set_config`.
- Reading `staging`.
- A query over the time limit, and one over 200 rows.
- An invalid column name.
- A failed request not affecting the next one.

## 9. What Applies to Other Hosts

Any MCP host can connect to the server, including Claude Desktop. Which rules still apply depends on where each one is enforced.

| Rule | Enforced by | Applies to Claude Desktop? |
|---|---|---|
| SQL check, timeout, row limit, new connection per query | MCP server and PostgreSQL | Yes |
| Read-only transaction and role | PostgreSQL | Yes |
| Tool errors | MCP server | Yes |
| Table descriptions and data facts | MCP server | Yes, but the model may not follow them |
| 10 tool calls per question | RetailQ agent | No |
| Default definitions, no forecasting, answer style | RetailQ agent | No |

Claude Desktop can't avoid the server's rules by writing different SQL, because every request goes through the same server and role. It uses its own instructions and loop, so it doesn't inherit the agent's rules.

> Security and access restrictions must be enforced by the MCP server and database. Interpretation and presentation belong to the agent.

This is also why facts about the data belong in `describe_table`: every host receives them.

## 10. Out of Scope

| Feature | Reason |
|---|---|
| Sales forecasting | Needs separate methods and evaluation |
| Database writes | Not needed for analysis, and adds security risk |
| Remote access, authentication and rate limiting | The first version is local and single-user |
| Multi-turn conversation | Each question is answered on its own |
| Charts | The first focus is accurate answers |
| RAG and vector databases | The data is structured, so SQL can answer directly |
