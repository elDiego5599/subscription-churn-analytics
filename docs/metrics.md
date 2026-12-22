# Metric definitions

This document is the single source of truth for every business metric in this repository. Each metric has one SQL implementation in dbt. Power BI DAX only aggregates the modeled mart columns and never redefines business logic.

## Scope and currency

The analysis uses the WSDM - KKBox's Churn Prediction Challenge dataset on Kaggle. Transactions span roughly January 2015 through March 2017, while member registration dates go back to 2004. All monetary values are in New Taiwan Dollars (NTD).

## Transaction cleaning and quarantine

Source models union `transactions.csv` and `transactions_v2.csv`, which overlap in February 2017. Raw rows stay immutable in bronze Parquet files.

`int_transactions_clean` removes exact full-row duplicates across the union first and logs the removed count (`exact_duplicates_removed_count`). Same-day rows are kept as atomic events rather than collapsed, because a purchase and a cancellation or two distinct plans can occur on the same date. Same-day ordering is deterministic: `transaction_date ASC`, `is_cancel ASC`, `membership_expire_date ASC`, `actual_amount_paid DESC`, `payment_plan_days DESC`, then source-row hash.

After deduplication, rows with broken coverage go to `stg_transactions_rejected` for audit reconciliation instead of being dropped silently:

- Any row where `transaction_date` falls outside `2015-01-01` to `2017-12-31`, or `membership_expire_date` falls outside `2015-01-01` to `2020-01-01`.
- Non-cancel rows (`is_cancel = 0`) where `membership_expire_date < transaction_date`.
- Non-cancel rows where `payment_plan_days > 450`.
- Non-cancel rows where `payment_plan_days <= 0` and duration cannot be inferred cleanly from `membership_expire_date - transaction_date` (1 to 450 days). Any inferred duration is flagged with `is_duration_imputed = true`, kept only for spell continuity, and excluded from both the numerator and denominator of MRR and recognized revenue (`mrr_ntd = 0`, `recognized_revenue_ntd = 0`).

The reconciliation invariant is: `count(int_transactions_clean) + count(stg_transactions_rejected) + exact_duplicates_removed_count = count(raw_union)`.

Zero-amount non-cancel transactions (`actual_amount_paid = 0`, `is_cancel = 0`) represent trials, promos, or bundles. They remain in the clean table with `is_free_tx = true` so they preserve membership continuity, while contributing `0` to MRR and recognized revenue. `plan_list_price` is stored separately as a reference column (`list_mrr_ntd`) and is never booked as earned revenue. Rows with `0 < actual_amount_paid < plan_list_price` carry `is_discount_tx = true`.

All `YYYYMMDD` integers are parsed with `strptime(cast(col as varchar), '%Y%m%d')`.

## Membership spells

A membership spell (`int_membership_spells`) represents a continuous stretch of paid or trial subscription coverage for one member (`msno`), allowing gaps of up to 30 calendar days.

For each valid non-cancel row, effective coverage is the half-open interval `[service_start_date, effective_expire_date)`, so `effective_expire_date - service_start_date` equals `payment_plan_days` without off-by-one distortion. Because KKBox logs already store the extended expiration date on renewals, `effective_expire_date = membership_expire_date` directly (never add `payment_plan_days` onto a prior expiry). `service_start_date = GREATEST(transaction_date, membership_expire_date - payment_plan_days)` for spell bounds; when allocating daily revenue across overlapping renewals, coverage starts at `GREATEST(service_start_date, prior_effective_expire_date)` so no calendar day is billed twice.

Cancellation rows (`is_cancel = 1`) never create service days and never contribute revenue. In KKBox transaction logs, a cancellation row often carries the end date of the already-paid cycle rather than the day the user clicked cancel. Therefore, a cancellation disables auto-renew expectation and truncates `effective_expire_date` via `LEAST(running_expire, cancel_expire)` only when `cancel_expire` falls within `2015-01-01` to `2020-01-01`, is at or after the cancellation `transaction_date`, and is strictly earlier than the active cycle end.

To build spells without overlapping intervals or false splits from nested plans, intervals are sorted per member and merged using a cumulative running maximum of prior expiration dates (`MAX(effective_expire_date) OVER (...)`), never `LAG(effective_expire_date)`. When the next interval starts within 30 days of the running maximum (`next_start <= running_max_expire + 30`), it stays inside the same spell; otherwise a new spell opens. The length of any stitched gap is stored in `grace_gap_days` and never counts as paid service days.

A dbt singular test asserts that finalized spells never overlap for any `msno`.

## Churn events, censoring, and label validation

A churn event (`int_churn_events`, `fct_churn_events`) occurs at `spell_end_date` when no valid non-cancel renewal begins in the window `(spell_end_date, spell_end_date + 30 days]`. Churn confirmation happens at `spell_end_date + 30 days`.

Because the transaction history ends near March 31, 2017, any spell whose 30-day observation window crosses the end of observed transactions is right-censored:

```sql
is_right_censored = (spell_end_date > max_observed_tx_date - INTERVAL 30 DAY)
```

