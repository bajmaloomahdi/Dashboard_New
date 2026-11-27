-- Requires the shop catalog (194) and current sale document validity rules (198).
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceShopCatalog
 @Search nvarchar(150)=NULL,@Brands nvarchar(max)=N'[]',@Categories nvarchar(max)=N'[]',
 @Page int=1,@Size int=24,@Descending bit=0
AS
BEGIN
 SET NOCOUNT ON;
 IF @Page<1 OR @Size NOT BETWEEN 1 AND 100 OR ISNULL(ISJSON(@Brands,ARRAY),0)<>1
 OR ISNULL(ISJSON(@Categories,ARRAY),0)<>1 THROW 51293,'Invalid catalog filters.',1;

 DECLARE @SelectedCategories TABLE(ID int PRIMARY KEY);
 ;WITH CategoryTree AS (
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c
  WHERE c.IsActive=1 AND c.ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Categories))
  UNION ALL
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN CategoryTree p ON p.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 INSERT @SelectedCategories SELECT DISTINCT ProductCategoryID FROM CategoryTree OPTION(MAXRECURSION 32767);

 SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,b.Name BrandName,c.DisplayName CategoryName INTO #Matches
 FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.IsActive=1
 LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
 WHERE p.IsActive=1
 AND (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
 OR CHARINDEX(@Search,p.Barcode)>0 OR CHARINDEX(@Search,b.Name)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands)) OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories)) OR EXISTS(SELECT 1 FROM @SelectedCategories t WHERE t.ID=c.ProductCategoryID));
 SELECT COUNT(*) Total FROM #Matches;

 SELECT * INTO #Page FROM #Matches
 ORDER BY CASE WHEN @Descending=0 THEN Name END, CASE WHEN @Descending=1 THEN Name END DESC,ProductID
 OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
 DECLARE @Today date=CONVERT(date,SYSDATETIME());
 SELECT p.*,f.FileID ImageID,CONVERT(varchar(19),price.Amount) BaseSaleAmount FROM #Page p
 OUTER APPLY(SELECT TOP(1) FileID FROM dbo.CommerceProductFiles f WHERE f.ProductID=p.ProductID AND f.IsImage=1
 ORDER BY f.IsPrimary DESC,f.SortOrder,f.FileID) f
 OUTER APPLY (
  SELECT TOP(1) i.Amount
  FROM dbo.CommercePricingDocumentItems i
  JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
  WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
    AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
  ORDER BY d.DocumentID DESC
 ) price
 ORDER BY CASE WHEN @Descending=0 THEN p.Name END,CASE WHEN @Descending=1 THEN p.Name END DESC,p.ProductID;

 SELECT l.ProductID,l.PackagingTypeID,u.Name FROM #Page p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name,BrandID;
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories WHERE IsActive=1 ORDER BY SortOrder,DisplayName,ProductCategoryID;
END;
GO
