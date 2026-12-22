/* ============================================================================
   PROJECT:  HR Workforce Analytics Pipeline (SQL Server -> Power BI)
   FILE:     01_data_profiling.sql
   LAYER:    Layer 1 - Automated Data Profiling (READ-ONLY)
   DATABASE: Kaggle_HR
   SOURCE:   dbo.hr_data  (Raw Kaggle CSV: Messy_HR_Dataset_Detailed.csv)
   PURPOSE:  Inspect table structure, row/key control totals, NULL/blank rates,
             hidden whitespace/encoding characters, date formats, numeric
             ranges, and categorical cardinalities WITHOUT modifying raw data.

   QUICK CHECK BEFORE RUNNING:
   If SSMS Flat File Import altered punctuation/spaces in column names
   (e.g. [Unnamed_0] instead of [Unnamed: 0], or [Training Duration(Days)]
   without a space), check Section 1.2 output first and adjust brackets.
   ============================================================================ */

USE Kaggle_HR;
GO

/* ----------------------------------------------------------------------------
   1.1 Control Totals: Raw Row Count vs. Unique Employee IDs
       Expected raw dataset baseline: ~3,150 rows / ~3,000 unique Employee IDs
   ---------------------------------------------------------------------------- */
SELECT
    'dbo.hr_data'                          AS TableName,
    COUNT(*)                               AS TotalRawRows,
    COUNT([Employee ID])                   AS NonNullEmployeeIDs,
    COUNT(DISTINCT [Employee ID])          AS DistinctEmployeeIDs,
    COUNT(*) - COUNT(DISTINCT [Employee ID]) AS ExtraRows_PotentialDupes,
    COUNT(DISTINCT [ADEmail])              AS DistinctEmails
FROM dbo.hr_data;
GO

/* ----------------------------------------------------------------------------
   1.2 Schema Inventory (Column Count, Ordinal Position, Data Types, Nullability)
       Confirm exact imported column names (especially spaces/colons) and spot
       type downgrades or leading-zero risks (e.g. LocationCode imported as INT).
   ---------------------------------------------------------------------------- */
SELECT
    ORDINAL_POSITION,
    COLUMN_NAME,
    DATA_TYPE,
    CHARACTER_MAXIMUM_LENGTH,
    NUMERIC_PRECISION,
    NUMERIC_SCALE,
    IS_NULLABLE
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = 'dbo'
  AND TABLE_NAME   = 'hr_data'
ORDER BY ORDINAL_POSITION;

SELECT COUNT(*) AS TotalColumnCount
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = 'dbo'
  AND TABLE_NAME   = 'hr_data';
GO

/* ----------------------------------------------------------------------------
   1.3 Automated Column-by-Column Null, Blank, & Whitespace Profiler
       Dynamically profiles ALL columns in dbo.hr_data regardless of name tweaks.
   ---------------------------------------------------------------------------- */
IF OBJECT_ID('tempdb..#ProfileResults') IS NOT NULL
    DROP TABLE #ProfileResults;

CREATE TABLE #ProfileResults (
    OrdinalPos          INT,
    ColumnName          NVARCHAR(128),
    DataType            NVARCHAR(64),
    TotalRows           INT,
    NullCount           INT,
    EmptyOrSpaceCount   INT,
    LiteralNACount      INT,   -- 'NULL', 'N/A', 'NA', 'Unk', 'Unknown'
    MissingTotalPct     DECIMAL(6, 2),
    DistinctNonNullCnt  INT,
    MinLen              INT,
    MaxLen              INT
);

DECLARE @sql NVARCHAR(MAX) = N'';
DECLARE @col NVARCHAR(128);
DECLARE @typ NVARCHAR(64);
DECLARE @ord INT;

