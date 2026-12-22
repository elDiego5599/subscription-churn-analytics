select distinct
    payment_method_id,
    concat('payment_method_', payment_method_id::varchar) as payment_method_label
from {{ ref('int_transactions_clean') }}
where payment_method_id is not null
order by payment_method_id asc
