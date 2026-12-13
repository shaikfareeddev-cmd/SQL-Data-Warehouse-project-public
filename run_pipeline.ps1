# Runs the whole OBETA warehouse load: raw CSV -> staging -> star schema.
# One-time preparation (see README):
#   1. Run sql/00_admin_setup.sql in MySQL Workbench as root.
#   2. Save the obeta_user login once (you type the password, it is stored encrypted):
#        mysql_config_editor set --login-path=obeta --host=localhost --user=obeta_user --password
# Then, from this folder:  .\run_pipeline.ps1
# Optional: .\run_pipeline.ps1 -From 2   (start at step 2)

param([int]$From = 1)

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$mysql = (Get-Command mysql -ErrorAction SilentlyContinue).Source
if (-not $mysql) { $mysql = 'C:\Program Files\MySQL\MySQL Server 8.0\bin\mysql.exe' }

$steps = @(
    @{ n = 1; file = 'sql/01_raw_to_staging.sql';         title = 'Load raw CSV files into staging' },
    @{ n = 2; file = 'sql/02_clean_staging.sql';          title = 'Clean data into pickoperations' },
    @{ n = 3; file = 'sql/03_staging_to_production.sql';  title = 'Build star schema (product, order, pick)' },
    @{ n = 4; file = 'sql/04_reporting_tables.sql';       title = 'Build Power BI summary tables' }
)

foreach ($s in $steps | Where-Object { $_.n -ge $From }) {
    $start = Get-Date
    Write-Host "`n=== Step $($s.n): $($s.title) ($($start.ToString('HH:mm:ss'))) ===" -ForegroundColor Cyan
    & $mysql --login-path=obeta --local-infile=1 --table -e "source $($s.file)"
    if ($LASTEXITCODE -ne 0) { throw "Step $($s.n) failed. Fix the error above, then run: .\run_pipeline.ps1 -From $($s.n)" }
    Write-Host ("Step {0} done in {1:N1} minutes" -f $s.n, ((Get-Date) - $start).TotalMinutes) -ForegroundColor Green
}
