select
    spell_id,
    msno,
    churn_status,
    churn_date,
    churn_cause,
    churn_group
from {{ ref('int_churn_events') }}
where
    (
        churn_status = 'churned'
        and (churn_date is null or churn_cause is null or churn_group is null)
    )
    or (
        churn_status = 'right_censored'
        and (churn_date is not null or churn_cause is not null or churn_group is not null)
    )
