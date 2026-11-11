# RetailQ — Retail Sales & Customer Analytics

End-to-end analysis of two years of transactions from a UK online giftware retailer: data cleaning, SQL modelling and analysis, exploratory analysis in Python, an Excel workbook, and a Tableau Public dashboard.

> Work in progress. This README will be expanded as each stage is completed.

The analysis answers five business questions about sales trends, product and country performance, returns and cancellations, customer segments, and retention. See [docs/business_questions.md](docs/business_questions.md).

## Dataset

[Online Retail II](https://archive.ics.uci.edu/dataset/502/online+retail+ii), UCI Machine Learning Repository. Chen, D. (2012), DOI [10.24432/C5CG6D](https://doi.org/10.24432/C5CG6D). Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

1,067,371 invoice lines from 1 Dec 2009 to 9 Dec 2011. The data is not committed to this repository; the download script fetches it from the source.

## Setup

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
python scripts/download_data.py
python scripts/clean_data.py
scripts/build_database.sh
```

`download_data.py` writes `data/raw/online_retail_ii.csv`, which combines both workbook sheets without cleaning. `clean_data.py` applies the treatments in the [data quality log](docs/data_quality_log.md) and writes `data/processed/transactions_clean.csv`. `build_database.sh` needs a running PostgreSQL server (it uses the standard `PG*` environment variables). It creates a `retailq` database, builds the [star schema](docs/data_model.md) and runs the reconciliation checks.

## Progress

| Stage | Output |
|---|---|
| Data profiling | [`notebooks/01_data_profiling.ipynb`](notebooks/01_data_profiling.ipynb), [`docs/data_quality_log.md`](docs/data_quality_log.md) |
| Data cleaning | [`scripts/clean_data.py`](scripts/clean_data.py) |
| Data model | [`sql/schema/`](sql/schema), [`docs/data_model.md`](docs/data_model.md) |
| SQL analysis | [`sql/analysis/`](sql/analysis): one script per [business question](docs/business_questions.md), run with `psql -d retailq -f <file>` |
