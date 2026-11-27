-- =====================================================================
-- 01. DDL: схемы и таблицы слоёв STG / DDS / CDM
--     psql -d sales_marketing -f 01_ddl.sql
-- =====================================================================
\set ON_ERROR_STOP on

DROP SCHEMA IF EXISTS cdm CASCADE;
DROP SCHEMA IF EXISTS dds CASCADE;
DROP SCHEMA IF EXISTS stg CASCADE;

CREATE SCHEMA IF NOT EXISTS stg;   -- сырые данные «как пришли»
CREATE SCHEMA IF NOT EXISTS dds;   -- измерения и факты
CREATE SCHEMA IF NOT EXISTS cdm;   -- витрины, агрегаты, представления

-- ---------------------------------------------------------------------
-- STG: heap-таблицы (полная перезаливка TRUNCATE + INSERT).
-- Крупные таблицы распределены по ключу, по которому их соединяют
-- дальше (order_id), мелкие справочники — REPLICATED.
-- ---------------------------------------------------------------------
CREATE TABLE stg.customers (
    customer_id      INTEGER      NOT NULL,
    customer_name    VARCHAR(100) NOT NULL,
    signup_dt        DATE         NOT NULL,
    region           VARCHAR(50)  NOT NULL,
    customer_segment VARCHAR(20)  NOT NULL
) DISTRIBUTED BY (customer_id);

CREATE TABLE stg.channels (
    channel_id   INTEGER     NOT NULL,
    channel_name VARCHAR(50) NOT NULL,
    channel_type VARCHAR(20) NOT NULL
) DISTRIBUTED REPLICATED;

CREATE TABLE stg.campaigns (
    campaign_id   INTEGER       NOT NULL,
    campaign_name VARCHAR(100)  NOT NULL,
    channel_id    INTEGER       NOT NULL,
    start_dt      DATE          NOT NULL,
    end_dt        DATE          NOT NULL,
    budget        NUMERIC(14,2) NOT NULL
) DISTRIBUTED REPLICATED;

CREATE TABLE stg.orders (
    order_id     BIGINT        NOT NULL,
    order_dt     DATE          NOT NULL,
    customer_id  INTEGER       NOT NULL,
    campaign_id  INTEGER       NOT NULL,
    order_amount NUMERIC(14,2) NOT NULL,
    order_status VARCHAR(20)   NOT NULL
) DISTRIBUTED BY (order_id);

CREATE TABLE stg.order_items (
    order_item_id BIGINT        NOT NULL,
    order_id      BIGINT        NOT NULL,
    product_id    INTEGER       NOT NULL,
    product_name  VARCHAR(100)  NOT NULL,
    quantity      INTEGER       NOT NULL,
    price         NUMERIC(12,2) NOT NULL
) DISTRIBUTED BY (order_id);

-- Дополнительный источник: фактические ежедневные расходы по кампаниям
-- (выгрузка из рекламных кабинетов). Нужен для осмысленного spend.
CREATE TABLE stg.campaign_daily_spend (
    campaign_id  INTEGER       NOT NULL,
    spend_dt     DATE          NOT NULL,
    spend_amount NUMERIC(14,2) NOT NULL
) DISTRIBUTED BY (campaign_id, spend_dt);

-- ---------------------------------------------------------------------
-- DDS: измерения
-- Справочники каналов и кампаний маленькие -> REPLICATED (копия на каждом
-- сегменте, join с фактами без Motion). Клиенты на больших объёмах растут,
-- поэтому hash по customer_id.
-- ---------------------------------------------------------------------
CREATE TABLE dds.dim_customers (
    customer_id      INTEGER      NOT NULL,
    customer_name    VARCHAR(100) NOT NULL,
    signup_dt        DATE         NOT NULL,
    region           VARCHAR(50)  NOT NULL,
    customer_segment VARCHAR(20)  NOT NULL,
    load_dt          TIMESTAMP    NOT NULL DEFAULT now(),
    load_src         VARCHAR(50)  NOT NULL DEFAULT 'stg.customers',
    CONSTRAINT pk_dim_customers PRIMARY KEY (customer_id)
) DISTRIBUTED BY (customer_id);

CREATE TABLE dds.dim_channels (
    channel_id   INTEGER     NOT NULL,
    channel_name VARCHAR(50) NOT NULL,
    channel_type VARCHAR(20) NOT NULL,
    load_dt      TIMESTAMP   NOT NULL DEFAULT now(),
    load_src     VARCHAR(50) NOT NULL DEFAULT 'stg.channels',
    CONSTRAINT pk_dim_channels PRIMARY KEY (channel_id)
) DISTRIBUTED REPLICATED;

CREATE TABLE dds.dim_campaigns (
    campaign_id   INTEGER       NOT NULL,
    campaign_name VARCHAR(100)  NOT NULL,
    channel_id    INTEGER       NOT NULL,
    start_dt      DATE          NOT NULL,
    end_dt        DATE          NOT NULL,
    duration_days INTEGER       NOT NULL,
    budget        NUMERIC(14,2) NOT NULL,
    load_dt       TIMESTAMP     NOT NULL DEFAULT now(),
    load_src      VARCHAR(50)   NOT NULL DEFAULT 'stg.campaigns',
    CONSTRAINT pk_dim_campaigns PRIMARY KEY (campaign_id)
) DISTRIBUTED REPLICATED;

