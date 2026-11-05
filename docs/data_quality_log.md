# Data Quality Log

Issues found while profiling the raw Online Retail II data (`notebooks/01_data_profiling.ipynb`), with the treatment chosen for each. All counts refer to the raw combined file of **1,067,371 rows** unless stated otherwise.

Status: **proposed**. Treatments will be applied in the cleaning stage, which updates this log with the final row counts.

Guiding rule: every exclusion is implemented as a flag, so no row disappears without a traceable reason.

| ID | Issue | Evidence | Treatment | Rationale |
|---|---|---|---|---|
| DQ-01 | The two workbook sheets overlap | Both sheets contain 1–9 Dec 2010; the 22,523 rows are identical in each, just in a different order | Keep only the 2010-2011 sheet's copy | It's an export artefact. Left in, it doubles early-December 2010 sales and distorts year-over-year comparison. |
| DQ-02 | Exact duplicate lines | 11,812 lines (1.13%) match another line on every field, after DQ-01 | Remove, keep first | Same invoice, product, quantity, price and timestamp to the minute. A customer adding more of an item would normally be one line with a larger quantity. **Judgement call.** |
| DQ-03 | Cancellations | 19,494 lines on `C`-prefixed invoices (8,292 invoices); 19,493 have negative quantities | Keep; flag `transaction_type = cancellation` | Real returns and cancellations. They feed the returns metrics and net revenue. |
| DQ-04 | Bad-debt adjustments | 6 lines on `A`-prefixed invoices, stock code `B`, no customer | Exclude from all sales metrics | Accounting write-offs, not sales. |
| DQ-05 | Stock write-offs | 3,457 lines with negative quantity on normal invoices; all have price 0 and no customer; descriptions like *damaged*, *missing*, *thrown away* | Exclude from sales and returns | Inventory movements, not customer activity. Zero value, so revenue is unaffected. |
| DQ-06 | Zero and negative prices | 6,202 lines at price 0 (2,745 with positive quantity, 71 of those with a customer); 5 negative prices, all DQ-04 | Exclude zero-price lines from revenue and product rankings | They contribute no value. The few customer-linked ones look like free samples. |
| DQ-07 | Non-product stock codes | Postage (`POST`, `DOT`, `C2`), fees (`BANK CHARGES`, `AMAZONFEE`, `CRUK`), manual and accounting lines (`M`, `m`, `D`, `S`, `ADJUST`, `ADJUST2`, `B`), test lines (`TEST001`, `TEST002`), gift vouchers (`gift_0001_*`) | Explicit code list → `is_product = false`; exclude from product revenue | Not merchandise. Some carry very large single values (e.g. £38,970 manual line, £17,836 Amazon fee). Codes like `DCGS*`, `SP1002` and `PADS` look non-standard but are real products, so they are **kept**. |
| DQ-08 | Several descriptions per stock code | 1,232 of 4,950 described codes have more than one description, including warehouse notes written into the field | Canonical description = most frequent description on the code's priced sale lines; trim and collapse whitespace | Gives one stable product name for rankings and dashboards. |
| DQ-09 | Missing descriptions | 4,382 lines, all at price 0 | No action beyond DQ-06 | Already excluded as zero-value lines. |
| DQ-10 | Missing customer ID | 243,007 lines (22.8%); 15.4% of positive sale value | Keep for revenue, order and product metrics; exclude from customer metrics; never impute | Customer metrics can't be computed without an identity. Every customer view will state this coverage. |
| DQ-11 | Non-standard country labels | `EIRE`, `RSA`; plus `Unspecified`, `European Community`, `West Indies`, `Channel Islands` | Map `EIRE` → Ireland, `RSA` → South Africa; keep the others as they are | Readability and map compatibility, without forcing ambiguous regions into a single country. |
| DQ-12 | Customers recorded in several countries | 13 customers | Country is an attribute of the transaction; for customer views, use the customer's most frequent country | Keeps each customer in one segment. |
| DQ-13 | Partial final month | Data ends 2011-12-09 12:50 | Flag Dec 2011 as partial; exclude from monthly trend and growth comparisons | Otherwise it looks like a collapse in sales. |
| DQ-14 | Very large order–reversal pairs | e.g. 80,995 units sold and cancelled 12 minutes later (customer 16446); 74,215 units (customer 12346) | Rank products and customers on net revenue | The pairs cancel out when netted; gross-only rankings would be distorted. |

## Coverage notes

- Period: 2009-12-01 to 2011-12-09. 24 complete months, so two full seasonal cycles.
- Geography: 91.9% of lines are from the United Kingdom, so geographic analysis is mainly UK vs. international plus the leading export markets.
- No product categories, costs, or customer attributes beyond country. Margin and demographic analysis are out of scope.
