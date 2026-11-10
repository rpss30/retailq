-- Staging: the clean transactions file exactly as produced by scripts/clean_data.py.
-- One row per invoice line, including the lines excluded from metrics, so every
-- exclusion stays traceable. Run from the repository root (relative \copy path).

DROP SCHEMA IF EXISTS staging CASCADE;
CREATE SCHEMA staging;

CREATE TABLE staging.transactions (
    invoice             text           NOT NULL,
    stock_code          text           NOT NULL,
    description_raw     text,
    quantity            integer        NOT NULL,
    invoice_date        timestamp      NOT NULL,
    unit_price          numeric(12, 3) NOT NULL,   -- a few prices go below one penny
    customer_id         text,
    country             text           NOT NULL,
    transaction_type    text           NOT NULL,
    is_product          boolean        NOT NULL,
    is_priced           boolean        NOT NULL,
    has_customer        boolean        NOT NULL,
    is_partial_month    boolean        NOT NULL,
    product_description text,
    line_value          numeric(12, 2) NOT NULL,
    include_in_sales    boolean        NOT NULL,
    include_in_returns  boolean        NOT NULL
);

\copy staging.transactions FROM 'data/processed/transactions_clean.csv' WITH (FORMAT csv, HEADER true)

ANALYZE staging.transactions;
