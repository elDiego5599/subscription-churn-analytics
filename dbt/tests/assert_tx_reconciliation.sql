with raw_count as (
    select count(*)::bigint as raw_union_rows
    from {{ ref('stg_transactions') }}
),

dedup_dups as (
    select coalesce(sum(duplicate_row_count), 0)::bigint as exact_duplicates_removed
    from {{ ref('stg_transactions_dedup') }}
),

clean_count as (
    select count(*)::bigint as clean_rows
    from {{ ref('int_transactions_clean') }}
),

rejected_count as (
    select count(*)::bigint as rejected_rows
    from {{ ref('stg_transactions_rejected') }}
)

select
    raw_count.raw_union_rows,
    clean_count.clean_rows,
    rejected_count.rejected_rows,
    dedup_dups.exact_duplicates_removed
from raw_count
cross join dedup_dups
cross join clean_count
cross join rejected_count
where
    clean_count.clean_rows
    + rejected_count.rejected_rows
    + dedup_dups.exact_duplicates_removed
    != raw_count.raw_union_rows
