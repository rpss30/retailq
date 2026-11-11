-- Q5. How effectively does the business retain customers?
--
-- Identified customers only. A customer's cohort is the month of their first
-- observed order (dim_customer.first_purchase_month). Two biases to keep in mind:
--   * Customers who were buying before December 2009 look "new" in the first
--     months, so the December 2009 cohort is shown but left out of averages.
--   * Later cohorts have had less time to come back, so retention is only
--     reported for months that each cohort has had the chance to reach.
-- Activity is observed through November 2011; the partial December 2011 is
-- excluded throughout. That leaves 28 fewer customers than the RFM analysis in
-- 04_customer_segments.sql: those whose only orders fall in December 2011.
--
-- Run: psql -d retailq -f sql/analysis/05_customer_retention.sql


-- 5.0 Helper: one row per customer per order ---------------------------------
-- Temporary view for this psql session, used by every query below.

CREATE TEMP VIEW customer_orders AS
SELECT
    f.customer_key,
    f.invoice_no,
    min(f.invoice_timestamp)                 AS order_timestamp,
    date_trunc('month', min(f.invoice_timestamp))::date AS order_month,
    sum(f.line_value)                        AS order_value
FROM mart.fact_sales f
JOIN mart.dim_date d USING (date_key)
WHERE f.line_type = 'sale' AND f.customer_key IS NOT NULL AND NOT d.is_partial_month
GROUP BY f.customer_key, f.invoice_no;


-- 5.1 Repeat purchase rate ---------------------------------------------------

WITH per_customer AS (
    SELECT customer_key, count(*) AS orders, sum(order_value) AS gross_sales
    FROM customer_orders
    GROUP BY customer_key
)
SELECT
    count(*)                                                                  AS customers,
    count(*) FILTER (WHERE orders >= 2)                                       AS repeat_customers,
    round(100.0 * count(*) FILTER (WHERE orders >= 2) / count(*), 1)          AS repeat_purchase_rate_pct,
    round(100 * sum(gross_sales) FILTER (WHERE orders >= 2) / sum(gross_sales), 1) AS pct_of_gross_sales_from_repeat_customers
FROM per_customer;


-- 5.2 Customers by number of orders ------------------------------------------

WITH per_customer AS (
    SELECT customer_key, count(*) AS orders, sum(order_value) AS gross_sales
    FROM customer_orders
    GROUP BY customer_key
),
banded AS (
    SELECT *,
        CASE
            WHEN orders = 1  THEN '1'
            WHEN orders = 2  THEN '2'
            WHEN orders <= 5 THEN '3–5'
            WHEN orders <= 10 THEN '6–10'
            ELSE '11+'
        END AS order_band,
        least(orders, 11) AS band_sort
    FROM per_customer
)
SELECT
    order_band,
    count(*)                                                        AS customers,
    round(100.0 * count(*) / sum(count(*)) OVER (), 1)              AS pct_of_customers,
    round(100 * sum(gross_sales) / sum(sum(gross_sales)) OVER (), 1) AS pct_of_gross_sales
FROM banded
GROUP BY order_band
ORDER BY min(band_sort);


-- 5.3 New vs returning customers each month ----------------------------------
-- New = the customer's first observed order is in that month. December 2009 is
-- left out: as the first month of data, every customer in it counts as new.

WITH monthly AS (
    SELECT
        o.order_month,
        o.customer_key,
        c.first_purchase_month = o.order_month AS is_new,
        sum(o.order_value)                     AS gross_sales
    FROM customer_orders o
    JOIN mart.dim_customer c USING (customer_key)
    WHERE o.order_month > DATE '2009-12-01'
    GROUP BY o.order_month, o.customer_key, c.first_purchase_month
)
SELECT
    to_char(order_month, 'YYYY-MM')                                           AS month,
    count(*) FILTER (WHERE is_new)                                            AS new_customers,
    count(*) FILTER (WHERE NOT is_new)                                        AS returning_customers,
    round(100.0 * count(*) FILTER (WHERE NOT is_new) / count(*), 1)           AS pct_returning,
    round(100 * sum(gross_sales) FILTER (WHERE NOT is_new) / sum(gross_sales), 1) AS pct_gross_sales_from_returning
FROM monthly
GROUP BY order_month
ORDER BY order_month;


-- 5.4 Cohort retention -------------------------------------------------------
-- Share of each cohort that placed an order n months after their first month.
-- Blank where the cohort has not yet reached that month (data ends Nov 2011).