Right-censored spells receive `churn_status = 'right_censored'` and are excluded from churn-rate denominators and survival hazards after their last observable month. Every reported churn metric states the snapshot cutoff date.

Derived churn labels are validated against Kaggle's `train.csv` (February 2017 expirations, whose 30-day renewal window falls inside March 2017 in `transactions_v2.csv`). The validation excludes `train_v2.csv`, because its March 2017 expirations depend on unobserved April 2017 renewals. The validation output records the agreement rate, confusion matrix, and sample disagreement categories (such as cancel-then-resubscribe or delayed settlement) without tuning business rules to force a 100% match.

## Churn cause taxonomy

Each confirmed churn event receives one mutually exclusive cause from the spell's terminal billing cycle. Explicit cancellation takes precedence over auto-renew flags:

| `churn_cause` | Rule | Executive rollup (`churn_group`) |
| --- | --- | --- |
| `explicit_cancel` | `is_cancel = 1` on the terminal cycle or during the 30-day grace window | `voluntary_or_manual` |
| `manual_non_renewal` | No cancel event and `is_auto_renew = 0` on the last non-cancel row | `voluntary_or_manual` |
| `auto_renew_lapse` | No cancel event and `is_auto_renew = 1` on the last non-cancel row | `passive` |

`auto_renew_lapse` is an operational proxy for failed recurring payment (such as card expiry or insufficient funds), not a direct processor decline code. Keeping `manual_non_renewal` distinct from `explicit_cancel` preserves the behavioral difference between actively canceling a plan and letting a prepaid or one-off plan expire. The terminal cycle's `payment_method_id` is stored alongside the spell's most common payment method so payment-method switches before failure remain visible.

## MRR, recognized revenue, and MRR bridge

Two revenue measures are modeled in `fct_member_month` and kept separate to prevent calendar-length distortion or promo inflation:

- End-of-month active MRR (`mrr_ntd`): run-rate at the last day of each calendar month, equal to `actual_amount_paid * 30.0 / payment_plan_days` for active paid plans with `payment_plan_days >= 28` and `is_duration_imputed = false`. Using `30.0` keeps a standard 149 NTD / 30-day plan at exactly `149.00 NTD` in both February and March. Zero-paid promos contribute `0`. Plans shorter than 28 days are tracked separately in `short_plan_revenue_ntd` so a 7-day pass never inflates annualized run-rate.
- Daily recognized revenue (`recognized_revenue_ntd`): `actual_amount_paid / payment_plan_days` allocated across each covered service day in `[revenue_start_date, effective_expire_date)` and summed by calendar month (for `is_duration_imputed = false`). This measure captures short plans and exact realized cash per month, and it feeds empirical LTV.

When a member sits inside a stitched `<= 30 day` grace gap at month-end, they carry `is_in_grace_eom = true` and retain their prior run-rate in `active_in_grace_mrr_ntd`. In `mart_mrr_bridge`, total tracked MRR equals `active_paid_mrr_ntd + active_in_grace_mrr_ntd`, and both components appear as separate columns:

- Moving from `active_paid` into `active_in_grace` produces `0` bridge movement.
- Renewing within 30 days returns the member to `active_paid`, recording only any price delta in `expansion_mrr` or `contraction_mrr`.
- Failing to renew within 30 days removes the held amount through `churned_mrr`, attributed to the expiration month.

Because March 2017 outcomes cross the right-censoring boundary, the March 2017 row of `mart_mrr_bridge` is flagged provisional.

The monthly MRR bridge (`mart_mrr_bridge`) reconciles opening to closing total tracked MRR:

```text
starting_mrr + new_mrr + reactivation_mrr + expansion_mrr - contraction_mrr - churned_mrr = ending_mrr
```

A dbt singular test requires the absolute residual to stay within `0.01 NTD` for every complete month. Cash collected on `transaction_date` is reported separately and does not have to equal the MRR bridge.

## Cohorts and retention

A subscriber's cohort (`cohort_month`) is the first calendar month in which the member has a valid positive payment on a qualifying plan (`actual_amount_paid > 0`, `payment_plan_days >= 28`, `is_duration_imputed = false`). That qualifying plan defines `cohort_month_0_mrr_ntd` even if the plan expires or cancels before month-end, so short passes and intra-month cancels never break month `0 = 100%`. For month of life `k >= 1`, a member counts as active when their spell covers the end of month `cohort_month + k` (including flagged grace status). Trial-to-paid conversion is tracked separately inside `mart_churn_profiles` from first `is_free_tx = true` activity.

Member registrations begin in 2004, while transaction history starts in January 2015. Members are flagged `is_left_censored = true` when both conditions hold:

- `registration_init_time < '2015-01-01'`
- First observed transaction month is `2015-01` or `2015-02`

This isolates pre-existing subscribers with unknown prior tenure without discarding older free accounts that legitimately converted to paid plans in 2015 or 2016. Legacy left-censored members remain in the warehouse and are reported in a separate slice from acquisition cohorts.

