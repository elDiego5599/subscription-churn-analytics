{{ config(materialized='table') }}

with clean_tx as (
    select
        msno,
        tx_seq,
        payment_method_id,
        effective_plan_days,
        actual_amount_paid,
        is_auto_renew,
        is_duration_imputed,
        is_free_tx,
        is_discount_tx,
        mrr_ntd,
        transaction_date,
        membership_expire_date,
        is_cancel
    from {{ ref('int_transactions_clean') }}
),

bounds as (
    select
        date_trunc('month', min(transaction_date))::date as min_tx_month,
        date_trunc('month', max(transaction_date))::date as max_tx_month,
        max(transaction_date) as snapshot_cutoff_date
    from clean_tx
),

calendar_months as (
    select
        gs.month_ts::date as month_start,
        (gs.month_ts + interval 1 month - interval 1 day)::date as month_end,
        (gs.month_ts + interval 1 month)::date as next_month_start,
        b.max_tx_month,
        b.snapshot_cutoff_date,
        coalesce(
            (gs.month_ts + interval 1 month - interval 1 day)::date
            > (b.snapshot_cutoff_date - interval 30 day)::date,
            false
        ) as is_provisional_month
    from bounds as b
    cross join generate_series(b.min_tx_month, b.max_tx_month, interval 1 month) as gs (month_ts)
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
        actual_amount_paid,
        is_auto_renew,
        is_duration_imputed,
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

intervals as (
    select
        nc.msno,
        nc.tx_seq,
        nc.payment_method_id,
        nc.effective_plan_days,
        nc.actual_amount_paid,
        nc.is_auto_renew,
        nc.is_duration_imputed,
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

paid_intervals as (
    select
        *,
        max(effective_expire_date) over (
            partition by msno
            order by service_start_date asc, effective_expire_date asc, tx_seq asc
            rows between unbounded preceding and 1 preceding
        ) as prior_paid_max_expire
    from intervals
    where
        not is_duration_imputed
        and not is_free_tx
        and effective_plan_days > 0
),

revenue_spans as (
    select
        msno,
        effective_plan_days,
        actual_amount_paid,
        greatest(
            service_start_date,
            coalesce(prior_paid_max_expire, service_start_date)
        ) as revenue_start_date,
        effective_expire_date
    from paid_intervals
),

monthly_recognized_revenue as (
    select
        r.msno,
        m.month_start,
        sum(
            (
                least(r.effective_expire_date, m.next_month_start)
                - greatest(r.revenue_start_date, m.month_start)
            )::double
            * (r.actual_amount_paid::double / r.effective_plan_days::double)
        ) as recognized_revenue_ntd,
        sum(
            case
                when r.effective_plan_days < 28
                    then
                        (
                            least(r.effective_expire_date, m.next_month_start)
                            - greatest(r.revenue_start_date, m.month_start)
                        )::double
                        * (r.actual_amount_paid::double / r.effective_plan_days::double)
                else 0.0
            end
        ) as short_plan_revenue_ntd
    from revenue_spans as r
    inner join calendar_months as m
        on
            r.revenue_start_date < m.next_month_start
            and r.effective_expire_date > m.month_start
    where r.effective_expire_date > r.revenue_start_date
    group by r.msno, m.month_start
),

monthly_cash as (
    select
        msno,
        date_trunc('month', transaction_date)::date as month_start,
        sum(actual_amount_paid)::double as cash_collected_ntd,
        bool_or(is_free_tx) as has_free_tx_in_month,
        bool_or(is_discount_tx) as has_discount_tx_in_month
    from intervals
    group by msno, date_trunc('month', transaction_date)::date
),

eom_covered as (
    select
        i.msno,
        m.month_start,
        i.mrr_ntd as active_paid_mrr_ntd,
        i.payment_method_id as eom_payment_method_id,
        i.effective_plan_days as eom_plan_days,
        i.is_auto_renew as eom_is_auto_renew
    from intervals as i
    inner join calendar_months as m
        on
            i.service_start_date <= m.month_end
            and i.effective_expire_date > m.month_end
    qualify row_number() over (
        partition by i.msno, m.month_start
        order by
            (i.mrr_ntd > 0) desc,
            i.effective_expire_date desc,
            i.tx_seq desc
    ) = 1
),

grace_candidates as (
    select
        s.msno,
        s.spell_start_date,
        m.month_start,
        m.month_end,
        m.snapshot_cutoff_date,
        s.terminal_payment_method_id,
        s.terminal_plan_days,
        s.terminal_is_auto_renew
    from {{ ref('int_membership_spells') }} as s
    left join {{ ref('int_churn_events') }} as c
        on s.spell_id = c.spell_id
    inner join calendar_months as m
        on
            (
                s.spell_start_date <= m.month_end
                and s.spell_end_date > m.month_end
            )
            or (
                m.month_start = m.max_tx_month
                and coalesce(c.is_right_censored, false)
                and s.spell_start_date <= m.month_end
                and s.spell_end_date <= m.month_end
                and s.spell_end_date > (m.snapshot_cutoff_date - interval 30 day)::date
            )
    left join eom_covered as ec
        on
            s.msno = ec.msno
            and m.month_start = ec.month_start
    where ec.msno is null
    qualify row_number() over (
        partition by s.msno, m.month_start
        order by s.spell_end_date desc, s.spell_number desc
    ) = 1
),

eom_grace as (
    select
        gc.msno,
        gc.month_start,
        coalesce(i.mrr_ntd, 0.0) as active_in_grace_mrr_ntd,
        coalesce(i.payment_method_id, gc.terminal_payment_method_id) as eom_payment_method_id,
        coalesce(i.effective_plan_days, gc.terminal_plan_days) as eom_plan_days,
        coalesce(i.is_auto_renew, gc.terminal_is_auto_renew) as eom_is_auto_renew
    from grace_candidates as gc
    left join intervals as i
        on
            gc.msno = i.msno
            and i.mrr_ntd > 0
            and i.effective_expire_date > i.service_start_date
            and gc.spell_start_date <= i.effective_expire_date
            and gc.month_end >= i.effective_expire_date
            and (least(gc.month_end, gc.snapshot_cutoff_date) - interval 30 day)::date
            <= i.effective_expire_date
    qualify row_number() over (
        partition by gc.msno, gc.month_start
        order by i.effective_expire_date desc, i.tx_seq desc
    ) = 1
),

eom_state as (
    select
        msno,
        month_start,
        true as is_covered_eom,
        false as is_in_grace_eom,
        active_paid_mrr_ntd,
        0.0 as active_in_grace_mrr_ntd,
        active_paid_mrr_ntd as total_tracked_mrr_ntd,
        eom_payment_method_id,
        eom_plan_days,
        eom_is_auto_renew
    from eom_covered

    union all

    select
        msno,
        month_start,
        false as is_covered_eom,
        true as is_in_grace_eom,
        0.0 as active_paid_mrr_ntd,
        active_in_grace_mrr_ntd,
        active_in_grace_mrr_ntd as total_tracked_mrr_ntd,
        eom_payment_method_id,
        eom_plan_days,
        eom_is_auto_renew
    from eom_grace
),

churn_exits as (
    select
        msno,
        date_trunc('month', churn_date)::date as month_start,
        churn_cause,
        churn_group
    from {{ ref('int_churn_events') }}
    where churn_status = 'churned'
    qualify row_number() over (
        partition by msno, date_trunc('month', churn_date)::date
        order by spell_end_date desc, spell_number desc
    ) = 1
),

member_month_spine as (
    select
        msno,
        month_start
    from eom_state
    union
    select
        msno,
        month_start
    from monthly_recognized_revenue
    union
    select
        msno,
        month_start
    from monthly_cash
    union
    select
        e.msno,
        (e.month_start + interval 1 month)::date as month_start
    from eom_state as e
    cross join bounds as b
    where
        e.total_tracked_mrr_ntd > 0
        and (e.month_start + interval 1 month)::date <= b.max_tx_month
),

first_paid_month as (
    select
        msno,
        min(month_start) as first_paid_eom_month
    from eom_state
    where total_tracked_mrr_ntd > 0
    group by msno
),

assembled as (
    select
        sp.msno,
        sp.month_start,
        cm.month_end,
        cm.snapshot_cutoff_date,
        cm.is_provisional_month,
        coalesce(es.is_covered_eom, false) as is_covered_eom,
        coalesce(es.is_in_grace_eom, false) as is_in_grace_eom,
        coalesce(es.is_covered_eom, false) or coalesce(es.is_in_grace_eom, false) as is_active_eom,
        coalesce(es.active_paid_mrr_ntd, 0.0) as active_paid_mrr_ntd,
        coalesce(es.active_in_grace_mrr_ntd, 0.0) as active_in_grace_mrr_ntd,
        coalesce(es.total_tracked_mrr_ntd, 0.0) as total_tracked_mrr_ntd,
        coalesce(prev_es.total_tracked_mrr_ntd, 0.0) as prev_tracked_mrr_ntd,
        round(coalesce(rr.recognized_revenue_ntd, 0.0), 4) as recognized_revenue_ntd,
        round(coalesce(rr.short_plan_revenue_ntd, 0.0), 4) as short_plan_revenue_ntd,
        round(coalesce(mc.cash_collected_ntd, 0.0), 4) as cash_collected_ntd,
        es.eom_payment_method_id,
        es.eom_plan_days,
        case
            when es.eom_plan_days is null then null
            when es.eom_plan_days < 28 then 'short_pass'
            when es.eom_plan_days <= 35 then 'monthly'
            when es.eom_plan_days <= 120 then 'quarterly'
            when es.eom_plan_days <= 270 then 'semiannual'
            else 'annual'
        end as eom_plan_bucket,
        es.eom_is_auto_renew,
        coalesce(mc.has_free_tx_in_month, false) as has_free_tx_in_month,
        coalesce(mc.has_discount_tx_in_month, false) as has_discount_tx_in_month,
        fp.first_paid_eom_month,
        ce.churn_cause,
        ce.churn_group
    from member_month_spine as sp
    inner join calendar_months as cm
        on sp.month_start = cm.month_start
    left join eom_state as es
        on
            sp.msno = es.msno
            and sp.month_start = es.month_start
    left join eom_state as prev_es
        on
            sp.msno = prev_es.msno
            and (sp.month_start - interval 1 month)::date = prev_es.month_start
    left join monthly_recognized_revenue as rr
        on
            sp.msno = rr.msno
            and sp.month_start = rr.month_start
    left join monthly_cash as mc
        on
            sp.msno = mc.msno
            and sp.month_start = mc.month_start
    left join first_paid_month as fp
        on sp.msno = fp.msno
    left join churn_exits as ce
        on
            sp.msno = ce.msno
            and sp.month_start = ce.month_start
)

select
    msno,
    month_start,
    month_end,
    snapshot_cutoff_date,
    is_provisional_month,
    is_covered_eom,
    is_in_grace_eom,
    is_active_eom,
    active_paid_mrr_ntd,
    active_in_grace_mrr_ntd,
    total_tracked_mrr_ntd,
    prev_tracked_mrr_ntd,
    recognized_revenue_ntd,
    short_plan_revenue_ntd,
    cash_collected_ntd,
    eom_payment_method_id,
    eom_plan_days,
    eom_plan_bucket,
    eom_is_auto_renew,
    has_free_tx_in_month,
    has_discount_tx_in_month,
    case
        when prev_tracked_mrr_ntd = 0.0 and total_tracked_mrr_ntd = 0.0 then 'none'
        when
            prev_tracked_mrr_ntd = 0.0
            and total_tracked_mrr_ntd > 0.0
            and month_start = first_paid_eom_month
            then 'new'
        when prev_tracked_mrr_ntd = 0.0 and total_tracked_mrr_ntd > 0.0 then 'reactivation'
        when prev_tracked_mrr_ntd > 0.0 and total_tracked_mrr_ntd = 0.0 then 'churn'
        when total_tracked_mrr_ntd > prev_tracked_mrr_ntd then 'expansion'
        when total_tracked_mrr_ntd < prev_tracked_mrr_ntd then 'contraction'
        else 'retained'
    end as mrr_movement_type,
    case
        when
            prev_tracked_mrr_ntd = 0.0
            and total_tracked_mrr_ntd > 0.0
            and month_start = first_paid_eom_month
            then total_tracked_mrr_ntd
        else 0.0
    end as new_mrr_ntd,
    case
        when
            prev_tracked_mrr_ntd = 0.0
            and total_tracked_mrr_ntd > 0.0
            and month_start > first_paid_eom_month
            then total_tracked_mrr_ntd
        else 0.0
    end as reactivation_mrr_ntd,
    case
        when prev_tracked_mrr_ntd > 0.0 and total_tracked_mrr_ntd > prev_tracked_mrr_ntd
            then total_tracked_mrr_ntd - prev_tracked_mrr_ntd
        else 0.0
    end as expansion_mrr_ntd,
    case
        when
            prev_tracked_mrr_ntd > 0.0
            and total_tracked_mrr_ntd > 0.0
            and total_tracked_mrr_ntd < prev_tracked_mrr_ntd
            then prev_tracked_mrr_ntd - total_tracked_mrr_ntd
        else 0.0
    end as contraction_mrr_ntd,
    case
        when prev_tracked_mrr_ntd > 0.0 and total_tracked_mrr_ntd = 0.0
            then prev_tracked_mrr_ntd
        else 0.0
    end as churned_mrr_ntd,
    churn_cause,
    churn_group
from assembled
