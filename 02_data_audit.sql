/* ============================================================================
   PROJECT:  HR Workforce Analytics Pipeline (SQL Server -> Power BI)
   FILE:     02_data_audit.sql
   LAYER:    Layer 2 - Business Logic & Data Quality Audit (READ-ONLY)
   DATABASE: Kaggle_HR
   SOURCE:   dbo.hr_data  (Raw untouched table)
   PURPOSE:  Audit table grain, true duplicates vs. rehires, email collisions,
             supervisor/hierarchy orphans, date ambiguity, lifecycle/status
             contradictions, systematic missingness, outliers, free-text noise,
             and PII governance risks BEFORE writing cleaning rules.
   ============================================================================ */

USE Kaggle_HR;
GO

/* ----------------------------------------------------------------------------
   Helper Reminder:
   Use a dataset-anchored As-of Date (NOT blind GETDATE()) so audit checks stay
   reproducible when reviewing historical snapshots.
   ---------------------------------------------------------------------------- */

/* ----------------------------------------------------------------------------
   2.1 Table Grain & Duplicate Audit
       (A) Exact duplicate Employee IDs vs. duplicate full records (excluding row index)
       Expectation on Messy_HR_Dataset_Detailed.csv: 150 duplicate rows -> 3,000 unique IDs.
   ---------------------------------------------------------------------------- */
WITH DupCheck AS (
    SELECT
        [Employee ID],
        FirstName,
        LastName,
        StartDate,
        ExitDate,
        Title,
        DepartmentType,
        COUNT(*) OVER (PARTITION BY [Employee ID]) AS EmpIdCnt,
        ROW_NUMBER() OVER (
            PARTITION BY [Employee ID], FirstName, LastName, StartDate, ExitDate,
                         Title, ADEmail, BusinessUnit, DepartmentType, [Survey Date],
                         [Training Date], [Training Program Name], [Training Cost]
            ORDER BY [Employee ID]
        ) AS ExactDupSeq
    FROM dbo.hr_data
)
SELECT
    CASE
        WHEN ExactDupSeq > 1 THEN 'Exact Duplicate Row (Safe to Quarantine)'
        WHEN EmpIdCnt > 1    THEN 'Same Employee ID - Conflicting Attributes (Review!)'
        ELSE 'Unique Employee ID'
    END AS DuplicateCategory,
    COUNT(*) AS RowCount
FROM DupCheck
GROUP BY
    CASE
        WHEN ExactDupSeq > 1 THEN 'Exact Duplicate Row (Safe to Quarantine)'
        WHEN EmpIdCnt > 1    THEN 'Same Employee ID - Conflicting Attributes (Review!)'
        ELSE 'Unique Employee ID'
    END;

-- Inspect any Employee IDs that appear with DIFFERENT attribute values
WITH ConflictingIDs AS (
    SELECT
        [Employee ID],
        COUNT(*) AS TotalRows,
        COUNT(DISTINCT CONCAT(ISNULL(FirstName,''), '|', ISNULL(LastName,''), '|',
                              ISNULL(CAST(StartDate AS NVARCHAR(50)),''), '|',
                              ISNULL(CAST(ExitDate AS NVARCHAR(50)),''), '|',
                              ISNULL(DepartmentType,''), '|',
                              ISNULL([Training Program Name],''))) AS DistinctSignatures
    FROM dbo.hr_data
    GROUP BY [Employee ID]
    HAVING COUNT(*) > 1
)
SELECT *
FROM ConflictingIDs
WHERE DistinctSignatures > 1
ORDER BY TotalRows DESC;
GO

/* ----------------------------------------------------------------------------
   2.2 True Duplicate vs. Likely Rehire Check (Composite Key: Name + DOB)
       Uses LAG(ExitDate) to check tenure overlap across distinct Employee IDs.
   ---------------------------------------------------------------------------- */