`mart_cohort_retention` reports three retention metrics by cohort month and month of life `k`:

- Logo retention: active members at month `k` divided by cohort size at month `0`.
- Gross revenue retention (GRR): retained cohort MRR capped at month-`0` member MRR (excludes expansion) divided by cohort month-`0` MRR.
- Net revenue retention (NRR): total cohort MRR at month `k` (includes expansion and contraction) divided by cohort month-`0` MRR.

Month `0` equals `100%` by construction (enforced by a dbt singular test). Any cell where `cohort_month + k` exceeds the latest complete observable month is `NULL`, never `0`.

## Unit economics and revenue lost to churn

`mart_unit_economics` reports LTV using two distinct methods:

- Empirical LTV (primary): cumulative `recognized_revenue_ntd * gross_margin` per acquired paid member over fixed observed horizons (3, 6, 12, and 24 months), computed only over complete cohorts (or censoring-adjusted survival curves) so right-censoring does not pull averages down.
- Formula LTV (secondary ceiling): `(ARPU_monthly * gross_margin) / monthly_churn_rate`, segmented by `registered_via` and auto-renew status, where `ARPU_monthly = SUM(recognized_revenue_ntd) / COUNT(DISTINCT active_paid_member_months)` and `monthly_churn_rate = churned_members / opening_active_at_risk_members` (excluding right-censored spells). Because churn varies steeply with tenure, this figure is labeled as a steady-state reference rather than realized LTV.

Music streaming pays substantial content royalties to record labels and publishers, so software-style gross margins do not apply. Gross margin is parameterized as a dbt variable defaulting to `0.30` (30%), with sensitivity columns at `0.25` (25%), `0.30` (30%), and `0.35` (35%). Every margin-dependent column is marked as an unverified industry assumption.

CAC is absent from the KKBox dataset. The model handles it in two ways:

- Break-even max CAC at a 3:1 LTV:CAC target: `max_cac_3x_ntd = empirical_ltv_ntd / 3.0`, which requires no spend assumption.
- Illustrative CAC scenarios loaded from a seed (`cac_assumptions.csv`: `150`, `300`, `450`, and `600 NTD` per `registered_via` channel) with `is_assumption = true`. LTV:CAC and payback months (`CAC / (ARPU_monthly * gross_margin)`) are presented strictly as sensitivity scenarios, never as empirical findings.

Monthly revenue lost to churn is reported in three distinct forms:

- `churned_mrr_ntd`: monthly active run-rate leaving the bridge, split by `churn_cause`.
- `churned_gross_profit_ntd`: `churned_mrr_ntd * gross_margin` (assumption-labeled).
- `annualized_run_rate_lost_ntd`: `churned_mrr_ntd * 12`, labeled as annualized run-rate impact rather than realized cash loss.

## Known dataset anomalies and analysis windows

Starting in March 2015, KKBox logs include non-cancel transactions with `payment_plan_days = 0` and positive `actual_amount_paid`. Volume spikes in April 2015 (`187,165` rows, `30.41M NTD` cash collected) and May 2015 (`232,544` rows, `40.19M NTD`), then stabilizes near `71,000` rows per month (`~10.6M NTD`).

Per ADR 0002, imputed-duration rows preserve subscription continuity (`is_duration_imputed = true`) while carrying `mrr_ntd = 0` and `recognized_revenue_ntd = 0`. Across April and May 2015, that rule creates `51.5M NTD` of `other` MRR churn without a spell exit, raising full-window `other_churn_share` on `auto_renew` (`41.7%`) and `discount_user` (`56.9%`).

From `2016-01` through `2017-02`, `other` MRR churn stays between `1.7%` and `6.1%` (`3.0%` in February 2017), and 100% of true spell exits have an assigned churn cause. Rather than inventing revenue values for zero-day rows, the rules stay unchanged. Revenue-loss and discount/trial analyses report both the full complete window (`2015-01` to `2017-02`) and the clean `2016-01` to `2017-02` window, while keeping March 2017 flagged provisional.

For `mart_cohort_retention`, `meets_privacy_threshold` checks `cohort_size_members >= 50` (minimum exported cohort size is `101`); late-tenure rows may therefore show fewer than 50 remaining retained members from those cohorts.

## Metric ownership map

| Metric or output | Owning dbt model |
| --- | --- |
| Cleaned transactions and quarantine audit | `int_transactions_clean`, `stg_transactions_rejected` |
| Non-overlapping membership spells and grace days | `int_membership_spells` |
| Churn events, causes, censoring, and `train.csv` validation | `int_churn_events`, `fct_churn_events` |
| Monthly member state, EOM MRR, grace MRR, recognized revenue | `fct_member_month` |
| Monthly MRR bridge and reconciliation | `mart_mrr_bridge` |
| Acquisition cohorts, legacy slice, logo/GRR/NRR retention | `mart_cohort_retention` |
| Empirical LTV, formula ceiling, GM sensitivity, max CAC, scenarios | `mart_unit_economics` |
| Segment churn rates and discount/trial comparisons | `mart_churn_profiles` |
