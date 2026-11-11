-- Q4. Which customer segments are most valuable?
--
-- RFM for identified customers with at least one order (customers who only
-- appear on cancellations are left out). Covers identified customers only,
-- 86.9% of gross sales.
--
--   Recency   = days from the customer's last order to 2011-12-10, the day after the data ends
--   Frequency = distinct orders (sale invoices)
--   Monetary  = net sales (sales plus returns and cancellations)
--
-- Scores run from 1 (worst) to 5 (best) and are based on percentile rank, so
-- customers with the same value always get the same score. Many customers have
-- exactly one order, so score bands are not exactly equal in size.
--
-- Run: psql -d retailq -f sql/analysis/04_customer_segments.sql


-- 4.0 Helper: RFM table -------------------------------------------------------
-- Temporary view for this psql session, used by every query below.
-- Segments are assigned from the R and F scores, checked in this order:
--   Champions          R 4–5, F 4–5   recent and frequent
--   Loyal              R 3–5, F 3–5   (not Champions) regular buyers
--   New or promising   R 4–5, F 1–2   recent, few orders so far
--   Needs attention    R 3,   F 1–2   mid recency, few orders
--   At risk            R 1–2, F 3–5   used to buy often, not recently
--   Hibernating        R 1–2, F 1–2   few orders, long ago

CREATE TEMP VIEW customer_rfm AS
WITH customer_values AS (
    SELECT
        f.customer_key,
        DATE '2011-12-10' - max(f.invoice_timestamp) FILTER (WHERE f.line_type = 'sale')::date AS recency_days,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale')                     AS frequency,
        sum(f.line_value)                                                                    AS monetary
    FROM mart.fact_sales f
    WHERE f.customer_key IS NOT NULL
    GROUP BY f.customer_key
    HAVING count(*) FILTER (WHERE f.line_type = 'sale') > 0
),
scored AS (
    SELECT
        *,
        least(5, 1 + floor(5 * percent_rank() OVER (ORDER BY recency_days DESC)))::int AS r_score,
        least(5, 1 + floor(5 * percent_rank() OVER (ORDER BY frequency)))::int         AS f_score,
        least(5, 1 + floor(5 * percent_rank() OVER (ORDER BY monetary)))::int          AS m_score
    FROM customer_values
)
SELECT
    s.*,
    CASE
        WHEN r_score >= 4 AND f_score >= 4 THEN 'Champions'
        WHEN r_score >= 3 AND f_score >= 3 THEN 'Loyal'
        WHEN r_score >= 4                  THEN 'New or promising'
        WHEN r_score = 3                   THEN 'Needs attention'
        WHEN f_score >= 3                  THEN 'At risk'
        ELSE                                    'Hibernating'
    END AS segment
FROM scored s;


-- 4.1 Distribution of recency, frequency and monetary value ------------------

SELECT
    measure,
    round(percentile_cont(0.25) WITHIN GROUP (ORDER BY value)::numeric, 1) AS p25,
    round(percentile_cont(0.50) WITHIN GROUP (ORDER BY value)::numeric, 1) AS median,
    round(percentile_cont(0.75) WITHIN GROUP (ORDER BY value)::numeric, 1) AS p75,
    round(percentile_cont(0.95) WITHIN GROUP (ORDER BY value)::numeric, 1) AS p95,
    round(avg(value), 1)                                                   AS mean,
    round(max(value), 1)                                                   AS max
FROM (
    SELECT 'recency_days' AS measure, recency_days::numeric AS value FROM customer_rfm
    UNION ALL SELECT 'frequency', frequency FROM customer_rfm
    UNION ALL SELECT 'monetary',  monetary  FROM customer_rfm
) v
GROUP BY measure
ORDER BY measure;


-- 4.2 Segment summary --------------------------------------------------------

SELECT
    segment,
    count(*)                                                       AS customers,
    round(100.0 * count(*) / sum(count(*)) OVER (), 1)             AS pct_of_customers,
    round(sum(monetary))                                           AS net_sales,
    round(100 * sum(monetary) / sum(sum(monetary)) OVER (), 1)     AS pct_of_net_sales,
    percentile_cont(0.5) WITHIN GROUP (ORDER BY recency_days)      AS median_recency_days,
    percentile_cont(0.5) WITHIN GROUP (ORDER BY frequency)         AS median_orders,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY monetary)::numeric) AS median_net_sales
FROM customer_rfm
GROUP BY segment
ORDER BY sum(monetary) DESC;


-- 4.3 Recency × frequency grid -----------------------------------------------
-- Customer counts for each score pair: the input to the segment map.

SELECT
    r_score,
    count(*) FILTER (WHERE f_score = 1) AS f1,
    count(*) FILTER (WHERE f_score = 2) AS f2,
    count(*) FILTER (WHERE f_score = 3) AS f3,
    count(*) FILTER (WHERE f_score = 4) AS f4,
    count(*) FILTER (WHERE f_score = 5) AS f5
FROM customer_rfm
GROUP BY r_score
ORDER BY r_score DESC;


-- 4.4 Revenue concentration across customers ---------------------------------

WITH ranked AS (
    SELECT
        monetary,
        row_number() OVER (ORDER BY monetary DESC) AS customer_rank,
        count(*) OVER ()                           AS customer_count,
        sum(monetary) OVER ()                      AS total
    FROM customer_rfm
)
SELECT
    max(customer_count)                                                                           AS customers,
    round(100 * sum(monetary) FILTER (WHERE customer_rank <= 10) / max(total), 1)                 AS pct_from_top_10,
    round(100 * sum(monetary) FILTER (WHERE customer_rank <= 0.01 * customer_count) / max(total), 1) AS pct_from_top_1pct,
    round(100 * sum(monetary) FILTER (WHERE customer_rank <= 0.10 * customer_count) / max(total), 1) AS pct_from_top_10pct,
    round(100 * sum(monetary) FILTER (WHERE customer_rank <= 0.20 * customer_count) / max(total), 1) AS pct_from_top_20pct,
    round(100 * sum(monetary) FILTER (WHERE customer_rank > 0.50 * customer_count) / max(total), 1)  AS pct_from_bottom_50pct
FROM ranked;


-- 4.5 Segments by market -----------------------------------------------------
-- Uses each customer's primary country (DQ-12).

SELECT
    r.segment,
    count(*) FILTER (WHERE c.market = 'United Kingdom')                     AS uk_customers,
    count(*) FILTER (WHERE c.market = 'International')                      AS international_customers,
    round(100.0 * count(*) FILTER (WHERE c.market = 'International') / count(*), 1) AS pct_international,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY r.monetary)
          FILTER (WHERE c.market = 'United Kingdom')::numeric)              AS median_net_sales_uk,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY r.monetary)
          FILTER (WHERE c.market = 'International')::numeric)               AS median_net_sales_international
FROM customer_rfm r
JOIN mart.dim_customer dc USING (customer_key)
JOIN mart.dim_country c ON c.country_key = dc.primary_country_key
GROUP BY r.segment
ORDER BY sum(r.monetary) DESC;
