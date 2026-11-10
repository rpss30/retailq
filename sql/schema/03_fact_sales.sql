-- fact_sales: one row per product line on an invoice.
-- Holds both sale lines (positive values) and return lines (negative values), so
-- summing line_value gives net sales; filter on line_type for gross sales or returns.
-- customer_key is NULL for lines without a customer ID (DQ-10); those lines count
-- toward sales and product metrics but not customer metrics.

CREATE TABLE mart.fact_sales (
    sales_line_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_no        text           NOT NULL,
    invoice_timestamp timestamp      NOT NULL,
    date_key          integer        NOT NULL REFERENCES mart.dim_date (date_key),
    product_key       integer        NOT NULL REFERENCES mart.dim_product (product_key),
    customer_key      integer                 REFERENCES mart.dim_customer (customer_key),
    country_key       smallint       NOT NULL REFERENCES mart.dim_country (country_key),
    line_type         text           NOT NULL CHECK (line_type IN ('sale', 'return')),
    quantity          integer        NOT NULL,
    unit_price        numeric(12, 3) NOT NULL,
    line_value        numeric(12, 2) NOT NULL
);

INSERT INTO mart.fact_sales (
    invoice_no, invoice_timestamp, date_key, product_key, customer_key,
    country_key, line_type, quantity, unit_price, line_value
)
SELECT
    t.invoice,
    t.invoice_date,
    to_char(t.invoice_date, 'YYYYMMDD')::integer,
    p.product_key,
    c.customer_key,
    dc.country_key,
    CASE WHEN t.include_in_sales THEN 'sale' ELSE 'return' END,
    t.quantity,
    t.unit_price,
    t.line_value
FROM staging.transactions t
JOIN mart.dim_product p       ON p.stock_code = t.stock_code
JOIN mart.dim_country dc      ON dc.country_name = t.country
LEFT JOIN mart.dim_customer c ON c.customer_id = t.customer_id
WHERE t.include_in_sales OR t.include_in_returns
ORDER BY t.invoice_date, t.invoice;

CREATE INDEX ON mart.fact_sales (date_key);
CREATE INDEX ON mart.fact_sales (product_key);
CREATE INDEX ON mart.fact_sales (customer_key);
CREATE INDEX ON mart.fact_sales (invoice_no);

ANALYZE mart.fact_sales;
