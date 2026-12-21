{{ config(materialized='table') }}

with cutoff as (
    select max(transaction_date) as snapshot_cutoff_date
    from {{ ref('int_transactions_clean') }}
),

spells_with_next as (
    select
        s.*,
        c.snapshot_cutoff_date,
        lead(s.spell_start_date) over (
            partition by s.msno
            order by s.spell_number asc
        ) as next_spell_start_date
    from {{ ref('int_membership_spells') }} as s
    cross join cutoff as c
),

classified as (
    select
        spell_id,
        msno,
        spell_number,
        spell_start_date,
        spell_end_date,
        grace_gap_days,
        spell_tx_count,
        paid_tx_count,
        has_free_tx,
        has_discount_tx,
        terminal_payment_method_id,
        modal_payment_method_id,
        terminal_plan_days,
        terminal_is_auto_renew,
        terminal_has_cancel,
        terminal_mrr_ntd,
        snapshot_cutoff_date,
        next_spell_start_date,
        coalesce(
            spell_end_date > snapshot_cutoff_date - interval 30 day,
            false
        ) as is_right_censored
    from spells_with_next
)

select
    spell_id,
    msno,
    spell_number,
    spell_start_date,
    spell_end_date,
    grace_gap_days,
    spell_tx_count,
    paid_tx_count,
    has_free_tx,
    has_discount_tx,
    terminal_payment_method_id,
    modal_payment_method_id,
    terminal_plan_days,
    terminal_is_auto_renew,
    terminal_has_cancel,
    terminal_mrr_ntd,
    snapshot_cutoff_date,
    is_right_censored,
    case
        when is_right_censored then 'right_censored'
        else 'churned'
    end as churn_status,
    case
        when not is_right_censored then spell_end_date
    end as churn_date,
    case
        when not is_right_censored then (spell_end_date + interval 30 day)::date
    end as churn_confirmation_date,
    case
        when is_right_censored then null
        when terminal_has_cancel then 'explicit_cancel'
        when terminal_is_auto_renew = 0 then 'manual_non_renewal'
        else 'auto_renew_lapse'
    end as churn_cause,
    case
        when is_right_censored then null
        when terminal_has_cancel or terminal_is_auto_renew = 0 then 'voluntary_or_manual'
        else 'passive'
    end as churn_group,
    coalesce(next_spell_start_date is not null, false) as is_reactivated_later,
    case
        when next_spell_start_date is not null
            then (next_spell_start_date - spell_end_date)::integer
    end as days_to_reactivation
from classified
