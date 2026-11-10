"""Clean the raw Online Retail II data and write an analysis-ready transactions file.

Applies the treatments in docs/data_quality_log.md. Only true duplicates are
removed (DQ-01, DQ-02); every other issue becomes a flag, so excluded rows stay
traceable. Downstream metrics filter on `include_in_sales` and `include_in_returns`.

Input:  data/raw/online_retail_ii.csv        (from scripts/download_data.py)
Output: data/processed/transactions_clean.csv
"""

from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
RAW_CSV = ROOT / "data" / "raw" / "online_retail_ii.csv"
OUT_CSV = ROOT / "data" / "processed" / "transactions_clean.csv"

# DQ-01: both sheets contain 1-9 Dec 2010; the 2010-2011 sheet's copy is kept
OVERLAP_SHEET = "Year 2009-2010"
OVERLAP_START = pd.Timestamp("2010-12-01")

# DQ-07: service, fee, manual, accounting, test and voucher codes (upper case, see DQ-15)
NON_PRODUCT_CODES = {
    "POST", "DOT", "C2", "C3",                      # postage and carriage
    "BANK CHARGES", "AMAZONFEE", "CRUK",            # fees and commission
    "M", "D", "S", "ADJUST", "ADJUST2", "B",        # manual, discount, samples, adjustments
    "TEST001", "TEST002",                           # test lines
    "GIFT",                                         # gift voucher
}
NON_PRODUCT_PREFIXES = ("GIFT_",)                   # gift vouchers, e.g. gift_0001_20

# DQ-11: labels that are ambiguous or unreadable on maps
COUNTRY_MAP = {
    "EIRE": "Ireland",
    "RSA": "South Africa",
    "USA": "United States",
    "Korea": "South Korea",
}

# DQ-13: data ends on 2011-12-09
PARTIAL_MONTH_START = pd.Timestamp("2011-12-01")

RAW_COLUMNS = {
    "Invoice": "invoice",
    "StockCode": "stock_code",
    "Description": "description_raw",
    "Quantity": "quantity",
    "InvoiceDate": "invoice_date",
    "Price": "unit_price",
    "Customer ID": "customer_id",
    "Country": "country",
}


def load_raw() -> pd.DataFrame:
    return pd.read_csv(
        RAW_CSV,
        dtype={"Invoice": str, "StockCode": str, "Customer ID": str},
        parse_dates=["InvoiceDate"],
    )


def remove_duplicates(df: pd.DataFrame, log: dict) -> pd.DataFrame:
    overlap = (df["source_sheet"] == OVERLAP_SHEET) & (df["InvoiceDate"] >= OVERLAP_START)
    df = df[~overlap]
    log["DQ-01 sheet overlap removed"] = int(overlap.sum())

    dupes = df.duplicated(subset=list(RAW_COLUMNS), keep="first")
    df = df[~dupes]
    log["DQ-02 exact duplicates removed"] = int(dupes.sum())
    return df.drop(columns="source_sheet").rename(columns=RAW_COLUMNS).reset_index(drop=True)


def classify_transactions(df: pd.DataFrame) -> pd.Series:
    """DQ-03, DQ-04, DQ-05: sale, cancellation, bad-debt adjustment or stock write-off."""
    kind = pd.Series("sale", index=df.index)
    kind[df["invoice"].str.startswith("C")] = "cancellation"
    kind[df["invoice"].str.startswith("A")] = "adjustment"
    kind[(kind == "sale") & (df["quantity"] < 0)] = "stock_writeoff"
    return kind


def clean_text(s: pd.Series) -> pd.Series:
    return s.str.strip().str.replace(r"\s+", " ", regex=True)


def canonical_descriptions(df: pd.DataFrame) -> pd.Series:
    """DQ-08: most frequent description on each code's priced sale lines.

    Codes that never appear on a priced sale fall back to their most frequent
    description on any line. Ties are broken alphabetically so output is stable.
    """
    described = df.dropna(subset=["description"])
    priced_sales = described[(described["transaction_type"] == "sale") & (described["unit_price"] > 0)]

    def most_frequent(frame: pd.DataFrame) -> pd.Series:
        counts = frame.groupby(["stock_code", "description"]).size().rename("n").reset_index()
        counts = counts.sort_values(["stock_code", "n", "description"], ascending=[True, False, True])
        return counts.drop_duplicates("stock_code").set_index("stock_code")["description"]

    primary = most_frequent(priced_sales)
    fallback = most_frequent(described)
    return primary.combine_first(fallback)


