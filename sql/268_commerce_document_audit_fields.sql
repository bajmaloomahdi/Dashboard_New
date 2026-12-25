-- Updates the four read procedures last defined in patch 265.
ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT d.*,people.CreatedByFullName,people.ApprovedByFullName
 FROM dbo.CommerceDiscountDocuments d
 LEFT JOIN dbo.Users creator ON creator.UserID=d.CreatedBy
 LEFT JOIN dbo.Users approver ON approver.UserID=d.ApprovedBy
 CROSS APPLY (VALUES(
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(creator.FirstName),N''),NULLIF(TRIM(creator.LastName),N'')),N''),
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(approver.FirstName),N''),NULLIF(TRIM(approver.LastName),N'')),N'')
 )) people(CreatedByFullName,ApprovedByFullName)
 WHERE d.DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,
 (SELECT x.SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name FROM dbo.CommerceDiscountRuleSuppliers x JOIN dbo.CrmParties s ON s.PartyID=x.SupplierPartyID WHERE x.RuleID=r.RuleID ORDER BY x.SupplierPartyID FOR JSON PATH) RuleSuppliers,
  (SELECT x.ProvinceID,p.DisplayName FROM dbo.CommerceDiscountRuleProvinces x
   JOIN dbo.CrmProvinces p ON p.ProvinceID=x.ProvinceID WHERE x.RuleID=r.RuleID
   ORDER BY p.SortOrder,x.ProvinceID FOR JSON PATH) RuleProvinces,
 (SELECT x.BrandID,b.Name FROM dbo.CommerceDiscountRuleBrands x JOIN dbo.CrmBrands b ON b.BrandID=x.BrandID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleBrands,
 (SELECT x.ProductCategoryID,c.DisplayName FROM dbo.CommerceDiscountRuleCategories x JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleCategories,
 (SELECT x.ProductID,p.Name FROM dbo.CommerceDiscountRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID WHERE x.RuleID=r.RuleID FOR JSON PATH) Products,
 (SELECT PartyTypeID FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID FOR JSON PATH) Types,
 (SELECT ActivityID FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID FOR JSON PATH) Activities
 FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceDiscountModels m ON m.ModelID=v.ModelID
 WHERE r.DocumentID=@DocumentID ORDER BY r.Priority,r.RuleID;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1,
 @Priorities nvarchar(max)=NULL,@EndDates nvarchar(max)=NULL,@StartDates nvarchar(max)=NULL,
 @CreatedFrom date=NULL,@CreatedThrough date=NULL,@CreatedTime time(0)=NULL,
 @CreatedBySearch nvarchar(200)=NULL,@ApprovedFrom date=NULL,@ApprovedThrough date=NULL,@ApprovedTime time(0)=NULL,@ApprovedBySearch nvarchar(200)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SET @Search=NULLIF(TRIM(@Search),N'');
 SET @CreatedBySearch=NULLIF(TRIM(@CreatedBySearch),N'');
 SET @ApprovedBySearch=NULLIF(TRIM(@ApprovedBySearch),N'');
 SELECT d.DocumentID,d.Description,d.StartsOn,d.EndsOn,d.Status,d.CreatedAt,d.ApprovedAt,
  people.CreatedByFullName,people.ApprovedByFullName INTO #Filtered
 FROM dbo.CommerceDiscountDocuments d
 LEFT JOIN dbo.Users creator ON creator.UserID=d.CreatedBy
 LEFT JOIN dbo.Users approver ON approver.UserID=d.ApprovedBy
 CROSS APPLY (VALUES(
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(creator.FirstName),N''),NULLIF(TRIM(creator.LastName),N'')),N''),
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(approver.FirstName),N''),NULLIF(TRIM(approver.LastName),N'')),N'')
 )) people(CreatedByFullName,ApprovedByFullName)
 WHERE (@Search IS NULL OR CHARINDEX(@Search,d.Description)>0)
 AND (@CreatedFrom IS NULL OR d.CreatedAt>=@CreatedFrom)
 AND (@CreatedThrough IS NULL OR CONVERT(date,d.CreatedAt)<=@CreatedThrough)
 AND (@CreatedTime IS NULL OR CONVERT(char(8),d.CreatedAt,108)=CONVERT(char(8),@CreatedTime,108))
 AND (@CreatedBySearch IS NULL OR CHARINDEX(@CreatedBySearch,people.CreatedByFullName)>0)
 AND (@ApprovedFrom IS NULL OR d.ApprovedAt>=@ApprovedFrom)
 AND (@ApprovedThrough IS NULL OR CONVERT(date,d.ApprovedAt)<=@ApprovedThrough)
 AND (@ApprovedTime IS NULL OR CONVERT(char(8),d.ApprovedAt,108)=CONVERT(char(8),@ApprovedTime,108))
 AND (@ApprovedBySearch IS NULL OR CHARINDEX(@ApprovedBySearch,people.ApprovedByFullName)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR d.Status IN (SELECT value FROM OPENJSON(@Statuses)))

 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Priorities)) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRules r JOIN OPENJSON(@Priorities) selected ON r.Priority=TRY_CONVERT(int,selected.value)
  WHERE r.DocumentID=d.DocumentID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@EndDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@EndDates) selected WHERE (selected.value='NONE' AND d.EndsOn IS NULL) OR d.EndsOn=TRY_CONVERT(date,selected.value,23)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@StartDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@StartDates) selected WHERE d.StartsOn=TRY_CONVERT(date,selected.value,23)));

 SELECT f.DocumentID,f.Description,f.StartsOn,f.EndsOn,f.Status,COUNT(*) OVER() Total,
 (SELECT STRING_AGG(CONVERT(varchar(max),x.Priority),',') WITHIN GROUP(ORDER BY x.Priority)
  FROM (SELECT DISTINCT Priority FROM dbo.CommerceDiscountRules r WHERE r.DocumentID=f.DocumentID) x) Priorities,f.CreatedAt,f.CreatedByFullName,f.ApprovedAt,f.ApprovedByFullName
 FROM #Filtered f
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Sort='created' AND @Descending=0 THEN CreatedAt END,
 CASE WHEN @Sort='created' AND @Descending=1 THEN CreatedAt END DESC,
 CASE WHEN @Sort='createdTime' AND @Descending=0 THEN CONVERT(char(8),CreatedAt,108) END,
 CASE WHEN @Sort='createdTime' AND @Descending=1 THEN CONVERT(char(8),CreatedAt,108) END DESC,
 CASE WHEN @Sort='createdBy' AND @Descending=0 THEN CreatedByFullName END,
 CASE WHEN @Sort='createdBy' AND @Descending=1 THEN CreatedByFullName END DESC,
 CASE WHEN @Sort='approved' AND @Descending=0 THEN ApprovedAt END,
 CASE WHEN @Sort='approved' AND @Descending=1 THEN ApprovedAt END DESC,
 CASE WHEN @Sort='approvedTime' AND @Descending=0 THEN CONVERT(char(8),ApprovedAt,108) END,
 CASE WHEN @Sort='approvedTime' AND @Descending=1 THEN CONVERT(char(8),ApprovedAt,108) END DESC,
 CASE WHEN @Sort='approvedBy' AND @Descending=0 THEN ApprovedByFullName END,
 CASE WHEN @Sort='approvedBy' AND @Descending=1 THEN ApprovedByFullName END DESC,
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
ALTER PROCEDURE dbo.sp_GetCommerceGiftDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT d.*,people.CreatedByFullName,people.ApprovedByFullName
 FROM dbo.CommerceGiftDocuments d
 LEFT JOIN dbo.Users creator ON creator.UserID=d.CreatedBy
 LEFT JOIN dbo.Users approver ON approver.UserID=d.ApprovedBy
 CROSS APPLY (VALUES(
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(creator.FirstName),N''),NULLIF(TRIM(creator.LastName),N'')),N''),
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(approver.FirstName),N''),NULLIF(TRIM(approver.LastName),N'')),N'')
 )) people(CreatedByFullName,ApprovedByFullName)
 WHERE d.DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,COALESCE(p.Name,N'همان کالای خرید') GiftProductName,c.DisplayName CategoryName,pu.Name PurchaseUnit,gu.Name GiftUnit,
 (SELECT x.SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name FROM dbo.CommerceGiftRuleSuppliers x JOIN dbo.CrmParties s ON s.PartyID=x.SupplierPartyID WHERE x.RuleID=r.RuleID ORDER BY x.SupplierPartyID FOR JSON PATH) RuleSuppliers,
  (SELECT x.ProvinceID,p.DisplayName FROM dbo.CommerceGiftRuleProvinces x
   JOIN dbo.CrmProvinces p ON p.ProvinceID=x.ProvinceID WHERE x.RuleID=r.RuleID
   ORDER BY p.SortOrder,x.ProvinceID FOR JSON PATH) RuleProvinces,
 (SELECT x.BrandID,b.Name FROM dbo.CommerceGiftRuleBrands x JOIN dbo.CrmBrands b ON b.BrandID=x.BrandID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleBrands,
 (SELECT x.ProductCategoryID,c.DisplayName FROM dbo.CommerceGiftRuleCategories x JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleCategories,
 (SELECT x.ProductID,p.Name FROM dbo.CommerceGiftRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID WHERE x.RuleID=r.RuleID FOR JSON PATH) Products,
 (SELECT PartyTypeID FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID FOR JSON PATH) Types,
 (SELECT ActivityID FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID FOR JSON PATH) Activities
 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID LEFT JOIN dbo.CommerceProducts p ON p.ProductID=r.GiftProductID
 LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=r.ProductCategoryID
 JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID
 WHERE r.DocumentID=@DocumentID ORDER BY r.Priority,r.RuleID;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceGiftDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1,
 @Priorities nvarchar(max)=NULL,@EndDates nvarchar(max)=NULL,@StartDates nvarchar(max)=NULL,
 @CreatedFrom date=NULL,@CreatedThrough date=NULL,@CreatedTime time(0)=NULL,
 @CreatedBySearch nvarchar(200)=NULL,@ApprovedFrom date=NULL,@ApprovedThrough date=NULL,@ApprovedTime time(0)=NULL,@ApprovedBySearch nvarchar(200)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SET @Search=NULLIF(TRIM(@Search),N'');
 SET @CreatedBySearch=NULLIF(TRIM(@CreatedBySearch),N'');
 SET @ApprovedBySearch=NULLIF(TRIM(@ApprovedBySearch),N'');
 SELECT d.DocumentID,d.Description,d.StartsOn,d.EndsOn,d.Status,d.CreatedAt,d.ApprovedAt,
  people.CreatedByFullName,people.ApprovedByFullName INTO #Filtered
 FROM dbo.CommerceGiftDocuments d
 LEFT JOIN dbo.Users creator ON creator.UserID=d.CreatedBy
 LEFT JOIN dbo.Users approver ON approver.UserID=d.ApprovedBy
 CROSS APPLY (VALUES(
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(creator.FirstName),N''),NULLIF(TRIM(creator.LastName),N'')),N''),
  NULLIF(CONCAT_WS(N' ',NULLIF(TRIM(approver.FirstName),N''),NULLIF(TRIM(approver.LastName),N'')),N'')
 )) people(CreatedByFullName,ApprovedByFullName)
 WHERE (@Search IS NULL OR CHARINDEX(@Search,d.Description)>0)
 AND (@CreatedFrom IS NULL OR d.CreatedAt>=@CreatedFrom)
 AND (@CreatedThrough IS NULL OR CONVERT(date,d.CreatedAt)<=@CreatedThrough)
 AND (@CreatedTime IS NULL OR CONVERT(char(8),d.CreatedAt,108)=CONVERT(char(8),@CreatedTime,108))
 AND (@CreatedBySearch IS NULL OR CHARINDEX(@CreatedBySearch,people.CreatedByFullName)>0)
 AND (@ApprovedFrom IS NULL OR d.ApprovedAt>=@ApprovedFrom)
 AND (@ApprovedThrough IS NULL OR CONVERT(date,d.ApprovedAt)<=@ApprovedThrough)
 AND (@ApprovedTime IS NULL OR CONVERT(char(8),d.ApprovedAt,108)=CONVERT(char(8),@ApprovedTime,108))
 AND (@ApprovedBySearch IS NULL OR CHARINDEX(@ApprovedBySearch,people.ApprovedByFullName)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR d.Status IN (SELECT value FROM OPENJSON(@Statuses)))

 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Priorities)) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRules r JOIN OPENJSON(@Priorities) selected ON r.Priority=TRY_CONVERT(int,selected.value)
  WHERE r.DocumentID=d.DocumentID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@EndDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@EndDates) selected WHERE (selected.value='NONE' AND d.EndsOn IS NULL) OR d.EndsOn=TRY_CONVERT(date,selected.value,23)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@StartDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@StartDates) selected WHERE d.StartsOn=TRY_CONVERT(date,selected.value,23)));

 SELECT f.DocumentID,f.Description,f.StartsOn,f.EndsOn,f.Status,COUNT(*) OVER() Total,
 (SELECT STRING_AGG(CONVERT(varchar(max),x.Priority),',') WITHIN GROUP(ORDER BY x.Priority)
  FROM (SELECT DISTINCT Priority FROM dbo.CommerceGiftRules r WHERE r.DocumentID=f.DocumentID) x) Priorities,f.CreatedAt,f.CreatedByFullName,f.ApprovedAt,f.ApprovedByFullName
 FROM #Filtered f
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Sort='created' AND @Descending=0 THEN CreatedAt END,
 CASE WHEN @Sort='created' AND @Descending=1 THEN CreatedAt END DESC,
 CASE WHEN @Sort='createdTime' AND @Descending=0 THEN CONVERT(char(8),CreatedAt,108) END,
 CASE WHEN @Sort='createdTime' AND @Descending=1 THEN CONVERT(char(8),CreatedAt,108) END DESC,
 CASE WHEN @Sort='createdBy' AND @Descending=0 THEN CreatedByFullName END,
 CASE WHEN @Sort='createdBy' AND @Descending=1 THEN CreatedByFullName END DESC,
 CASE WHEN @Sort='approved' AND @Descending=0 THEN ApprovedAt END,
 CASE WHEN @Sort='approved' AND @Descending=1 THEN ApprovedAt END DESC,
 CASE WHEN @Sort='approvedTime' AND @Descending=0 THEN CONVERT(char(8),ApprovedAt,108) END,
 CASE WHEN @Sort='approvedTime' AND @Descending=1 THEN CONVERT(char(8),ApprovedAt,108) END DESC,
 CASE WHEN @Sort='approvedBy' AND @Descending=0 THEN ApprovedByFullName END,
 CASE WHEN @Sort='approvedBy' AND @Descending=1 THEN ApprovedByFullName END DESC,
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
