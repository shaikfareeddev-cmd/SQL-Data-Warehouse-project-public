import os
import sys
import time
import threading
from datetime import datetime
from sqlalchemy import create_engine, text
from sqlalchemy.exc import OperationalError, ProgrammingError

# +++ Adjust according to your environment!
DB_HOST = os.getenv("DB_HOST", "localhost")
DB_PORT = os.getenv("DB_PORT", "3306")
DB_USER = os.getenv("DB_USER", "root")
DB_PASS = os.getenv("DB_PASS", "mysql")
DB_SOURCE = os.getenv("DB_SOURCE", "vienna_course_db")
DB_SOURCE_TABLE = os.getenv("DB_SOURCE_TABLE", "flow_02_transform_clean_stagging")
DB_TARGET = os.getenv("DB_TARGET", "obeta_production")

# InnoDB buffer pool size in bytes (default: 8 GB).
# Set to ~70-80 % of available RAM for best bulk-load performance.
# Requires SUPER / SYSTEM_VARIABLES_ADMIN privilege; silently skipped otherwise.
INNODB_BUFFER_POOL_SIZE = int(os.getenv("INNODB_BUFFER_POOL_SIZE", 8 * 1024 ** 3))

# How often (seconds) the progress monitor polls migration_progress.
POLL_INTERVAL = int(os.getenv("POLL_INTERVAL", 3))

DB_URL = f"mysql+pymysql://{DB_USER}:{DB_PASS}@{DB_HOST}:{DB_PORT}/{DB_SOURCE}"

# ---------------------------------------------------------------------------
# DDL — dimension tables
# ---------------------------------------------------------------------------

DDL_PRODUCT = f"""
CREATE TABLE IF NOT EXISTS {DB_TARGET}.product (
    product_key INT AUTO_INCREMENT PRIMARY KEY,
    product_id VARCHAR(50),
    product_description VARCHAR(255),
    product_group VARCHAR(100),
    warehouse_section VARCHAR(50)
);
"""

INSERT_PRODUCT = f"""
INSERT INTO {DB_TARGET}.product (
    product_id, product_description, product_group, warehouse_section
)
SELECT DISTINCT product_id, product_description, product_group, warehouse_section
FROM {DB_SOURCE}.flow_02_transform_clean_stagging;
"""

DDL_ORDER = f"""
CREATE TABLE IF NOT EXISTS {DB_TARGET}.`order` (
    order_key INT AUTO_INCREMENT PRIMARY KEY,
    order_id VARCHAR(50),
    origin VARCHAR(50),
    position_in_order VARCHAR(20)
);
"""

INSERT_ORDER = f"""
INSERT INTO {DB_TARGET}.`order` (order_id, origin, position_in_order)
SELECT DISTINCT order_id, origin, position_in_order
FROM {DB_SOURCE}.flow_02_transform_clean_stagging;
"""

# ---------------------------------------------------------------------------
# DDL — fact table + progress tracker
# ---------------------------------------------------------------------------

DDL_PICK = f"""
CREATE TABLE IF NOT EXISTS {DB_TARGET}.pick (
    pick_id VARCHAR(50),
    product_key INT,
    order_key INT,
    pick_volume INT,
    quantity_unit VARCHAR(10),
    year INT,
    month INT,
    quarter INT,
    order_duration INT,
    FOREIGN KEY (product_key) REFERENCES {DB_TARGET}.product(product_key),
    FOREIGN KEY (order_key) REFERENCES {DB_TARGET}.`order`(order_key)
);
"""

DDL_PROGRESS_TABLE = f"""
CREATE TABLE IF NOT EXISTS {DB_TARGET}.migration_progress (
    log_time TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    message VARCHAR(255)
);
"""

# ---------------------------------------------------------------------------
# Stored procedure — batch insert pick by year/month
# The procedure issues its own COMMITs so it must run outside a transaction.
# ---------------------------------------------------------------------------

SQL_DROP_PROC = "DROP PROCEDURE IF EXISTS BatchInsertPick;"

