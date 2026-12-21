# ADR 0002: Churn, membership spell, MRR, and unit economics definitions

Date: 2026-12-21
Status: Accepted

## Context

Subscription metrics on KKBox transaction logs involve several non-obvious edge cases: duplicate rows across v1/v2 files, zero-amount promotional periods, same-day purchase and cancellation rows, nested plan expirations, short passes under 30 days, a 30-day grace rule for churn, and truncated history at both ends of the dataset. Ambiguous definitions produce inconsistent numbers between SQL marts, dashboards, and memos.

## Decision

Standardize the following rules in dbt as documented in [docs/metrics.md](../metrics.md):

1. Cleaning and zero-paid promos: union `transactions` and `transactions_v2`, drop exact full-row duplicates first with logged counts, keep atomic same-day rows deterministically ordered (`is_cancel = 0` before `1`), and route invalid rows to `stg_transactions_rejected`. Keep `actual_amount_paid = 0` rows for spell continuity with `mrr_ntd = 0`, storing `plan_list_price` separately as reference. Imputed `payment_plan_days` values (when `plan_days <= 0` and `1 <= expire - tx_date <= 450`) are flagged and excluded from both the numerator and denominator of MRR and recognized revenue.
2. Membership spells: represent coverage as the half-open interval `[service_start_date, effective_expire_date)` using KKBox's extended `membership_expire_date` directly (never double-adding `payment_plan_days`). Never treat `is_cancel = 1` as paid service, and truncate active expiry via `LEAST(running_expire, cancel_expire)` only when the cancel row holds a valid, strictly earlier expiration date. Merge intervals separated by `<= 30 days` using a cumulative `MAX(effective_expire_date)` rather than `LAG()`.
3. Churn and validation: attribute churn to `spell_end_date` when no valid renewal begins within 30 days. Right-censor spells with `spell_end_date > max_observed_tx_date - INTERVAL 30 DAY`. Validate derived labels strictly against `train.csv` (February 2017 expirations) and exclude `train_v2.csv` (April 2017 renewals unobserved). Log mismatch categories without forcing label agreement.
4. Churn cause taxonomy: keep three mutually exclusive classes (`explicit_cancel`, `manual_non_renewal`, `auto_renew_lapse`), with an executive two-way rollup (`voluntary_or_manual` vs `passive`). Note explicitly that `auto_renew_lapse` is an operational proxy for payment failure.
5. MRR, grace window, and recognized revenue: use cash-based EOM active run-rate MRR (`actual_amount_paid * 30.0 / payment_plan_days`) only for plans with `payment_plan_days >= 28` and `is_duration_imputed = false`, holding shorter plans in `short_plan_revenue_ntd`. Keep members inside a stitched `<= 30 day` grace window inside the bridge's total tracked MRR as a separately exposed `active_in_grace_mrr_ntd` column (zero movement on entry; churn only if unrenewed after 30 days). Mark March 2017 bridge rows provisional. Maintain daily calendar-prorated `recognized_revenue_ntd` separately for empirical LTV.
6. Cohorts and left-censoring: define `cohort_month` as the first month with a valid qualifying paid plan (`actual_amount_paid > 0`, `payment_plan_days >= 28`, `is_duration_imputed = false`), locking month `0` to `100%`. Flag members as `is_left_censored = true` when `registration_init_time < '2015-01-01'` and first observed transaction month is `2015-01` or `2015-02`, reporting them separately from acquisition cohorts. Keep unobserved future cohort cells `NULL`.
7. Unit economics: report empirical cumulative gross profit from `recognized_revenue_ntd` (censoring-aware) as primary LTV and the steady-state formula as a secondary ceiling. Parameterize music-streaming gross margin at 30% base (25%, 30%, 35% sensitivity), report break-even `max_cac_3x_ntd = LTV / 3`, and load illustrative CAC scenarios from a clearly labeled assumption seed.

## Alternatives considered

- Booking `plan_list_price` as MRR on `actual_amount_paid = 0` promos: rejected because it inflates MRR and LTV with uncollected revenue and hides discount impact.
- Normalizing monthly run-rate with `30.44` instead of `30.0`: rejected because it distorts standard 30-day KKBox pricing (turning a 149 NTD plan into 151.19 NTD).
- Applying `30.0 / payment_plan_days` to short passes (`< 28 days`): rejected because a 7-day promo pass multiplies run-rate by 4.3x.
- Truncating spells to the cancel row's `transaction_date`: rejected because KKBox cancel rows commonly store the end of the already-paid cycle, so truncating to `transaction_date` erases paid tenure.
- Using `LAG(effective_expire_date)` for spell stitching: rejected because nested plans cause overlaps and false splits.
- Validating against `train_v2.csv`: rejected because its March 2017 expirations depend on April 2017 renewals outside `transactions_v2.csv`.
- Excluding all `2015-01` first transactions or all `registration_init_time < 2015-01-01` accounts: rejected because the first drops genuinely new January 2015 signups and the second drops older free users who legitimately converted later.
- Relying on the steady-state LTV formula alone: rejected because churn declines sharply with tenure and recent cohorts are right-censored.

## Consequences

- Every metric maps to one dbt model and is verified by dbt unit tests and singular invariant tests (zero overlapping spells, MRR bridge residual <= `0.01 NTD`, cohort month 0 = `100%`).
- Power BI visuals stay thin and only aggregate exported mart columns.
- Sensitivity toggles for gross margin and CAC keep unverified assumptions visually separated from observed billing data.
