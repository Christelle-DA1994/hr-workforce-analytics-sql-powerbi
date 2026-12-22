/* ============================================================================
   PROJECT:  HR Workforce Analytics Pipeline (SQL Server -> Power BI)
   FILE:     04_analytical_queries.sql
   LAYER:    Layer 4 - Analytical Validation & Power BI Reconciliation
   DATABASE: Kaggle_HR
   SOURCE:   dbo.vw_hr_clean  (+ dbo.vw_hr_quarantine & dbo.hr_data for controls)
   PURPOSE:  Independently compute headline KPIs & department breakdowns in
             SQL to reconcile against Power BI visuals, DAX measures, and the
             Executive Summary report (including active vs. total scope checks).
   ============================================================================ */

USE Kaggle_HR;
GO

/* ----------------------------------------------------------------------------
   0. Anchor Dates (Matches dbo.vw_hr_clean dynamic AsOfDate)
   ---------------------------------------------------------------------------- */
DECLARE @AsOfDate DATE = (SELECT MAX(AsOfDate) FROM dbo.vw_hr_clean);
DECLARE @Start12M DATE = DATEADD(MONTH, -12, @AsOfDate);

SELECT
    @AsOfDate AS ReportAsOfDate,
    @Start12M AS Rolling12M_WindowStart;

/* ----------------------------------------------------------------------------
   1. Control Totals & Data Quality Governance Log
   ---------------------------------------------------------------------------- */
SELECT '1. Raw (dbo.hr_data)'           AS Layer, COUNT(*) AS RowCnt, COUNT(DISTINCT [Employee ID]) AS DistinctEmp FROM dbo.hr_data
UNION ALL
SELECT '2. Clean (dbo.vw_hr_clean)',              COUNT(*),          COUNT(DISTINCT EmployeeID)                  FROM dbo.vw_hr_clean
UNION ALL
SELECT '3. Quarantine (dbo.vw_hr_quarantine)',    COUNT(*),          COUNT(DISTINCT EmployeeID)                  FROM dbo.vw_hr_quarantine;

-- Data Quality Flag Breakdown (to document in GitHub README / HRIS Escalation Log)
SELECT
    data_quality_flag,
    COUNT(*) AS EmployeeCnt,
    CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2)) AS PctOfCleanPop
FROM dbo.vw_hr_clean
GROUP BY data_quality_flag
ORDER BY EmployeeCnt DESC;

/* ----------------------------------------------------------------------------
   2. Population Scope Separation: Active vs. Total Population
      Prevents mixing active headcount with terminated/leave cohorts.
   ---------------------------------------------------------------------------- */
SELECT
    PopulationGroup,
    EmployeeStatus,
    COUNT(*) AS EmployeeCnt,
    CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2)) AS SharePct
FROM dbo.vw_hr_clean
GROUP BY PopulationGroup, EmployeeStatus
ORDER BY EmployeeCnt DESC;

SELECT
    DepartmentType,
    COUNT(*)                                                AS TotalPopulation,
    SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END)           AS ActiveHeadcount,
    SUM(CASE WHEN IsTerminated = 1 THEN 1 ELSE 0 END)       AS TerminatedCount,
    SUM(CASE WHEN EmployeeStatus NOT IN ('Active')
              AND IsTerminated = 0 THEN 1 ELSE 0 END)       AS LeaveOrOtherCount
FROM dbo.vw_hr_clean
GROUP BY DepartmentType
ORDER BY TotalPopulation DESC;

/* ----------------------------------------------------------------------------
   3. Attrition & Turnover Analysis (Cumulative vs. Rolling 12-Month)
      Reconciles both historical cumulative turnover & rolling 12M attrition
      rate so Software Engineering / Production findings match Power BI exactly.
   ---------------------------------------------------------------------------- */
