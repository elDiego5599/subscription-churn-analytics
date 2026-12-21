with member_months_enriched as (
    select
        curr.msno,
        curr.month_start,
        curr.prev_tracked_mrr_ntd,
        curr.mrr_movement_type,
        curr.churned_mrr_ntd,
        curr.churn_cause,
        curr.active_days,
        curr.total_hours,
        coalesce(curr.registered_via, -1) as registered_via,
        coalesce(curr.city, -1) as city,
        coalesce(curr.age_band, 'unknown') as age_band,
        case
            when prev.eom_is_auto_renew = 1 then 'auto_renew'
            when prev.eom_is_auto_renew = 0 then 'manual'
            else 'unknown'
        end as auto_renew_val,
        coalesce(prev.eom_payment_method_id::varchar, 'unknown') as payment_method_val,
        coalesce(prev.eom_plan_bucket, 'unknown') as plan_bucket_val,
        case
            when curr.ever_used_free_tx and curr.ever_used_discount_tx
                then 'free_and_discount_user'
            when curr.ever_used_free_tx then 'free_trial_user'
            when curr.ever_used_discount_tx then 'discount_user'
            else 'full_price_only'
        end as pricing_tier_val
    from {{ ref('fct_member_month') }} as curr
    left join {{ ref('fct_member_month') }} as prev
        on
            curr.msno = prev.msno
            and (curr.month_start - interval 1 month)::date = prev.month_start
    where
        not curr.is_provisional_month
        and curr.prev_tracked_mrr_ntd > 0
),

profile_unpivoted as (
    select
        'auto_renew' as profile_dimension,
        auto_renew_val as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched

    union all

    select
        'payment_method' as profile_dimension,
        payment_method_val as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched

    union all

    select
        'plan_bucket' as profile_dimension,
        plan_bucket_val as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched

    union all

    select
        'pricing_tier' as profile_dimension,
        pricing_tier_val as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched

    union all

    select
        'channel' as profile_dimension,
        case
            when registered_via = -1 then 'unknown'
            else concat('channel_', registered_via::varchar)
        end as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched

    union all

    select
        'age_band' as profile_dimension,
        age_band as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched

    union all

    select
        'city' as profile_dimension,
        case
            when city = -1 then 'unknown'
            else concat('city_', city::varchar)
        end as profile_value,
        msno,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours
    from member_months_enriched
),

trial_conversion as (
    select
        case
            when ever_used_free_tx and ever_used_discount_tx then 'free_and_discount_user'
            when ever_used_free_tx then 'free_trial_user'
        end as pricing_tier_val,
        round(
            count(*) filter (where cohort_month is not null)::double / nullif(count(*), 0),
            4
        ) as trial_to_paid_conversion_rate
    from {{ ref('dim_member') }}
    where ever_used_free_tx
    group by
        case
            when ever_used_free_tx and ever_used_discount_tx then 'free_and_discount_user'
            when ever_used_free_tx then 'free_trial_user'
        end
),

dim_profiles as (
    select
        p.profile_dimension,
        p.profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct p.msno)::bigint as distinct_members,
        count(*) filter (where p.mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where p.mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where p.mrr_movement_type = 'churn' and p.churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where p.mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where p.mrr_movement_type = 'churn' and p.churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where p.mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where p.mrr_movement_type = 'churn' and p.churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where p.mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(sum(p.churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(p.total_hours), 2) as avg_monthly_hours,
        round(avg(p.active_days), 2) as avg_active_days,
        case
            when p.profile_dimension = 'pricing_tier' then tc.trial_to_paid_conversion_rate
        end as trial_to_paid_conversion_rate
    from profile_unpivoted as p
    left join trial_conversion as tc
        on
            p.profile_dimension = 'pricing_tier'
            and p.profile_value = tc.pricing_tier_val
    group by p.profile_dimension, p.profile_value, tc.trial_to_paid_conversion_rate
),

usage_trend_profiles as (
    select
        'pre_churn_usage_trend' as profile_dimension,
        case
            when usage_hours_m1 is null or usage_hours_m1 <= 0 or usage_hours_m0 is null
                then 'no_prior_usage'
            when usage_drop_pct_m1_to_m0 <= -0.50 then 'drop_gt_50pct'
            when usage_drop_pct_m1_to_m0 <= -0.20 then 'drop_20_to_50pct'
            when usage_drop_pct_m1_to_m0 >= 0.20 then 'increase_gt_20pct'
            else 'stable'
        end as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where churn_status = 'churned')::bigint as churned_spells,
        round(
            count(*) filter (where churn_status = 'churned')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where churn_status = 'churned' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where churn_status = 'churned'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where churn_status = 'churned' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where churn_status = 'churned'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where churn_status = 'churned' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where churn_status = 'churned'), 0),
            4
        ) as auto_renew_lapse_share,
        round(sum(terminal_mrr_ntd) filter (where churn_status = 'churned'), 4) as churned_mrr_ntd,
        round(avg(usage_hours_m0), 2) as avg_monthly_hours,
        round(avg(active_days_m0), 2) as avg_active_days,
        null::double as trial_to_paid_conversion_rate
    from {{ ref('fct_churn_events') }}
    where not is_right_censored
    group by
        case
            when usage_hours_m1 is null or usage_hours_m1 <= 0 or usage_hours_m0 is null
                then 'no_prior_usage'
            when usage_drop_pct_m1_to_m0 <= -0.50 then 'drop_gt_50pct'
            when usage_drop_pct_m1_to_m0 <= -0.20 then 'drop_20_to_50pct'
            when usage_drop_pct_m1_to_m0 >= 0.20 then 'increase_gt_20pct'
            else 'stable'
        end
)

select
    profile_dimension,
    profile_value,
    member_months_at_risk,
    distinct_members,
    churned_spells,
    monthly_churn_rate,
    explicit_cancel_share,
    manual_non_renewal_share,
    auto_renew_lapse_share,
    coalesce(churned_mrr_ntd, 0.0) as churned_mrr_ntd,
    avg_monthly_hours,
    avg_active_days,
    trial_to_paid_conversion_rate,
    coalesce(distinct_members >= 50, false) as meets_privacy_threshold
from (
    select * from dim_profiles
    union all
    select * from usage_trend_profiles
)
order by profile_dimension asc, distinct_members desc, profile_value asc
