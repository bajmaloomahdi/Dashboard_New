-- Requires patches 217, 223 and 224, and the active gift and discount rule catalogs.
-- RAGA Visitor: scoped catalog, authorized customers and representative purchasing.

CREATE OR ALTER FUNCTION dbo.fn_VisitorPurchaseBrands(@Actor int)
RETURNS TABLE
AS RETURN
(
    SELECT rel.RelationID, agent.PartyID AS BuyerPartyID, b.BrandID, b.Name AS BrandName,
           supply.PartyBrandID, supplier.PartyID AS SupplierPartyID
    FROM dbo.Users u
    JOIN dbo.CrmPersons person ON person.PersonID=u.CrmPersonID AND person.IsActive=1 AND person.CooperationEndedAt IS NULL
    JOIN dbo.CrmCommercialOperatorAccess access ON access.PersonID=person.PersonID AND access.IsActive=1
    JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=access.RelationID AND rel.PersonID=person.PersonID AND rel.IsActive=1
    JOIN dbo.CrmParties agent ON agent.PartyID=rel.PartyID AND agent.CommercialRole='SALES_AGENT'
        AND agent.IsActive=1 AND agent.CooperationEndedAt IS NULL
    JOIN dbo.CrmPartyBrands represented ON represented.PartyID=agent.PartyID AND represented.IsActive=1
        AND represented.CommercialRelationship='SALES_AGENT'
    JOIN dbo.CrmBrands b ON b.BrandID=represented.BrandID AND b.IsActive=1
    JOIN dbo.CrmPartyBrands supply ON supply.BrandID=b.BrandID AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'
    JOIN dbo.CrmParties supplier ON supplier.PartyID=supply.PartyID AND supplier.CommercialRole='SUPPLIER'
        AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0 AND u.CrmPartyID IS NULL
        AND EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr
            JOIN dbo.CrmContactRoles role ON role.ContactRoleID=rr.RoleID AND role.IsActive=1
            WHERE rr.RelationID=rel.RelationID AND role.Code=N'PURCHASE_OPERATOR')
        AND (access.AllBrands=1 OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands allowed
            WHERE allowed.RelationID=rel.RelationID AND allowed.PartyBrandID=represented.PartyBrandID))
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorScope @Actor int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT BrandID,BrandName,SellerPartyID FROM dbo.fn_CrmCommercialSalesBrands(@Actor) ORDER BY BrandName,BrandID;
    SELECT scope.BrandID,scope.BrandName,scope.BuyerPartyID,
        COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) BuyerName
    FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
    JOIN dbo.CrmParties p ON p.PartyID=scope.BuyerPartyID
    ORDER BY scope.BrandName,scope.BrandID;
END;
GO

