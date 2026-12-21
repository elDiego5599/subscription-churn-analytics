with obs_cutoff as (
    select
        max(month_start) filter (
            where not is_provisional_month
        ) as latest_complete_observable_month
    from {{ ref('fct_member_month') }}
),

acq_members as (
    select
        d.msno,
        coalesce(d.registered_via, -1) as registered_via,
        d.cohort_month,
        case
            when d.cohort_is_auto_renew = 1 then 'auto_renew'
            when d.cohort_is_auto_renew = 0 then 'manual'
            else 'unknown'
        end as auto_renew_val,
        c.latest_complete_observable_month
    from {{ ref('dim_member') }} as d
    cross join obs_cutoff as c
    where
        not d.is_left_censored
        and d.cohort_month is not null
),

member_rev as (
    select
        a.msno,
        a.registered_via,
        a.auto_renew_val,
        a.cohort_month,
        a.latest_complete_observable_month,
        coalesce(
            sum(f.recognized_revenue_ntd) filter (
                where
                (
                    (extract(year from f.month_start) - extract(year from a.cohort_month)) * 12
                    + (extract(month from f.month_start) - extract(month from a.cohort_month))
                ) between 0 and 2
            ),
            0.0
        ) as rev_3m_ntd,
        coalesce(
            sum(f.recognized_revenue_ntd) filter (
                where
                (
                    (extract(year from f.month_start) - extract(year from a.cohort_month)) * 12
                    + (extract(month from f.month_start) - extract(month from a.cohort_month))
                ) between 0 and 5
            ),
            0.0
        ) as rev_6m_ntd,
        coalesce(
            sum(f.recognized_revenue_ntd) filter (
                where
                (
                    (extract(year from f.month_start) - extract(year from a.cohort_month)) * 12
                    + (extract(month from f.month_start) - extract(month from a.cohort_month))
                ) between 0 and 11
            ),
            0.0
        ) as rev_12m_ntd,
        coalesce(
            sum(f.recognized_revenue_ntd) filter (
                where
                (
                    (extract(year from f.month_start) - extract(year from a.cohort_month)) * 12
                    + (extract(month from f.month_start) - extract(month from a.cohort_month))
                ) between 0 and 23
            ),
            0.0
        ) as rev_24m_ntd,
        coalesce(sum(f.recognized_revenue_ntd), 0.0) as total_rec_rev_ntd,
        count(*) filter (where f.recognized_revenue_ntd > 0)::bigint as active_paid_months,
        count(*) filter (where f.prev_tracked_mrr_ntd > 0)::bigint as at_risk_months,
        count(*) filter (where f.mrr_movement_type = 'churn')::bigint as churn_events
    from acq_members as a
    left join {{ ref('fct_member_month') }} as f
        on
            a.msno = f.msno
            and not f.is_provisional_month
            and a.cohort_month <= f.month_start
    group by
        a.msno,
        a.registered_via,
        a.auto_renew_val,
        a.cohort_month,
        a.latest_complete_observable_month
),

segmented as (
    select
        registered_via,
        'all' as auto_renew_segment,
        cohort_month,
        latest_complete_observable_month,
        rev_3m_ntd,
        rev_6m_ntd,
        rev_12m_ntd,
        rev_24m_ntd,
        total_rec_rev_ntd,
        active_paid_months,
        at_risk_months,
        churn_events
    from member_rev

    union all

    select
        registered_via,
        auto_renew_val as auto_renew_segment,
        cohort_month,
        latest_complete_observable_month,
        rev_3m_ntd,
        rev_6m_ntd,
        rev_12m_ntd,
        rev_24m_ntd,
        total_rec_rev_ntd,
        active_paid_months,
        at_risk_months,
        churn_events
    from member_rev
),

