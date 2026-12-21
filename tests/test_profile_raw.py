from __future__ import annotations

from pathlib import Path

import duckdb
import pytest

from scripts.profile_raw import profile_bronze_dir, render_markdown_report

SECRET_IDS = ("msno_secret_alpha", "msno_secret_beta", "msno_secret_gamma", "msno_secret_delta")


def _write_fixture_bronze(bronze_dir: Path) -> None:
    bronze_dir.mkdir(parents=True, exist_ok=True)
    con = duckdb.connect()
    try:
        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', 1, -5, NULL, 7, DATE '2014-06-01'),
                    ('msno_secret_beta', 5, 0, 'female', 7, DATE '2015-05-01'),
                    ('msno_secret_gamma', 13, 120, 'male', 9, DATE '2016-01-15'),
                    ('msno_secret_delta', 4, 30, 'female', 3, DATE '2016-03-20')
                ) AS t(msno, city, bd, gender, registered_via, registration_init_time)
            ) TO '{(bronze_dir / "members_v3.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )

        # transactions + transactions_v2:
        # - exact dup row across v1 and v2: alpha 2017-02-01..2017-03-03
        # - payment_plan_days = 0: beta 2017-02-05
        # - actual_amount_paid = 0 (non-cancel): beta 2017-02-05
        # - discount tx (0 < paid < list): alpha 2017-02-01 (99 < 149)
        # - expire < transaction_date (non-cancel): gamma 2017-02-10 -> 2017-02-05
        # - same-day purchase + cancel pair: delta 2017-02-15
        # - cancel with expire > tx: delta 2017-02-15 -> 2017-03-17 (delta = +30)
        # - cancel with expire == tx: alpha 2017-02-20 -> 2017-02-20 (delta = 0)
        # - cancel with expire < tx: gamma 2017-02-25 -> 2017-02-20 (delta = -5)
        # - payment_plan_days > 450: gamma 2017-01-01 (plan_days = 500)
        # - short plan < 28: delta 2017-01-10 (plan_days = 7)
        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', 41, 30, 149, 99, 1, DATE '2017-02-01', DATE '2017-03-03', 0),
                    ('msno_secret_beta', 41, 0, 149, 0, 0, DATE '2017-02-05', DATE '2017-03-07', 0),
                    ('msno_secret_gamma', 38, 30, 149, 149, 1, DATE '2017-02-10', DATE '2017-02-05', 0),
                    ('msno_secret_delta', 41, 30, 149, 149, 1, DATE '2017-02-15', DATE '2017-03-17', 0),
                    ('msno_secret_delta', 41, 30, 149, 149, 0, DATE '2017-02-15', DATE '2017-03-17', 1),
                    ('msno_secret_gamma', 38, 500, 149, 149, 0, DATE '2017-01-01', DATE '2018-05-16', 0)
                ) AS t(
                    msno, payment_method_id, payment_plan_days, plan_list_price,
                    actual_amount_paid, is_auto_renew, transaction_date,
                    membership_expire_date, is_cancel
                )
            ) TO '{(bronze_dir / "transactions.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )

        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', 41, 30, 149, 99, 1, DATE '2017-02-01', DATE '2017-03-03', 0),
                    ('msno_secret_alpha', 41, 30, 149, 149, 0, DATE '2017-02-20', DATE '2017-02-20', 1),
                    ('msno_secret_gamma', 38, 30, 149, 149, 0, DATE '2017-02-25', DATE '2017-02-20', 1),
                    ('msno_secret_delta', 41, 7, 49, 49, 0, DATE '2017-01-10', DATE '2017-01-17', 0)
                ) AS t(
                    msno, payment_method_id, payment_plan_days, plan_list_price,
                    actual_amount_paid, is_auto_renew, transaction_date,
                    membership_expire_date, is_cancel
                )
            ) TO '{(bronze_dir / "transactions_v2.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )

        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', 0),
                    ('msno_secret_beta', 1)
                ) AS t(msno, is_churn)
            ) TO '{(bronze_dir / "train.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )

        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', 1),
                    ('msno_secret_gamma', 0)
                ) AS t(msno, is_churn)
            ) TO '{(bronze_dir / "train_v2.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )

        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', DATE '2017-02-01', 1, 0, 0, 0, 5, 4, 120.0),
                    ('msno_secret_beta', NULL, 0, 0, 0, 0, 1, 1, -10.0)
                ) AS t(
                    msno, date, num_25, num_50, num_75, num_985, num_100, num_unq, total_secs
                )
            ) TO '{(bronze_dir / "user_logs.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )

        con.execute(
            f"""
            COPY (
                SELECT * FROM (VALUES
                    ('msno_secret_alpha', DATE '2017-03-01', 2, 1, 0, 0, 10, 8, 300.0)
                ) AS t(
                    msno, date, num_25, num_50, num_75, num_985, num_100, num_unq, total_secs
                )
            ) TO '{(bronze_dir / "user_logs_v2.parquet").as_posix()}' (FORMAT PARQUET)
            """
        )
    finally:
        con.close()