SQL_CREATE_PROC = f"""
CREATE PROCEDURE BatchInsertPick()
BEGIN
    DECLARE current_yr  INT;
    DECLARE current_mth INT;
    DECLARE done        INT DEFAULT FALSE;
    DECLARE rows_inserted INT;

    DECLARE cur CURSOR FOR
        SELECT DISTINCT year, month
        FROM {DB_SOURCE}.flow_02_transform_clean_stagging
        ORDER BY year ASC, month ASC;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET done = TRUE;

    INSERT INTO {DB_TARGET}.migration_progress (message) VALUES ('Migration started.');
    COMMIT;

    OPEN cur;

    read_loop: LOOP
        FETCH cur INTO current_yr, current_mth;
        IF done THEN
            LEAVE read_loop;
        END IF;

        INSERT INTO {DB_TARGET}.migration_progress (message)
        VALUES (CONCAT('Processing: Year ', current_yr, ', Month ', current_mth));
        COMMIT;

        INSERT INTO {DB_TARGET}.pick (
            pick_id, product_key, order_key, pick_volume, quantity_unit,
            year, month, quarter, order_duration
        )
        SELECT
            s.pick_id, p.product_key, o.order_key, s.pick_volume, s.quantity_unit,
            s.year, s.month, s.quarter, s.order_duration
        FROM {DB_SOURCE}.flow_02_transform_clean_stagging s
        JOIN {DB_TARGET}.product p
            ON s.product_id = p.product_id
            AND s.warehouse_section = p.warehouse_section
        JOIN {DB_TARGET}.`order` o
            ON  s.order_id          = o.order_id
            AND s.origin            = o.origin
            AND s.position_in_order = o.position_in_order
        WHERE s.year = current_yr AND s.month = current_mth;

        SET rows_inserted = ROW_COUNT();

        INSERT INTO {DB_TARGET}.migration_progress (message)
        VALUES (CONCAT('Finished: Year ', current_yr, ', Month ', current_mth,
                       ' -> Inserted ', rows_inserted, ' rows.'));
        COMMIT;

    END LOOP;

    CLOSE cur;
    INSERT INTO {DB_TARGET}.migration_progress (message)
    VALUES ('Migration successfully completed!');
    COMMIT;
END
"""

# ---------------------------------------------------------------------------
# Composite indexes
# ---------------------------------------------------------------------------

IDX_PRODUCT = f"""
CREATE INDEX idx_product_lookup
ON {DB_TARGET}.product (product_id, product_description, product_group, warehouse_section);
"""

IDX_ORDER = f"""
CREATE INDEX idx_order_perf
ON {DB_TARGET}.`order` (order_id, origin, position_in_order);
"""

IDX_STAGING = f"""
CREATE INDEX idx_staging_perf
ON {DB_SOURCE}.flow_02_transform_clean_stagging (product_id(100), order_id(100));
"""


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _ts():
    return datetime.now().strftime("%H:%M:%S")


def _create_index(conn, ddl, name):
    try:
        print(f"  [{_ts()}] creating index {name}...", flush=True)
        conn.execute(text(ddl))
        print(f"  [{_ts()}] index {name} created.")
    except (OperationalError, ProgrammingError) as e:
        msg = str(e.orig) if e.orig else str(e)
        if "Duplicate key name" in msg or "already exists" in msg or "1061" in msg:
            print(f"  [{_ts()}] index {name} already exists — skipped.")
        else:
            raise


def _run_step(conn, label_create, ddl, label_insert, insert):
    print(f"  [{_ts()}] creating table...", flush=True)
    conn.execute(text(ddl))

    print(f"  [{_ts()}] inserting data — this may take a while...", flush=True)
    t0 = time.time()
    result = conn.execute(text(insert))
    elapsed = time.time() - t0

    print(f"  [{_ts()}] done — {result.rowcount} row(s) inserted in {elapsed:.1f}s.")


