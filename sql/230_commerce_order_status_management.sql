-- Depends on patch 229. Legacy NULL/CONFIRMED orders are read as PENDING.
IF COL_LENGTH('dbo.CommerceOrders','StatusVersion') IS NULL
    ALTER TABLE dbo.CommerceOrders ADD StatusVersion int NOT NULL
       CONSTRAINT DF_CommerceOrders_StatusVersion DEFAULT (0);
IF OBJECT_ID('dbo.CommerceOrderStatusHistory','U') IS NULL
BEGIN
    CREATE TABLE dbo.CommerceOrderStatusHistory (
        OrderID bigint NOT NULL REFERENCES dbo.CommerceOrders(OrderID),
        StatusVersion int NOT NULL CHECK (StatusVersion>0),
        RequestID uniqueidentifier NOT NULL,
        PreviousStatus varchar(16) NOT NULL,
        NewStatus varchar(16) NOT NULL,
        ChangedBy int NOT NULL,
        ChangedAt datetime2(3) NOT NULL,
        Reason nvarchar(1000) NULL,
        CONSTRAINT PK_CommerceOrderStatusHistory PRIMARY KEY(OrderID,StatusVersion),
        CONSTRAINT UQ_CommerceOrderStatusHistory_Request UNIQUE(OrderID,RequestID),
        CONSTRAINT CK_CommerceOrderStatusHistory_Transition CHECK (
            (PreviousStatus='PENDING' AND NewStatus IN ('APPROVED','REJECTED'))
            OR (PreviousStatus IN ('APPROVED','REJECTED') AND NewStatus='PENDING')),
        CONSTRAINT CK_CommerceOrderStatusHistory_Reason CHECK (
            NewStatus='APPROVED' OR (Reason IS NOT NULL AND LEN(TRIM(Reason))>0))
    );
END;
INSERT dbo.Permissions (PermissionCode,PermissionName,PermissionGroup)
SELECT p.Code,p.Label,N'بازرگانی و فروش'
FROM (VALUES (N'COMMERCE_ORDERS_APPROVE',N'تأیید سفارش دریافتی'),
    (N'COMMERCE_ORDERS_REJECT',N'رد سفارش دریافتی'),
    (N'COMMERCE_ORDERS_RETURN',N'بازگرداندن وضعیت سفارش دریافتی')) p(Code,Label)
WHERE NOT EXISTS (SELECT 1 FROM dbo.Permissions v WHERE v.PermissionCode=p.Code);
GO

