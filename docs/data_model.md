# Data Model

The cleaned transactions are loaded into PostgreSQL and reshaped into a small star schema in the `mart` schema. The SQL analysis runs directly against this model. Tableau Public can only read files, not databases, so the dashboard will use CSV extracts of these tables.

Build it with `scripts/build_database.sh`, after `clean_data.py` has produced `data/processed/transactions_clean.csv`. The script runs the files in `sql/schema/` in order, then `sql/checks/quality_checks.sql`, which stops the build if any total fails to reconcile.

## Diagram

```mermaid
erDiagram
    dim_date     ||--o{ fact_sales   : "date_key"
    dim_product  ||--o{ fact_sales   : "product_key"
    dim_customer |o--o{ fact_sales   : "customer_key (nullable)"
    dim_country  ||--o{ fact_sales   : "country_key"
    dim_country  ||--o{ dim_customer : "primary_country_key"

    fact_sales {
        bigint sales_line_id PK
        text invoice_no
        timestamp invoice_timestamp
        int date_key FK
        int product_key FK
        int customer_key FK
        smallint country_key FK
        text line_type
        int quantity
        numeric unit_price
        numeric line_value
    }
    dim_date {
        int date_key PK
        date full_date
        smallint year
        smallint quarter
        smallint month_number
        date month_start
        smallint day_of_week
        boolean is_partial_month
    }
    dim_product {
        int product_key PK
        text stock_code
        text product_description
    }
    dim_customer {
        int customer_key PK
        text customer_id
        smallint primary_country_key FK
        date first_purchase_date
        date first_purchase_month
    }
    dim_country {
        smallint country_key PK
        text country_name
        text market
    }
```

## Tables

| Table | Grain | Rows | Key | Notes |
|---|---|---|---|---|
| `staging.transactions` | One row per invoice line in the clean file | 1,033,036 | — | Includes excluded lines and all flags, so every exclusion can be traced. |
| `mart.fact_sales` | One row per product line on an invoice: sales and returns | 1,021,272 | `sales_line_id` | Only lines with `include_in_sales` or `include_in_returns`. |
| `mart.dim_date` | One row per calendar day, 2009-12-01 to 2011-12-31 | 761 | `date_key` (yyyymmdd) | Whole months, so the calendar is contiguous for time intelligence; December 2011 is flagged `is_partial_month`. |
| `mart.dim_product` | One row per stock code | 4,740 | `product_key` | Upper-cased stock code (DQ-15) and its canonical description (DQ-08). |
| `mart.dim_customer` | One row per identified customer | 5,875 | `customer_key` | Includes primary country and first purchase date. |
| `mart.dim_country` | One row per standardised country | 43 | `country_key` | `market` splits United Kingdom from International. |

Dimensions only hold members that appear in the fact table. Natural keys (`stock_code`, `customer_id`, `country_name`) are kept as unique columns next to integer surrogate keys. Joining on integer keys keeps the fact table narrow and avoids depending on how each tool compares text case.

## Design decisions

**Sales and returns share one fact table.**
- `line_type` is `sale` or `return`. Return lines carry negative quantities and values.
- Summing `line_value` gives net sales; filtering on `line_type` gives gross sales or returns.
- A separate returns fact would duplicate every dimension relationship for no analytical gain.
- `return` lines come from cancellation (`C`) invoices. The data does not show whether a line was cancelled before dispatch or physically returned after delivery. These lines are reported as **returns and cancellations**, never as confirmed physical returns.

**Lines without a customer have a NULL `customer_key`.**
- 227,089 fact lines (22.2%) have no customer ID.
- They count toward sales, order and product metrics. `COUNT(DISTINCT customer_key)` ignores them, so customer counts are correct without extra filters.
- Every customer-level view must state that it covers identified customers only: 86.9% of gross sales.

**Country sits on the transaction and on the customer.**
- `fact_sales.country_key` is the country recorded on the invoice. Use it for geographic sales.
- `dim_customer.primary_country_key` is the customer's most frequent country, with ties going to the most recent (DQ-12). Use it for customer segmentation.
- 12 customers have at least one line outside their primary country.

**First purchase date is a customer attribute.**
- `first_purchase_date` / `first_purchase_month` is the customer's first sale in the data. It drives new-vs-returning and cohort analysis.
- It is the first purchase *observed*. Customers active before December 2009 will look new in the first months, so early cohorts should be read with care.
- 23 customers appear only on returns, which suggests their purchase predates the data. Their first purchase date is NULL.

**Order is not a separate table.**
- An order is a distinct `invoice_no` among sale lines (39,516 orders).
- Order-level measures such as average order value aggregate the fact by invoice in SQL or Tableau calculations. An order table would add a second grain to keep in sync.

**No product category.**
- The data has no category field.
- Any category grouping will be derived from descriptions in a later stage and labelled as derived. It is not stored in `dim_product` as if it were source data.

## Metric definitions

| Metric | Definition |
|---|---|
| Gross sales | Σ `line_value` where `line_type = 'sale'` |
| Returns and cancellations | Σ `line_value` where `line_type = 'return'` (negative) |
| Net sales | Σ `line_value` |
| Orders | Count of distinct `invoice_no` where `line_type = 'sale'` |
| Average order value | Gross sales ÷ orders |
| Units sold | Σ `quantity` where `line_type = 'sale'` |
| Customers | Count of distinct non-NULL `customer_key` on sale lines |
| Return and cancellation rate (value) | −Returns and cancellations ÷ gross sales |

Monthly trend and growth comparisons exclude December 2011 (`is_partial_month`).

## Quality checks

`sql/checks/quality_checks.sql` runs at the end of every build and fails it if any of these do not hold:

- Staging row count matches the clean file.
- Fact rows match the included staging lines.
- Sale-line count, gross sales, returns and net sales match the headline totals in `docs/data_quality_log.md`.
- Lines without a customer match staging.
- No sale has a non-positive quantity, no return has a non-negative quantity, and no line has a non-positive price. Quantity is checked rather than line value because 17 lines priced at £0.001 round to a value of £0.00.
- Customer and product counts in the dimensions match staging.
- Every fact date exists in `dim_date`.
