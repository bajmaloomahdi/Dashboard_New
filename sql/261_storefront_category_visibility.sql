-- Patch 261: category visibility in storefront filters.
GO
IF COL_LENGTH(N'dbo.CrmProductCategories',N'ShowInShopAndVisitor') IS NULL
    ALTER TABLE dbo.CrmProductCategories
        ADD ShowInShopAndVisitor BIT NOT NULL
            CONSTRAINT DF_CrmProductCategories_ShowInShopAndVisitor DEFAULT (1);
GO
ALTER PROCEDURE dbo.sp_Crm_GetProductCategories
    @SearchText NVARCHAR(200) = NULL,
    @IsActive   BIT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    WITH Tree AS (
        SELECT c.ProductCategoryID, CAST(c.DisplayName AS NVARCHAR(MAX)) AS Path, 0 AS Level,
               CAST(RIGHT(REPLICATE(N'0', 10) + CAST(CASE WHEN c.SortOrder > 0 THEN c.SortOrder ELSE CAST(c.Code AS INT) END AS NVARCHAR(10)), 10) + N'.' + RIGHT(REPLICATE(N'0', 10) + CAST(CAST(c.Code AS INT) AS NVARCHAR(10)), 10) + N'.' + RIGHT(REPLICATE(N'0', 10) + CAST(c.ProductCategoryID AS NVARCHAR(10)), 10) AS NVARCHAR(MAX)) AS SortPath
        FROM dbo.CrmProductCategories c
        WHERE c.ParentCategoryID IS NULL
        UNION ALL
        SELECT c.ProductCategoryID, CAST(t.Path + N' / ' + c.DisplayName AS NVARCHAR(MAX)), t.Level + 1,
               CAST(t.SortPath + N'/' + RIGHT(REPLICATE(N'0', 10) + CAST(CASE WHEN c.SortOrder > 0 THEN c.SortOrder ELSE CAST(c.Code AS INT) END AS NVARCHAR(10)), 10) + N'.' + RIGHT(REPLICATE(N'0', 10) + CAST(CAST(c.Code AS INT) AS NVARCHAR(10)), 10) + N'.' + RIGHT(REPLICATE(N'0', 10) + CAST(c.ProductCategoryID AS NVARCHAR(10)), 10) AS NVARCHAR(MAX))
        FROM dbo.CrmProductCategories c
        JOIN Tree t ON t.ProductCategoryID = c.ParentCategoryID
    )
    SELECT c.ProductCategoryID, c.ParentCategoryID, c.Code, c.DisplayName, c.SortOrder, c.IsActive,
           c.Date_InsertFirst, c.UserID_InsertFirst, c.Date_LastUpdate, c.UserID_LastUpdate,
           c.ShowInShopAndVisitor,
           CONVERT(varchar(33),COALESCE(c.Date_LastUpdate,c.Date_InsertFirst),126) AS CategoryVersion,
           p.DisplayName AS ParentName, t.Path, t.Level,
           (SELECT COUNT(*) FROM dbo.CrmProductCategories ch WHERE ch.ParentCategoryID = c.ProductCategoryID) AS ChildCount,
           (SELECT COUNT(*) FROM dbo.CrmProductCategories ch WHERE ch.ParentCategoryID = c.ProductCategoryID AND ch.IsActive = 1) AS ActiveChildCount,
           (SELECT COUNT(*) FROM dbo.CrmPartyBrandCategories pbc WHERE pbc.ProductCategoryID = c.ProductCategoryID AND pbc.IsActive = 1) AS ActiveUsageCount
    FROM dbo.CrmProductCategories c
    JOIN Tree t ON t.ProductCategoryID = c.ProductCategoryID
    LEFT JOIN dbo.CrmProductCategories p ON p.ProductCategoryID = c.ParentCategoryID
    WHERE (@SearchText IS NULL OR @SearchText = N''
           OR c.DisplayName LIKE N'%' + @SearchText + N'%'
           OR c.Code LIKE N'%' + @SearchText + N'%')
      AND (@IsActive IS NULL OR c.IsActive = @IsActive)
    -- ترتیب: هر سطح بر اساسِ SortOrder>0 ⇒ SortOrder، SortOrder=0 ⇒ کد (پدر قبل از فرزندان)؛ Path (نمایشی) دست‌نخورده
    ORDER BY t.SortPath
    OPTION (MAXRECURSION 0);
