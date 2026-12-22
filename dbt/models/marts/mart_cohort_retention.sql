with month_bounds as (
    select
        max(month_start) filter (
            where not is_provisional_month
        ) as latest_complete_observable_month,
        max(month_start) as max_month_start
    from {{ ref('fct_member_month') }}
),

cohorts_base as (
    select
        msno,
        cohort_month,
        cohort_month_0_mrr_ntd,
        case
            when is_left_censored then 'legacy_left_censored'
            else 'acquisition'
        end as cohort_slice,
        coalesce(cohort_plan_bucket, 'unknown') as plan_bucket_val,
        case
            when cohort_is_auto_renew = 1 then 'auto_renew'
            when cohort_is_auto_renew = 0 then 'manual'
            else 'unknown'
        end as auto_renew_val
    from {{ ref('dim_member') }}
    where cohort_month is not null
),

cohorts_segmented as (
    select
        msno,
        cohort_slice,
        'all' as cohort_segment_type,
        'all' as cohort_segment_value,
        cohort_month,
        cohort_month_0_mrr_ntd
    from cohorts_base

    union all

    select
        msno,
        cohort_slice,
        'plan_bucket' as cohort_segment_type,
        plan_bucket_val as cohort_segment_value,
        cohort_month,
        cohort_month_0_mrr_ntd
    from cohorts_base

    union all

    select
        msno,
        cohort_slice,
        'auto_renew' as cohort_segment_type,
        auto_renew_val as cohort_segment_value,
        cohort_month,
        cohort_month_0_mrr_ntd
    from cohorts_base
),

cohort_totals as (
    select
        cohort_slice,
        cohort_segment_type,
        cohort_segment_value,
        cohort_month,
        count(*)::bigint as cohort_size_members,
        round(sum(cohort_month_0_mrr_ntd), 4) as cohort_month_0_mrr_ntd
    from cohorts_segmented
    group by
        cohort_slice,
        cohort_segment_type,
        cohort_segment_value,
        cohort_month
),

cohort_month_grid as (
    select
        ct.cohort_slice,
        ct.cohort_segment_type,
        ct.cohort_segment_value,
        ct.cohort_month,
        ct.cohort_size_members,
        ct.cohort_month_0_mrr_ntd,
        gs.month_of_life::integer as month_of_life,
        (ct.cohort_month + (gs.month_of_life || ' months')::interval)::date as activity_month,
        mb.latest_complete_observable_month
    from cohort_totals as ct
    cross join month_bounds as mb
    cross join generate_series(
        0,
        (
            (extract(year from mb.max_month_start) - extract(year from ct.cohort_month)) * 12
            + (extract(month from mb.max_month_start) - extract(month from ct.cohort_month))
        )::integer
    ) as gs (month_of_life)
),

activity_by_cohort as (
    select
        cs.cohort_slice,
        cs.cohort_segment_type,
        cs.cohort_segment_value,
        cs.cohort_month,
        (
            (extract(year from f.month_start) - extract(year from cs.cohort_month)) * 12
            + (extract(month from f.month_start) - extract(month from cs.cohort_month))
        )::integer as month_of_life,
        count(*) filter (where f.is_active_eom)::bigint as retained_members,
        round(
            sum(least(f.total_tracked_mrr_ntd, cs.cohort_month_0_mrr_ntd)) filter (
                where f.is_active_eom
            ),
            4
        ) as retained_grr_mrr_ntd,
        round(
            sum(f.total_tracked_mrr_ntd) filter (where f.is_active_eom),
            4
        ) as retained_nrr_mrr_ntd
    from cohorts_segmented as cs
    inner join {{ ref('fct_member_month') }} as f
        on
            cs.msno = f.msno
            and cs.cohort_month <= f.month_start
    group by
        cs.cohort_slice,
        cs.cohort_segment_type,
        cs.cohort_segment_value,
        cs.cohort_month,
        (
            (extract(year from f.month_start) - extract(year from cs.cohort_month)) * 12
            + (extract(month from f.month_start) - extract(month from cs.cohort_month))
        )::integer
)

select
    g.cohort_slice,
    g.cohort_segment_type,
    g.cohort_segment_value,
    g.cohort_month,
    g.month_of_life,
    g.latest_complete_observable_month,
    g.cohort_size_members,
    g.cohort_month_0_mrr_ntd,
    case
        when g.activity_month > g.latest_complete_observable_month then null
        when g.month_of_life = 0 then g.cohort_size_members
        else coalesce(a.retained_members, 0)::bigint
    end as retained_members,
    case
        when g.activity_month > g.latest_complete_observable_month then null
        when g.month_of_life = 0 then 1.0
        else round(
            coalesce(a.retained_members, 0)::double / nullif(g.cohort_size_members, 0),
            4
        )
    end as logo_retention_rate,
    case
        when g.activity_month > g.latest_complete_observable_month then null
        when g.month_of_life = 0 then 1.0
        else round(
            coalesce(a.retained_grr_mrr_ntd, 0.0) / nullif(g.cohort_month_0_mrr_ntd, 0.0),
            4
        )
    end as grr_rate,
    case
        when g.activity_month > g.latest_complete_observable_month then null
        when g.month_of_life = 0 then 1.0
        else round(
            coalesce(a.retained_nrr_mrr_ntd, 0.0) / nullif(g.cohort_month_0_mrr_ntd, 0.0),
            4
        )
    end as nrr_rate,
    coalesce(g.cohort_size_members >= 50, false) as meets_privacy_threshold
from cohort_month_grid as g
left join activity_by_cohort as a
    on
        g.cohort_slice = a.cohort_slice
        and g.cohort_segment_type = a.cohort_segment_type
        and g.cohort_segment_value = a.cohort_segment_value
        and g.cohort_month = a.cohort_month
        and g.month_of_life = a.month_of_life
order by
    g.cohort_slice asc,
    g.cohort_segment_type asc,
    g.cohort_segment_value asc,
    g.cohort_month asc,
    g.month_of_life asc
