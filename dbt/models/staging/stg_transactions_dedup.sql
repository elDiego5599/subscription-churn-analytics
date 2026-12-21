{{ config(materialized='table') }}

with grouped as (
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
        min(row_hash) as row_hash,
        min(source_version) as source_version,
        (count(*) - 1)::bigint as duplicate_row_count
    from {{ ref('stg_transactions') }}
    group by
        msno,
        payment_method_id,
        payment_plan_days,
        plan_list_price,
        actual_amount_paid,
        is_auto_renew,
        transaction_date,
        membership_expire_date,
        is_cancel
)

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
    case
        when
            msno is null
            or transaction_date is null
            or membership_expire_date is null
            or is_cancel is null
            or (is_cancel = 0 and payment_plan_days is null)
            then 'missing_msno_or_date'
        when
            transaction_date < date '2015-01-01'
            or transaction_date > date '2017-12-31'
            then 'tx_date_out_of_range'
        when
            membership_expire_date < date '2015-01-01'
            or membership_expire_date > date '2020-01-01'
            then 'expire_date_out_of_range'
        when
            is_cancel = 0
            and membership_expire_date < transaction_date
            then 'expire_before_tx_non_cancel'
        when
            is_cancel = 0
            and payment_plan_days > 450
            then 'plan_days_gt_450_non_cancel'
        when
            is_cancel = 0
            and payment_plan_days <= 0
            and (
                (membership_expire_date - transaction_date) < 1
                or (membership_expire_date - transaction_date) > 450
            )
            then 'unrecoverable_plan_days_le_0'
    end as rejection_reason
from grouped
