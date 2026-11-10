-- Dimensions for the star schema. Built only from lines that feed metrics
-- (include_in_sales or include_in_returns), so every dimension row is used.

DROP SCHEMA IF EXISTS mart CASCADE;
CREATE SCHEMA mart;

-- dim_date: one row per calendar day. Covers whole months, from the first month
-- of data to the end of the last, so time-intelligence functions have a
-- contiguous calendar. December 2011 is flagged as partial (data ends on the 9th).
CREATE TABLE mart.dim_date (
    date_key         integer  PRIMARY KEY,            -- yyyymmdd
    full_date        date     NOT NULL UNIQUE,
    year             smallint NOT NULL,
    quarter          smallint NOT NULL,
    quarter_label    text     NOT NULL,               -- e.g. 2010 Q4
    month_number     smallint NOT NULL,
    month_name       text     NOT NULL,
    month_start      date     NOT NULL,
    year_month       text     NOT NULL,               -- e.g. 2010-11
    iso_week         smallint NOT NULL,
    day_of_week      smallint NOT NULL,               -- 1 = Monday
    day_name         text     NOT NULL,
    is_weekend       boolean  NOT NULL,
    is_partial_month boolean  NOT NULL
);

INSERT INTO mart.dim_date
SELECT
    to_char(d, 'YYYYMMDD')::integer,
    d,
    extract(year FROM d),
    extract(quarter FROM d),
    to_char(d, 'YYYY "Q"Q'),
    extract(month FROM d),
    to_char(d, 'FMMonth'),
    date_trunc('month', d)::date,
    to_char(d, 'YYYY-MM'),
    extract(week FROM d),
    extract(isodow FROM d),
    to_char(d, 'FMDay'),
    extract(isodow FROM d) IN (6, 7),
    date_trunc('month', d) = DATE '2011-12-01'
FROM generate_series(
    (SELECT date_trunc('month', min(invoice_date)) FROM staging.transactions),
    (SELECT date_trunc('month', max(invoice_date)) + interval '1 month - 1 day' FROM staging.transactions),
    interval '1 day'
) AS g(d);

-- dim_country: one row per standardised country label.
CREATE TABLE mart.dim_country (
    country_key  smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    country_name text NOT NULL UNIQUE,
    market       text NOT NULL CHECK (market IN ('United Kingdom', 'International'))
);

INSERT INTO mart.dim_country (country_name, market)
SELECT DISTINCT
    country,
    CASE WHEN country = 'United Kingdom' THEN 'United Kingdom' ELSE 'International' END
FROM staging.transactions
WHERE include_in_sales OR include_in_returns
ORDER BY country;

-- dim_product: one row per stock code, with its canonical description (DQ-08).
CREATE TABLE mart.dim_product (
    product_key         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    stock_code          text NOT NULL UNIQUE,
    product_description text NOT NULL
);

INSERT INTO mart.dim_product (stock_code, product_description)
SELECT DISTINCT stock_code, product_description
FROM staging.transactions
WHERE include_in_sales OR include_in_returns
ORDER BY stock_code;

-- dim_customer: one row per identified customer.
--   primary_country_key: country of the customer's most frequent lines (DQ-12);
--     ties go to the country of their most recent line.
--   first_purchase_date: date of the first sale line in the data. NULL for
--     customers who only appear on returns (their purchase predates the data).
CREATE TABLE mart.dim_customer (
    customer_key         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id          text     NOT NULL UNIQUE,
    primary_country_key  smallint NOT NULL REFERENCES mart.dim_country (country_key),
    first_purchase_date  date,
    first_purchase_month date
);

WITH customer_lines AS (
    SELECT customer_id, country, invoice_date, include_in_sales
    FROM staging.transactions
    WHERE (include_in_sales OR include_in_returns) AND customer_id IS NOT NULL
),
country_rank AS (
    SELECT
        customer_id,
        country,
        row_number() OVER (
            PARTITION BY customer_id
            ORDER BY count(*) DESC, max(invoice_date) DESC, country
        ) AS rn
    FROM customer_lines
    GROUP BY customer_id, country
),
first_purchase AS (
    SELECT customer_id, min(invoice_date)::date AS first_purchase_date
    FROM customer_lines
    WHERE include_in_sales
    GROUP BY customer_id
)
INSERT INTO mart.dim_customer (customer_id, primary_country_key, first_purchase_date, first_purchase_month)
SELECT
    cr.customer_id,
    dc.country_key,
    fp.first_purchase_date,
    date_trunc('month', fp.first_purchase_date)::date
FROM country_rank cr
JOIN mart.dim_country dc ON dc.country_name = cr.country
LEFT JOIN first_purchase fp ON fp.customer_id = cr.customer_id
WHERE cr.rn = 1
ORDER BY cr.customer_id;
