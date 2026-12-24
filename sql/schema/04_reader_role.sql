-- Read-only role for the MCP server. It can read the five mart tables and
-- nothing else; anything not granted here is refused.
-- Runs on every build because rebuilding mart drops the tables and their grants.

-- Roles belong to the whole server, not one database, so this one survives a
-- rebuild. Create it only if it is missing.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'retailq_reader') THEN
        CREATE ROLE retailq_reader LOGIN;
    END IF;
END
$$;

-- :"DBNAME" is filled in by psql with the database being built.
GRANT CONNECT ON DATABASE :"DBNAME" TO retailq_reader;
GRANT USAGE ON SCHEMA mart TO retailq_reader;
GRANT SELECT ON
    mart.fact_sales,
    mart.dim_date,
    mart.dim_product,
    mart.dim_customer,
    mart.dim_country
TO retailq_reader;
