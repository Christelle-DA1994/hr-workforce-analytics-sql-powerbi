# Executive HR & Workforce Analytics Pipeline (SQL Server & Power BI)

An end-to-end workforce analytics portfolio project transforming raw, messy HR data into an audited, executive-ready Power BI dashboard using a four-layer T-SQL pipeline.

## Project Highlights
- **Data Governance & Non-Destructive Cleaning:** Raw source data remains read-only while anomalies are isolated or flagged via `data_quality_flag` rather than hard-deleted.
- **Reconciled Workforce Scope:** **2,845** total employees in scope (**2,458** active headcount; **387** terminated), with explicit separation between Active-only and Total Population metrics.
- **Executive Insights Covered:** Departmental attrition risk, L&D conversion gaps (`Completed`/`Passed` vs `Incomplete`/`Failed`), training cost efficiency, engagement & work-life balance disconnects, and age/tenure demographics (as of Aug 2023).
- **Executive Brief:** Download the summary report here — [`HR_Analytics_Executive_Brief.pdf`](HR_Analytics_Executive_Brief.pdf).

---

## Dashboard Overview

<p align="center">
  <img src="Screenshot_dashboard_overview.png" alt="Executive HR & Workforce Analytics Dashboard Overview" width="95%">
</p>

> *Note: `BusinessUnit` codes are anonymised in the source data (no official mapping dictionary). Average tenure is calculated for active employees as of Aug 2023.*

### Key Headline Metrics
| Metric | Value | Scope |
| :--- | :---: | :--- |
| Total Employees | **2,845** | Active + Terminated |
| Active Headcount | **2,458** | Active Only |
| Terminated Headcount | **387** | Terminated Only |
| Average Age | **49** | Active Only |
| Full-Time Share | **34.2%** | Active Only |
| Average Tenure (Years) | **2.6** | Active Only (as of Aug 2023) |
| Female : Male Ratio | **1.2** | Active Only |
| Total Training Cost | **$1.6M** | All Employees in Scope |
| Avg Satisfaction / Work-Life Balance | **3.0 / 3.0** | Active Only |

---

## Pipeline Architecture (T-SQL)

| Layer | File | Purpose |
| :---: | :--- | :--- |
| 1 | [`01_data_profiling.sql`](01_data_profiling.sql) | Schema inventory, row/key control totals, null/blank rates, hidden character checks, date format validation, and numeric/categorical profiling. |
| 2 | [`02_data_audit.sql`](02_data_audit.sql) | Grain verification, true duplicate vs rehire checks, email collisions, hierarchy/supervisor orphan audits, lifecycle contradictions, and systematic missingness checks. |
| 3 | [`03_clean_view.sql`](03_clean_view.sql) | Creates `dbo.vw_hr_clean` (PII excluded, standardised text/dates, dynamic `AsOfDate`, non-destructive `data_quality_flag`) and `dbo.vw_hr_quarantine` with strict row reconciliation. |
| 4 | [`04_analytical_queries.sql`](04_analytical_queries.sql) | Independent SQL validation of attrition, L&D conversion & cost, satisfaction vs work-life balance, mature workforce share, and executive scorecard reconciliation against Power BI. |

## Repository Contents
- **Power BI Workbook:** [`Executive_HR_Workforce_Analytics.pbix`](Executive_HR_Workforce_Analytics.pbix)
- **Executive Summary:** [`HR_Analytics_Executive_Brief.pdf`](HR_Analytics_Executive_Brief.pdf)
- **SQL Scripts:** `01_data_profiling.sql` to `04_analytical_queries.sql`

## Data Source & Privacy Note
Built using a public anonymised HR practice dataset from Kaggle for portfolio demonstration purposes. Personal identifiers (`FirstName`, `LastName`, `ADEmail`) are excluded from the reporting view (`dbo.vw_hr_clean`) before ingestion into Power BI.
