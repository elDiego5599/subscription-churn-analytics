with monthly_agg as (
    select
        month_start,
        month_end,
        is_provisional_month,
        round(sum(prev_tracked_mrr_ntd), 4) as starting_mrr_ntd,
        round(sum(new_mrr_ntd), 4) as new_mrr_ntd,
        round(sum(reactivation_mrr_ntd), 4) as reactivation_mrr_ntd,
        round(sum(expansion_mrr_ntd), 4) as expansion_mrr_ntd,
        round(sum(contraction_mrr_ntd), 4) as contraction_mrr_ntd,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(sum(active_paid_mrr_ntd), 4) as active_paid_mrr_ntd,
        round(sum(active_in_grace_mrr_ntd), 4) as active_in_grace_mrr_ntd,
        round(sum(total_tracked_mrr_ntd), 4) as ending_mrr_ntd,
        round(
            sum(churned_mrr_ntd) filter (where churn_cause = 'explicit_cancel'),
            4
        ) as churned_mrr_explicit_cancel_ntd,
        round(
            sum(churned_mrr_ntd) filter (where churn_cause = 'manual_non_renewal'),
            4
        ) as churned_mrr_manual_non_renewal_ntd,
        round(
            sum(churned_mrr_ntd) filter (where churn_cause = 'auto_renew_lapse'),
            4
        ) as churned_mrr_auto_renew_lapse_ntd,
        round(
            sum(churned_mrr_ntd) filter (
                where churn_cause is null or churn_cause not in (
                    'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                )
            ),
            4
        ) as churned_mrr_other_ntd,
        round(
            sum(churned_mrr_ntd) filter (where churn_group = 'voluntary_or_manual'),
            4
        ) as churned_mrr_voluntary_or_manual_ntd,
        round(
            sum(churned_mrr_ntd) filter (where churn_group = 'passive'),
            4
        ) as churned_mrr_passive_ntd,
        round(sum(recognized_revenue_ntd), 4) as recognized_revenue_ntd,
        round(sum(short_plan_revenue_ntd), 4) as short_plan_revenue_ntd,
        round(sum(cash_collected_ntd), 4) as cash_collected_ntd,
        count(*) filter (where is_covered_eom)::bigint as active_paid_members,
        count(*) filter (where is_in_grace_eom)::bigint as active_in_grace_members,
        count(*) filter (where is_active_eom)::bigint as total_active_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_members
    from {{ ref('fct_member_month') }}
    group by month_start, month_end, is_provisional_month
)

select
    month_start,
    month_end,
    is_provisional_month,
    starting_mrr_ntd,
    new_mrr_ntd,
    reactivation_mrr_ntd,
    expansion_mrr_ntd,
    contraction_mrr_ntd,
    churned_mrr_ntd,
    active_paid_mrr_ntd,
    active_in_grace_mrr_ntd,
    ending_mrr_ntd,
    round(
        starting_mrr_ntd
        + new_mrr_ntd
        + reactivation_mrr_ntd
        + expansion_mrr_ntd
        - contraction_mrr_ntd
        - churned_mrr_ntd
        - ending_mrr_ntd,
        4
    ) as reconciliation_residual_ntd,
    coalesce(churned_mrr_explicit_cancel_ntd, 0.0) as churned_mrr_explicit_cancel_ntd,
    coalesce(churned_mrr_manual_non_renewal_ntd, 0.0) as churned_mrr_manual_non_renewal_ntd,
    coalesce(churned_mrr_auto_renew_lapse_ntd, 0.0) as churned_mrr_auto_renew_lapse_ntd,
    coalesce(churned_mrr_other_ntd, 0.0) as churned_mrr_other_ntd,
    coalesce(churned_mrr_voluntary_or_manual_ntd, 0.0) as churned_mrr_voluntary_or_manual_ntd,
    coalesce(churned_mrr_passive_ntd, 0.0) as churned_mrr_passive_ntd,
    {{ var('gross_margin_rate') }}::double as gross_margin_assumption,
    true as is_margin_assumption,
    round(churned_mrr_ntd * {{ var('gross_margin_rate') }}, 4) as churned_gross_profit_ntd,
    round(churned_mrr_ntd * 12.0, 4) as annualized_run_rate_lost_ntd,
    recognized_revenue_ntd,
    short_plan_revenue_ntd,
    cash_collected_ntd,
    active_paid_members,
    active_in_grace_members,
    total_active_members,
    churned_members
from monthly_agg
order by month_start asc