-- ---------------------------------------------------------------------
-- DDS: факты
-- Append-optimized, колоночное хранение + zstd: аналитика читает
-- несколько колонок из многих строк, данные дописываются пачками.
-- fact_orders и fact_order_items распределены по одному ключу order_id ->
-- их соединение выполняется локально на сегменте (co-located join).
-- Партиционирование по месяцу даты заказа: отчёты почти всегда идут
-- по периоду, плюс удобная политика хранения (DROP старых партиций).
-- ---------------------------------------------------------------------
CREATE TABLE dds.fact_orders (
    order_id     BIGINT        NOT NULL,
    order_dt     DATE          NOT NULL,
    customer_id  INTEGER       NOT NULL,
    campaign_id  INTEGER       NOT NULL,
    channel_id   INTEGER,
    order_amount NUMERIC(14,2) NOT NULL,
    order_status VARCHAR(20)   NOT NULL,
    load_dt      TIMESTAMP     NOT NULL DEFAULT now(),
    load_src     VARCHAR(50)   NOT NULL DEFAULT 'stg.orders'
)
WITH (appendoptimized = true, orientation = column, compresstype = zstd, compresslevel = 1)
DISTRIBUTED BY (order_id)
PARTITION BY RANGE (order_dt)
(
    START (DATE '2025-01-01') INCLUSIVE
    END   (DATE '2026-01-01') EXCLUSIVE
    EVERY (INTERVAL '1 month'),
    DEFAULT PARTITION p_other
);

CREATE TABLE dds.fact_order_items (
    order_item_id    BIGINT        NOT NULL,
    order_id         BIGINT        NOT NULL,
    order_dt         DATE          NOT NULL,   -- денормализовано для партиционирования
    product_id       INTEGER       NOT NULL,
    product_name     VARCHAR(100)  NOT NULL,
    product_category VARCHAR(30)   NOT NULL,
    quantity         INTEGER       NOT NULL,
    price            NUMERIC(12,2) NOT NULL,
    item_amount      NUMERIC(14,2) NOT NULL,
    load_dt          TIMESTAMP     NOT NULL DEFAULT now(),
    load_src         VARCHAR(50)   NOT NULL DEFAULT 'stg.order_items'
)
WITH (appendoptimized = true, orientation = column, compresstype = zstd, compresslevel = 1)
DISTRIBUTED BY (order_id)
PARTITION BY RANGE (order_dt)
(
    START (DATE '2025-01-01') INCLUSIVE
    END   (DATE '2026-01-01') EXCLUSIVE
    EVERY (INTERVAL '1 month'),
    DEFAULT PARTITION p_other
);

CREATE TABLE dds.fact_campaign_spend (
    campaign_id  INTEGER       NOT NULL,
    spend_dt     DATE          NOT NULL,
    spend_amount NUMERIC(14,2) NOT NULL,
    load_dt      TIMESTAMP     NOT NULL DEFAULT now(),
    load_src     VARCHAR(50)   NOT NULL DEFAULT 'stg.campaign_daily_spend'
)
WITH (appendoptimized = true, orientation = column, compresstype = zstd, compresslevel = 1)
DISTRIBUTED BY (campaign_id, spend_dt);

-- ---------------------------------------------------------------------
-- CDM: основная витрина. Зерно: день x кампания.
-- Distributed by (campaign_id, report_dt): ключ уникален для строки витрины
-- -> равномерное распределение. Вариант только campaign_id давал перекос
-- 673/165 строк на 2 сегмента (всего 10 кампаний), см. отчёт.
-- Партиции по кварталам: витрина маленькая, помесячные партиции дали бы
-- слишком много мелких файлов.
-- ---------------------------------------------------------------------
CREATE TABLE cdm.dm_sales_performance (
    report_dt        DATE          NOT NULL,
    campaign_id      INTEGER       NOT NULL,
    campaign_name    VARCHAR(100)  NOT NULL,
    channel_id       INTEGER       NOT NULL,
    channel_name     VARCHAR(50)   NOT NULL,
    orders_count     INTEGER       NOT NULL,
    customers_count  INTEGER       NOT NULL,
    order_amount     NUMERIC(16,2) NOT NULL,
    avg_order_amount NUMERIC(14,2) NOT NULL,
    new_customers    INTEGER       NOT NULL,
    campaign_budget  NUMERIC(14,2) NOT NULL,
    spend            NUMERIC(14,2) NOT NULL,
    revenue          NUMERIC(16,2) NOT NULL,
    roi              NUMERIC(12,4),
    load_dt          TIMESTAMP     NOT NULL DEFAULT now()
)
WITH (appendoptimized = true, orientation = column, compresstype = zstd, compresslevel = 1)
DISTRIBUTED BY (campaign_id, report_dt)
PARTITION BY RANGE (report_dt)
(
    START (DATE '2025-01-01') INCLUSIVE
    END   (DATE '2026-07-01') EXCLUSIVE
    EVERY (INTERVAL '3 months'),
    DEFAULT PARTITION p_other
);
