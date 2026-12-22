select distinct
    effective_plan_days,
    case
        when effective_plan_days < 28 then 'short_pass'
        when effective_plan_days <= 35 then 'monthly'
        when effective_plan_days <= 120 then 'quarterly'
        when effective_plan_days <= 270 then 'semiannual'
        else 'annual'
    end as plan_bucket,
    coalesce(effective_plan_days >= 28, false) as is_mrr_eligible_plan
from {{ ref('int_transactions_clean') }}
where is_cancel = 0 and effective_plan_days is not null
order by effective_plan_days asc
