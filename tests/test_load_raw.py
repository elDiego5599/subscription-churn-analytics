from __future__ import annotations

from pathlib import Path

import duckdb
import pytest

from scripts.load_raw import TABLE_SPECS, load_all_tables, load_csv_to_parquet


def test_transactions_shuffled_columns_and_invalid_dates(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    csv_path = data_root / "raw" / "transactions.csv"
    parquet_path = data_root / "bronze" / "transactions.parquet"
    csv_path.parent.mkdir(parents=True)
    csv_path.write_text(
        "is_cancel,membership_expire_date,transaction_date,is_auto_renew,"
        "actual_amount_paid,plan_list_price,payment_plan_days,payment_method_id,msno\n"
        "0,20170317,20170215,1,149,149,30,41,user_a\n"
        "0,0,20170215,1,149,149,30,41,user_b\n"
        "0,20170317,99999999,1,149,149,30,41,user_c\n"
        "1,,20170220,0,0,149,30,41,user_d\n"
        "0,20170317,2017021,1,149,149,30,41,user_e\n"
    )

    con = duckdb.connect()
    try:
        result = load_csv_to_parquet(
            con, csv_path, parquet_path, "transactions", data_root=data_root
        )
        assert result.table_name == "transactions"
        assert result.rows_loaded == 5
        assert result.output_bytes > 0
        assert result.invalid_date_counts == {
            "transaction_date": 2,
            "membership_expire_date": 2,
        }

        schema = con.execute(
            f"DESCRIBE SELECT * FROM read_parquet('{parquet_path.as_posix()}')"
        ).fetchall()
        expected_names = [name for name, _dtype in TABLE_SPECS["transactions"].columns]
        expected_types = [dtype for _name, dtype in TABLE_SPECS["transactions"].columns]
        assert [row[0] for row in schema] == expected_names
        assert [row[1] for row in schema] == expected_types

        rows = con.execute(
            f"SELECT msno, transaction_date, membership_expire_date "
            f"FROM read_parquet('{parquet_path.as_posix()}') ORDER BY msno"
        ).fetchall()
        assert rows[0][1].isoformat() == "2017-02-15"
        assert rows[0][2].isoformat() == "2017-03-17"
        assert rows[1][2] is None
        assert rows[2][1] is None
        assert rows[3][2] is None
        assert rows[4][1] is None
    finally:
        con.close()


def test_transactions_v2_reordered_matches_v1_schema(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    bronze_dir = data_root / "bronze"
    raw_dir.mkdir(parents=True)

    (raw_dir / "transactions.csv").write_text(
        "msno,payment_method_id,payment_plan_days,plan_list_price,actual_amount_paid,"
        "is_auto_renew,transaction_date,membership_expire_date,is_cancel\n"
        "u1,41,30,149,149,1,20170201,20170303,0\n"
    )
    (raw_dir / "transactions_v2.csv").write_text(
        "msno,membership_expire_date,transaction_date,is_cancel,is_auto_renew,"
        "actual_amount_paid,plan_list_price,payment_plan_days,payment_method_id\n"
        "u2,20170403,20170301,0,1,149,149,30,41\n"
    )

    results = load_all_tables(
        raw_dir,
        bronze_dir,
        tables=["transactions", "transactions_v2"],
        data_root=data_root,
    )
    assert len(results) == 2

    con = duckdb.connect()
    try:
        s1 = con.execute(
            f"DESCRIBE SELECT * FROM read_parquet('{(bronze_dir / 'transactions.parquet').as_posix()}')"
        ).fetchall()
        s2 = con.execute(
            f"DESCRIBE SELECT * FROM read_parquet('{(bronze_dir / 'transactions_v2.parquet').as_posix()}')"
        ).fetchall()
        assert [(r[0], r[1]) for r in s1] == [(r[0], r[1]) for r in s2]
    finally:
        con.close()


def test_missing_required_column_raises(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    csv_path = data_root / "raw" / "transactions.csv"
    parquet_path = data_root / "bronze" / "transactions.parquet"
    csv_path.parent.mkdir(parents=True)
    csv_path.write_text("msno,payment_method_id,transaction_date\nu1,41,20170201\n")

    con = duckdb.connect()
    try:
        with pytest.raises(ValueError, match="missing required columns"):
            load_csv_to_parquet(con, csv_path, parquet_path, "transactions", data_root=data_root)
    finally:
        con.close()


def test_members_train_and_user_logs_load_with_expected_dtypes(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    bronze_dir = data_root / "bronze"
    raw_dir.mkdir(parents=True)

    (raw_dir / "members_v3.csv").write_text(
        "msno,city,bd,gender,registered_via,registration_init_time\n"
        "u1,1,28,female,7,20150110\n"
        "u2,13,0,,9,20160229\n"
    )
    (raw_dir / "train.csv").write_text("msno,is_churn\nu1,0\nu2,1\n")
    (raw_dir / "user_logs.csv").write_text(
        "msno,date,num_25,num_50,num_75,num_985,num_100,num_unq,total_secs\n"
        "u1,20170201,1,2,3,4,5,6,123.45\n"
    )

    results = load_all_tables(
        raw_dir,
        bronze_dir,
        tables=["members_v3", "train", "user_logs"],
        data_root=data_root,
    )
    assert [r.table_name for r in results] == ["members_v3", "train", "user_logs"]

    con = duckdb.connect()
    try:
        for table in ("members_v3", "train", "user_logs"):
            pq = bronze_dir / f"{table}.parquet"
            schema = con.execute(
                f"DESCRIBE SELECT * FROM read_parquet('{pq.as_posix()}')"
            ).fetchall()
            assert [(r[0], r[1]) for r in schema] == list(TABLE_SPECS[table].columns)
    finally:
        con.close()


def test_target_path_outside_data_rejected(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    csv_path = data_root / "raw" / "train.csv"
    csv_path.parent.mkdir(parents=True)
    csv_path.write_text("msno,is_churn\nu1,0\n")

    con = duckdb.connect()
    try:
        with pytest.raises(ValueError):
            load_csv_to_parquet(
                con, csv_path, tmp_path / "outside.parquet", "train", data_root=data_root
            )
    finally:
        con.close()
