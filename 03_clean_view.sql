/* ============================================================================
   PROJECT:  HR Workforce Analytics Pipeline (SQL Server -> Power BI)
   FILE:     03_clean_view.sql
   LAYER:    Layer 3 - Clean Reporting Views (Non-Destructive Governance)
   DATABASE: Kaggle_HR
   SOURCE:   dbo.hr_data  (RAW TABLE REMAINS READ-ONLY & UNTOUCHED)
   OUTPUTS:
     1) dbo.vw_hr_clean       - Primary BI-ready view (3,000 unique employees,
                                PII excluded, typed dates/metrics, derived KPIs,
                                data_quality_flag for auditability).
     2) dbo.vw_hr_quarantine  - Duplicate/rejected raw rows so reconciliation
                                Raw = Clean + Quarantine holds 100%.

   NOTES:
   - SQL Server Views forbid DECLARE variables; therefore AsOfDate is computed
     dynamically via CTE using the dataset's latest observed event date rather
     than blindly calling GETDATE().
   - Two-digit DOB century fix: if parsed DOB > AsOfDate (e.g. '48' -> 2048),
     automatically subtract 100 years to restore 1948 and tag DOB_CENTURY_FIXED.
   - PII Governance: FirstName, LastName, and ADEmail are EXCLUDED from
     dbo.vw_hr_clean so sensitive personal identifiers do not enter Power BI.
   ============================================================================ */

USE Kaggle_HR;
GO

