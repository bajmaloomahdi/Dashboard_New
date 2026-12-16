-- CRM-managed Visitor accounts. Requires the installed definitions through 235.
SET XACT_ABORT ON;
BEGIN TRANSACTION;
DECLARE @Lock int;
EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive', @LockOwner='Transaction', @LockTimeout=10000;
IF @Lock<0 THROW 51640, 'Access policy lock unavailable.', 1;
DECLARE @Role int, @Permission int;
DECLARE @RoleName nvarchar(100)=N'سفارش‌گیری اقیانوس آبی';
DECLARE @Marker nvarchar(500)=N'RAGA_VISITOR_MANAGED_ACCESS';
SELECT @Role=RoleID FROM dbo.Roles WHERE Description=@Marker AND RoleName=@RoleName;
IF @Role IS NULL
BEGIN
    DECLARE @Created table(Success int, Message nvarchar(500), RoleID int, RoleCode int);
    INSERT @Created EXEC dbo.sp_InsertRole @RoleName=@RoleName, @Description=@Marker;
    SELECT @Role=RoleID FROM @Created WHERE Success=1;
    IF @Role IS NULL THROW 51700, N'نقش اختصاصی سفارش‌گیری ایجاد نشد.', 1;
END;
SELECT @Permission=PermissionID FROM dbo.Permissions WHERE PermissionCode=N'VISITOR_MANAGED_ORDER';
IF @Permission IS NULL
BEGIN
    INSERT dbo.Permissions(PermissionCode,PermissionName,PermissionGroup)
    VALUES(N'VISITOR_MANAGED_ORDER',N'سفارش‌گیری اقیانوس آبی',N'Commerce');
    SET @Permission=SCOPE_IDENTITY();
END;
IF NOT EXISTS(SELECT 1 FROM dbo.RolePermissions WHERE RoleID=@Role AND PermissionID=@Permission)
    INSERT dbo.RolePermissions(RoleID,PermissionID,CanAccess,IsActive) VALUES(@Role,@Permission,1,1);