WITH DeptAttrition AS (
    SELECT
        DepartmentType,
        COUNT(*) AS TotalRecords,
        SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END)     AS ActiveEnd_StatusFlag,
        SUM(CASE WHEN IsTerminated = 1 THEN 1 ELSE 0 END) AS TotalExits_Historical,
        SUM(CASE WHEN IsVoluntaryExit = 1 THEN 1 ELSE 0 END) AS VoluntaryExits_Historical,
        -- Rolling 12M Cohort components
        SUM(CASE WHEN StartDate <= @Start12M
                  AND (ExitDate IS NULL OR ExitDate > @Start12M) THEN 1 ELSE 0 END) AS HC_Start12M,
        SUM(CASE WHEN StartDate <= @AsOfDate
                  AND (ExitDate IS NULL OR ExitDate > @AsOfDate) THEN 1 ELSE 0 END) AS HC_End12M,
        SUM(CASE WHEN ExitDate > @Start12M AND ExitDate <= @AsOfDate THEN 1 ELSE 0 END) AS Exits_12M,
        -- Early Leaver (< 365 days tenure)
        SUM(CASE WHEN IsEarlyLeaver = 1 THEN 1 ELSE 0 END) AS EarlyLeavers
    FROM dbo.vw_hr_clean
    GROUP BY DepartmentType
)
SELECT
    DepartmentType,
    TotalRecords,
    ActiveEnd_StatusFlag,
    TotalExits_Historical,
    CAST(100.0 * TotalExits_Historical / NULLIF(TotalRecords, 0) AS DECIMAL(5, 2)) AS CumulativeAttritionPct,
    CAST(100.0 * VoluntaryExits_Historical / NULLIF(TotalExits_Historical, 0) AS DECIMAL(5, 2)) AS VoluntaryShareOfExitsPct,
    HC_Start12M,
    HC_End12M,
    Exits_12M,
    CAST(100.0 * Exits_12M / NULLIF((HC_Start12M + HC_End12M) / 2.0, 0) AS DECIMAL(5, 2)) AS Rolling12M_AttritionPct,
    EarlyLeavers,
    CAST(100.0 * EarlyLeavers / NULLIF(TotalExits_Historical, 0) AS DECIMAL(5, 2)) AS EarlyLeaverSharePct
FROM DeptAttrition
ORDER BY CumulativeAttritionPct DESC;

-- Attrition Breakdown by Termination Type, Tenure Band, and Employee Type
SELECT 'TerminationType' AS Dim, TerminationType AS Category, COUNT(*) AS Exits,
       CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2)) AS PctOfExits
FROM dbo.vw_hr_clean WHERE IsTerminated = 1 GROUP BY TerminationType
UNION ALL
SELECT 'TenureBand', TenureBand, COUNT(*),
       CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2))
FROM dbo.vw_hr_clean WHERE IsTerminated = 1 GROUP BY TenureBand
UNION ALL
SELECT 'EmployeeType', EmployeeType, COUNT(*),
       CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2))
FROM dbo.vw_hr_clean WHERE IsTerminated = 1 GROUP BY EmployeeType
ORDER BY Dim, Exits DESC;

/* ----------------------------------------------------------------------------
   4. L&D Conversion Gap & Training ROI / At-Risk Spend
      Verifies Incomplete + Failed share ("nearly half" check) and spend wasted.
   ---------------------------------------------------------------------------- */
-- Overall L&D Outcome Split
SELECT
    TrainingOutcome,
    COUNT(*) AS Participants,
    CAST(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0) AS DECIMAL(5, 2)) AS SharePct,
    CAST(SUM(TrainingCost) AS DECIMAL(14, 2)) AS TotalSpend,
    CAST(100.0 * SUM(TrainingCost) / NULLIF(SUM(SUM(TrainingCost)) OVER (), 0) AS DECIMAL(5, 2)) AS SpendSharePct,
    CAST(AVG(TrainingCost) AS DECIMAL(10, 2)) AS AvgCostPerParticipant
FROM dbo.vw_hr_clean
GROUP BY TrainingOutcome
ORDER BY Participants DESC;