def _preflight_check(engine):
    try:
        with engine.connect() as conn:
            conn.execute(text("SELECT 1"))
    except OperationalError as e:
        msg = str(e.orig) if e.orig else str(e)
        if "Connection refused" in msg or "2003" in msg:
            print(
                "ERROR: Cannot reach the database server.\n"
                f"  Connection string: {DB_URL}\n"
                "  Make sure the MariaDB/MySQL server is running.\n"
                "  If using Docker: docker ps | grep mariadb\n"
                "  Tip: override DB_URL env var to point to a different host/port."
            )
        elif "Access denied" in msg or "1045" in msg:
            print(
                "ERROR: Authentication failed.\n"
                f"  Connection string: {DB_URL}\n"
                "  Check that the user and password are correct."
            )
        else:
            print(f"ERROR: Database connection failed.\n  {msg}")
        sys.exit(1)


def _check_source(conn):
    result = conn.execute(
        text(f"SELECT COUNT(*) FROM {DB_SOURCE}.flow_02_transform_clean_stagging")
    ).scalar()
    if result == 0:
        print(f"WARNING: {DB_SOURCE}.flow_02_transform_clean_stagging is empty — nothing to migrate.")
        sys.exit(0)
    print(f"  Source: {DB_SOURCE}.flow_02_transform_clean_stagging has {result} row(s).")


def _apply_performance_settings(conn):
    try:
        conn.execute(text(f"SET GLOBAL innodb_buffer_pool_size = {INNODB_BUFFER_POOL_SIZE};"))
        print(f"  innodb_buffer_pool_size set to {INNODB_BUFFER_POOL_SIZE // 1024 ** 3} GB (global).")
    except OperationalError:
        print("  innodb_buffer_pool_size: insufficient privileges — skipped.")

    conn.execute(text("SET SESSION unique_checks = 0;"))
    conn.execute(text("SET SESSION foreign_key_checks = 0;"))
    conn.execute(text("SET SESSION sql_mode = '';"))
    print("  Session optimisations applied (unique_checks=0, foreign_key_checks=0).")


def _restore_session_settings(conn):
    conn.execute(text("SET SESSION unique_checks = 1;"))
    conn.execute(text("SET SESSION foreign_key_checks = 1;"))


def _check_target_tables(conn):
    existing = []
    for table in ("product", "order", "pick"):
        result = conn.execute(text(
            "SELECT COUNT(*) FROM information_schema.tables "
            f"WHERE table_schema = '{DB_TARGET}' AND table_name = '{table}';"
        )).scalar()
        if result:
            existing.append(table)
    if existing:
        print(
            f"\nSTOP: The following tables already exist in {DB_TARGET}:\n"
            + "".join(f"  - {t}\n" for t in existing)
            + "Drop them manually before re-running this script."
        )
        sys.exit(1)


def _poll_progress(engine, stop_event):
    """Background thread: streams new rows from migration_progress to stdout."""
    last_seen = 0
    with engine.connect() as conn:
        while not stop_event.is_set():
            try:
                rows = conn.execute(text(
                    f"SELECT log_time, message FROM {DB_TARGET}.migration_progress "
                    f"ORDER BY log_time ASC, message ASC "
                    f"LIMIT 200 OFFSET {last_seen};"
                )).fetchall()
                for row in rows:
                    ts = row.log_time.strftime("%H:%M:%S") if row.log_time else "?"
                    print(f"  [PROC {ts}] {row.message}", flush=True)
                    last_seen += 1
            except Exception:
                pass
            stop_event.wait(POLL_INTERVAL)


