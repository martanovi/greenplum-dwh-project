-- =====================================================================
-- 04. CDM: предагрегация, витрина dm_sales_performance,
--     витрина по товарам, представления метрик
-- =====================================================================
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 4.1 Предагрегация завершённых заказов: день x кампания (CTAS).
--     new_customers: клиент считается новым в тот день и в той кампании,
--     где состоялся его ПЕРВЫЙ завершённый заказ за всю историю.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS cdm.agg_orders_campaign_day;
CREATE TABLE cdm.agg_orders_campaign_day
WITH (appendoptimized = true, orientation = column, compresstype = zstd, compresslevel = 1)
AS
SELECT o.order_dt                                               AS report_dt,
       o.campaign_id,
       count(*)                                                 AS orders_count,
       count(DISTINCT o.customer_id)                            AS customers_count,
       sum(o.order_amount)                                      AS order_amount,
       count(DISTINCT CASE WHEN o.rn = 1 THEN o.customer_id END) AS new_customers
FROM (
    SELECT f.*,
           row_number() OVER (PARTITION BY f.customer_id ORDER BY f.order_dt, f.order_id) AS rn
    FROM dds.fact_orders f
    WHERE f.order_status = 'completed'
) o
GROUP BY o.order_dt, o.campaign_id
DISTRIBUTED BY (campaign_id, report_dt);

-- ---------------------------------------------------------------------
-- 4.2 Основная витрина. Зерно: каждый активный день кампании до даты
--     среза (дни с расходами) + дни с заказами (FULL JOIN).
--     revenue = сумма завершённых заказов;
--     spend   = фактический расход кампании за день;
--     roi     = (revenue - spend) / spend.
-- ---------------------------------------------------------------------
TRUNCATE cdm.dm_sales_performance;

INSERT INTO cdm.dm_sales_performance
       (report_dt, campaign_id, campaign_name, channel_id, channel_name,
        orders_count, customers_count, order_amount, avg_order_amount, new_customers,
        campaign_budget, spend, revenue, roi, load_dt)
SELECT COALESCE(a.report_dt, s.spend_dt)                       AS report_dt,
       c.campaign_id,
       c.campaign_name,
       c.channel_id,
       ch.channel_name,
       COALESCE(a.orders_count, 0)                             AS orders_count,
       COALESCE(a.customers_count, 0)                          AS customers_count,
       COALESCE(a.order_amount, 0)                             AS order_amount,
       CASE WHEN COALESCE(a.orders_count, 0) > 0
            THEN round(a.order_amount / a.orders_count, 2) ELSE 0 END AS avg_order_amount,
       COALESCE(a.new_customers, 0)                            AS new_customers,
       c.budget                                                AS campaign_budget,
       COALESCE(s.spend_amount, 0)                             AS spend,
       COALESCE(a.order_amount, 0)                             AS revenue,
       CASE WHEN COALESCE(s.spend_amount, 0) > 0
            THEN round((COALESCE(a.order_amount, 0) - s.spend_amount) / s.spend_amount, 4)
       END                                                     AS roi,
       now()
FROM (
    SELECT campaign_id, spend_dt, sum(spend_amount) AS spend_amount
    FROM dds.fact_campaign_spend
    GROUP BY campaign_id, spend_dt
) s
FULL JOIN cdm.agg_orders_campaign_day a
       ON a.campaign_id = s.campaign_id
      AND a.report_dt   = s.spend_dt
JOIN dds.dim_campaigns c ON c.campaign_id = COALESCE(a.campaign_id, s.campaign_id)
JOIN dds.dim_channels ch ON ch.channel_id = c.channel_id;

ANALYZE cdm.agg_orders_campaign_day;
ANALYZE cdm.dm_sales_performance;

-- ---------------------------------------------------------------------
-- 4.3 Доп. витрина по товарам и категориям (месяц x товар),
--     только завершённые заказы. Join items x orders по order_id
--     (+ order_dt) — co-located и partition-wise.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS cdm.dm_product_sales;
CREATE TABLE cdm.dm_product_sales
WITH (appendoptimized = true, orientation = column, compresstype = zstd, compresslevel = 1)
AS
SELECT date_trunc('month', i.order_dt)::date AS report_month,
       i.product_id,
       i.product_name,
       i.product_category,
       count(DISTINCT i.order_id)            AS orders_count,
       sum(i.quantity)                       AS quantity,
       sum(i.item_amount)                    AS items_amount,
       round(sum(i.item_amount) / sum(i.quantity), 2) AS avg_unit_price
FROM dds.fact_order_items i
JOIN dds.fact_orders o
  ON o.order_id = i.order_id
 AND o.order_dt = i.order_dt
WHERE o.order_status = 'completed'
GROUP BY 1, 2, 3, 4
DISTRIBUTED BY (product_id);

ANALYZE cdm.dm_product_sales;

-- ---------------------------------------------------------------------
-- 4.4 Представления метрик (ROI считается по суммам, а не как среднее
--     дневных ROI).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW cdm.v_campaign_roi AS
SELECT campaign_id,
       campaign_name,
       channel_name,
       max(campaign_budget)                                            AS campaign_budget,
       sum(spend)                                                      AS spend,
       sum(revenue)                                                    AS revenue,
       sum(revenue) - sum(spend)                                       AS profit,
       round((sum(revenue) - sum(spend)) / NULLIF(sum(spend), 0), 4)  AS roi
FROM cdm.dm_sales_performance
GROUP BY campaign_id, campaign_name, channel_name;

CREATE OR REPLACE VIEW cdm.v_new_customers AS
SELECT campaign_id,
       campaign_name,
       channel_name,
       sum(new_customers)                                     AS new_customers,
       sum(orders_count)                                      AS orders_count,
       sum(spend)                                             AS spend,
       round(sum(spend) / NULLIF(sum(new_customers), 0), 2)  AS cac   -- стоимость привлечения
FROM cdm.dm_sales_performance
GROUP BY campaign_id, campaign_name, channel_name;
