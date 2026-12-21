select
    msno,
    is_churn,
    'train_feb_2017' as label_split
from {{ bronze_or_fixture('train') }}

union all

select
    msno,
    is_churn,
    'train_v2_mar_2017' as label_split
from {{ bronze_or_fixture('train_v2') }}