DECLARE col_cursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT
        c.column_id,
        c.name,
        t.name
    FROM sys.columns c
    INNER JOIN sys.types t
        ON c.user_type_id = t.user_type_id
    WHERE c.object_id = OBJECT_ID('dbo.hr_data')
      AND t.name NOT IN ('image', 'text', 'ntext', 'xml', 'binary', 'varbinary', 'timestamp')
    ORDER BY c.column_id;

OPEN col_cursor;
FETCH NEXT FROM col_cursor INTO @ord, @col, @typ;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'
    INSERT INTO #ProfileResults
    SELECT
        @pOrd,
        @pCol,
        @pTyp,
        COUNT(*),
        SUM(CASE WHEN ' + QUOTENAME(@col) + N' IS NULL THEN 1 ELSE 0 END),
        SUM(CASE WHEN ' + QUOTENAME(@col) + N' IS NOT NULL
                  AND LTRIM(RTRIM(CAST(' + QUOTENAME(@col) + N' AS NVARCHAR(MAX)))) = ''''
                 THEN 1 ELSE 0 END),
        SUM(CASE WHEN UPPER(LTRIM(RTRIM(CAST(' + QUOTENAME(@col) + N' AS NVARCHAR(MAX)))))
                      IN (''NULL'', ''N/A'', ''NA'', ''NONE'', ''UNK'', ''UNKNOWN'')
                 THEN 1 ELSE 0 END),
        CAST(100.0 * SUM(CASE
                WHEN ' + QUOTENAME(@col) + N' IS NULL
                  OR LTRIM(RTRIM(CAST(' + QUOTENAME(@col) + N' AS NVARCHAR(MAX)))) = ''''
                  OR UPPER(LTRIM(RTRIM(CAST(' + QUOTENAME(@col) + N' AS NVARCHAR(MAX)))))
                     IN (''NULL'', ''N/A'', ''NA'', ''NONE'', ''UNK'', ''UNKNOWN'')
                THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0) AS DECIMAL(6, 2)),
        COUNT(DISTINCT ' + QUOTENAME(@col) + N'),
        MIN(CASE WHEN ' + QUOTENAME(@col) + N' IS NOT NULL
                 THEN LEN(CAST(' + QUOTENAME(@col) + N' AS NVARCHAR(MAX))) END),
        MAX(CASE WHEN ' + QUOTENAME(@col) + N' IS NOT NULL
                 THEN LEN(CAST(' + QUOTENAME(@col) + N' AS NVARCHAR(MAX))) END)
    FROM dbo.hr_data;';

    EXEC sp_executesql
        @sql,
        N'@pOrd INT, @pCol NVARCHAR(128), @pTyp NVARCHAR(64)',
        @pOrd = @ord, @pCol = @col, @pTyp = @typ;

    FETCH NEXT FROM col_cursor INTO @ord, @col, @typ;
END

CLOSE col_cursor;
DEALLOCATE col_cursor;

SELECT *
FROM #ProfileResults
ORDER BY MissingTotalPct DESC, OrdinalPos;
GO

/* ----------------------------------------------------------------------------
   1.4 Hidden Characters & Leading/Trailing Space Audit (All Text Columns)
       Checks: leading spaces, trailing spaces (DATALENGTH-safe), NBSP (160),
       full-width space (12288), Tab (9), LF (10), CR (13).
   ---------------------------------------------------------------------------- */
IF OBJECT_ID('tempdb..#HiddenCharResults') IS NOT NULL
    DROP TABLE #HiddenCharResults;

CREATE TABLE #HiddenCharResults (
    ColumnName          NVARCHAR(128),
    LeadingSpaceCnt     INT,
    TrailingSpaceCnt    INT,
    NBSP_160_Cnt        INT,
    FullWidthSpace_Cnt  INT,
    Tab_9_Cnt           INT,
    LineBreak_10_13_Cnt INT
);

DECLARE @hsql NVARCHAR(MAX);
DECLARE @hcol NVARCHAR(128);

