select
    profile_dimension,
    profile_value,
    distinct_members,
    member_months_at_risk,
    churned_spells,
    monthly_churn_rate,
    explicit_cancel_share,
    manual_non_renewal_share,
    auto_renew_lapse_share,
    other_churn_share,
    churned_mrr_ntd,
    avg_monthly_hours,
    avg_active_days,
    row_number() over (
        partition by profile_dimension
        order by monthly_churn_rate desc, distinct_members desc
    )::integer as churn_rank_in_dimension
from {{ ref('mart_churn_profiles') }}
where
    meets_privacy_threshold
    and profile_dimension != 'pre_churn_usage_trend'
order by
    profile_dimension asc,
    churn_rank_in_dimension asc
