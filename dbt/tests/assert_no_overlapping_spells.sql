with ordered as (
    select
        msno,
        spell_number,
        spell_start_date,
        spell_end_date,
        lead(spell_start_date) over (
            partition by msno
            order by spell_number
        ) as next_spell_start_date
    from {{ ref('int_membership_spells') }}
)

select
    msno,
    spell_number,
    spell_start_date,
    spell_end_date,
    next_spell_start_date
from ordered
where
    next_spell_start_date is not null
    and next_spell_start_date <= spell_end_date
