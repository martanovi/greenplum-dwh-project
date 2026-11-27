-- =====================================================================
-- 03. Загрузка DDS из STG (INSERT ... SELECT, полная перезаливка)
-- =====================================================================
\set ON_ERROR_STOP on

TRUNCATE dds.dim_customers, dds.dim_channels, dds.dim_campaigns,
         dds.fact_orders, dds.fact_order_items, dds.fact_campaign_spend;

-- ---------- Измерения ----------
INSERT INTO dds.dim_customers
       (customer_id, customer_name, signup_dt, region, customer_segment, load_dt, load_src)
SELECT DISTINCT customer_id, customer_name, signup_dt, region, customer_segment,
       now(), 'stg.customers'
FROM stg.customers;

INSERT INTO dds.dim_channels (channel_id, channel_name, channel_type, load_dt, load_src)
SELECT DISTINCT channel_id, channel_name, channel_type, now(), 'stg.channels'
FROM stg.channels;

INSERT INTO dds.dim_campaigns
       (campaign_id, campaign_name, channel_id, start_dt, end_dt, duration_days, budget, load_dt, load_src)
SELECT DISTINCT campaign_id, campaign_name, channel_id, start_dt, end_dt,
       end_dt - start_dt + 1, budget, now(), 'stg.campaigns'
FROM stg.campaigns;

-- ---------- Факты ----------
-- channel_id денормализуется из кампании (dim_campaigns реплицирована,
-- join идёт локально). LEFT JOIN — чтобы не потерять заказ, если
-- кампании вдруг нет в справочнике (контроль в 07_checks.sql).
INSERT INTO dds.fact_orders
       (order_id, order_dt, customer_id, campaign_id, channel_id,
        order_amount, order_status, load_dt, load_src)
SELECT o.order_id, o.order_dt, o.customer_id, o.campaign_id, c.channel_id,
       o.order_amount, lower(trim(o.order_status)), now(), 'stg.orders'
FROM stg.orders o
LEFT JOIN dds.dim_campaigns c ON c.campaign_id = o.campaign_id;

-- stg.orders и stg.order_items распределены по order_id -> join локальный.
INSERT INTO dds.fact_order_items
       (order_item_id, order_id, order_dt, product_id, product_name, product_category,
        quantity, price, item_amount, load_dt, load_src)
SELECT i.order_item_id, i.order_id, o.order_dt, i.product_id, i.product_name,
       split_part(i.product_name, ' ', 1),
       i.quantity, i.price, round(i.quantity * i.price, 2), now(), 'stg.order_items'
FROM stg.order_items i
JOIN stg.orders o ON o.order_id = i.order_id;

INSERT INTO dds.fact_campaign_spend (campaign_id, spend_dt, spend_amount, load_dt, load_src)
SELECT campaign_id, spend_dt, spend_amount, now(), 'stg.campaign_daily_spend'
FROM stg.campaign_daily_spend;

ANALYZE dds.dim_customers;
ANALYZE dds.dim_channels;
ANALYZE dds.dim_campaigns;
ANALYZE dds.fact_orders;
ANALYZE dds.fact_order_items;
ANALYZE dds.fact_campaign_spend;
