select
    mm.msno,
    mm.month_start,
    mm.month_end,
    mm.snapshot_cutoff_date,
    mm.is_provisional_month,
    mm.is_covered_eom,
    mm.is_in_grace_eom,
    mm.is_active_eom,
    mm.active_paid_mrr_ntd,
    mm.active_in_grace_mrr_ntd,
    mm.total_tracked_mrr_ntd,
    mm.prev_tracked_mrr_ntd,
    mm.recognized_revenue_ntd,
    mm.short_plan_revenue_ntd,
    mm.cash_collected_ntd,
    mm.eom_payment_method_id,
    mm.eom_plan_days,
    mm.eom_plan_bucket,
    mm.eom_is_auto_renew,
    mm.has_free_tx_in_month,
    mm.has_discount_tx_in_month,
    mm.mrr_movement_type,
    mm.new_mrr_ntd,
    mm.reactivation_mrr_ntd,
    mm.expansion_mrr_ntd,
    mm.contraction_mrr_ntd,
    mm.churned_mrr_ntd,
    mm.churn_cause,
    mm.churn_group,
    coalesce(d.registered_via, -1) as registered_via,
    coalesce(d.city, -1) as city,
    coalesce(d.age_band, 'unknown') as age_band,
    coalesce(d.gender_clean, 'unknown') as gender_clean,
    d.cohort_month,
    d.cohort_month_0_mrr_ntd,
    d.cohort_plan_bucket,
    d.cohort_is_auto_renew,
    coalesce(d.is_left_censored, false) as is_left_censored,
    coalesce(d.ever_used_free_tx, false) as ever_used_free_tx,
    coalesce(d.ever_used_discount_tx, false) as ever_used_discount_tx,
    d.first_free_tx_month,
    d.first_discount_tx_month,
    case
        when d.cohort_month is not null
            then (
                (extract(year from mm.month_start) - extract(year from d.cohort_month)) * 12
                + (extract(month from mm.month_start) - extract(month from d.cohort_month))
            )::integer
    end as months_since_cohort,
    coalesce(ul.active_days, 0) as active_days,
    coalesce(ul.total_hours, 0.0) as total_hours,
    ul.completion_rate
from {{ ref('int_member_months') }} as mm
left join {{ ref('dim_member') }} as d
    on mm.msno = d.msno
left join {{ ref('stg_user_logs') }} as ul
    on
        mm.msno = ul.msno
        and mm.month_start = ul.log_month
