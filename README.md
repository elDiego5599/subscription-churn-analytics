# Subscription churn analytics

I built this project to analyze subscriber churn, cohort retention, monthly recurring revenue (MRR), and channel unit economics on real music-streaming billing data using DuckDB, dbt, and Power BI.

The dataset comes from the Kaggle WSDM 2017 KKBox Churn Prediction Challenge (credit to KKBox and the WSDM 2017 organizers). It includes anonymized member records, subscription transactions from 2015-01 through 2017-03, daily listening logs, and competition churn labels.

For the business summary and sized recommendations, see the one-page executive memo in [docs/memo.md](docs/memo.md) or [docs/memo.pdf](docs/memo.pdf).

## Business questions and findings

All revenue-loss and pricing figures use the clean 14-month window from 2016-01 through 2017-02 unless noted otherwise, avoiding the spring 2015 zero-day transaction anomaly and the provisional March 2017 right-censoring cutoff.

1. When do subscribers leave? Across 26 paid acquisition cohorts (1,236,007 members, excluding pre-2015 left-censored legacy accounts), active cohort retention drops 14.6% in Month 1 (85.4% retained across 25 cohorts), reaches 75.3% at Month 6 (20 cohorts), and reaches 68.5% at Month 12 (14 cohorts). Auto-renew cohorts retain 76.1% at Month 12 versus 57.1% for manual cohorts (+18.9 pp). Multi-month plans drop sharply at renewal boundaries (quarterly at M3/M4, semiannual at M6/M7, annual at M13/M14). Active retention includes reactivations; an August 2016 reactivation wave (16.3M NTD) lifts mid-tenure curves on early 2016 cohorts.
2. Which segments churn fastest? In the clean window, manual plans churn at 8.62% per month versus 3.45% for auto-renew (a 60% relative difference). Across the full complete window (2015-01 to 2017-02), users aged 13 to 24 (9.25%) and manual-heavy channels (`channel_4` at 10.98%, `channel_3` at 9.34%) churn fastest, while `channel_7` (4.31%) churns least among major channels (excluding small `channel_13` at 3.21%, 2,901 members).
3. How much MRR is lost to churn each month? Over the 14 clean months, ending MRR grew 26.2% from 120.5M NTD to 152.1M NTD (0.00 NTD bridge residual), while churn removed 98.4M NTD (7.03M NTD/mo, 5.30% weighted monthly gross MRR churn). Voluntary and manual exits accounted for 77.7% (47.2M NTD manual non-renewals, 29.2M NTD explicit cancellations), passive auto-renew lapses accounted for 19.3% (19.0M NTD, including an 11.8M NTD spike in March 2016), and `other` accounted for 3.0%.
4. Do discounts and free trials retain worse? Free-trial users churn at 9.81% per month in the clean window (2.18x full-price 4.51%), and full-window trial-to-paid conversion is 17.2%. Discount-only users retain better than full-price users in the clean window (2.65%, 0.59x full price). Their higher full-window rate (5.99%) comes from a 56.9% `other` churn share caused by spring 2015 imputed-duration records.
5. Does listening drop before churn? Across the full window, members whose listening hours fell by more than 50% from month `t-2` to `t-1` churned at 7.18%, versus 5.34% for stable listeners (1.34x). Members with no prior-month usage churned at 8.68% (1.63x).
6. Which channels show the strongest LTV/CAC? Under an assumed 30% music-streaming gross margin (25% to 35% sensitivity), 12-month empirical LTV across 813,743 eligible members is 332.71 NTD (max CAC at 3:1 is 110.90 NTD; 2.22x LTV:CAC at an illustrative 150 NTD CAC). By channel: `channel_9` leads at 352.97 NTD LTV (117.66 NTD max CAC), followed by `channel_7` (338.35 / 112.78), `channel_3` (321.49 / 107.16), `channel_4` (308.47 / 102.82), and `unknown` (304.65 / 101.55).

## Recommendations