-- Summary Conversion KPI (Success vs Incomplete/Failed Gap)
SELECT
    COUNT(*) AS TotalTrained,
    SUM(IsTrainingSuccess) AS SuccessCnt_CompletedOrPassed,
    SUM(IsTrainingGap)     AS GapCnt_IncompleteOrFailed,
    CAST(100.0 * SUM(IsTrainingGap) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS GapSharePct,
    CAST(SUM(TrainingCost) AS DECIMAL(14, 2)) AS TotalTrainingSpend,
    CAST(SUM(CASE WHEN IsTrainingGap = 1 THEN TrainingCost ELSE 0 END) AS DECIMAL(14, 2)) AS AtRiskOrWastedSpend,
    CAST(SUM(CASE WHEN IsTrainingSuccess = 1 THEN TrainingCost ELSE 0 END)
         / NULLIF(SUM(IsTrainingSuccess), 0) AS DECIMAL(10, 2)) AS EffectiveCostPerCompleted
FROM dbo.vw_hr_clean;

-- Breakdown by Department & Program
SELECT
    DepartmentType,
    COUNT(*) AS Participants,
    CAST(100.0 * SUM(IsTrainingGap) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS IncompleteFailedPct,
    CAST(SUM(TrainingCost) AS DECIMAL(14, 2)) AS DeptSpend,
    CAST(SUM(CASE WHEN IsTrainingGap = 1 THEN TrainingCost ELSE 0 END) AS DECIMAL(14, 2)) AS DeptAtRiskSpend
FROM dbo.vw_hr_clean
GROUP BY DepartmentType
ORDER BY IncompleteFailedPct DESC;

SELECT
    TrainingProgramName,
    TrainingType,
    COUNT(*) AS Participants,
    CAST(100.0 * SUM(IsTrainingSuccess) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS SuccessRatePct,
    CAST(100.0 * SUM(IsTrainingGap) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS GapRatePct,
    CAST(SUM(TrainingCost) AS DECIMAL(14, 2)) AS TotalSpend,
    CAST(AVG(CAST(TrainingDurationDays AS DECIMAL(10, 2))) AS DECIMAL(6, 2)) AS AvgDays
FROM dbo.vw_hr_clean
GROUP BY TrainingProgramName, TrainingType
ORDER BY GapRatePct DESC, TotalSpend DESC;

/* ----------------------------------------------------------------------------
   5. Engagement, Satisfaction & Work-Life Balance Disconnect
      Checks company benchmarks and Admin Offices Satisfaction vs. WLB gap,
      PLUS Active-Only vs. Total Population sensitivity check!
   ---------------------------------------------------------------------------- */
-- Total Population view
WITH DeptScores AS (
    SELECT
        'Total Population' AS ScopeLabel,
        DepartmentType,
        COUNT(*) AS EmpCnt,
        AVG(CAST(EngagementScore AS DECIMAL(6, 3)))      AS AvgEngagement,
        AVG(CAST(SatisfactionScore AS DECIMAL(6, 3)))    AS AvgSatisfaction,
        AVG(CAST(WorkLifeBalanceScore AS DECIMAL(6, 3))) AS AvgWLB,
        SUM(IsSatWLBDisconnect)                          AS DisconnectCnt
    FROM dbo.vw_hr_clean
    GROUP BY DepartmentType
),
ActiveScores AS (
    SELECT
        'Active Only' AS ScopeLabel,
        DepartmentType,
        COUNT(*) AS EmpCnt,
        AVG(CAST(EngagementScore AS DECIMAL(6, 3)))      AS AvgEngagement,
        AVG(CAST(SatisfactionScore AS DECIMAL(6, 3)))    AS AvgSatisfaction,
        AVG(CAST(WorkLifeBalanceScore AS DECIMAL(6, 3))) AS AvgWLB,
        SUM(IsSatWLBDisconnect)                          AS DisconnectCnt
    FROM dbo.vw_hr_clean
    WHERE IsActive = 1
    GROUP BY DepartmentType
),
Combined AS (
    SELECT * FROM DeptScores
    UNION ALL
    SELECT * FROM ActiveScores
)
SELECT
    ScopeLabel,
    DepartmentType,
    EmpCnt,
    CAST(AvgEngagement AS DECIMAL(5, 2))   AS AvgEngagement,
    CAST(AvgSatisfaction AS DECIMAL(5, 2)) AS AvgSatisfaction,
    CAST(AvgWLB AS DECIMAL(5, 2))          AS AvgWLB,
    CAST((AvgWLB - AvgSatisfaction) AS DECIMAL(5, 2)) AS WLB_Minus_Sat_Gap,
    CAST(100.0 * DisconnectCnt / NULLIF(EmpCnt, 0) AS DECIMAL(5, 2)) AS LowSatHighWLB_Pct
FROM Combined
ORDER BY ScopeLabel, AvgSatisfaction ASC;

/* ----------------------------------------------------------------------------
   6. Mature Workforce Demographics & Succession Planning Exposure
   ---------------------------------------------------------------------------- */
SELECT
    AgeBand,
    COUNT(*) AS TotalPop,
    SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END) AS ActivePop,
    CAST(100.0 * SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END)
         / NULLIF(SUM(SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END)) OVER (), 0) AS DECIMAL(5, 2)) AS ActiveSharePct
FROM dbo.vw_hr_clean
GROUP BY AgeBand
ORDER BY
    CASE AgeBand WHEN '<30' THEN 1 WHEN '30-39' THEN 2 WHEN '40-49' THEN 3
                 WHEN '50-59' THEN 4 WHEN '60+' THEN 5 ELSE 6 END;

SELECT
    DepartmentType,
    SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END) AS ActiveHC,
    SUM(CASE WHEN IsActive = 1 AND IsMatureWorkforce_50Plus = 1 THEN 1 ELSE 0 END) AS Active_50Plus,
    CAST(100.0 * SUM(CASE WHEN IsActive = 1 AND IsMatureWorkforce_50Plus = 1 THEN 1 ELSE 0 END)
         / NULLIF(SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END), 0) AS DECIMAL(5, 2)) AS Active_50Plus_Pct,
    CAST(AVG(CASE WHEN IsActive = 1 THEN CAST(AgeAtAsOfDate AS DECIMAL(6, 2)) END) AS DECIMAL(5, 1)) AS ActiveAvgAge
