with filtered as (
    select
        cohort_segment_type,
        cohort_segment_value,
        month_of_life,
        cohort_month,
        cohort_size_members,
        retained_members,
        cohort_month_0_mrr_ntd,
        grr_rate,
        nrr_rate
    from {{ ref('mart_cohort_retention') }}
    where
        cohort_slice = 'acquisition'
        and meets_privacy_threshold
        and logo_retention_rate is not null
),

aggregated as (
    select
        cohort_segment_type,
        cohort_segment_value,
        month_of_life,
        count(distinct cohort_month)::bigint as cohorts_included,
        sum(cohort_size_members)::bigint as total_cohort_members,
        sum(retained_members)::bigint as total_retained_members,
        round(
            sum(retained_members)::double / nullif(sum(cohort_size_members), 0),
            4
        ) as logo_retention_rate,
        round(
            sum(grr_rate * cohort_month_0_mrr_ntd)
            / nullif(sum(cohort_month_0_mrr_ntd), 0),
            4
        ) as grr_rate,
        round(
            sum(nrr_rate * cohort_month_0_mrr_ntd)
            / nullif(sum(cohort_month_0_mrr_ntd), 0),
            4
        ) as nrr_rate
    from filtered
    group by
        cohort_segment_type,
        cohort_segment_value,
        month_of_life
),

with_hazard as (
    select
        cohort_segment_type,
        cohort_segment_value,
        month_of_life,
        cohorts_included,
        total_cohort_members,
        total_retained_members,
        logo_retention_rate,
        grr_rate,
        nrr_rate,
        lag(logo_retention_rate) over (
            partition by cohort_segment_type, cohort_segment_value
            order by month_of_life
        ) as prior_month_logo_retention
    from aggregated
)

select
    cohort_segment_type,
    cohort_segment_value,
    month_of_life,
    cohorts_included,
    total_cohort_members,
    total_retained_members,
    logo_retention_rate,
    grr_rate,
    nrr_rate,
    prior_month_logo_retention,
    round(prior_month_logo_retention - logo_retention_rate, 4) as incremental_drop_pp,
    round(
        (prior_month_logo_retention - logo_retention_rate)
        / nullif(prior_month_logo_retention, 0),
        4
    ) as monthly_hazard_rate
from with_hazard
order by
    cohort_segment_type asc,
    cohort_segment_value asc,
    month_of_life asc
