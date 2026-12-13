# OBETA SQL Data Warehouse

An end-to-end data warehouse built on **34 million real warehouse pick records** from OBETA, an electrical wholesaler. It loads the raw CSV files into MySQL, cleans them in a staging layer, models them as a **star schema**, and reports the KPIs in **Power BI**.

The whole pipeline is plain SQL and runs with one command.

![Power BI overview](docs/images/powerbi_overview.jpg)

## Architecture

```mermaid
flowchart LR
    A[Raw CSV files<br/>warehouse_section<br/>product_data<br/>pick_data] -->|01_raw_to_staging.sql<br/>LOAD DATA| B[(obeta_staging<br/>raw tables)]
    B -->|02_clean_staging.sql<br/>clean, enrich, KPIs| C[(obeta_staging<br/>pickoperations)]
    C -->|03_staging_to_production.sql| D[(obeta_production<br/>star schema)]
    D -->|04_reporting_tables.sql| E[(monthly summary<br/>tables)]
    E -->|Import| F[Power BI report]
```

| Layer | Database | What happens |
|---|---|---|
| Raw | `data/raw/` | 3 CSV files (33.9M pick records plus product and warehouse-section data), loaded 1:1 |
| Staging | `obeta_staging` | Types fixed, picks joined with product data, invalid rows removed, KPIs calculated |
| Production | `obeta_production` | Star schema with surrogate keys and foreign keys |
| Reporting | `obeta_production.rpt_*` | Monthly summary tables, so Power BI loads in seconds |

## Star schema

```mermaid
erDiagram
    PRODUCT ||--o{ PICK : "product_key"
    ORDER   ||--o{ PICK : "order_key"
    PICK {
        bigint pick_key PK
        varchar pick_id
        int product_key FK
        int order_key FK
        int pick_volume
        varchar quantity_unit
        smallint year
        tinyint month
        tinyint quarter
        int order_duration
    }
    PRODUCT {
        int product_key PK
        varchar product_id
        varchar product_description
        varchar product_group
        varchar warehouse_section
    }
    ORDER {
        int order_key PK
        varchar order_id
        int origin
        int position_in_order
    }
```

**KPIs:** pick volume, number of pick lines, number of picks, and order duration (minutes from the first to the last scan of a pick).

## Cleaning rules (staging)

- `pick_id` = order id + year, so one order can be tracked per year
- `order_duration` = minutes between the first and last timestamp of a pick
- Picks are joined with product data on `product_id` (text, keeps leading zeros such as `000052`)
- Rows without a product description or product group are removed
- Rows with `pick_volume <= 0` are removed

## Row-count validation

The results were checked against the reference counts of the case study:

| Table | Rows loaded | Reference | Difference |
|---|---:|---:|---:|
| `obeta_staging.pick_data` | 33,888,990 | 33,888,990 | 0 |
| `obeta_staging.pickoperations` | 33,698,616 | 33,697,712 | +904 (0.003%) |
| `obeta_production.product` | 142,771 | 142,739 | +32 |
| `obeta_production.order` | 28,791,777 | 28,791,195 | +582 |
| `obeta_production.pick` | 33,698,616 | 33,697,712 | +904 (0.003%) |

The small surplus comes from the product file: the SQL loader keeps 913 product rows that the reference tool dropped while reading the file. The summary tables reconcile exactly with the fact table (33,698,616 pick lines).

## Power BI report

The report is saved as a **Power BI Project** (`powerbi/OBETA.pbip`), so the model (TMDL) and the report pages (PBIR) are readable text files under version control.

- **Overview:** KPI cards, pick lines per month, pick lines by warehouse section, picks by order duration
- **Products:** pick volume by product group, top products
- **Order Duration:** average order duration per month and per origin

| Products | Order duration |
|---|---|
| ![Products](docs/images/powerbi_products.jpg) | ![Order duration](docs/images/powerbi_order_duration.jpg) |

Power BI's MySQL connector only supports Import mode, so the report reads the small monthly summary tables (3.8M rows) instead of the 62M-row star schema.

## How to run

Requirements: MySQL 8, Power BI Desktop with MySQL Connector/NET, Windows PowerShell.

1. Put the three CSV files in `data/raw/` as `warehouse_section.csv`, `product_data.csv` and `pick_data.csv`.
2. In MySQL Workbench, logged in as root: open `sql/00_admin_setup.sql`, replace `CHANGE_ME` with a password, and run it. This creates both databases and a project user.
3. Save the login once (it asks for the password and stores it encrypted):
   ```powershell
   mysql_config_editor set --login-path=obeta --host=localhost --user=obeta_user --password
   ```
4. Run the pipeline (about 2.5 hours on a 16 GB laptop):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\run_pipeline.ps1
   ```
   To restart from a step, add `-From 3`, for example.
5. Open `powerbi/OBETA.pbip`, click **Refresh**, and log in with `obeta_user`.

| Step | Script | Time |
|---|---|---|
| 1 | `01_raw_to_staging.sql` | 8 min |
| 2 | `02_clean_staging.sql` | 22 min |
| 3 | `03_staging_to_production.sql` | 90 min |
| 4 | `04_reporting_tables.sql` | 20 min |

## Prefer Tableau Prep?

`etl/tableau_option/` holds the same ETL as Tableau Prep flows (Flow 1 and 2) and a Python script (Flow 3). Open them in Tableau Prep and change the file paths and database login to your own.

## Project structure

```
├── sql/                   SQL pipeline (setup, staging, star schema, reporting)
├── run_pipeline.ps1       runs all SQL steps in order
├── powerbi/               Power BI project (TMDL model + report)
├── etl/tableau_option/    optional Tableau Prep / Python flows
├── docs/images/           report screenshots
└── data/raw/              source CSV files (not in git)
```

## Tech stack

MySQL 8 · SQL (LOAD DATA, CTEs, surrogate keys, foreign keys) · Power BI (TMDL, DAX) · PowerShell · Git
