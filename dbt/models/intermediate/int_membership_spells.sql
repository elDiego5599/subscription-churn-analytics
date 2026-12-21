{{ config(materialized='table') }}

with grouped_tx as (
    select
        *,
        sum(case when is_cancel = 0 then 1 else 0 end) over (
            partition by msno
            order by tx_seq asc
            rows between unbounded preceding and current row
        ) as non_cancel_group
    from {{ ref('int_transactions_clean') }}
),

cancel_by_group as (
    select
        msno,
        non_cancel_group,
        max(case when is_cancel = 1 then 1 else 0 end) = 1 as has_cancel_on_cycle,
        min(
            case
                when
                    is_cancel = 1
                    and membership_expire_date between date '2015-01-01' and date '2020-01-01'
                    and membership_expire_date >= transaction_date
                    then membership_expire_date
            end
        ) as earliest_valid_cancel_expire
    from grouped_tx
    where non_cancel_group > 0
    group by msno, non_cancel_group
),

non_cancel_intervals as (
    select
        tx.msno,
        tx.tx_seq,
        tx.payment_method_id,
        tx.effective_plan_days,
        tx.is_auto_renew,
        tx.is_free_tx,
        tx.is_discount_tx,
        tx.mrr_ntd,
        greatest(
            tx.transaction_date,
            tx.membership_expire_date - tx.effective_plan_days
        ) as service_start_date,
        greatest(
            greatest(
                tx.transaction_date,
                tx.membership_expire_date - tx.effective_plan_days
            ),
            case
                when
                    c.earliest_valid_cancel_expire is not null
                    and c.earliest_valid_cancel_expire < tx.membership_expire_date
                    then c.earliest_valid_cancel_expire
                else tx.membership_expire_date
            end
        ) as effective_expire_date,
        coalesce(c.has_cancel_on_cycle, false) as has_cancel_on_cycle
    from grouped_tx as tx
    left join cancel_by_group as c
        on
            tx.msno = c.msno
            and tx.non_cancel_group = c.non_cancel_group
    where tx.is_cancel = 0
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
        bool_or(is_discount_tx) as has_discount_tx,
        mode(payment_method_id) as modal_payment_method_id
    from spell_assigned
    group by msno, spell_number
),

terminal_cycles as (
    select
        msno,
        spell_number,
        payment_method_id as terminal_payment_method_id,
        effective_plan_days as terminal_plan_days,
        is_auto_renew as terminal_is_auto_renew,
        has_cancel_on_cycle as terminal_has_cancel,
        mrr_ntd as terminal_mrr_ntd
    from spell_assigned
    qualify row_number() over (
        partition by msno, spell_number
        order by effective_expire_date desc, tx_seq desc
    ) = 1
)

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
    t.terminal_payment_method_id,
    r.modal_payment_method_id,
    t.terminal_plan_days,
    t.terminal_is_auto_renew,
    t.terminal_has_cancel,
    t.terminal_mrr_ntd,
    md5(concat_ws('|', r.msno, r.spell_number::varchar)) as spell_id
from spell_rollups as r
inner join terminal_cycles as t
    on
        r.msno = t.msno
        and r.spell_number = t.spell_number
