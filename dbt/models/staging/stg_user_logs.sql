{{ config(materialized='table') }}

with unioned as (
    select
        msno,
        date as log_date,
        num_25,
        num_50,
        num_75,
        num_985,
        num_100,
        num_unq,
        total_secs
    from {{ bronze_or_fixture('user_logs') }}

    union all

    select
        msno,
        date as log_date,
        num_25,
        num_50,
        num_75,
        num_985,
        num_100,
        num_unq,
        total_secs
    from {{ bronze_or_fixture('user_logs_v2') }}
),

monthly as (
    select
        msno,
        date_trunc('month', log_date)::date as log_month,
        count(distinct log_date)::integer as active_days,
        sum(coalesce(num_25, 0))::bigint as total_num_25,
        sum(coalesce(num_50, 0))::bigint as total_num_50,
        sum(coalesce(num_75, 0))::bigint as total_num_75,
        sum(coalesce(num_985, 0))::bigint as total_num_985,
        sum(coalesce(num_100, 0))::bigint as total_num_100,
        sum(coalesce(num_unq, 0))::bigint as total_num_unq,
        sum(case when total_secs >= 0 then total_secs else 0.0 end) as total_secs_valid,
        count(*) filter (where total_secs < 0)::integer as negative_secs_days
    from unioned
    where
        msno is not null
        and log_date is not null
    group by msno, date_trunc('month', log_date)::date
)

select
    msno,
    log_month,
    active_days,
    total_num_25,
    total_num_50,
    total_num_75,
    total_num_985,
    total_num_100,
    total_num_unq,
    total_secs_valid,
    negative_secs_days,
    total_secs_valid / 3600.0 as total_hours,
    case
        when
            (total_num_25 + total_num_50 + total_num_75 + total_num_985 + total_num_100) > 0
            then
                total_num_100::double
                / (
                    total_num_25 + total_num_50 + total_num_75 + total_num_985 + total_num_100
                )::double
    end as completion_rate
from monthly
