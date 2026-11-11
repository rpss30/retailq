-- Q1. How is sales performance changing over time?
--
-- KPI definitions follow docs/business_questions.md. December 2011 has only
-- nine days of data, so it is shown in the monthly table for completeness but
-- excluded from every growth and comparison query (dim_date.is_partial_month).
--
-- Run: psql -d retailq -f sql/analysis/01_sales_trends.sql


-- 1.1 Headline KPIs for the full period -------------------------------------

WITH orders AS (
    SELECT invoice_no, sum(line_value) AS order_value, sum(quantity) AS order_units
    FROM mart.fact_sales
    WHERE line_type = 'sale'
    GROUP BY invoice_no
)
SELECT
    (SELECT sum(line_value) FILTER (WHERE line_type = 'sale')   FROM mart.fact_sales) AS gross_sales,
    (SELECT sum(line_value) FILTER (WHERE line_type = 'return') FROM mart.fact_sales) AS returns_and_cancellations,
    (SELECT sum(line_value)                                     FROM mart.fact_sales) AS net_sales,
    count(*)                                   AS orders,
    round(avg(order_value), 2)                 AS avg_order_value,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY order_value)::numeric, 2) AS median_order_value,
    sum(order_units)                           AS units_sold,
    round(avg(order_units), 1)                 AS avg_units_per_order
FROM orders;


-- 1.2 Monthly KPIs with month-over-month growth ------------------------------

WITH monthly AS (
    SELECT
        d.month_start,
        bool_or(d.is_partial_month)                                   AS is_partial_month,
        sum(f.line_value) FILTER (WHERE f.line_type = 'sale')         AS gross_sales,
        sum(f.line_value)                                             AS net_sales,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale') AS orders,
        sum(f.quantity) FILTER (WHERE f.line_type = 'sale')           AS units_sold
    FROM mart.fact_sales f
    JOIN mart.dim_date d USING (date_key)
    GROUP BY d.month_start
)
SELECT
    to_char(month_start, 'YYYY-MM')                     AS month,
    is_partial_month,
    round(gross_sales)                                  AS gross_sales,
    round(net_sales)                                    AS net_sales,
    orders,
    round(gross_sales / orders, 2)                      AS avg_order_value,
    units_sold,
    -- growth is left blank for the partial month rather than reported as a collapse
    CASE WHEN NOT is_partial_month THEN
        round(100 * (net_sales / lag(net_sales) OVER (ORDER BY month_start) - 1), 1)
    END                                                 AS net_sales_mom_pct
FROM monthly
ORDER BY month_start;


-- 1.3 Year over year: the two complete 12-month periods ----------------------
-- Period 1 = Dec 2009 – Nov 2010, Period 2 = Dec 2010 – Nov 2011.
-- Growth is split into its two drivers: number of orders and order value.

WITH periods AS (
    SELECT
        CASE WHEN d.full_date < DATE '2010-12-01' THEN 'Dec 2009 – Nov 2010'
             ELSE 'Dec 2010 – Nov 2011' END                            AS period,
        f.*
    FROM mart.fact_sales f
    JOIN mart.dim_date d USING (date_key)
    WHERE NOT d.is_partial_month
),
totals AS (
    SELECT
        period,
        sum(line_value) FILTER (WHERE line_type = 'sale')              AS gross_sales,
        sum(line_value)                                                AS net_sales,
        count(DISTINCT invoice_no) FILTER (WHERE line_type = 'sale')   AS orders,
        count(DISTINCT customer_key) FILTER (WHERE line_type = 'sale') AS customers
    FROM periods
    GROUP BY period
)
SELECT
    period,
    round(gross_sales)                                                  AS gross_sales,
    round(net_sales)                                                    AS net_sales,
    orders,
    round(gross_sales / orders, 2)                                      AS avg_order_value,
    customers,
    round(100 * (net_sales / lag(net_sales) OVER (ORDER BY period) - 1), 1)   AS net_sales_growth_pct,
    round(100 * (orders::numeric / lag(orders) OVER (ORDER BY period) - 1), 1) AS orders_growth_pct,
    round(100 * ((gross_sales / orders)
                 / lag(gross_sales / orders) OVER (ORDER BY period) - 1), 1)   AS aov_growth_pct,
    round(100 * (customers::numeric / lag(customers) OVER (ORDER BY period) - 1), 1) AS customers_growth_pct