CREATE OR ALTER FUNCTION dbo.fn_VisitorOperatorProducts(@Actor int,@Channel varchar(8),@Brand int,@Party int)
RETURNS TABLE
AS RETURN
(
    SELECT p.ProductID
    FROM dbo.fn_CrmCommercialSalesProducts(@Actor) p
    WHERE @Channel='MARKETER' AND p.BrandID=@Brand
        AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,@Party))
    UNION ALL
    SELECT p.ProductID
    FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
    JOIN dbo.CommerceProducts p ON p.PartyBrandID=scope.PartyBrandID
        AND p.SupplierPartyID=scope.SupplierPartyID AND p.IsActive=1
    WHERE @Channel='PURCHASE' AND scope.BrandID=@Brand AND scope.BuyerPartyID=@Party
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorProduct @Actor int,@Channel varchar(8),@Brand int,@Party int,@Product int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ProductID FROM dbo.fn_VisitorOperatorProducts(@Actor,@Channel,@Brand,@Party) WHERE ProductID=@Product;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorPackagingFactors @Products nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH Factors AS (
        SELECT l.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(38,0),1) AS BaseUnits
        FROM dbo.CommerceProductPackagingLevels l JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID AND p.IsActive=1
        WHERE l.Position=0 AND l.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Products))
        UNION ALL
        SELECT l.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(38,0),f.BaseUnits*l.Factor)
        FROM Factors f JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=f.ProductID AND l.Position=f.Position+1
    )
    SELECT ProductID,PackagingTypeID,CONVERT(varchar(38),BaseUnits) BaseUnits FROM Factors;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorAuthorizedCustomers
    @Actor int,@Brand int,@Search nvarchar(150)=NULL,@Recent nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH Customers AS (
        SELECT TOP (50) eligible.PartyID,eligible.DisplayName,recent.Position
        FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,NULL) eligible
        JOIN dbo.CrmParties p ON p.PartyID=eligible.PartyID
        OUTER APPLY(SELECT MIN(TRY_CONVERT(int,[key])) Position FROM OPENJSON(@Recent)
            WHERE TRY_CONVERT(int,value)=eligible.PartyID) recent
        WHERE (@Recent IS NULL OR recent.Position IS NOT NULL)
            AND (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
        ORDER BY recent.Position,eligible.DisplayName,eligible.PartyID
    )
    SELECT c.PartyID,c.DisplayName,address.AddressText,contact.ContactValue
    FROM Customers c
    OUTER APPLY(SELECT TOP(1) a.AddressText FROM dbo.CrmAddresses a
        WHERE a.PartyID=c.PartyID AND a.IsActive=1 ORDER BY a.AddressID) address
    OUTER APPLY(SELECT TOP(1) d.ContactValue FROM dbo.CrmContacts d
        WHERE d.PartyID=c.PartyID AND d.IsActive=1 ORDER BY d.IsPrimary DESC,d.ContactID) contact
    ORDER BY c.Position,c.DisplayName,c.PartyID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorCatalog
    @Actor int,@Channel varchar(8),@Brand int,@Party int,@Search nvarchar(150)=NULL,
    @Category int=NULL,@Page int=1,@Size int=24,@Offer varchar(8)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Page IS NULL OR @Page<1 OR @Size IS NULL OR @Size NOT BETWEEN 1 AND 24
        OR (@Offer IS NOT NULL AND @Offer NOT IN ('GIFT','DISCOUNT'))
        THROW 51293,'Invalid catalog filters.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,@Party) WHERE @Channel='MARKETER')
        AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor)
            WHERE @Channel='PURCHASE' AND BrandID=@Brand AND BuyerPartyID=@Party)
        THROW 51330,'The selected brand or customer is outside the operator scope.',1;

    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.Barcode,p.ProductCategoryID
    INTO #VisitorProducts
    FROM dbo.fn_VisitorOperatorProducts(@Actor,@Channel,@Brand,@Party) authorized
    JOIN dbo.CommerceProducts p ON p.ProductID=authorized.ProductID
    WHERE EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u
        ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1);

    ;WITH Ancestors AS (
        SELECT DISTINCT c.ProductCategoryID AS Leaf,c.ProductCategoryID AS Ancestor,c.ParentCategoryID
        FROM #VisitorProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
        UNION ALL
        SELECT t.Leaf,c.ProductCategoryID,c.ParentCategoryID
        FROM Ancestors t JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.ParentCategoryID AND c.IsActive=1
    )
    SELECT Leaf,Ancestor INTO #VisitorCategories FROM Ancestors OPTION(MAXRECURSION 32767);

    DECLARE @Today date=CONVERT(date,SYSDATETIME());
    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName INTO #VisitorMatches
    FROM #VisitorProducts p
    WHERE (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ShortName)>0
        OR CHARINDEX(@Search,p.ProductCode)>0 OR CHARINDEX(@Search,p.Barcode)>0)
    AND (@Category IS NULL OR EXISTS(SELECT 1 FROM #VisitorCategories c WHERE c.Leaf=p.ProductCategoryID AND c.Ancestor=@Category))
    AND (@Offer IS NULL
        OR (@Offer='GIFT' AND EXISTS(
            SELECT 1 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
            JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,p.ProductID) AND g.IsActive=1
            WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
            AND (r.BrandID IS NULL OR r.BrandID=@Brand)
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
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
            AND (r.BrandID IS NULL OR r.BrandID=@Brand)
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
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
        WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
            AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
        ORDER BY d.DocumentID DESC) price
    ORDER BY p.Name,p.ProductID;

    SELECT l.ProductID,l.PackagingTypeID,u.Name
    FROM #VisitorPage p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
    JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;

    SELECT c.ProductCategoryID,c.ParentCategoryID,c.DisplayName FROM dbo.CrmProductCategories c
    WHERE EXISTS(SELECT 1 FROM #VisitorCategories v WHERE v.Ancestor=c.ProductCategoryID)
    ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID;
END;
GO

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
 ELSE IF @Channel='PURCHASE'
 BEGIN
  DECLARE @Buyer int;
  SELECT @Buyer=MIN(BuyerPartyID) FROM dbo.fn_VisitorPurchaseBrands(@Actor);
  IF @Buyer IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@Buyer)
   THROW 51330,'Checkout requires the authorized representative account.',1;
  SET @PartyID=@Buyer;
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
 JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER')
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID AND s.IsActive=1 AND s.CooperationEndedAt IS NULL
 WHERE x.Quantity>0;
 IF (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
  THROW 51331,'A product, brand, supplier, or packaging is unavailable.',1;
 IF EXISTS(SELECT 1 FROM @Lines GROUP BY BrandID HAVING COUNT(DISTINCT SupplierPartyID)>1)
  THROW 51332,'A brand has multiple suppliers in the cart.',1;

 IF @Channel='MARKETER'
 BEGIN
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
      SELECT 1 FROM dbo.fn_CrmCommercialSalesProducts(@Actor) available WHERE available.ProductID=l.ProductID
          AND available.BrandID=l.BrandID AND available.SupplierPartyID=l.SupplierPartyID))
   THROW 51335,'A brand or supplier is outside the order entry scope.',1;
  IF EXISTS (SELECT 1 FROM (SELECT DISTINCT BrandID FROM @Lines) requested
      WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,requested.BrandID,@PartyID)))
   THROW 51330,'The customer is outside the commercial seller scope for a brand.',1;
 END;

 IF @Channel='PURCHASE' AND EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
  SELECT 1 FROM dbo.fn_VisitorOperatorProducts(@Actor,'PURCHASE',l.BrandID,@PartyID) p WHERE p.ProductID=l.ProductID))
  THROW 51335,'A brand or supplier is outside the purchase scope.',1;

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
  CASE WHEN @Channel='MARKETER' THEN (SELECT MIN(SellerPartyID) FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE BrandID=q.BrandID) END AS OperationalSellerPartyID,
  p.PersonID MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(p.FirstName,N' ',p.LastName)),N''),q.SupplierName) ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 ORDER BY q.BrandName,q.BrandID;
 SELECT LineID,BrandID,Position,ProductID,UnitID,Quantity,ProductName,UnitName FROM @Lines ORDER BY LineID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceCheckout
 @Actor int,@RequestID uniqueidentifier,@InputHash char(64),@Channel varchar(8),@Party int,@Payment varchar(8),
 @Notes nvarchar(1000),@Orders nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT=0 THROW 51335,'Checkout requires an active transaction.',1;

 DECLARE @Submission bigint,@PreviousHash char(64),@Seller int,@PreviousSeller int,@AccessRelation int;
 IF @Channel IN ('MARKETER','PURCHASE')
 BEGIN
  SELECT @AccessRelation=a.RelationID FROM dbo.Users u
  JOIN dbo.CrmCommercialOperatorAccess a WITH(UPDLOCK,HOLDLOCK) ON a.PersonID=u.CrmPersonID AND a.IsActive=1
  WHERE u.UserID=@Actor AND u.IsActive=1;
  IF @Channel='MARKETER'
  BEGIN
   SELECT @Seller=MIN(SellerPartyID) FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE RelationID=@AccessRelation;
   IF @Seller IS NULL THROW 51330,'An active commercial seller is required.',1;
  END
  ELSE IF NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor)
      WHERE RelationID=@AccessRelation AND BuyerPartyID=@Party)
   THROW 51330,'An active purchasing representative is required.',1;
 END;
 SELECT @Submission=SubmissionID,@PreviousHash=InputHash,@PreviousSeller=OperationalSellerPartyID FROM dbo.CommerceCheckoutSubmissions WITH(UPDLOCK,HOLDLOCK)
 WHERE ActorUserID=@Actor AND RequestID=@RequestID;
 IF @Submission IS NOT NULL
 BEGIN
  IF @PreviousHash<>@InputHash OR (@Channel='MARKETER' AND (@PreviousSeller IS NULL OR @PreviousSeller<>@Seller)) THROW 51334,'Request identifier was already used.',1;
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

 IF @Channel='MARKETER' AND EXISTS (SELECT 1 FROM @Groups g WHERE
    ISNULL(TRY_CONVERT(int,JSON_VALUE(g.Snapshot,'$.group.OperationalSellerPartyID')),0)<>@Seller)
     THROW 51335,'The commercial seller has changed. Recalculate checkout.',1;
 IF @Channel='PURCHASE' AND EXISTS(SELECT 1 FROM @Groups g WHERE NOT EXISTS(
    SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
    WHERE scope.RelationID=@AccessRelation AND scope.BuyerPartyID=@Party
        AND scope.BrandID=g.BrandID AND scope.SupplierPartyID=g.SupplierID))
    THROW 51335,'The authorized supplier has changed. Recalculate checkout.',1;
 DECLARE @Brand int,@Items nvarchar(max);
 DECLARE brands CURSOR LOCAL FAST_FORWARD FOR SELECT BrandID,Items FROM @Groups ORDER BY BrandID;
 OPEN brands;FETCH NEXT FROM brands INTO @Brand,@Items;
 WHILE @@FETCH_STATUS=0
 BEGIN
  EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@Items,@PartyID=@Party,@Channel=@Channel,@RequiredBrand=@Brand,@ValidateOnly=1;
  FETCH NEXT FROM brands INTO @Brand,@Items;
 END;
 CLOSE brands;DEALLOCATE brands;
 INSERT dbo.CommerceCheckoutSubmissions(ActorUserID,RequestID,InputHash,Channel,CustomerPartyID,Payment,Notes,OperationalSellerPartyID)
 VALUES(@Actor,@RequestID,@InputHash,@Channel,@Party,@Payment,@Notes,@Seller);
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

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutReceipt @Actor int,@RequestID uniqueidentifier
AS
BEGIN
 SET NOCOUNT ON;
 SELECT s.InputHash,CONVERT(varchar(20),o.OrderID) OrderID,o.BrandName,o.SupplierName,o.ResponsibleName
 FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
 WHERE s.ActorUserID=@Actor AND s.RequestID=@RequestID
 AND (s.Channel<>'MARKETER' OR EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
     WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID))
 AND (s.Channel<>'PURCHASE' OR EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
     WHERE scope.BuyerPartyID=s.CustomerPartyID AND scope.BrandID=o.BrandID AND scope.SupplierPartyID=o.SupplierPartyID))
 ORDER BY o.OrderID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders @Actor int, @Mode varchar(8), @Channel varchar(8)=NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnParty int, @Active bit = 0, @CanViewAll bit = 0;
    SELECT @OwnParty = CrmPartyID, @Active = 1
    FROM dbo.Users
    WHERE UserID = @Actor AND IsActive = 1;

    IF @Mode = 'SUPPLIER' AND @Active = 1 AND EXISTS (
        SELECT 1 FROM dbo.fn_UserHasPermission(@Actor, N'COMMERCE_ORDERS_VIEW_ALL')
    )
        SET @CanViewAll = 1;

    SELECT TOP (100)
        CONVERT(varchar(20), o.OrderID) OrderID, o.BrandName, o.SupplierName, o.ResponsibleName,
        CONVERT(varchar(38), o.PayableRial) PayableRial, s.CreatedAt, s.Payment, s.Notes, o.PricingSnapshot,
        COALESCE(NULLIF(c.TradeName, N''), c.OfficialName) CustomerName
    FROM dbo.CommerceOrders o
    JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID = o.SubmissionID
    JOIN dbo.CrmParties c ON c.PartyID = s.CustomerPartyID
    WHERE @Active = 1 AND (@Channel IS NULL OR s.Channel=@Channel) AND (
        (@Mode = 'CUSTOMER' AND (
            (s.Channel<>'PURCHASE' AND @OwnParty=s.CustomerPartyID)
            OR (s.Channel='SHOP' AND s.ActorUserID=@Actor)
            OR (s.Channel='MARKETER' AND s.ActorUserID=@Actor AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
                WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID))
            OR (s.Channel='PURCHASE' AND s.ActorUserID=@Actor AND EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
                WHERE scope.BuyerPartyID=s.CustomerPartyID AND scope.BrandID=o.BrandID AND scope.SupplierPartyID=o.SupplierPartyID))
        ))
        OR (@Mode = 'SUPPLIER' AND (@CanViewAll = 1 OR EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
           WHERE scope.SellerPartyID=COALESCE(s.OperationalSellerPartyID,o.SupplierPartyID) AND scope.BrandID=o.BrandID)))
    )
    ORDER BY o.OrderID DESC;
END;
GO