| Action | Affected segment and baseline | Sized annual MRR impact | Metric to track |
| --- | --- | --- | --- |
| Convert manual plans to auto-renew billing | Manual renewal (8.62% vs 3.45% clean-window monthly churn; 47.2M NTD lost in 14m, 40.5M NTD/yr annualized) | ~2.4M to 4.9M NTD/yr observational upper bound at 10% to 20% conversion if migrated users match auto-renew churn | Auto-renew share, M1 active retention |
| Add pre-expiry reminders and payment retries | Passive auto-renew lapses (7.2M NTD over 13 non-spike months = 6.7M NTD/yr; 19.0M NTD incl. 11.8M Mar 2016 spike) | ~2.0M NTD/yr ex-spike at 30% recovery (0.6M NTD/yr GP at 30% assumed GM); up to ~4.9M NTD/yr (1.5M GP) incl. spike | 30-day lapse recovery rate, billing spike alerts |
| Target Month 1, free trials, and >50% usage drops | M1 drop (14.6%), clean-window free trials (9.81% churn; 17.2% full-window conversion), >50% usage drop (7.18% vs 5.34%) | ~2.5M NTD/yr saved per 10% cut in clean-window explicit cancels (25.0M NTD/yr annualized; 0.75M GP at 30% assumed GM) | M1 retention, trial-to-paid %, 30-day save rate |

## Power BI report

The three-page report reads exclusively from the aggregated CSV marts in [powerbi/data/](powerbi/data/). All business logic stays in dbt SQL; DAX only aggregates pre-modeled columns. You can open the standalone Import-mode file [powerbi/subscription_churn_analytics.pbix](powerbi/subscription_churn_analytics.pbix) or inspect the PBIP, TMDL, and PBIR source files in [powerbi/report/](powerbi/report/).

### Executive overview

MRR growth, monthly churn rate, total churned MRR, the 12-month empirical LTV/CAC scenario (labeled as an assumption), the clean-window MRR bridge waterfall, and the three sized recommendations.

![Executive overview](docs/assets/01_executive_overview.png)

### Cohort retention

Active cohort retention KPIs, the 2016-01 to 2017-02 retention heatmap, retention curves by plan length and auto-renew status, and matched net drop by month of life.

![Cohort retention](docs/assets/02_cohort_retention.png)

### Churn profiles and unit economics

Full-window churn rates by segment, pricing-tier comparisons (with the spring 2015 anomaly caveat), pre-churn listening-trend buckets, and channel 12-month empirical LTV versus max 3:1 CAC.

![Churn profiles and unit economics](docs/assets/03_churn_profiles.png)

## Architecture

Raw CSV archives stay local because Kaggle competition terms forbid redistributing them. A Python loader converts the archives to typed ZSTD Parquet files, dbt transforms them inside DuckDB, and an export script writes privacy-checked aggregated CSVs for Power BI:

```text
Kaggle CLI (local credentials) -> data/raw/*.7z
  -> scripts/load_raw.py       -> data/bronze/*.parquet (ZSTD typed Parquet)
  -> dbt-duckdb (data/warehouse.duckdb)
       staging:      stg_members, stg_transactions, stg_transactions_dedup,
                     stg_transactions_rejected, stg_churn_labels, stg_user_logs
       intermediate: int_transactions_clean, int_membership_spells,
                     int_churn_events, int_member_months
       marts:        5 dims (member, date, plan, payment_method, channel)
                     3 facts (transactions, member_month, churn_events)
                     4 marts (mrr_bridge, cohort_retention, unit_economics, churn_profiles)
       analyses:     q1..q6 business queries + validate_churn_vs_train
  -> scripts/export_marts.py   -> powerbi/data/*.csv (aggregated, no msno, >= 50 threshold)
  -> powerbi/subscription_churn_analytics.pbix + docs/assets/*.png + docs/memo.md/.pdf
```

GitHub Actions (`.github/workflows/ci.yml`) runs `ruff check`, `ruff format --check`, `pytest`, `sqlfluff lint`, `dbt build`, and `dbt docs generate` on every push and pull request using synthetic CSV fixtures under `dbt/seeds/fixtures/`.

## Data scale and validation

Running the full pipeline on the KKBox dataset produces these counts:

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
| Member-month fact (`fct_member_month`) | 26,144,200 rows |
| MRR bridge (`mart_mrr_bridge`) | 27 months, 0.00 NTD max absolute residual on complete months |
| Cohort retention (`mart_cohort_retention`) | 4,829 warehouse rows (3,189 exported CSV rows; M0 = 100%, no future leakage) |
| Unit economics (`mart_unit_economics`) | 80 warehouse rows (68 exported CSV rows) |
| Churn profiles (`mart_churn_profiles`) | 86 warehouse rows (82 exported CSV rows) |
| Exported Power BI CSV bundle (`powerbi/data/`) | 350 KiB across 4 CSV files, 0 `msno` columns |

Two data-quality issues shaped the model:

- Listening logs included 147,193 daily rows above 86,400 seconds (up to `9.22e15` seconds from signed-integer overflow) and 61,493 negative rows. `stg_user_logs` excludes values outside `[0, 86400]` from totals and tracks counts in `negative_secs_days` and `outlier_secs_days`.
- Starting in March 2015, non-cancel transactions include `payment_plan_days = 0` with positive `actual_amount_paid`, peaking in April and May 2015. Imputed durations preserve spell continuity while carrying zero MRR, creating 51.5M NTD of `other` MRR churn without spell exits. Revenue sizing therefore separates the clean 2016-01 to 2017-02 window from the full complete window.

## Metric definitions and decisions

- [docs/metrics.md](docs/metrics.md): single source of truth for cleaning, spell stitching, 30-day churn confirmation, MRR and recognized revenue, cohort retention, and LTV/CAC assumptions.
- [docs/adr/0001-data-source.md](docs/adr/0001-data-source.md): dataset selection and Kaggle publication boundaries.
- [docs/adr/0002-churn-and-mrr-definitions.md](docs/adr/0002-churn-and-mrr-definitions.md): spell chaining, right-censoring, and MRR calculation decisions.
- [docs/memo.md](docs/memo.md) and [docs/memo.pdf](docs/memo.pdf): one-page executive memo with findings and recommendations.

## Repository layout

- `scripts/`: `check_env.py`, `download_raw.py`, `load_raw.py`, `profile_raw.py`, and `export_marts.py`.
- `tests/`: 34 pytest unit tests covering ingestion, profiling, and mart export privacy checks.
- `dbt/`: `dbt-duckdb` project containing staging, intermediate, and mart models, singular invariant tests, native dbt unit tests, `analyses/q1..q6`, `validate_churn_vs_train.sql`, `seeds/assumptions/cac_assumptions.csv`, and synthetic CI fixtures.
- `powerbi/`: aggregated CSV marts (`data/`), PBIP/TMDL/PBIR source (`report/`), and standalone Import report (`subscription_churn_analytics.pbix`).
- `docs/`: metric specifications, ADRs, executive memo (`memo.md` and `memo.pdf`), and report screenshots (`assets/`).

## How to run

Install dependencies with [uv](https://docs.astral.sh/uv/) (Python 3.12):

```bash
uv sync --frozen
```

Run the full CI check suite without Kaggle data (uses synthetic fixtures):

```bash
uv run ruff check scripts tests
uv run ruff format --check scripts tests
uv run pytest -v
uv run sqlfluff lint --disable-progress-bar dbt/models dbt/tests dbt/analyses
uv run dbt build --project-dir dbt --profiles-dir dbt --target ci --vars '{"use_fixtures": true}'
uv run dbt docs generate --project-dir dbt --profiles-dir dbt --target ci --vars '{"use_fixtures": true}'
```

To rebuild against the full KKBox dataset locally:

1. Accept the rules on the Kaggle WSDM KKBox Churn Prediction Challenge page and store your API token at `~/.kaggle/access_token` (mode `600`).
2. Install `7z` (`brew install sevenzip` on macOS) and verify prerequisites:

```bash
uv run python -m scripts.check_env
```

3. Download archives, convert to typed Parquet, build the DuckDB warehouse, and export the aggregated CSVs for Power BI:

```bash
uv run python -m scripts.download_raw
uv run python -m scripts.load_raw
uv run dbt build --project-dir dbt --profiles-dir dbt --target dev --exclude resource_type:seed
uv run python -m scripts.export_marts
```

The monthly aggregation of `stg_user_logs` across 410.5M daily rows runs sequentially by quarter to keep memory under 4 GB on a 16 GB laptop and takes about 6 minutes.

## Data limits and publication rules

- Raw files (`data/`), local DuckDB warehouses (`*.duckdb`), Parquet files (`*.parquet`), and member identifiers (`msno`) are never committed. Exported marts enforce `member_count >= 50` cell suppression (and `cohort_size_members >= 50` for cohort retention; late-tenure rows from cohorts of at least 101 members can show 33 to 49 retained members).
- Transaction history spans 2015-01 through 2017-03 in New Taiwan Dollars (NTD). Pre-2015 registrations with early-2015 activity are left-censored, and spells ending within 30 days of 2017-03-31 are right-censored.
- Member demographics are sparse: 67.1% of raw ages are zero or negative, and 65.4% of gender values are missing. Both map to `unknown`.
- KKBox provides no CAC or gross margin records. Margin and CAC outputs are labeled assumptions with sensitivity ranges.
- All comparisons are observational; test product changes with controlled experiments before treating modeled savings as realized revenue.
