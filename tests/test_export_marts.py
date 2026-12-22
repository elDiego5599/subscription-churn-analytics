from __future__ import annotations

import csv
from pathlib import Path

import duckdb
import pytest

from scripts.export_marts import EXPORTABLE_MARTS, export_marts, main


def _create_sample_warehouse(db_path: Path, *, include_msno_in_bridge: bool = False) -> None:
    conn = duckdb.connect(str(db_path))
    try:
        conn.execute("create schema main_marts")

        if include_msno_in_bridge:
            conn.execute("""
                create table main_marts.mart_mrr_bridge as
                select
                    date '2017-02-01' as month_start,
                    'abc123' as msno,
                    100.0 as ending_mrr_ntd,
                    100::bigint as total_active_members
            """)
        else:
            conn.execute("""
                create table main_marts.mart_mrr_bridge as
                select
                    date '2017-02-01' as month_start,
                    150.0 as ending_mrr_ntd,
                    120::bigint as total_active_members
                union all
                select
                    date '2017-01-01' as month_start,
                    140.0 as ending_mrr_ntd,
                    110::bigint as total_active_members
            """)

        conn.execute("""
            create table main_marts.mart_cohort_retention as
            select
                'acquisition' as cohort_slice,
                'all' as cohort_segment_type,
                'all' as cohort_segment_value,
                date '2016-01-01' as cohort_month,
                0 as month_of_life,
                100::bigint as cohort_size_members,
                1.0 as logo_retention_rate,
                true as meets_privacy_threshold
            union all
            select
                'acquisition' as cohort_slice,
                'all' as cohort_segment_type,
                'all' as cohort_segment_value,
                date '2016-02-01' as cohort_month,
                0 as month_of_life,
                20::bigint as cohort_size_members,
                1.0 as logo_retention_rate,
                false as meets_privacy_threshold
        """)

        conn.execute("""
            create table main_marts.mart_unit_economics as
            select
                7 as registered_via,
                'all' as auto_renew_segment,
                150.0 as cac_ntd,
                300::bigint as member_count,
                true as is_assumption,
                true as meets_privacy_threshold
            union all
            select
                99 as registered_via,
                'all' as auto_renew_segment,
                150.0 as cac_ntd,
                10::bigint as member_count,
                true as is_assumption,
                false as meets_privacy_threshold
        """)

        conn.execute("""
            create table main_marts.mart_churn_profiles as
            select
                'auto_renew' as profile_dimension,
                'auto_renew' as profile_value,
                500::bigint as distinct_members,
                0.05 as monthly_churn_rate,
                true as meets_privacy_threshold
            union all
            select
                'city' as profile_dimension,
                '99' as profile_value,
                12::bigint as distinct_members,
                0.10 as monthly_churn_rate,
                false as meets_privacy_threshold
        """)
    finally:
        conn.close()


def test_export_marts_writes_ordered_privacy_filtered_csvs(tmp_path: Path) -> None:
    db_path = tmp_path / "warehouse.duckdb"
    out_dir = tmp_path / "exports"
    _create_sample_warehouse(db_path)

    results = export_marts(db_path, out_dir)
    assert [r.table_name for r in results] == list(EXPORTABLE_MARTS.keys())

    by_name = {r.table_name: r for r in results}
    assert by_name["mart_mrr_bridge"].rows_exported == 2
    assert by_name["mart_mrr_bridge"].rows_suppressed == 0
    assert by_name["mart_cohort_retention"].rows_exported == 1
    assert by_name["mart_cohort_retention"].rows_suppressed == 1
    assert by_name["mart_unit_economics"].rows_exported == 1
    assert by_name["mart_unit_economics"].rows_suppressed == 1
    assert by_name["mart_churn_profiles"].rows_exported == 1
    assert by_name["mart_churn_profiles"].rows_suppressed == 1

    with (out_dir / "mart_mrr_bridge.csv").open(newline="", encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle))
    assert [r["month_start"] for r in rows] == ["2017-01-01", "2017-02-01"]

    with (out_dir / "mart_cohort_retention.csv").open(newline="", encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle))
    assert len(rows) == 1
    assert rows[0]["cohort_month"] == "2016-01-01"