def add_flags(df: pd.DataFrame) -> pd.DataFrame:
    # DQ-15: variant suffixes are sometimes keyed in lower case (15056bl vs 15056BL)
    df["stock_code"] = df["stock_code"].str.upper()
    df["transaction_type"] = classify_transactions(df)
    df["is_product"] = ~(
        df["stock_code"].isin(NON_PRODUCT_CODES)
        | df["stock_code"].str.startswith(NON_PRODUCT_PREFIXES)
    )
    df["is_priced"] = df["unit_price"] > 0                       # DQ-06
    df["has_customer"] = df["customer_id"].notna()               # DQ-10
    df["is_partial_month"] = df["invoice_date"] >= PARTIAL_MONTH_START

    df["description"] = clean_text(df["description_raw"])
    df["product_description"] = df["stock_code"].map(canonical_descriptions(df))
    df["country"] = df["country"].replace(COUNTRY_MAP)
    df["line_value"] = (df["quantity"] * df["unit_price"]).round(2)

    valid_line = df["is_product"] & df["is_priced"]
    df["include_in_sales"] = valid_line & (df["transaction_type"] == "sale")
    df["include_in_returns"] = valid_line & (df["transaction_type"] == "cancellation") & (df["quantity"] < 0)
    return df.drop(columns="description")


def validate(raw_rows: int, df: pd.DataFrame, log: dict) -> None:
    removed = log["DQ-01 sheet overlap removed"] + log["DQ-02 exact duplicates removed"]
    assert raw_rows - removed == len(df), "row counts do not reconcile"
    assert not df.duplicated().any(), "duplicates remain"
    assert (df.loc[df["include_in_sales"], "quantity"] > 0).all(), "sales line with non-positive quantity"
    assert (df.loc[df["include_in_sales"], "unit_price"] > 0).all(), "sales line with non-positive price"
    assert (df.loc[df["include_in_returns"], "line_value"] < 0).all(), "returns line with non-negative value"
    assert not (df["include_in_sales"] & df["include_in_returns"]).any(), "line counted as both sale and return"
    included = df["include_in_sales"] | df["include_in_returns"]
    assert df.loc[included, "product_description"].notna().all(), "included line without a description"
    assert df.groupby("invoice")["customer_id"].nunique().max() <= 1, "invoice linked to several customers"
    assert not df["stock_code"].str.contains("[a-z]").any(), "stock code with lower-case letters"


def summarise(df: pd.DataFrame, log: dict) -> None:
    print("removed rows")
    for name, n in log.items():
        print(f"  {name}: {n:,}")
    print(f"\nclean rows: {len(df):,}")
    print("\ntransaction types")
    print(df["transaction_type"].value_counts().to_string())

    sales, returns = df[df["include_in_sales"]], df[df["include_in_returns"]]
    print("\nflags")
    print(f"  non-product lines: {(~df['is_product']).sum():,}")
    print(f"  unpriced lines: {(~df['is_priced']).sum():,}")
    print(f"  lines without customer: {(~df['has_customer']).sum():,}")
    print(f"  include_in_sales lines: {len(sales):,}")
    print(f"  include_in_returns lines: {len(returns):,}")

    gross, returned = sales["line_value"].sum(), returns["line_value"].sum()
    print("\nheadline values (GBP)")
    print(f"  gross sales: {gross:,.2f}")
    print(f"  returns: {returned:,.2f}")
    print(f"  net sales: {gross + returned:,.2f}")
    print(f"  gross sales with a customer ID: {sales.loc[sales['has_customer'], 'line_value'].sum() / gross:.1%}")


def main() -> None:
    raw = load_raw()
    log: dict = {}
    df = add_flags(remove_duplicates(raw, log))
    validate(len(raw), df, log)

    OUT_CSV.parent.mkdir(parents=True, exist_ok=True)
    df.to_csv(OUT_CSV, index=False)
    summarise(df, log)
    print(f"\nwrote {OUT_CSV.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
