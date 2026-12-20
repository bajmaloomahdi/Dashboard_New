-- Requires patches 236, 239 and 241. Procedure-only change; existing rows, indexes and constraints are preserved.
-- Save returns an acknowledgment; the application obtains the authorized receipt after committing.

CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceCheckout
 @Actor int,@RequestID uniqueidentifier,@InputHash char(64),@Channel varchar(8),@Party int,@Payment varchar(8),
 @Notes nvarchar(1000),@Orders nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT=0 THROW 51335,'Checkout requires an active transaction.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
    THROW 51330,'Checkout requires an active account.',1;

 IF @Channel='SHOP' AND EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND CrmPartyID IS NULL)
 BEGIN
  DECLARE @CustomerAccessRelation int;
  SELECT @CustomerAccessRelation=a.RelationID FROM dbo.Users u
  JOIN dbo.CrmCommercialOperatorAccess a WITH(UPDLOCK,HOLDLOCK) ON a.PersonID=u.CrmPersonID AND a.IsActive=1
  WHERE u.UserID=@Actor;
  IF @CustomerAccessRelation IS NULL OR NOT EXISTS(
      SELECT 1 FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1 AND PartyID=@Party)
   THROW 51330,'An active gallery purchasing account is required.',1;
 END;
 DECLARE @Submission bigint,@PreviousHash char(64),@Seller int,@PreviousSeller int,@AccessRelation int,@Marketer int;
 IF @Channel IN ('MARKETER','PURCHASE')
 BEGIN
  SELECT @AccessRelation=a.RelationID,@Marketer=u.CrmPersonID FROM dbo.Users u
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
  SELECT @Submission AS SubmissionID,@PreviousHash AS InputHash,CAST(NULL AS int) AS OrderCount;
  RETURN;
 END;
 IF ISNULL(ISJSON(@Orders,ARRAY),0)<>1 OR NOT EXISTS(SELECT 1 FROM OPENJSON(@Orders))
  THROW 51331,'Checkout is empty.',1;
 DECLARE @Groups table(BrandID int PRIMARY KEY, SupplierID int NOT NULL, SellerID int NULL, PersonID int NULL, Responsible nvarchar(500),
   BrandName nvarchar(200), SupplierName nvarchar(500), Payable decimal(38,0), Snapshot nvarchar(max), Items nvarchar(max));
 INSERT @Groups(BrandID,SupplierID,PersonID,Responsible,BrandName,SupplierName,Payable,Snapshot,Items) SELECT g.BrandID,g.SupplierID,g.PersonID,g.Responsible,g.BrandName,g.SupplierName,g.Payable,j.value,g.Items
 FROM OPENJSON(@Orders) j CROSS APPLY OPENJSON(j.value) WITH(
  BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID',PersonID int '$.group.MarketerPersonID',
  Responsible nvarchar(500) '$.group.ResponsibleName',BrandName nvarchar(200) '$.group.BrandName',
  SupplierName nvarchar(500) '$.group.SupplierName',Payable decimal(38,0) '$.summary.PayableRial',
  Items nvarchar(max) '$.items' AS JSON
 ) g;

 IF EXISTS (SELECT 1 FROM @Groups g WHERE g.Payable IS NULL OR g.Items IS NULL OR EXISTS(
    SELECT 1 FROM OPENJSON(g.Items) i
    WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.SupplierPartyID=g.SupplierID
      AND p.ProductID=TRY_CONVERT(int,JSON_VALUE(i.value,'$.productId')))))
     THROW 51335,'A supplier or calculation no longer matches the order.',1;

 IF @Channel='MARKETER' AND EXISTS (SELECT 1 FROM @Groups g WHERE
    ISNULL(TRY_CONVERT(int,JSON_VALUE(g.Snapshot,'$.group.OperationalSellerPartyID')),0)<>@Seller
    OR ISNULL(g.PersonID,0)<>@Marketer)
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
-- Lock the submission key before writing any orders. The existing unique request key
 -- identifies the entire checkout, including every seller order.
 SAVE TRANSACTION CommerceCheckoutWrite;
 BEGIN TRY
 INSERT dbo.CommerceCheckoutSubmissions(ActorUserID,RequestID,InputHash,Channel,CustomerPartyID,Payment,Notes,OperationalSellerPartyID)
 VALUES(@Actor,@RequestID,@InputHash,@Channel,@Party,@Payment,@Notes,@Seller);
 SET @Submission=CONVERT(bigint,SCOPE_IDENTITY());

 UPDATE g SET SellerID=COALESCE(@Seller,g.SupplierID)
 FROM @Groups g;
 UPDATE g SET Snapshot=JSON_MODIFY(JSON_MODIFY(g.Snapshot,'$.group.OperationalSellerPartyID',g.SellerID),
     '$.group.OperationalSellerName',COALESCE(NULLIF(p.TradeName,N''),p.OfficialName))
 FROM @Groups g JOIN dbo.CrmParties p ON p.PartyID=g.SellerID;

 DECLARE @InsertedOrders table (SellerID int PRIMARY KEY, OrderID bigint NOT NULL UNIQUE);
 ;WITH SellerOrder AS (
    SELECT SellerID, MIN(BrandID) RepresentativeBrand,COUNT(*) BrandCount,SUM(Payable) Payable,
      SUM(TRY_CONVERT(decimal(38,0),JSON_VALUE(Snapshot,'$.summary.GrossRial'))) Gross,
      SUM(TRY_CONVERT(decimal(38,0),JSON_VALUE(Snapshot,'$.summary.LineDiscountRial'))) LineDiscount,
      SUM(TRY_CONVERT(decimal(38,0),JSON_VALUE(Snapshot,'$.summary.OrderDiscountRial'))) OrderDiscount
    FROM @Groups GROUP BY SellerID
 )
 INSERT dbo.CommerceOrders(SubmissionID,BrandID,SupplierPartyID,MarketerPersonID,ResponsibleName,BrandName,
     SupplierName,PayableRial,PricingSnapshot,OperationalSellerPartyID,OrderStatus)
 OUTPUT inserted.OperationalSellerPartyID,inserted.OrderID INTO @InsertedOrders(SellerID,OrderID)
 SELECT @Submission,g.BrandID,g.SupplierID,g.PersonID,g.Responsible,g.BrandName,g.SupplierName,s.Payable,
   CASE WHEN s.BrandCount=1 THEN g.Snapshot ELSE
     (SELECT JSON_QUERY(JSON_QUERY(g.Snapshot,'$.group')) AS [group],
        JSON_QUERY((SELECT x.productId,x.unitId,x.quantity FROM @Groups v
          CROSS APPLY OPENJSON(v.Items) j
          CROSS APPLY OPENJSON(j.value) WITH(productId int,unitId int,quantity int) x
          WHERE v.SellerID=s.SellerID ORDER BY v.BrandID,CONVERT(int,j.[key]) FOR JSON PATH)) AS items,
        JSON_QUERY((SELECT N'['+STRING_AGG(v.Snapshot,N',') WITHIN GROUP (ORDER BY v.BrandID)+N']'
          FROM @Groups v WHERE v.SellerID=s.SellerID)) AS segments,
        JSON_QUERY((SELECT CONVERT(varchar(38),s.Gross) GrossRial,CONVERT(varchar(38),s.LineDiscount) LineDiscountRial,
            CONVERT(varchar(38),s.OrderDiscount) OrderDiscountRial,CONVERT(varchar(38),s.Payable) PayableRial
          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS summary,
        CONVERT(bit,1) AS complete FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
   END,g.SellerID,CASE WHEN @Channel='PURCHASE' THEN 'CONFIRMED' ELSE 'PENDING' END
 FROM SellerOrder s JOIN @Groups g ON g.SellerID=s.SellerID AND g.BrandID=s.RepresentativeBrand;

 ;WITH AllLines AS (
   SELECT o.OrderID,g.BrandID,CONVERT(int,j.[key]) Position,x.ProductID,x.UnitID,x.Quantity,'BUY' LineKind
   FROM @InsertedOrders o JOIN @Groups g ON g.SellerID=o.SellerID
   CROSS APPLY OPENJSON(g.Items) j
   CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity decimal(38,0) '$.quantity') x
   UNION ALL
   SELECT o.OrderID,g.BrandID,CONVERT(int,j.[key]),x.ProductID,x.UnitID,x.Quantity,'GIFT'
   FROM @InsertedOrders o JOIN @Groups g ON g.SellerID=o.SellerID
   CROSS APPLY OPENJSON(g.Snapshot,'$.awards') j
   CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.GiftProductID',UnitID int '$.GiftUnitID',Quantity decimal(38,0) '$.GiftQuantity') x
 )
 INSERT dbo.CommerceOrderLines(OrderID,LineID,ProductID,UnitID,Quantity,LineKind)
 SELECT OrderID,ROW_NUMBER() OVER(PARTITION BY OrderID,LineKind ORDER BY BrandID,Position),ProductID,UnitID,Quantity,LineKind
 FROM AllLines OPTION (LOOP JOIN);
 SELECT @Submission AS SubmissionID,@InputHash AS InputHash,COUNT(*) AS OrderCount FROM @InsertedOrders;
 END TRY
 BEGIN CATCH
    IF XACT_STATE()=1 ROLLBACK TRANSACTION CommerceCheckoutWrite;
    THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutReceipt @Actor int,@RequestID uniqueidentifier,@WithState bit=0
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Submission bigint,@Channel varchar(8),@Customer int,@Seller int,@InputHash char(64),@State varchar(8)='MISSING';
 SELECT @Submission=SubmissionID,@Channel=Channel,@Customer=CustomerPartyID,@Seller=OperationalSellerPartyID,@InputHash=InputHash
 FROM dbo.CommerceCheckoutSubmissions s
 WHERE s.ActorUserID=@Actor AND s.RequestID=@RequestID
 AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0);
 IF @Submission IS NOT NULL SET @State='FOUND';
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) SET @State='DENIED';
 IF @Channel='SHOP' AND EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND CrmPartyID IS NULL)
  AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1 AND PartyID=@Customer)
 BEGIN SET @Submission=NULL; SET @State='DENIED'; END;
 DECLARE @ReceiptOrders table (OrderID bigint PRIMARY KEY,BrandID int,SupplierPartyID int,ResponsibleName nvarchar(500),
   BrandName nvarchar(200),SupplierName nvarchar(500),PayableRial decimal(38,0),PricingSnapshot nvarchar(max),
   OperationalSellerPartyID int,OrderStatus varchar(16));
 IF @Submission IS NOT NULL AND @State='FOUND'
  INSERT @ReceiptOrders SELECT OrderID,BrandID,SupplierPartyID,ResponsibleName,BrandName,SupplierName,PayableRial,
      PricingSnapshot,OperationalSellerPartyID,OrderStatus
  FROM dbo.CommerceOrders WITH (FORCESEEK)
  WHERE SubmissionID=@Submission;
 IF @Submission IS NOT NULL AND @Channel IN ('MARKETER','PURCHASE')
 BEGIN
 IF EXISTS (
    SELECT 1 FROM @ReceiptOrders o
    OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') v
    CROSS APPLY (SELECT COALESCE(TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID')),o.BrandID) BrandID,
        COALESCE(TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.SupplierPartyID')),o.SupplierPartyID) SupplierID) b
    WHERE (
       (@Channel='MARKETER' AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
         WHERE scope.SellerPartyID=COALESCE(o.OperationalSellerPartyID,@Seller) AND scope.BrandID=b.BrandID))
       OR (@Channel='PURCHASE' AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
         WHERE scope.BuyerPartyID=@Customer AND scope.BrandID=b.BrandID AND scope.SupplierPartyID=b.SupplierID))
    )
 ) BEGIN SET @Submission=NULL; SET @State='DENIED'; END;
 END;
 IF @WithState=1
  SELECT @State AS ReceiptState,CASE WHEN @State='FOUND' THEN @Submission END AS SubmissionID,
    CASE WHEN @State='FOUND' THEN @InputHash END AS InputHash,
    CASE WHEN @State='FOUND' THEN (SELECT COUNT(*) FROM @ReceiptOrders) END AS OrderCount;
 SELECT @InputHash InputHash,CONVERT(varchar(20),o.OrderID) OrderID,COALESCE(labels.Brands,o.BrandName) BrandName,
   o.SupplierName,o.ResponsibleName,
   COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),seller.TradeName,seller.OfficialName,o.SupplierName) OperationalSellerName,
   CONVERT(varchar(38),o.PayableRial) PayableRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial') GrossRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial') LineDiscountRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial') OrderDiscountRial,
   (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount,
   (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='GIFT') GiftLineCount,
   gifts.Names AS GiftSummary,
   CASE WHEN @Channel='PURCHASE' THEN COALESCE(o.OrderStatus,'CONFIRMED') ELSE ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') END AS Status
 FROM @ReceiptOrders o
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=COALESCE(o.OperationalSellerPartyID,@Seller)
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),JSON_VALUE(j.value,'$.group.BrandName')),N'، ')
    WITHIN GROUP (ORDER BY CONVERT(int,j.[key])) Brands FROM OPENJSON(o.PricingSnapshot,'$.segments') j) labels
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),CONCAT(a.Quantity,N' ',a.UnitName,N' ',a.ProductName)),N'، ') Names
    FROM OPENJSON(COALESCE(JSON_QUERY(o.PricingSnapshot,'$.segments'),N'['+o.PricingSnapshot+N']')) seg
    CROSS APPLY OPENJSON(seg.value,'$.awards') WITH (
        Quantity nvarchar(38) '$.GiftQuantity',UnitName nvarchar(200) '$.GiftUnit',
        ProductName nvarchar(200) '$.GiftProductName') a) gifts
 WHERE @State='FOUND'
 ORDER BY o.OrderID;
END;
GO
