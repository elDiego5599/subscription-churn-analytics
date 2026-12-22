with full_window as (
    select
        'full_complete_2015_01_to_2017_02' as window_label,
        profile_value as pricing_tier,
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
        trial_to_paid_conversion_rate
    from {{ ref('mart_churn_profiles') }}
    where
        profile_dimension = 'pricing_tier'
        and meets_privacy_threshold
),

clean_window_base as (
    select
        msno,
        mrr_movement_type,
        churn_cause,
        churned_mrr_ntd,
        total_hours,
        active_days,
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
        end as pricing_tier
    from {{ ref('fct_member_month') }}
    where
        prev_tracked_mrr_ntd > 0
        and not is_provisional_month
        and month_start between date '2016-01-01' and date '2017-02-01'
),

clean_window as (
    select
        'clean_2016_01_to_2017_02' as window_label,
        pricing_tier,
        count(distinct msno)::bigint as distinct_members,
        count(*)::bigint as member_months_at_risk,
        count(*) filter (where mrr_movement_type = 'churn')::bigint as churned_spells,
        round(
            count(*) filter (where mrr_movement_type = 'churn')::double
            / nullif(count(*), 0),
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
                where mrr_movement_type = 'churn'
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
        round(coalesce(sum(churned_mrr_ntd), 0.0), 4) as churned_mrr_ntd,
        round(avg(total_hours), 2) as avg_monthly_hours,
        round(avg(active_days), 2) as avg_active_days,
        -- Conversion rate is tracked on the full trial-first window only.
        null::double as trial_to_paid_conversion_rate
    from clean_window_base
    group by pricing_tier
    having count(distinct msno) >= 50
),

combined as (
    select * from full_window
    union all
    select * from clean_window
),

baselines as (
    select
        window_label,
        monthly_churn_rate as full_price_churn_rate
    from combined
    where pricing_tier = 'full_price_only'
)

select
    c.window_label,
    c.pricing_tier,
    c.distinct_members,
    c.member_months_at_risk,
    c.churned_spells,
    c.monthly_churn_rate,
    round(c.monthly_churn_rate - b.full_price_churn_rate, 4) as churn_diff_vs_full_price_pp,
    round(
        c.monthly_churn_rate / nullif(b.full_price_churn_rate, 0),
        2
    ) as churn_index_vs_full_price,
    c.explicit_cancel_share,
    c.manual_non_renewal_share,
    c.auto_renew_lapse_share,
    c.other_churn_share,
    c.churned_mrr_ntd,
    c.avg_monthly_hours,
    c.avg_active_days,
    c.trial_to_paid_conversion_rate
from combined as c
left join baselines as b
    on c.window_label = b.window_label
order by
    c.window_label desc,
    c.monthly_churn_rate desc