CREATE OR ALTER FUNCTION dbo.fn_CommerceReceivedOrderScope(@Actor int)
RETURNS TABLE
AS RETURN
(
    WITH Viewer AS (
        SELECT u.UserID,u.UserType,u.CrmPartyID,u.CrmPersonID
        FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0
         AND EXISTS (
            SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
            JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
            JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
            WHERE ur.UserID=u.UserID AND ur.IsActive=1 AND m.Url IN ('/commerce/received-orders','commerce/received-orders'))
    ), ActiveSellers AS (
        SELECT PartyID FROM dbo.CrmParties WHERE IsActive=1 AND CooperationEndedAt IS NULL
        AND CommercialRole IN ('SUPPLIER','SALES_AGENT')
    )
    SELECT CONVERT(int,NULL) SellerID,CONVERT(bit,1) AllSellers
    FROM Viewer WHERE UserType='INTERNAL'
      AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_ORDERS_VIEW_ALL'))
    UNION ALL
    SELECT s.PartyID,CONVERT(bit,0)
    FROM Viewer u JOIN ActiveSellers s ON s.PartyID=u.CrmPartyID WHERE u.UserType='PARTY'
    UNION ALL
    SELECT DISTINCT r.PartyID,CONVERT(bit,0)
    FROM Viewer u
    JOIN dbo.CrmPersons p ON p.PersonID=u.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
    JOIN dbo.CrmCommercialOperatorAccess a ON a.PersonID=p.PersonID AND a.IsActive=1
    JOIN dbo.CrmPartyPersonRelations r ON r.RelationID=a.RelationID AND r.PersonID=p.PersonID AND r.IsActive=1
    JOIN ActiveSellers s ON s.PartyID=r.PartyID
    WHERE u.UserType='PERSON' AND EXISTS (
        SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles cr ON cr.ContactRoleID=rr.RoleID
        WHERE rr.RelationID=r.RelationID AND cr.IsActive=1 AND cr.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceReceivedOrderStatus @Actor int,@OrderID bigint
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Version int,@Status varchar(16);
    SELECT @Version=o.StatusVersion,@Status=ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING')
    FROM dbo.CommerceOrders o JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
    WHERE o.OrderID=@OrderID AND s.Channel IN ('SHOP','MARKETER')
      AND EXISTS (SELECT 1 FROM dbo.fn_CommerceReceivedOrderScope(@Actor) v
         WHERE v.AllSellers=1 OR v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
    IF @Version IS NULL THROW 51330,'Order list access is not available.',1;

    SELECT @Version StatusVersion,@Status Status,
        CONVERT(bit,IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_ORDERS_APPROVE')),1,0)) CanApprove,
        CONVERT(bit,IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_ORDERS_REJECT')),1,0)) CanReject,
        CONVERT(bit,IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_ORDERS_RETURN')),1,0)) CanReturn;

    SELECT h.StatusVersion,h.PreviousStatus,h.NewStatus,h.ChangedBy,
        NULLIF(TRIM(CONCAT(u.FirstName,N' ',u.LastName)),N'') ChangedByName,h.ChangedAt,h.Reason
    FROM dbo.CommerceOrderStatusHistory h LEFT JOIN dbo.Users u ON u.UserID=h.ChangedBy
    WHERE h.OrderID=@OrderID AND h.StatusVersion<=@Version ORDER BY h.StatusVersion DESC;

    SELECT DISTINCT p.ProductID,p.ProductCode,b.Name BrandName FROM dbo.CommerceOrderLines l
    JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID
    LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID
    LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE l.OrderID=@OrderID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ChangeCommerceReceivedOrderStatus
    @Actor int,@OrderID bigint,@StatusVersion int,@RequestID uniqueidentifier,
    @NewStatus varchar(16),@Reason nvarchar(1000)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 51333,'An enclosing status and notification transaction is required.',1;
    SET @Reason=NULLIF(TRIM(@Reason),N'');
    IF @NewStatus IS NULL OR @NewStatus COLLATE Latin1_General_100_BIN2 NOT IN ('PENDING','APPROVED','REJECTED')
        OR @StatusVersion IS NULL OR @StatusVersion NOT BETWEEN 0 AND 2147483646 OR @RequestID IS NULL
        OR (@NewStatus<>'APPROVED' AND @Reason IS NULL)
        THROW 51332,'Invalid status or missing reason.',1;
    DECLARE @Permission nvarchar(60)=CASE @NewStatus WHEN 'APPROVED' THEN N'COMMERCE_ORDERS_APPROVE'
        WHEN 'REJECTED' THEN N'COMMERCE_ORDERS_REJECT' ELSE N'COMMERCE_ORDERS_RETURN' END;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,@Permission))
        THROW 51330,'Order action access is not available.',1;

    DECLARE @Current varchar(16),@CurrentVersion int,@Customer int,@Submitter int,
        @Channel varchar(8),@Seller int,@Brand int,@Snapshot nvarchar(max),@SupplierName nvarchar(500);
    SELECT @Current=ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),@CurrentVersion=o.StatusVersion,
        @Customer=s.CustomerPartyID,@Submitter=s.ActorUserID,@Channel=s.Channel,@Brand=o.BrandID,
        @Seller=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID),
        @Snapshot=o.PricingSnapshot,@SupplierName=o.SupplierName
    FROM dbo.CommerceOrders o WITH (UPDLOCK)
    JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
    WHERE o.OrderID=@OrderID AND s.Channel IN ('SHOP','MARKETER')
      AND EXISTS (SELECT 1 FROM dbo.fn_CommerceReceivedOrderScope(@Actor) v
         WHERE v.AllSellers=1 OR v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
    IF @Current IS NULL THROW 51330,'Order action access is not available.',1;

    IF EXISTS (SELECT 1 FROM dbo.CommerceOrderStatusHistory WHERE OrderID=@OrderID AND RequestID=@RequestID)
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CommerceOrderStatusHistory WHERE OrderID=@OrderID AND RequestID=@RequestID
            AND ChangedBy=@Actor AND StatusVersion=@StatusVersion+1 AND NewStatus=@NewStatus
            AND ISNULL(Reason,N'') COLLATE Latin1_General_100_BIN2=ISNULL(@Reason,N'') COLLATE Latin1_General_100_BIN2)
            THROW 51331,'Request was already used with different data.',1;
        SELECT CONVERT(bit,1) Replayed;
        RETURN;
    END;
    IF @CurrentVersion<>@StatusVersion OR NOT (
        (@Current='PENDING' AND @NewStatus IN ('APPROVED','REJECTED'))
        OR (@Current IN ('APPROVED','REJECTED') AND @NewStatus='PENDING'))
        THROW 51331,'Order status changed or the transition is invalid.',1;

    UPDATE dbo.CommerceOrders SET OrderStatus=@NewStatus,StatusVersion=StatusVersion+1 WHERE OrderID=@OrderID;
    INSERT dbo.CommerceOrderStatusHistory(OrderID,StatusVersion,RequestID,PreviousStatus,NewStatus,ChangedBy,ChangedAt,Reason)
    VALUES(@OrderID,@CurrentVersion+1,@RequestID,@Current,@NewStatus,@Actor,SYSDATETIME(),@Reason);

    SELECT CONVERT(bit,0) Replayed,
        (SELECT MIN(MessageTypeID) FROM dbo.MessageTypes WHERE IsActive=1
            AND REPLACE(REPLACE(MessageTypeName,NCHAR(8204),N''),N' ',N'')=N'اطلاعرسانی') MessageTypeID,
        (SELECT MIN(msgPriorityID) FROM dbo.msgPriorities WHERE IsActive=1 AND Code=N'101') PriorityID,
        COALESCE(JSON_VALUE(@Snapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),
            seller.OfficialName,@SupplierName) SellerName,
        (SELECT STRING_AGG(CONVERT(nvarchar(max),u.UserID),N',')
         FROM dbo.Users u WHERE u.IsActive=1 AND u.IsLocked=0 AND u.UserID<>@Actor AND (
            (u.UserType='PARTY' AND u.CrmPartyID=@Customer)
            OR (@Channel='MARKETER' AND u.UserID=@Submitter AND u.CrmPersonID IS NOT NULL AND u.CrmPartyID IS NULL
                AND EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Submitter) scope
                    WHERE scope.SellerPartyID=@Seller AND scope.BrandID=@Brand)
                AND NOT EXISTS (SELECT 1 FROM OPENJSON(@Snapshot,'$.segments') v
                    WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Submitter) scope
                        WHERE scope.SellerPartyID=@Seller AND scope.BrandID=TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID'))))
            ))) Recipients
    FROM dbo.CrmParties seller WHERE seller.PartyID=@Seller;
