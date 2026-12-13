-- =====================================================================
-- 04_reporting_tables.sql
-- Small summary tables for Power BI.
-- Power BI's MySQL connector can only IMPORT (no DirectQuery), and importing
-- 33.7M pick rows + 28.8M orders is slow on a laptop. These tables hold the
-- same KPIs, pre-summed per month, so the report loads in seconds.
--   mysql --login-path=obeta < sql/04_reporting_tables.sql
-- =====================================================================

USE obeta_production;

-- ---------------------------------------------------------------------
-- rpt_pick_monthly: pick volume and number of pick lines
-- per month x product x warehouse section x origin
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS rpt_pick_monthly;
CREATE TABLE rpt_pick_monthly AS
SELECT
    MAKEDATE(pk.`year`, 1) + INTERVAL (pk.`month` - 1) MONTH AS month_start,
    pk.`year`,
    pk.`quarter`,
    pk.`month`,
    pk.product_key,
    o.origin,
    pk.quantity_unit,
    SUM(pk.pick_volume) AS pick_volume,
    COUNT(*)            AS pick_lines
FROM pick pk
JOIN `order` o ON o.order_key = pk.order_key
GROUP BY month_start, pk.`year`, pk.`quarter`, pk.`month`,
         pk.product_key, o.origin, pk.quantity_unit;

ALTER TABLE rpt_pick_monthly ADD INDEX idx_rpm_product (product_key);

-- ---------------------------------------------------------------------
-- rpt_order_duration: one row per pick (pick_id = order + year)
-- summed per month x origin, plus duration buckets
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS rpt_order_duration;
CREATE TABLE rpt_order_duration AS
WITH picks AS (
    SELECT pk.pick_id,
           MIN(pk.`year`)  AS `year`,
           MIN(pk.`month`) AS `month`,
           MIN(o.origin)   AS origin,
           MAX(pk.order_duration) AS order_duration,
           COUNT(*)        AS pick_lines
    FROM pick pk
    JOIN `order` o ON o.order_key = pk.order_key
    GROUP BY pk.pick_id
)
SELECT
    MAKEDATE(`year`, 1) + INTERVAL (`month` - 1) MONTH AS month_start,
    `year`,
    `month`,
    origin,
    CASE
        WHEN order_duration = 0      THEN '0: under 1 min'
        WHEN order_duration <= 5     THEN '1: 1-5 min'
        WHEN order_duration <= 30    THEN '2: 6-30 min'
        WHEN order_duration <= 120   THEN '3: 31-120 min'
        WHEN order_duration <= 1440  THEN '4: 2-24 hours'
        ELSE                              '5: over 1 day'
    END AS duration_bucket,
    COUNT(*)            AS picks,
    SUM(order_duration) AS total_duration_min,
    SUM(pick_lines)     AS pick_lines
FROM picks
GROUP BY month_start, `year`, `month`, origin, duration_bucket;

SELECT 'rpt_pick_monthly' AS table_name, COUNT(*) AS row_count FROM rpt_pick_monthly
UNION ALL SELECT 'rpt_order_duration', COUNT(*) FROM rpt_order_duration;
