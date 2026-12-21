{{ config(materialized='table') }}

with clean_tx as (
    select
        msno,
        tx_seq,
        payment_method_id,
        effective_plan_days,
        is_auto_renew,
        is_free_tx,
        is_discount_tx,
        mrr_ntd,
        transaction_date,
        membership_expire_date,
        is_cancel
    from {{ ref('int_transactions_clean') }}
),

cancels as (
    select
        msno,
        transaction_date as cancel_tx_date,
        membership_expire_date as cancel_expire_date,
        tx_seq as cancel_tx_seq,
        coalesce(
            membership_expire_date between date '2015-01-01' and date '2020-01-01'
            and membership_expire_date >= transaction_date,
            false
        ) as is_valid_truncation_cancel
    from clean_tx
    where is_cancel = 1
),

raw_non_cancel as (
    select
        msno,
        tx_seq,
        payment_method_id,
        effective_plan_days,
        is_auto_renew,
        is_free_tx,
        is_discount_tx,
        mrr_ntd,
        transaction_date,
        membership_expire_date,
        greatest(
            transaction_date,
            membership_expire_date - effective_plan_days
        ) as service_start_date
    from clean_tx
    where is_cancel = 0
),

-- Match valid truncating cancels by temporal overlap against the active cycle window.
-- This handles nested short plans bought inside a longer plan accurately.
truncation_matches as (
    select
        nc.msno,
        nc.tx_seq,
        min(c.cancel_expire_date) as earliest_valid_cancel_expire
    from raw_non_cancel as nc
    inner join cancels as c
        on
            nc.msno = c.msno
            and c.is_valid_truncation_cancel
            and nc.tx_seq < c.cancel_tx_seq
            and nc.transaction_date <= c.cancel_tx_date
            and nc.membership_expire_date >= c.cancel_tx_date
            and nc.membership_expire_date > c.cancel_expire_date
    group by nc.msno, nc.tx_seq
),

non_cancel_intervals as (
    select
        nc.msno,
        nc.tx_seq,
        nc.payment_method_id,
        nc.effective_plan_days,
        nc.is_auto_renew,
        nc.is_free_tx,
        nc.is_discount_tx,
        nc.mrr_ntd,
        nc.transaction_date,
        nc.service_start_date,
        greatest(
            nc.service_start_date,
            coalesce(tm.earliest_valid_cancel_expire, nc.membership_expire_date)
        ) as effective_expire_date
    from raw_non_cancel as nc
    left join truncation_matches as tm
        on
            nc.msno = tm.msno
            and nc.tx_seq = tm.tx_seq
),

running_bounds as (
    select
        *,
        max(effective_expire_date) over (
            partition by msno
            order by service_start_date asc, effective_expire_date asc, tx_seq asc
            rows between unbounded preceding and 1 preceding
        ) as prior_max_expire
    from non_cancel_intervals
),

spell_flags as (
    select
        *,
        case
            when prior_max_expire is null then 1
            when service_start_date > prior_max_expire + interval 30 day then 1
            else 0
        end as is_new_spell,
        case
            when
                prior_max_expire is not null
                and service_start_date > prior_max_expire
                and service_start_date <= prior_max_expire + interval 30 day
                then (service_start_date - prior_max_expire)::integer
            else 0
        end as stitched_gap_days
    from running_bounds
),

spell_assigned as (
    select
        *,
        sum(is_new_spell) over (
            partition by msno
            order by service_start_date asc, effective_expire_date asc, tx_seq asc
            rows between unbounded preceding and current row
        )::integer as spell_number
    from spell_flags
),

spell_rollups as (
    select
        msno,
        spell_number,
        min(service_start_date) as spell_start_date,
        max(effective_expire_date) as spell_end_date,
        sum(stitched_gap_days)::integer as grace_gap_days,
        count(*)::integer as spell_tx_count,
        count(*) filter (where not is_free_tx)::integer as paid_tx_count,
        bool_or(is_free_tx) as has_free_tx,
        bool_or(is_discount_tx) as has_discount_tx
    from spell_assigned
    group by msno, spell_number
),

modal_payment_method as (
    select
        msno,
        spell_number,
        payment_method_id as modal_payment_method_id
    from (
        select
            msno,
            spell_number,
            payment_method_id,
            count(*) as method_cnt,
            max(tx_seq) as latest_tx_seq
        from spell_assigned
        group by msno, spell_number, payment_method_id
    )
    qualify row_number() over (
        partition by msno, spell_number
        order by method_cnt desc, latest_tx_seq desc, payment_method_id asc
    ) = 1
),

terminal_cycles as (
    select
        msno,
        spell_number,
        transaction_date as terminal_tx_date,
        payment_method_id as terminal_payment_method_id,
        effective_plan_days as terminal_plan_days,
        is_auto_renew as terminal_is_auto_renew,
        mrr_ntd as terminal_mrr_ntd
    from spell_assigned
    qualify row_number() over (
        partition by msno, spell_number
        order by effective_expire_date desc, tx_seq desc
    ) = 1
),

spell_with_next as (
    select
        r.msno,
        r.spell_number,
        r.spell_start_date,
        r.spell_end_date,
        r.grace_gap_days,
        r.spell_tx_count,
        r.paid_tx_count,
        r.has_free_tx,
        r.has_discount_tx,
        t.terminal_tx_date,
        t.terminal_payment_method_id,
        m.modal_payment_method_id,
        t.terminal_plan_days,
        t.terminal_is_auto_renew,
        t.terminal_mrr_ntd,
        lead(r.spell_start_date) over (
            partition by r.msno
            order by r.spell_number asc
        ) as next_spell_start_date
    from spell_rollups as r
    inner join terminal_cycles as t
        on
            r.msno = t.msno
            and r.spell_number = t.spell_number
    inner join modal_payment_method as m
        on
            r.msno = m.msno
            and r.spell_number = m.spell_number
),

-- Explicit cancel applies strictly on the terminal cycle or inside the 30-day grace window.
terminal_cancels as (
    select
        s.msno,
        s.spell_number,
        true as terminal_has_cancel
    from spell_with_next as s
    inner join cancels as c
        on
            s.msno = c.msno
            and s.terminal_tx_date <= c.cancel_tx_date
            and s.spell_end_date + interval 30 day >= c.cancel_tx_date
            and (
                s.next_spell_start_date is null
                or s.next_spell_start_date > c.cancel_tx_date
            )
    group by s.msno, s.spell_number
)

select
    s.msno,
    s.spell_number,
    s.spell_start_date,
    s.spell_end_date,
    s.grace_gap_days,
    s.spell_tx_count,
    s.paid_tx_count,
    s.has_free_tx,
    s.has_discount_tx,
    s.terminal_payment_method_id,
    s.modal_payment_method_id,
    s.terminal_plan_days,
    s.terminal_is_auto_renew,
    s.terminal_mrr_ntd,
    coalesce(tc.terminal_has_cancel, false) as terminal_has_cancel,
    md5(concat_ws('|', s.msno, s.spell_number::varchar)) as spell_id
from spell_with_next as s
left join terminal_cancels as tc
    on
        s.msno = tc.msno
        and s.spell_number = tc.spell_number
