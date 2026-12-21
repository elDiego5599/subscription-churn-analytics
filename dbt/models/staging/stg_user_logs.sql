-- depends_on: {{ bronze_or_fixture('user_logs_v2') }}
{{ config(
    materialized='table',
    post_hook="{{ load_user_logs_monthly(this, bronze_or_fixture('user_logs'), bronze_or_fixture('user_logs_v2')) }}"
) }}

select
    msno::varchar as msno,
    date::date as log_month,
    0::integer as active_days,
    0::bigint as total_num_25,
    0::bigint as total_num_50,
    0::bigint as total_num_75,
    0::bigint as total_num_985,
    0::bigint as total_num_100,
    0::bigint as total_num_unq,
    0.0::double as total_secs_valid,
    0::integer as negative_secs_days,
    0::integer as outlier_secs_days,
    0.0::double as total_hours,
    0.0::double as completion_rate
from {{ bronze_or_fixture('user_logs') }}
where 1 = 0
