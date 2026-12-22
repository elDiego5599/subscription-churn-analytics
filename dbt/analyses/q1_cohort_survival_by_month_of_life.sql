with filtered as (
    select
        cohort_segment_type,
        cohort_segment_value,
        cohort_month,
        month_of_life,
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
        and grr_rate is not null
        and nrr_rate is not null
),

with_cohort_lag as (
    select
        cohort_segment_type,
        cohort_segment_value,
        cohort_month,
        month_of_life,
        cohort_size_members,
        retained_members,
        cohort_month_0_mrr_ntd,
        grr_rate,
        nrr_rate,
        lag(month_of_life) over (
            partition by cohort_segment_type, cohort_segment_value, cohort_month
            order by month_of_life
        ) as prev_month_of_life,
        lag(retained_members) over (
            partition by cohort_segment_type, cohort_segment_value, cohort_month
            order by month_of_life
        ) as prev_retained_members
    from filtered
),

aggregated as (
    select
        cohort_segment_type,
        cohort_segment_value,
        month_of_life,
        count(distinct cohort_month)::bigint as cohorts_included,
        sum(cohort_size_members)::bigint as total_cohort_members,
        sum(retained_members)::bigint as total_retained_members,
        sum(retained_members)::double / nullif(sum(cohort_size_members), 0) as logo_retention_rate,
        sum(grr_rate * cohort_month_0_mrr_ntd)
        / nullif(sum(cohort_month_0_mrr_ntd), 0) as grr_rate,
        sum(nrr_rate * cohort_month_0_mrr_ntd)
        / nullif(sum(cohort_month_0_mrr_ntd), 0) as nrr_rate,
        count(*) filter (where prev_month_of_life = month_of_life - 1)::bigint as matched_cohorts,
        sum(cohort_size_members) filter (
            where prev_month_of_life = month_of_life - 1
        )::bigint as matched_cohort_members,
        sum(prev_retained_members) filter (
            where prev_month_of_life = month_of_life - 1
        )::bigint as matched_prev_retained,
        sum(retained_members) filter (
            where prev_month_of_life = month_of_life - 1
        )::bigint as matched_curr_retained
    from with_cohort_lag
    group by
        cohort_segment_type,
        cohort_segment_value,
        month_of_life
)

select
    cohort_segment_type,
    cohort_segment_value,
    month_of_life,
    cohorts_included,
    total_cohort_members,
    total_retained_members,
    round(logo_retention_rate, 4) as logo_retention_rate,
    round(grr_rate, 4) as grr_rate,
    round(nrr_rate, 4) as nrr_rate,
    matched_cohorts,
    round(
        (matched_prev_retained - matched_curr_retained)::double
        / nullif(matched_cohort_members, 0),
        4
    ) as matched_drop_pp,
    round(
        (matched_prev_retained - matched_curr_retained)::double
        / nullif(matched_prev_retained, 0),
        4
    ) as monthly_hazard_rate
from aggregated
order by
    cohort_segment_type asc,
    cohort_segment_value asc,
    month_of_life asc
