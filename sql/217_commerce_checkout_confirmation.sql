-- Requires the existing price/gift/discount engines, CRM order access, and checkout grouping (216).
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutGroups
 @Actor int, @Items nvarchar(max), @PartyID int=NULL, @Channel varchar(8)='SHOP', @RequiredBrand int=NULL, @RequiredProduct int=NULL, @ValidateOnly bit=0
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @OwnParty int,@Person int;
 SELECT @OwnParty=CrmPartyID,@Person=CrmPersonID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
 IF @Channel='SHOP'
 BEGIN
  IF @OwnParty IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@OwnParty)
   THROW 51330,'Checkout requires the account linked to the signed-in user.',1;
  SET @PartyID=@OwnParty;
 END
 ELSE IF @Channel<>'MARKETER' OR @Channel IS NULL OR @Person IS NULL
  THROW 51330,'Checkout requires an authorized CRM person.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
  THROW 51330,'Customer account is unavailable.',1;
 IF ISNULL(ISJSON(@Items,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Items)) NOT BETWEEN 1 AND 500
  THROW 51331,'Invalid checkout lines.',1;

 DECLARE @Lines table(
  LineID int PRIMARY KEY, Position int, ProductID int, UnitID int, Quantity int, BrandID int, SupplierPartyID int,
  ProductName nvarchar(200), UnitName nvarchar(200), BrandName nvarchar(200), SupplierName nvarchar(500)
 );
 INSERT @Lines
 SELECT CONVERT(int,j.[key])+1,l.Position,p.ProductID,u.PackagingTypeID,x.Quantity,b.BrandID,p.SupplierPartyID,
  p.Name,u.Name,b.Name,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName)
 FROM OPENJSON(@Items) j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity') x
 JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
 JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.PackagingTypeID=x.UnitID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID AND s.IsActive=1 AND s.CooperationEndedAt IS NULL
 WHERE x.Quantity>0;
 IF (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
  THROW 51331,'A product, brand, supplier, or packaging is unavailable.',1;
 IF EXISTS(SELECT 1 FROM @Lines GROUP BY BrandID HAVING COUNT(DISTINCT SupplierPartyID)>1)
  THROW 51332,'A brand has multiple suppliers in the cart.',1;

 IF @Channel='MARKETER'
 BEGIN
  DECLARE @Brand int;
  DECLARE @Allowed table(PartyID int,DisplayName nvarchar(500));
  DECLARE brands CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT BrandID FROM @Lines ORDER BY BrandID;
  OPEN brands;
  FETCH NEXT FROM brands INTO @Brand;
  WHILE @@FETCH_STATUS=0
  BEGIN
   DELETE FROM @Allowed;
   INSERT @Allowed EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@Brand,@PartyID=@PartyID,@Search=NULL;
   IF NOT EXISTS(SELECT 1 FROM @Allowed WHERE PartyID=@PartyID)
    THROW 51330,'The customer is outside the marketer scope for a brand.',1;
   FETCH NEXT FROM brands INTO @Brand;
  END;
  CLOSE brands;
  DEALLOCATE brands;
 END;

 IF @RequiredBrand IS NOT NULL AND EXISTS(SELECT 1 FROM @Lines WHERE BrandID<>@RequiredBrand)
  THROW 51331,'The lines do not belong to the selected brand.',1;
 IF @RequiredProduct IS NOT NULL AND NOT EXISTS(SELECT 1 FROM @Lines WHERE ProductID=@RequiredProduct)
  THROW 51331,'The product is outside the approved cart.',1;
 IF @ValidateOnly=1
 BEGIN
 -- The limit applies to the product total across all of its package levels.
 DECLARE @Violation nvarchar(2048);
 ;WITH LimitedProducts AS (
  SELECT DISTINCT p.ProductID,p.Name,p.MinimumPurchaseQuantity FROM @Lines l
  JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID WHERE p.MinimumPurchaseQuantity IS NOT NULL
 ), Factors AS (
  SELECT ProductID,0 Position,CONVERT(decimal(38,0),1) Factor FROM LimitedProducts
  UNION ALL
  SELECT f.ProductID,l.Position,CONVERT(decimal(38,0),f.Factor*l.Factor) FROM Factors f
  JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=f.ProductID AND l.Position=f.Position+1
 ), Totals AS (
  SELECT l.ProductID,SUM(CONVERT(decimal(38,0),l.Quantity)*f.Factor) Quantity
  FROM @Lines l JOIN Factors f ON f.ProductID=l.ProductID AND f.Position=l.Position GROUP BY l.ProductID
 )
 SELECT TOP(1) @Violation=CONCAT(N'حداقل خرید «',p.Name,N'» ',p.MinimumPurchaseQuantity,N' عدد است. تعداد فعلی ',t.Quantity,N' عدد است.')
 FROM LimitedProducts p JOIN Totals t ON t.ProductID=p.ProductID
 WHERE t.Quantity<p.MinimumPurchaseQuantity ORDER BY p.ProductID;
 IF @Violation IS NOT NULL
 BEGIN
  SET @Violation=REPLACE(@Violation,N'%',N'%%');
  THROW 51295,@Violation,1;
 END;


  RETURN;
 END;

 SELECT q.BrandID,q.BrandName,q.SupplierPartyID,q.SupplierName,@PartyID CustomerPartyID,
  p.PersonID MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(p.FirstName,N' ',p.LastName)),N''),q.SupplierName) ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 ORDER BY q.BrandName,q.BrandID;
 SELECT LineID,BrandID,Position,ProductID,UnitID,Quantity,ProductName,UnitName FROM @Lines ORDER BY LineID;