WITH activity AS (
    SELECT DISTINCT
        c.first_purchase_month                                     AS cohort_month,
        o.customer_key,
        (extract(year FROM age(o.order_month, c.first_purchase_month)) * 12
         + extract(month FROM age(o.order_month, c.first_purchase_month)))::int AS months_since_first
    FROM customer_orders o
    JOIN mart.dim_customer c USING (customer_key)
),
cohorts AS (
    SELECT
        cohort_month,
        count(DISTINCT customer_key) FILTER (WHERE months_since_first = 0) AS cohort_size,
        ((2011 - extract(year FROM cohort_month)) * 12 + 11 - extract(month FROM cohort_month))::int AS months_observable,
        count(DISTINCT customer_key) FILTER (WHERE months_since_first = 1)  AS m1,
        count(DISTINCT customer_key) FILTER (WHERE months_since_first = 2)  AS m2,
        count(DISTINCT customer_key) FILTER (WHERE months_since_first = 3)  AS m3,
        count(DISTINCT customer_key) FILTER (WHERE months_since_first = 6)  AS m6,
        count(DISTINCT customer_key) FILTER (WHERE months_since_first = 12) AS m12
    FROM activity
    GROUP BY cohort_month
)
SELECT
    to_char(cohort_month, 'YYYY-MM') AS cohort,
    cohort_size,
    CASE WHEN months_observable >= 1  THEN round(100.0 * m1  / cohort_size, 1) END AS month_1_pct,
    CASE WHEN months_observable >= 2  THEN round(100.0 * m2  / cohort_size, 1) END AS month_2_pct,
    CASE WHEN months_observable >= 3  THEN round(100.0 * m3  / cohort_size, 1) END AS month_3_pct,
    CASE WHEN months_observable >= 6  THEN round(100.0 * m6  / cohort_size, 1) END AS month_6_pct,
    CASE WHEN months_observable >= 12 THEN round(100.0 * m12 / cohort_size, 1) END AS month_12_pct
FROM cohorts
ORDER BY cohort_month;


-- 5.5 Average retention curve ------------------------------------------------
-- For each month since first purchase: customers active ÷ customers in the
-- cohorts that have reached that month. Weighted by cohort size, and excluding
-- the December 2009 cohort, which mixes in customers from before the data.

WITH activity AS (
    SELECT DISTINCT
        c.first_purchase_month                                     AS cohort_month,
        o.customer_key,
        (extract(year FROM age(o.order_month, c.first_purchase_month)) * 12
         + extract(month FROM age(o.order_month, c.first_purchase_month)))::int AS months_since_first
    FROM customer_orders o
    JOIN mart.dim_customer c USING (customer_key)
    WHERE c.first_purchase_month > DATE '2009-12-01'
),
cohort_sizes AS (
    SELECT
        cohort_month,
        count(*) AS cohort_size,
        ((2011 - extract(year FROM cohort_month)) * 12 + 11 - extract(month FROM cohort_month))::int AS months_observable
    FROM activity
    WHERE months_since_first = 0
    GROUP BY cohort_month
),
active AS (
    SELECT cohort_month, months_since_first, count(*) AS active_customers
    FROM activity
    WHERE months_since_first > 0
    GROUP BY cohort_month, months_since_first
)
SELECT
    n.months_since_first,
    count(*)                                                  AS cohorts_included,
    sum(s.cohort_size)                                        AS customers_in_cohorts,
    round(100.0 * sum(coalesce(a.active_customers, 0)) / sum(s.cohort_size), 1) AS pct_active
FROM generate_series(1, 12) AS n(months_since_first)
JOIN cohort_sizes s ON s.months_observable >= n.months_since_first
LEFT JOIN active a ON a.cohort_month = s.cohort_month AND a.months_since_first = n.months_since_first
GROUP BY n.months_since_first
ORDER BY n.months_since_first;


-- 5.6 Time to second order ---------------------------------------------------
-- Days from a customer's first order to their second, for customers with at
-- least two orders. Customers whose first order is in the December 2009 cohort
-- are excluded, since their real first order may be earlier.

WITH ordered AS (
    SELECT
        o.customer_key,
        o.order_timestamp,
        row_number() OVER (PARTITION BY o.customer_key ORDER BY o.order_timestamp, o.invoice_no) AS order_number
    FROM customer_orders o
    JOIN mart.dim_customer c USING (customer_key)
    WHERE c.first_purchase_month > DATE '2009-12-01'
),
gaps AS (
    SELECT
        first.customer_key,
        extract(epoch FROM second.order_timestamp - first.order_timestamp) / 86400 AS days_to_second
    FROM ordered first
    JOIN ordered second ON second.customer_key = first.customer_key AND second.order_number = 2
    WHERE first.order_number = 1
)
SELECT
    count(*)                                                                      AS customers_with_second_order,
    round(percentile_cont(0.25) WITHIN GROUP (ORDER BY days_to_second)::numeric)  AS p25_days,
    round(percentile_cont(0.50) WITHIN GROUP (ORDER BY days_to_second)::numeric)  AS median_days,
    round(percentile_cont(0.75) WITHIN GROUP (ORDER BY days_to_second)::numeric)  AS p75_days,
    round(100.0 * count(*) FILTER (WHERE days_to_second <= 30)  / count(*), 1)    AS pct_within_30_days,
    round(100.0 * count(*) FILTER (WHERE days_to_second <= 90)  / count(*), 1)    AS pct_within_90_days,
    round(100.0 * count(*) FILTER (WHERE days_to_second <= 180) / count(*), 1)    AS pct_within_180_days
FROM gaps;
