{% macro load_user_logs_monthly(target_relation, logs_v1, logs_v2) %}
  {% if execute %}
    {% set quarter_bounds = [
        ('2015-01-01', '2015-04-01'),
        ('2015-04-01', '2015-07-01'),
        ('2015-07-01', '2015-10-01'),
        ('2015-10-01', '2016-01-01'),
        ('2016-01-01', '2016-04-01'),
        ('2016-04-01', '2016-07-01'),
        ('2016-07-01', '2016-10-01'),
        ('2016-10-01', '2017-01-01'),
        ('2017-01-01', '2017-04-01')
    ] %}
    {% for q_start, q_end in quarter_bounds %}
      {% set q_sql %}
        insert into {{ target_relation }}
        with unioned as (
            select
                msno,
                date as log_date,
                num_25,
                num_50,
                num_75,
                num_985,
                num_100,
                num_unq,
                total_secs
            from {{ logs_v1 }}
            where
                msno is not null
                and date >= date '{{ q_start }}'
                and date < date '{{ q_end }}'

            union all

            select
                msno,
                date as log_date,
                num_25,
                num_50,
                num_75,
                num_985,
                num_100,
                num_unq,
                total_secs
            from {{ logs_v2 }}
            where
                msno is not null
                and date >= date '{{ q_start }}'
                and date < date '{{ q_end }}'
        ),
        monthly as (
            select
                msno,
                date_trunc('month', log_date)::date as log_month,
                count(distinct log_date)::integer as active_days,
                sum(coalesce(num_25, 0))::bigint as total_num_25,
                sum(coalesce(num_50, 0))::bigint as total_num_50,
                sum(coalesce(num_75, 0))::bigint as total_num_75,
                sum(coalesce(num_985, 0))::bigint as total_num_985,
                sum(coalesce(num_100, 0))::bigint as total_num_100,
                sum(coalesce(num_unq, 0))::bigint as total_num_unq,
                sum(
                    case
                        when total_secs >= 0 and total_secs <= 86400 then total_secs
                        else 0.0
                    end
                ) as total_secs_valid,
                count(*) filter (where total_secs < 0)::integer as negative_secs_days,
                count(*) filter (where total_secs > 86400)::integer as outlier_secs_days
            from unioned
            group by msno, date_trunc('month', log_date)::date
        )
        select
            msno,
            log_month,
            active_days,
            total_num_25,
            total_num_50,
            total_num_75,
            total_num_985,
            total_num_100,
            total_num_unq,
            total_secs_valid,
            negative_secs_days,
            outlier_secs_days,
            total_secs_valid / 3600.0 as total_hours,
            case
                when
                    (total_num_25 + total_num_50 + total_num_75 + total_num_985 + total_num_100) > 0
                    then
                        total_num_100::double
                        / (
                            total_num_25 + total_num_50 + total_num_75
                            + total_num_985 + total_num_100
                        )::double
            end as completion_rate
        from monthly
      {% endset %}
      {% do run_query(q_sql) %}
    {% endfor %}
  {% endif %}
  select 1
{% endmacro %}
