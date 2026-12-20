-- Requires patches 239, 244, 246 and 247. Direct customer catalog and home facets share the authorized orderable product domain.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceShopCatalog
 @Search nvarchar(150)=NULL,@Brands nvarchar(max)=N'[]',@Categories nvarchar(max)=N'[]',
 @Page int=1,@Size int=24,@Descending bit=0,@HomeSection varchar(8)=NULL,@Actor int=NULL,@HomeBatch bit=0
AS
BEGIN
 SET NOCOUNT ON;
 IF (@HomeSection IS NOT NULL AND @HomeSection NOT IN ('FEATURED','RECENT')) OR @Page<1 OR @Size NOT BETWEEN 1 AND 100 OR ISNULL(ISJSON(@Brands,ARRAY),0)<>1
 OR ISNULL(ISJSON(@Categories,ARRAY),0)<>1 THROW 51293,'Invalid catalog filters.',1;

 DECLARE @CustomerPartyID int=(SELECT PartyID FROM dbo.fn_VisitorCustomerScope(@Actor));
 IF @HomeBatch=1 AND @CustomerPartyID IS NULL THROW 51330,'Customer scope required.',1;
 DECLARE @SelectedCategories TABLE(ID int PRIMARY KEY);
 ;WITH CategoryTree AS (
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c
  WHERE c.IsActive=1 AND c.ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Categories))
  UNION ALL
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN CategoryTree p ON p.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 INSERT @SelectedCategories SELECT DISTINCT ProductCategoryID FROM CategoryTree OPTION(MAXRECURSION 32767);

 -- Resolve the complete authorized catalog once, before search, section and pagination.
 SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.CreatedAt,b.Name BrandName,c.DisplayName CategoryName,
  p.ShowInShopFeatured,p.ShowInShopRecent,b.BrandID,c.ProductCategoryID,p.Barcode INTO #Eligible
 FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.IsActive=1
 LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
 LEFT JOIN dbo.CrmParties supplier ON supplier.PartyID=p.SupplierPartyID AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL
 WHERE p.IsActive=1
 AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@CustomerPartyID,p.ProductID))
 AND (@CustomerPartyID IS NULL OR (
   b.BrandID IS NOT NULL AND supplier.PartyID IS NOT NULL AND pb.PartyID=p.SupplierPartyID
   AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
   AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u
      ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1)));

 SELECT ProductID,ProductCode,Name,ShortName,CreatedAt,BrandName,CategoryName,ShowInShopFeatured,ShowInShopRecent INTO #Matches
 FROM #Eligible p
 WHERE (@HomeSection IS NULL OR (@HomeSection='FEATURED' AND p.ShowInShopFeatured=1) OR (@HomeSection='RECENT' AND p.ShowInShopRecent=1))
 AND (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
 OR CHARINDEX(@Search,p.Barcode)>0 OR CHARINDEX(@Search,p.BrandName)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands)) OR p.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories)) OR EXISTS(SELECT 1 FROM @SelectedCategories t WHERE t.ID=p.ProductCategoryID));
 IF @HomeBatch=1
 BEGIN
  SELECT COUNT(*) InitialTotal,COUNT(CASE WHEN ShowInShopFeatured=1 THEN 1 END) FeaturedTotal,
   COUNT(CASE WHEN ShowInShopRecent=1 THEN 1 END) RecentTotal FROM #Matches;

  ;WITH InitialProducts AS (SELECT TOP(2) ProductID,Name FROM #Matches ORDER BY Name,ProductID),
  FeaturedProducts AS (SELECT TOP(6) ProductID,Name FROM #Matches WHERE ShowInShopFeatured=1 ORDER BY Name,ProductID),
  RecentProducts AS (SELECT TOP(6) ProductID,Name,CreatedAt FROM #Matches WHERE ShowInShopRecent=1 ORDER BY CreatedAt DESC,Name,ProductID)
  SELECT CAST('initial' AS varchar(8)) Section,ROW_NUMBER() OVER(ORDER BY Name,ProductID) Position,ProductID INTO #HomeMembers FROM InitialProducts
  UNION ALL SELECT 'featured',ROW_NUMBER() OVER(ORDER BY Name,ProductID),ProductID FROM FeaturedProducts
  UNION ALL SELECT 'recent',ROW_NUMBER() OVER(ORDER BY CreatedAt DESC,Name,ProductID),ProductID FROM RecentProducts;
  SELECT Section,Position,ProductID FROM #HomeMembers ORDER BY Section,Position;
 END
 ELSE SELECT COUNT(*) Total FROM #Matches;

 SELECT ProductID,ProductCode,Name,ShortName,CreatedAt,BrandName,CategoryName INTO #Page FROM #Matches WHERE 1=0;
 IF @HomeBatch=1
  INSERT #Page SELECT m.ProductID,m.ProductCode,m.Name,m.ShortName,m.CreatedAt,m.BrandName,m.CategoryName
  FROM #Matches m WHERE EXISTS(SELECT 1 FROM #HomeMembers h WHERE h.ProductID=m.ProductID);
 ELSE
  INSERT #Page SELECT ProductID,ProductCode,Name,ShortName,CreatedAt,BrandName,CategoryName FROM #Matches
  ORDER BY CASE WHEN @HomeSection='RECENT' THEN CreatedAt END DESC,CASE WHEN @Descending=0 THEN Name END,CASE WHEN @Descending=1 THEN Name END DESC,ProductID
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
 ORDER BY CASE WHEN @HomeSection='RECENT' THEN p.CreatedAt END DESC, CASE WHEN @Descending=0 THEN p.Name END,CASE WHEN @Descending=1 THEN p.Name END DESC,p.ProductID;

 SELECT l.ProductID,l.PackagingTypeID,u.Name FROM #Page p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;
 -- Facets represent the complete eligible catalog, not just the current page or search.
 IF @HomeBatch=1
  SELECT BrandID,Name,CONVERT(bit,CASE WHEN ISNULL(LogoPath,N'') IN (N'',N'0') THEN 0 ELSE 1 END) HasLogo
  FROM dbo.CrmBrands b WHERE b.IsActive=1 AND EXISTS(SELECT 1 FROM #Eligible p WHERE p.BrandID=b.BrandID) ORDER BY Name,BrandID;
 ELSE SELECT BrandID,Name FROM dbo.CrmBrands b WHERE b.IsActive=1
  AND (@CustomerPartyID IS NULL OR EXISTS(SELECT 1 FROM #Eligible p WHERE p.BrandID=b.BrandID)) ORDER BY Name,BrandID;

 IF @CustomerPartyID IS NULL
  SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories WHERE IsActive=1 ORDER BY SortOrder,DisplayName,ProductCategoryID;
 ELSE
 BEGIN
  DECLARE @FacetCategories TABLE(ID int PRIMARY KEY);
  ;WITH Ancestors AS (
   SELECT DISTINCT c.ProductCategoryID,c.ParentCategoryID FROM #Eligible p
   JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
   UNION ALL
   SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
   JOIN Ancestors child ON child.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
  )
  INSERT @FacetCategories SELECT DISTINCT ProductCategoryID FROM Ancestors OPTION(MAXRECURSION 32767);
  SELECT c.ProductCategoryID,CASE WHEN parent.ID IS NOT NULL THEN c.ParentCategoryID END ParentCategoryID,c.DisplayName
  FROM dbo.CrmProductCategories c JOIN @FacetCategories f ON f.ID=c.ProductCategoryID
  LEFT JOIN @FacetCategories parent ON parent.ID=c.ParentCategoryID
  ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID;
 END;
END;
GO
