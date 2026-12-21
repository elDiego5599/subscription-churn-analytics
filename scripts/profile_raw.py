from __future__ import annotations

import argparse
from pathlib import Path
from typing import Any

import duckdb

from scripts.check_env import default_data_root, validate_data_dir

_CORE_TABLES: tuple[str, ...] = (
    "members_v3",
    "transactions",
    "transactions_v2",
    "train",
    "train_v2",
)
_LOG_TABLES: tuple[str, ...] = ("user_logs", "user_logs_v2")
_DATE_COLUMN_MAP: dict[str, str] = {
    "members_v3": "registration_init_time",
    "transactions": "transaction_date",
    "transactions_v2": "transaction_date",
    "user_logs": "date",
    "user_logs_v2": "date",
}


def _sql_quote_str(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def _pq_sql(bronze_dir: Path, name: str) -> str:
    return _sql_quote_str((bronze_dir / f"{name}.parquet").as_posix())


def _fmt_date(value: Any) -> str | None:
    return value.isoformat() if value is not None else None


def _profile_table_inventory(
    con: duckdb.DuckDBPyConnection,
    bronze_dir: Path,
    table_names: list[str],
) -> dict[str, dict[str, Any]]:
    inventory: dict[str, dict[str, Any]] = {}
    for name in table_names:
        path = bronze_dir / f"{name}.parquet"
        if not path.exists():
            continue
        pq = _sql_quote_str(path.as_posix())
        date_col = _DATE_COLUMN_MAP.get(name)
        schema_rows = con.execute(f"DESCRIBE SELECT * FROM read_parquet({pq}) LIMIT 0").fetchall()
        cols = [row[0] for row in schema_rows]

        exprs = [
            "COUNT(*) AS row_count",
            "COUNT(DISTINCT msno) AS distinct_msno",
        ]
        if date_col and date_col in cols:
            exprs.append(f'MIN("{date_col}") AS min_date')
            exprs.append(f'MAX("{date_col}") AS max_date')
        for col in cols:
            exprs.append(f'COUNT(*) FILTER (WHERE "{col}" IS NULL) AS "null__{col}"')

        row = con.execute(f"SELECT {', '.join(exprs)} FROM read_parquet({pq})").fetchone()
        assert row is not None
        idx = 0
        row_count = int(row[idx])
        idx += 1
        distinct_msno = int(row[idx])
        idx += 1
        min_date: str | None = None
        max_date: str | None = None
        if date_col and date_col in cols:
            min_date = _fmt_date(row[idx])
            max_date = _fmt_date(row[idx + 1])
            idx += 2
        null_counts = {col: int(row[idx + offset]) for offset, col in enumerate(cols)}

        inventory[name] = {
            "row_count": row_count,
            "distinct_msno": distinct_msno,
            "file_size_bytes": path.stat().st_size,
            "min_date": min_date,
            "max_date": max_date,
            "null_counts": null_counts,
        }
    return inventory


def _profile_members(con: duckdb.DuckDBPyConnection, bronze_dir: Path) -> dict[str, Any]:
    path = bronze_dir / "members_v3.parquet"
    if not path.exists():
        return {}
    pq = _pq_sql(bronze_dir, "members_v3")
    row = con.execute(
        f"""
        SELECT
            COUNT(*) AS row_count,
            QUANTILE_CONT(bd, 0.01) AS bd_p01,
            QUANTILE_CONT(bd, 0.05) AS bd_p05,
            QUANTILE_CONT(bd, 0.50) AS bd_p50,
            QUANTILE_CONT(bd, 0.95) AS bd_p95,
            QUANTILE_CONT(bd, 0.99) AS bd_p99,
            COUNT(*) FILTER (WHERE bd <= 0) AS bd_le_0_count,
            COUNT(*) FILTER (WHERE bd > 100) AS bd_gt_100_count,
            COUNT(*) FILTER (WHERE bd BETWEEN 13 AND 100) AS bd_valid_13_100_count,
            COUNT(*) FILTER (WHERE gender IS NULL) AS gender_null_count,
            MIN(registration_init_time) AS min_reg_date,
            MAX(registration_init_time) AS max_reg_date,
            COUNT(*) FILTER (WHERE registration_init_time < DATE '2015-01-01') AS pre_2015_reg_count
        FROM read_parquet({pq})
        """
    ).fetchone()
    assert row is not None
    total = int(row[0])
    gender_null_count = int(row[9])

    via_rows = con.execute(
        f"""
        SELECT registered_via, COUNT(*) AS cnt
        FROM read_parquet({pq})
        GROUP BY registered_via
        ORDER BY cnt DESC, registered_via ASC
        """
    ).fetchall()

    return {
        "row_count": total,
        "bd_quantiles": {
            "p01": row[1],
            "p05": row[2],
            "p50": row[3],
            "p95": row[4],
            "p99": row[5],
        },
        "bd_le_0_count": int(row[6]),
        "bd_gt_100_count": int(row[7]),
        "bd_valid_13_100_count": int(row[8]),
        "gender_null_count": gender_null_count,
        "gender_null_rate": (gender_null_count / total) if total else 0.0,
        "min_reg_date": _fmt_date(row[10]),
        "max_reg_date": _fmt_date(row[11]),
        "pre_2015_reg_count": int(row[12]),
        "registered_via_distribution": {str(r[0]): int(r[1]) for r in via_rows},
    }


def _profile_transactions(con: duckdb.DuckDBPyConnection, bronze_dir: Path) -> dict[str, Any]:
    v1_path = bronze_dir / "transactions.parquet"
    v2_path = bronze_dir / "transactions_v2.parquet"
    if not v1_path.exists() and not v2_path.exists():
        return {}

    tx_cols = (
        "msno, payment_method_id, payment_plan_days, plan_list_price, "
        "actual_amount_paid, is_auto_renew, transaction_date, membership_expire_date, is_cancel"
    )
    if v1_path.exists() and v2_path.exists():
        pq1 = _pq_sql(bronze_dir, "transactions")
        pq2 = _pq_sql(bronze_dir, "transactions_v2")
        union_sql = (
            f"SELECT {tx_cols} FROM read_parquet({pq1}) "
            f"UNION ALL SELECT {tx_cols} FROM read_parquet({pq2})"
        )
        shared_sql = (
            f"SELECT COUNT(*) FROM ("
            f"SELECT {tx_cols} FROM read_parquet({pq1}) "
            f"INTERSECT SELECT {tx_cols} FROM read_parquet({pq2})"
            f")"
        )
        shared_exact_rows = int(con.execute(shared_sql).fetchone()[0])
    else:
        only_pq = _sql_quote_str((v1_path if v1_path.exists() else v2_path).as_posix())
        union_sql = f"SELECT {tx_cols} FROM read_parquet({only_pq})"
        shared_exact_rows = 0

    con.execute("DROP TABLE IF EXISTS _tx_dedup")
    raw_union_rows = int(con.execute(f"SELECT COUNT(*) FROM ({union_sql})").fetchone()[0])
    con.execute(f"CREATE TEMP TABLE _tx_dedup AS SELECT DISTINCT * FROM ({union_sql})")

    counts_row = con.execute(
        """
        SELECT
            COUNT(*) AS exact_distinct_rows,
            MIN(transaction_date) AS min_tx_date,
            MAX(transaction_date) AS max_tx_date,
            MIN(membership_expire_date) AS min_expire_date,
            MAX(membership_expire_date) AS max_expire_date,
            COUNT(*) FILTER (
                WHERE transaction_date < DATE '2015-01-01'
                   OR transaction_date > DATE '2017-12-31'
            ) AS tx_date_out_of_range_count,
            COUNT(*) FILTER (
                WHERE membership_expire_date < DATE '2015-01-01'
                   OR membership_expire_date > DATE '2020-01-01'
            ) AS expire_date_out_of_range_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 0 AND payment_plan_days <= 0
            ) AS payment_plan_days_le_0_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 0 AND payment_plan_days > 450
            ) AS payment_plan_days_gt_450_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 0 AND payment_plan_days < 28
            ) AS short_plan_lt_28_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 0 AND actual_amount_paid = 0
            ) AS actual_amount_paid_eq_0_non_cancel_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 0
                  AND actual_amount_paid > 0
                  AND actual_amount_paid < plan_list_price
            ) AS discount_tx_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 0
                  AND membership_expire_date < transaction_date
            ) AS expire_before_tx_non_cancel_count,
            COUNT(*) FILTER (WHERE is_cancel = 1) AS cancel_rows_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 1 AND membership_expire_date > transaction_date
            ) AS cancel_expire_after_tx_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 1 AND membership_expire_date = transaction_date
            ) AS cancel_expire_eq_tx_count,
            COUNT(*) FILTER (
                WHERE is_cancel = 1 AND membership_expire_date < transaction_date
            ) AS cancel_expire_before_tx_count,
            QUANTILE_CONT(
                membership_expire_date - transaction_date, 0.05
            ) FILTER (WHERE is_cancel = 1) AS cancel_delta_p05,
            QUANTILE_CONT(
                membership_expire_date - transaction_date, 0.50
            ) FILTER (WHERE is_cancel = 1) AS cancel_delta_p50,
            QUANTILE_CONT(
                membership_expire_date - transaction_date, 0.95
            ) FILTER (WHERE is_cancel = 1) AS cancel_delta_p95
        FROM _tx_dedup
        """
    ).fetchone()
    assert counts_row is not None

    same_day_pairs = con.execute(
        """
        SELECT COUNT(*) FROM (
            SELECT msno, transaction_date
            FROM _tx_dedup
            WHERE msno IS NOT NULL
              AND transaction_date IS NOT NULL
            GROUP BY msno, transaction_date
            HAVING MAX(CASE WHEN is_cancel = 0 THEN 1 ELSE 0 END) = 1
               AND MAX(CASE WHEN is_cancel = 1 THEN 1 ELSE 0 END) = 1
        )
        """
    ).fetchone()
    assert same_day_pairs is not None

    con.execute("DROP TABLE IF EXISTS _tx_dedup")

    exact_distinct_rows = int(counts_row[0])

    return {
        "raw_union_rows": raw_union_rows,
        "exact_distinct_rows": exact_distinct_rows,
        "exact_duplicates_count": raw_union_rows - exact_distinct_rows,
        "v1_v2_shared_exact_rows": shared_exact_rows,
        "min_tx_date": _fmt_date(counts_row[1]),
        "max_tx_date": _fmt_date(counts_row[2]),
        "min_expire_date": _fmt_date(counts_row[3]),
        "max_expire_date": _fmt_date(counts_row[4]),
        "tx_date_out_of_range_count": int(counts_row[5]),
        "expire_date_out_of_range_count": int(counts_row[6]),
        "payment_plan_days_le_0_count": int(counts_row[7]),
        "payment_plan_days_gt_450_count": int(counts_row[8]),
        "short_plan_lt_28_count": int(counts_row[9]),
        "actual_amount_paid_eq_0_non_cancel_count": int(counts_row[10]),
        "discount_tx_count": int(counts_row[11]),
        "expire_before_tx_non_cancel_count": int(counts_row[12]),
        "cancel_rows_count": int(counts_row[13]),
        "cancel_expire_after_tx_count": int(counts_row[14]),
        "cancel_expire_eq_tx_count": int(counts_row[15]),
        "cancel_expire_before_tx_count": int(counts_row[16]),
        "cancel_expire_delta_days": {
            "p05": counts_row[17],
            "p50": counts_row[18],
            "p95": counts_row[19],
        },
        "same_day_purchase_and_cancel_pairs": int(same_day_pairs[0]),
    }


def _profile_train(con: duckdb.DuckDBPyConnection, bronze_dir: Path) -> dict[str, Any]:
    t1_path = bronze_dir / "train.parquet"
    t2_path = bronze_dir / "train_v2.parquet"
    if not t1_path.exists() and not t2_path.exists():
        return {}

    result: dict[str, Any] = {}
    if t1_path.exists():
        pq1 = _pq_sql(bronze_dir, "train")
        r1 = con.execute(f"SELECT COUNT(*), AVG(is_churn) FROM read_parquet({pq1})").fetchone()
        assert r1 is not None
        result["train_rows"] = int(r1[0])
        result["train_churn_rate"] = float(r1[1]) if r1[1] is not None else 0.0
    if t2_path.exists():
        pq2 = _pq_sql(bronze_dir, "train_v2")
        r2 = con.execute(f"SELECT COUNT(*), AVG(is_churn) FROM read_parquet({pq2})").fetchone()
        assert r2 is not None
        result["train_v2_rows"] = int(r2[0])
        result["train_v2_churn_rate"] = float(r2[1]) if r2[1] is not None else 0.0
    if t1_path.exists() and t2_path.exists():
        pq1 = _pq_sql(bronze_dir, "train")
        pq2 = _pq_sql(bronze_dir, "train_v2")
        overlap = con.execute(
            f"""
            SELECT COUNT(*) FROM (
                SELECT DISTINCT msno FROM read_parquet({pq1})
                INTERSECT
                SELECT DISTINCT msno FROM read_parquet({pq2})
            )
            """
        ).fetchone()
        assert overlap is not None
        result["overlapping_msno_count"] = int(overlap[0])
    return result


def _profile_user_logs(con: duckdb.DuckDBPyConnection, bronze_dir: Path) -> dict[str, Any]:
    logs: dict[str, Any] = {}
    for name in _LOG_TABLES:
        path = bronze_dir / f"{name}.parquet"
        if not path.exists():
            continue
        pq = _sql_quote_str(path.as_posix())
        row = con.execute(
            f"""
            SELECT
                COUNT(*) AS row_count,
                COUNT(DISTINCT msno) AS distinct_msno,
                MIN("date") AS min_date,
                MAX("date") AS max_date,
                COUNT(*) FILTER (WHERE "date" IS NULL) AS null_date_count,
                COUNT(*) FILTER (WHERE total_secs < 0) AS negative_total_secs_count
            FROM read_parquet({pq})
            """
        ).fetchone()
        assert row is not None
        logs[name] = {
            "row_count": int(row[0]),
            "distinct_msno": int(row[1]),
            "file_size_bytes": path.stat().st_size,
            "min_date": _fmt_date(row[2]),
            "max_date": _fmt_date(row[3]),
            "null_date_count": int(row[4]),
            "negative_total_secs_count": int(row[5]),
        }
    return logs


def profile_bronze_dir(
    bronze_dir: Path,
    include_user_logs: bool = True,
    data_root: Path | None = None,
) -> dict[str, Any]:
    resolved_bronze = validate_data_dir(bronze_dir, data_root=data_root)
    root = (data_root or default_data_root()).resolve()
    temp_dir = validate_data_dir(root / "tmp", data_root=data_root)
    temp_dir.mkdir(parents=True, exist_ok=True)

    con = duckdb.connect()
    try:
        con.execute("SET preserve_insertion_order = false")
        con.execute(f"SET temp_directory = {_sql_quote_str(temp_dir.as_posix())}")
        tables = _profile_table_inventory(con, resolved_bronze, list(_CORE_TABLES))
        user_logs = _profile_user_logs(con, resolved_bronze) if include_user_logs else {}
        for name, info in user_logs.items():
            tables[name] = {
                "row_count": info["row_count"],
                "distinct_msno": info["distinct_msno"],
                "file_size_bytes": info["file_size_bytes"],
                "min_date": info["min_date"],
                "max_date": info["max_date"],
                "null_counts": {"date": info["null_date_count"]},
            }
        return {
            "tables": tables,
            "members": _profile_members(con, resolved_bronze),
            "transactions": _profile_transactions(con, resolved_bronze),
            "train": _profile_train(con, resolved_bronze),
            "user_logs": user_logs,
        }
    finally:
        con.close()


def _fmt_bytes_mib(size_bytes: int) -> str:
    return f"{size_bytes / (1024**2):.1f} MiB"


def render_markdown_report(profile: dict[str, Any]) -> str:
    lines: list[str] = [
        "# Phase 1 bronze profiling report",
        "",
        "All statistics are aggregated counts and quantiles. No member identifiers appear here.",
        "",
        "## Table inventory",
        "",
        "| Table | Rows | Distinct msno | Size | Min date | Max date |",
        "| --- | ---: | ---: | ---: | --- | --- |",
    ]

    for name, info in profile.get("tables", {}).items():
        lines.append(
            f"| {name} | {info['row_count']:,} | {info['distinct_msno']:,} | "
            f"{_fmt_bytes_mib(info['file_size_bytes'])} | "
            f"{info['min_date'] or 'n/a'} | {info['max_date'] or 'n/a'} |"
        )

    null_rows = [
        (name, col, cnt)
        for name, info in profile.get("tables", {}).items()
        for col, cnt in info.get("null_counts", {}).items()
        if cnt > 0
    ]
    lines.extend(["", "## Null counts by column", ""])
    if null_rows:
        lines.extend(["| Table | Column | Null rows |", "| --- | --- | ---: |"])
        for name, col, cnt in null_rows:
            lines.append(f"| {name} | `{col}` | {cnt:,} |")
    else:
        lines.append("No null values observed in profiled columns.")

    members = profile.get("members", {})
    if members:
        q = members["bd_quantiles"]
        lines.extend(
            [
                "",
                "## Members quality",
                "",
                f"- Rows: {members['row_count']:,}",
                (
                    f"- Age (`bd`) quantiles (p01 / p05 / p50 / p95 / p99): "
                    f"{q['p01']} / {q['p05']} / {q['p50']} / {q['p95']} / {q['p99']}"
                ),
                f"- `bd <= 0`: {members['bd_le_0_count']:,}",
                f"- `bd > 100`: {members['bd_gt_100_count']:,}",
                f"- `bd` in 13..100: {members['bd_valid_13_100_count']:,}",
                f"- Null `gender`: {members['gender_null_count']:,} ({members['gender_null_rate']:.2%})",
                f"- Registration date range: {members['min_reg_date']} to {members['max_reg_date']}",
                f"- Pre-2015 registrations: {members['pre_2015_reg_count']:,}",
                "",
                "| `registered_via` | Members |",
                "| --- | ---: |",
            ]
        )
        for via, cnt in members["registered_via_distribution"].items():
            lines.append(f"| {via} | {cnt:,} |")

    tx = profile.get("transactions", {})
    if tx:
        cd = tx["cancel_expire_delta_days"]
        lines.extend(
            [
                "",
                "## Transactions overlap and billing anomalies",
                "",
                "Counts below use the deduplicated union of `transactions` and `transactions_v2`.",
                "",
                f"- Raw union rows: {tx['raw_union_rows']:,}",
                f"- Exact distinct rows: {tx['exact_distinct_rows']:,}",
                f"- Exact duplicates removed: {tx['exact_duplicates_count']:,}",
                f"- Shared exact rows (v1 and v2): {tx['v1_v2_shared_exact_rows']:,}",
                f"- `transaction_date` range: {tx['min_tx_date']} to {tx['max_tx_date']}",
                f"- `membership_expire_date` range: {tx['min_expire_date']} to {tx['max_expire_date']}",
                (
                    f"- `transaction_date` outside 2015-01-01..2017-12-31: "
                    f"{tx['tx_date_out_of_range_count']:,}"
                ),
                (
                    f"- `membership_expire_date` outside 2015-01-01..2020-01-01: "
                    f"{tx['expire_date_out_of_range_count']:,}"
                ),
                f"- `payment_plan_days <= 0` (non-cancel): {tx['payment_plan_days_le_0_count']:,}",
                f"- `payment_plan_days > 450` (non-cancel): {tx['payment_plan_days_gt_450_count']:,}",
                (
                    f"- `payment_plan_days < 28` (non-cancel, incl. <= 0): "
                    f"{tx['short_plan_lt_28_count']:,}"
                ),
                (
                    f"- `actual_amount_paid = 0` (non-cancel): "
                    f"{tx['actual_amount_paid_eq_0_non_cancel_count']:,}"
                ),
                f"- Discount rows (`0 < paid < list`, non-cancel): {tx['discount_tx_count']:,}",
                (
                    f"- `expire < transaction_date` (non-cancel): "
                    f"{tx['expire_before_tx_non_cancel_count']:,}"
                ),
                (
                    f"- Same-day purchase and cancel `(msno, transaction_date)` pairs: "
                    f"{tx['same_day_purchase_and_cancel_pairs']:,}"
                ),
                f"- Cancel rows (`is_cancel = 1`): {tx['cancel_rows_count']:,}",
                f"- Cancel with `expire > transaction_date`: {tx['cancel_expire_after_tx_count']:,}",
                f"- Cancel with `expire = transaction_date`: {tx['cancel_expire_eq_tx_count']:,}",
                f"- Cancel with `expire < transaction_date`: {tx['cancel_expire_before_tx_count']:,}",
                (
                    f"- Cancel `expire - transaction_date` days (p05 / p50 / p95): "
                    f"{cd['p05']} / {cd['p50']} / {cd['p95']}"
                ),
            ]
        )

    train = profile.get("train", {})
    if train:
        lines.extend(["", "## Train label overlap", ""])
        if "train_rows" in train:
            lines.append(
                f"- `train`: {train['train_rows']:,} rows, "
                f"churn rate {train['train_churn_rate']:.2%}"
            )
        if "train_v2_rows" in train:
            lines.append(
                f"- `train_v2`: {train['train_v2_rows']:,} rows, "
                f"churn rate {train['train_v2_churn_rate']:.2%}"
            )
        if "overlapping_msno_count" in train:
            lines.append(f"- Overlapping distinct `msno`: {train['overlapping_msno_count']:,}")

    logs = profile.get("user_logs", {})
    if logs:
        lines.extend(
            [
                "",
                "## User logs summary",
                "",
                "| Table | Rows | Distinct msno | Size | Min date | Max date | Null dates | Negative `total_secs` |",
                "| --- | ---: | ---: | ---: | --- | --- | ---: | ---: |",
            ]
        )
        for name, info in logs.items():
            lines.append(
                f"| {name} | {info['row_count']:,} | {info['distinct_msno']:,} | "
                f"{_fmt_bytes_mib(info['file_size_bytes'])} | "
                f"{info['min_date'] or 'n/a'} | {info['max_date'] or 'n/a'} | "
                f"{info['null_date_count']:,} | {info['negative_total_secs_count']:,} |"
            )

    lines.append("")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Profile bronze Parquet tables into Markdown.")
    parser.add_argument(
        "--bronze-dir",
        type=Path,
        default=default_data_root() / "bronze",
        help="Input bronze Parquet directory inside data/ (default: data/bronze).",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=default_data_root() / "profiles" / "phase1_profile.md",
        help="Output Markdown report path inside data/ (default: data/profiles/phase1_profile.md).",
    )
    parser.add_argument(
        "--skip-user-logs",
        action="store_true",
        help="Skip profiling user_logs and user_logs_v2.",
    )
    args = parser.parse_args(argv)

    out_dir = validate_data_dir(args.output.parent)
    out_dir.mkdir(parents=True, exist_ok=True)
    out_path = out_dir / args.output.name

    profile = profile_bronze_dir(args.bronze_dir, include_user_logs=not args.skip_user_logs)
    report = render_markdown_report(profile)
    out_path.write_text(report, encoding="utf-8")
    print(f"Wrote profiling report to {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