WITH ParsedEmp AS (
    SELECT DISTINCT
        [Employee ID],
        LTRIM(RTRIM(FirstName)) + ' ' + LTRIM(RTRIM(LastName)) AS FullName,
        ADEmail,
        DOB AS DOB_Raw,
        COALESCE(
            TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, REPLACE(CAST(DOB AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 23)
        ) AS DOB_Parsed,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 23)
        ) AS StartDate_Parsed,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 23)
        ) AS ExitDate_Parsed
    FROM dbo.hr_data
),
NameDobRanked AS (
    SELECT
        *,
        COUNT(*) OVER (PARTITION BY FullName, DOB_Parsed) AS MatchCnt,
        ROW_NUMBER() OVER (PARTITION BY FullName, DOB_Parsed ORDER BY StartDate_Parsed, [Employee ID]) AS rn,
        LAG(ExitDate_Parsed) OVER (PARTITION BY FullName, DOB_Parsed ORDER BY StartDate_Parsed, [Employee ID]) AS PrevExitDate
    FROM ParsedEmp
    WHERE DOB_Parsed IS NOT NULL
)
SELECT
    [Employee ID],
    FullName,
    ADEmail,
    DOB_Parsed,
    StartDate_Parsed,
    ExitDate_Parsed,
    PrevExitDate,
    CASE
        WHEN rn = 1 THEN 'Baseline Record'
        WHEN PrevExitDate IS NULL OR StartDate_Parsed <= PrevExitDate
             THEN 'Overlap / True Duplicate (Manual Review)'
        ELSE 'Likely Rehire (Keep Both Tenures)'
    END AS RecordClassification
FROM NameDobRanked
WHERE MatchCnt > 1
ORDER BY FullName, DOB_Parsed, StartDate_Parsed;
GO

/* ----------------------------------------------------------------------------
   2.3 Email Uniqueness & Identity Collision Audit
       Flags shared emails across different Employee IDs (known Kaggle anomaly).
   ---------------------------------------------------------------------------- */
WITH DistinctEmpEmail AS (
    SELECT DISTINCT
        [Employee ID],
        LOWER(LTRIM(RTRIM(ADEmail))) AS EmailClean,
        FirstName,
        LastName,
        EmployeeStatus,
        StartDate,
        ExitDate
    FROM dbo.hr_data
)
SELECT
    d.EmailClean,
    COUNT(*) OVER (PARTITION BY d.EmailClean) AS SharedByEmployeeIDs,
    d.[Employee ID],
    d.FirstName,
    d.LastName,
    d.EmployeeStatus,
    d.StartDate,
    d.ExitDate
FROM DistinctEmpEmail d
WHERE d.EmailClean IN (
    SELECT EmailClean
    FROM DistinctEmpEmail
    WHERE EmailClean IS NOT NULL AND EmailClean <> ''
    GROUP BY EmailClean
    HAVING COUNT(DISTINCT [Employee ID]) > 1
)
ORDER BY d.EmailClean, d.[Employee ID];
GO

/* ----------------------------------------------------------------------------
   2.4 Organizational Hierarchy & Supervisor Orphan Checks
       (A) Supervisors not found in employee directory (Name-based lookup)
       (B) Self-supervision anomalies
       (C) Department -> BusinessUnit / Division mapping consistency
   ---------------------------------------------------------------------------- */
WITH EmpNames AS (
    SELECT DISTINCT
        [Employee ID],
        LOWER(LTRIM(RTRIM(FirstName)) + ' ' + LTRIM(RTRIM(LastName))) AS EmpFullName,
        LOWER(LTRIM(RTRIM(Supervisor))) AS SupervisorClean,
        Supervisor,
        DepartmentType,
        BusinessUnit,
        Division
    FROM dbo.hr_data
)
SELECT
    e.[Employee ID],
    e.EmpFullName,
    e.Supervisor,
    CASE
        WHEN e.SupervisorClean IS NULL OR e.SupervisorClean = '' THEN 'Missing Supervisor'
        WHEN e.EmpFullName = e.SupervisorClean                   THEN 'Self-Supervising'
        ELSE 'Orphan Supervisor (Not in Employee Roster)'
    END AS HierarchyIssue
FROM EmpNames e
WHERE e.SupervisorClean IS NULL
   OR e.SupervisorClean = ''
   OR e.EmpFullName = e.SupervisorClean
   OR NOT EXISTS (
       SELECT 1 FROM EmpNames s WHERE s.EmpFullName = e.SupervisorClean
   );

-- Summary count of Orphan Supervisors (note: synthetic datasets often generate random names)
WITH EmpNames AS (
    SELECT DISTINCT
        [Employee ID],
        LOWER(LTRIM(RTRIM(FirstName)) + ' ' + LTRIM(RTRIM(LastName))) AS EmpFullName,
        LOWER(LTRIM(RTRIM(Supervisor))) AS SupervisorClean
    FROM dbo.hr_data
)
SELECT
    COUNT(*) AS DistinctEmployees,
    SUM(CASE WHEN e.EmpFullName = e.SupervisorClean THEN 1 ELSE 0 END) AS SelfSupervisingCnt,
    SUM(CASE WHEN e.SupervisorClean IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM EmpNames s WHERE s.EmpFullName = e.SupervisorClean)
             THEN 1 ELSE 0 END) AS OrphanSupervisorCnt