END;
GO
-- Requires patch 182.
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceProductPrice
    @Actor int,@ProductID int,@AsOf date=NULL,@Packages nvarchar(max),@CustomerTypes nvarchar(max)=NULL,@CustomerPartyID int=NULL,@CheckoutItems nvarchar(max)=NULL,@CheckoutChannel varchar(8)=NULL
AS
BEGIN
    SET NOCOUNT ON;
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
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceGifts
 @Actor int,@PartyID int,@BrandID int=NULL,@OnDate date,@Items nvarchar(max),@Payment varchar(8)=NULL
 ,@CheckoutChannel varchar(8)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 IF @CheckoutChannel IS NULL
  EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 ELSE
 BEGIN
  IF @BrandID IS NULL OR @Payment IS NULL OR @Payment NOT IN ('CASH','NON_CASH') THROW 51331,'Brand and payment are required.',1;
  EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@Items,@PartyID=@PartyID,
       @Channel=@CheckoutChannel,@RequiredBrand=@BrandID,@ValidateOnly=1;
  IF @PartyID IS NULL SELECT @PartyID=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
  SET @OnDate=CONVERT(date,SYSDATETIME());
 END;
 IF @Payment IS NOT NULL AND @Payment NOT IN ('CASH','NON_CASH') THROW 51271,'Invalid payment method.',1;
 IF @OnDate IS NULL OR ISNULL(ISJSON(@Items,ARRAY),0)<>1
 OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@BrandID AND IsActive=1))
  THROW 51271,'Invalid gift calculation input.',1;
 CREATE TABLE #Input(ProductID int,UnitID int,Quantity int);
 INSERT #Input SELECT ProductID,UnitID,Quantity FROM OPENJSON(@Items)
 WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity');
 IF (SELECT COUNT(*) FROM #Input) NOT BETWEEN 1 AND 500 OR EXISTS(SELECT 1 FROM #Input WHERE ISNULL(Quantity,0)<1)
  THROW 51271,'Invalid purchase quantities.',1;
 -- Match each purchased product to its active group and ancestors.
 ;WITH Ancestors AS (
  SELECT DISTINCT p.ProductID,c.ProductCategoryID,c.ParentCategoryID
  FROM #Input i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
  UNION ALL
  SELECT a.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 )
 SELECT DISTINCT ProductID,ProductCategoryID INTO #Categories FROM Ancestors OPTION(MAXRECURSION 32767);
 -- Capture candidates once and use a fixed order across all effective documents.
 SELECT r.* INTO #Rules FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
 AND (r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment)
 AND (r.BrandID IS NULL OR r.BrandID=@BrandID)
 AND (@BrandID IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@BrandID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1
  JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
;

 SELECT DISTINCT r.RuleID,i.ProductID INTO #Matches
 FROM #Rules r CROSS JOIN (SELECT DISTINCT ProductID FROM #Input) i
 JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x WHERE x.RuleID=r.RuleID AND x.ProductID=i.ProductID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID
 WHERE x.RuleID=r.RuleID AND c.ProductID=i.ProductID))
 AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM #Categories c WHERE c.ProductID=i.ProductID AND c.ProductCategoryID=r.ProductCategoryID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands x WHERE x.RuleID=r.RuleID AND x.BrandID=b.BrandID));

 ;WITH Products AS (SELECT ProductID FROM #Input UNION SELECT GiftProductID FROM #Rules),
 Conversion AS (
  SELECT p.ProductID,0 Position,u.PackagingTypeID,CONVERT(decimal(38,0),1) Multiplier
  FROM Products x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
  CROSS JOIN dbo.PackagingTypes u WHERE u.IsBase=1 AND u.IsActive=1
  UNION ALL
  SELECT c.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(38,0),c.Multiplier*l.Factor)
  FROM Conversion c JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=c.ProductID AND l.Position=c.Position+1
 )
 SELECT c.ProductID,c.PackagingTypeID,c.Multiplier INTO #Units
 FROM Conversion c JOIN dbo.PackagingTypes u ON u.PackagingTypeID=c.PackagingTypeID AND u.IsActive=1;
 IF EXISTS(SELECT 1 FROM #Input i LEFT JOIN #Units u ON u.ProductID=i.ProductID AND u.PackagingTypeID=i.UnitID WHERE u.ProductID IS NULL)
  THROW 51271,'Invalid purchase packaging.',1;
 SELECT i.ProductID,SUM(i.Quantity*u.Multiplier) PurchaseQuantity INTO #Purchase
 FROM #Input i JOIN #Units u ON u.ProductID=i.ProductID AND u.PackagingTypeID=i.UnitID GROUP BY i.ProductID;
 SELECT * INTO #Remaining FROM #Purchase;
 CREATE TABLE #Awards(RuleID int,DocumentID int,ModelVersionID int,TierID int,
  ParticipatingBaseQuantity decimal(38,0),GiftProductID int,GiftUnitID int,GiftQuantity decimal(38,0),GiftBaseQuantity decimal(38,0),PRIMARY KEY(RuleID,GiftProductID));
 CREATE TABLE #Participation(RuleID int,ProductID int,PurchaseQuantity decimal(38,0),PRIMARY KEY(RuleID,ProductID));
 DECLARE @Rule int,@Document int,@Version int,@PurchaseUnit int,@GiftProduct int,@GiftUnit int,@Scope varchar(6),@Brand int,@SameProduct int,@Priority int,@PreviousPriority int;
 DECLARE @Total decimal(38,0),@BuyFactor decimal(38,0),@GiftFactor decimal(38,0),@Gift decimal(38,0),
 @Threshold decimal(38,0),@Tier int,@Method varchar(10);
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT r.RuleID,r.DocumentID,r.ModelVersionID,r.PurchaseUnitID,COALESCE(r.GiftProductID,m.ProductID),r.GiftUnitID,r.Scope,r.BrandID,m.ProductID,r.Priority
 FROM #Rules r LEFT JOIN #Matches m ON m.RuleID=r.RuleID AND r.GiftProductID IS NULL
 ORDER BY r.Priority,r.RuleID,m.ProductID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand,@SameProduct,@Priority;
 WHILE @@FETCH_STATUS=0
 BEGIN
  -- All rules at one priority evaluate the same remaining purchase.
  IF @PreviousPriority<>@Priority
   DELETE remaining FROM #Remaining remaining
   WHERE EXISTS (
    SELECT 1 FROM #Participation p JOIN #Rules r ON r.RuleID=p.RuleID
    WHERE r.Priority=@PreviousPriority AND p.ProductID=remaining.ProductID
   );
  SET @PreviousPriority=@Priority;
  SET @Total=NULL;
  SET @BuyFactor=1;
  SET @GiftFactor=(SELECT Multiplier FROM #Units WHERE ProductID=@GiftProduct AND PackagingTypeID=@GiftUnit);
  SET @Tier=NULL;
  IF @Scope='SINGLE'
   SET @BuyFactor=(SELECT u.Multiplier FROM dbo.CommerceGiftRuleProducts x JOIN #Units u ON u.ProductID=x.ProductID
     AND u.PackagingTypeID=@PurchaseUnit WHERE x.RuleID=@Rule);
  IF @GiftFactor IS NOT NULL AND @BuyFactor IS NOT NULL
  BEGIN
   INSERT #Participation
   SELECT @Rule,r.ProductID,r.PurchaseQuantity FROM #Remaining r JOIN #Matches x
   ON x.RuleID=@Rule AND x.ProductID=r.ProductID
   WHERE (@SameProduct IS NULL OR r.ProductID=@SameProduct) AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
    WHERE p.ProductID=r.ProductID AND b.BrandID=@Brand AND b.IsActive=1));
   SELECT @Total=SUM(PurchaseQuantity) FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct);
   SELECT TOP(1) @Tier=t.TierID,@Threshold=t.MinQuantity*@BuyFactor,@Gift=t.GiftQuantity,@Method=v.Method
   FROM dbo.CommerceGiftModelTiers t JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=t.ModelVersionID
   WHERE t.ModelVersionID=@Version AND t.MinQuantity*@BuyFactor<=@Total ORDER BY t.MinQuantity DESC;
   IF @Tier IS NOT NULL
   BEGIN
    IF @Method='MULTIPLE' SET @Gift=@Gift*CONVERT(decimal(38,0),(@Total-@Total%@Threshold)/@Threshold);
    INSERT #Awards VALUES(@Rule,@Document,@Version,@Tier,@Total,@GiftProduct,@GiftUnit,@Gift,@Gift*@GiftFactor);
   END
   ELSE DELETE FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct);
  END;
  FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand,@SameProduct,@Priority;
 END;
 CLOSE rules_cursor;
 DEALLOCATE rules_cursor;
 SELECT a.*, p.Name GiftProductName,u.Name GiftUnit FROM #Awards a JOIN #Rules r ON r.RuleID=a.RuleID
 JOIN dbo.CommerceProducts p ON p.ProductID=a.GiftProductID JOIN dbo.PackagingTypes u ON u.PackagingTypeID=a.GiftUnitID ORDER BY r.Priority,a.RuleID,a.GiftProductID;
 SELECT * FROM #Participation ORDER BY RuleID,ProductID;
 ;WITH Delivery AS (
 SELECT ProductID,PurchaseQuantity,CONVERT(decimal(38,0),0) GiftQuantity FROM #Purchase
 UNION ALL SELECT GiftProductID,0,GiftBaseQuantity FROM #Awards
 )
 SELECT d.ProductID,p.Name ProductName,SUM(d.PurchaseQuantity) PurchaseQuantity,SUM(d.GiftQuantity) GiftQuantity,
 SUM(d.PurchaseQuantity+d.GiftQuantity) TotalDeliveryQuantity FROM Delivery d JOIN dbo.CommerceProducts p ON p.ProductID=d.ProductID
 GROUP BY d.ProductID,p.Name ORDER BY p.Name,d.ProductID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceDiscounts
 @Actor int,@PartyID int,@BrandID int=NULL,@OnDate date,@Payment varchar(8)=NULL,@Items nvarchar(max)
 ,@CheckoutChannel varchar(8)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 IF @CheckoutChannel IS NULL
  EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 ELSE
 BEGIN
  IF @BrandID IS NULL OR @Payment IS NULL OR @Payment NOT IN ('CASH','NON_CASH') THROW 51331,'Brand and payment are required.',1;
  EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@Items,@PartyID=@PartyID,
       @Channel=@CheckoutChannel,@RequiredBrand=@BrandID,@ValidateOnly=1;
  IF @PartyID IS NULL SELECT @PartyID=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
  SET @OnDate=CONVERT(date,SYSDATETIME());
 END;
 IF @OnDate IS NULL OR @Payment NOT IN ('CASH','NON_CASH') OR ISNULL(ISJSON(@Items,ARRAY),0)<>1
 OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@BrandID AND IsActive=1))
  THROW 51281,'Invalid discount calculation input.',1;

 CREATE TABLE #Lines(LineID int PRIMARY KEY,ProductID int,UnitID int,Quantity int,UnitPrice bigint,BaseQuantity decimal(38,0),
 Gross bigint,LineDiscount bigint NOT NULL DEFAULT 0,Applied bit NOT NULL DEFAULT 0);
 INSERT #Lines(LineID,ProductID,UnitID,Quantity,UnitPrice)
 SELECT CONVERT(int,j.[key])+1,x.ProductID,x.UnitID,x.Quantity,x.UnitPrice FROM OPENJSON(@Items) j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity',UnitPrice bigint '$.unitPrice') x;
 IF (SELECT COUNT(*) FROM #Lines) NOT BETWEEN 1 AND 500
 OR (SELECT COUNT(*) FROM #Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
 OR EXISTS(SELECT 1 FROM #Lines WHERE ISNULL(Quantity,0)<1 OR ISNULL(UnitPrice,-1)<0)
  THROW 51281,'Invalid discount lines.',1;
 ;WITH Products AS (SELECT DISTINCT ProductID FROM #Lines),
 Conversion AS (
  SELECT p.ProductID,0 Position,u.PackagingTypeID,CONVERT(decimal(38,0),1) Factor
  FROM Products x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
  CROSS JOIN dbo.PackagingTypes u WHERE u.IsBase=1 AND u.IsActive=1
  UNION ALL
  SELECT c.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(38,0),c.Factor*l.Factor)
  FROM Conversion c JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=c.ProductID AND l.Position=c.Position+1
 )
 UPDATE l SET BaseQuantity=l.Quantity*c.Factor,Gross=TRY_CONVERT(bigint,CONVERT(decimal(38,0),l.Quantity)*l.UnitPrice)
 FROM #Lines l JOIN Conversion c ON c.ProductID=l.ProductID AND c.PackagingTypeID=l.UnitID
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=c.PackagingTypeID AND u.IsActive=1;
 IF EXISTS(SELECT 1 FROM #Lines WHERE BaseQuantity IS NULL OR Gross IS NULL)
  THROW 51281,'Invalid packaging or amount.',1;
 DECLARE @Gross bigint=TRY_CONVERT(bigint,(SELECT SUM(CONVERT(decimal(38,0),Gross)) FROM #Lines));
 IF @Gross IS NULL THROW 51281,'Order amount is too large.',1;

 ;WITH Ancestors AS (
  SELECT DISTINCT p.ProductID,c.ProductCategoryID,c.ParentCategoryID
  FROM #Lines i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
  UNION ALL
  SELECT a.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 )
 SELECT DISTINCT ProductID,ProductCategoryID INTO #Categories FROM Ancestors OPTION(MAXRECURSION 32767);
 SELECT r.*,v.Kind,v.Method,v.Basis INTO #Rules FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
 AND (r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment) AND (r.BrandID IS NULL OR r.BrandID=@BrandID)
 AND (@BrandID IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@BrandID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1
  JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1));

 CREATE TABLE #Awards(RuleID int PRIMARY KEY,DocumentID int,ModelVersionID int,TierID int,Kind varchar(7),AppliesTo varchar(5),
 CalculationBase bigint,DiscountRial bigint);
 CREATE TABLE #Audit(RuleID int,LineID int,BaseQuantity decimal(38,0),LineBasis bigint,AllocatedRial bigint NULL,PRIMARY KEY(RuleID,LineID));
 DECLARE @Candidates TABLE(LineID int PRIMARY KEY,Qty decimal(38,0),Amount bigint);
 DECLARE @Rule int,@Document int,@Version int,@Tier int,@Brand int,@MinQty bigint,@MinAmount bigint,@At varchar(5),
 @Kind varchar(7),@Method varchar(10),@Basis varchar(8),@Net bigint,@Cap bigint,@MatchedAmount bigint,@Amount bigint,
 @Qty decimal(38,0),@Measure decimal(38,0),@Threshold bigint,@Value decimal(19,4),@Raw decimal(38,4),@Multiple decimal(38,0);
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT RuleID,DocumentID,ModelVersionID,AppliesTo,BrandID,MinQuantity,MinAmount,Kind,Method,Basis FROM #Rules
 ORDER BY CASE WHEN AppliesTo='LINE' THEN 0 ELSE 1 END,Priority,RuleID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@At,@Brand,@MinQty,@MinAmount,@Kind,@Method,@Basis;
 WHILE @@FETCH_STATUS=0
 BEGIN
  DELETE FROM @Candidates;
  INSERT @Candidates SELECT l.LineID,l.BaseQuantity,l.Gross-l.LineDiscount FROM #Lines l
  WHERE (l.Applied=0 OR @At='ORDER')
  AND (@At='ORDER' OR l.Gross>0)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=@Rule) OR EXISTS(
   SELECT 1 FROM dbo.CommerceDiscountRuleProducts x WHERE x.RuleID=@Rule AND x.ProductID=l.ProductID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=@Rule)
   OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=@Rule AND c.ProductID=l.ProductID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=@Rule)
   OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands x JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID
    JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 WHERE x.RuleID=@Rule AND x.BrandID=b.BrandID))
  AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
   WHERE p.ProductID=l.ProductID AND b.BrandID=@Brand AND b.IsActive=1));
  SELECT @Qty=SUM(Qty),@MatchedAmount=SUM(Amount) FROM @Candidates;
  SET @Net=@Gross-(SELECT SUM(LineDiscount) FROM #Lines);
  SET @Cap=CASE WHEN @At='LINE' THEN @MatchedAmount ELSE @Net END;
  SET @Measure=CASE WHEN @Basis='QUANTITY' THEN @Qty ELSE @MatchedAmount END;
  SET @Tier=NULL;
  IF @Qty IS NOT NULL AND @Cap>0 AND (@MinQty IS NULL OR @Qty>=@MinQty) AND (@MinAmount IS NULL OR @MatchedAmount>=@MinAmount)
   SELECT TOP(1) @Tier=TierID,@Threshold=Threshold,@Value=DiscountValue
   FROM dbo.CommerceDiscountModelTiers WHERE ModelVersionID=@Version AND Threshold<=@Measure ORDER BY Threshold DESC;
  IF @Tier IS NOT NULL
  BEGIN
   SET @Multiple=CASE WHEN @Method='PER_UNIT' THEN @Qty WHEN @Method='MULTIPLE'
    THEN CONVERT(decimal(38,0),(@Measure-@Measure%NULLIF(@Threshold,0))/NULLIF(@Threshold,0)) ELSE 1 END;
   -- Cap before multiplying very large quantities. Percentage values are bounded at model creation.
   SET @Raw=CASE WHEN @Kind='PERCENT' THEN ROUND(CONVERT(decimal(19,0),@Cap)*@Value/100,0)
                 WHEN @Value=0 THEN 0
                 WHEN @Multiple>@Cap THEN @Cap
                 ELSE CONVERT(decimal(19,0),@Multiple)*@Value END;
   SET @Amount=CASE WHEN @Raw>=@Cap THEN @Cap ELSE CONVERT(bigint,ROUND(@Raw,0)) END;
   IF @Amount>0
   BEGIN
    INSERT #Awards VALUES(@Rule,@Document,@Version,@Tier,@Kind,@At,@Cap,@Amount);
    IF @At='ORDER'
    BEGIN
     INSERT #Audit SELECT @Rule,LineID,Qty,Amount,NULL FROM @Candidates;
     BREAK;
    END;

    -- Largest remainder allocation. Integer arithmetic keeps the total exact.
    ;WITH Remainders AS(
     SELECT LineID,Qty,Amount,CONVERT(decimal(38,0),@Amount)*Amount AS Weighted
     FROM @Candidates
    ), Shares AS (
     SELECT LineID,Qty,Amount,CONVERT(bigint,(Weighted-Weighted%@Cap)/@Cap) AS FloorShare,Weighted%@Cap AS Remainder
     FROM Remainders
    ), Ranked AS(
     SELECT *,ROW_NUMBER() OVER(ORDER BY Remainder DESC,LineID) AS RemainderRank,SUM(FloorShare) OVER() AS Allocated
     FROM Shares
    )
    INSERT #Audit SELECT @Rule,LineID,Qty,Amount,FloorShare+CASE WHEN RemainderRank<=@Amount-Allocated THEN 1 ELSE 0 END FROM Ranked;
    UPDATE l SET Applied=1,LineDiscount=a.AllocatedRial FROM #Lines l
    JOIN #Audit a ON a.LineID=l.LineID AND a.RuleID=@Rule;
   END;
  END;
  FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@At,@Brand,@MinQty,@MinAmount,@Kind,@Method,@Basis;
 END;
 CLOSE rules_cursor;
 DEALLOCATE rules_cursor;
 SELECT a.* FROM #Awards a JOIN #Rules r ON r.RuleID=a.RuleID
 ORDER BY CASE WHEN a.AppliesTo='LINE' THEN 0 ELSE 1 END,r.Priority,r.RuleID;
 SELECT * FROM #Audit ORDER BY RuleID,LineID;
 SELECT LineID,ProductID,UnitID,Quantity,UnitPrice,BaseQuantity,Gross,LineDiscount,Gross-LineDiscount NetRial FROM #Lines ORDER BY LineID;
 DECLARE @LineDiscount bigint=(SELECT SUM(LineDiscount) FROM #Lines),
 @OrderDiscount bigint=ISNULL((SELECT DiscountRial FROM #Awards WHERE AppliesTo='ORDER'),0);
 SELECT @Gross GrossRial,@LineDiscount LineDiscountRial,@OrderDiscount OrderDiscountRial,
 @Gross-@LineDiscount-@OrderDiscount PayableRial;
END;
GO

IF OBJECT_ID(N'dbo.CommerceCheckoutSubmissions',N'U') IS NULL
BEGIN
 CREATE TABLE dbo.CommerceCheckoutSubmissions (
  SubmissionID bigint IDENTITY PRIMARY KEY, ActorUserID int NOT NULL REFERENCES dbo.Users(UserID),
  RequestID uniqueidentifier NOT NULL, InputHash char(64) NOT NULL, Channel varchar(8) NOT NULL,
  CustomerPartyID int NOT NULL REFERENCES dbo.CrmParties(PartyID),
  Payment varchar(8) NOT NULL CHECK(Payment IN ('CASH','NON_CASH')), Notes nvarchar(1000) NULL,
  CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(), UNIQUE(ActorUserID,RequestID)
 );
 CREATE TABLE dbo.CommerceOrders (
  OrderID bigint IDENTITY PRIMARY KEY, SubmissionID bigint NOT NULL REFERENCES dbo.CommerceCheckoutSubmissions(SubmissionID),
  BrandID int NOT NULL REFERENCES dbo.CrmBrands(BrandID), SupplierPartyID int NOT NULL REFERENCES dbo.CrmParties(PartyID),
  MarketerPersonID int NULL REFERENCES dbo.CrmPersons(PersonID), ResponsibleName nvarchar(500) NOT NULL,
  BrandName nvarchar(200) NOT NULL, SupplierName nvarchar(500) NOT NULL,
  PayableRial decimal(38,0) NOT NULL CHECK(PayableRial>=0), PricingSnapshot nvarchar(max) NOT NULL CHECK(ISJSON(PricingSnapshot)=1),
  UNIQUE(SubmissionID,BrandID)
 );
 CREATE TABLE dbo.CommerceOrderLines (
  OrderID bigint NOT NULL REFERENCES dbo.CommerceOrders(OrderID), LineID int NOT NULL,
  ProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID), UnitID int NOT NULL REFERENCES dbo.PackagingTypes(PackagingTypeID),
  Quantity decimal(38,0) NOT NULL CHECK(Quantity>0), LineKind varchar(4) NOT NULL CHECK(LineKind IN ('BUY','GIFT')),
  PRIMARY KEY(OrderID,LineKind,LineID)
 );
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutReceipt @Actor int,@RequestID uniqueidentifier
AS
BEGIN
 SET NOCOUNT ON;
 SELECT s.InputHash,CONVERT(varchar(20),o.OrderID) OrderID,o.BrandName,o.SupplierName,o.ResponsibleName
 FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
 WHERE s.ActorUserID=@Actor AND s.RequestID=@RequestID ORDER BY o.OrderID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceCheckout
 @Actor int,@RequestID uniqueidentifier,@InputHash char(64),@Channel varchar(8),@Party int,@Payment varchar(8),
 @Notes nvarchar(1000),@Orders nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT=0 THROW 51335,'Checkout requires an active transaction.',1;
 DECLARE @Submission bigint,@PreviousHash char(64);
 SELECT @Submission=SubmissionID,@PreviousHash=InputHash FROM dbo.CommerceCheckoutSubmissions WITH(UPDLOCK,HOLDLOCK)
 WHERE ActorUserID=@Actor AND RequestID=@RequestID;
 IF @Submission IS NOT NULL
 BEGIN
  IF @PreviousHash<>@InputHash THROW 51334,'Request identifier was already used.',1;
  EXEC dbo.sp_GetCommerceCheckoutReceipt @Actor,@RequestID;
  RETURN;
 END;
 IF ISNULL(ISJSON(@Orders,ARRAY),0)<>1 OR NOT EXISTS(SELECT 1 FROM OPENJSON(@Orders))
  THROW 51331,'Checkout is empty.',1;
 DECLARE @Groups table(BrandID int PRIMARY KEY, SupplierID int, PersonID int NULL, Responsible nvarchar(500),
   BrandName nvarchar(200), SupplierName nvarchar(500), Payable decimal(38,0), Snapshot nvarchar(max), Items nvarchar(max));
 INSERT @Groups SELECT g.BrandID,g.SupplierID,g.PersonID,g.Responsible,g.BrandName,g.SupplierName,g.Payable,j.value,g.Items
 FROM OPENJSON(@Orders) j CROSS APPLY OPENJSON(j.value) WITH(
  BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID',PersonID int '$.group.MarketerPersonID',
  Responsible nvarchar(500) '$.group.ResponsibleName',BrandName nvarchar(200) '$.group.BrandName',
  SupplierName nvarchar(500) '$.group.SupplierName',Payable decimal(38,0) '$.summary.PayableRial',
  Items nvarchar(max) '$.items' AS JSON
 ) g;
 DECLARE @Brand int,@Items nvarchar(max);
 DECLARE brands CURSOR LOCAL FAST_FORWARD FOR SELECT BrandID,Items FROM @Groups ORDER BY BrandID;
 OPEN brands;FETCH NEXT FROM brands INTO @Brand,@Items;
 WHILE @@FETCH_STATUS=0
 BEGIN
  EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@Items,@PartyID=@Party,@Channel=@Channel,@RequiredBrand=@Brand,@ValidateOnly=1;
  FETCH NEXT FROM brands INTO @Brand,@Items;
 END;
 CLOSE brands;DEALLOCATE brands;
 INSERT dbo.CommerceCheckoutSubmissions(ActorUserID,RequestID,InputHash,Channel,CustomerPartyID,Payment,Notes)
 VALUES(@Actor,@RequestID,@InputHash,@Channel,@Party,@Payment,@Notes);
 SET @Submission=CONVERT(bigint,SCOPE_IDENTITY());
 INSERT dbo.CommerceOrders(SubmissionID,BrandID,SupplierPartyID,MarketerPersonID,ResponsibleName,BrandName,SupplierName,PayableRial,PricingSnapshot)
 SELECT @Submission,BrandID,SupplierID,PersonID,Responsible,BrandName,SupplierName,Payable,Snapshot FROM @Groups;
 INSERT dbo.CommerceOrderLines(OrderID,LineID,ProductID,UnitID,Quantity,LineKind)
 SELECT o.OrderID,CONVERT(int,j.[key])+1,x.ProductID,x.UnitID,x.Quantity,'BUY'
 FROM dbo.CommerceOrders o CROSS APPLY OPENJSON(o.PricingSnapshot,'$.items') j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity decimal(38,0) '$.quantity') x
 WHERE SubmissionID=@Submission
 UNION ALL
 SELECT o.OrderID,CONVERT(int,j.[key])+1,x.ProductID,x.UnitID,x.Quantity,'GIFT'
 FROM dbo.CommerceOrders o CROSS APPLY OPENJSON(o.PricingSnapshot,'$.awards') j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.GiftProductID',UnitID int '$.GiftUnitID',Quantity decimal(38,0) '$.GiftQuantity') x
 WHERE SubmissionID=@Submission;
 EXEC dbo.sp_GetCommerceCheckoutReceipt @Actor,@RequestID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders @Actor int,@Mode varchar(8)
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @OwnParty int;
 SELECT @OwnParty=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
 SELECT TOP(100) CONVERT(varchar(20),o.OrderID) OrderID,o.BrandName,o.SupplierName,o.ResponsibleName,
  CONVERT(varchar(38),o.PayableRial) PayableRial,s.CreatedAt,s.Payment,s.Notes,o.PricingSnapshot,
  COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) CustomerName
 FROM dbo.CommerceOrders o JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 WHERE (@Mode='CUSTOMER' AND (@OwnParty=s.CustomerPartyID OR s.ActorUserID=@Actor))
    OR (@Mode='SUPPLIER' AND @OwnParty=o.SupplierPartyID)
 ORDER BY o.OrderID DESC;
END;
GO

DECLARE @ProductMenu int,@Parent int,@MenuID int;
SELECT @ProductMenu=MenuID,@Parent=ParentID FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1;
IF @Parent IS NULL THROW 51336,'Active commerce menu is required.',1;
DECLARE @Entries table(Url nvarchar(500),Title nvarchar(200),Icon nvarchar(100));
INSERT @Entries VALUES(N'/commerce/checkout',N'ثبت سفارش مشتری',N'ShoppingCartOutlined'),
(N'/commerce/received-orders',N'سفارش‌های دریافتی',N'FileTextOutlined');
DECLARE @Url nvarchar(500),@Title nvarchar(200),@Icon nvarchar(100);
DECLARE menus CURSOR LOCAL FAST_FORWARD FOR SELECT Url,Title,Icon FROM @Entries ORDER BY Url;
OPEN menus;FETCH NEXT FROM menus INTO @Url,@Title,@Icon;
WHILE @@FETCH_STATUS=0
BEGIN
 IF NOT EXISTS(SELECT 1 FROM dbo.Menu WHERE Url=@Url)
 BEGIN
  DECLARE @Created table(Success int,Message nvarchar(500),MenuID numeric(38,0),MenuCode int);
  INSERT @Created EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=@Title,@MenuKind=N'PAGE',@Url=@Url,@Icon=@Icon;
  IF NOT EXISTS(SELECT 1 FROM @Created WHERE Success=1) THROW 51336,'Could not register order menu.',1;
  DELETE FROM @Created;
 END;
 SET @MenuID=NULL;
 SELECT @MenuID=MenuID FROM dbo.Menu WHERE Url=@Url AND ParentID=@Parent AND IsActive=1 AND IsVisible=1;
 IF @MenuID IS NULL THROW 51336,'Order menu is unavailable.',1;
 INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
 SELECT DISTINCT rm.RoleID,@MenuID,1,1 FROM dbo.RoleMenus rm JOIN dbo.Roles r ON r.RoleID=rm.RoleID AND r.IsActive=1
 WHERE rm.MenuID=@ProductMenu AND rm.IsActive=1 AND rm.CanView=1
 AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus m WHERE m.RoleID=rm.RoleID AND m.MenuID=@MenuID);
 FETCH NEXT FROM menus INTO @Url,@Title,@Icon;
END;
CLOSE menus;DEALLOCATE menus;
GO