channel_stats as (
    select
        registered_via,
        auto_renew_segment,
        count(*)::bigint as member_count,
        count(*) filter (
            where (cohort_month + interval 2 month)::date <= latest_complete_observable_month
        )::bigint as eligible_members_3m,
        count(*) filter (
            where (cohort_month + interval 5 month)::date <= latest_complete_observable_month
        )::bigint as eligible_members_6m,
        count(*) filter (
            where (cohort_month + interval 11 month)::date <= latest_complete_observable_month
        )::bigint as eligible_members_12m,
        count(*) filter (
            where (cohort_month + interval 23 month)::date <= latest_complete_observable_month
        )::bigint as eligible_members_24m,
        avg(rev_3m_ntd) filter (
            where (cohort_month + interval 2 month)::date <= latest_complete_observable_month
        ) as avg_rev_3m_ntd,
        avg(rev_6m_ntd) filter (
            where (cohort_month + interval 5 month)::date <= latest_complete_observable_month
        ) as avg_rev_6m_ntd,
        avg(rev_12m_ntd) filter (
            where (cohort_month + interval 11 month)::date <= latest_complete_observable_month
        ) as avg_rev_12m_ntd,
        avg(rev_24m_ntd) filter (
            where (cohort_month + interval 23 month)::date <= latest_complete_observable_month
        ) as avg_rev_24m_ntd,
        sum(total_rec_rev_ntd) / nullif(sum(active_paid_months), 0) as arpu_monthly_ntd,
        sum(churn_events)::double / nullif(sum(at_risk_months), 0) as monthly_churn_rate
    from segmented
    group by registered_via, auto_renew_segment
)

select
    cs.registered_via,
    coalesce(dc.channel_label, concat('channel_', cs.registered_via::varchar)) as channel_label,
    cs.auto_renew_segment,
    ca.cac_scenario_label,
    ca.cac_ntd,
    coalesce(ca.is_assumption, true) as is_assumption,
    true as is_margin_assumption,
    true as is_formula_ceiling,
    {{ var('gross_margin_rate') }}::double as gross_margin_assumption,
    cs.member_count,
    coalesce(cs.member_count >= 50, false) as meets_privacy_threshold,
    cs.eligible_members_3m,
    cs.eligible_members_6m,
    cs.eligible_members_12m,
    cs.eligible_members_24m,
    round(cs.avg_rev_3m_ntd * {{ var('gross_margin_rate') }}, 4) as empirical_ltv_3m_ntd,
    round(cs.avg_rev_6m_ntd * {{ var('gross_margin_rate') }}, 4) as empirical_ltv_6m_ntd,
    round(cs.avg_rev_12m_ntd * {{ var('gross_margin_rate') }}, 4) as empirical_ltv_12m_ntd,
    round(cs.avg_rev_24m_ntd * {{ var('gross_margin_rate') }}, 4) as empirical_ltv_24m_ntd,
    round(cs.avg_rev_12m_ntd * 0.25, 4) as empirical_ltv_12m_gm25_ntd,
    round(cs.avg_rev_12m_ntd * 0.30, 4) as empirical_ltv_12m_gm30_ntd,
    round(cs.avg_rev_12m_ntd * 0.35, 4) as empirical_ltv_12m_gm35_ntd,
    round((cs.avg_rev_12m_ntd * {{ var('gross_margin_rate') }}) / 3.0, 4) as max_cac_3x_12m_ntd,
    round(cs.arpu_monthly_ntd, 4) as arpu_monthly_ntd,
    round(cs.monthly_churn_rate, 6) as monthly_churn_rate,
    round(
        (cs.arpu_monthly_ntd * {{ var('gross_margin_rate') }}) / nullif(cs.monthly_churn_rate, 0),
        4
    ) as formula_ltv_ceiling_ntd,
    round(
        (cs.avg_rev_12m_ntd * {{ var('gross_margin_rate') }}) / nullif(ca.cac_ntd, 0),
        4
    ) as ltv_to_cac_12m,
    round(
        ca.cac_ntd / nullif(cs.arpu_monthly_ntd * {{ var('gross_margin_rate') }}, 0),
        2
    ) as payback_months
from channel_stats as cs
left join {{ ref('dim_channel') }} as dc
    on cs.registered_via = dc.registered_via
inner join {{ ref('cac_assumptions') }} as ca
    on case
        when cs.registered_via in (3, 4, 7, 9, 13, -1) then cs.registered_via
        else -1
    end = ca.registered_via
order by cs.registered_via asc, cs.auto_renew_segment asc, ca.cac_ntd asc
