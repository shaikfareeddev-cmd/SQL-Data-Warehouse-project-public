-- =====================================================================
-- 02_clean_staging.sql   (replaces Tableau Prep Flow 2)
-- Cleans the raw staging tables and writes obeta_staging.pickoperations.
--   mysql --login-path=obeta < sql/02_clean_staging.sql
-- Expected result (course manual): 33,697,712 rows in pickoperations.
-- =====================================================================

USE obeta_staging;

-- Helpful indexes for the joins below
ALTER TABLE product_data ADD INDEX idx_product_id (product_id);

-- ---------------------------------------------------------------------
-- Steps 2-5 of Flow 2: time per pick
--   pick_id  = order_id + year (as text), e.g. 7055448 + 2017 -> '70554482017'
--   min_time / max_time = first and last timestamp of that pick
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS pick_times;
CREATE TABLE pick_times (
    order_id INT      NOT NULL,
    `year`   SMALLINT NOT NULL,
    min_time DATETIME,
    max_time DATETIME,
    PRIMARY KEY (order_id, `year`)
);

INSERT INTO pick_times (order_id, `year`, min_time, max_time)
SELECT order_id, YEAR(`date`), MIN(`date`), MAX(`date`)
FROM pick_data
WHERE order_id IS NOT NULL AND `date` IS NOT NULL
GROUP BY order_id, YEAR(`date`);

-- ---------------------------------------------------------------------
-- Steps 6-11: build the clean, enriched table
--   * join product details on product_id (Flow 2 used a right join + "product_id
--     is not null" filter, which is the same as an inner join)
--   * keep only pick_volume > 0 and rows with product description and group
--   * order_duration counts minute boundaries between min and max time,
--     exactly like Tableau's DATEDIFF('minute', ...)
--   * Flow 2 also joined warehouse_sections but then removed all its columns,
--     so that join is left out here (it does not change the result).
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS pickoperations;
CREATE TABLE pickoperations (
    product_id          VARCHAR(30),
    warehouse_section   VARCHAR(10),
    origin              INT,
    order_id            VARCHAR(20),
    position_in_order   INT,
    pick_volume         INT,
    quantity_unit       VARCHAR(10),
    `year`              SMALLINT,
    `month`             TINYINT,
    `quarter`           TINYINT,
    pick_id             VARCHAR(30),
    min_time            DATETIME,
    max_time            DATETIME,
    order_duration      INT,
    product_description VARCHAR(255),
    product_group       VARCHAR(100)
);

INSERT INTO pickoperations
SELECT
    p.product_id,
    p.warehouse_section,
    p.origin,
    CAST(p.order_id AS CHAR),
    p.position_in_order,
    p.pick_volume,
    p.quantity_unit,
    YEAR(p.`date`),
    MONTH(p.`date`),
    QUARTER(p.`date`),
    CONCAT(p.order_id, YEAR(p.`date`)),
    t.min_time,
    t.max_time,
    TIMESTAMPDIFF(MINUTE,
                  DATE_FORMAT(t.min_time, '%Y-%m-%d %H:%i:00'),
                  DATE_FORMAT(t.max_time, '%Y-%m-%d %H:%i:00')),
    pr.product_description,
    pr.product_group
FROM pick_data p
JOIN pick_times   t  ON t.order_id = p.order_id AND t.`year` = YEAR(p.`date`)
JOIN product_data pr ON pr.product_id = p.product_id
WHERE p.pick_volume > 0
  AND pr.product_description IS NOT NULL
  AND pr.product_group IS NOT NULL;

SELECT COUNT(*) AS pickoperations_rows, 33697712 AS expected FROM pickoperations;