def test_export_marts_rejects_msno_column_without_writing_file(tmp_path: Path) -> None:
    db_path = tmp_path / "warehouse.duckdb"
    out_dir = tmp_path / "exports"
    _create_sample_warehouse(db_path, include_msno_in_bridge=True)

    with pytest.raises(ValueError, match="msno"):
        export_marts(db_path, out_dir, tables=["mart_mrr_bridge"])

    assert not (out_dir / "mart_mrr_bridge.csv").exists()


def test_export_marts_rejects_non_allowlisted_tables(tmp_path: Path) -> None:
    db_path = tmp_path / "warehouse.duckdb"
    out_dir = tmp_path / "exports"
    _create_sample_warehouse(db_path)

    with pytest.raises(ValueError, match="allowlist"):
        export_marts(db_path, out_dir, tables=["dim_member"])


def test_export_marts_rejects_bridge_row_below_min_member_count(tmp_path: Path) -> None:
    db_path = tmp_path / "warehouse.duckdb"
    out_dir = tmp_path / "exports"
    _create_sample_warehouse(db_path)

    with pytest.raises(ValueError, match="total_active_members"):
        export_marts(db_path, out_dir, tables=["mart_mrr_bridge"], min_member_count=115)

    assert not (out_dir / "mart_mrr_bridge.csv").exists()


def test_export_marts_enforces_floor_and_deduplicates_tables(tmp_path: Path) -> None:
    db_path = tmp_path / "warehouse.duckdb"
    out_dir = tmp_path / "exports"
    _create_sample_warehouse(db_path)

    with pytest.raises(ValueError, match="min_member_count"):
        export_marts(db_path, out_dir, tables=["mart_mrr_bridge"], min_member_count=10)

    results = export_marts(
        db_path,
        out_dir,
        tables=["mart_mrr_bridge", "mart_mrr_bridge"],
    )
    assert [r.table_name for r in results] == ["mart_mrr_bridge"]


def test_cli_main_exports_and_returns_zero(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    db_path = tmp_path / "warehouse.duckdb"
    out_dir = tmp_path / "exports"
    _create_sample_warehouse(db_path)

    exit_code = main(["--warehouse", str(db_path), "--output-dir", str(out_dir)])
    captured = capsys.readouterr()

    assert exit_code == 0
    assert "mart_mrr_bridge" in captured.out
    assert "suppressed=1" in captured.out
    assert all((out_dir / f"{name}.csv").exists() for name in EXPORTABLE_MARTS)


def test_committed_powerbi_exports_are_privacy_safe() -> None:
    export_dir = Path("powerbi/data")
    if not export_dir.exists():
        pytest.skip("powerbi/data does not exist yet")

    csv_files = sorted(export_dir.glob("*.csv"))
    if not csv_files:
        pytest.skip("powerbi/data has no CSV exports yet")

    allowed_filenames = {f"{name}.csv" for name in EXPORTABLE_MARTS}
    for csv_path in csv_files:
        assert csv_path.name in allowed_filenames, f"Unexpected export file: {csv_path.name}"
        assert csv_path.stat().st_size < 5 * 1024 * 1024

        with csv_path.open(newline="", encoding="utf-8") as handle:
            reader = csv.DictReader(handle)
            fieldnames = reader.fieldnames or []
            assert all("msno" not in col.lower() for col in fieldnames), (
                f"Identifier column found in {csv_path.name}: {fieldnames}"
            )
            rows = list(reader)

        assert len(rows) > 0, f"Export file is empty: {csv_path.name}"
        if "meets_privacy_threshold" in fieldnames:
            assert all(
                r["meets_privacy_threshold"].strip().lower() not in {"false", "0", ""} for r in rows
            ), f"Privacy-suppressed row leaked in {csv_path.name}"
