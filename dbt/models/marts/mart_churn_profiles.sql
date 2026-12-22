with obs_cutoff as (
    select
        max(month_start) filter (
            where not is_provisional_month
        ) as latest_complete_observable_month
    from {{ ref('fct_member_month') }}
),

windowed_mm as (
    select
        msno,
        month_start,
        is_provisional_month,
        prev_tracked_mrr_ntd,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours,
        registered_via,
        city,
        age_band,
        first_free_tx_month,
        first_discount_tx_month,
        lag(month_start, 1) over (partition by msno order by month_start) as lag_m1,
        lag(month_start, 2) over (partition by msno order by month_start) as lag_m2,
        lag(eom_is_auto_renew, 1) over (
            partition by msno order by month_start
        ) as lag_auto_renew_1,
        lag(eom_payment_method_id, 1) over (
            partition by msno order by month_start
        ) as lag_payment_method_1,
        lag(eom_plan_bucket, 1) over (
            partition by msno order by month_start
        ) as lag_plan_bucket_1,
        lag(total_hours, 1) over (partition by msno order by month_start) as lag_hours_1,
        lag(total_hours, 2) over (partition by msno order by month_start) as lag_hours_2
    from {{ ref('fct_member_month') }}
),

member_months_enriched as (
    select
        msno,
        month_start,
        mrr_movement_type,
        churned_mrr_ntd,
        churn_cause,
        active_days,
        total_hours,
        coalesce(registered_via, -1) as registered_via,
        coalesce(city, -1) as city,
        coalesce(age_band, 'unknown') as age_band,
        case
            when lag_m1 = (month_start - interval 1 month)::date and lag_auto_renew_1 = 1
                then 'auto_renew'
            when lag_m1 = (month_start - interval 1 month)::date and lag_auto_renew_1 = 0
                then 'manual'
            else 'unknown'
        end as auto_renew_val,
        case
            when lag_m1 = (month_start - interval 1 month)::date
                then coalesce(lag_payment_method_1::varchar, 'unknown')
            else 'unknown'
        end as payment_method_val,
        case
            when lag_m1 = (month_start - interval 1 month)::date
                then coalesce(lag_plan_bucket_1, 'unknown')
            else 'unknown'
        end as plan_bucket_val,
        case
            when
                first_free_tx_month is not null
                and first_free_tx_month <= (month_start - interval 1 month)::date
                and first_discount_tx_month is not null
                and first_discount_tx_month <= (month_start - interval 1 month)::date
                then 'free_and_discount_user'
            when
                first_free_tx_month is not null
                and first_free_tx_month <= (month_start - interval 1 month)::date
                then 'free_trial_user'
            when
                first_discount_tx_month is not null
                and first_discount_tx_month <= (month_start - interval 1 month)::date
                then 'discount_user'
            else 'full_price_only'
        end as pricing_tier_val,
        case
            when
                coalesce(
                    case
                        when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                        when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                    end,
                    0.0
                ) <= 0
                then 'no_prior_usage'
            when
                (
                    coalesce(
                        case
                            when lag_m1 = (month_start - interval 1 month)::date then lag_hours_1
                        end,
                        0.0
                    )
                    - case
                        when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                        when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                    end
                )
                / case
                    when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                    when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                end <= -0.50
                then 'drop_gt_50pct'
            when
                (
                    coalesce(
                        case
                            when lag_m1 = (month_start - interval 1 month)::date then lag_hours_1
                        end,
                        0.0
                    )
                    - case
                        when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                        when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                    end
                )
                / case
                    when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                    when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                end <= -0.20
                then 'drop_20_to_50pct'
            when
                (
                    coalesce(
                        case
                            when lag_m1 = (month_start - interval 1 month)::date then lag_hours_1
                        end,
                        0.0
                    )
                    - case
                        when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                        when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                    end
                )
                / case
                    when lag_m1 = (month_start - interval 2 month)::date then lag_hours_1
                    when lag_m2 = (month_start - interval 2 month)::date then lag_hours_2
                end >= 0.20
                then 'increase_gt_20pct'
            else 'stable'
        end as usage_trend_val
    from windowed_mm
    where
        not is_provisional_month
        and prev_tracked_mrr_ntd > 0
),

