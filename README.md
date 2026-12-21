# Subscription churn analytics

I built this project to analyze subscriber churn, retention cohorts, monthly recurring revenue (MRR), and channel unit economics on real music-streaming billing data using DuckDB and dbt.

The dataset comes from the Kaggle WSDM 2017 KKBox Churn Prediction Challenge (credit to KKBox and the WSDM 2017 organizers). It contains anonymized member records, subscription transactions from 2015-01 through 2017-03, daily listening logs, and competition churn labels.

## Business questions

1. In which month of subscription life do members leave, split by plan length and auto-renew?
2. Which subscriber segments churn fastest across auto-renew status, payment method, plan length, discounts or free trials, registration channel, age band, and city?
3. How much MRR is lost to churn each month, and how does it split between voluntary/manual exits and passive auto-renew lapses?
4. Do discounted plans and free trials retain worse than full-price plans?
5. Does listening activity drop before a subscriber churns?
6. Which registration channels produce the strongest LTV/CAC under stated gross margin and acquisition cost assumptions?

## Architecture

Raw CSV archives stay local because Kaggle competition terms forbid redistributing them. The pipeline converts raw files into typed Parquet files, then models them inside a local DuckDB warehouse with dbt:

```text
Kaggle CLI (local credentials) -> data/raw/*.7z
  -> scripts/load_raw.py       -> data/bronze/*.parquet (ZSTD typed Parquet)
  -> dbt-duckdb (data/warehouse.duckdb)
       staging:      stg_members, stg_transactions, stg_transactions_dedup,
                     stg_transactions_rejected, stg_churn_labels, stg_user_logs
       intermediate: int_transactions_clean, int_membership_spells, int_churn_events
       marts:        member-month facts, MRR bridge, cohort retention,
                     unit economics, churn profiles (in progress)
```

Automated CI in `.github/workflows/ci.yml` runs Python linting, formatting checks, unit tests, SQLFluff linting, and a full `dbt build` against small synthetic CSV fixtures under `dbt/seeds/fixtures/` that match the bronze Parquet schema.

## Data scale and validation

Running the staging and intermediate models on the full KKBox dataset produces these counts:

| Layer or check | Result |
| --- | --- |
| Raw transactions union (`v1` + `v2`) | 22,978,755 rows (3,339 exact duplicates removed) |
| Clean transactions (`int_transactions_clean`) | 22,953,407 rows across 2,425,659 members |
| Quarantined transactions (`stg_transactions_rejected`) | 22,009 rows (out-of-range expiry, unrecoverable `plan_days <= 0`, or `expire < tx_date`) |
| Members (`stg_members`) | 6,769,473 rows (2,420,503 registered before 2015) |
| Membership spells (`int_membership_spells`) | 3,095,508 continuous spells across 2,409,652 members |
| Confirmed churned spells (`int_churn_events`) | 1,848,284 (973,174 manual non-renewal, 600,337 explicit cancel, 274,773 auto-renew lapse) |
| Right-censored spells | 1,247,224 (within 30 days of the 2017-03-31 observation cutoff) |
| Monthly listening logs (`stg_user_logs`) | 27,862,865 member-months across 5,339,422 members (33.0 mean hours/month, 16.47 median) |
| Validation vs Kaggle `train.csv` (Feb 2017) | 97.72% agreement across 992,914 matched members (98.98% precision, 64.95% recall) |

During validation I found 147,193 daily listening rows with durations above 86,400 seconds (up to `9.22e15` seconds from signed-integer overflow) and 61,493 rows with negative durations. `stg_user_logs` excludes daily values outside `[0, 86400]` seconds from listening totals and tracks them in `negative_secs_days` and `outlier_secs_days`.

## Metric definitions and decisions

Every business rule lives in SQL and is documented once before any downstream reporting:

- [docs/metrics.md](docs/metrics.md) defines cleaning rules, membership spell stitching, 30-day churn confirmation, MRR and recognized revenue, cohort retention, and LTV/CAC assumptions.
- [docs/adr/0001-data-source.md](docs/adr/0001-data-source.md) records the dataset choice and Kaggle publication boundaries.
- [docs/adr/0002-churn-and-mrr-definitions.md](docs/adr/0002-churn-and-mrr-definitions.md) records the modeling decisions behind spell chaining, right-censoring, and MRR calculation.

## Repository layout

- `scripts/` holds environment checks (`check_env.py`), Kaggle download (`download_raw.py`), CSV-to-Parquet loading (`load_raw.py`), and data profiling (`profile_raw.py`).
- `tests/` holds 27 pytest unit tests covering the ingestion scripts.
- `dbt/` holds the `dbt-duckdb` project, staging and intermediate models, singular invariant tests, native dbt unit tests, `validate_churn_vs_train.sql`, and synthetic CI fixtures.
- `docs/` holds metric specifications and architecture decision records.

## How to run

Install dependencies with [uv](https://docs.astral.sh/uv/) (Python 3.12):

```bash
uv sync --frozen
```

Run the full local check suite without Kaggle data (uses synthetic fixtures):

```bash
uv run ruff check scripts tests
uv run ruff format --check scripts tests
uv run pytest -v
uv run sqlfluff lint dbt/models dbt/tests dbt/analyses
uv run dbt build --project-dir dbt --profiles-dir dbt --target ci --vars '{"use_fixtures": true}'
```

To run against the full KKBox dataset locally:

1. Accept the rules on the Kaggle WSDM KKBox Churn Prediction Challenge page and place your Kaggle API token in `~/.kaggle/access_token` (mode `600`).
2. Install `7z` (`brew install sevenzip` on macOS) and check local prerequisites:

```bash
uv run python -m scripts.check_env
```

3. Download archives, convert them to typed Parquet, and build the DuckDB warehouse:

```bash
uv run python -m scripts.download_raw
uv run python -m scripts.load_raw
uv run dbt build --project-dir dbt --profiles-dir dbt --target dev --exclude resource_type:seed
```

The monthly aggregation of `stg_user_logs` across 410.5M daily rows runs sequentially by quarter to keep memory under 4 GB on a 16 GB laptop and takes about 6 minutes.

## Data limits and publication rules

- Raw files (`data/`), local DuckDB warehouses (`*.duckdb`), Parquet files (`*.parquet`), and member identifiers (`msno`) are never committed to this repository.
- Transaction history spans 2015-01 through 2017-03 in New Taiwan Dollars (NTD). Members registered before 2015 are left-censored, and spells ending within 30 days of 2017-03-31 are right-censored.
- Member demographics are sparse: 67.1% of raw ages are zero or negative, and 65.4% of gender values are missing. Both map to `unknown`.
- KKBox does not include acquisition cost (CAC) or gross margin tables. Any unit economics output labels margin and CAC explicitly as assumptions with sensitivity bands.
