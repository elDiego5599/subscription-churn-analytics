select
    registered_via,
    channel_label,
    auto_renew_segment,
    member_count,
    eligible_members_6m,
    eligible_members_12m,
    eligible_members_24m,
    empirical_ltv_6m_ntd,
    empirical_ltv_12m_ntd,
    empirical_ltv_24m_ntd,
    empirical_ltv_12m_gm25_ntd,
    empirical_ltv_12m_gm30_ntd,
    empirical_ltv_12m_gm35_ntd,
    max_cac_3x_12m_ntd,
    arpu_monthly_ntd,
    monthly_churn_rate,
    formula_ltv_ceiling_ntd,
    cac_scenario_label,
    cac_ntd,
    ltv_to_cac_12m,
    payback_months,
    is_assumption,
    is_margin_assumption,
    is_formula_ceiling
from {{ ref('mart_unit_economics') }}
where meets_privacy_threshold
order by
    auto_renew_segment asc,
    empirical_ltv_12m_ntd desc nulls last,
    registered_via asc,
    cac_ntd asc