trial_conversion as (
    select
        'pricing_tier' as profile_dimension,
        'free_trial_user' as profile_value,
        round(
            count(*) filter (
                where d.cohort_month is not null and d.cohort_month >= d.first_free_tx_month
            )::double
            / nullif(count(*), 0),
            4
        ) as trial_to_paid_conversion_rate
    from {{ ref('dim_member') }} as d
    cross join obs_cutoff as o
    where
        d.first_free_tx_month is not null
        and d.first_free_tx_month = d.first_tx_month
        and d.first_free_tx_month <= o.latest_complete_observable_month
),

agg_auto_renew as (
    select
        'auto_renew' as profile_dimension,
        auto_renew_val as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by auto_renew_val
),

agg_payment_method as (
    select
        'payment_method' as profile_dimension,
        payment_method_val as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by payment_method_val
),

agg_plan_bucket as (
    select
        'plan_bucket' as profile_dimension,
        plan_bucket_val as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by plan_bucket_val
),

agg_pricing_tier as (
    select
        'pricing_tier' as profile_dimension,
        pricing_tier_val as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by pricing_tier_val
),

agg_channel as (
    select
        'channel' as profile_dimension,
        case
            when registered_via = -1 then 'unknown'
            else concat('channel_', registered_via::varchar)
        end as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by
        case
            when registered_via = -1 then 'unknown'
            else concat('channel_', registered_via::varchar)
        end
),

agg_age_band as (
    select
        'age_band' as profile_dimension,
        age_band as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by age_band
),

agg_city as (
    select
        'city' as profile_dimension,
        case
            when city = -1 then 'unknown'
            else concat('city_', city::varchar)
        end as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by
        case
            when city = -1 then 'unknown'
            else concat('city_', city::varchar)
        end
),

agg_usage_trend as (
    select
        'pre_churn_usage_trend' as profile_dimension,
        usage_trend_val as profile_value,
        count(*)::bigint as member_months_at_risk,
        count(distinct msno)::bigint as distinct_members,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double / nullif(count(*), 0),
            4
        ) as monthly_churn_rate,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'explicit_cancel'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as explicit_cancel_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'manual_non_renewal'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as manual_non_renewal_share,
        round(
            count(*) filter (
                where mrr_movement_type = 'churn' and churn_cause = 'auto_renew_lapse'
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as auto_renew_lapse_share,
        round(
            count(*) filter (
                where
                    mrr_movement_type = 'churn'
                    and (
                        churn_cause is null
                        or churn_cause not in (
                            'explicit_cancel', 'manual_non_renewal', 'auto_renew_lapse'
                        )
                    )
            )::double
            / nullif(count(*) filter (where mrr_movement_type = 'churn'), 0),
            4
        ) as other_churn_share,
        round(sum(churned_mrr_ntd), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days
    from member_months_enriched
    group by usage_trend_val
),

all_profiles as (
    select * from agg_auto_renew
    union all
    select * from agg_payment_method
    union all
    select * from agg_plan_bucket
    union all
    select * from agg_pricing_tier
    union all
    select * from agg_channel
    union all
    select * from agg_age_band
    union all
    select * from agg_city
    union all
    select * from agg_usage_trend
)

select
    p.profile_dimension,
    p.profile_value,
    p.member_months_at_risk,
    p.distinct_members,
    p.churned_spells,
    p.monthly_churn_rate,
    p.explicit_cancel_share,
    p.manual_non_renewal_share,
    p.auto_renew_lapse_share,
    p.other_churn_share,
    coalesce(p.churned_mrr_ntd, 0.0) as churned_mrr_ntd,
    p.avg_monthly_hours,
    p.avg_active_days,
    tc.trial_to_paid_conversion_rate,
    coalesce(p.distinct_members >= 50, false) as meets_privacy_threshold
from all_profiles as p
left join trial_conversion as tc
    on
        p.profile_dimension = tc.profile_dimension
        and p.profile_value = tc.profile_value
order by p.profile_dimension asc, p.distinct_members desc, p.profile_value asc
