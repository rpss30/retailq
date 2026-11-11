-- Q2. Which products and countries contribute most to sales?
--
-- Products and countries are ranked on net sales, so that large order-and-
-- reversal pairs (DQ-14) cancel out. Gross sales and returns and cancellations
-- are shown alongside. Covers the whole period, including December 2011.
--
-- Run: psql -d retailq -f sql/analysis/02_products_countries.sql


-- 2.1 Top 20 products by net sales ------------------------------------------

WITH product_sales AS (
    SELECT
        p.stock_code,
        p.product_description,
        sum(f.line_value) FILTER (WHERE f.line_type = 'sale')             AS gross_sales,
        coalesce(sum(f.line_value) FILTER (WHERE f.line_type = 'return'), 0) AS returns_and_cancellations,
        sum(f.line_value)                                                 AS net_sales,
        sum(f.quantity) FILTER (WHERE f.line_type = 'sale')               AS units_sold,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale')  AS orders
    FROM mart.fact_sales f
    JOIN mart.dim_product p USING (product_key)
    GROUP BY p.stock_code, p.product_description
)
SELECT
    rank() OVER (ORDER BY net_sales DESC)                         AS rank,
    stock_code,
    product_description,
    round(net_sales)                                              AS net_sales,
    round(gross_sales)                                            AS gross_sales,
    round(returns_and_cancellations)                              AS returns_and_cancellations,
    units_sold,
    orders,
    round(100 * net_sales / sum(net_sales) OVER (), 2)            AS pct_of_net_sales
FROM product_sales
ORDER BY net_sales DESC
LIMIT 20;


-- 2.2 Revenue concentration across products (Pareto) ------------------------
-- Products sorted by net sales; cumulative share shows how few products carry
-- most of the revenue. Products with zero or negative net sales sit at the end.

WITH product_sales AS (
    SELECT product_key, sum(line_value) AS net_sales
    FROM mart.fact_sales
    GROUP BY product_key
),
ranked AS (
    SELECT
        net_sales,
        row_number() OVER (ORDER BY net_sales DESC)                           AS product_rank,
        count(*) OVER ()                                                      AS product_count,
        sum(net_sales) OVER (ORDER BY net_sales DESC ROWS UNBOUNDED PRECEDING)
            / sum(net_sales) OVER ()                                          AS cumulative_share
    FROM product_sales
)
SELECT
    max(product_count)                                                        AS products,
    round(100 * max(cumulative_share) FILTER (WHERE product_rank <= 0.2 * product_count), 1)
                                                                              AS pct_sales_from_top_20pct_products,
    min(product_rank) FILTER (WHERE cumulative_share >= 0.5)                  AS products_for_50pct_of_sales,
    min(product_rank) FILTER (WHERE cumulative_share >= 0.8)                  AS products_for_80pct_of_sales,
    round(100.0 * min(product_rank) FILTER (WHERE cumulative_share >= 0.8) / max(product_count), 1)
                                                                              AS pct_of_products_for_80pct_of_sales,
    count(*) FILTER (WHERE net_sales <= 0)                                    AS products_with_zero_or_negative_net_sales
FROM ranked;


-- 2.3 The long tail: products grouped into net-sales deciles -----------------
-- Decile 1 holds the top 10% of products by net sales.

WITH product_sales AS (
    SELECT
        product_key,
        sum(line_value)                                                  AS net_sales,
        count(DISTINCT invoice_no) FILTER (WHERE line_type = 'sale')     AS orders
    FROM mart.fact_sales
    GROUP BY product_key
),
deciles AS (
    SELECT *, ntile(10) OVER (ORDER BY net_sales DESC) AS decile
    FROM product_sales
)
SELECT
    decile,
    count(*)                                                       AS products,
    round(min(net_sales))                                          AS min_net_sales,
    round(max(net_sales))                                          AS max_net_sales,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY orders)::numeric) AS median_orders_per_product,
    round(100 * sum(net_sales) / sum(sum(net_sales)) OVER (), 1)   AS pct_of_net_sales
FROM deciles
GROUP BY decile
ORDER BY decile;


-- 2.4 Lowest-performing established products ---------------------------------
-- Products ordered at least 20 times (so they had a real chance to sell) but
-- with the lowest net sales. Returns are shown because some are pulled down by them.

