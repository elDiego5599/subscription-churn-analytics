select
    cohort_slice,
    cohort_segment_type,
    cohort_segment_value,
    cohort_month,
    month_of_life,
    latest_complete_observable_month,
    logo_retention_rate,
    grr_rate,
    nrr_rate
from {{ ref('mart_cohort_retention') }}
where
    (cohort_month + (month_of_life || ' months')::interval)::date
    > latest_complete_observable_month
    and (
        retained_members is not null
        or logo_retention_rate is not null
        or grr_rate is not null
        or nrr_rate is not null
    )
