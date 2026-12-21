with train_labels as (
    select
        msno,
        is_churn
    from {{ ref('stg_churn_labels') }}
    where label_split = 'train_feb_2017'
),

feb_expiring_spells as (
    select
        msno,
        max(case when churn_status = 'churned' then 1 else 0 end) as derived_is_churn,
        bool_or(terminal_has_cancel) as has_cancel,
        bool_or(is_reactivated_later) as reactivated_later
    from {{ ref('int_churn_events') }}
    where spell_end_date between date '2017-02-01' and date '2017-02-28'
    group by msno
),

member_spell_presence as (
    select
        msno,
        bool_or(spell_start_date <= date '2017-02-28' and spell_end_date >= date '2017-02-01')
            as active_in_feb,
        max(case when spell_end_date between date '2017-03-01' and date '2017-03-31' then 1 else 0 end)
        = 1 as ends_in_mar
    from {{ ref('int_membership_spells') }}
    group by msno
),

joined as (
    select
        t.msno,
        t.is_churn as label_is_churn,
        coalesce(f.derived_is_churn, 0) as derived_is_churn,
        f.msno is not null as has_feb_ending_spell,
        coalesce(p.active_in_feb, false) as active_in_feb,
        coalesce(p.ends_in_mar, false) as ends_in_mar,
        coalesce(f.has_cancel, false) as has_cancel,
        coalesce(f.reactivated_later, false) as reactivated_later,
        p.msno is not null as has_any_clean_spell
    from train_labels as t
    left join feb_expiring_spells as f
        on t.msno = f.msno
    left join member_spell_presence as p
        on t.msno = p.msno
),

categorized as (
    select
        *,
        case
            when label_is_churn = derived_is_churn then 'agree'
            when not has_any_clean_spell then 'no_clean_spell'
            when has_cancel and derived_is_churn = 0 and label_is_churn = 1
                then 'cancel_then_resubscribe'
            when not has_feb_ending_spell and (ends_in_mar or active_in_feb)
                then 'expiry_shifted_outside_feb'
            else 'other'
        end as outcome_category
    from joined
)

select
    count(*)::bigint as total_train_members,
    count(*) filter (where has_any_clean_spell)::bigint as matched_members,
    count(*) filter (where label_is_churn = 1 and derived_is_churn = 1)::bigint as tp,
    count(*) filter (where label_is_churn = 0 and derived_is_churn = 1)::bigint as fp,
    count(*) filter (where label_is_churn = 0 and derived_is_churn = 0)::bigint as tn,
    count(*) filter (where label_is_churn = 1 and derived_is_churn = 0)::bigint as fn,
    round(
        count(*) filter (where label_is_churn = derived_is_churn)::double / count(*)::double,
        4
    ) as agreement_rate,
    round(
        count(*) filter (where label_is_churn = 1 and derived_is_churn = 1)::double
        / nullif(count(*) filter (where derived_is_churn = 1), 0)::double,
        4
    ) as precision_rate,
    round(
        count(*) filter (where label_is_churn = 1 and derived_is_churn = 1)::double
        / nullif(count(*) filter (where label_is_churn = 1), 0)::double,
        4
    ) as recall_rate,
    count(*) filter (where outcome_category = 'cancel_then_resubscribe')::bigint
        as disagree_cancel_then_resubscribe,
    count(*) filter (where outcome_category = 'expiry_shifted_outside_feb')::bigint
        as disagree_expiry_shifted_outside_feb,
    count(*) filter (where outcome_category = 'no_clean_spell')::bigint
        as disagree_no_clean_spell,
    count(*) filter (where outcome_category = 'other')::bigint
        as disagree_other
from categorized
