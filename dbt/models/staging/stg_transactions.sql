with unioned as (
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
        'v1' as source_version
    from {{ bronze_or_fixture('transactions') }}

    union all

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
        'v2' as source_version
    from {{ bronze_or_fixture('transactions_v2') }}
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
    md5(
        concat_ws(
            '|',
            coalesce(msno, '__null__'),
            coalesce(cast(payment_method_id as varchar), '__null__'),
            coalesce(cast(payment_plan_days as varchar), '__null__'),
            coalesce(cast(plan_list_price as varchar), '__null__'),
            coalesce(cast(actual_amount_paid as varchar), '__null__'),
            coalesce(cast(is_auto_renew as varchar), '__null__'),
            coalesce(cast(transaction_date as varchar), '__null__'),
            coalesce(cast(membership_expire_date as varchar), '__null__'),
            coalesce(cast(is_cancel as varchar), '__null__')
        )
    ) as row_hash
from unioned