/* ----------------------------------------------------------------------------
   3.1 Primary Clean View: dbo.vw_hr_clean
   ---------------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_hr_clean
AS
WITH TextSanitized AS (
    SELECT
        TRY_CAST([Employee ID] AS INT) AS EmployeeID,
        -- Track raw source index if available for deterministic tie-breaking
        TRY_CAST([Unnamed: 0] AS INT)  AS RawRowIndex,

        -- Keep normalized email only inside CTE for duplicate-identity flagging (NOT exposed!)
        LOWER(NULLIF(LTRIM(RTRIM(
            REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(ADEmail AS NVARCHAR(255)),
                NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' ')
        )), '')) AS EmailForAudit,

        -- Standardized text attributes (strip NBSP, full-width space, Tab, CR, LF)
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(Title AS NVARCHAR(200)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS Title,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(BusinessUnit AS NVARCHAR(50)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS BusinessUnit,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(EmployeeStatus AS NVARCHAR(50)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS EmployeeStatus_Raw,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(EmployeeType AS NVARCHAR(50)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS EmployeeType,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(PayZone AS NVARCHAR(50)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS PayZone,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(EmployeeClassificationType AS NVARCHAR(50)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS EmployeeClassificationType,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(TerminationType AS NVARCHAR(50)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS TerminationType_Raw,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(TerminationDescription AS NVARCHAR(1000)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS TerminationDescription,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(DepartmentType AS NVARCHAR(100)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS DepartmentType,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CAST(Division AS NVARCHAR(100)),
            NCHAR(160), ' '), NCHAR(12288), ' '), NCHAR(9), ' '), NCHAR(10), ' '), NCHAR(13), ' '))), '') AS Division,
        NULLIF(LTRIM(RTRIM(CAST(State AS NVARCHAR(50)))), '') AS State,
        NULLIF(LTRIM(RTRIM(CAST(LocationCode AS NVARCHAR(50)))), '') AS LocationCode,
        NULLIF(LTRIM(RTRIM(CAST(JobFunctionDescription AS NVARCHAR(150)))), '') AS JobFunctionDescription,
        NULLIF(LTRIM(RTRIM(CAST(GenderCode AS NVARCHAR(30)))), '') AS GenderCode,
        NULLIF(LTRIM(RTRIM(CAST(RaceDesc AS NVARCHAR(50)))), '') AS RaceDesc,
        NULLIF(LTRIM(RTRIM(CAST(MaritalDesc AS NVARCHAR(30)))), '') AS MaritalDesc,
        NULLIF(LTRIM(RTRIM(CAST([Performance Score] AS NVARCHAR(50)))), '') AS PerformanceScore,

        -- Raw date strings retained inside CTE for validation flags
        NULLIF(LTRIM(RTRIM(CAST(StartDate AS NVARCHAR(50)))), '')       AS StartDate_Raw,
        NULLIF(LTRIM(RTRIM(CAST(ExitDate AS NVARCHAR(50)))), '')        AS ExitDate_Raw,
        NULLIF(LTRIM(RTRIM(CAST(DOB AS NVARCHAR(50)))), '')             AS DOB_Raw,
        NULLIF(LTRIM(RTRIM(CAST([Survey Date] AS NVARCHAR(50)))), '')   AS SurveyDate_Raw,
        NULLIF(LTRIM(RTRIM(CAST([Training Date] AS NVARCHAR(50)))), '') AS TrainingDate_Raw,

        -- Numeric metrics (safe typed casts)
        TRY_CAST([Current Employee Rating]  AS INT)           AS CurrentEmployeeRating,
        TRY_CAST([Engagement Score]         AS INT)           AS EngagementScore,
        TRY_CAST([Satisfaction Score]       AS INT)           AS SatisfactionScore,
        TRY_CAST([Work-Life Balance Score]  AS INT)           AS WorkLifeBalanceScore,

        -- Training attributes
        NULLIF(LTRIM(RTRIM(CAST([Training Program Name] AS NVARCHAR(150)))), '') AS TrainingProgramName,
        NULLIF(LTRIM(RTRIM(CAST([Training Type] AS NVARCHAR(50)))), '')          AS TrainingType,
        NULLIF(LTRIM(RTRIM(CAST([Training Outcome] AS NVARCHAR(50)))), '')       AS TrainingOutcome,
        NULLIF(LTRIM(RTRIM(CAST(Location AS NVARCHAR(100)))), '')                AS TrainingLocation,
        NULLIF(LTRIM(RTRIM(CAST(Trainer AS NVARCHAR(150)))), '')                 AS Trainer,
        TRY_CAST([Training Duration (Days)] AS INT)                              AS TrainingDurationDays,
        TRY_CAST(REPLACE(REPLACE(CAST([Training Cost] AS NVARCHAR(50)), '$', ''), ',', '') AS DECIMAL(12, 2)) AS TrainingCost
    FROM dbo.hr_data
),
DatesParsed AS (
    SELECT
        t.*,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(t.StartDate_Raw, '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(t.StartDate_Raw, '-', ' '), 106),
            TRY_CONVERT(DATE, t.StartDate_Raw, 105),
            TRY_CONVERT(DATE, t.StartDate_Raw, 103),
            TRY_CONVERT(DATE, t.StartDate_Raw, 101),
            TRY_CONVERT(DATE, t.StartDate_Raw, 23)
        ) AS StartDate,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(t.ExitDate_Raw, '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(t.ExitDate_Raw, '-', ' '), 106),
            TRY_CONVERT(DATE, t.ExitDate_Raw, 105),
            TRY_CONVERT(DATE, t.ExitDate_Raw, 103),
            TRY_CONVERT(DATE, t.ExitDate_Raw, 101),
            TRY_CONVERT(DATE, t.ExitDate_Raw, 23)
        ) AS ExitDate,
        COALESCE(
            TRY_CONVERT(DATE, t.DOB_Raw, 105),
            TRY_CONVERT(DATE, t.DOB_Raw, 103),
            TRY_CONVERT(DATE, REPLACE(t.DOB_Raw, '-', ' '), 106),
            TRY_CONVERT(DATE, REPLACE(t.DOB_Raw, '-', ' '), 6),
            TRY_CONVERT(DATE, t.DOB_Raw, 101),
            TRY_CONVERT(DATE, t.DOB_Raw, 23)
        ) AS DOB_Init,
        COALESCE(
            TRY_CONVERT(DATE, t.SurveyDate_Raw, 105),
            TRY_CONVERT(DATE, t.SurveyDate_Raw, 103),
            TRY_CONVERT(DATE, REPLACE(t.SurveyDate_Raw, '-', ' '), 106),
            TRY_CONVERT(DATE, REPLACE(t.SurveyDate_Raw, '-', ' '), 6),
            TRY_CONVERT(DATE, t.SurveyDate_Raw, 101),
            TRY_CONVERT(DATE, t.SurveyDate_Raw, 23)
        ) AS SurveyDate,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(t.TrainingDate_Raw, '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(t.TrainingDate_Raw, '-', ' '), 106),
            TRY_CONVERT(DATE, t.TrainingDate_Raw, 105),
            TRY_CONVERT(DATE, t.TrainingDate_Raw, 103),
            TRY_CONVERT(DATE, t.TrainingDate_Raw, 101),
            TRY_CONVERT(DATE, t.TrainingDate_Raw, 23)
        ) AS TrainingDate
    FROM TextSanitized t
),
RankedUnique AS (
    SELECT
        d.*,
        -- Deterministic deduplication: keep 1 row per EmployeeID, preferring richest record
        ROW_NUMBER() OVER (
            PARTITION BY d.EmployeeID
            ORDER BY
                CASE WHEN d.StartDate IS NOT NULL THEN 0 ELSE 1 END,
                d.SurveyDate DESC,
                d.TrainingDate DESC,
                ISNULL(d.RawRowIndex, 9999999) ASC
        ) AS DedupRank
    FROM DatesParsed d
    WHERE d.EmployeeID IS NOT NULL
),
Deduplicated AS (
    SELECT
        r.*,
        COUNT(*) OVER (PARTITION BY r.EmailForAudit) AS EmailSharedCnt
    FROM RankedUnique r
    WHERE r.DedupRank = 1
),
AnchorDate AS (
    -- Dynamic As-of Date anchored strictly to latest observed event in dataset
    SELECT
        MAX(EventDate) AS AsOfDate
    FROM Deduplicated
    CROSS APPLY (VALUES (StartDate), (ExitDate), (SurveyDate), (TrainingDate)) v(EventDate)
),
Enriched AS (
    SELECT
        d.EmployeeID,
        a.AsOfDate,
        d.StartDate,
        d.ExitDate,
        -- Guard against 2-digit DOB year landing in the future (e.g. '48' -> 2048 -> 1948)
        CASE
            WHEN d.DOB_Init IS NOT NULL AND d.DOB_Init > a.AsOfDate
                THEN DATEADD(YEAR, -100, d.DOB_Init)
            ELSE d.DOB_Init
        END AS DOB_Adjusted,
        CASE WHEN d.DOB_Init IS NOT NULL AND d.DOB_Init > a.AsOfDate THEN 1 ELSE 0 END AS DOB_CenturyFixed,
        d.Title,
        d.BusinessUnit,
        d.DepartmentType,
        d.Division,
        d.State,
        d.LocationCode,
        d.JobFunctionDescription,
        d.PayZone,
        d.EmployeeType,
        d.EmployeeClassificationType,
        d.EmployeeStatus_Raw AS EmployeeStatus,
        CASE
            WHEN d.EmployeeStatus_Raw = 'Active' THEN 'Active'
            WHEN d.EmployeeStatus_Raw LIKE '%Terminated%' THEN 'Terminated'
            ELSE 'Other / Leave'
        END AS PopulationGroup,
        CASE WHEN d.EmployeeStatus_Raw = 'Active' AND d.ExitDate IS NULL THEN 1 ELSE 0 END AS IsActive,
        CASE WHEN d.EmployeeStatus_Raw LIKE '%Terminated%' OR d.ExitDate IS NOT NULL THEN 1 ELSE 0 END AS IsTerminated,
        CASE
            WHEN d.TerminationType_Raw IN ('Unk', 'Unknown') OR d.TerminationType_Raw IS NULL
                THEN CASE WHEN d.EmployeeStatus_Raw = 'Active' AND d.ExitDate IS NULL
                          THEN 'Not Applicable' ELSE 'Unknown' END
            ELSE d.TerminationType_Raw
        END AS TerminationType,
        CASE WHEN d.TerminationType_Raw = 'Voluntary' THEN 1 ELSE 0 END AS IsVoluntaryExit,
        d.TerminationDescription,
        d.GenderCode,
        d.RaceDesc,
        d.MaritalDesc,
        d.PerformanceScore,
        d.CurrentEmployeeRating,
        d.SurveyDate,
        d.EngagementScore,
        d.SatisfactionScore,
        d.WorkLifeBalanceScore,
        d.TrainingDate,
        d.TrainingProgramName,
        d.TrainingType,
        d.TrainingOutcome,
        CASE
            WHEN d.TrainingOutcome IN ('Completed', 'Passed')  THEN 1
            ELSE 0
        END AS IsTrainingSuccess,
        CASE
            WHEN d.TrainingOutcome IN ('Incomplete', 'Failed') THEN 1
            ELSE 0
        END AS IsTrainingGap,
        d.TrainingLocation,
        d.Trainer,
        d.TrainingDurationDays,
        d.TrainingCost,
        -- Raw/audit helper flags
        d.StartDate_Raw,
        d.ExitDate_Raw,
        d.DOB_Raw,
        d.SurveyDate_Raw,
        d.TrainingDate_Raw,
        d.EmailSharedCnt,
        d.EmployeeStatus_Raw,
        d.TerminationType_Raw
    FROM Deduplicated d
    CROSS JOIN AnchorDate a
),
WithMetricsAndFlags AS (
    SELECT
        e.*,
        -- Exact integer age at AsOfDate (handles birthday-not-yet-passed correctly)
        CASE WHEN e.DOB_Adjusted IS NOT NULL THEN
            DATEDIFF(YEAR, e.DOB_Adjusted, e.AsOfDate)
            - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, e.DOB_Adjusted, e.AsOfDate), e.DOB_Adjusted) > e.AsOfDate
                   THEN 1 ELSE 0 END
        END AS AgeAtAsOfDate,
        -- Tenure calculated up to ExitDate (if exited) or AsOfDate (if active)
        CASE WHEN e.StartDate IS NOT NULL THEN
            DATEDIFF(DAY, e.StartDate, COALESCE(e.ExitDate, e.AsOfDate))
        END AS TenureDays,
        -- Concatenated non-destructive Data Quality Flag string
        NULLIF(CONCAT_WS('; ',
            CASE WHEN e.StartDate_Raw IS NOT NULL AND e.StartDate IS NULL THEN 'BAD_START_DATE' END,
            CASE WHEN e.ExitDate_Raw  IS NOT NULL AND e.ExitDate  IS NULL THEN 'BAD_EXIT_DATE'  END,
            CASE WHEN e.DOB_Raw       IS NOT NULL AND e.DOB_Adjusted IS NULL THEN 'BAD_DOB'     END,
            CASE WHEN e.DOB_CenturyFixed = 1 THEN 'DOB_CENTURY_FIXED' END,
            CASE WHEN e.EmployeeStatus_Raw = 'Active' AND e.ExitDate IS NOT NULL THEN 'STATUS_EXIT_CONFLICT' END,
            CASE WHEN e.EmployeeStatus_Raw LIKE '%Terminated%' AND e.ExitDate IS NULL THEN 'TERM_MISSING_EXITDATE' END,
            CASE WHEN e.ExitDate IS NOT NULL AND e.StartDate IS NOT NULL AND e.ExitDate < e.StartDate THEN 'EXIT_BEFORE_START' END,
            CASE WHEN e.SurveyDate IS NOT NULL AND e.StartDate IS NOT NULL AND e.SurveyDate < e.StartDate THEN 'SURVEY_BEFORE_START' END,
            CASE WHEN e.TrainingDate IS NOT NULL AND e.StartDate IS NOT NULL AND e.TrainingDate < e.StartDate THEN 'TRAINING_BEFORE_START' END,
            CASE WHEN e.EmailSharedCnt > 1 THEN 'SHARED_EMAIL_COLLISION' END,
            CASE WHEN e.ExitDate IS NOT NULL AND e.TerminationType_Raw IN ('Unk', 'Unknown') THEN 'EXIT_UNK_TERM_TYPE' END,
            CASE WHEN e.TrainingCost IS NULL OR e.TrainingCost <= 0 THEN 'INVALID_TRAINING_COST' END,
            CASE WHEN e.TrainingDurationDays IS NULL OR e.TrainingDurationDays <= 0 THEN 'INVALID_TRAINING_DAYS' END
        ), '') AS RawDQFlags
    FROM Enriched e
)
SELECT
    EmployeeID,
    AsOfDate,
    StartDate,
    ExitDate,
    YEAR(DOB_Adjusted) AS BirthYear, -- Exposure reduced vs exact DOB for privacy
    AgeAtAsOfDate,
    CASE
        WHEN AgeAtAsOfDate IS NULL THEN 'Unknown'
        WHEN AgeAtAsOfDate < 30    THEN '<30'
        WHEN AgeAtAsOfDate < 40    THEN '30-39'
        WHEN AgeAtAsOfDate < 50    THEN '40-49'
        WHEN AgeAtAsOfDate < 60    THEN '50-59'
        ELSE '60+'
    END AS AgeBand,
    CASE WHEN AgeAtAsOfDate >= 50 THEN 1 ELSE 0 END AS IsMatureWorkforce_50Plus,
    TenureDays,
    CAST(TenureDays / 365.25 AS DECIMAL(6, 2)) AS TenureYears,
    CASE
        WHEN TenureDays IS NULL       THEN 'Unknown'
        WHEN TenureDays < 365         THEN '<1 Year'
        WHEN TenureDays < 365 * 3     THEN '1-2 Years'
        WHEN TenureDays < 365 * 5     THEN '3-4 Years'
        ELSE '5+ Years'
    END AS TenureBand,
    CASE WHEN IsTerminated = 1 AND TenureDays IS NOT NULL AND TenureDays < 365 THEN 1 ELSE 0 END AS IsEarlyLeaver,
    Title,
    BusinessUnit,
    DepartmentType,
    Division,
    State,
    LocationCode,
    JobFunctionDescription,
    PayZone,
    EmployeeType,
    EmployeeClassificationType,
    EmployeeStatus,
    PopulationGroup,
    IsActive,
    IsTerminated,
    TerminationType,
    IsVoluntaryExit,
    TerminationDescription,
    GenderCode,
    RaceDesc,
    MaritalDesc,
    PerformanceScore,
    CurrentEmployeeRating,
    SurveyDate,
    EngagementScore,
    SatisfactionScore,
    WorkLifeBalanceScore,
    CASE WHEN SatisfactionScore <= 2 AND WorkLifeBalanceScore >= 4 THEN 1 ELSE 0 END AS IsSatWLBDisconnect,
    TrainingDate,
    TrainingProgramName,
    TrainingType,
    TrainingOutcome,
    IsTrainingSuccess,
    IsTrainingGap,
    TrainingLocation,
    Trainer,
    TrainingDurationDays,
    TrainingCost,
    COALESCE(RawDQFlags, 'OK') AS data_quality_flag,
    CASE WHEN RawDQFlags IS NULL THEN 0 ELSE 1 END AS has_dq_issue
FROM WithMetricsAndFlags;
GO

/* ----------------------------------------------------------------------------
   3.2 Quarantine View: dbo.vw_hr_quarantine
       Isolates rows excluded from dbo.vw_hr_clean (duplicate Employee IDs or
       NULL Employee IDs) so Raw = Clean + Quarantine reconciles strictly.
   ---------------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_hr_quarantine
AS
WITH RankedRaw AS (
    SELECT
        r.*,
        TRY_CAST(r.[Employee ID] AS INT) AS EmpID_Parsed,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(r.StartDate AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(r.StartDate AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(r.StartDate AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(r.StartDate AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(r.StartDate AS NVARCHAR(50)), 23)
        ) AS StartDt_Check,
        COALESCE(
            TRY_CONVERT(DATE, CAST(r.[Survey Date] AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(r.[Survey Date] AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, REPLACE(CAST(r.[Survey Date] AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(r.[Survey Date] AS NVARCHAR(50)), 23)
        ) AS SurveyDt_Check,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(r.[Training Date] AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(r.[Training Date] AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(r.[Training Date] AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(r.[Training Date] AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(r.[Training Date] AS NVARCHAR(50)), 23)
        ) AS TrainDt_Check
    FROM dbo.hr_data r
),
Flagged AS (
    SELECT
        *,
        CASE
            WHEN EmpID_Parsed IS NULL THEN 1
            ELSE ROW_NUMBER() OVER (
                PARTITION BY EmpID_Parsed
                ORDER BY
                    CASE WHEN StartDt_Check IS NOT NULL THEN 0 ELSE 1 END,
                    SurveyDt_Check DESC,
                    TrainDt_Check DESC,
                    ISNULL(TRY_CAST([Unnamed: 0] AS INT), 9999999) ASC
            )
        END AS QuarantineSeq
    FROM RankedRaw
)
SELECT
    EmpID_Parsed AS EmployeeID,
    CASE
        WHEN EmpID_Parsed IS NULL THEN 'NULL_OR_INVALID_EMPLOYEE_ID'
        ELSE 'DUPLICATE_EMPLOYEE_ID_EXCLUDED'
    END AS QuarantineReason,
    DepartmentType,
    Title,
    EmployeeStatus,
    StartDate,
    ExitDate,
    [Training Program Name] AS TrainingProgramName,
    [Training Cost]         AS TrainingCost
FROM Flagged
WHERE EmpID_Parsed IS NULL
   OR QuarantineSeq > 1;
GO

/* ----------------------------------------------------------------------------
   3.3 Immediate Reconciliation Gate Check (Must show BalanceDiff = 0)
   ---------------------------------------------------------------------------- */
SELECT
    (SELECT COUNT(*) FROM dbo.hr_data)          AS RawRows,
    (SELECT COUNT(*) FROM dbo.vw_hr_clean)      AS CleanRows,
    (SELECT COUNT(*) FROM dbo.vw_hr_quarantine) AS QuarantineRows,
    (SELECT COUNT(*) FROM dbo.hr_data)
      - (SELECT COUNT(*) FROM dbo.vw_hr_clean)
      - (SELECT COUNT(*) FROM dbo.vw_hr_quarantine) AS BalanceDiff;
GO
