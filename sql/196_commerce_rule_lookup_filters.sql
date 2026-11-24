-- Requires patches 187 and 191.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftLookups @Actor int,@Search nvarchar(150)=NULL,@Category int=NULL,@Selected nvarchar(max)=N'[]',@Brand int=NULL,@IncludeSelected bit=0
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 ;WITH Categories AS(
 SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category
 UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Categories parent ON parent.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 SELECT p.ProductID,p.Name,p.ProductCode INTO #EligibleProducts FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.IsActive=1 AND (@Brand IS NULL OR b.BrandID=@Brand)
 AND (@Category IS NULL OR p.ProductCategoryID IN (SELECT ProductCategoryID FROM Categories))
 OPTION(MAXRECURSION 32767);
 ;WITH Candidates AS (
  SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
  WHERE @Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
  ORDER BY p.Name,p.ProductID
 )
 SELECT ProductID,Name,ProductCode FROM Candidates
 UNION
 SELECT p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
 WHERE @IncludeSelected=1 AND p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 ORDER BY Name,ProductID;

 ;WITH BrandCategoryIDs AS (
  SELECT p.ProductCategoryID FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
  WHERE p.IsActive=1 AND b.BrandID=@Brand
  UNION
  SELECT c.ProductCategoryID FROM dbo.CrmPartyBrandCategories c
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=c.PartyBrandID AND b.IsActive=1
  WHERE c.IsActive=1 AND b.BrandID=@Brand
 ), Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN BrandCategoryIDs x ON x.ProductCategoryID=c.ProductCategoryID WHERE c.IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Ancestors a ON a.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories c WHERE c.IsActive=1
 AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM Ancestors a WHERE a.ProductCategoryID=c.ProductCategoryID))
 ORDER BY DisplayName OPTION(MAXRECURSION 32767);
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
 SELECT a.ActivityID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE a.IsActive=1 ORDER BY a.DisplayName;
 SELECT p.ProductID,u.PackagingTypeID,u.Name,u.IsBase
 FROM dbo.CommerceProducts p CROSS JOIN dbo.PackagingTypes u
 WHERE p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected)) AND u.IsActive=1
 AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=u.PackagingTypeID))
 ORDER BY u.IsBase DESC,u.Name;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceDiscountLookups @Actor int,@Search nvarchar(150)=NULL,@Category int=NULL,@Selected nvarchar(max)=N'[]',@Brand int=NULL,@IncludeSelected bit=0
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 ;WITH Categories AS(
 SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category
 UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Categories parent ON parent.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 SELECT p.ProductID,p.Name,p.ProductCode INTO #EligibleProducts FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.IsActive=1 AND (@Brand IS NULL OR b.BrandID=@Brand)
 AND (@Category IS NULL OR p.ProductCategoryID IN (SELECT ProductCategoryID FROM Categories))
 OPTION(MAXRECURSION 32767);
 ;WITH Candidates AS (
  SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
  WHERE @Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
  ORDER BY p.Name,p.ProductID
 )
 SELECT ProductID,Name,ProductCode FROM Candidates
 UNION
 SELECT p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
 WHERE @IncludeSelected=1 AND p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 ORDER BY Name,ProductID;

 ;WITH BrandCategoryIDs AS (
  SELECT p.ProductCategoryID FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
  WHERE p.IsActive=1 AND b.BrandID=@Brand
  UNION
  SELECT c.ProductCategoryID FROM dbo.CrmPartyBrandCategories c
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=c.PartyBrandID AND b.IsActive=1
  WHERE c.IsActive=1 AND b.BrandID=@Brand
 ), Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN BrandCategoryIDs x ON x.ProductCategoryID=c.ProductCategoryID WHERE c.IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Ancestors a ON a.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories c WHERE c.IsActive=1
 AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM Ancestors a WHERE a.ProductCategoryID=c.ProductCategoryID))
 ORDER BY DisplayName OPTION(MAXRECURSION 32767);
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
 SELECT a.ActivityID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE a.IsActive=1 ORDER BY a.DisplayName;
 SELECT p.ProductID,u.PackagingTypeID,u.Name,u.IsBase
 FROM dbo.CommerceProducts p CROSS JOIN dbo.PackagingTypes u
 WHERE p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected)) AND u.IsActive=1
 AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=u.PackagingTypeID))
 ORDER BY u.IsBase DESC,u.Name;
END;
GO
