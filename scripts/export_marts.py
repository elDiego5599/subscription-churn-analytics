from __future__ import annotations

import argparse
import os
import re
import tempfile
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

import duckdb

_IDENTIFIER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


@dataclass(frozen=True)
class MartExportSpec:
    table_name: str
    order_by: str
    privacy_flag_column: str | None = None
    min_member_column: str | None = None


@dataclass(frozen=True)
class ExportResult:
    table_name: str
    output_path: Path
    rows_exported: int
    rows_suppressed: int
    output_bytes: int


EXPORTABLE_MARTS: dict[str, MartExportSpec] = {
    "mart_mrr_bridge": MartExportSpec(
        table_name="mart_mrr_bridge",
        order_by="month_start asc",
        min_member_column="total_active_members",
    ),
    "mart_cohort_retention": MartExportSpec(
        table_name="mart_cohort_retention",
        order_by=(
            "cohort_slice asc, cohort_segment_type asc, cohort_segment_value asc, "
            "cohort_month asc, month_of_life asc"
        ),
        privacy_flag_column="meets_privacy_threshold",
    ),
    "mart_unit_economics": MartExportSpec(
        table_name="mart_unit_economics",
        order_by="registered_via asc, auto_renew_segment asc, cac_ntd asc",
        privacy_flag_column="meets_privacy_threshold",
    ),
    "mart_churn_profiles": MartExportSpec(
        table_name="mart_churn_profiles",
        order_by="profile_dimension asc, distinct_members desc, profile_value asc",
        privacy_flag_column="meets_privacy_threshold",
    ),
}


def _validate_identifier(identifier: str, kind: str) -> str:
    if not _IDENTIFIER_RE.fullmatch(identifier):
        raise ValueError(f"Invalid {kind} identifier: {identifier!r}")
    return identifier


def _escape_sql_string(value: str) -> str:
    return value.replace("'", "''")


def export_marts(
    warehouse_path: Path,
    output_dir: Path,
    *,
    schema: str = "main_marts",
    tables: Sequence[str] | None = None,
    min_member_count: int = 50,
) -> list[ExportResult]:
    if min_member_count < 50:
        raise ValueError(f"min_member_count must be >= 50, got {min_member_count}")

    validated_schema = _validate_identifier(schema, "schema")
    requested_tables = (
        list(EXPORTABLE_MARTS.keys()) if tables is None else list(dict.fromkeys(tables))
    )

    for table_name in requested_tables:
        if table_name not in EXPORTABLE_MARTS:
            raise ValueError(
                f"Table {table_name!r} is not in export allowlist: {sorted(EXPORTABLE_MARTS)}"
            )

    if not warehouse_path.exists():
        raise FileNotFoundError(f"Warehouse database not found: {warehouse_path}")

    output_dir.mkdir(parents=True, exist_ok=True)
    results: list[ExportResult] = []

    conn = duckdb.connect(str(warehouse_path), read_only=True)
    try:
        for table_name in requested_tables:
            spec = EXPORTABLE_MARTS[table_name]
            qualified = f"{validated_schema}.{spec.table_name}"

            columns = [row[0] for row in conn.execute(f"describe {qualified}").fetchall()]
            identifier_cols = [col for col in columns if "msno" in col.lower()]
            if identifier_cols:
                raise ValueError(
                    f"Refusing to export {qualified}: contains identifier column(s) "
                    f"{identifier_cols}"
                )

            if spec.min_member_column is not None:
                if spec.min_member_column not in columns:
                    raise ValueError(
                        f"Refusing to export {qualified}: missing privacy check column "
                        f"{spec.min_member_column!r}"
                    )
                below_count = conn.execute(
                    f"select count(*) from {qualified} "
                    f"where coalesce({spec.min_member_column}, 0) < ?",
                    [min_member_count],
                ).fetchone()
                if below_count and below_count[0] > 0:
                    raise ValueError(
                        f"Refusing to export {qualified}: {below_count[0]} row(s) have "
                        f"{spec.min_member_column} < {min_member_count}"
                    )

            total_rows = int(conn.execute(f"select count(*) from {qualified}").fetchone()[0])

            where_clause = ""
            if spec.privacy_flag_column is not None:
                if spec.privacy_flag_column not in columns:
                    raise ValueError(
                        f"Refusing to export {qualified}: missing privacy flag column "
                        f"{spec.privacy_flag_column!r}"
                    )
                where_clause = f"where coalesce({spec.privacy_flag_column}, false)"

            exported_rows = int(
                conn.execute(f"select count(*) from {qualified} {where_clause}").fetchone()[0]
            )
            suppressed_rows = total_rows - exported_rows

            target_path = output_dir / f"{spec.table_name}.csv"
            fd, tmp_name = tempfile.mkstemp(
                prefix=f".{spec.table_name}_",
                suffix=".csv.tmp",
                dir=output_dir,
            )
            os.close(fd)
            tmp_path = Path(tmp_name)
            try:
                escaped_tmp = _escape_sql_string(str(tmp_path))
                export_sql = (
                    f"copy ("
                    f"select * from {qualified} {where_clause} order by {spec.order_by}"
                    f") to '{escaped_tmp}' (header, delimiter ',')"
                )
                conn.execute(export_sql)
                tmp_path.replace(target_path)
            except Exception:
                tmp_path.unlink(missing_ok=True)
                raise

            results.append(
                ExportResult(
                    table_name=spec.table_name,
                    output_path=target_path,
                    rows_exported=exported_rows,
                    rows_suppressed=suppressed_rows,
                    output_bytes=target_path.stat().st_size,
                )
            )
    finally:
        conn.close()

    return results


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Export allowlisted aggregated marts from DuckDB to CSV for Power BI."
    )
    parser.add_argument(
        "--warehouse",
        type=Path,
        default=Path(os.environ.get("KKBOX_WAREHOUSE_PATH", "data/warehouse.duckdb")),
        help="Path to the DuckDB warehouse file.",
    )
    parser.add_argument(
        "--schema",
        default="main_marts",
        help="Schema containing the aggregated mart tables.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("powerbi/data"),
        help="Directory where aggregated CSV exports are written.",
    )
    parser.add_argument(
        "--tables",
        nargs="+",
        default=None,
        help="Optional subset of allowlisted mart tables to export.",
    )
    parser.add_argument(
        "--min-member-count",
        type=int,
        default=50,
        help="Minimum member count required for non-flagged marts.",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    results = export_marts(
        args.warehouse,
        args.output_dir,
        schema=args.schema,
        tables=args.tables,
        min_member_count=args.min_member_count,
    )
    for result in results:
        print(
            f"{result.table_name}: exported={result.rows_exported} "
            f"suppressed={result.rows_suppressed} bytes={result.output_bytes} "
            f"path={result.output_path}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
