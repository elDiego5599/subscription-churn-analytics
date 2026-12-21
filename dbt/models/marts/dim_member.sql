with tx_summary as (
    select
        msno,
        min(date_trunc('month', transaction_date)::date) as first_tx_month,
        min(date_trunc('month', transaction_date)::date) filter (
            where is_free_tx
        ) as first_free_tx_month,
        min(date_trunc('month', transaction_date)::date) filter (
            where is_discount_tx
        ) as first_discount_tx_month,
        bool_or(is_free_tx) as ever_used_free_tx,
        bool_or(is_discount_tx) as ever_used_discount_tx
    from {{ ref('int_transactions_clean') }}
    where is_cancel = 0
    group by msno
),

qualifying_paid_tx as (
    select
        msno,
        date_trunc('month', transaction_date)::date as tx_month,
        effective_plan_days,
        is_auto_renew,
        mrr_ntd,
        tx_seq
    from {{ ref('int_transactions_clean') }}
    where
        is_cancel = 0
        and actual_amount_paid > 0
        and effective_plan_days >= 28
        and not is_duration_imputed
),

first_qualifying_month as (
    select
        msno,
        min(tx_month) as cohort_month
    from qualifying_paid_tx
    group by msno
),

cohort_plan as (
    select
        q.msno,
        q.tx_month as cohort_month,
        q.mrr_ntd as cohort_month_0_mrr_ntd,
        q.effective_plan_days as cohort_plan_days,
        case
            when q.effective_plan_days <= 35 then 'monthly'
            when q.effective_plan_days <= 120 then 'quarterly'
            when q.effective_plan_days <= 270 then 'semiannual'
            else 'annual'
        end as cohort_plan_bucket,
        q.is_auto_renew as cohort_is_auto_renew
    from qualifying_paid_tx as q
    inner join first_qualifying_month as fm
        on
            q.msno = fm.msno
            and q.tx_month = fm.cohort_month
    qualify row_number() over (
        partition by q.msno
        order by q.tx_seq desc
    ) = 1
)

select
    coalesce(m.msno, t.msno) as msno,
    coalesce(m.city, -1) as city,
    coalesce(m.registered_via, -1) as registered_via,
    m.registration_init_time,
    coalesce(m.age_band, 'unknown') as age_band,
    coalesce(m.gender_clean, 'unknown') as gender_clean,
    t.first_tx_month,
    t.first_free_tx_month,
    t.first_discount_tx_month,
    coalesce(t.ever_used_free_tx, false) as ever_used_free_tx,
    coalesce(t.ever_used_discount_tx, false) as ever_used_discount_tx,
    cp.cohort_month,
    cp.cohort_month_0_mrr_ntd,
    cp.cohort_plan_days,
    cp.cohort_plan_bucket,
    cp.cohort_is_auto_renew,
    coalesce(
        m.registration_init_time < date '2015-01-01'
        and t.first_tx_month in (date '2015-01-01', date '2015-02-01'),
        false
    ) as is_left_censored
from {{ ref('stg_members') }} as m
full outer join tx_summary as t
    on m.msno = t.msno
left join cohort_plan as cp
    on coalesce(m.msno, t.msno) = cp.msno
