{% macro bronze_or_fixture(table_name) -%}
  {%- if var('use_fixtures', false) -%}
    {{ ref('fixture_' ~ table_name) }}
  {%- else -%}
    {{ source('bronze', table_name) }}
  {%- endif -%}
{%- endmacro %}
