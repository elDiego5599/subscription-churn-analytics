{{ config(materialized='table') }}

with clean_rows as (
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
        case
            when is_cancel = 0 and payment_plan_days <= 0
                then (membership_expire_date - transaction_date)::integer
            else payment_plan_days
        end as effective_plan_days,
        coalesce(is_cancel = 0 and payment_plan_days <= 0, false) as is_duration_imputed,
        coalesce(is_cancel = 0 and actual_amount_paid = 0, false) as is_free_tx,
        coalesce(
            is_cancel = 0
            and actual_amount_paid > 0
            and actual_amount_paid < plan_list_price,
            false
        ) as is_discount_tx
    from {{ ref('stg_transactions_dedup') }}
    where rejection_reason is null
)

select
    msno,
    payment_method_id,
    payment_plan_days,
    effective_plan_days,
    plan_list_price,
    actual_amount_paid,
    is_auto_renew,
    transaction_date,
    membership_expire_date,
    is_cancel,
    is_duration_imputed,
    is_free_tx,
    is_discount_tx,
    source_version,
    row_hash,
    case
        when
            is_cancel = 0
            and not is_duration_imputed
            and not is_free_tx
            and effective_plan_days >= 28
            then round((actual_amount_paid * 30.0) / effective_plan_days, 4)
        else 0.0
    end as mrr_ntd,
    row_number() over (
        partition by msno
        order by
            transaction_date asc,
            is_cancel asc,
            membership_expire_date asc,
            actual_amount_paid desc,
            payment_plan_days desc,
            row_hash asc
    )::bigint as tx_seq
from clean_rows