DECLARE txt_cursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT c.name
    FROM sys.columns c
    INNER JOIN sys.types t
        ON c.user_type_id = t.user_type_id
    WHERE c.object_id = OBJECT_ID('dbo.hr_data')
      AND t.name IN ('char', 'varchar', 'nchar', 'nvarchar')
    ORDER BY c.column_id;

OPEN txt_cursor;
FETCH NEXT FROM txt_cursor INTO @hcol;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @hsql = N'
    INSERT INTO #HiddenCharResults
    SELECT
        @pCol,
        SUM(CASE WHEN DATALENGTH(LTRIM(CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX))))
                    < DATALENGTH(CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)))
                 THEN 1 ELSE 0 END),
        SUM(CASE WHEN DATALENGTH(RTRIM(CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX))))
                    < DATALENGTH(CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)))
                 THEN 1 ELSE 0 END),
        SUM(CASE WHEN CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)) LIKE N''%'' + NCHAR(160)   + N''%'' THEN 1 ELSE 0 END),
        SUM(CASE WHEN CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)) LIKE N''%'' + NCHAR(12288) + N''%'' THEN 1 ELSE 0 END),
        SUM(CASE WHEN CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)) LIKE N''%'' + NCHAR(9)     + N''%'' THEN 1 ELSE 0 END),
        SUM(CASE WHEN CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)) LIKE N''%'' + NCHAR(10)    + N''%''
                   OR CAST(' + QUOTENAME(@hcol) + N' AS NVARCHAR(MAX)) LIKE N''%'' + NCHAR(13)    + N''%'' THEN 1 ELSE 0 END)
    FROM dbo.hr_data
    WHERE ' + QUOTENAME(@hcol) + N' IS NOT NULL;';

    EXEC sp_executesql @hsql, N'@pCol NVARCHAR(128)', @pCol = @hcol;
    FETCH NEXT FROM txt_cursor INTO @hcol;
END

CLOSE txt_cursor;
DEALLOCATE txt_cursor;

SELECT *
FROM #HiddenCharResults
WHERE LeadingSpaceCnt     > 0
   OR TrailingSpaceCnt    > 0
   OR NBSP_160_Cnt        > 0
   OR FullWidthSpace_Cnt  > 0
   OR Tab_9_Cnt           > 0
   OR LineBreak_10_13_Cnt > 0
ORDER BY ColumnName;
GO

/* ----------------------------------------------------------------------------
   1.5 Date Column Format & Range Profiling
       Inspect raw string examples and test safe parsing across dd-MMM-yy (6),
       dd-MMM-yyyy (106), dd-MM-yyyy (105), dd/MM/yyyy (103), MM/dd/yyyy (101),
       and ISO yyyy-MM-dd (23).
   ---------------------------------------------------------------------------- */
SELECT
    'StartDate' AS DateCol,
    COUNT(*) AS TotalRows,
    SUM(CASE WHEN StartDate IS NULL OR LTRIM(RTRIM(CAST(StartDate AS NVARCHAR(50)))) = '' THEN 1 ELSE 0 END) AS BlankOrNull,
    SUM(CASE WHEN COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 101),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 23)
    ) IS NULL AND NULLIF(LTRIM(RTRIM(CAST(StartDate AS NVARCHAR(50)))), '') IS NOT NULL THEN 1 ELSE 0 END) AS UnparseableCnt,
    MIN(COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 23)
    )) AS MinParsedDate,
    MAX(COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST(StartDate AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST(StartDate AS NVARCHAR(50)), 23)
    )) AS MaxParsedDate
FROM dbo.hr_data

UNION ALL
SELECT
    'ExitDate', COUNT(*),
    SUM(CASE WHEN ExitDate IS NULL OR LTRIM(RTRIM(CAST(ExitDate AS NVARCHAR(50)))) = '' THEN 1 ELSE 0 END),
    SUM(CASE WHEN COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 101),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 23)
    ) IS NULL AND NULLIF(LTRIM(RTRIM(CAST(ExitDate AS NVARCHAR(50)))), '') IS NOT NULL THEN 1 ELSE 0 END),
    MIN(COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 23)
    )),
    MAX(COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST(ExitDate AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST(ExitDate AS NVARCHAR(50)), 23)
    ))