WITH product_sales AS (
    SELECT
        p.stock_code,
        p.product_description,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale')   AS orders,
        sum(f.line_value) FILTER (WHERE f.line_type = 'sale')              AS gross_sales,
        coalesce(sum(f.line_value) FILTER (WHERE f.line_type = 'return'), 0) AS returns_and_cancellations,
        sum(f.line_value)                                                  AS net_sales,
        max(f.invoice_timestamp) FILTER (WHERE f.line_type = 'sale')::date AS last_sold
    FROM mart.fact_sales f
    JOIN mart.dim_product p USING (product_key)
    GROUP BY p.stock_code, p.product_description
)
SELECT
    stock_code,
    product_description,
    orders,
    round(gross_sales, 2)                AS gross_sales,
    round(returns_and_cancellations, 2)  AS returns_and_cancellations,
    round(net_sales, 2)                  AS net_sales,
    last_sold
FROM product_sales
WHERE orders >= 20
ORDER BY net_sales
LIMIT 15;


-- 2.5 Net sales by country --------------------------------------------------

WITH country_sales AS (
    SELECT
        c.country_name,
        c.market,
        sum(f.line_value) FILTER (WHERE f.line_type = 'sale')               AS gross_sales,
        sum(f.line_value)                                                   AS net_sales,
        count(DISTINCT f.invoice_no) FILTER (WHERE f.line_type = 'sale')    AS orders,
        count(DISTINCT f.customer_key) FILTER (WHERE f.line_type = 'sale')  AS customers
    FROM mart.fact_sales f
    JOIN mart.dim_country c USING (country_key)
    GROUP BY c.country_name, c.market
)
SELECT
    rank() OVER (ORDER BY net_sales DESC)                 AS rank,
    country_name,
    round(net_sales)                                      AS net_sales,
    round(100 * net_sales / sum(net_sales) OVER (), 2)    AS pct_of_net_sales,
    orders,
    customers,
    round(gross_sales / orders, 2)                        AS avg_order_value
FROM country_sales
ORDER BY net_sales DESC
LIMIT 15;


-- 2.6 United Kingdom vs international, by 12-month period --------------------
-- Same two complete periods as 1.3; the partial December 2011 is excluded.

WITH periods AS (
    SELECT
        CASE WHEN d.full_date < DATE '2010-12-01' THEN 'Dec 2009 – Nov 2010'
             ELSE 'Dec 2010 – Nov 2011' END  AS period,
        c.market,
        f.line_value, f.line_type, f.invoice_no, f.customer_key
    FROM mart.fact_sales f
    JOIN mart.dim_date d    USING (date_key)
    JOIN mart.dim_country c USING (country_key)
    WHERE NOT d.is_partial_month
)
SELECT
    period,
    market,
    round(sum(line_value))                                                   AS net_sales,
    round(100 * sum(line_value) / sum(sum(line_value)) OVER (PARTITION BY period), 1) AS pct_of_period,
    count(DISTINCT invoice_no) FILTER (WHERE line_type = 'sale')             AS orders,
    round(sum(line_value) FILTER (WHERE line_type = 'sale')
          / count(DISTINCT invoice_no) FILTER (WHERE line_type = 'sale'), 2) AS avg_order_value,
    count(DISTINCT customer_key) FILTER (WHERE line_type = 'sale')           AS customers
FROM periods
GROUP BY period, market
ORDER BY period, market DESC;


-- 2.7 Seasonal product mix --------------------------------------------------
-- Share of each product's net sales that falls in the September–November peak,
-- for products with at least £10,000 net sales. Only products sold in at least
-- 12 different months are included, so a product launched in the autumn is not
-- mistaken for a seasonal one.

WITH product_season AS (
    SELECT
        p.stock_code,
        p.product_description,
        sum(f.line_value)                                                  AS net_sales,
        coalesce(sum(f.line_value) FILTER (WHERE d.month_number IN (9, 10, 11)), 0) AS peak_net_sales,
        count(DISTINCT d.month_start)                                      AS months_sold
    FROM mart.fact_sales f
    JOIN mart.dim_product p USING (product_key)
    JOIN mart.dim_date d    USING (date_key)
    WHERE NOT d.is_partial_month
    GROUP BY p.stock_code, p.product_description
)
SELECT
    stock_code,
    product_description,
    round(net_sales)                                    AS net_sales,
    months_sold,
    round(100 * peak_net_sales / net_sales, 1)          AS pct_in_sep_to_nov
FROM product_season
WHERE net_sales >= 10000 AND months_sold >= 12
ORDER BY peak_net_sales / net_sales DESC
LIMIT 15;
