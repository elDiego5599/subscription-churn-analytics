select
    cohort_slice,
    cohort_segment_type,
    cohort_segment_value,
    cohort_month,
    logo_retention_rate,
    grr_rate,
    nrr_rate
from {{ ref('mart_cohort_retention') }}
where
    month_of_life = 0
    and cohort_month <= latest_complete_observable_month
    and (
        logo_retention_rate is null
        or grr_rate is null
        or nrr_rate is null
        or abs(logo_retention_rate - 1.0) > 1e-6
        or abs(grr_rate - 1.0) > 1e-6
        or abs(nrr_rate - 1.0) > 1e-6
    )