FROM dbo.hr_data

UNION ALL
SELECT
    'DOB', COUNT(*),
    SUM(CASE WHEN DOB IS NULL OR LTRIM(RTRIM(CAST(DOB AS NVARCHAR(50)))) = '' THEN 1 ELSE 0 END),
    SUM(CASE WHEN COALESCE(
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, REPLACE(CAST(DOB AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, REPLACE(CAST(DOB AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 101),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 23)
    ) IS NULL AND NULLIF(LTRIM(RTRIM(CAST(DOB AS NVARCHAR(50)))), '') IS NOT NULL THEN 1 ELSE 0 END),
    MIN(COALESCE(
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, REPLACE(CAST(DOB AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 23)
    )),
    MAX(COALESCE(
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, REPLACE(CAST(DOB AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST(DOB AS NVARCHAR(50)), 23)
    ))
FROM dbo.hr_data

UNION ALL
SELECT
    'Survey Date', COUNT(*),
    SUM(CASE WHEN [Survey Date] IS NULL OR LTRIM(RTRIM(CAST([Survey Date] AS NVARCHAR(50)))) = '' THEN 1 ELSE 0 END),
    SUM(CASE WHEN COALESCE(
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, REPLACE(CAST([Survey Date] AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, REPLACE(CAST([Survey Date] AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 101),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 23)
    ) IS NULL AND NULLIF(LTRIM(RTRIM(CAST([Survey Date] AS NVARCHAR(50)))), '') IS NOT NULL THEN 1 ELSE 0 END),
    MIN(COALESCE(
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, REPLACE(CAST([Survey Date] AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 23)
    )),
    MAX(COALESCE(
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, REPLACE(CAST([Survey Date] AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST([Survey Date] AS NVARCHAR(50)), 23)
    ))
FROM dbo.hr_data

UNION ALL
SELECT
    'Training Date', COUNT(*),
    SUM(CASE WHEN [Training Date] IS NULL OR LTRIM(RTRIM(CAST([Training Date] AS NVARCHAR(50)))) = '' THEN 1 ELSE 0 END),
    SUM(CASE WHEN COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 101),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 23)
    ) IS NULL AND NULLIF(LTRIM(RTRIM(CAST([Training Date] AS NVARCHAR(50)))), '') IS NOT NULL THEN 1 ELSE 0 END),
    MIN(COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 23)
    )),
    MAX(COALESCE(
        TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 6),
        TRY_CONVERT(DATE, REPLACE(CAST([Training Date] AS NVARCHAR(50)), '-', ' '), 106),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 105),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 103),
        TRY_CONVERT(DATE, CAST([Training Date] AS NVARCHAR(50)), 23)
    ))
FROM dbo.hr_data;

-- Sample raw string patterns from each date column (spot DD/MM vs MM/DD mix)
SELECT TOP (10)
    StartDate,
    ExitDate,
    DOB,
    [Survey Date],
    [Training Date]
FROM dbo.hr_data
WHERE ExitDate IS NOT NULL;
GO

/* ----------------------------------------------------------------------------
   1.6 Numeric Distribution & Percentile Profiling
       Separate CTE for PERCENTILE_CONT (SQL Server forbids mixing window
       percentiles with GROUP BY aggregates in the same SELECT).
   ---------------------------------------------------------------------------- */
