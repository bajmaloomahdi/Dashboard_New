-- Patch 254: independent marketer catalog browsing and scoped brand cards.
-- Requires patches 246 and 251. Alters only the two existing Visitor read procedures.
CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorCatalog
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

    SELECT DISTINCT p.ProductCategoryID,p.BrandID
    INTO #VisitorBrandLeaves
    FROM #VisitorProducts p
    JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
    WHERE @CustomerFirst=1 AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmProductCategories child WHERE child.ParentCategoryID=c.ProductCategoryID
    );

    DECLARE @LeafFilters table(CategoryID int PRIMARY KEY);
    INSERT @LeafFilters
    SELECT DISTINCT leaf.ProductCategoryID
    FROM #VisitorBrandLeaves leaf JOIN OPENJSON(@Categories) choice
        ON leaf.ProductCategoryID=TRY_CONVERT(int,choice.value)
    WHERE NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
       OR leaf.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands));

    DECLARE @Today date=CONVERT(date,SYSDATETIME());
    DECLARE @CanShowPrice bit=IIF(@Browse=0 OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_PRICING_VIEW')),1,0);
    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.BrandID INTO #VisitorMatches
    FROM #VisitorProducts p
    WHERE (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ShortName)>0
        OR CHARINDEX(@Search,p.ProductCode)>0 OR (@CustomerFirst=0 AND CHARINDEX(@Search,p.Barcode)>0))
    AND ((@Brands IS NULL AND (@Brand IS NULL OR p.BrandID=@Brand)) OR (@Brands IS NOT NULL AND (
        NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
        OR p.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))))
    AND ((@CustomerFirst=1 AND (NOT EXISTS(SELECT 1 FROM @LeafFilters)
        OR p.ProductCategoryID IN(SELECT CategoryID FROM @LeafFilters)))
        OR (@CustomerFirst=0 AND (
            (@Categories IS NULL AND (@Category IS NULL OR EXISTS(
                SELECT 1 FROM #VisitorCategories c WHERE c.Leaf=p.ProductCategoryID AND c.Ancestor=@Category)))
            OR (@Categories IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories))
                OR EXISTS(SELECT 1 FROM #VisitorCategories c JOIN OPENJSON(@Categories) selected
                    ON c.Ancestor=TRY_CONVERT(int,selected.value) WHERE c.Leaf=p.ProductCategoryID))))))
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

    SELECT c.ProductCategoryID,c.ParentCategoryID,c.DisplayName FROM dbo.CrmProductCategories c
    WHERE (@CustomerFirst=0 AND EXISTS(SELECT 1 FROM #VisitorCategories v WHERE v.Ancestor=c.ProductCategoryID))
       OR (@CustomerFirst=1 AND EXISTS(SELECT 1 FROM #VisitorBrandLeaves leaf
          WHERE leaf.ProductCategoryID=c.ProductCategoryID AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
            OR leaf.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))))
    ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID;

    SELECT e.BrandID,e.Name,CONVERT(bit,CASE WHEN ISNULL(b.LogoPath,N'') IN (N'',N'0') THEN 0 ELSE 1 END) HasLogo
    FROM @EligibleBrands e JOIN dbo.CrmBrands b ON b.BrandID=e.BrandID
    WHERE EXISTS(SELECT 1 FROM #VisitorProducts p WHERE p.BrandID=e.BrandID) ORDER BY e.Name,e.BrandID;

    IF @CustomerFirst=1
        SELECT leaf.ProductCategoryID,leaf.BrandID,c.DisplayName
        FROM #VisitorBrandLeaves leaf JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=leaf.ProductCategoryID
        ORDER BY c.SortOrder,c.DisplayName,leaf.ProductCategoryID,leaf.BrandID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorProduct @Actor int,@Channel varchar(8),@Brand int,@Party int,@Product int
AS
BEGIN
    SET NOCOUNT ON;
    IF @Channel='MARKETER' AND @Party IS NULL
    BEGIN
        SELECT p.ProductID
        FROM dbo.fn_CrmCommercialSalesProducts(@Actor) p
        WHERE p.BrandID=@Brand AND p.ProductID=@Product
            AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u
                ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1);
        RETURN;
    END;
    SELECT ProductID FROM dbo.fn_VisitorOperatorProducts(@Actor,@Channel,@Brand,@Party) WHERE ProductID=@Product;
END;
GO
