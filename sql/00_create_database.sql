-- =====================================================================
-- 00. Создание базы данных (запускается из БД postgres)
--     psql -d postgres -f 00_create_database.sql
-- =====================================================================
DROP DATABASE IF EXISTS sales_marketing;
CREATE DATABASE sales_marketing;