FROM EmpNames e;

-- Check DepartmentType x BusinessUnit & Division fan-out (1 Dept spanning multiple BUs)
SELECT
    LTRIM(RTRIM(DepartmentType)) AS DepartmentType,
    COUNT(DISTINCT LTRIM(RTRIM(BusinessUnit))) AS DistinctBusinessUnits,
    COUNT(DISTINCT LTRIM(RTRIM(Division)))     AS DistinctDivisions,
    COUNT(DISTINCT [Employee ID])              AS Employees
FROM dbo.hr_data
GROUP BY LTRIM(RTRIM(DepartmentType))
ORDER BY Employees DESC;
GO

/* ----------------------------------------------------------------------------
   2.5 Date Ambiguity (DD/MM vs MM/DD) & Chronology Contradictions
   ---------------------------------------------------------------------------- */
-- Check if any date strings contain slash/dash numeric ambiguity (both parts <= 12)
WITH RawDateStrings AS (
    SELECT 'StartDate' AS Col, CAST(StartDate AS NVARCHAR(50)) AS Val FROM dbo.hr_data
    UNION ALL SELECT 'ExitDate',      CAST(ExitDate AS NVARCHAR(50))      FROM dbo.hr_data
    UNION ALL SELECT 'DOB',           CAST(DOB AS NVARCHAR(50))           FROM dbo.hr_data
    UNION ALL SELECT 'Survey Date',   CAST([Survey Date] AS NVARCHAR(50)) FROM dbo.hr_data
    UNION ALL SELECT 'Training Date', CAST([Training Date] AS NVARCHAR(50)) FROM dbo.hr_data
)
SELECT
    Col,
    COUNT(*) AS TotalNonBlank,
    SUM(CASE
        WHEN Val LIKE '[0-9][0-9]/[0-9][0-9]/[0-9][0-9][0-9][0-9]'
          OR Val LIKE '[0-9]/[0-9][0-9]/[0-9][0-9][0-9][0-9]'
          OR Val LIKE '[0-9][0-9]-[0-9][0-9]-[0-9][0-9][0-9][0-9]'
        THEN CASE
            WHEN TRY_CAST(PARSENAME(REPLACE(REPLACE(Val, '/', '.'), '-', '.'), 3) AS INT) <= 12
             AND TRY_CAST(PARSENAME(REPLACE(REPLACE(Val, '/', '.'), '-', '.'), 2) AS INT) <= 12
             AND TRY_CAST(PARSENAME(REPLACE(REPLACE(Val, '/', '.'), '-', '.'), 3) AS INT)
                 <> TRY_CAST(PARSENAME(REPLACE(REPLACE(Val, '/', '.'), '-', '.'), 2) AS INT)
            THEN 1 ELSE 0 END
        ELSE 0 END) AS Ambiguous_DDMM_MMDD_Cnt,
    SUM(CASE WHEN Val LIKE '%[A-Za-z]%' THEN 1 ELSE 0 END) AS AlphaMonthFormatCnt,
    SUM(CASE WHEN Val LIKE '%-%' AND Val NOT LIKE '%[A-Za-z]%' THEN 1 ELSE 0 END) AS NumericDashFormatCnt
FROM RawDateStrings
WHERE Val IS NOT NULL AND LTRIM(RTRIM(Val)) <> ''
GROUP BY Col;