END
GO
ALTER PROCEDURE dbo.sp_Crm_SaveProductCategory
    @ProductCategoryID INT           = NULL,
    @ParentCategoryID  INT           = NULL,
    @DisplayName       NVARCHAR(200),
    @SortOrder         INT           = 0,
    @UserID            INT,
    @ShowInShopAndVisitor BIT = NULL,
    @ExpectedVersion DATETIME2(7) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @ShowInShopAndVisitor IS NOT NULL AND (
        NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_MASTER_DATA')))
        THROW 51031,N'مجوز تغییر نمایش دسته‌بندی وجود ندارد.',1;

    IF @ProductCategoryID IS NOT NULL AND @ShowInShopAndVisitor IS NOT NULL AND @ExpectedVersion IS NULL
    BEGIN SELECT 0 AS Success,N'برای ویرایش نمایش دسته‌بندی، اطلاعات را تازه‌سازی کنید.' AS Message; RETURN; END;

    SET @DisplayName = LTRIM(RTRIM(@DisplayName));
    IF NULLIF(@DisplayName, N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ دسته‌بندی الزامی است.' AS Message; RETURN; END

    DECLARE @CurrentParent INT, @Exists BIT = 0;
    IF @ProductCategoryID IS NOT NULL
    BEGIN
        SELECT @Exists = 1, @CurrentParent = ParentCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ProductCategoryID;
        IF @Exists = 0
        BEGIN SELECT 0 AS Success, N'دسته‌بندی یافت نشد.' AS Message; RETURN; END
    END

    IF @ParentCategoryID IS NOT NULL
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ParentCategoryID)
        BEGIN SELECT 0 AS Success, N'دستهٔ والد یافت نشد.' AS Message; RETURN; END

        -- والدِ جدید (در ایجاد یا تغییرِ والد) باید فعال باشد
        IF (@ProductCategoryID IS NULL OR ISNULL(@CurrentParent, 0) <> @ParentCategoryID)
           AND EXISTS (SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ParentCategoryID AND IsActive = 0)
        BEGIN SELECT 0 AS Success, N'زیرِ دستهٔ غیرفعال نمی‌توان دسته تعریف یا منتقل کرد.' AS Message; RETURN; END

        -- جلوگیری از حلقه: والدِ جدید نباید خودِ دسته یا یکی از زیرمجموعه‌هایش باشد
        IF @ProductCategoryID IS NOT NULL
        BEGIN
            ;WITH Sub AS (
                SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ProductCategoryID
                UNION ALL
                SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Sub s ON c.ParentCategoryID = s.ProductCategoryID
            )
            SELECT @Exists = 1 FROM Sub WHERE ProductCategoryID = @ParentCategoryID OPTION (MAXRECURSION 0);
            IF @@ROWCOUNT > 0
            BEGIN SELECT 0 AS Success, N'دسته را نمی‌توان زیرِ خودش یا یکی از زیرمجموعه‌هایش قرار داد.' AS Message; RETURN; END
        END
    END

    IF EXISTS (SELECT 1 FROM dbo.CrmProductCategories
               WHERE DisplayName = @DisplayName
                 AND ((ParentCategoryID IS NULL AND @ParentCategoryID IS NULL) OR ParentCategoryID = @ParentCategoryID)
                 AND ProductCategoryID <> ISNULL(@ProductCategoryID, 0))
    BEGIN SELECT 0 AS Success, N'دسته‌ای با این نام زیرِ همین والد وجود دارد.' AS Message; RETURN; END

    IF @ProductCategoryID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveProductCategory';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmProductCategories WHERE ISNUMERIC(Code) = 1;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmProductCategories (ParentCategoryID, Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst, ShowInShopAndVisitor)
            VALUES (@ParentCategoryID, CAST(@NextCode AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID, COALESCE(@ShowInShopAndVisitor,1));
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'دسته‌بندی ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ProductCategoryID;
    END
    ELSE
    BEGIN
        UPDATE dbo.CrmProductCategories
        SET ParentCategoryID = @ParentCategoryID, DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            ShowInShopAndVisitor = COALESCE(@ShowInShopAndVisitor,ShowInShopAndVisitor),
            Date_LastUpdate = CASE WHEN SYSDATETIME() <= DATEADD(millisecond,1,COALESCE(Date_LastUpdate,Date_InsertFirst))
                THEN DATEADD(millisecond,1,COALESCE(Date_LastUpdate,Date_InsertFirst)) ELSE SYSDATETIME() END,
            UserID_LastUpdate = @UserID
        WHERE ProductCategoryID = @ProductCategoryID
          AND (@ExpectedVersion IS NULL OR COALESCE(Date_LastUpdate,Date_InsertFirst)=@ExpectedVersion);

        IF @@ROWCOUNT=0
        BEGIN SELECT 0 AS Success,N'دسته‌بندی تغییر کرده است. اطلاعات را تازه‌سازی کنید.' AS Message; RETURN; END;

        SELECT 1 AS Success, N'دسته‌بندی ویرایش شد.' AS Message, @ProductCategoryID AS ProductCategoryID;
    END
END
GO
ALTER PROCEDURE dbo.sp_GetCommerceShopCatalog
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
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN CategoryTree p ON p.ProductCategoryID=c.ParentCategoryID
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

 -- Build display options from eligible products before search, category narrowing and paging.
 ;WITH Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID
  FROM dbo.CrmProductCategories c JOIN (
   SELECT DISTINCT ProductCategoryID FROM #Eligible
   WHERE ProductCategoryID IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
      OR BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))
  ) p ON p.ProductCategoryID=c.ProductCategoryID
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID
  FROM dbo.CrmProductCategories c JOIN Ancestors child ON child.ParentCategoryID=c.ProductCategoryID
 )
 SELECT DISTINCT c.ProductCategoryID,c.ParentCategoryID,c.DisplayName,c.SortOrder INTO #ShopCategoryOptions
 FROM Ancestors a JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ProductCategoryID
 WHERE c.IsActive=1 AND c.ShowInShopAndVisitor=1
 OPTION(MAXRECURSION 32767);

 ;WITH ParentPath AS (
  SELECT ProductCategoryID,ParentCategoryID,0 AS Distance FROM #ShopCategoryOptions
  UNION ALL
  SELECT p.ProductCategoryID,c.ParentCategoryID,p.Distance+1
  FROM ParentPath p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ParentCategoryID
  WHERE c.IsActive=0 OR c.ShowInShopAndVisitor=0
 )
 SELECT c.ProductCategoryID,parent.ParentCategoryID,c.DisplayName
 FROM #ShopCategoryOptions c
 OUTER APPLY (SELECT TOP(1) p.ParentCategoryID FROM ParentPath p
              JOIN #ShopCategoryOptions v ON v.ProductCategoryID=p.ParentCategoryID
              WHERE p.ProductCategoryID=c.ProductCategoryID ORDER BY p.Distance) parent
 ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID OPTION(MAXRECURSION 32767);
