-- Requires patches 187 and 191.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1,
 @Priorities nvarchar(max)=NULL,@EndDates nvarchar(max)=NULL,@StartDates nvarchar(max)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT d.DocumentID,d.Description,d.StartsOn,d.EndsOn,d.Status INTO #Filtered
 FROM dbo.CommerceGiftDocuments d WHERE (@Search IS NULL OR CHARINDEX(@Search,Description)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR Status IN (SELECT value FROM OPENJSON(@Statuses)))

 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Priorities)) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRules r JOIN OPENJSON(@Priorities) selected ON r.Priority=TRY_CONVERT(int,selected.value)
  WHERE r.DocumentID=d.DocumentID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@EndDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@EndDates) selected WHERE (selected.value='NONE' AND d.EndsOn IS NULL) OR d.EndsOn=TRY_CONVERT(date,selected.value,23)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@StartDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@StartDates) selected WHERE d.StartsOn=TRY_CONVERT(date,selected.value,23)));

 SELECT f.*,COUNT(*) OVER() Total,
 (SELECT STRING_AGG(CONVERT(varchar(max),x.Priority),',') WITHIN GROUP(ORDER BY x.Priority)
  FROM (SELECT DISTINCT Priority FROM dbo.CommerceGiftRules r WHERE r.DocumentID=f.DocumentID) x) Priorities
 FROM #Filtered f
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Descending=0 THEN DocumentID END,DocumentID DESC OFFSET (@Page-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
 IF @Priorities IS NOT NULL OR @EndDates IS NOT NULL OR @StartDates IS NOT NULL
 BEGIN
  SELECT COUNT(*) Total FROM #Filtered;
  SELECT DISTINCT Priority FROM dbo.CommerceGiftRules ORDER BY Priority;
  SELECT DISTINCT CONVERT(varchar(10),EndsOn,23) EndDate FROM dbo.CommerceGiftDocuments ORDER BY EndDate DESC;
  SELECT DISTINCT CONVERT(varchar(10),StartsOn,23) StartDate FROM dbo.CommerceGiftDocuments ORDER BY StartDate DESC;
 END;

END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1,
 @Priorities nvarchar(max)=NULL,@EndDates nvarchar(max)=NULL,@StartDates nvarchar(max)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT d.DocumentID,d.Description,d.StartsOn,d.EndsOn,d.Status INTO #Filtered
 FROM dbo.CommerceDiscountDocuments d WHERE (@Search IS NULL OR CHARINDEX(@Search,Description)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR Status IN (SELECT value FROM OPENJSON(@Statuses)))

 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Priorities)) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRules r JOIN OPENJSON(@Priorities) selected ON r.Priority=TRY_CONVERT(int,selected.value)
  WHERE r.DocumentID=d.DocumentID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@EndDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@EndDates) selected WHERE (selected.value='NONE' AND d.EndsOn IS NULL) OR d.EndsOn=TRY_CONVERT(date,selected.value,23)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@StartDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@StartDates) selected WHERE d.StartsOn=TRY_CONVERT(date,selected.value,23)));

 SELECT f.*,COUNT(*) OVER() Total,
 (SELECT STRING_AGG(CONVERT(varchar(max),x.Priority),',') WITHIN GROUP(ORDER BY x.Priority)
  FROM (SELECT DISTINCT Priority FROM dbo.CommerceDiscountRules r WHERE r.DocumentID=f.DocumentID) x) Priorities
 FROM #Filtered f
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Descending=0 THEN DocumentID END,DocumentID DESC OFFSET (@Page-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
 IF @Priorities IS NOT NULL OR @EndDates IS NOT NULL OR @StartDates IS NOT NULL
 BEGIN
  SELECT COUNT(*) Total FROM #Filtered;
  SELECT DISTINCT Priority FROM dbo.CommerceDiscountRules ORDER BY Priority;
  SELECT DISTINCT CONVERT(varchar(10),EndsOn,23) EndDate FROM dbo.CommerceDiscountDocuments ORDER BY EndDate DESC;
  SELECT DISTINCT CONVERT(varchar(10),StartsOn,23) StartDate FROM dbo.CommerceDiscountDocuments ORDER BY StartDate DESC;
 END;

END;
GO
