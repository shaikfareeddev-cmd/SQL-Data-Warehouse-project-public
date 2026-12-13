-- =====================================================================
-- 01_raw_to_staging.sql   (replaces Tableau Prep Flow 1)
-- Loads the three raw CSV files 1:1 into obeta_staging.
-- Run from the project root folder, so the data/raw/... paths work:
--   mysql --login-path=obeta --local-infile=1 < sql/01_raw_to_staging.sql
-- =====================================================================

USE obeta_staging;

-- ---------------------------------------------------------------------
-- warehouse_sections  (001 warehouse_section.csv: ';' separated, header, UTF-8)
-- The 4th column ("In Bewegungsdaten.csv bezeichnet als") is dropped, like in Flow 1.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS warehouse_sections;
CREATE TABLE warehouse_sections (
    warehouse_abbreviation VARCHAR(10),
    warehouse_description  VARCHAR(100),
    warehouse_section      VARCHAR(50)
);

LOAD DATA LOCAL INFILE 'data/raw/warehouse_section.csv'
INTO TABLE warehouse_sections
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ';'
LINES TERMINATED BY '\r\n'
IGNORE 1 LINES
(warehouse_abbreviation, warehouse_description, warehouse_section, @skip);

-- ---------------------------------------------------------------------
-- product_data  (002 product_data.csv: ',' separated, no header, Windows-1252)
-- product_id stays text: it has leading zeros and letters (e.g. 000052, V11016).
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS product_data;
CREATE TABLE product_data (
    product_id          VARCHAR(30),
    product_description VARCHAR(255),
    product_group       VARCHAR(100)
);

LOAD DATA LOCAL INFILE 'data/raw/product_data.csv'
INTO TABLE product_data
CHARACTER SET latin1                -- MySQL "latin1" = Windows-1252
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\r\n'
(product_id, @descr, @grp)
SET product_description = NULLIF(@descr, ''),
    product_group       = NULLIF(@grp, '');

-- ---------------------------------------------------------------------
-- pick_data  (003 pick_data.csv: ',' separated, no header, UTF-8, ~34M rows)
-- Columns as named in Flow 1. order_id / origin / position become numbers
-- (Tableau read them as integers, so leading zeros disappear there too).
-- Timestamps look like 2017-06-30 11:15:24.0000000 -> keep the first 19 chars.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS pick_data;
CREATE TABLE pick_data (
    product_id        VARCHAR(30),
    warehouse_section VARCHAR(10),
    origin            INT,
    order_id          INT,
    position_in_order INT,
    pick_volume       INT,
    quantity_unit     VARCHAR(10),
    `date`            DATETIME
);

LOAD DATA LOCAL INFILE 'data/raw/pick_data.csv'
INTO TABLE pick_data
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ','
LINES TERMINATED BY '\r\n'
(product_id, warehouse_section, @origin, @order_id, @pos, @vol, quantity_unit, @dt)
SET origin            = NULLIF(@origin, ''),
    order_id          = NULLIF(@order_id, ''),
    position_in_order = NULLIF(@pos, ''),
    pick_volume       = NULLIF(@vol, ''),
    `date`            = STR_TO_DATE(LEFT(@dt, 19), '%Y-%m-%d %H:%i:%s');

-- Quick look at what was loaded
SELECT 'warehouse_sections' AS table_name, COUNT(*) AS row_count FROM warehouse_sections
UNION ALL SELECT 'product_data', COUNT(*) FROM product_data
UNION ALL SELECT 'pick_data',    COUNT(*) FROM pick_data;
