-- =====================================================================
-- 05. Оптимизация: статистика, проверка распределения, планы запросов,
--     политика хранения
-- =====================================================================
\set ON_ERROR_STOP on
\timing on

-- ---------- 5.1 Статистика по всем ключевым таблицам ----------
ANALYZE stg.customers;  ANALYZE stg.channels;   ANALYZE stg.campaigns;
ANALYZE stg.orders;     ANALYZE stg.order_items; ANALYZE stg.campaign_daily_spend;
ANALYZE dds.dim_customers; ANALYZE dds.dim_channels; ANALYZE dds.dim_campaigns;
ANALYZE dds.fact_orders;   ANALYZE dds.fact_order_items; ANALYZE dds.fact_campaign_spend;
ANALYZE cdm.agg_orders_campaign_day; ANALYZE cdm.dm_sales_performance; ANALYZE cdm.dm_product_sales;

-- ---------- 5.2 Равномерность распределения по сегментам ----------
\echo '=== Rows per segment ==='
SELECT 'dds.fact_orders' AS tbl, gp_segment_id, count(*) FROM dds.fact_orders GROUP BY 2
UNION ALL
SELECT 'dds.fact_order_items', gp_segment_id, count(*) FROM dds.fact_order_items GROUP BY 2
UNION ALL
SELECT 'dds.dim_customers', gp_segment_id, count(*) FROM dds.dim_customers GROUP BY 2
UNION ALL
SELECT 'cdm.dm_sales_performance', gp_segment_id, count(*) FROM cdm.dm_sales_performance GROUP BY 2
ORDER BY 1, 2;

-- ---------- 5.3 Партиции фактов ----------
\echo '=== Partitions of dds.fact_orders ==='
SELECT c.relname AS partition_name,
       pg_get_expr(c.relpartbound, c.oid) AS bound
FROM pg_inherits i
JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'dds.fact_orders'::regclass
ORDER BY 1;

-- ---------- 5.4 Планы выполнения ----------

\echo '=== [A] Отчёт по кампаниям из витрины: двухфазная агрегация, Motion только частичных агрегатов ==='
EXPLAIN ANALYZE
SELECT campaign_id, sum(revenue), sum(spend)
FROM cdm.dm_sales_performance
GROUP BY campaign_id;

\echo '=== [B] Partition pruning: заказы за март 2025 ==='
EXPLAIN ANALYZE
SELECT count(*), sum(order_amount)
FROM dds.fact_orders
WHERE order_dt BETWEEN DATE '2025-03-01' AND DATE '2025-03-31'
  AND order_status = 'completed';

\echo '=== [B0] Для сравнения: без фильтра по дате (сканируются все партиции) ==='
EXPLAIN
SELECT count(*), sum(order_amount)
FROM dds.fact_orders
WHERE order_status = 'completed';

\echo '=== [C] Co-located join fact_orders x fact_order_items (оба DISTRIBUTED BY order_id) ==='
EXPLAIN ANALYZE
SELECT i.product_category, sum(i.item_amount)
FROM dds.fact_order_items i
JOIN dds.fact_orders o ON o.order_id = i.order_id AND o.order_dt = i.order_dt
WHERE o.order_status = 'completed'
GROUP BY i.product_category;

\echo '=== [C0] Анти-пример: те же позиции, но DISTRIBUTED RANDOMLY -> Redistribute/Broadcast Motion ==='
DROP TABLE IF EXISTS items_random;
CREATE TEMP TABLE items_random AS SELECT * FROM dds.fact_order_items DISTRIBUTED RANDOMLY;
ANALYZE items_random;
EXPLAIN ANALYZE
SELECT i.product_category, sum(i.item_amount)
FROM items_random i
JOIN dds.fact_orders o ON o.order_id = i.order_id AND o.order_dt = i.order_dt
WHERE o.order_status = 'completed'
GROUP BY i.product_category;

\echo '=== [D] Join факта с реплицированными измерениями (без Motion) ==='
EXPLAIN
SELECT ch.channel_name, count(*), sum(o.order_amount)
FROM dds.fact_orders o
JOIN dds.dim_campaigns c ON c.campaign_id = o.campaign_id
JOIN dds.dim_channels ch ON ch.channel_id = c.channel_id
WHERE o.order_status = 'completed'
GROUP BY ch.channel_name;

\echo '=== [E] Предагрегация: отчёт по кампаниям из сырых фактов vs из витрины ==='
EXPLAIN ANALYZE
SELECT campaign_id, count(*), sum(order_amount)
FROM dds.fact_orders
WHERE order_status = 'completed'
GROUP BY campaign_id;

EXPLAIN ANALYZE
SELECT campaign_id, sum(orders_count), sum(order_amount)
FROM cdm.dm_sales_performance
GROUP BY campaign_id;

\timing off

-- ---------- 5.5 Политика хранения: удаление устаревших партиций ----------
-- Удаляет (или в режиме dry-run только показывает) месячные партиции,
-- целиком лежащие раньше чем keep_months месяцев от текущей даты.
-- DEFAULT-партиция не трогается. Удаление партиции — мгновенная
-- метаоперация, в отличие от DELETE по AO-таблице.
CREATE OR REPLACE FUNCTION dds.purge_old_partitions(
    p_table       regclass,
    p_keep_months integer,
    p_dry_run     boolean DEFAULT true)
RETURNS TABLE (partition_name text, upper_bound date, action text)
LANGUAGE plpgsql AS $$
DECLARE
    r        record;
    v_cutoff date := (date_trunc('month', current_date) - make_interval(months => p_keep_months))::date;
BEGIN
    FOR r IN
        SELECT c.oid::regclass AS part,
               substring(pg_get_expr(c.relpartbound, c.oid) FROM 'TO \(''([0-9-]+)''\)')::date AS ub
        FROM pg_inherits i
        JOIN pg_class c ON c.oid = i.inhrelid
        WHERE i.inhparent = p_table
          AND pg_get_expr(c.relpartbound, c.oid) <> 'DEFAULT'
    LOOP
        IF r.ub IS NOT NULL AND r.ub <= v_cutoff THEN
            partition_name := r.part::text;
            upper_bound    := r.ub;
            IF p_dry_run THEN
                action := 'would drop';
            ELSE
                EXECUTE format('ALTER TABLE %s DETACH PARTITION %s', p_table, r.part);
                EXECUTE format('DROP TABLE %s', r.part);
                action := 'dropped';
            END IF;
            RETURN NEXT;
        END IF;
    END LOOP;
END;
$$;

\echo '=== Retention dry-run: хранить 12 месяцев (ничего не удаляется) ==='
SELECT * FROM dds.purge_old_partitions('dds.fact_orders', 12, true) ORDER BY upper_bound;
