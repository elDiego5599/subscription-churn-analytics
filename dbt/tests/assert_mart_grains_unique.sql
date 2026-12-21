select
    'int_member_months' as model_name,
    count(*)::bigint as duplicate_groups
from (
    select
        msno,
        month_start
    from {{ ref('int_member_months') }}
    group by msno, month_start
    having count(*) > 1
)
having count(*) > 0

union all

select
    'fct_member_month' as model_name,
    count(*)::bigint as duplicate_groups
from (
    select
        msno,
        month_start
    from {{ ref('fct_member_month') }}
    group by msno, month_start
    having count(*) > 1
)
having count(*) > 0

union all

select
    'mart_cohort_retention' as model_name,
    count(*)::bigint as duplicate_groups
from (
    select
        cohort_slice,
        cohort_segment_type,
        cohort_segment_value,
        cohort_month,
        month_of_life
    from {{ ref('mart_cohort_retention') }}
    group by
        cohort_slice,
        cohort_segment_type,
        cohort_segment_value,
        cohort_month,
        month_of_life
    having count(*) > 1
)
having count(*) > 0

union all

select
    'mart_unit_economics' as model_name,
    count(*)::bigint as duplicate_groups
from (
    select
        registered_via,
        auto_renew_segment,
        cac_scenario_label
    from {{ ref('mart_unit_economics') }}
    group by registered_via, auto_renew_segment, cac_scenario_label
    having count(*) > 1
)
having count(*) > 0

union all

select
    'mart_churn_profiles' as model_name,
    count(*)::bigint as duplicate_groups
from (
    select
        profile_dimension,
        profile_value
    from {{ ref('mart_churn_profiles') }}
    group by profile_dimension, profile_value
    having count(*) > 1
)
having count(*) > 0
