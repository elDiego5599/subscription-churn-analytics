with channels as (
    select distinct registered_via
    from {{ ref('stg_members') }}
    where registered_via is not null

    union

    select -1 as registered_via
)

select
    registered_via,
    case
        when registered_via = -1 then 'unknown'
        else concat('channel_', registered_via::varchar)
    end as channel_label
from channels
order by registered_via asc
