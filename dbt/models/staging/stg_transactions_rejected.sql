{{ config(materialized='table') }}

select
    msno,
    payment_method_id,
    payment_plan_days,
    plan_list_price,
    actual_amount_paid,
    is_auto_renew,
    transaction_date,
    membership_expire_date,
    is_cancel,
    source_version,
    row_hash,
    duplicate_row_count,
    rejection_reason
from {{ ref('stg_transactions_dedup') }}
where rejection_reason is not null
