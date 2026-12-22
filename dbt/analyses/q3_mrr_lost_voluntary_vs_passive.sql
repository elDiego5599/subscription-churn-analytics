with bridge as (
    select
        month_start,
        is_provisional_month,
        is_margin_assumption,
        gross_margin_assumption,
        starting_mrr_ntd,
        ending_mrr_ntd,
        churned_mrr_ntd,
        churned_mrr_voluntary_or_manual_ntd,
        churned_mrr_explicit_cancel_ntd,
        churned_mrr_manual_non_renewal_ntd,
        churned_mrr_passive_ntd,
        churned_mrr_other_ntd,
        churned_gross_profit_ntd,
        annualized_run_rate_lost_ntd
    from {{ ref('mart_mrr_bridge') }}
),

window_summaries as (
    select
        'window_summary' as record_type,
        'full_complete_2015_01_to_2017_02' as window_label,
        null::date as month_start,
        count(*)::bigint as months_count,
        round(avg(ending_mrr_ntd), 4) as avg_or_ending_mrr_ntd,
        round(sum(churned_mrr_ntd), 4) as total_churned_mrr_ntd,
        round(
            avg(churned_mrr_ntd) filter (where starting_mrr_ntd > 0),
            4
        ) as avg_monthly_churned_mrr_ntd,
        round(
            sum(churned_mrr_ntd) / nullif(sum(starting_mrr_ntd), 0),
            4
        ) as gross_mrr_churn_rate,
        round(sum(churned_mrr_voluntary_or_manual_ntd), 4) as voluntary_or_manual_mrr_ntd,
        round(
            sum(churned_mrr_voluntary_or_manual_ntd) / nullif(sum(churned_mrr_ntd), 0),
            4
        ) as voluntary_or_manual_share,
        round(sum(churned_mrr_explicit_cancel_ntd), 4) as explicit_cancel_mrr_ntd,
        round(sum(churned_mrr_manual_non_renewal_ntd), 4) as manual_non_renewal_mrr_ntd,
        round(sum(churned_mrr_passive_ntd), 4) as passive_mrr_ntd,
        round(
            sum(churned_mrr_passive_ntd) / nullif(sum(churned_mrr_ntd), 0),
            4
        ) as passive_share,
        round(sum(churned_mrr_other_ntd), 4) as other_mrr_ntd,
        round(
            sum(churned_mrr_other_ntd) / nullif(sum(churned_mrr_ntd), 0),
            4
        ) as other_share,
        round(sum(churned_gross_profit_ntd), 4) as churned_gross_profit_ntd,
        round(
            avg(annualized_run_rate_lost_ntd) filter (where starting_mrr_ntd > 0),
            4
        ) as annualized_run_rate_lost_ntd,
        max(gross_margin_assumption) as gross_margin_assumption,
        bool_or(is_margin_assumption) as is_margin_assumption,
        false as is_provisional_month
    from bridge
    where
        not is_provisional_month
        and month_start between date '2015-01-01' and date '2017-02-01'

    union all

    select
        'window_summary' as record_type,
        'clean_2016_01_to_2017_02' as window_label,
        null::date as month_start,
        count(*)::bigint as months_count,
        round(avg(ending_mrr_ntd), 4) as avg_or_ending_mrr_ntd,
        round(sum(churned_mrr_ntd), 4) as total_churned_mrr_ntd,
        round(
            avg(churned_mrr_ntd) filter (where starting_mrr_ntd > 0),
            4
        ) as avg_monthly_churned_mrr_ntd,
        round(
            sum(churned_mrr_ntd) / nullif(sum(starting_mrr_ntd), 0),
            4
        ) as gross_mrr_churn_rate,
        round(sum(churned_mrr_voluntary_or_manual_ntd), 4) as voluntary_or_manual_mrr_ntd,
        round(
            sum(churned_mrr_voluntary_or_manual_ntd) / nullif(sum(churned_mrr_ntd), 0),
            4
        ) as voluntary_or_manual_share,
        round(sum(churned_mrr_explicit_cancel_ntd), 4) as explicit_cancel_mrr_ntd,
        round(sum(churned_mrr_manual_non_renewal_ntd), 4) as manual_non_renewal_mrr_ntd,
        round(sum(churned_mrr_passive_ntd), 4) as passive_mrr_ntd,
        round(
            sum(churned_mrr_passive_ntd) / nullif(sum(churned_mrr_ntd), 0),
            4
        ) as passive_share,
        round(sum(churned_mrr_other_ntd), 4) as other_mrr_ntd,
        round(
            sum(churned_mrr_other_ntd) / nullif(sum(churned_mrr_ntd), 0),
            4
        ) as other_share,
        round(sum(churned_gross_profit_ntd), 4) as churned_gross_profit_ntd,
        round(
            avg(annualized_run_rate_lost_ntd) filter (where starting_mrr_ntd > 0),
            4
        ) as annualized_run_rate_lost_ntd,
        max(gross_margin_assumption) as gross_margin_assumption,
        bool_or(is_margin_assumption) as is_margin_assumption,
        false as is_provisional_month
    from bridge
    where
        not is_provisional_month
        and month_start between date '2016-01-01' and date '2017-02-01'
),

monthly_rows as (
    select
        'monthly' as record_type,
        case
            when is_provisional_month then '2017_03_provisional'
            when month_start < date '2016-01-01' then '2015_anomaly_year'
            else '2016_2017_clean'
        end as window_label,
        month_start,
        1::bigint as months_count,
        ending_mrr_ntd as avg_or_ending_mrr_ntd,
        churned_mrr_ntd as total_churned_mrr_ntd,
        churned_mrr_ntd as avg_monthly_churned_mrr_ntd,
        round(churned_mrr_ntd / nullif(starting_mrr_ntd, 0), 4) as gross_mrr_churn_rate,
        churned_mrr_voluntary_or_manual_ntd as voluntary_or_manual_mrr_ntd,
        round(
            churned_mrr_voluntary_or_manual_ntd / nullif(churned_mrr_ntd, 0),
            4
        ) as voluntary_or_manual_share,
        churned_mrr_explicit_cancel_ntd as explicit_cancel_mrr_ntd,
        churned_mrr_manual_non_renewal_ntd as manual_non_renewal_mrr_ntd,
        churned_mrr_passive_ntd as passive_mrr_ntd,
        round(churned_mrr_passive_ntd / nullif(churned_mrr_ntd, 0), 4) as passive_share,
        churned_mrr_other_ntd as other_mrr_ntd,
        round(churned_mrr_other_ntd / nullif(churned_mrr_ntd, 0), 4) as other_share,
        churned_gross_profit_ntd,
        annualized_run_rate_lost_ntd,
        gross_margin_assumption,
        is_margin_assumption,
        is_provisional_month
    from bridge
)

select *
from (
    select * from window_summaries
    union all
    select * from monthly_rows
)
order by
    case when record_type = 'window_summary' then 0 else 1 end asc,
    month_start asc nulls first,
    window_label asc