END;
GO


CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutReceipt @Actor int,@RequestID uniqueidentifier
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Submission bigint,@Channel varchar(8),@Customer int,@Seller int;
 SELECT @Submission=SubmissionID,@Channel=Channel,@Customer=CustomerPartyID,@Seller=OperationalSellerPartyID
 FROM dbo.CommerceCheckoutSubmissions s
 WHERE s.ActorUserID=@Actor AND s.RequestID=@RequestID
 AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0);
 IF EXISTS (
    SELECT 1 FROM dbo.CommerceOrders o
    OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') v
    CROSS APPLY (SELECT COALESCE(TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID')),o.BrandID) BrandID,
        COALESCE(TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.SupplierPartyID')),o.SupplierPartyID) SupplierID) b
    WHERE o.SubmissionID=@Submission AND (
       (@Channel='MARKETER' AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
         WHERE scope.SellerPartyID=COALESCE(o.OperationalSellerPartyID,@Seller) AND scope.BrandID=b.BrandID))
       OR (@Channel='PURCHASE' AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
         WHERE scope.BuyerPartyID=@Customer AND scope.BrandID=b.BrandID AND scope.SupplierPartyID=b.SupplierID))
    )
 ) SET @Submission=NULL;
 SELECT s.InputHash,CONVERT(varchar(20),o.OrderID) OrderID,COALESCE(labels.Brands,o.BrandName) BrandName,
   o.SupplierName,o.ResponsibleName,
   COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),seller.TradeName,seller.OfficialName,o.SupplierName) OperationalSellerName,
   CONVERT(varchar(38),o.PayableRial) PayableRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial') GrossRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial') LineDiscountRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial') OrderDiscountRial,
   (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount,
   (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='GIFT') GiftLineCount,
   gifts.Names AS GiftSummary,
   CASE WHEN s.Channel='PURCHASE' THEN COALESCE(o.OrderStatus,'CONFIRMED') ELSE ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') END AS Status
 FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID)
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),JSON_VALUE(j.value,'$.group.BrandName')),N'، ')
    WITHIN GROUP (ORDER BY CONVERT(int,j.[key])) Brands FROM OPENJSON(o.PricingSnapshot,'$.segments') j) labels
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),CONCAT(a.Quantity,N' ',a.UnitName,N' ',a.ProductName)),N'، ') Names
    FROM OPENJSON(COALESCE(JSON_QUERY(o.PricingSnapshot,'$.segments'),N'['+o.PricingSnapshot+N']')) seg
    CROSS APPLY OPENJSON(seg.value,'$.awards') WITH (
        Quantity nvarchar(38) '$.GiftQuantity',UnitName nvarchar(200) '$.GiftUnit',
        ProductName nvarchar(200) '$.GiftProductName') a) gifts
 WHERE s.SubmissionID=@Submission
 ORDER BY o.OrderID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceCheckout
 @Actor int,@RequestID uniqueidentifier,@InputHash char(64),@Channel varchar(8),@Party int,@Payment varchar(8),
 @Notes nvarchar(1000),@Orders nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT=0 THROW 51335,'Checkout requires an active transaction.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
    THROW 51330,'Checkout requires an active account.',1;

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
  EXEC dbo.sp_GetCommerceCheckoutReceipt @Actor,@RequestID;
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

 ;WITH SellerOrder AS (
    SELECT SellerID, MIN(BrandID) RepresentativeBrand,COUNT(*) BrandCount,SUM(Payable) Payable,
      SUM(TRY_CONVERT(decimal(38,0),JSON_VALUE(Snapshot,'$.summary.GrossRial'))) Gross,
      SUM(TRY_CONVERT(decimal(38,0),JSON_VALUE(Snapshot,'$.summary.LineDiscountRial'))) LineDiscount,
      SUM(TRY_CONVERT(decimal(38,0),JSON_VALUE(Snapshot,'$.summary.OrderDiscountRial'))) OrderDiscount
    FROM @Groups GROUP BY SellerID
 )
 INSERT dbo.CommerceOrders(SubmissionID,BrandID,SupplierPartyID,MarketerPersonID,ResponsibleName,BrandName,
     SupplierName,PayableRial,PricingSnapshot,OperationalSellerPartyID,OrderStatus)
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
   FROM dbo.CommerceOrders o JOIN @Groups g ON g.SellerID=o.OperationalSellerPartyID
   CROSS APPLY OPENJSON(g.Items) j
   CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity decimal(38,0) '$.quantity') x
   WHERE o.SubmissionID=@Submission
   UNION ALL
   SELECT o.OrderID,g.BrandID,CONVERT(int,j.[key]),x.ProductID,x.UnitID,x.Quantity,'GIFT'
   FROM dbo.CommerceOrders o JOIN @Groups g ON g.SellerID=o.OperationalSellerPartyID
   CROSS APPLY OPENJSON(g.Snapshot,'$.awards') j
   CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.GiftProductID',UnitID int '$.GiftUnitID',Quantity decimal(38,0) '$.GiftQuantity') x
   WHERE o.SubmissionID=@Submission
 )
 INSERT dbo.CommerceOrderLines(OrderID,LineID,ProductID,UnitID,Quantity,LineKind)
 SELECT OrderID,ROW_NUMBER() OVER(PARTITION BY OrderID,LineKind ORDER BY BrandID,Position),ProductID,UnitID,Quantity,LineKind
 FROM AllLines;
 EXEC dbo.sp_GetCommerceCheckoutReceipt @Actor,@RequestID;
 END TRY
 BEGIN CATCH
    IF XACT_STATE()=1 ROLLBACK TRANSACTION CommerceCheckoutWrite;
    THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders
    @Actor int, @Mode varchar(8), @Channel varchar(8)=NULL,
    @Search nvarchar(150)=NULL, @FromDate date=NULL, @ThroughDate date=NULL,
    @Page int=1, @Size int=100, @OrderIDs nvarchar(max)=NULL, @Status varchar(16)=NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @Mode='MARKETER'
    BEGIN
        IF @Page IS NULL OR @Page<1 OR @Size IS NULL OR @Size NOT BETWEEN 1 AND 100
           OR (@OrderIDs IS NOT NULL AND ISNULL(ISJSON(@OrderIDs,ARRAY),0)<>1)
           OR (SELECT COUNT(*) FROM OPENJSON(@OrderIDs))>100
           OR (@Status IS NOT NULL AND @Status NOT IN ('PENDING','APPROVED','REJECTED'))
            THROW 51293,'Invalid marketer history filters.',1;

        DECLARE @SearchTerm nvarchar(150)=NULLIF(LTRIM(RTRIM(@Search)),N'');
        DECLARE @SearchCode nvarchar(150)=TRANSLATE(@SearchTerm,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
        SELECT o.OrderID
        INTO #MarketerOrderMatches
        FROM dbo.CommerceOrders o
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        WHERE s.Channel='MARKETER' AND s.ActorUserID=@Actor
          AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1
              AND u.IsLocked=0 AND u.CrmPersonID IS NOT NULL AND u.CrmPartyID IS NULL)
          AND EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
              WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID)
          AND NOT EXISTS (
              SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') v
              WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
                  WHERE scope.SellerPartyID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID)
                    AND scope.BrandID=TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID'))))
          AND (@Status IS NULL OR ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING')=@Status)
          AND (@OrderIDs IS NULL OR EXISTS (SELECT 1 FROM OPENJSON(@OrderIDs) requested
              WHERE TRY_CONVERT(bigint,requested.value)=o.OrderID))
          AND (@FromDate IS NULL OR s.CreatedAt>=@FromDate)
          AND (@ThroughDate IS NULL OR CONVERT(date,s.CreatedAt)<=@ThroughDate)
          AND (@SearchTerm IS NULL OR CHARINDEX(@SearchTerm,c.OfficialName)>0
              OR CHARINDEX(@SearchTerm,c.TradeName)>0 OR CHARINDEX(@SearchTerm,o.BrandName)>0
              OR CHARINDEX(@SearchCode,CONVERT(varchar(20),o.OrderID))>0);

        SELECT COUNT(*) AS Total FROM #MarketerOrderMatches;
        ;WITH PageOrders AS (
            SELECT OrderID FROM #MarketerOrderMatches
            ORDER BY OrderID DESC
            OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY
        )
        SELECT CONVERT(varchar(20),o.OrderID) AS OrderID,o.BrandName,o.SupplierName,o.ResponsibleName,
            CONVERT(varchar(38),o.PayableRial) AS PayableRial,s.CreatedAt,s.Payment,s.Notes,o.PricingSnapshot,
            COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) AS CustomerName,
            CONVERT(varchar(20),s.CustomerPartyID) AS CustomerCode,
            COALESCE(NULLIF(seller.TradeName,N''),seller.OfficialName) AS OperationalSellerName,
            (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') AS ItemCount,
            ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') AS Status,
            h.ChangedAt StatusChangedAt,IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason
        FROM PageOrders p
        JOIN dbo.CommerceOrders o ON o.OrderID=p.OrderID
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        LEFT JOIN dbo.CrmParties seller ON seller.PartyID=s.OperationalSellerPartyID
        LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=o.StatusVersion
        WHERE s.Channel='MARKETER' AND s.ActorUserID=@Actor
        ORDER BY o.OrderID DESC;
        RETURN;
    END;

    DECLARE @OwnParty int, @Active bit = 0, @CanViewAll bit = 0;
    SELECT @OwnParty = CrmPartyID, @Active = 1
    FROM dbo.Users
    WHERE UserID = @Actor AND IsActive = 1;

    IF @Mode = 'SUPPLIER' AND @Active = 1 AND EXISTS (
        SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND UserType=N'INTERNAL' AND IsLocked=0
    ) AND EXISTS (
        SELECT 1 FROM dbo.fn_UserHasPermission(@Actor, N'COMMERCE_ORDERS_VIEW_ALL')
    )
        SET @CanViewAll = 1;

    SELECT TOP (100)
        CONVERT(varchar(20), o.OrderID) OrderID, o.BrandName, o.SupplierName, o.ResponsibleName,
        CONVERT(varchar(38), o.PayableRial) PayableRial, s.CreatedAt, s.Payment, s.Notes, o.PricingSnapshot,
        CASE WHEN s.Channel='PURCHASE' THEN COALESCE(o.OrderStatus,'CONFIRMED') ELSE ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') END Status,h.ChangedAt StatusChangedAt,
        IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason,
        COALESCE(NULLIF(c.TradeName, N''), c.OfficialName) CustomerName
    FROM dbo.CommerceOrders o
    JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID = o.SubmissionID
    JOIN dbo.CrmParties c ON c.PartyID = s.CustomerPartyID
    LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=o.StatusVersion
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

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceOrderPage
 @Actor int,@Mode varchar(8),@Filters nvarchar(max)=N'{}',@Page int=1,@Size int=25,
 @Sort varchar(20)='order',@Direction varchar(4)='desc'
AS
BEGIN
 SET NOCOUNT ON;
 IF @Mode NOT IN ('RECEIVED','SHOP') OR @Page NOT BETWEEN 1 AND 1000000 OR @Size NOT BETWEEN 1 AND 100
   OR ISNULL(ISJSON(@Filters,OBJECT),0)<>1 OR @Direction NOT IN ('asc','desc')
   THROW 51293,'Invalid order filters.',1;

 DECLARE @Type nvarchar(10),@OwnParty int;
 SELECT @Type=UserType,@OwnParty=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0;
 IF @Type IS NULL OR (@Mode='SHOP' AND (@Type<>'PARTY' OR @OwnParty IS NULL))
   THROW 51330,'Order list access is not available.',1;
 IF @Mode='RECEIVED' AND NOT EXISTS (
    SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
    JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
    JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
    WHERE ur.UserID=@Actor AND ur.IsActive=1 AND m.Url IN ('/commerce/received-orders','commerce/received-orders')
 ) THROW 51330,'Received order menu access is required.',1;

 IF @Mode='RECEIVED' AND @Type='INTERNAL'
   AND NOT EXISTS(SELECT 1 FROM dbo.fn_CommerceReceivedOrderScope(@Actor))
   THROW 51330,'Explicit internal order permission is required.',1;

 SELECT o.OrderID,s.CustomerPartyID AS CustomerID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) CustomerName,
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName) AS OperationalSellerName,
    seller.CommercialRole SellerRole,COALESCE(names.Suppliers,o.SupplierName) SupplierName,COALESCE(names.Brands,o.BrandName) BrandName,
    o.MarketerPersonID,o.ResponsibleName,
    IIF(o.MarketerPersonID IS NULL,NULL,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),o.ResponsibleName)) MarketerName,
    s.Channel,s.CreatedAt,s.Payment,o.PayableRial,o.StatusVersion,ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') Status,
    TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial')) GrossRial,
    TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial'))+
      TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial')) DiscountRial,
    (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount
 INTO #VisibleOrders
 FROM dbo.CommerceOrders o JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID
 LEFT JOIN dbo.CrmPersons person ON person.PersonID=o.MarketerPersonID
 OUTER APPLY(SELECT
    (SELECT STRING_AGG(CONVERT(nvarchar(max),BrandName),N'، ') WITHIN GROUP (ORDER BY BrandName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.BrandName') BrandName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) brands) Brands,
    (SELECT STRING_AGG(CONVERT(nvarchar(max),SupplierName),N'، ') WITHIN GROUP (ORDER BY SupplierName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.SupplierName') SupplierName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) suppliers) Suppliers
 ) names
 WHERE s.Channel IN ('SHOP','MARKETER') AND
   ((@Mode='SHOP' AND s.CustomerPartyID=@OwnParty) OR
    (@Mode='RECEIVED' AND EXISTS (
        SELECT 1 FROM dbo.fn_CommerceReceivedOrderScope(@Actor) v
        WHERE v.AllSellers=1 OR v.SellerID=ids.SellerID)));

 SELECT o.OrderID,COALESCE(b.BrandID,o.BrandID) BrandID,COALESCE(b.BrandName,o.BrandName) BrandName,
    COALESCE(b.SupplierID,o.SupplierPartyID) SupplierID,COALESCE(b.SupplierName,o.SupplierName) SupplierName
 INTO #VisibleBrands
 FROM #VisibleOrders v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') WITH (
    BrandID int '$.group.BrandID',BrandName nvarchar(200) '$.group.BrandName',
    SupplierID int '$.group.SupplierPartyID',SupplierName nvarchar(500) '$.group.SupplierName') b;

 DECLARE @Search nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.search')),N''),
    @Number nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.order')),N''),
    @From date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.from')),
    @Through date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.through'));
 DECLARE @SearchCode nvarchar(150)=TRANSLATE(@Search,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
 SET @Number=TRANSLATE(@Number,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
 SELECT v.* INTO #Matching FROM #VisibleOrders v
 WHERE (@Search IS NULL OR CHARINDEX(@SearchCode,CONVERT(varchar(20),v.OrderID))>0 OR CHARINDEX(@Search,v.OperationalSellerName)>0)
 AND (@Number IS NULL OR CHARINDEX(@Number,CONVERT(varchar(20),v.OrderID))>0)
 AND (@From IS NULL OR v.CreatedAt>=@From) AND (@Through IS NULL OR CONVERT(date,v.CreatedAt)<=@Through)
 AND (JSON_VALUE(@Filters,'$.status') IS NULL OR JSON_VALUE(@Filters,'$.status')=v.Status)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.statuses'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.statuses') WHERE value=v.Status))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.ids'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.ids') WHERE TRY_CONVERT(bigint,value)=v.OrderID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.customers'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.customers') WHERE TRY_CONVERT(int,value)=v.CustomerID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.sellers'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.sellers') WHERE TRY_CONVERT(int,value)=v.SellerID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.agents'))
      OR (v.SellerRole='SALES_AGENT' AND EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.agents') WHERE TRY_CONVERT(int,value)=v.SellerID)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.marketers'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.marketers') WHERE TRY_CONVERT(int,value)=v.MarketerPersonID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.channels'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.channels') WHERE value=v.Channel))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.brands'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.brands') j JOIN #VisibleBrands b ON b.BrandID=TRY_CONVERT(int,j.value) WHERE b.OrderID=v.OrderID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.suppliers'))
      OR EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.suppliers') j JOIN #VisibleBrands b ON b.SupplierID=TRY_CONVERT(int,j.value) WHERE b.OrderID=v.OrderID));

 SELECT COUNT(*) Total FROM #Matching;
 WITH Sorted AS (
  SELECT m.*,ROW_NUMBER() OVER(ORDER BY
    CASE WHEN @Direction='asc' AND @Sort='order' THEN m.OrderID END,
    CASE WHEN @Direction='desc' AND @Sort='order' THEN m.OrderID END DESC,
    CASE WHEN @Direction='asc' AND @Sort='date' THEN m.CreatedAt END,
    CASE WHEN @Direction='desc' AND @Sort='date' THEN m.CreatedAt END DESC,
    CASE WHEN @Direction='asc' AND @Sort='payable' THEN m.PayableRial END,
    CASE WHEN @Direction='desc' AND @Sort='payable' THEN m.PayableRial END DESC,
    CASE WHEN @Direction='asc' THEN CASE @Sort WHEN 'customer' THEN m.CustomerName WHEN 'seller' THEN m.OperationalSellerName END END,
    CASE WHEN @Direction='desc' THEN CASE @Sort WHEN 'customer' THEN m.CustomerName WHEN 'seller' THEN m.OperationalSellerName END END DESC,
    m.OrderID DESC) AS Position FROM #Matching m
 )
 SELECT CONVERT(varchar(20),m.OrderID) OrderID,CONVERT(varchar(20),m.CustomerID) CustomerCode,
    m.CustomerName,m.SellerID,m.OperationalSellerName,m.SupplierName,m.BrandName,m.MarketerName,m.ResponsibleName,
    m.Channel,m.CreatedAt,m.Payment,m.ItemCount,CONVERT(varchar(38),m.GrossRial) GrossRial,
    CONVERT(varchar(38),m.DiscountRial) DiscountRial,CONVERT(varchar(38),m.PayableRial) PayableRial,
    m.Status,s.Notes,o.PricingSnapshot,
    h.ChangedAt StatusChangedAt,IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason
 FROM Sorted m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=m.StatusVersion
 WHERE m.Position BETWEEN (CONVERT(bigint,@Page)-1)*@Size+1 AND CONVERT(bigint,@Page)*@Size
 ORDER BY m.Position;

 SELECT Kind,ID,MAX(Label) Label FROM (
    SELECT 'sellers' Kind, SellerID ID,OperationalSellerName Label FROM #VisibleOrders
    UNION ALL SELECT 'agents',SellerID,OperationalSellerName FROM #VisibleOrders WHERE SellerRole='SALES_AGENT'
    UNION ALL SELECT 'customers',CustomerID,CustomerName FROM #VisibleOrders
    UNION ALL SELECT 'marketers',MarketerPersonID,MarketerName FROM #VisibleOrders WHERE MarketerPersonID IS NOT NULL
    UNION ALL SELECT 'brands',BrandID,BrandName FROM #VisibleBrands
    UNION ALL SELECT 'suppliers',SupplierID,SupplierName FROM #VisibleBrands
 ) options WHERE @Mode='RECEIVED' OR Kind='sellers' GROUP BY Kind,ID ORDER BY Kind,Label,ID;
END;
GO
