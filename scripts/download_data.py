"""Download the UCI Online Retail II dataset and save it as a single raw CSV.

Source: https://archive.ics.uci.edu/dataset/502/online+retail+ii
Licence: CC BY 4.0 (Chen, D. 2012. DOI 10.24432/C5CG6D)

The workbook has one sheet per trading year. Both sheets are combined
without any cleaning; a `source_sheet` column records where each row came from.
"""

import urllib.request
import zipfile
from pathlib import Path

import pandas as pd

URL = "https://archive.ics.uci.edu/static/public/502/online+retail+ii.zip"
RAW_DIR = Path(__file__).resolve().parent.parent / "data" / "raw"
ZIP_PATH = RAW_DIR / "online_retail_ii.zip"
XLSX_NAME = "online_retail_II.xlsx"
CSV_PATH = RAW_DIR / "online_retail_ii.csv"

# identifiers are kept as text so codes like "85123A" or "C489449" survive intact
TEXT_COLUMNS = {"Invoice": str, "StockCode": str, "Customer ID": str}


def download() -> None:
    if ZIP_PATH.exists():
        print(f"using existing {ZIP_PATH.name}")
        return
    print(f"downloading {URL}")
    urllib.request.urlretrieve(URL, ZIP_PATH)


def extract() -> Path:
    with zipfile.ZipFile(ZIP_PATH) as zf:
        zf.extract(XLSX_NAME, RAW_DIR)
    return RAW_DIR / XLSX_NAME


def combine_sheets(xlsx_path: Path) -> pd.DataFrame:
    print("reading workbook (this takes a minute or two)")
    sheets = pd.read_excel(xlsx_path, sheet_name=None, dtype=TEXT_COLUMNS)
    frames = [df.assign(source_sheet=name) for name, df in sheets.items()]
    return pd.concat(frames, ignore_index=True)


def main() -> None:
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    download()
    df = combine_sheets(extract())
    df.to_csv(CSV_PATH, index=False)
    print(f"wrote {len(df):,} rows to {CSV_PATH.relative_to(RAW_DIR.parent.parent)}")
    print(df.groupby("source_sheet").size().to_string())


if __name__ == "__main__":
    main()