FROM dbo.vw_hr_clean
GROUP BY DepartmentType
ORDER BY Active_50Plus_Pct DESC;

/* ----------------------------------------------------------------------------
   7. DEI, PayZone & Performance Distribution (Audit Readiness)
   ---------------------------------------------------------------------------- */
SELECT 'GenderCode' AS Dim, GenderCode AS Category, COUNT(*) AS TotalPop,
       CAST(AVG(CAST(CurrentEmployeeRating AS DECIMAL(6, 2))) AS DECIMAL(5, 2)) AS AvgRating,
       CAST(100.0 * SUM(IsTerminated) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS CumAttritionPct
FROM dbo.vw_hr_clean GROUP BY GenderCode
UNION ALL
SELECT 'RaceDesc', RaceDesc, COUNT(*),
       CAST(AVG(CAST(CurrentEmployeeRating AS DECIMAL(6, 2))) AS DECIMAL(5, 2)),
       CAST(100.0 * SUM(IsTerminated) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2))
FROM dbo.vw_hr_clean GROUP BY RaceDesc
UNION ALL
SELECT 'PayZone', PayZone, COUNT(*),
       CAST(AVG(CAST(CurrentEmployeeRating AS DECIMAL(6, 2))) AS DECIMAL(5, 2)),
       CAST(100.0 * SUM(IsTerminated) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2))
FROM dbo.vw_hr_clean GROUP BY PayZone
ORDER BY Dim, TotalPop DESC;

/* ----------------------------------------------------------------------------
   8. Executive Reconciliation Scorecard (Compare Side-by-Side w/ Power BI Cards)
   ---------------------------------------------------------------------------- */
