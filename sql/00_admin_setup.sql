-- =====================================================================
-- 00_admin_setup.sql
-- Run ONCE in MySQL Workbench while logged in as root.
-- Before running: replace CHANGE_ME with your own password for obeta_user.
-- (Do not commit your real password to git.)
-- =====================================================================

-- 1. The two warehouse databases
CREATE DATABASE IF NOT EXISTS obeta_staging    CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
CREATE DATABASE IF NOT EXISTS obeta_production CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;

-- 2. A project user that can only touch these two databases
CREATE USER IF NOT EXISTS 'obeta_user'@'localhost' IDENTIFIED BY 'CHANGE_ME';
GRANT ALL PRIVILEGES ON obeta_staging.*    TO 'obeta_user'@'localhost';
GRANT ALL PRIVILEGES ON obeta_production.* TO 'obeta_user'@'localhost';
FLUSH PRIVILEGES;

-- 3. Allow loading local CSV files (LOAD DATA LOCAL INFILE)
SET PERSIST local_infile = 1;

-- 4. More memory for MySQL so the big tables load faster.
--    4 GB suits a 16 GB laptop (use 2147483648 = 2 GB on an 8 GB laptop).
SET PERSIST innodb_buffer_pool_size = 4294967296;
