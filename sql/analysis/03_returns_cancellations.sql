-- Q3. How do cancellations and returns affect performance?
--
-- "Returns and cancellations" are the lines on cancellation (C) invoices. The
-- data does not say whether a line was cancelled before dispatch or returned
-- after delivery, and a cancellation is not linked to the sale it reverses.
-- Rates are therefore value-based (returns and cancellations ÷ gross sales)
-- within a group, not per order.
--
-- Run: psql -d retailq -f sql/analysis/03_returns_cancellations.sql


-- 3.0 Helper: quick reversals ------------------------------------------------
-- A cancellation line counts as a quick reversal when the same customer bought
-- the same product in the same quantity during the 24 hours before it. These
-- look like order corrections rather than goods coming back, although the data
-- cannot confirm that. Only identified customers can be matched. The temporary
-- view lasts for this psql session and is used by 3.2 and 3.4.

CREATE TEMP VIEW quick_reversals AS
SELECT r.sales_line_id
FROM mart.fact_sales r
WHERE r.line_type = 'return'
  AND r.customer_key IS NOT NULL
  AND EXISTS (
      SELECT 1
      FROM mart.fact_sales s
      WHERE s.line_type = 'sale'
        AND s.customer_key = r.customer_key
        AND s.product_key = r.product_key
        AND s.quantity = -r.quantity
        AND s.invoice_timestamp BETWEEN r.invoice_timestamp - interval '24 hours'
                                    AND r.invoice_timestamp
  );


-- 3.1 Overall impact --------------------------------------------------------

SELECT
    round(sum(line_value) FILTER (WHERE line_type = 'sale'), 2)                AS gross_sales,
    round(sum(line_value) FILTER (WHERE line_type = 'return'), 2)              AS returns_and_cancellations,
    round(-100 * sum(line_value) FILTER (WHERE line_type = 'return')
          / sum(line_value) FILTER (WHERE line_type = 'sale'), 2)              AS return_rate_pct,
    count(DISTINCT invoice_no) FILTER (WHERE line_type = 'return')             AS cancellation_invoices,
    count(*) FILTER (WHERE line_type = 'return')                               AS cancellation_lines,
    round(-100.0 * sum(quantity) FILTER (WHERE line_type = 'return')
          / sum(quantity) FILTER (WHERE line_type = 'sale'), 2)                AS units_returned_pct,
    round(100.0 * count(DISTINCT customer_key) FILTER (WHERE line_type = 'return')
          / count(DISTINCT customer_key), 1)                                   AS pct_customers_with_a_cancellation
FROM mart.fact_sales;


-- 3.2 Monthly trend ---------------------------------------------------------
-- The last column leaves out quick reversals, which are few but very large and
-- cause the January 2011 and December 2011 spikes.

SELECT
    to_char(d.month_start, 'YYYY-MM')                                          AS month,
    bool_or(d.is_partial_month)                                                AS is_partial_month,
    round(sum(f.line_value) FILTER (WHERE f.line_type = 'sale'))               AS gross_sales,
    round(sum(f.line_value) FILTER (WHERE f.line_type = 'return'))             AS returns_and_cancellations,
    count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'return')         AS cancellation_invoices,
    round(-100 * sum(f.line_value) FILTER (WHERE f.line_type = 'return')
          / sum(f.line_value) FILTER (WHERE f.line_type = 'sale'), 2)          AS return_rate_pct,
    round(-100 * coalesce(sum(f.line_value) FILTER (WHERE f.line_type = 'return' AND q.sales_line_id IS NULL), 0)
          / sum(f.line_value) FILTER (WHERE f.line_type = 'sale'), 2)          AS return_rate_excl_quick_reversals_pct
FROM mart.fact_sales f
JOIN mart.dim_date d USING (date_key)
LEFT JOIN quick_reversals q USING (sales_line_id)
GROUP BY d.month_start
ORDER BY d.month_start;


-- 3.3 How concentrated is the cancelled value? -------------------------------
-- Share of all returns and cancellations that comes from the largest lines.

WITH returns AS (
    SELECT
        -line_value                                                         AS value,
        row_number() OVER (ORDER BY line_value)                             AS size_rank,
        sum(-line_value) OVER ()                                            AS total
    FROM mart.fact_sales
    WHERE line_type = 'return'
)
SELECT
    count(*)                                                                AS cancellation_lines,
    round(100 * sum(value) FILTER (WHERE size_rank <= 10) / max(total), 1)  AS pct_from_10_largest_lines,
    round(100 * sum(value) FILTER (WHERE size_rank <= 100) / max(total), 1) AS pct_from_100_largest_lines,
    round(100 * sum(value) FILTER (WHERE value >= 1000) / max(total), 1)    AS pct_from_lines_over_1000,
    count(*) FILTER (WHERE value >= 1000)                                   AS lines_over_1000,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY value)::numeric, 2)   AS median_line_value
