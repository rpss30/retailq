# Data Quality Log

Issues found while profiling the raw Online Retail II data (`notebooks/01_data_profiling.ipynb`), with the treatment chosen for each. The treatments are applied by `scripts/clean_data.py`.

Status: **applied**.

**Row counts:**
- Raw combined file: 1,067,371 rows.
- Clean file (`data/processed/transactions_clean.csv`): **1,033,036 rows**, after removing 22,523 sheet-overlap rows and 11,812 exact duplicates.

"Evidence" counts are from the raw file. "In clean file" counts are after the two removals.

Guiding rule: only true duplicates are removed. Every other issue becomes a flag, so excluded rows stay in the clean file and remain traceable.

| ID | Issue | Evidence (raw) | Treatment | In clean file | Rationale |
|---|---|---|---|---|---|
| DQ-01 | The two workbook sheets overlap | Both sheets contain 1–9 Dec 2010; the 22,523 rows are identical in each, just in a different order | Keep only the 2010-2011 sheet's copy | 22,523 rows removed | It's an export artefact. Left in, it doubles early-December 2010 sales and distorts year-over-year comparison. |
| DQ-02 | Exact duplicate lines | 11,812 lines (1.13%) match another line on every field, after DQ-01 | Remove, keep first | 11,812 rows removed | Same invoice, product, quantity, price and timestamp to the minute. A customer adding more of an item would normally be one line with a larger quantity. **Judgement call.** |
| DQ-03 | Cancellations | 19,494 lines on `C`-prefixed invoices (8,292 invoices); 19,493 have negative quantities | `transaction_type = cancellation`; product, priced, negative-quantity lines get `include_in_returns` | 19,104 cancellation lines; 17,915 in returns | Real returns and cancellations. They feed the returns metrics and net revenue. |
| DQ-04 | Bad-debt adjustments | 6 lines on `A`-prefixed invoices, stock code `B`, no customer | `transaction_type = adjustment`; never included | 6 lines | Accounting write-offs, not sales. |
| DQ-05 | Stock write-offs | 3,457 lines with negative quantity on normal invoices; all have price 0 and no customer; descriptions like *damaged*, *missing*, *thrown away* | `transaction_type = stock_writeoff`; never included | 3,393 lines | Inventory movements, not customer activity. Zero value, so revenue is unaffected. |
| DQ-06 | Zero and negative prices | 6,202 lines at price 0 (2,745 with positive quantity, 71 of those with a customer); 5 negative prices, all DQ-04 | `is_priced = false`; excluded from sales and returns | 6,019 lines (6,014 zero, 5 negative) | They contribute no value. The few customer-linked ones look like free samples. |
| DQ-07 | Non-product stock codes | Postage (`POST`, `DOT`, `C2`, `C3`), fees (`BANK CHARGES`, `AMAZONFEE`, `CRUK`), manual and accounting lines (`M`/`m`, `D`, `S`, `ADJUST`, `ADJUST2`, `B`), test lines (`TEST001`, `TEST002`), gift vouchers (`GIFT`, `gift_0001_*`). Codes are matched after DQ-15 upper-casing | Explicit code list → `is_product = false`; excluded from sales and returns | 5,801 lines | Not merchandise. Some carry very large single values (e.g. £38,970 manual line, £17,836 Amazon fee). Codes like `DCGS*`, `SP1002` and `PADS` look non-standard but are real products, so they are **kept**. |
| DQ-08 | Several descriptions per stock code | 1,232 of 4,950 described codes have more than one description, including warehouse notes written into the field | `product_description` = most frequent cleaned description on the code's priced sale lines; ties broken alphabetically; raw text kept as `description_raw` | 1 description per code | Gives one stable product name for rankings and dashboards. |
| DQ-09 | Missing descriptions | 4,382 lines, all at price 0 | No action beyond DQ-06 | 351 codes have no description anywhere; all 357 of their lines are unpriced, so none are included | Already excluded as zero-value lines. |
| DQ-10 | Missing customer ID | 243,007 lines (22.8%); 15.4% of positive sale value | `has_customer` flag; never imputed | 235,151 lines; 86.9% of gross sales has a customer ID | Kept for revenue, order and product metrics. Customer metrics can't be computed without an identity, and every customer view will state this coverage. |
| DQ-11 | Non-standard country labels | `EIRE`, `RSA`, `USA`, `Korea`; plus `Unspecified`, `European Community`, `West Indies`, `Channel Islands` | Map `EIRE` → Ireland, `RSA` → South Africa, `USA` → United States, `Korea` → South Korea; keep the others as they are | 18,434 lines relabelled | Readability and map compatibility, without forcing ambiguous regions into a single country. |
| DQ-12 | Customers recorded in several countries | 13 customers | Country stays on the transaction; the customer dimension will use each customer's most frequent country | Applied in the SQL model stage | Keeps each customer in one segment. |
| DQ-13 | Partial final month | Data ends 2011-12-09 12:50 | `is_partial_month` flag; exclude from monthly trend and growth comparisons | 25,247 lines | Otherwise it looks like a collapse in sales. |
| DQ-14 | Very large order–reversal pairs | e.g. 80,995 units sold and cancelled 12 minutes later (customer 16446); 74,215 units (customer 12346) | Both lines are kept; rank products and customers on net revenue | Pairs remain and net to zero | The pairs cancel out when netted; gross-only rankings would be distorted. |
| DQ-15 | Stock codes that differ only by letter case | 170 product codes have a lower-case twin (e.g. `15056bl` / `15056BL`, both *EDWARDIAN PARASOL BLACK*); 3,345 lines use the lower-case form. Found while building the star schema. | Upper-case every stock code after duplicate removal; canonical descriptions (DQ-08) are then chosen across both spellings | 3,345 lines recoded; 4,910 → 4,740 product codes in sales and returns; totals unchanged | Same products, with the variant suffix keyed inconsistently; 9 pairs differ only in wording (*S/4* vs *4*). Left split, each product's sales would be divided across two rows. Power BI also matches text without regard to case. Uppercasing creates no new duplicate lines. |