END;
GO
ALTER PROCEDURE dbo.sp_GetVisitorOperatorCatalog
    @Actor int,@Channel varchar(8),@Brand int,@Party int,@Search nvarchar(150)=NULL,
    @Category int=NULL,@Page int=1,@Size int=24,@Offer varchar(8)=NULL,
    @Brands nvarchar(max)=NULL,@Categories nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Page IS NULL OR @Page<1 OR @Size IS NULL OR @Size NOT BETWEEN 1 AND 24
        OR (@Offer IS NOT NULL AND @Offer NOT IN ('GIFT','DISCOUNT'))
        THROW 51293,'Invalid catalog filters.',1;
    DECLARE @CustomerFirst bit=IIF(@Channel='MARKETER' AND @Brand IS NULL,1,0);
    DECLARE @Browse bit=IIF(@Channel='MARKETER' AND @Party IS NULL,1,0);
    IF @Browse=1
    BEGIN
        IF @Offer IS NOT NULL THROW 51293,'Select a customer before requesting offers.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE @Brand IS NULL OR BrandID=@Brand)
            THROW 51330,'The selected brand is outside the operator scope.',1;
    END
    ELSE IF NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,@Party) WHERE @Channel='MARKETER')
        AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor)
            WHERE @Channel='PURCHASE' AND BrandID=@Brand AND BuyerPartyID=@Party)
        THROW 51330,'The selected brand or customer is outside the operator scope.',1;

    IF (@Brands IS NOT NULL AND ISNULL(ISJSON(@Brands,ARRAY),0)<>1)
        OR (@Categories IS NOT NULL AND ISNULL(ISJSON(@Categories,ARRAY),0)<>1)
        OR (SELECT COUNT(*) FROM OPENJSON(@Brands))>100 OR (SELECT COUNT(*) FROM OPENJSON(@Categories))>100
        OR EXISTS(SELECT 1 FROM OPENJSON(@Brands) WHERE ISNULL(TRY_CONVERT(int,value),0)<1)
        OR EXISTS(SELECT 1 FROM OPENJSON(@Categories) WHERE ISNULL(TRY_CONVERT(int,value),0)<1)
        THROW 51293,'Invalid catalog filters.',1;

    DECLARE @EligibleBrands table(BrandID int PRIMARY KEY, Name nvarchar(200));
    IF @Browse=1
        INSERT @EligibleBrands
        SELECT DISTINCT BrandID,BrandName FROM dbo.fn_CrmCommercialSalesBrands(@Actor);
    ELSE IF @Channel='MARKETER'
        INSERT @EligibleBrands
        SELECT DISTINCT eligible.BrandID,b.Name
        FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,NULL,@Party) eligible
        JOIN dbo.CrmBrands b ON b.BrandID=eligible.BrandID;
    ELSE
        INSERT @EligibleBrands
        SELECT DISTINCT BrandID,BrandName FROM dbo.fn_VisitorPurchaseBrands(@Actor) WHERE BuyerPartyID=@Party AND BrandID=@Brand;

    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.Barcode,p.ProductCategoryID,eligible.BrandID
    INTO #VisitorProducts
    FROM @EligibleBrands eligible
    CROSS APPLY (
        SELECT p.ProductID FROM dbo.fn_CrmCommercialSalesProducts(@Actor) p
        WHERE @Browse=1 AND p.BrandID=eligible.BrandID
        UNION ALL
        SELECT p.ProductID FROM dbo.fn_VisitorOperatorProducts(@Actor,@Channel,eligible.BrandID,@Party) p
        WHERE @Browse=0
    ) authorized
    JOIN dbo.CommerceProducts p ON p.ProductID=authorized.ProductID
    WHERE EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u
        ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1);

    IF EXISTS(SELECT 1 FROM OPENJSON(@Brands) requested
          WHERE NOT EXISTS(SELECT 1 FROM #VisitorProducts WHERE BrandID=TRY_CONVERT(int,requested.value)))
        THROW 51335,'A brand is outside the selected customer product scope.',1;

    ;WITH Ancestors AS (
        SELECT DISTINCT c.ProductCategoryID AS Leaf,c.ProductCategoryID AS Ancestor,c.ParentCategoryID
        FROM #VisitorProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
        UNION ALL
        SELECT t.Leaf,c.ProductCategoryID,c.ParentCategoryID
        FROM Ancestors t JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.ParentCategoryID AND c.IsActive=1
    )
    SELECT Leaf,Ancestor INTO #VisitorCategories FROM Ancestors OPTION(MAXRECURSION 32767);

    -- Display and product-category filters use the hierarchy independently of rule evaluation.
    ;WITH CatalogTree AS (
        SELECT DISTINCT c.ProductCategoryID AS AssignedCategoryID,c.ProductCategoryID AS AncestorID,c.ParentCategoryID
        FROM #VisitorProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
        UNION ALL
        SELECT t.AssignedCategoryID,c.ProductCategoryID,c.ParentCategoryID
        FROM CatalogTree t JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.ParentCategoryID
    )
    SELECT AssignedCategoryID,AncestorID INTO #VisitorCatalogTree
    FROM CatalogTree OPTION(MAXRECURSION 32767);

    SELECT DISTINCT t.AncestorID AS ProductCategoryID,p.BrandID INTO #VisitorCategoryBrands
    FROM (SELECT DISTINCT ProductCategoryID,BrandID FROM #VisitorProducts) p
    JOIN #VisitorCatalogTree t ON t.AssignedCategoryID=p.ProductCategoryID
    JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.AncestorID
    WHERE c.IsActive=1 AND c.ShowInShopAndVisitor=1;

    DECLARE @Today date=CONVERT(date,SYSDATETIME());
    DECLARE @CanShowPrice bit=IIF(@Browse=0 OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_PRICING_VIEW')),1,0);
    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.BrandID INTO #VisitorMatches
    FROM #VisitorProducts p
    WHERE (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ShortName)>0
        OR CHARINDEX(@Search,p.ProductCode)>0 OR (@CustomerFirst=0 AND CHARINDEX(@Search,p.Barcode)>0))
    AND ((@Brands IS NULL AND (@Brand IS NULL OR p.BrandID=@Brand)) OR (@Brands IS NOT NULL AND (
        NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
        OR p.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))))
    AND ((@Categories IS NULL AND (@Category IS NULL OR EXISTS(
             SELECT 1 FROM #VisitorCatalogTree t
             JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.AncestorID AND c.IsActive=1
             WHERE t.AssignedCategoryID=p.ProductCategoryID AND t.AncestorID=@Category)))
         OR (@Categories IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories)) OR EXISTS(
             SELECT 1 FROM #VisitorCatalogTree t
             JOIN OPENJSON(@Categories) selected ON t.AncestorID=TRY_CONVERT(int,selected.value)
             JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.AncestorID AND c.IsActive=1
             WHERE t.AssignedCategoryID=p.ProductCategoryID))))
    AND (@Offer IS NULL
        OR (@Offer='GIFT' AND EXISTS(
            SELECT 1 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
            JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,p.ProductID) AND g.IsActive=1
            WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
            AND (r.BrandID IS NULL OR r.BrandID=p.BrandID)
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN #VisitorCategories a
                    ON a.Ancestor=c.ProductCategoryID AND a.Leaf=p.ProductCategoryID WHERE c.RuleID=r.RuleID))
            AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
            AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM #VisitorCategories WHERE Leaf=p.ProductCategoryID AND Ancestor=r.ProductCategoryID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes t JOIN dbo.CrmPartyClassifications c
                    ON c.PartyTypeID=t.PartyTypeID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities t JOIN dbo.CrmPartyClassifications c
                    ON c.ActivityID=t.ActivityID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
        ))
        OR (@Offer='DISCOUNT' AND EXISTS(
            SELECT 1 FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
            WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
            AND (r.BrandID IS NULL OR r.BrandID=p.BrandID)
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN #VisitorCategories a
                    ON a.Ancestor=c.ProductCategoryID AND a.Leaf=p.ProductCategoryID WHERE c.RuleID=r.RuleID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes t JOIN dbo.CrmPartyClassifications c
                    ON c.PartyTypeID=t.PartyTypeID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities t JOIN dbo.CrmPartyClassifications c
                    ON c.ActivityID=t.ActivityID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
        )));

    SELECT COUNT(*) Total FROM #VisitorMatches;
    SELECT * INTO #VisitorPage FROM #VisitorMatches ORDER BY Name,ProductID
        OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;

    SELECT p.*,f.FileID ImageID,CONVERT(varchar(19),price.Amount) BaseSaleAmount
    FROM #VisitorPage p
    OUTER APPLY(SELECT TOP(1) FileID FROM dbo.CommerceProductFiles f WHERE f.ProductID=p.ProductID AND f.IsImage=1
        ORDER BY f.IsPrimary DESC,f.SortOrder,f.FileID) f
    OUTER APPLY(SELECT TOP(1) i.Amount FROM dbo.CommercePricingDocumentItems i
        JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
        WHERE @CanShowPrice=1 AND i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
            AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
        ORDER BY d.DocumentID DESC) price
    ORDER BY p.Name,p.ProductID;

    SELECT l.ProductID,l.PackagingTypeID,u.Name
    FROM #VisitorPage p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
    JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;

    -- Keep option ancestry stable when the user changes brand filters in the Visitor drawer.
    SELECT c.ProductCategoryID,c.ParentCategoryID,c.DisplayName,c.SortOrder INTO #VisitorCategoryOptions
    FROM dbo.CrmProductCategories c
    WHERE EXISTS (SELECT 1 FROM #VisitorCategoryBrands f WHERE f.ProductCategoryID=c.ProductCategoryID
        AND (@CustomerFirst=1 OR (@Brands IS NULL AND (@Brand IS NULL OR f.BrandID=@Brand))
             OR (@Brands IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
                 OR f.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands))))));

    ;WITH ParentPath AS (
        SELECT ProductCategoryID,ParentCategoryID,0 AS Distance FROM #VisitorCategoryOptions
        UNION ALL
        SELECT p.ProductCategoryID,c.ParentCategoryID,p.Distance+1
        FROM ParentPath p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ParentCategoryID
        WHERE c.IsActive=0 OR c.ShowInShopAndVisitor=0
    )
    SELECT c.ProductCategoryID,parent.ParentCategoryID,c.DisplayName,c.SortOrder INTO #VisitorDisplayTree
    FROM #VisitorCategoryOptions c
    OUTER APPLY (SELECT TOP(1) p.ParentCategoryID FROM ParentPath p
                 JOIN #VisitorCategoryOptions v ON v.ProductCategoryID=p.ParentCategoryID
                 WHERE p.ProductCategoryID=c.ProductCategoryID ORDER BY p.Distance) parent
    OPTION(MAXRECURSION 32767);

    SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM #VisitorDisplayTree c
    WHERE @CustomerFirst=0 OR NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands)) OR EXISTS (
        SELECT 1 FROM #VisitorCategoryBrands f WHERE f.ProductCategoryID=c.ProductCategoryID
          AND f.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))
    ORDER BY SortOrder,DisplayName,ProductCategoryID;

    SELECT e.BrandID,e.Name,CONVERT(bit,CASE WHEN ISNULL(b.LogoPath,N'') IN (N'',N'0') THEN 0 ELSE 1 END) HasLogo
    FROM @EligibleBrands e JOIN dbo.CrmBrands b ON b.BrandID=e.BrandID
    WHERE EXISTS(SELECT 1 FROM #VisitorProducts p WHERE p.BrandID=e.BrandID) ORDER BY e.Name,e.BrandID;

    IF @CustomerFirst=1
        SELECT c.ProductCategoryID,f.BrandID,c.DisplayName,c.ParentCategoryID
        FROM #VisitorCategoryBrands f JOIN #VisitorDisplayTree c ON c.ProductCategoryID=f.ProductCategoryID
        ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID,f.BrandID;
END;
GO
