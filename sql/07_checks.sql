-- =====================================================================
-- 07. Контрольные проверки (каждая строка: check / result / details)
-- =====================================================================

\echo '=== Row counts ==='
SELECT 'stg.customers' t, count(*) FROM stg.customers
UNION ALL SELECT 'stg.channels', count(*) FROM stg.channels
UNION ALL SELECT 'stg.campaigns', count(*) FROM stg.campaigns
UNION ALL SELECT 'stg.orders', count(*) FROM stg.orders
UNION ALL SELECT 'stg.order_items', count(*) FROM stg.order_items
UNION ALL SELECT 'stg.campaign_daily_spend', count(*) FROM stg.campaign_daily_spend
UNION ALL SELECT 'dds.dim_customers', count(*) FROM dds.dim_customers
UNION ALL SELECT 'dds.dim_channels', count(*) FROM dds.dim_channels
UNION ALL SELECT 'dds.dim_campaigns', count(*) FROM dds.dim_campaigns
UNION ALL SELECT 'dds.fact_orders', count(*) FROM dds.fact_orders
UNION ALL SELECT 'dds.fact_order_items', count(*) FROM dds.fact_order_items
UNION ALL SELECT 'dds.fact_campaign_spend', count(*) FROM dds.fact_campaign_spend
UNION ALL SELECT 'cdm.dm_sales_performance', count(*) FROM cdm.dm_sales_performance
UNION ALL SELECT 'cdm.dm_product_sales', count(*) FROM cdm.dm_product_sales;

\echo '=== Status distribution ==='
SELECT order_status, count(*), sum(order_amount) FROM dds.fact_orders GROUP BY 1 ORDER BY 1;

\echo '=== Invariant checks ==='
WITH f AS (
    SELECT count(*) AS cnt, sum(order_amount) AS amt, count(DISTINCT customer_id) AS cust
    FROM dds.fact_orders WHERE order_status = 'completed'
), m AS (
    SELECT sum(orders_count) AS cnt, sum(order_amount) AS amt, sum(new_customers) AS newc,
           sum(revenue) AS rev
    FROM cdm.dm_sales_performance
), checks AS (
    SELECT 'stg minimum volumes' AS check_name,
           (SELECT count(*) FROM stg.customers) >= 100 AND (SELECT count(*) FROM stg.channels) >= 4
       AND (SELECT count(*) FROM stg.campaigns) >= 10 AND (SELECT count(*) FROM stg.orders) >= 600
       AND (SELECT count(*) FROM stg.order_items) >= 2000 AS ok,
           '' AS details
    UNION ALL
    SELECT 'stg -> dds: no lost orders',
           (SELECT count(*) FROM stg.orders) = (SELECT count(*) FROM dds.fact_orders), ''
    UNION ALL
    SELECT 'stg -> dds: no lost order items',
           (SELECT count(*) FROM stg.order_items) = (SELECT count(*) FROM dds.fact_order_items), ''
    UNION ALL
    SELECT 'fact_orders -> dim_customers: no orphans',
           NOT EXISTS (SELECT 1 FROM dds.fact_orders o LEFT JOIN dds.dim_customers d USING (customer_id)
                       WHERE d.customer_id IS NULL), ''
    UNION ALL
    SELECT 'fact_orders -> dim_campaigns: no orphans',
           NOT EXISTS (SELECT 1 FROM dds.fact_orders o LEFT JOIN dds.dim_campaigns d USING (campaign_id)
                       WHERE d.campaign_id IS NULL), ''
    UNION ALL
    SELECT 'mart orders_count = completed orders in fact',
           f.cnt = m.cnt, f.cnt || ' vs ' || m.cnt FROM f, m
    UNION ALL
    SELECT 'mart order_amount = completed amount in fact',
           f.amt = m.amt, f.amt || ' vs ' || m.amt FROM f, m
    UNION ALL
    SELECT 'mart revenue = order_amount',
           m.rev = m.amt, '' FROM m
    UNION ALL
    SELECT 'sum(new_customers) = distinct customers with completed orders',
           f.cust = m.newc, f.cust || ' vs ' || m.newc FROM f, m
    UNION ALL
    SELECT 'mart spend = fact spend',
           (SELECT sum(spend) FROM cdm.dm_sales_performance) = (SELECT sum(spend_amount) FROM dds.fact_campaign_spend), ''
    UNION ALL
    SELECT 'no negative orders_count',
           NOT EXISTS (SELECT 1 FROM cdm.dm_sales_performance WHERE orders_count < 0), ''
    UNION ALL
    SELECT 'customers_count <= orders_count',
           NOT EXISTS (SELECT 1 FROM cdm.dm_sales_performance WHERE customers_count > orders_count), ''
    UNION ALL
    SELECT 'new_customers <= customers_count',
           NOT EXISTS (SELECT 1 FROM cdm.dm_sales_performance WHERE new_customers > customers_count), ''
    UNION ALL
    SELECT 'avg_order_amount = order_amount / orders_count',
           NOT EXISTS (SELECT 1 FROM cdm.dm_sales_performance
                       WHERE orders_count > 0 AND abs(avg_order_amount - order_amount / orders_count) > 0.01), ''
    UNION ALL
    SELECT 'roi = (revenue - spend) / spend',
           NOT EXISTS (SELECT 1 FROM cdm.dm_sales_performance
                       WHERE spend > 0 AND abs(roi - (revenue - spend) / spend) > 0.0001), ''
    UNION ALL
    SELECT 'mart grain unique (report_dt, campaign_id)',
           NOT EXISTS (SELECT 1 FROM cdm.dm_sales_performance GROUP BY report_dt, campaign_id HAVING count(*) > 1), ''
    UNION ALL
    SELECT 'per-day/campaign check vs independent aggregation',
           NOT EXISTS (
               SELECT 1
               FROM (SELECT order_dt, campaign_id, count(*) c, sum(order_amount) a
                     FROM dds.fact_orders WHERE order_status = 'completed' GROUP BY 1, 2) x
               FULL JOIN (SELECT report_dt, campaign_id, orders_count c, order_amount a
                          FROM cdm.dm_sales_performance WHERE orders_count > 0) y
                 ON x.order_dt = y.report_dt AND x.campaign_id = y.campaign_id
               WHERE x.c IS DISTINCT FROM y.c OR x.a IS DISTINCT FROM y.a), ''
)
SELECT check_name, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, details
FROM checks;

\echo '=== Mart sample ==='
SELECT * FROM cdm.dm_sales_performance WHERE orders_count > 0 ORDER BY report_dt, campaign_id LIMIT 10;
