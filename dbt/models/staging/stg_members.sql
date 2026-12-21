select
    msno,
    city,
    bd as raw_age,
    registered_via,
    registration_init_time,
    case
        when bd between 13 and 100 then bd
    end as age,
    case
        when bd between 13 and 24 then '13-24'
        when bd between 25 and 34 then '25-34'
        when bd between 35 and 44 then '35-44'
        when bd between 45 and 100 then '45+'
        else 'unknown'
    end as age_band,
    coalesce(nullif(lower(trim(gender)), ''), 'unknown') as gender_clean
from {{ bronze_or_fixture('members_v3') }}