def _batch_insert_pick(engine):
    """
    Runs pick INSERT via a stored procedure that commits per year/month batch.
    Must use an autocommit connection — internal COMMITs are incompatible with
    an outer SQLAlchemy transaction.
    """
    autocommit_engine = engine.execution_options(isolation_level="AUTOCOMMIT")

    with autocommit_engine.connect() as conn:
        conn.execute(text("SET SESSION foreign_key_checks = 0;"))
        print("  foreign_key_checks disabled for the pick insert (this session only).", flush=True)
        print(f"  [{_ts()}] creating pick table...", flush=True)
        conn.execute(text(DDL_PICK))

        print(f"  [{_ts()}] creating progress tracker...", flush=True)
        conn.execute(text(DDL_PROGRESS_TABLE))

        print(f"  [{_ts()}] (re)creating stored procedure BatchInsertPick...", flush=True)
        conn.execute(text(SQL_DROP_PROC))
        # Raw cursor required: SQLAlchemy text() cannot handle compound DDL bodies.
        conn.connection.cursor().execute(SQL_CREATE_PROC)

        print(
            f"\n"
            f"  ┌─────────────────────────────────────────────────────────────────┐\n"
            f"  │  TIP: To monitor live progress in your database client, open a  │\n"
            f"  │  second query window and run:                                   │\n"
            f"  │                                                                 │\n"
            f"  │  SELECT * FROM {DB_TARGET}.migration_progress                   │\n"
            f"  │  ORDER BY log_time DESC;                                        │\n"
            f"  └─────────────────────────────────────────────────────────────────┘\n",
            flush=True,
        )

        stop_event = threading.Event()
        poll_thread = threading.Thread(
            target=_poll_progress,
            args=(engine, stop_event),
            daemon=True,
        )
        poll_thread.start()

        print(f"  [{_ts()}] calling BatchInsertPick() — live progress below...", flush=True)
        t0 = time.time()
        conn.execute(text("CALL BatchInsertPick();"))
        elapsed = time.time() - t0

        stop_event.set()
        poll_thread.join(timeout=POLL_INTERVAL + 2)

        total = conn.execute(
            text(f"SELECT COUNT(*) FROM {DB_TARGET}.pick")
        ).scalar()
        print(f"  [{_ts()}] done — {total} total row(s) in pick, {elapsed:.1f}s elapsed.")

        conn.execute(text(SQL_DROP_PROC))


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def staging_to_prod():
    engine = create_engine(DB_URL)
    t_total = time.time()

    print("=== Flow 03: Staging → Production ===")
    print(f"Started at   : {_ts()}")
    print(f"Source DB    : {DB_SOURCE}")
    print(f"Target DB    : {DB_TARGET}")
    print(f"Connecting to: {DB_URL}")

    _preflight_check(engine)
    print("Connection OK.")

    try:
        print(f"[{_ts()}] Opening transaction...", flush=True)
        with engine.begin() as conn:
            print(f"[{_ts()}] Creating target database if needed...", flush=True)
            conn.execute(text(f"CREATE DATABASE IF NOT EXISTS {DB_TARGET};"))

            print(f"[{_ts()}] Checking source table...", flush=True)
            _check_source(conn)

            print(f"\n--- Checking production tables ---", flush=True)
            _check_target_tables(conn)

            print(f"\n--- Applying performance settings ---", flush=True)
            _apply_performance_settings(conn)

            print(f"\n--- Step 1: product dimension ---", flush=True)
            _run_step(conn, "DDL", DDL_PRODUCT, "INSERT", INSERT_PRODUCT)
            _create_index(conn, IDX_PRODUCT, "idx_product_lookup")

            print(f"\n--- Step 2: order dimension ---", flush=True)
            _run_step(conn, "DDL", DDL_ORDER, "INSERT", INSERT_ORDER)
            _create_index(conn, IDX_ORDER, "idx_order_perf")

            print(f"\n--- Step 3: staging index (speeds up pick JOIN) ---", flush=True)
            _create_index(conn, IDX_STAGING, "idx_staging_perf")

            _restore_session_settings(conn)
            print(f"[{_ts()}] Transaction committed.", flush=True)

    except ProgrammingError as e:
        print(f"\nERROR: SQL error during migration.\n  {e.orig}")
        sys.exit(1)
    except OperationalError as e:
        print(f"\nERROR: Operational error during migration.\n  {e.orig}")
        sys.exit(1)

    print("\n--- Step 4: pick fact table (batch procedure) ---")
    try:
        _batch_insert_pick(engine)
    except (ProgrammingError, OperationalError) as e:
        print(f"\nERROR: Batch insert failed.\n  {getattr(e, 'orig', e)}")
        sys.exit(1)

    print(f"\n=== Migration complete. Total time: {time.time() - t_total:.1f}s ===")


if __name__ == "__main__":
    staging_to_prod()