FROM returns;


-- 3.4 Quick reversals: share of identified cancelled value ------------------
-- Uses the definition in 3.0.

SELECT
    q.sales_line_id IS NOT NULL                                          AS is_quick_reversal,
    count(*)                                                             AS lines,
    round(-sum(f.line_value))                                            AS value,
    round(100 * sum(f.line_value) / sum(sum(f.line_value)) OVER (), 1)   AS pct_of_identified_value,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY -f.line_value)::numeric, 2) AS median_line_value
FROM mart.fact_sales f
LEFT JOIN quick_reversals q USING (sales_line_id)
WHERE f.line_type = 'return' AND f.customer_key IS NOT NULL
GROUP BY 1
ORDER BY 1 DESC;


-- 3.5 Products with the highest return rate ----------------------------------
-- Among products with at least £1,000 gross sales and 20 orders, so a single
-- cancellation cannot dominate the rate.

WITH product_returns AS (
    SELECT
        p.stock_code,
        p.product_description,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale')      AS orders,
        sum(f.line_value) FILTER (WHERE f.line_type = 'sale')                 AS gross_sales,
        coalesce(-sum(f.line_value) FILTER (WHERE f.line_type = 'return'), 0) AS returned_value,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'return')    AS cancellation_invoices
    FROM mart.fact_sales f
    JOIN mart.dim_product p USING (product_key)
    GROUP BY p.stock_code, p.product_description
)
SELECT
    stock_code,
    product_description,
    orders,
    round(gross_sales)                                AS gross_sales,
    round(returned_value)                             AS returned_value,
    cancellation_invoices,
    round(100 * returned_value / gross_sales, 1)      AS return_rate_pct
FROM product_returns
WHERE gross_sales >= 1000 AND orders >= 20
ORDER BY returned_value / gross_sales DESC
LIMIT 15;


-- 3.6 Return rate by country ------------------------------------------------
-- Countries with at least £20,000 gross sales.

SELECT
    c.country_name,
    round(sum(f.line_value) FILTER (WHERE f.line_type = 'sale'))              AS gross_sales,
    round(-sum(f.line_value) FILTER (WHERE f.line_type = 'return'))           AS returned_value,
    round(-100 * sum(f.line_value) FILTER (WHERE f.line_type = 'return')
          / sum(f.line_value) FILTER (WHERE f.line_type = 'sale'), 1)         AS return_rate_pct,
    count(DISTINCT f.customer_key) FILTER (WHERE f.line_type = 'sale')        AS customers
FROM mart.fact_sales f
JOIN mart.dim_country c USING (country_key)
GROUP BY c.country_name
HAVING sum(f.line_value) FILTER (WHERE f.line_type = 'sale') >= 20000
ORDER BY return_rate_pct DESC NULLS LAST;


-- 3.7 How concentrated are cancellations among customers? --------------------
-- Identified customers only. Ranks customers by the value they cancelled.

WITH customer_returns AS (
    SELECT
        customer_key,
        sum(line_value) FILTER (WHERE line_type = 'sale')                 AS gross_sales,
        coalesce(-sum(line_value) FILTER (WHERE line_type = 'return'), 0) AS returned_value
    FROM mart.fact_sales
    WHERE customer_key IS NOT NULL
    GROUP BY customer_key
),
ranked AS (
    SELECT *,
        row_number() OVER (ORDER BY returned_value DESC) AS returned_rank,
        sum(returned_value) OVER ()                      AS total_returned,
        count(*) OVER ()                                 AS customer_count
    FROM customer_returns
)
SELECT
    count(*)                                                                       AS customers,
    count(*) FILTER (WHERE returned_value > 0)                                     AS customers_with_a_cancellation,
    round(100 * sum(returned_value) FILTER (WHERE returned_rank <= 10) / max(total_returned), 1)
                                                                                   AS pct_from_top_10_customers,
    round(100 * sum(returned_value) FILTER (WHERE returned_rank <= 0.01 * customer_count)
          / max(total_returned), 1)                                                AS pct_from_top_1pct_customers,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY 100 * returned_value / gross_sales)
          FILTER (WHERE returned_value > 0 AND gross_sales > 0)::numeric, 1)       AS median_rate_among_cancellers_pct
FROM ranked;