def test_profile_bronze_dir_computes_exact_quirks(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    bronze_dir = data_root / "bronze"
    _write_fixture_bronze(bronze_dir)

    profile = profile_bronze_dir(bronze_dir, include_user_logs=True, data_root=data_root)

    members = profile["members"]
    assert members["bd_le_0_count"] == 2
    assert members["bd_gt_100_count"] == 1
    assert members["bd_valid_13_100_count"] == 1
    assert members["gender_null_count"] == 1
    assert members["gender_null_rate"] == pytest.approx(0.25)
    assert members["pre_2015_reg_count"] == 1

    tx = profile["transactions"]
    assert tx["raw_union_rows"] == 10
    assert tx["exact_distinct_rows"] == 9
    assert tx["exact_duplicates_count"] == 1
    assert tx["v1_v2_shared_exact_rows"] == 1
    assert tx["payment_plan_days_le_0_count"] == 1
    assert tx["payment_plan_days_gt_450_count"] == 1
    assert tx["short_plan_lt_28_count"] == 2
    assert tx["actual_amount_paid_eq_0_non_cancel_count"] == 1
    assert tx["discount_tx_count"] == 1
    assert tx["expire_before_tx_non_cancel_count"] == 1
    assert tx["same_day_purchase_and_cancel_pairs"] == 1
    assert tx["cancel_rows_count"] == 3
    assert tx["cancel_expire_after_tx_count"] == 1
    assert tx["cancel_expire_eq_tx_count"] == 1
    assert tx["cancel_expire_before_tx_count"] == 1

    train = profile["train"]
    assert train["train_rows"] == 2
    assert train["train_churn_rate"] == pytest.approx(0.5)
    assert train["train_v2_rows"] == 2
    assert train["train_v2_churn_rate"] == pytest.approx(0.5)
    assert train["overlapping_msno_count"] == 1

    logs = profile["user_logs"]
    assert logs["user_logs"]["row_count"] == 2
    assert logs["user_logs"]["null_date_count"] == 1
    assert logs["user_logs"]["negative_total_secs_count"] == 1
    assert logs["user_logs_v2"]["row_count"] == 1


def test_render_markdown_report_contains_sections_and_no_msno(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    bronze_dir = data_root / "bronze"
    _write_fixture_bronze(bronze_dir)

    profile = profile_bronze_dir(bronze_dir, include_user_logs=True, data_root=data_root)
    report = render_markdown_report(profile)

    for heading in (
        "## Table inventory",
        "## Null counts by column",
        "## Members quality",
        "## Transactions overlap and billing anomalies",
        "## Train label overlap",
        "## User logs summary",
    ):
        assert heading in report

    for secret in SECRET_IDS:
        assert secret not in report
    assert "—" not in report


def test_profile_rejects_dir_outside_data(tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        profile_bronze_dir(tmp_path / "bronze", data_root=tmp_path / "data")
