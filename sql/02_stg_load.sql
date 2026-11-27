-- =====================================================================
-- 02. Генерация данных в STG (generate_series + random() + CASE)
--     Дата среза данных (as-of): 2025-12-31.
-- =====================================================================
\set ON_ERROR_STOP on

SELECT setseed(0.42);

TRUNCATE stg.customers, stg.channels, stg.campaigns, stg.orders,
         stg.order_items, stg.campaign_daily_spend;

-- ---------- Клиенты: 100 ----------
INSERT INTO stg.customers (customer_id, customer_name, signup_dt, region, customer_segment)
SELECT g,
       'Customer ' || lpad(g::text, 4, '0'),
       DATE '2024-01-01' + floor(random() * 366)::int,          -- регистрация в 2024 г.
       CASE floor(random() * 5)::int
            WHEN 0 THEN 'Moscow'
            WHEN 1 THEN 'Saint Petersburg'
            WHEN 2 THEN 'Kazan'
            WHEN 3 THEN 'Novosibirsk'
            ELSE        'Yekaterinburg'
       END,
       CASE WHEN r < 0.55 THEN 'B2C'
            WHEN r < 0.85 THEN 'B2B'
            ELSE               'VIP'
       END
FROM (SELECT g, random() AS r FROM generate_series(1, 100) AS g) s;

-- ---------- Каналы: 4 ----------
INSERT INTO stg.channels (channel_id, channel_name, channel_type)
SELECT g,
       CASE g WHEN 1 THEN 'Paid Search' WHEN 2 THEN 'Social Media'
              WHEN 3 THEN 'Email'       ELSE        'Display Ads' END,
       CASE g WHEN 3 THEN 'owned' ELSE 'paid' END
FROM generate_series(1, 4) AS g;

-- ---------- Кампании: 10 ----------
-- Старты разнесены по году, длительность 45..120 дней; последние
-- кампании заканчиваются уже в 2026 г. (на дату среза ещё идут).
INSERT INTO stg.campaigns (campaign_id, campaign_name, channel_id, start_dt, end_dt, budget)
SELECT g,
       'CMP-' || lpad(g::text, 2, '0') || ' ' ||
       CASE (g - 1) % 4 WHEN 0 THEN 'Search Boost' WHEN 1 THEN 'Social Reach'
                        WHEN 2 THEN 'Email Retention' ELSE 'Display Awareness' END,
       (g - 1) % 4 + 1,
       start_dt,
       start_dt + duration - 1,
       round((150000 + random() * 300000)::numeric, -3)
FROM (
    SELECT g,
           DATE '2025-01-01' + (g - 1) * 33 + floor(random() * 10)::int AS start_dt,
           45 + floor(random() * 76)::int                               AS duration
    FROM generate_series(1, 10) AS g
) s;

-- ---------- Заказы: 600 ----------
-- Кампания назначается по кругу, дата заказа — случайный день внутри
-- активного периода кампании (не позже даты среза).
INSERT INTO stg.orders (order_id, order_dt, customer_id, campaign_id, order_amount, order_status)
SELECT s.g,
       c.start_dt + floor(s.r_dt * (LEAST(c.end_dt, DATE '2025-12-31') - c.start_dt + 1))::int,
       1 + floor(s.r_cust * 100)::int,
       c.campaign_id,
       round((500 + s.r_amt * 14500)::numeric, 2),
       CASE WHEN s.r_st < 0.70 THEN 'completed'
            WHEN s.r_st < 0.85 THEN 'cancelled'
            ELSE                    'returned'
       END
FROM (
    SELECT g, random() AS r_dt, random() AS r_cust, random() AS r_amt, random() AS r_st
    FROM generate_series(1, 600) AS g
) s
JOIN stg.campaigns c ON c.campaign_id = 1 + (s.g % 10);

-- ---------- Позиции заказов: 2000 ----------
-- Первые 600 позиций гарантируют хотя бы одну позицию на каждый заказ,
-- остальные 1400 распределяются по заказам случайно.
INSERT INTO stg.order_items (order_item_id, order_id, product_id, product_name, quantity, price)
SELECT g,
       CASE WHEN g <= 600 THEN g ELSE 1 + floor(r_ord * 600)::int END,
       product_id,
       CASE product_id % 5
            WHEN 0 THEN 'Electronics' WHEN 1 THEN 'Home'
            WHEN 2 THEN 'Beauty'      WHEN 3 THEN 'Sports'
            ELSE        'Books'
       END || ' item #' || lpad(product_id::text, 2, '0'),
       1 + floor(r_qty * 5)::int,
       round((100 + r_price * 4900)::numeric, 2)
FROM (
    SELECT g, random() AS r_ord, 1 + floor(random() * 50)::int AS product_id,
           random() AS r_qty, random() AS r_price
    FROM generate_series(1, 2000) AS g
) s;

-- ---------- Ежедневные расходы кампаний ----------
-- План = budget / длительность; факт = план * коэффициент темпа кампании
-- (0.80..1.20) * дневной шум (0.70..1.30). Только дни до даты среза.
INSERT INTO stg.campaign_daily_spend (campaign_id, spend_dt, spend_amount)
SELECT c.campaign_id,
       d::date,
       round((c.budget / (c.end_dt - c.start_dt + 1))
             * (0.80 + ((c.campaign_id * 37) % 41) / 100.0)
             * (0.70 + random() * 0.60)::numeric, 2)
FROM stg.campaigns c
CROSS JOIN LATERAL generate_series(c.start_dt, LEAST(c.end_dt, DATE '2025-12-31'), INTERVAL '1 day') AS d;

ANALYZE stg.customers;
ANALYZE stg.channels;
ANALYZE stg.campaigns;
ANALYZE stg.orders;
ANALYZE stg.order_items;
ANALYZE stg.campaign_daily_spend;
