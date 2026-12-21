with ordered_bridge as (
    select
        month_start,
        starting_mrr_ntd,
        new_mrr_ntd,
        reactivation_mrr_ntd,
        expansion_mrr_ntd,
        contraction_mrr_ntd,
        churned_mrr_ntd,
        active_paid_mrr_ntd,
        active_in_grace_mrr_ntd,
        ending_mrr_ntd,
        lag(ending_mrr_ntd) over (order by month_start asc) as prior_ending_mrr_ntd
    from {{ ref('mart_mrr_bridge') }}
)

select
    month_start,
    starting_mrr_ntd,
    ending_mrr_ntd,
    prior_ending_mrr_ntd
from ordered_bridge
where
    abs(
        starting_mrr_ntd
        + new_mrr_ntd
        + reactivation_mrr_ntd
        + expansion_mrr_ntd
        - contraction_mrr_ntd
        - churned_mrr_ntd
        - ending_mrr_ntd
    ) > 0.01
    or abs((active_paid_mrr_ntd + active_in_grace_mrr_ntd) - ending_mrr_ntd) > 0.01
    or (
        prior_ending_mrr_ntd is not null
        and abs(starting_mrr_ntd - prior_ending_mrr_ntd) > 0.01
    )