-- Chronology & Lifecycle Contradictions
WITH DatesParsed AS (
    SELECT
        [Employee ID],
        LTRIM(RTRIM(EmployeeStatus))  AS EmployeeStatus,
        LTRIM(RTRIM(TerminationType)) AS TerminationType,
        NULLIF(LTRIM(RTRIM(TerminationDescription)), '') AS TerminationDescription,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 23)
        ) AS StartDt,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 23)
        ) AS ExitDt,
        COALESCE(
            TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, REPLACE(CAST(DOB AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 23)
        ) AS DOBDt,
        COALESCE(
            TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, REPLACE(CAST([Survey Date] AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 23)
        ) AS SurveyDt,
        COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 23)
        ) AS TrainingDt
    FROM dbo.hr_data
)
SELECT
    SUM(CASE WHEN EmployeeStatus = 'Active' AND ExitDt IS NOT NULL THEN 1 ELSE 0 END)
        AS ActiveWithExitDate,
    SUM(CASE WHEN EmployeeStatus LIKE '%Terminated%' AND ExitDt IS NULL THEN 1 ELSE 0 END)
        AS TerminatedMissingExitDate,
    SUM(CASE WHEN EmployeeStatus = 'Active' AND TerminationType NOT IN ('Unk', 'Unknown', '') AND TerminationType IS NOT NULL THEN 1 ELSE 0 END)
        AS ActiveWithTermType,
    SUM(CASE WHEN EmployeeStatus = 'Active' AND TerminationDescription IS NOT NULL THEN 1 ELSE 0 END)
        AS ActiveWithTermDescription,
    SUM(CASE WHEN ExitDt IS NOT NULL AND TerminationType IN ('Unk', 'Unknown', '') THEN 1 ELSE 0 END)
        AS ExitDateWithUnkTermType,
    SUM(CASE WHEN ExitDt IS NOT NULL AND StartDt IS NOT NULL AND ExitDt < StartDt THEN 1 ELSE 0 END)
        AS ExitBeforeStart,
    SUM(CASE WHEN DOBDt IS NOT NULL AND StartDt IS NOT NULL
              AND (DATEDIFF(YEAR, DOBDt, StartDt) < 16 OR DATEDIFF(YEAR, DOBDt, StartDt) > 75) THEN 1 ELSE 0 END)
        AS UnrealisticHireAge,
    SUM(CASE WHEN SurveyDt IS NOT NULL AND StartDt IS NOT NULL AND SurveyDt < StartDt THEN 1 ELSE 0 END)
        AS SurveyBeforeStartDate,
    SUM(CASE WHEN TrainingDt IS NOT NULL AND StartDt IS NOT NULL AND TrainingDt < StartDt THEN 1 ELSE 0 END)
        AS TrainingBeforeStartDate
FROM DatesParsed;
GO

/* ----------------------------------------------------------------------------
   2.6 Systematic Missingness Pattern Check (By Department & Hire Year)
       Distinguishes random blanks from migration/system cutover gaps.
   ---------------------------------------------------------------------------- */
WITH Base AS (
    SELECT
        LTRIM(RTRIM(DepartmentType)) AS DepartmentType,
        YEAR(COALESCE(
            TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 6),
            TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 106),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 105),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 103),
            TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 23)
        )) AS HireYear,
        EmployeeStatus,
        ExitDate,
        TerminationDescription,
        [Training Cost]
    FROM dbo.hr_data
)
SELECT
    DepartmentType,
    HireYear,
    COUNT(*) AS RowCnt,
    SUM(CASE WHEN ExitDate IS NULL OR LTRIM(RTRIM(CAST(ExitDate AS NVARCHAR(50)))) = '' THEN 1 ELSE 0 END) AS MissingExitDateCnt,
    SUM(CASE WHEN TerminationDescription IS NULL OR LTRIM(RTRIM(TerminationDescription)) = '' THEN 1 ELSE 0 END) AS MissingTermDescCnt,
    CAST(100.0 * SUM(CASE WHEN EmployeeStatus LIKE '%Terminated%'
                           AND (TerminationDescription IS NULL OR LTRIM(RTRIM(TerminationDescription)) = '')
                          THEN 1 ELSE 0 END)
         / NULLIF(SUM(CASE WHEN EmployeeStatus LIKE '%Terminated%' THEN 1 ELSE 0 END), 0) AS DECIMAL(5, 2)) AS TermDescMissingPct_AmongTerminated
FROM Base
GROUP BY DepartmentType, HireYear
HAVING COUNT(*) >= 5
ORDER BY DepartmentType, HireYear;
GO

/* ----------------------------------------------------------------------------
   2.7 Numeric Out-of-Range, Text Normalization & Free-Text Artifacts
   ---------------------------------------------------------------------------- */