FROM totals
ORDER BY period;


-- 1.4 Year over year by calendar month ---------------------------------------
-- Each month of Period 2 against the same month a year earlier.

WITH monthly AS (
    SELECT d.month_start, sum(f.line_value) AS net_sales
    FROM mart.fact_sales f
    JOIN mart.dim_date d USING (date_key)
    WHERE NOT d.is_partial_month
    GROUP BY d.month_start
)
SELECT
    to_char(cur.month_start, 'Mon')                        AS month,
    round(prev.net_sales)                                  AS net_sales_prior_year,
    round(cur.net_sales)                                   AS net_sales,
    round(100 * (cur.net_sales / prev.net_sales - 1), 1)   AS yoy_growth_pct
FROM monthly cur
JOIN monthly prev ON prev.month_start = cur.month_start - interval '1 year'
ORDER BY cur.month_start;


-- 1.5 Quarterly net sales, year over year ------------------------------------
-- Calendar quarters. The data starts in December 2009 and the partial December
-- 2011 is excluded, so 2009 Q4 and 2011 Q4 are incomplete; growth is only
-- shown where both quarters have all three months.

WITH quarterly AS (
    SELECT
        d.year, d.quarter, d.quarter_label,
        count(DISTINCT d.month_start)  AS months_covered,
        sum(f.line_value)              AS net_sales
    FROM mart.fact_sales f
    JOIN mart.dim_date d USING (date_key)
    WHERE NOT d.is_partial_month
    GROUP BY d.year, d.quarter, d.quarter_label
)
SELECT
    cur.quarter_label,
    cur.months_covered,
    round(cur.net_sales)                                   AS net_sales,
    round(prev.net_sales)                                  AS net_sales_prior_year,
    CASE WHEN cur.months_covered = 3 AND prev.months_covered = 3 THEN
        round(100 * (cur.net_sales / prev.net_sales - 1), 1)
    END                                                    AS yoy_growth_pct
FROM quarterly cur
LEFT JOIN quarterly prev ON prev.year = cur.year - 1 AND prev.quarter = cur.quarter
ORDER BY cur.year, cur.quarter;


-- 1.6 Day-of-week pattern ---------------------------------------------------
-- Averages per trading day, so weekdays with more occurrences don't dominate.
-- A trading day is a date with at least one line; the shop barely trades on
-- Saturdays, so that row rests on very few days.

WITH daily AS (
    SELECT
        d.full_date, d.day_of_week, d.day_name,
        sum(f.line_value) FILTER (WHERE f.line_type = 'sale')            AS gross_sales,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale') AS orders
    FROM mart.fact_sales f
    JOIN mart.dim_date d USING (date_key)
    WHERE NOT d.is_partial_month
    GROUP BY d.full_date, d.day_of_week, d.day_name
)
SELECT
    day_name,
    count(*)                      AS trading_days,
    round(avg(orders), 1)         AS avg_orders_per_day,
    round(avg(gross_sales))       AS avg_gross_sales_per_day,
    round(100 * sum(gross_sales) / sum(sum(gross_sales)) OVER (), 1) AS pct_of_gross_sales
FROM daily
GROUP BY day_of_week, day_name
ORDER BY day_of_week;


-- 1.7 Hour-of-day pattern (UK time as recorded) ------------------------------

SELECT
    extract(hour FROM f.invoice_timestamp)::int                         AS hour,
    count(DISTINCT f.invoice_no)                                        AS orders,
    round(sum(f.line_value))                                            AS gross_sales,
    round(100 * sum(f.line_value) / sum(sum(f.line_value)) OVER (), 1)  AS pct_of_gross_sales
FROM mart.fact_sales f
JOIN mart.dim_date d USING (date_key)
WHERE f.line_type = 'sale' AND NOT d.is_partial_month
GROUP BY 1
ORDER BY 1;
