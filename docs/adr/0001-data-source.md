# ADR 0001: Use KKBox WSDM 2017 dataset and enforce Kaggle publication boundaries

Date: 2026-12-21
Status: Accepted

## Context

I wanted a portfolio project that shows both analytics engineering and business-facing churn analysis on real subscription billing data. Synthetic SaaS datasets avoid messy billing anomalies (duplicate rows, cancellations, promo trials, and overlapping renewals), which makes the SQL modeling less convincing. Public e-commerce datasets like Olist consist mostly of one-time buyers (roughly 97%), so they cannot support MRR, renewal spells, or recurring churn analysis.

## Decision

Use the Kaggle WSDM - KKBox's Churn Prediction Challenge dataset for non-commercial educational and portfolio work, crediting KKBox and the WSDM 2017 organizers.

Because Kaggle competition terms prohibit redistributing raw competition data to third parties who have not accepted the rules, this repository enforces strict publication boundaries:

- Never commit raw data (`data/`), local databases (`*.duckdb`), Parquet files (`*.parquet`), or Kaggle credentials (`kaggle.json`, `access_token`, `.kaggle/`).
- Never commit member-level or transaction-level rows, or any row containing `msno`.
- Commit only source code, synthetic CI fixtures modeled on the real schema, documentation, Power BI screenshots, and strictly aggregated summary marts containing no `msno` and suppressing small cells below `member_count >= 50`.
- Commit the Power BI report (`.pbix`) only when it imports exclusively those aggregated summary CSVs.
- Require anyone reproducing the full run to accept the Kaggle competition rules under their own account and download the raw files locally.

## Alternatives considered

- Olist Brazilian E-Commerce dataset: rejected because one-time retail orders do not represent recurring subscription revenue or contract renewals.
- Synthetic SaaS dataset: rejected because clean generated data hides real-world data quality challenges such as overlapping renewals, free trials, and right-censoring.
- Publishing full DuckDB databases or sample raw rows in GitHub: rejected because it violates Kaggle data redistribution rules.

## Consequences

- Automated CI runs `dbt build` on small synthetic fixture seeds rather than real KKBox data.
- Reproducibility instructions point users to the official Kaggle competition page and a local download script using their own token.
- Known dataset limits carry into every analysis: NTD currency, roughly 2015-01 to 2017-03 transaction window (requiring left and right censoring), very large uncompressed `user_logs` (~30 GB, scoped during profiling), noisy member age (`bd`), heavily null `gender`, and no CAC or gross margin tables.