SELECT
    SUM(CASE WHEN TRY_CAST([Current Employee Rating] AS INT) NOT BETWEEN 1 AND 5 THEN 1 ELSE 0 END) AS BadRating_Out1to5,
    SUM(CASE WHEN TRY_CAST([Engagement Score] AS INT)        NOT BETWEEN 1 AND 5 THEN 1 ELSE 0 END) AS BadEngagement_Out1to5,
    SUM(CASE WHEN TRY_CAST([Satisfaction Score] AS INT)      NOT BETWEEN 1 AND 5 THEN 1 ELSE 0 END) AS BadSatisfaction_Out1to5,
    SUM(CASE WHEN TRY_CAST([Work-Life Balance Score] AS INT) NOT BETWEEN 1 AND 5 THEN 1 ELSE 0 END) AS BadWLB_Out1to5,
    SUM(CASE WHEN TRY_CAST([Training Duration (Days)] AS DECIMAL(10,2)) <= 0 THEN 1 ELSE 0 END)     AS NonPositiveTrainingDays,
    SUM(CASE WHEN TRY_CAST([Training Cost] AS DECIMAL(12,2)) <= 0 THEN 1 ELSE 0 END)                AS NonPositiveTrainingCost,
    SUM(CASE WHEN TerminationDescription LIKE '%<%>% ' OR TerminationDescription LIKE '%<br%'
               OR TerminationDescription LIKE '%;%'   OR TerminationDescription LIKE '%|%'
             THEN 1 ELSE 0 END)                                                                      AS FreeTextHtmlOrDelimNoise
FROM dbo.hr_data;

-- Detect Title / DepartmentType collisions caused only by whitespace or casing
SELECT
    'Title' AS Col,
    LOWER(LTRIM(RTRIM(Title))) AS NormalizedValue,
    COUNT(DISTINCT Title)      AS RawVariants,
    STRING_AGG(VariantVal, ' | ') WITHIN GROUP (ORDER BY VariantVal) AS VariantsSample
FROM (SELECT DISTINCT Title, '[' + Title + ']' AS VariantVal FROM dbo.hr_data) t
GROUP BY LOWER(LTRIM(RTRIM(Title)))
HAVING COUNT(DISTINCT Title) > 1
UNION ALL
SELECT
    'DepartmentType',
    LOWER(LTRIM(RTRIM(DepartmentType))),
    COUNT(DISTINCT DepartmentType),
    STRING_AGG(VariantVal, ' | ') WITHIN GROUP (ORDER BY VariantVal)
FROM (SELECT DISTINCT DepartmentType, '[' + DepartmentType + ']' AS VariantVal FROM dbo.hr_data) d
GROUP BY LOWER(LTRIM(RTRIM(DepartmentType)))
HAVING COUNT(DISTINCT DepartmentType) > 1;
GO

/* ----------------------------------------------------------------------------
   2.8 Audit Exception Summary (Draft Data Quality Log for HRIS Escalation)
   ---------------------------------------------------------------------------- */
WITH RawMetrics AS (
    SELECT
        COUNT(*) AS TotalRows,
        COUNT(*) - COUNT(DISTINCT [Employee ID]) AS DupRows,
        SUM(CASE WHEN LTRIM(RTRIM(EmployeeStatus)) = 'Active'
                  AND NULLIF(LTRIM(RTRIM(CAST(ExitDate AS NVARCHAR(50)))), '') IS NOT NULL THEN 1 ELSE 0 END) AS StatusExitConflict,
        SUM(CASE WHEN LTRIM(RTRIM(EmployeeStatus)) LIKE '%Terminated%'
                  AND NULLIF(LTRIM(RTRIM(CAST(ExitDate AS NVARCHAR(50)))), '') IS NULL THEN 1 ELSE 0 END) AS TermNoExitDate,
        SUM(CASE WHEN TRY_CAST([Training Cost] AS DECIMAL(12,2)) <= 0 THEN 1 ELSE 0 END) AS ZeroNegCost
    FROM dbo.hr_data
)
SELECT IssueCategory, Severity, AffectedRows,
       CAST(100.0 * AffectedRows / NULLIF(TotalRows, 0) AS DECIMAL(5,2)) AS PctOfRaw,
       RecommendedAction
FROM RawMetrics
CROSS APPLY (VALUES
    ('Duplicate Employee ID rows',         'High',   DupRows,            'Quarantine in vw_hr_quarantine; keep 1 deterministic row per Employee ID'),
    ('Active status with ExitDate',        'High',   StatusExitConflict, 'Flag STATUS_EXIT_CONFLICT; verify with HRIS (Workday/SAP status sync)'),
    ('Terminated status missing ExitDate', 'High',   TermNoExitDate,     'Flag TERM_NO_EXITDATE; exclude from time-window attrition denominator check'),
    ('Non-positive Training Cost',         'Medium', ZeroNegCost,        'Flag INVALID_TRAINING_COST; confirm whether free internal session or missing fee')
) v(IssueCategory, Severity, AffectedRows, RecommendedAction);
GO
