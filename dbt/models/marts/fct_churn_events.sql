select
    e.spell_id,
    e.msno,
    e.spell_number,
    e.spell_start_date,
    e.spell_end_date,
    date_trunc('month', e.spell_end_date)::date as end_month,
    e.grace_gap_days,
    e.spell_tx_count,
    e.paid_tx_count,
    e.has_free_tx,
    e.has_discount_tx,
    e.terminal_payment_method_id,
    e.modal_payment_method_id,
    e.terminal_plan_days,
    case
        when e.terminal_plan_days < 28 then 'short_pass'
        when e.terminal_plan_days <= 35 then 'monthly'
        when e.terminal_plan_days <= 120 then 'quarterly'
        when e.terminal_plan_days <= 270 then 'semiannual'
        else 'annual'
    end as terminal_plan_bucket,
    e.terminal_is_auto_renew,
    e.terminal_has_cancel,
    e.terminal_mrr_ntd,
    e.snapshot_cutoff_date,
    e.is_right_censored,
    e.churn_status,
    e.churn_date,
    e.churn_confirmation_date,
    e.churn_cause,
    e.churn_group,
    e.is_reactivated_later,
    e.days_to_reactivation,
    coalesce(d.registered_via, -1) as registered_via,
    coalesce(d.city, -1) as city,
    coalesce(d.age_band, 'unknown') as age_band,
    coalesce(d.gender_clean, 'unknown') as gender_clean,
    coalesce(d.is_left_censored, false) as is_left_censored,
    l0.total_hours as usage_hours_m0,
    l1.total_hours as usage_hours_m1,
    l2.total_hours as usage_hours_m2,
    l0.active_days as active_days_m0,
    l1.active_days as active_days_m1,
    l2.active_days as active_days_m2,
    case
        when l1.total_hours > 0 and l0.total_hours is not null
            then round((l0.total_hours - l1.total_hours) / l1.total_hours, 4)
    end as usage_drop_pct_m1_to_m0
from {{ ref('int_churn_events') }} as e
left join {{ ref('dim_member') }} as d
    on e.msno = d.msno
left join {{ ref('stg_user_logs') }} as l0
    on
        e.msno = l0.msno
        and date_trunc('month', e.spell_end_date)::date = l0.log_month
left join {{ ref('stg_user_logs') }} as l1
    on
        e.msno = l1.msno
        and (date_trunc('month', e.spell_end_date) - interval 1 month)::date = l1.log_month
left join {{ ref('stg_user_logs') }} as l2
    on
        e.msno = l2.msno
        and (date_trunc('month', e.spell_end_date) - interval 2 month)::date = l2.log_month
