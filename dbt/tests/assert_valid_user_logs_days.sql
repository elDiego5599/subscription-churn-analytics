select
    msno,
    log_month,
    active_days,
    total_secs_valid
from {{ ref('stg_user_logs') }}
where
    active_days < 1
    or active_days > 31
    or total_secs_valid < 0
    or total_secs_valid > active_days * 86400.0 + 1e-6
