with bounds as (
    select
        date_trunc('month', min(transaction_date))::date as min_tx_month,
        date_trunc('month', max(transaction_date))::date as max_tx_month,
        max(transaction_date) as snapshot_cutoff_date
    from {{ ref('int_transactions_clean') }}
)

select
    gs.month_ts::date as month_start,
    (gs.month_ts + interval 1 month - interval 1 day)::date as month_end,
    extract(year from gs.month_ts)::integer as year_num,
    extract(month from gs.month_ts)::integer as month_num,
    strftime(gs.month_ts, '%Y-%m') as year_month_label,
    (
        extract(day from (gs.month_ts + interval 1 month - interval 1 day))
    )::integer as days_in_month,
    b.snapshot_cutoff_date,
    coalesce(
        (gs.month_ts + interval 1 month - interval 1 day)::date
        > (b.snapshot_cutoff_date - interval 30 day)::date,
        false
    ) as is_provisional_month
from bounds as b
cross join generate_series(b.min_tx_month, b.max_tx_month, interval 1 month) as gs (month_ts)
order by month_start asc
