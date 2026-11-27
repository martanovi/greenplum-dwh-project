# DWH продаж и маркетинговых кампаний в Greenplum

Итоговый проект модуля: хранилище `STG → DDS → CDM` в Greenplum 7, витрина `cdm.dm_sales_performance` и бизнес-отчёты по ROI, новым клиентам, затратам и каналам.

Описание архитектуры, выбора распределения и партиций, логики метрик и выводы по оптимизации — в [REPORT.md](REPORT.md).

## Структура

```
sql/
  00_create_database.sql   создание БД sales_marketing
  01_ddl.sql               схемы stg/dds/cdm и все таблицы
  02_stg_load.sql          генерация данных в STG
  03_dds_load.sql          загрузка измерений и фактов
  04_cdm_load.sql          предагрегация, витрины, представления
  05_optimization.sql      ANALYZE, EXPLAIN / EXPLAIN ANALYZE, retention
  06_reports.sql           бизнес-отчёты
  07_checks.sql            контрольные проверки
output/                    результаты последнего прогона
run_all.sh                 полный запуск с чистого состояния
```

## Запуск

```bash
docker run --name greenplum-container -p 5432:5432 -d andruche/greenplum:7
./run_all.sh greenplum-container
```

Скрипты выполняются по порядку от `00` до `07`. В конце выводится результат проверок из `07_checks.sql`.
