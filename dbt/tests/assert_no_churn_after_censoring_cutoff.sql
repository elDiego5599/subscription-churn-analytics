select
    spell_id,
    msno,
    spell_end_date,
    snapshot_cutoff_date
from {{ ref('int_churn_events') }}
where
    churn_status = 'churned'
    and spell_end_date > snapshot_cutoff_date - interval 30 day
