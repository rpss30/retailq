-- Quality checks for the star schema. Expected totals come from the headline
-- table in docs/data_quality_log.md. Any failed check raises an error.

CREATE TEMP TABLE check_results AS
WITH staged AS (
    SELECT
        count(*)                                                    AS all_rows,
        count(*) FILTER (WHERE include_in_sales OR include_in_returns) AS included_rows,
        count(*) FILTER (WHERE (include_in_sales OR include_in_returns)
                           AND customer_id IS NULL)                 AS included_without_customer
    FROM staging.transactions
),
fact AS (
    SELECT
        count(*)                                              AS all_rows,
        count(*) FILTER (WHERE line_type = 'sale')            AS sale_lines,
        sum(line_value) FILTER (WHERE line_type = 'sale')     AS gross_sales,
        sum(line_value) FILTER (WHERE line_type = 'return')   AS returns_value,
        sum(line_value)                                       AS net_sales,
        count(*) FILTER (WHERE customer_key IS NULL)          AS without_customer,
        -- checked on quantity, not line_value: a few lines priced below one
        -- penny (PADS at 0.001) round to a line value of 0.00
        count(*) FILTER (WHERE unit_price <= 0
                            OR (line_type = 'sale' AND quantity <= 0)
                            OR (line_type = 'return' AND quantity >= 0)) AS wrong_sign
    FROM mart.fact_sales
)
SELECT check_name, expected::text, actual::text, expected = actual AS passed
FROM (
    SELECT 'staging rows match clean file'     AS check_name, 1033036::numeric AS expected, s.all_rows::numeric AS actual FROM staged s
    UNION ALL SELECT 'fact rows match included staging rows', s.included_rows, f.all_rows FROM staged s, fact f
    UNION ALL SELECT 'sale lines',                        1003357,      f.sale_lines    FROM fact f
    UNION ALL SELECT 'gross sales (GBP)',                 19643861.62,  f.gross_sales   FROM fact f
    UNION ALL SELECT 'returns (GBP)',                     -716462.57,   f.returns_value FROM fact f
    UNION ALL SELECT 'net sales (GBP)',                   18927399.05,  f.net_sales     FROM fact f
    UNION ALL SELECT 'lines without customer match staging', s.included_without_customer, f.without_customer FROM staged s, fact f
    UNION ALL SELECT 'lines with wrong quantity sign or price', 0,          f.wrong_sign    FROM fact f
    UNION ALL SELECT 'customers in dim match staging',
        (SELECT count(DISTINCT customer_id) FROM staging.transactions
          WHERE (include_in_sales OR include_in_returns) AND customer_id IS NOT NULL),
        (SELECT count(*) FROM mart.dim_customer)
    UNION ALL SELECT 'products in dim match staging',
        (SELECT count(DISTINCT stock_code) FROM staging.transactions
          WHERE include_in_sales OR include_in_returns),
        (SELECT count(*) FROM mart.dim_product)
    UNION ALL SELECT 'fact dates outside dim_date', 0,
        (SELECT count(*) FROM mart.fact_sales f LEFT JOIN mart.dim_date d USING (date_key) WHERE d.date_key IS NULL)
) checks;

SELECT check_name, expected, actual, CASE WHEN passed THEN 'PASS' ELSE 'FAIL' END AS result
FROM check_results;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM check_results WHERE NOT passed) THEN
        RAISE EXCEPTION 'quality checks failed';
    END IF;
END $$;
