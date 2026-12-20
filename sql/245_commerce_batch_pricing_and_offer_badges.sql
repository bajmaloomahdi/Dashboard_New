-- Requires patches 217, 239, 241 and 244. The existing single-product and detail result sets remain unchanged.
-- Optional checkout-group pricing and customer-scoped offer badges; no persistent schema or data changes.
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceProductPrice
    @Actor int,@ProductID int,@AsOf date=NULL,@Packages nvarchar(max),@CustomerTypes nvarchar(max)=NULL,@CustomerPartyID int=NULL,@CheckoutItems nvarchar(max)=NULL,@CheckoutChannel varchar(8)=NULL,
    @Batch bit=0,@CheckoutBrand int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Batch=1
    BEGIN
        IF @CheckoutChannel IS NULL OR @CheckoutChannel NOT IN ('SHOP','MARKETER','PURCHASE')
          OR @CustomerPartyID IS NULL OR @CheckoutBrand IS NULL OR @ProductID IS NOT NULL
          OR @CustomerTypes IS NOT NULL OR @Packages IS NOT NULL
          THROW 51211,'Invalid batch checkout pricing input.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
          THROW 51330,'Checkout requires an active account.',1;
        SET @AsOf=CONVERT(date,SYSDATETIME());
        EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@CheckoutItems,@PartyID=@CustomerPartyID,
          @Channel=@CheckoutChannel,@RequiredBrand=@CheckoutBrand,@ValidateOnly=1;

        DECLARE @BatchTypes TABLE(PartyTypeID int PRIMARY KEY);
        INSERT @BatchTypes SELECT DISTINCT pc.PartyTypeID FROM dbo.CrmPartyClassifications pc JOIN dbo.CrmPartyTypes t
          ON t.PartyTypeID=pc.PartyTypeID AND t.IsActive=1 WHERE pc.PartyID=@CustomerPartyID AND pc.IsActive=1;
        INSERT @BatchTypes SELECT DISTINCT -a.ActivityID FROM dbo.CrmPartyClassifications pc JOIN dbo.CrmActivities a
          ON a.ActivityID=pc.ActivityID AND a.IsActive=1 JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
          WHERE pc.PartyID=@CustomerPartyID AND pc.IsActive=1;
        INSERT @BatchTypes SELECT DISTINCT a.PartyTypeID FROM dbo.CrmActivities a JOIN @BatchTypes x ON x.PartyTypeID=-a.ActivityID
          WHERE NOT EXISTS(SELECT 1 FROM @BatchTypes t WHERE t.PartyTypeID=a.PartyTypeID);

        DECLARE @BatchInput TABLE(ProductID int NOT NULL,UnitID int NOT NULL,Quantity bigint NOT NULL,PRIMARY KEY(ProductID,UnitID));
        INSERT @BatchInput SELECT ProductID,UnitID,SUM(CONVERT(bigint,Quantity))
        FROM OPENJSON(@CheckoutItems) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity')
        GROUP BY ProductID,UnitID;
        DECLARE @BatchProducts TABLE(ProductID int PRIMARY KEY);
        INSERT @BatchProducts SELECT DISTINCT ProductID FROM @BatchInput;
        IF EXISTS(SELECT 1 FROM @BatchInput GROUP BY ProductID HAVING COUNT(*)>8)
          OR EXISTS(SELECT 1 FROM @BatchProducts b WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.ProductID=b.ProductID AND p.IsActive=1))
          THROW 51211,'Invalid product or pricing preview.',1;
        DECLARE @BatchLevels TABLE(ProductID int,Position int,PackagingTypeID int,Factor decimal(19,0),CanOrder bit,PRIMARY KEY(ProductID,Position));
        ;WITH BatchLevels AS (
          SELECT l.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(19,0),1) Factor,l.CanOrder
          FROM @BatchProducts p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.Position=0
          UNION ALL
          SELECT l.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(19,0),b.Factor*l.Factor),l.CanOrder
          FROM BatchLevels b JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=b.ProductID AND l.Position=b.Position+1
        )
        INSERT @BatchLevels SELECT ProductID,Position,PackagingTypeID,Factor,CanOrder FROM BatchLevels;
        IF EXISTS(SELECT 1 FROM @BatchInput i LEFT JOIN @BatchLevels l ON l.ProductID=i.ProductID AND l.PackagingTypeID=i.UnitID
          WHERE l.Position IS NULL OR l.CanOrder=0 OR i.Quantity<1)
          THROW 51211,'Invalid quantity or unordered packaging level.',1;
        DECLARE @BatchQuantities TABLE(ProductID int PRIMARY KEY,BaseQuantity decimal(38,0));
        INSERT @BatchQuantities SELECT i.ProductID,SUM(CONVERT(decimal(19,0),i.Quantity)*l.Factor)
        FROM @BatchInput i JOIN @BatchLevels l ON l.ProductID=i.ProductID AND l.PackagingTypeID=i.UnitID GROUP BY i.ProductID;
        IF EXISTS(SELECT 1 FROM @BatchQuantities WHERE BaseQuantity IS NULL OR BaseQuantity>9999999999999999999)
          THROW 51215,'Base quantity overflow.',1;

        DECLARE @BatchPrices TABLE(ProductID int PRIMARY KEY,BaseQuantity decimal(38,0),SaleDocumentID int,ConsumerDocumentID int,
          SaleItemID int,PriceReason varchar(16),SaleAmount decimal(19,0),ConsumerAmount decimal(19,0));
        INSERT @BatchPrices SELECT q.ProductID,q.BaseQuantity,sale.DocumentID,consumer.DocumentID,price.ItemID,price.Reason,price.Amount,consumer.Amount
        FROM @BatchQuantities q
        OUTER APPLY(SELECT TOP(1) d.DocumentID FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
          WHERE i.ProductID=q.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf
            AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@AsOf) ORDER BY d.DocumentID DESC) sale
        OUTER APPLY(SELECT TOP(1) d.DocumentID,i.Amount FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
          WHERE i.ProductID=q.ProductID AND i.PriceType='CONSUMER' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf
            AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@AsOf) ORDER BY d.DocumentID DESC) consumer
        OUTER APPLY(SELECT TOP(1) i.Amount,i.ItemID,COALESCE(i.RuleType,i.PriceType) Reason FROM dbo.CommercePricingDocumentItems i
          WHERE i.DocumentID=sale.DocumentID AND i.ProductID=q.ProductID AND (i.PriceType='SALE_BASE' OR (i.PriceType='SALE_CONDITIONAL'
            AND (i.RuleType='QUANTITY' OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerTypes t JOIN @BatchTypes c ON c.PartyTypeID=t.PartyTypeID WHERE t.ItemID=i.ItemID)
              OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerActivities t JOIN @BatchTypes c ON c.PartyTypeID=-t.ActivityID WHERE t.ItemID=i.ItemID))
            AND (i.RuleType='CUSTOMER' OR q.BaseQuantity>=CONVERT(decimal(20,0),i.MinQuantity)+IIF(i.QuantityOperator='GT',1,0))))
          ORDER BY CASE i.RuleType WHEN 'COMBINED' THEN 3 WHEN 'QUANTITY' THEN 2 WHEN 'CUSTOMER' THEN 1 ELSE 0 END DESC,
            CONVERT(decimal(20,0),i.MinQuantity)+IIF(i.QuantityOperator='GT',1,0) DESC) price;
        SELECT ProductID,IIF(SaleAmount IS NULL,'NO_VALID_PRICE','PRICED') Status,SaleDocumentID,ConsumerDocumentID,SaleItemID,PriceReason,
          CONVERT(varchar(38),BaseQuantity) BaseQuantity,CONVERT(varchar(19),SaleAmount) SaleAmount,CONVERT(varchar(19),ConsumerAmount) ConsumerAmount,
          CONVERT(varchar(38),SaleAmount*CONVERT(decimal(19,0),BaseQuantity)) TotalAmount
        FROM @BatchPrices ORDER BY ProductID;
        SELECT l.ProductID,l.Position,CONVERT(varchar(19),l.Factor) BaseFactor,CONVERT(varchar(38),p.SaleAmount*l.Factor) PackageSaleAmount,
          CONVERT(varchar(38),p.ConsumerAmount*l.Factor) PackageConsumerAmount
        FROM @BatchLevels l JOIN @BatchPrices p ON p.ProductID=l.ProductID
        WHERE EXISTS(SELECT 1 FROM @BatchInput i WHERE i.ProductID=l.ProductID AND i.UnitID=l.PackagingTypeID)
        ORDER BY l.ProductID,l.Position DESC;
        RETURN;
    END;

    IF @CheckoutChannel IS NULL
        EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    ELSE
    BEGIN
        SET @AsOf=CONVERT(date,SYSDATETIME());
        SET @CustomerTypes=NULL;
        EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@CheckoutItems,@PartyID=@CustomerPartyID,
             @Channel=@CheckoutChannel,@RequiredProduct=@ProductID,@ValidateOnly=1;
        IF @CustomerPartyID IS NULL
            SELECT @CustomerPartyID=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
        SELECT @Packages=(
            SELECT l.Position position,CONVERT(varchar(20),SUM(CONVERT(bigint,x.Quantity))) quantity
            FROM OPENJSON(@CheckoutItems) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity') x
            JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=x.ProductID AND l.PackagingTypeID=x.UnitID
            WHERE x.ProductID=@ProductID GROUP BY l.Position ORDER BY l.Position FOR JSON PATH
        );
    END;
    SET @AsOf=COALESCE(@AsOf,CONVERT(date,SYSDATETIME()));
    IF NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts WHERE ProductID=@ProductID AND IsActive=1)
       OR ISNULL(ISJSON(@Packages,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Packages)) NOT BETWEEN 1 AND 8
       OR (@CustomerTypes IS NOT NULL AND ISJSON(@CustomerTypes,ARRAY)<>1)
       OR (@CustomerPartyID IS NOT NULL AND @CustomerTypes IS NOT NULL)
        THROW 51211,'Invalid product or pricing preview.',1;

    DECLARE @Types table(PartyTypeID int PRIMARY KEY);
    IF @CustomerPartyID IS NOT NULL
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@CustomerPartyID AND IsActive=1) THROW 51211,'Invalid customer.',1;
        INSERT @Types SELECT DISTINCT pc.PartyTypeID FROM dbo.CrmPartyClassifications pc JOIN dbo.CrmPartyTypes t
             ON t.PartyTypeID=pc.PartyTypeID AND t.IsActive=1 WHERE pc.PartyID=@CustomerPartyID AND pc.IsActive=1;
        INSERT @Types SELECT DISTINCT -a.ActivityID FROM dbo.CrmPartyClassifications pc JOIN dbo.CrmActivities a ON a.ActivityID=pc.ActivityID AND a.IsActive=1 JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE pc.PartyID=@CustomerPartyID AND pc.IsActive=1;
    END
    ELSE
    BEGIN
        IF EXISTS(SELECT 1 FROM OPENJSON(@CustomerTypes) j WHERE j.type<>2 OR NOT EXISTS(
            SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1) AND NOT EXISTS(SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
                   WHERE -a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1 AND t.IsActive=1))
            THROW 51211,'Invalid customer types.',1;
        INSERT @Types SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@CustomerTypes);
    END;

    INSERT @Types SELECT DISTINCT a.PartyTypeID FROM dbo.CrmActivities a JOIN @Types x ON x.PartyTypeID=-a.ActivityID
    WHERE NOT EXISTS (SELECT 1 FROM @Types t WHERE t.PartyTypeID=a.PartyTypeID);

    DECLARE @Levels table(Position int PRIMARY KEY,Factor decimal(19,0),CanOrder bit);
    ;WITH Levels AS (
        SELECT Position,CONVERT(decimal(19,0),1) Factor,CanOrder FROM dbo.CommerceProductPackagingLevels WHERE ProductID=@ProductID AND Position=0
        UNION ALL
        SELECT p.Position,CONVERT(decimal(19,0),l.Factor*p.Factor),p.CanOrder
        FROM dbo.CommerceProductPackagingLevels p JOIN Levels l ON l.Position+1=p.Position WHERE p.ProductID=@ProductID
    )
    INSERT @Levels SELECT Position,Factor,CanOrder FROM Levels;
    DECLARE @Lines table(Position int,Quantity varchar(100));
    INSERT @Lines SELECT Position,Quantity FROM OPENJSON(@Packages) WITH(Position int '$.position',Quantity varchar(100) '$.quantity');
    IF EXISTS(SELECT 1 FROM @Lines x LEFT JOIN @Levels l ON l.Position=x.Position
        WHERE l.Position IS NULL OR l.CanOrder=0 OR NULLIF(x.Quantity,'') IS NULL OR x.Quantity COLLATE Latin1_General_BIN2 LIKE '%[^0-9]%'
              OR TRY_CONVERT(decimal(19,0),x.Quantity) IS NULL OR TRY_CONVERT(decimal(19,0),x.Quantity)<1)
        THROW 51211,'Invalid quantity or unordered packaging level.',1;
    DECLARE @Units decimal(38,0)=(SELECT SUM(CONVERT(decimal(19,0),x.Quantity)*l.Factor) FROM @Lines x JOIN @Levels l ON l.Position=x.Position);
    IF @Units IS NULL OR @Units>9999999999999999999 THROW 51215,'Base quantity overflow.',1;

    DECLARE @SaleDocument int,@ConsumerDocument int,@Consumer decimal(19,0),
        @Sale decimal(19,0),@SelectedItem int,@Reason varchar(16);
    SELECT TOP(1) @SaleDocument=d.DocumentID
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
    WHERE i.ProductID=@ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@AsOf)
    ORDER BY d.DocumentID DESC;
    SELECT TOP(1) @Consumer=i.Amount,@ConsumerDocument=d.DocumentID
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
    WHERE i.ProductID=@ProductID AND i.PriceType='CONSUMER' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@AsOf)
    ORDER BY d.DocumentID DESC;

    SELECT TOP(1) @Sale=i.Amount,@SelectedItem=i.ItemID,@Reason=COALESCE(i.RuleType,i.PriceType)
    FROM dbo.CommercePricingDocumentItems i
    WHERE i.DocumentID=@SaleDocument AND i.ProductID=@ProductID AND (
      i.PriceType='SALE_BASE' OR (i.PriceType='SALE_CONDITIONAL'
        AND (i.RuleType='QUANTITY' OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerTypes t JOIN @Types c ON c.PartyTypeID=t.PartyTypeID WHERE t.ItemID=i.ItemID) OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerActivities t JOIN @Types c ON c.PartyTypeID=-t.ActivityID WHERE t.ItemID=i.ItemID))
        AND (i.RuleType='CUSTOMER' OR @Units>=CONVERT(decimal(20,0),i.MinQuantity)+IIF(i.QuantityOperator='GT',1,0))))
    ORDER BY CASE i.RuleType WHEN 'COMBINED' THEN 3 WHEN 'QUANTITY' THEN 2 WHEN 'CUSTOMER' THEN 1 ELSE 0 END DESC,
        CONVERT(decimal(20,0),i.MinQuantity)+IIF(i.QuantityOperator='GT',1,0) DESC;

    SELECT IIF(@Sale IS NULL,'NO_VALID_PRICE','PRICED') Status,@SaleDocument SaleDocumentID,@ConsumerDocument ConsumerDocumentID,@SelectedItem SaleItemID,@Reason PriceReason,
        CONVERT(varchar(38),@Units) BaseQuantity,CONVERT(varchar(19),@Sale) SaleAmount,CONVERT(varchar(19),@Consumer) ConsumerAmount,
        CONVERT(varchar(38),@Sale*CONVERT(decimal(19,0),@Units)) TotalAmount;
    SELECT l.Position,CONVERT(varchar(19),l.Factor) BaseFactor,CONVERT(varchar(38),@Sale*l.Factor) PackageSaleAmount,
        CONVERT(varchar(38),@Consumer*l.Factor) PackageConsumerAmount
    FROM @Levels l WHERE EXISTS(SELECT 1 FROM @Lines x WHERE x.Position=l.Position) ORDER BY l.Position DESC;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceShopProductOffers @ProductID int=NULL,@BadgeProductIDs nvarchar(max)=NULL,@Actor int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 IF @BadgeProductIDs IS NOT NULL
 BEGIN
  DECLARE @BadgeToday date=CONVERT(date,SYSDATETIME());
  IF @ProductID IS NOT NULL OR ISNULL(ISJSON(@BadgeProductIDs,ARRAY),0)<>1
    OR (SELECT COUNT(*) FROM OPENJSON(@BadgeProductIDs)) NOT BETWEEN 1 AND 6
    OR EXISTS(SELECT 1 FROM OPENJSON(@BadgeProductIDs) WHERE type<>2 OR TRY_CONVERT(int,value) IS NULL OR TRY_CONVERT(int,value)<1)
    OR (SELECT COUNT(*) FROM OPENJSON(@BadgeProductIDs))<>(SELECT COUNT(DISTINCT TRY_CONVERT(int,value)) FROM OPENJSON(@BadgeProductIDs))
    THROW 51293,'Invalid badge product selection.',1;
  DECLARE @BadgeParty int=(SELECT PartyID FROM dbo.fn_VisitorCustomerScope(@Actor));
  IF @BadgeParty IS NULL THROW 51330,'Customer scope required.',1;
  DECLARE @BadgeProducts TABLE(ProductID int PRIMARY KEY,BrandID int,CategoryID int);
  INSERT @BadgeProducts SELECT p.ProductID,b.BrandID,p.ProductCategoryID
  FROM OPENJSON(@BadgeProductIDs) ids JOIN dbo.CommerceProducts p ON p.ProductID=TRY_CONVERT(int,ids.value) AND p.IsActive=1
  LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
  WHERE EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@BadgeParty,p.ProductID));
  IF (SELECT COUNT(*) FROM @BadgeProducts)<>(SELECT COUNT(*) FROM OPENJSON(@BadgeProductIDs))
    THROW 51335,'Customer purchase restrictions prohibit a product in the selection.',1;
  DECLARE @BadgeAncestors TABLE(ProductID int,CategoryID int,PRIMARY KEY(ProductID,CategoryID));
  ;WITH BadgeCategories AS (
    SELECT p.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM @BadgeProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.CategoryID AND c.IsActive=1
    UNION ALL SELECT a.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM BadgeCategories a JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
  )
  INSERT @BadgeAncestors SELECT DISTINCT ProductID,ProductCategoryID FROM BadgeCategories OPTION(MAXRECURSION 32767);

  -- Only rule existence is needed here. The detail mode below retains its complete result sets and tiers.
  DECLARE @BadgeGiftRules TABLE(RuleID int PRIMARY KEY,BrandID int,Scope varchar(6),CategoryID int,GiftProductID int);
  INSERT @BadgeGiftRules SELECT r.RuleID,r.BrandID,r.Scope,r.ProductCategoryID,r.GiftProductID
  FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
  JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID AND pu.IsActive=1
  JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID AND gu.IsActive=1
  WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@BadgeToday AND (d.EndsOn IS NULL OR d.EndsOn>=@BadgeToday)
    AND (r.BrandID IS NULL OR EXISTS(SELECT 1 FROM @BadgeProducts p WHERE p.BrandID=r.BrandID));
  DECLARE @BadgeDiscountRules TABLE(RuleID int PRIMARY KEY,BrandID int);
  INSERT @BadgeDiscountRules SELECT r.RuleID,r.BrandID FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
  WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@BadgeToday AND (d.EndsOn IS NULL OR d.EndsOn>=@BadgeToday)
    AND (r.BrandID IS NULL OR EXISTS(SELECT 1 FROM @BadgeProducts p WHERE p.BrandID=r.BrandID));
  SELECT p.ProductID,CONVERT(bit,CASE WHEN EXISTS(
    SELECT 1 FROM @BadgeGiftRules r JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,p.ProductID) AND g.IsActive=1
    WHERE (r.BrandID IS NULL OR r.BrandID=p.BrandID)
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN @BadgeAncestors a ON a.CategoryID=c.ProductCategoryID AND a.ProductID=p.ProductID WHERE c.RuleID=r.RuleID))
      AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
      AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM @BadgeAncestors a WHERE a.ProductID=p.ProductID AND a.CategoryID=r.CategoryID))
  ) THEN 1 ELSE 0 END) HasGift,CONVERT(bit,CASE WHEN EXISTS(
    SELECT 1 FROM @BadgeDiscountRules r WHERE (r.BrandID IS NULL OR r.BrandID=p.BrandID)
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN @BadgeAncestors a ON a.CategoryID=c.ProductCategoryID AND a.ProductID=p.ProductID WHERE c.RuleID=r.RuleID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
  ) THEN 1 ELSE 0 END) HasDiscount FROM @BadgeProducts p ORDER BY p.ProductID;
  RETURN;
 END;

 DECLARE @Today date=CONVERT(date,SYSDATETIME()), @Brand int, @Category int;
 SELECT @Brand=b.BrandID,@Category=p.ProductCategoryID
 FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.ProductID=@ProductID AND p.IsActive=1;

 SELECT p.ProductID,CONVERT(varchar(19),price.Amount) BaseSaleAmount
 FROM dbo.CommerceProducts p
 OUTER APPLY (
  SELECT TOP(1) i.Amount
  FROM dbo.CommercePricingDocumentItems i
  JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
  WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
   AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
  ORDER BY d.DocumentID DESC
 ) price
 WHERE p.ProductID=@ProductID AND p.IsActive=1;
 IF @@ROWCOUNT=0 RETURN;

 DECLARE @Ancestors TABLE (ID int PRIMARY KEY);
 ;WITH Categories AS (
  SELECT ProductCategoryID,ParentCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category AND IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Categories child ON child.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 INSERT @Ancestors SELECT DISTINCT ProductCategoryID FROM Categories OPTION(MAXRECURSION 32767);

 SELECT r.RuleID,r.Scope,r.PaymentMethod,v.Method,pu.Name PurchaseUnit,gu.Name GiftUnit,g.Name GiftProduct,
  CAST(CASE WHEN EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END AS bit) RestrictedCustomer,
  (SELECT t.MinQuantity,t.GiftQuantity FROM dbo.CommerceGiftModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.MinQuantity FOR JSON PATH) Tiers
 FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID AND pu.IsActive=1
 JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID AND gu.IsActive=1
 JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,@ProductID) AND g.IsActive=1
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
  AND (r.BrandID IS NULL OR r.BrandID=@Brand)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN @Ancestors a ON a.ID=c.ProductCategoryID WHERE c.RuleID=r.RuleID))
  AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=@ProductID))
  AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM @Ancestors WHERE ID=r.ProductCategoryID))
 ORDER BY r.Priority,r.RuleID;

 SELECT r.RuleID,r.AppliesTo,r.PaymentMethod,v.Method,v.Kind,v.Basis,
  CONVERT(varchar(19),r.MinQuantity) MinQuantity,CONVERT(varchar(19),r.MinAmount) MinAmount,
  CAST(CASE WHEN EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END AS bit) RestrictedCustomer,
  (SELECT CONVERT(varchar(19),t.Threshold) Threshold,CONVERT(varchar(24),t.DiscountValue) DiscountValue
   FROM dbo.CommerceDiscountModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.Threshold FOR JSON PATH) Tiers
 FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
  AND (r.BrandID IS NULL OR r.BrandID=@Brand)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN @Ancestors a ON a.ID=c.ProductCategoryID WHERE c.RuleID=r.RuleID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=@ProductID))
 ORDER BY r.Priority,r.RuleID;
END;
GO
