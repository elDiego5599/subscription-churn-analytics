{{ config(materialized='view') }}

select
    row_hash,
    msno,
    tx_seq,
    payment_method_id,
    payment_plan_days,
    effective_plan_days,
    case
        when effective_plan_days < 28 then 'short_pass'
        when effective_plan_days <= 35 then 'monthly'
        when effective_plan_days <= 120 then 'quarterly'
        when effective_plan_days <= 270 then 'semiannual'
        else 'annual'
    end as plan_bucket,
    plan_list_price,
    actual_amount_paid,
    case
        when
            is_cancel = 0
            and not is_duration_imputed
            and effective_plan_days >= 28
            then round((plan_list_price * 30.0) / effective_plan_days, 4)
        else 0.0
    end as list_mrr_ntd,
    mrr_ntd,
    is_auto_renew,
    transaction_date,
    membership_expire_date,
    is_cancel,
    is_duration_imputed,
    is_free_tx,
    is_discount_tx,
    source_version
from {{ ref('int_transactions_clean') }}
