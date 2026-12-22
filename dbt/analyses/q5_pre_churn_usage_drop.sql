with usage_profiles as (
    select
        profile_value as usage_trend_bucket,
        distinct_members,
        member_months_at_risk,
        churned_spells,
        monthly_churn_rate,
        churned_mrr_ntd,
        avg_monthly_hours,
        avg_active_days
    from {{ ref('mart_churn_profiles') }}
    where
        profile_dimension = 'pre_churn_usage_trend'
        and meets_privacy_threshold
),

baseline as (
    select monthly_churn_rate as stable_churn_rate
    from usage_profiles
    where usage_trend_bucket = 'stable'
)

select
    u.usage_trend_bucket,
    u.distinct_members,
    u.member_months_at_risk,
    u.churned_spells,
    u.monthly_churn_rate,
    round(u.monthly_churn_rate - b.stable_churn_rate, 4) as churn_diff_vs_stable_pp,
    round(
        u.monthly_churn_rate / nullif(b.stable_churn_rate, 0),
        2
    ) as churn_relative_risk_vs_stable,
    u.churned_mrr_ntd,
    u.avg_monthly_hours,
    u.avg_active_days
from usage_profiles as u
left join baseline as b
    on true
order by u.monthly_churn_rate desc
