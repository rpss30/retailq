# Business Questions and KPIs

## Scenario

RetailQ is an analytics engagement for a UK-based online retailer of giftware. Many of its customers are wholesalers. Management has two years of transaction data but no consolidated view of how the business is performing. They want to know:

- where revenue comes from,
- how much is lost to cancellations and returns,
- which customers matter most,
- whether customers come back.

The company is fictional; the data is real (see [Dataset](#data-and-assumptions)). Every finding must come from the data, not from this narrative.

## Objectives

1. Give management a consistent, reconciled set of sales and customer KPIs.
2. Answer the five questions below with evidence. Separate what the data shows from what it might mean.
3. Recommend actions only where the evidence supports them, and state the limits of each conclusion.
4. Deliver the results in three forms: SQL analysis, an Excel workbook and a Tableau Public dashboard, all reconciling to the same headline totals.

## The five questions

### 1. How is sales performance changing over time?

**Why it matters:** this is the baseline for every other question. It shows whether the business is growing and how strongly sales depend on the season.

| KPI | Definition |
|---|---|
| Gross sales | Σ sale line values |
| Net sales | Gross sales + returns and cancellations |
| Orders | Distinct sale invoices |
| Average order value (AOV) | Gross sales ÷ orders |
| Units sold | Σ quantity on sale lines |
| Month-over-month growth | (This month − previous month) ÷ previous month, on net sales |
| Year-over-year growth | Dec 2010 – Nov 2011 vs Dec 2009 – Nov 2010, by month and in total |

**Analysis:**
- Monthly and quarterly trends.
- Year-over-year comparison of the two complete 12-month periods.
- Seasonal peak, plus day-of-week and hour-of-day patterns.
- Whether growth comes from more orders or bigger orders.

**Caveat:** December 2011 has only 9 days. It is excluded from trend and growth comparisons.

### 2. Which products and countries contribute most to sales?

**Why it matters:** shows where revenue is concentrated and how dependent the business is on a few products or markets.

| KPI | Definition |
|---|---|
| Net sales by product / country | Σ line value, grouped |
| Units sold by product | Σ quantity on sale lines |
| Order reach | Distinct orders containing the product |
| Revenue concentration | Share of net sales from the top 20% of products (Pareto) |
| International share | Non-UK net sales ÷ total net sales |
| AOV by country | Gross sales ÷ orders, per country |

**Analysis:**
- Top and bottom products by net sales, with gross and returns shown alongside.
- Pareto curve of product revenue.
- UK vs international split, and the leading export markets.
- How the product mix changes between the peak season and the rest of the year.

**Caveat:** the data has no product categories. Any category grouping would be derived from product descriptions and labelled as such. Rankings use net sales, so that large order-and-reversal pairs cancel out.

### 3. How do cancellations and returns affect performance?

**Why it matters:** returns and cancellations reduce revenue directly, and patterns by product or customer can point to fixable problems.

| KPI | Definition |
|---|---|
| Returns and cancellations value | Σ line value on cancellation lines (negative) |
| Return and cancellation rate | −Returns and cancellations ÷ gross sales |
| Cancelled orders | Distinct cancellation invoices |
| Rate by product / country / month | The same rate within each group, for groups above a minimum volume |
| Customers with a cancellation | Share of identified customers with at least one cancellation line |

**Analysis:**
- Overall impact on net sales.
- Trend over time.
- Products and countries with unusually high rates.
- How much of the cancelled value comes from a small number of very large reversals.

**Caveats:**
- A `C` invoice can be an order cancelled before dispatch or a return after delivery. The data does not say which, so these are always reported as **returns and cancellations**.
- Cancellations are not linked to the original sale invoice, so a rate can't be traced to individual orders.
- Some cancellations in early months may relate to sales made before December 2009.

### 4. Which customer segments are most valuable?

**Why it matters:** shows which customers to protect, which to develop, and which are drifting away.

| KPI | Definition |
|---|---|
| Recency | Days from the customer's last order to the snapshot date, 2011-12-10 (the day after the data ends) |
| Frequency | Distinct sale invoices |
| Monetary | Net sales |
| RFM scores | Quintiles (1–5) of recency, frequency and monetary |
| Segment | Named groups built from the R and F scores, e.g. Champions, Loyal, At Risk, Hibernating. Rules are documented with the analysis. |
| Customer concentration | Share of net sales from the top 10% and top 20% of customers |

**Analysis:**
- RFM scores and segments.
- Segment size and revenue share.
- Revenue concentration curve.
- Primary country by segment.

**Caveats:**
- Covers identified customers only. These account for 86.9% of gross sales, and every customer view states this.
- Many customers are wholesalers, so monetary values are highly skewed. Medians and percentiles are used rather than means.

### 5. How effectively does the business retain customers?

**Why it matters:** retaining customers is usually cheaper than acquiring new ones. This question measures whether customers come back and how quickly they stop.

| KPI | Definition |
|---|---|
| Repeat purchase rate | Customers with 2 or more orders ÷ customers with at least 1 order |
| New vs returning customers | Per month: customers whose first order is that month, vs customers who ordered before |
| Cohort retention | For customers whose first order is in month *m*: share who order again in month *m + n* |
| Time to second order | Days between a customer's first and second orders |

**Analysis:**
- Repeat purchase rate.
- Monthly new vs returning customers and their share of revenue.
- Cohort retention heatmap.
- Distribution of time to second order.

**Caveats:**
- First purchase means first *observed* purchase. Customers active before December 2009 will appear "new" in the first months, so early cohorts overstate acquisition.
- Late cohorts have had little time to return, so their retention is not comparable with early cohorts.
- Identified customers only.

## Data and assumptions

- **Dataset:** UCI Online Retail II, CC BY 4.0. Transactions from 1 Dec 2009 to 9 Dec 2011. Cleaning is documented in [data_quality_log.md](data_quality_log.md), and the model and metric definitions in [data_model.md](data_model.md).
- **Currency:** values are in GBP as recorded. No inflation or currency adjustment.
- **Out of scope:** profit and margin (no cost data), inventory and stock-outs (no inventory data), customer demographics and marketing attribution.
- **Data is observational:** findings describe associations, not causes. Recommendations are framed as things to test or investigate, not as proven effects.

## How each question is delivered

| Question | SQL analysis | Excel | Tableau |
|---|---|---|---|
| 1. Sales over time | Monthly KPIs, growth, seasonality | Monthly KPI sheet and period comparison | Executive overview |
| 2. Products and countries | Rankings, Pareto, country split | Country PivotTable | Product and country page |
| 3. Returns and cancellations | Rates by month, product, country | Return-rate summary | Overview and product pages |
| 4. Customer segments | RFM scores and segments | — | Customer page |
| 5. Retention | Repeat rate, cohorts | — | Customer page |

The SQL analysis scripts will live in `sql/analysis/`, one file per question.
