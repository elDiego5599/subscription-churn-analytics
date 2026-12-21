from __future__ import annotations

import argparse
import time
from dataclasses import dataclass
from pathlib import Path

import duckdb

from scripts.check_env import default_data_root, validate_data_dir


@dataclass(frozen=True)
class TableSpec:
    name: str
    csv_filename: str
    parquet_filename: str
    columns: tuple[tuple[str, str], ...]
    date_columns: tuple[str, ...] = ()


@dataclass(frozen=True)
class LoadResult:
    table_name: str
    rows_loaded: int
    output_bytes: int
    invalid_date_counts: dict[str, int]


_TX_COLUMNS: tuple[tuple[str, str], ...] = (
    ("msno", "VARCHAR"),
    ("payment_method_id", "INTEGER"),
    ("payment_plan_days", "INTEGER"),
    ("plan_list_price", "INTEGER"),
    ("actual_amount_paid", "INTEGER"),
    ("is_auto_renew", "INTEGER"),
    ("transaction_date", "DATE"),
    ("membership_expire_date", "DATE"),
    ("is_cancel", "INTEGER"),
)

_TRAIN_COLUMNS: tuple[tuple[str, str], ...] = (
    ("msno", "VARCHAR"),
    ("is_churn", "INTEGER"),
)

_USER_LOG_COLUMNS: tuple[tuple[str, str], ...] = (
    ("msno", "VARCHAR"),
    ("date", "DATE"),
    ("num_25", "BIGINT"),
    ("num_50", "BIGINT"),
    ("num_75", "BIGINT"),
    ("num_985", "BIGINT"),
    ("num_100", "BIGINT"),
    ("num_unq", "BIGINT"),
    ("total_secs", "DOUBLE"),
)

TABLE_SPECS: dict[str, TableSpec] = {
    "members_v3": TableSpec(
        name="members_v3",
        csv_filename="members_v3.csv",
        parquet_filename="members_v3.parquet",
        columns=(
            ("msno", "VARCHAR"),
            ("city", "INTEGER"),
            ("bd", "INTEGER"),
            ("gender", "VARCHAR"),
            ("registered_via", "INTEGER"),
            ("registration_init_time", "DATE"),
        ),
        date_columns=("registration_init_time",),
    ),
    "transactions": TableSpec(
        name="transactions",
        csv_filename="transactions.csv",
        parquet_filename="transactions.parquet",
        columns=_TX_COLUMNS,
        date_columns=("transaction_date", "membership_expire_date"),
    ),
    "transactions_v2": TableSpec(
        name="transactions_v2",
        csv_filename="transactions_v2.csv",
        parquet_filename="transactions_v2.parquet",
        columns=_TX_COLUMNS,
        date_columns=("transaction_date", "membership_expire_date"),
    ),
    "train": TableSpec(
        name="train",
        csv_filename="train.csv",
        parquet_filename="train.parquet",
        columns=_TRAIN_COLUMNS,
    ),
    "train_v2": TableSpec(
        name="train_v2",
        csv_filename="train_v2.csv",
        parquet_filename="train_v2.parquet",
        columns=_TRAIN_COLUMNS,
    ),
    "user_logs": TableSpec(
        name="user_logs",
        csv_filename="user_logs.csv",
        parquet_filename="user_logs.parquet",
        columns=_USER_LOG_COLUMNS,
        date_columns=("date",),
    ),
    "user_logs_v2": TableSpec(
        name="user_logs_v2",
        csv_filename="user_logs_v2.csv",
        parquet_filename="user_logs_v2.parquet",
        columns=_USER_LOG_COLUMNS,
        date_columns=("date",),
    ),
}


