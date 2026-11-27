-- =====================================================================
-- 06. Бизнес-отчёты (все строятся по витрине cdm.dm_sales_performance)
--     ROI везде считается по суммам: (sum(revenue) - sum(spend)) / sum(spend)
-- =====================================================================

-- ---------- Отчёт 1. Топ кампаний по ROI ----------
\echo '=== 1. Top campaigns by ROI ==='
SELECT campaign_id,
       campaign_name,
       channel_name,
       sum(orders_count)                                               AS orders,
       sum(revenue)                                                    AS revenue,
       sum(spend)                                                      AS spend,
       sum(revenue) - sum(spend)                                       AS profit,
       round((sum(revenue) - sum(spend)) / NULLIF(sum(spend), 0), 4)  AS roi,
       rank() OVER (ORDER BY (sum(revenue) - sum(spend)) / NULLIF(sum(spend), 0) DESC) AS roi_rank
FROM cdm.dm_sales_performance
GROUP BY campaign_id, campaign_name, channel_name
ORDER BY roi DESC
LIMIT 10;

-- ---------- Отчёт 2. Фактические затраты vs бюджет ----------
\echo '=== 2. Spend vs budget ==='
SELECT campaign_id,
       campaign_name,
       min(report_dt)                                               AS first_dt,
       max(report_dt)                                               AS last_dt,
       max(campaign_budget)                                         AS budget,
       sum(spend)                                                   AS actual_spend,
       sum(spend) - max(campaign_budget)                            AS variance,
       round(100.0 * sum(spend) / NULLIF(max(campaign_budget), 0), 1) AS budget_used_pct,
       CASE WHEN sum(spend) > max(campaign_budget) THEN 'OVER BUDGET'
            WHEN sum(spend) >= 0.9 * max(campaign_budget) THEN 'ON TRACK'
            ELSE 'UNDER SPENT / RUNNING' END                        AS status
FROM cdm.dm_sales_performance
GROUP BY campaign_id, campaign_name
ORDER BY budget_used_pct DESC;

-- ---------- Отчёт 3. Новые клиенты по кампаниям ----------
\echo '=== 3. New customers by campaign ==='
SELECT campaign_id,
       campaign_name,
       channel_name,
       sum(new_customers)                                          AS new_customers,
       sum(orders_count)                                           AS completed_orders,
       round(100.0 * sum(new_customers) / NULLIF(sum(orders_count), 0), 1) AS new_cust_share_pct,
       sum(spend)                                                  AS spend,
       round(sum(spend) / NULLIF(sum(new_customers), 0), 2)       AS cost_per_new_customer
FROM cdm.dm_sales_performance
GROUP BY campaign_id, campaign_name, channel_name
ORDER BY new_customers DESC, cost_per_new_customer;

-- ---------- Отчёт 4. Рекламные каналы ----------
\echo '=== 4. Channels ==='
SELECT channel_id,
       channel_name,
       count(DISTINCT campaign_id)                                     AS campaigns,
       sum(orders_count)                                               AS orders,
       sum(new_customers)                                              AS new_customers,
       sum(revenue)                                                    AS revenue,
       sum(spend)                                                      AS spend,
       round(sum(revenue) / NULLIF(sum(orders_count), 0), 2)          AS avg_order_amount,
       round((sum(revenue) - sum(spend)) / NULLIF(sum(spend), 0), 4)  AS roi,
       round(100.0 * sum(revenue) / sum(sum(revenue)) OVER (), 1)     AS revenue_share_pct
FROM cdm.dm_sales_performance
GROUP BY channel_id, channel_name
ORDER BY revenue DESC;

-- ---------- Доп. отчёт 5. Динамика по месяцам ----------
\echo '=== 5. Monthly trend ==='
SELECT date_trunc('month', report_dt)::date                            AS month,
       sum(orders_count)                                               AS orders,
       sum(new_customers)                                              AS new_customers,
       sum(revenue)                                                    AS revenue,
       sum(spend)                                                      AS spend,
       round((sum(revenue) - sum(spend)) / NULLIF(sum(spend), 0), 4)  AS roi
FROM cdm.dm_sales_performance
GROUP BY 1
ORDER BY 1;

-- ---------- Доп. отчёт 6. Категории товаров ----------
\echo '=== 6. Product categories ==='
SELECT product_category,
       sum(orders_count) AS orders_with_category,
       sum(quantity)     AS units,
       sum(items_amount) AS items_amount
FROM cdm.dm_product_sales
GROUP BY product_category
ORDER BY items_amount DESC;
