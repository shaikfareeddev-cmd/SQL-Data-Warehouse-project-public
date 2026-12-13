-- =====================================================================
-- 03_staging_to_production.sql   (replaces Flow 3, the Python script)
-- Builds the star schema in obeta_production:
--   dimension  product  (one row per product + warehouse section)
--   dimension  order    (one row per order_id + origin + position)
--   fact       pick     (one row per pick operation, with KPIs)
--   mysql --login-path=obeta < sql/03_staging_to_production.sql
-- Expected (course manual): product 142,739 / order 28,791,195 / pick 33,697,712
-- =====================================================================

USE obeta_production;

DROP TABLE IF EXISTS pick;
DROP TABLE IF EXISTS `order`;
DROP TABLE IF EXISTS product;

-- Index on the staging table speeds up the dimension lookups below
-- (ignore error 1061 "Duplicate key name" if you run this script twice)
ALTER TABLE obeta_staging.pickoperations
    ADD INDEX idx_po_lookup (product_id, warehouse_section);

-- ---------------------------------------------------------------------
-- Dimension: product
-- ---------------------------------------------------------------------
CREATE TABLE product (
    product_key         INT AUTO_INCREMENT PRIMARY KEY,
    product_id          VARCHAR(30),
    product_description VARCHAR(255),
    product_group       VARCHAR(100),
    warehouse_section   VARCHAR(10),
    INDEX idx_product_lookup (product_id, warehouse_section)
);

INSERT INTO product (product_id, product_description, product_group, warehouse_section)
SELECT DISTINCT product_id, product_description, product_group, warehouse_section
FROM obeta_staging.pickoperations;

-- ---------------------------------------------------------------------
-- Dimension: order
-- ---------------------------------------------------------------------
CREATE TABLE `order` (
    order_key         INT AUTO_INCREMENT PRIMARY KEY,
    order_id          VARCHAR(20),
    origin            INT,
    position_in_order INT,
    INDEX idx_order_lookup (order_id, origin, position_in_order)
);

INSERT INTO `order` (order_id, origin, position_in_order)
SELECT DISTINCT order_id, origin, position_in_order
FROM obeta_staging.pickoperations;

-- ---------------------------------------------------------------------
-- Fact: pick
-- pick_id is not unique (one pick has several rows), so pick_key is the
-- technical primary key. Foreign keys are added after loading (faster).
-- ---------------------------------------------------------------------
CREATE TABLE pick (
    pick_key       BIGINT AUTO_INCREMENT PRIMARY KEY,
    pick_id        VARCHAR(30),
    product_key    INT,
    order_key      INT,
    pick_volume    INT,
    quantity_unit  VARCHAR(10),
    `year`         SMALLINT,
    `month`        TINYINT,
    `quarter`      TINYINT,
    order_duration INT
);

INSERT INTO pick (pick_id, product_key, order_key, pick_volume, quantity_unit,
                  `year`, `month`, `quarter`, order_duration)
SELECT s.pick_id, p.product_key, o.order_key, s.pick_volume, s.quantity_unit,
       s.`year`, s.`month`, s.`quarter`, s.order_duration
FROM obeta_staging.pickoperations s
JOIN product p
  ON  p.product_id        = s.product_id
  AND p.warehouse_section <=> s.warehouse_section
  AND p.product_description <=> s.product_description
  AND p.product_group     <=> s.product_group
JOIN `order` o
  ON  o.order_id          = s.order_id
  AND o.origin            <=> s.origin
  AND o.position_in_order <=> s.position_in_order;

ALTER TABLE pick
    ADD CONSTRAINT fk_pick_product FOREIGN KEY (product_key) REFERENCES product (product_key),
    ADD CONSTRAINT fk_pick_order   FOREIGN KEY (order_key)   REFERENCES `order` (order_key);

SELECT 'product' AS table_name, COUNT(*) AS row_count, 142739 AS expected FROM product
UNION ALL SELECT 'order', COUNT(*), 28791195 FROM `order`
UNION ALL SELECT 'pick',  COUNT(*), 33697712 FROM pick;