def _sql_quote_str(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def _sql_quote_ident(name: str) -> str:
    return '"' + name.replace('"', '""') + '"'


def _build_projection(spec: TableSpec) -> str:
    date_set = set(spec.date_columns)
    exprs: list[str] = []
    for col, dtype in spec.columns:
        ident = _sql_quote_ident(col)
        if col in date_set:
            exprs.append(
                f"CASE WHEN LENGTH(TRIM({ident})) = 8 "
                f"THEN try_strptime(TRIM({ident}), '%Y%m%d')::DATE "
                f"ELSE NULL END AS {ident}"
            )
        elif dtype == "VARCHAR":
            exprs.append(f"NULLIF(TRIM({ident}), '') AS {ident}")
        else:
            exprs.append(f"TRY_CAST(NULLIF(TRIM({ident}), '') AS {dtype}) AS {ident}")
    return ", ".join(exprs)


def load_csv_to_parquet(
    con: duckdb.DuckDBPyConnection,
    csv_path: Path,
    parquet_path: Path,
    table_name: str,
    data_root: Path | None = None,
) -> LoadResult:
    if table_name not in TABLE_SPECS:
        raise ValueError(f"Unknown table name: {table_name}")
    spec = TABLE_SPECS[table_name]

    resolved_csv = csv_path.resolve()
    if not resolved_csv.exists():
        raise FileNotFoundError(f"CSV file not found: {resolved_csv}")

    target_dir = validate_data_dir(parquet_path.parent, data_root=data_root)
    target_dir.mkdir(parents=True, exist_ok=True)
    resolved_parquet = target_dir / parquet_path.name

    csv_sql = _sql_quote_str(resolved_csv.as_posix())
    header_rows = con.execute(
        f"DESCRIBE SELECT * FROM read_csv({csv_sql}, header=true, all_varchar=true, "
        "auto_detect=true) LIMIT 0"
    ).fetchall()
    present_columns = {row[0] for row in header_rows}
    required_columns = [col for col, _dtype in spec.columns]
    missing = [col for col in required_columns if col not in present_columns]
    if missing:
        raise ValueError(f"Table {table_name} missing required columns: {', '.join(missing)}")

    tmp_parquet = target_dir / f".{resolved_parquet.name}.tmp"
    if tmp_parquet.exists():
        tmp_parquet.unlink()

    projection = _build_projection(spec)
    tmp_sql = _sql_quote_str(tmp_parquet.as_posix())
    try:
        con.execute(
            f"COPY (SELECT {projection} FROM read_csv({csv_sql}, header=true, "
            f"all_varchar=true, auto_detect=true)) TO {tmp_sql} "
            "(FORMAT PARQUET, COMPRESSION ZSTD)"
        )
        tmp_parquet.replace(resolved_parquet)
    except Exception:
        if tmp_parquet.exists():
            tmp_parquet.unlink()
        raise

    pq_sql = _sql_quote_str(resolved_parquet.as_posix())
    stat_exprs = ["COUNT(*)"]
    for col in spec.date_columns:
        ident = _sql_quote_ident(col)
        stat_exprs.append(f"COUNT(*) FILTER (WHERE {ident} IS NULL)")
    stats = con.execute(f"SELECT {', '.join(stat_exprs)} FROM read_parquet({pq_sql})").fetchone()
    assert stats is not None

    rows_loaded = int(stats[0])
    invalid_date_counts = {col: int(stats[idx + 1]) for idx, col in enumerate(spec.date_columns)}
    output_bytes = resolved_parquet.stat().st_size

    return LoadResult(
        table_name=table_name,
        rows_loaded=rows_loaded,
        output_bytes=output_bytes,
        invalid_date_counts=invalid_date_counts,
    )


def load_all_tables(
    raw_dir: Path,
    bronze_dir: Path,
    tables: list[str] | None = None,
    data_root: Path | None = None,
) -> list[LoadResult]:
    resolved_raw = validate_data_dir(raw_dir, data_root=data_root)
    resolved_bronze = validate_data_dir(bronze_dir, data_root=data_root)
    resolved_bronze.mkdir(parents=True, exist_ok=True)

    root = (data_root or default_data_root()).resolve()
    temp_dir = validate_data_dir(root / "tmp", data_root=data_root)
    temp_dir.mkdir(parents=True, exist_ok=True)

    selected = list(TABLE_SPECS.keys()) if tables is None else tables
    for name in selected:
        if name not in TABLE_SPECS:
            raise ValueError(f"Unknown table name: {name}")

    con = duckdb.connect()
    results: list[LoadResult] = []
    try:
        con.execute("SET preserve_insertion_order = false")
        con.execute(f"SET temp_directory = {_sql_quote_str(temp_dir.as_posix())}")
        for name in selected:
            spec = TABLE_SPECS[name]
            csv_path = resolved_raw / spec.csv_filename
            parquet_path = resolved_bronze / spec.parquet_filename
            result = load_csv_to_parquet(con, csv_path, parquet_path, name, data_root=data_root)
            results.append(result)
    finally:
        con.close()

    return results


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Convert KKBox raw CSVs to ZSTD bronze Parquet.")
    parser.add_argument(
        "--raw-dir",
        type=Path,
        default=default_data_root() / "raw",
        help="Input directory holding raw CSV files (default: data/raw).",
    )
    parser.add_argument(
        "--bronze-dir",
        type=Path,
        default=default_data_root() / "bronze",
        help="Output directory for bronze Parquet files (default: data/bronze).",
    )
    parser.add_argument(
        "--tables",
        nargs="+",
        choices=list(TABLE_SPECS.keys()),
        default=None,
        help="Subset of tables to load (default: all 7 tables).",
    )
    args = parser.parse_args(argv)

    start = time.monotonic()
    results = load_all_tables(args.raw_dir, args.bronze_dir, tables=args.tables)
    elapsed = time.monotonic() - start

    for res in results:
        size_mib = res.output_bytes / (1024**2)
        invalid_str = (
            ", ".join(f"{k}={v}" for k, v in res.invalid_date_counts.items())
            if res.invalid_date_counts
            else "none"
        )
        print(
            f"{res.table_name}: {res.rows_loaded:,} rows, {size_mib:.1f} MiB, "
            f"null/invalid dates: {invalid_str}"
        )
    print(f"Total load time: {elapsed:.1f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