WITH NumericBase AS (
    SELECT 'Current Employee Rating' AS Metric, TRY_CAST([Current Employee Rating] AS DECIMAL(18,4)) AS Val FROM dbo.hr_data
    UNION ALL SELECT 'Engagement Score',        TRY_CAST([Engagement Score]        AS DECIMAL(18,4)) FROM dbo.hr_data
    UNION ALL SELECT 'Satisfaction Score',      TRY_CAST([Satisfaction Score]      AS DECIMAL(18,4)) FROM dbo.hr_data
    UNION ALL SELECT 'Work-Life Balance Score', TRY_CAST([Work-Life Balance Score] AS DECIMAL(18,4)) FROM dbo.hr_data
    UNION ALL SELECT 'Training Duration (Days)',TRY_CAST([Training Duration (Days)] AS DECIMAL(18,4)) FROM dbo.hr_data
    UNION ALL SELECT 'Training Cost',           TRY_CAST([Training Cost]           AS DECIMAL(18,4)) FROM dbo.hr_data
),
Medians AS (
    SELECT DISTINCT
        Metric,
        CAST(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Val) OVER (PARTITION BY Metric) AS DECIMAL(18,2)) AS MedianVal
    FROM NumericBase
    WHERE Val IS NOT NULL
)
SELECT
    b.Metric,
    COUNT(*)                                       AS TotalRows,
    COUNT(b.Val)                                   AS ValidNumericCnt,
    COUNT(*) - COUNT(b.Val)                        AS NonNumericOrNullCnt,
    CAST(MIN(b.Val) AS DECIMAL(18,2))              AS MinVal,
    m.MedianVal,
    CAST(AVG(b.Val) AS DECIMAL(18,2))              AS MeanVal,
    CAST(MAX(b.Val) AS DECIMAL(18,2))              AS MaxVal,
    CAST(STDEV(b.Val) AS DECIMAL(18,2))            AS StdDevVal
FROM NumericBase b
LEFT JOIN Medians m ON b.Metric = m.Metric
GROUP BY b.Metric, m.MedianVal
ORDER BY b.Metric;
GO

/* ----------------------------------------------------------------------------
   1.7 Categorical Value Frequency Profiles
       Spot spelling drift, trailing spaces, case differences, and 'Unk' values.
   ---------------------------------------------------------------------------- */
SELECT 'EmployeeStatus' AS FieldName, EmployeeStatus AS FieldValue, COUNT(*) AS RowCnt FROM dbo.hr_data GROUP BY EmployeeStatus
UNION ALL SELECT 'EmployeeType',               EmployeeType,               COUNT(*) FROM dbo.hr_data GROUP BY EmployeeType
UNION ALL SELECT 'EmployeeClassificationType', EmployeeClassificationType, COUNT(*) FROM dbo.hr_data GROUP BY EmployeeClassificationType
UNION ALL SELECT 'PayZone',                    PayZone,                    COUNT(*) FROM dbo.hr_data GROUP BY PayZone
UNION ALL SELECT 'TerminationType',            TerminationType,            COUNT(*) FROM dbo.hr_data GROUP BY TerminationType
UNION ALL SELECT 'DepartmentType',             DepartmentType,             COUNT(*) FROM dbo.hr_data GROUP BY DepartmentType
UNION ALL SELECT 'GenderCode',                 GenderCode,                 COUNT(*) FROM dbo.hr_data GROUP BY GenderCode
UNION ALL SELECT 'RaceDesc',                   RaceDesc,                   COUNT(*) FROM dbo.hr_data GROUP BY RaceDesc
UNION ALL SELECT 'MaritalDesc',                MaritalDesc,                COUNT(*) FROM dbo.hr_data GROUP BY MaritalDesc
UNION ALL SELECT 'Performance Score',          [Performance Score],        COUNT(*) FROM dbo.hr_data GROUP BY [Performance Score]
UNION ALL SELECT 'Training Type',              [Training Type],            COUNT(*) FROM dbo.hr_data GROUP BY [Training Type]
UNION ALL SELECT 'Training Outcome',           [Training Outcome],         COUNT(*) FROM dbo.hr_data GROUP BY [Training Outcome]
ORDER BY FieldName, RowCnt DESC;
GO