COMMIT;
GO
CREATE OR ALTER FUNCTION dbo.fn_VisitorCustomerScope(@Actor int)
RETURNS TABLE
AS RETURN
(
    SELECT p.PartyID, p.OfficialName, p.TradeName, CAST(0 AS bit) AS Managed
    FROM dbo.Users u JOIN dbo.CrmParties p ON p.PartyID=u.CrmPartyID
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0 AND u.CrmPersonID IS NULL
      AND p.IsActive=1 AND p.CooperationEndedAt IS NULL AND (p.CommercialRole IS NULL OR p.CommercialRole='CUSTOMER')
    UNION ALL
    SELECT p.PartyID,p.OfficialName,p.TradeName,CAST(1 AS bit)
    FROM dbo.Users u
    JOIN dbo.CrmPersons person ON person.PersonID=u.CrmPersonID AND person.IsActive=1 AND person.CooperationEndedAt IS NULL
    JOIN dbo.CrmCommercialOperatorAccess a ON a.PersonID=person.PersonID AND a.IsActive=1
    JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=a.RelationID AND rel.PersonID=person.PersonID AND rel.IsActive=1
    JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL AND p.CommercialRole='CUSTOMER'
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0 AND u.CrmPartyID IS NULL
      AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_MANAGED_ORDER'))
      AND EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr
          JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID AND r.IsActive=1 AND r.Code=N'PURCHASE_OPERATOR'
          WHERE rr.RelationID=rel.RelationID)
);
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialUserAccount @Actor int,@RelationID int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
        THROW 51701,N'مجوز مدیریت حساب تجاری لازم است.',1;

    SELECT rel.PartyID, rel.PersonID, rel.IsActive AS RelationActive,
           u.UserID, u.UserName, u.IsActive AS AccountActive, u.IsLocked,
           CAST(CASE WHEN u.UserID IS NOT NULL AND EXISTS(
                 SELECT 1 FROM dbo.fn_UserHasPermission(u.UserID,N'VISITOR_MANAGED_ORDER')
               ) THEN 1 ELSE 0 END AS bit) AS ManagedAccess
    FROM dbo.CrmPartyPersonRelations rel
    LEFT JOIN dbo.Users u ON u.CrmPersonID=rel.PersonID AND u.CrmPartyID IS NULL
    WHERE rel.RelationID=@RelationID;

    EXEC dbo.sp_Crm_GetCommercialOperatorAccess @Actor=@Actor,@RelationID=@RelationID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialUserAccount
    @Actor int,@RelationID int,@ExpectedUserID int=NULL,@UserName nvarchar(100)=NULL,
    @PasswordHash nvarchar(255)=NULL,@Active bit,@AllBrands bit=1,
    @RoleIDs nvarchar(max)=N'[]',@PartyBrandIDs nvarchar(max)=N'[]',@ExpectedVersion varchar(18)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
        THROW 51701,N'مجوز مدیریت حساب تجاری لازم است.',1;

    DECLARE @Own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @Own=1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION VisitorAccount;
        DECLARE @Person int,@PartyRole varchar(11),@UserID int,@Lock int,@Resource nvarchar(255);
        SELECT @Person=PersonID FROM dbo.CrmPartyPersonRelations WHERE RelationID=@RelationID;
        IF @Person IS NULL THROW 51702,N'فرد مرتبط یافت نشد.',1;

        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51703,N'حساب هم‌زمان در حال ویرایش است.',1;
        SET @Resource=CONCAT(N'Raga360:visitor-operator:',@Person);
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
        IF @Lock<0 THROW 51703,N'حساب هم‌زمان در حال ویرایش است.',1;

        SELECT @PartyRole=p.CommercialRole
        FROM dbo.CrmPartyPersonRelations rel WITH(UPDLOCK,HOLDLOCK)
        JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
        WHERE rel.RelationID=@RelationID AND rel.PersonID=@Person;
        IF @PartyRole IS NULL OR @PartyRole NOT IN ('CUSTOMER','SUPPLIER','SALES_AGENT')
            THROW 51702,N'نقش تجاری طرف‌حساب برای این عملیات معتبر نیست.',1;

        SELECT @UserID=UserID FROM dbo.Users WITH(UPDLOCK,HOLDLOCK) WHERE CrmPersonID=@Person AND CrmPartyID IS NULL;
        IF ISNULL(@UserID,0)<>ISNULL(@ExpectedUserID,0) THROW 51703,N'حساب تغییر کرده است. اطلاعات را تازه‌سازی کنید.',1;

        IF @UserID IS NULL
        BEGIN
            IF NULLIF(LTRIM(RTRIM(@UserName)),N'') IS NULL OR NULLIF(@PasswordHash,N'') IS NULL
                THROW 51702,N'نام کاربری و رمز عبور را وارد کنید.',1;
            IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations rel
                JOIN dbo.CrmPersons person ON person.PersonID=rel.PersonID AND person.IsActive=1 AND person.CooperationEndedAt IS NULL
                JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
                WHERE rel.RelationID=@RelationID AND rel.IsActive=1)
                THROW 51702,N'فرد، طرف‌حساب و رابطه باید فعال باشند.',1;
            DECLARE @FirstName nvarchar(100),@LastName nvarchar(100);
            SELECT @FirstName=FirstName,@LastName=LastName FROM dbo.CrmPersons WHERE PersonID=@Person;
            DECLARE @Created table(Success int, Message nvarchar(500), UserID int, UserCode int);
            INSERT @Created EXEC dbo.sp_InsertUser @UserName=@UserName,@PasswordHash=@PasswordHash,
                @FirstName=@FirstName,@LastName=@LastName,@CreateUser=@Actor;
            SELECT @UserID=UserID FROM @Created WHERE Success=1;
            IF @UserID IS NULL THROW 51702,N'نام کاربری قابل ثبت نیست.',1;
            DECLARE @Linked table(Success int, Message nvarchar(500));
            INSERT @Linked EXEC dbo.sp_SetUserCrmLink @UserID=@UserID,@UserType=N'PERSON',@CrmPersonID=@Person,@ModifyUser=@Actor;
            IF NOT EXISTS(SELECT 1 FROM @Linked WHERE Success=1)
                THROW 51703,N'اتصال حساب به فرد انجام نشد.',1;
        END;

        IF @PartyRole='CUSTOMER' AND @Active=1
        BEGIN
            DECLARE @PurchaseRole int=(SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code=N'PURCHASE_OPERATOR' AND IsActive=1);
            IF @PurchaseRole IS NULL THROW 51702,N'نقش مسئول خرید فعال نیست.',1;
            SET @RoleIDs=CONCAT(N'[',@PurchaseRole,N']');
            SET @AllBrands=1;
            SET @PartyBrandIDs=N'[]';
        END;

        IF @Active=1 AND NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'VISITOR_MANAGED_ORDER'))
        BEGIN
            DECLARE @Role int;
            SELECT @Role=r.RoleID FROM dbo.Roles r
            JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID AND rp.CanAccess=1 AND rp.IsActive=1
            JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID AND p.PermissionCode=N'VISITOR_MANAGED_ORDER' AND p.IsActive=1
            WHERE r.RoleName=N'سفارش‌گیری اقیانوس آبی' AND r.Description=N'RAGA_VISITOR_MANAGED_ACCESS' AND r.IsActive=1;
            IF @Role IS NULL THROW 51702,N'نقش سیستمی سفارش‌گیری در دسترس نیست.',1;
            IF EXISTS (SELECT 1 FROM dbo.RolePermissions WHERE RoleID=@Role AND IsActive=1 AND CanAccess=1
                AND PermissionID NOT IN (SELECT PermissionID FROM dbo.Permissions WHERE PermissionCode=N'VISITOR_MANAGED_ORDER'))
                OR EXISTS (SELECT 1 FROM dbo.RoleMenus WHERE RoleID=@Role AND IsActive=1 AND CanView=1)
                THROW 51702,N'نقش اختصاصی سفارش‌گیری مجوزهای دیگری دارد.',1;
            EXEC dbo.sp_InsertUserRole @UserID=@UserID,@RoleID=@Role,@CreateUser=@Actor;
            IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'VISITOR_MANAGED_ORDER'))
                THROW 51703,N'اختصاص مجوز سفارش‌گیری انجام نشد.',1;
        END;

        EXEC dbo.sp_Crm_SaveCommercialOperatorAccess @Actor=@Actor,@RelationID=@RelationID,
            @Active=@Active,@AllBrands=@AllBrands,@RoleIDs=@RoleIDs,@PartyBrandIDs=@PartyBrandIDs,
            @ExpectedVersion=@ExpectedVersion;
        IF @Own=1 COMMIT;
    END TRY
    BEGIN CATCH
        IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
        ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorAccount;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_ResetCommercialUserPassword
    @Actor int,@RelationID int,@UserID int,@PasswordHash nvarchar(255)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
        THROW 51701,N'مجوز مدیریت حساب تجاری لازم است.',1;
    BEGIN TRANSACTION;
    BEGIN TRY
        IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK)
            JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID AND p.CommercialRole IN ('CUSTOMER','SUPPLIER','SALES_AGENT')
            JOIN dbo.Users u WITH(UPDLOCK,HOLDLOCK) ON u.CrmPersonID=rel.PersonID AND u.CrmPartyID IS NULL
            WHERE rel.RelationID=@RelationID AND rel.IsActive=1 AND u.UserID=@UserID)
            THROW 51702,N'حساب به این فرد مرتبط تعلق ندارد.',1;
        DECLARE @Result table(Success int, Message nvarchar(500));
        INSERT @Result EXEC dbo.sp_ResetUserPassword @UserID=@UserID,@PasswordHash=@PasswordHash,@ModifyUser=@Actor;
        IF NOT EXISTS(SELECT 1 FROM @Result WHERE Success=1)
            THROW 51702,N'بازنشانی رمز انجام نشد.',1;
        COMMIT;
        SELECT Success,Message FROM @Result;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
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
  IF @OwnParty IS NULL
   SELECT @OwnParty=PartyID FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1;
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
  CASE WHEN @Channel='MARKETER' THEN actor.PersonID ELSE p.PersonID END AS MarketerPersonID,
  COALESCE(NULLIF(TRIM(CASE WHEN @Channel='MARKETER' THEN CONCAT(actor.FirstName,N' ',actor.LastName)
      ELSE CONCAT(p.FirstName,N' ',p.LastName) END),N''),q.SupplierName) AS ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 LEFT JOIN dbo.CrmPersons actor ON actor.PersonID=@Person AND @Channel='MARKETER'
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

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutReceipt @Actor int,@RequestID uniqueidentifier
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Submission bigint,@Channel varchar(8),@Customer int,@Seller int;
 SELECT @Submission=SubmissionID,@Channel=Channel,@Customer=CustomerPartyID,@Seller=OperationalSellerPartyID
 FROM dbo.CommerceCheckoutSubmissions s
 WHERE s.ActorUserID=@Actor AND s.RequestID=@RequestID
 AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0);
 IF @Channel='SHOP' AND EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND CrmPartyID IS NULL)
  AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1 AND PartyID=@Customer)
    SET @Submission=NULL;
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

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders
    @Actor int, @Mode varchar(8), @Channel varchar(8)=NULL,
    @Search nvarchar(150)=NULL, @FromDate date=NULL, @ThroughDate date=NULL,
    @Page int=1, @Size int=100, @OrderIDs nvarchar(max)=NULL, @Status varchar(16)=NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @Mode='IDENTITY'
    BEGIN
        SELECT PartyID,OfficialName,TradeName FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1;
        RETURN;
    END;

    IF @Mode='GALLERY'
    BEGIN
        DECLARE @Gallery int=(SELECT PartyID FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1);
        IF @Gallery IS NULL THROW 51330,'An active gallery purchasing account is required.',1;
        IF @Page NOT BETWEEN 1 AND 1000000 OR @Size NOT BETWEEN 1 AND 100
            OR (@OrderIDs IS NOT NULL AND ISNULL(ISJSON(@OrderIDs,ARRAY),0)<>1)
            OR (SELECT COUNT(*) FROM OPENJSON(@OrderIDs))>100
            THROW 51293,'Invalid gallery history filters.',1;

        DECLARE @GallerySearch nvarchar(150)=NULLIF(LTRIM(RTRIM(@Search)),N'');
        DECLARE @GalleryOrder nvarchar(150)=TRANSLATE(@GallerySearch,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
        SELECT o.OrderID,s.ActorUserID
        INTO #GalleryOrders
        FROM dbo.CommerceOrders o JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        LEFT JOIN dbo.Users u ON u.UserID=s.ActorUserID
        WHERE s.CustomerPartyID=@Gallery
          AND (@OrderIDs IS NULL OR EXISTS(SELECT 1 FROM OPENJSON(@OrderIDs) WHERE TRY_CONVERT(bigint,value)=o.OrderID))
          AND (@FromDate IS NULL OR s.CreatedAt>=@FromDate)
          AND (@ThroughDate IS NULL OR CONVERT(date,s.CreatedAt)<=@ThroughDate)
          AND (@Status IS NULL OR ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING')=@Status)
          AND (@GallerySearch IS NULL OR CHARINDEX(@GalleryOrder,CONVERT(varchar(20),o.OrderID))>0
                OR CHARINDEX(@GallerySearch,o.BrandName)>0
                OR CHARINDEX(@GallerySearch,CONCAT(u.FirstName,N' ',u.LastName))>0
                OR CHARINDEX(@GallerySearch,u.UserName)>0);

        SELECT COUNT(*) AS Total FROM #GalleryOrders;
        ;WITH PageOrders AS (
            SELECT OrderID,ActorUserID FROM #GalleryOrders ORDER BY OrderID DESC
            OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY
        )
        SELECT CONVERT(varchar(20),o.OrderID) AS OrderID,o.BrandName,o.SupplierName,o.ResponsibleName,
            CONVERT(varchar(38),o.PayableRial) AS PayableRial,s.CreatedAt,s.Payment,s.Notes,o.PricingSnapshot,
            COALESCE(NULLIF(COALESCE(c.TradeName,N''),N''),c.OfficialName) AS CustomerName,
            CONVERT(varchar(20),s.CustomerPartyID) AS CustomerCode,
            COALESCE(NULLIF(LTRIM(RTRIM(CONCAT(u.FirstName,N' ',u.LastName))),N''),u.UserName) AS RegisteredByName,
            (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') AS ItemCount,
            ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') AS Status
        FROM PageOrders p JOIN dbo.CommerceOrders o ON o.OrderID=p.OrderID
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        LEFT JOIN dbo.Users u ON u.UserID=p.ActorUserID
        ORDER BY o.OrderID DESC;
        RETURN;
    END;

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