SELECT MetricName, MetricValue, ScopeBasis
FROM (
    SELECT 1 AS SortOrd, 'Raw Rows (dbo.hr_data)' AS MetricName,
           CAST((SELECT COUNT(*) FROM dbo.hr_data) AS NVARCHAR(50)) AS MetricValue, 'Raw Table' AS ScopeBasis
    UNION ALL SELECT 2, 'Clean Unique Employees',
           CAST(COUNT(*) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
    UNION ALL SELECT 3, 'Quarantined Duplicate Rows',
           CAST((SELECT COUNT(*) FROM dbo.vw_hr_quarantine) AS NVARCHAR(50)), 'Quarantine View'
    UNION ALL SELECT 4, 'Active Headcount (Status = Active)',
           CAST(SUM(IsActive) AS NVARCHAR(50)), 'Active Only' FROM dbo.vw_hr_clean
    UNION ALL SELECT 5, 'Total Terminated Employees',
           CAST(SUM(IsTerminated) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
    UNION ALL SELECT 6, 'Cumulative Attrition Rate (%)',
           CAST(CAST(100.0 * SUM(IsTerminated) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
    UNION ALL SELECT 7, 'Rolling 12M Attrition Rate (%)',
           CAST(CAST(100.0 * SUM(CASE WHEN ExitDate > @Start12M AND ExitDate <= @AsOfDate THEN 1 ELSE 0 END)
                / NULLIF((SUM(CASE WHEN StartDate <= @Start12M AND (ExitDate IS NULL OR ExitDate > @Start12M) THEN 1 ELSE 0 END)
                        + SUM(CASE WHEN StartDate <= @AsOfDate AND (ExitDate IS NULL OR ExitDate > @AsOfDate) THEN 1 ELSE 0 END)) / 2.0, 0)
                AS DECIMAL(5, 2)) AS NVARCHAR(50)), 'As-of Dynamic 12M' FROM dbo.vw_hr_clean
    UNION ALL SELECT 8, 'L&D Incomplete / Failed Share (%)',
           CAST(CAST(100.0 * SUM(IsTrainingGap) / NULLIF(COUNT(*), 0) AS DECIMAL(5, 2)) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
    UNION ALL SELECT 9, 'Total Training Cost',
           CAST(CAST(SUM(TrainingCost) AS DECIMAL(14, 2)) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
    UNION ALL SELECT 10, 'At-Risk Spend (Incomplete/Failed)',
           CAST(CAST(SUM(CASE WHEN IsTrainingGap = 1 THEN TrainingCost ELSE 0 END) AS DECIMAL(14, 2)) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
    UNION ALL SELECT 11, 'Avg Satisfaction Score (All vs Active)',
           CONCAT(
               CAST(AVG(CAST(SatisfactionScore AS DECIMAL(6, 2))) AS DECIMAL(5, 2)), ' / ',
               CAST(AVG(CASE WHEN IsActive = 1 THEN CAST(SatisfactionScore AS DECIMAL(6, 2)) END) AS DECIMAL(5, 2))
           ), 'Total / Active' FROM dbo.vw_hr_clean
    UNION ALL SELECT 12, 'Avg WLB Score (All vs Active)',
           CONCAT(
               CAST(AVG(CAST(WorkLifeBalanceScore AS DECIMAL(6, 2))) AS DECIMAL(5, 2)), ' / ',
               CAST(AVG(CASE WHEN IsActive = 1 THEN CAST(WorkLifeBalanceScore AS DECIMAL(6, 2)) END) AS DECIMAL(5, 2))
           ), 'Total / Active' FROM dbo.vw_hr_clean
    UNION ALL SELECT 13, 'Mature Workforce 50+ Share (%, Active)',
           CAST(CAST(100.0 * SUM(CASE WHEN IsActive = 1 AND IsMatureWorkforce_50Plus = 1 THEN 1 ELSE 0 END)
                / NULLIF(SUM(IsActive), 0) AS DECIMAL(5, 2)) AS NVARCHAR(50)), 'Active Only' FROM dbo.vw_hr_clean
    UNION ALL SELECT 14, 'Clean Rows with Any DQ Flag',
           CAST(SUM(has_dq_issue) AS NVARCHAR(50)), 'Total Clean Pop' FROM dbo.vw_hr_clean
) s
ORDER BY s.SortOrd;
GO