## Clean file columns

| Column | Description |
|---|---|
| `invoice`, `quantity`, `invoice_date`, `unit_price`, `customer_id` | Raw values, renamed |
| `stock_code` | Raw stock code in upper case (DQ-15) |
| `description_raw` | Description exactly as recorded |
| `product_description` | Canonical description for the stock code (DQ-08) |
| `country` | Standardised country label (DQ-11) |
| `line_value` | `quantity × unit_price`, rounded to pence; negative for cancellations |
| `transaction_type` | `sale`, `cancellation`, `adjustment` or `stock_writeoff` |
| `is_product`, `is_priced`, `has_customer`, `is_partial_month` | Issue flags |
| `include_in_sales` | Sale lines for real, priced products: the basis for every sales metric |
| `include_in_returns` | Cancellation lines for real, priced products: the basis for returns metrics |

## Headline totals (for reconciliation in SQL, Excel and Power BI)

| Measure | Definition | Value |
|---|---|---|
| Gross sales | Σ `line_value` where `include_in_sales` | £19,643,861.62 |
| Returns | Σ `line_value` where `include_in_returns` | −£716,462.57 |
| Net sales | Gross sales + returns | £18,927,399.05 |
| Sales lines | Count where `include_in_sales` | 1,003,357 |

These totals include the partial month of December 2011.

An independent recomputation from the raw file, using separate filtering code, gives £19,643,861.64. The 2p difference comes from rounding each line value to pence.

## Coverage notes

- Period: 2009-12-01 to 2011-12-09. 24 complete months, so two full seasonal cycles.
- Geography: 91.9% of raw lines are from the United Kingdom, so geographic analysis is mainly UK vs. international plus the leading export markets.
- No product categories, costs, or customer attributes beyond country. Margin and demographic analysis are out of scope.
