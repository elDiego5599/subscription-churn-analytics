select
    registered_via,
    auto_renew_segment,
    cac_scenario_label,
    is_assumption,
    is_margin_assumption,
    is_formula_ceiling,
    gross_margin_assumption
from {{ ref('mart_unit_economics') }}
where
    not coalesce(is_assumption, false)
    or not coalesce(is_margin_assumption, false)
    or not coalesce(is_formula_ceiling, false)
    or abs(gross_margin_assumption - {{ var('gross_margin_rate') }}) > 1e-9
