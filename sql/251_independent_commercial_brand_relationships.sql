-- Patch 251: independent commercial brand relationships. Requires patches 223, 240, 241, 243, 246, 250.
-- Does not rewrite data. Preserve existing independent foreign keys and unique indexes.
IF OBJECT_ID(N'dbo.FK_CrmPartyBrands_Party_CommercialRole',N'F') IS NOT NULL
 ALTER TABLE dbo.CrmPartyBrands DROP CONSTRAINT FK_CrmPartyBrands_Party_CommercialRole;
GO
CREATE OR ALTER TRIGGER dbo.tr_CrmPartyBrands_RequireCommercialRelationship
ON dbo.CrmPartyBrands
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted i JOIN dbo.CrmParties p ON p.PartyID=i.PartyID
        WHERE i.CommercialRelationship IS NOT NULL AND NOT ((ISNULL(p.CommercialRole,'') IN ('SUPPLIER','SALES_AGENT') AND i.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')) OR (ISNULL(p.CommercialRole,'')='CUSTOMER' AND i.CommercialRelationship='CUSTOMER')))
        THROW 51024,N'نوع ارتباط با نقش تجاری طرف‌حساب سازگار نیست.',1;
    IF EXISTS (SELECT 1 FROM inserted i JOIN deleted d ON d.PartyBrandID=i.PartyBrandID
        WHERE i.CommercialRelationship IN ('SALES_AGENT','CUSTOMER') AND ISNULL(d.CommercialRelationship,'')<>i.CommercialRelationship
          AND (EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.PartyBrandID=i.PartyBrandID)
            OR EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE (o.BrandID=i.BrandID AND o.SupplierPartyID=i.PartyID)
              OR EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg
                WHERE seg.BrandID=i.BrandID AND seg.SupplierID=i.PartyID))))
        THROW 51028,N'این ارتباط به کالا یا سفارش تأمین‌کننده وابسته است.',1;
    IF EXISTS (
        SELECT 1
        FROM inserted AS i
        LEFT JOIN deleted AS d ON d.PartyBrandID = i.PartyBrandID
        WHERE i.CommercialRelationship IS NULL AND (
            d.PartyBrandID IS NULL OR d.CommercialRelationship IS NOT NULL
            OR i.PartyID <> d.PartyID OR i.BrandID <> d.BrandID)
    )
        THROW 51030, N'ابتدا نوع ارتباط تجاری برند و طرف‌حساب را در بخش ارتباط‌های تجاری ثبت کنید.', 1;
END;
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCommercialSalesBrands(@Actor int)
RETURNS TABLE
AS RETURN
(
    SELECT rel.RelationID, rel.PartyID AS SellerPartyID, pb.PartyBrandID, pb.BrandID, b.Name AS BrandName
    FROM dbo.Users u
    JOIN dbo.CrmPersons person ON person.PersonID=u.CrmPersonID AND person.IsActive=1 AND person.CooperationEndedAt IS NULL
    JOIN dbo.CrmCommercialOperatorAccess access ON access.PersonID=person.PersonID AND access.IsActive=1
    JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=access.RelationID AND rel.PersonID=person.PersonID AND rel.IsActive=1
    JOIN dbo.CrmParties seller ON seller.PartyID=rel.PartyID AND seller.IsActive=1 AND seller.CooperationEndedAt IS NULL
    JOIN dbo.CrmPartyBrands pb ON pb.PartyID=seller.PartyID AND pb.IsActive=1 AND seller.CommercialRole IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')
    JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0
      AND (pb.CommercialRelationship='SALES_AGENT' OR (pb.CommercialRelationship='SUPPLIER' AND pb.DirectSalesEnabled=1))
      AND EXISTS (
          SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr
          JOIN dbo.CrmContactRoles role ON role.ContactRoleID=rr.RoleID AND role.IsActive=1
          WHERE rr.RelationID=rel.RelationID AND role.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
      AND (access.AllBrands=1 OR EXISTS (
          SELECT 1 FROM dbo.CrmCommercialOperatorBrands allowed
          WHERE allowed.RelationID=rel.RelationID AND allowed.PartyBrandID=pb.PartyBrandID))
);
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCommercialSalesProducts(@Actor int)
RETURNS TABLE
AS RETURN
(
    SELECT p.ProductID,p.SupplierPartyID,scope.BrandID,scope.BrandName,scope.SellerPartyID
    FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
    JOIN dbo.CrmPartyBrands supply ON supply.BrandID=scope.BrandID AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'
    JOIN dbo.CrmParties supplier ON supplier.PartyID=supply.PartyID AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL AND supplier.CommercialRole IN ('SUPPLIER','SALES_AGENT')
    JOIN dbo.CommerceProducts p ON p.PartyBrandID=supply.PartyBrandID AND p.SupplierPartyID=supplier.PartyID AND p.IsActive=1
    WHERE (EXISTS(SELECT 1 FROM dbo.CrmPartyBrands owned WHERE owned.PartyBrandID=scope.PartyBrandID AND owned.CommercialRelationship='SUPPLIER')
       OR NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=scope.SellerPartyID)
       OR EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(p.ProductCategoryID) a JOIN dbo.CrmCommercialAgentAllowedCategories g ON g.PartyID=scope.SellerPartyID AND g.ProductCategoryID=a.ProductCategoryID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=scope.RelationID)
       OR EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(p.ProductCategoryID) a JOIN dbo.CrmCommercialOperatorAllowedCategories g ON g.RelationID=scope.RelationID AND g.ProductCategoryID=a.ProductCategoryID))
);
GO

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
    JOIN dbo.CrmParties agent ON agent.PartyID=rel.PartyID AND agent.CommercialRole IN ('SUPPLIER','SALES_AGENT')
        AND agent.IsActive=1 AND agent.CooperationEndedAt IS NULL
    JOIN dbo.CrmPartyBrands represented ON represented.PartyID=agent.PartyID AND represented.IsActive=1
        AND represented.CommercialRelationship='SALES_AGENT'
    JOIN dbo.CrmBrands b ON b.BrandID=represented.BrandID AND b.IsActive=1
    JOIN dbo.CrmPartyBrands supply ON supply.BrandID=b.BrandID AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'
    JOIN dbo.CrmParties supplier ON supplier.PartyID=supply.PartyID AND supplier.CommercialRole IN ('SUPPLIER','SALES_AGENT')
        AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0 AND u.CrmPartyID IS NULL
        AND EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr
            JOIN dbo.CrmContactRoles role ON role.ContactRoleID=rr.RoleID AND role.IsActive=1
            WHERE rr.RelationID=rel.RelationID AND role.Code=N'PURCHASE_OPERATOR')
        AND (access.AllBrands=1 OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands allowed
            WHERE allowed.RelationID=rel.RelationID AND allowed.PartyBrandID=represented.PartyBrandID))
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialBrand
    @PartyID int,
    @BrandID int,
    @Relationship varchar(100),
    @Actor int,
    @ExpectedVersion binary(8) = NULL,
    @DirectSales bit = 0,
    @Areas nvarchar(max) = N'[]',
    @Active bit = NULL,
    @ResolveLegacyOnly bit = 0,
    @ExpectedPartyBrandID int = NULL,
    @SuppressResolutionResult bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;
    IF @ResolveLegacyOnly=1 AND (@ExpectedPartyBrandID IS NULL OR @ExpectedVersion IS NULL OR @Active IS NOT NULL OR @DirectSales<>0 OR @Areas<>N'[]')
        THROW 51024,N'در تعیین تکلیف، فقط نوع ارتباط مجاز به تغییر است.',1;

    IF @Relationship IS NULL OR @Relationship COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
        OR LEN(@Relationship) <> DATALENGTH(@Relationship)
        THROW 51020, N'نوع رابطه تجاری نامعتبر است.', 1;
    IF @DirectSales IS NULL OR (@DirectSales = 1 AND @Relationship <> 'SUPPLIER')
        THROW 51021, N'فروش مستقیم فقط برای تأمین‌کننده مجاز است.', 1;
    IF ISNULL(ISJSON(@Areas),0) <> 1 OR LEFT(LTRIM(@Areas),1) <> '['
        THROW 51022, N'فهرست محدوده‌های فروش نامعتبر است.', 1;


    DECLARE @Scope table (ProvinceID int NULL, CountyID int NULL);
    INSERT @Scope SELECT ProvinceID, CountyID
        FROM OPENJSON(@Areas) WITH (ProvinceID int 'strict $.provinceId', CountyID int '$.countyId');
    IF EXISTS (SELECT 1 FROM @Scope GROUP BY ProvinceID, CountyID HAVING COUNT(*) > 1)
        OR EXISTS (SELECT 1 FROM @Scope GROUP BY ProvinceID HAVING COUNT(*) > 1 AND SUM(CASE WHEN CountyID IS NULL THEN 1 ELSE 0 END) > 0)
        THROW 51023, N'محدوده تکراری است یا تمام شهرستان‌ها همراه با شهرستان مشخص انتخاب شده است.', 1;

    IF @Relationship='CUSTOMER' AND EXISTS (SELECT 1 FROM @Scope)
        THROW 51024, N'تعریف محدوده فروش برای مشتری مجاز نیست.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction=1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION CrmCommercialBrand;
        DECLARE @Resource nvarchar(255)=N'CrmPartyBrandCategory:'+CONVERT(nvarchar(20),@PartyID), @Lock int;
        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;

        DECLARE @Role varchar(11), @Link int, @Version binary(8), @SavedRelationship varchar(11), @CurrentActive bit;
        SELECT @Role = CommercialRole FROM dbo.CrmParties WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID = @PartyID AND (IsActive = 1 OR @Active=0) AND (@ResolveLegacyOnly=0 OR CooperationEndedAt IS NULL);
        IF @Role IS NULL OR NOT ((@Role IN ('SUPPLIER','SALES_AGENT') AND @Relationship IN ('SUPPLIER','SALES_AGENT')) OR (@Role='CUSTOMER' AND @Relationship='CUSTOMER'))
            THROW 51024, N'نقش تجاری طرف‌حساب با نوع رابطه سازگار نیست.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WITH (UPDLOCK,HOLDLOCK) WHERE BrandID=@BrandID AND (IsActive=1 OR @Active=0))
            THROW 51025, N'برند فعال یافت نشد.', 1;

        SELECT @Link = PartyBrandID, @Version = CommercialVersion, @SavedRelationship=CommercialRelationship,@CurrentActive=IsActive
        FROM dbo.CrmPartyBrands WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID=@PartyID AND BrandID=@BrandID AND (@ResolveLegacyOnly=0 OR PartyBrandID=@ExpectedPartyBrandID);
        IF (@Link IS NULL AND @ExpectedVersion IS NOT NULL)
            OR (@Link IS NOT NULL AND (@ExpectedVersion IS NULL OR @ExpectedVersion <> @Version))
            THROW 51026, N'رابطه تغییر کرده است. اطلاعات را تازه‌سازی کنید.', 1;

        IF @ResolveLegacyOnly=1 AND (@Link IS NULL OR @SavedRelationship IS NOT NULL OR EXISTS(
            SELECT 1 FROM dbo.CrmPartyBrands other WHERE other.PartyID=@PartyID AND other.BrandID=@BrandID AND other.PartyBrandID<>@Link))
            THROW 51026,N'ارتباط قدیمی دیگر قابل تعیین تکلیف نیست یا ارتباط تکراری وجود دارد.',1;

        -- Status-only writes keep the sales areas, direct-sales flag and commercial identity intact.
        IF @Active IS NOT NULL
        BEGIN
            IF @Link IS NULL OR @SavedRelationship IS NULL OR @SavedRelationship<>@Relationship
                THROW 51024,N'ارتباط تجاری تعیین‌شده برای تغییر وضعیت یافت نشد.',1;
            IF @CurrentActive<>@Active
                UPDATE dbo.CrmPartyBrands SET IsActive=@Active,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
                WHERE PartyBrandID=@Link;
            -- Preserve the existing customer-only behavior for legacy analytical category rows.
            IF @Relationship='CUSTOMER' AND @Active=0
                UPDATE dbo.CrmPartyBrandCategories SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
                WHERE PartyBrandID=@Link AND IsActive=1;
            SELECT @Version=CommercialVersion FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link;
            IF @OwnTransaction=1 COMMIT TRANSACTION;
            SELECT @Link AS PartyBrandID,CONVERT(varchar(18),@Version,1) AS CommercialVersion;
            RETURN;
        END;

        IF @Relationship='SUPPLIER'
        BEGIN
            DECLARE @ExistingSupplier nvarchar(500),@SupplierConflict nvarchar(2048);
            SELECT @ExistingSupplier=COALESCE(NULLIF(p.TradeName,N''),p.OfficialName)
            FROM dbo.CrmPartyBrands existing WITH(UPDLOCK,HOLDLOCK) JOIN dbo.CrmParties p ON p.PartyID=existing.PartyID
            WHERE existing.BrandID=@BrandID AND existing.CommercialRelationship='SUPPLIER' AND existing.PartyID<>@PartyID;
            IF @ExistingSupplier IS NOT NULL
            BEGIN
                SET @SupplierConflict=CONCAT(N'تأمین‌کننده فعلی این برند: «',REPLACE(REPLACE(@ExistingSupplier,N'«',N''),N'»',N''),N'». ثبت تأمین‌کننده دوم ممکن نیست؛ رابطه نمایندگی فروش را انتخاب کنید.');
                THROW 51027,@SupplierConflict,1;
            END;
        END;

        IF @Relationship IN ('SALES_AGENT','CUSTOMER') AND ISNULL(@SavedRelationship,'')<>@Relationship AND (
            EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH (HOLDLOCK) WHERE PartyBrandID=@Link)
            OR EXISTS (SELECT 1 FROM dbo.CommerceOrders o WITH (HOLDLOCK)
                WHERE (o.BrandID=@BrandID AND o.SupplierPartyID=@PartyID) OR EXISTS (
                    SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg
                    WHERE seg.BrandID=@BrandID AND seg.SupplierID=@PartyID)))
            THROW 51028, N'این ارتباط به کالا یا سفارش تأمین‌کننده وابسته است و نمی‌تواند به نمایندگی یا ارتباط مشتری تبدیل شود.', 1;

        IF @ResolveLegacyOnly=1
        BEGIN
            IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link AND DirectSalesEnabled=1 AND @Relationship<>'SUPPLIER')
                OR (@Relationship='CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=@Link))
                THROW 51024,N'تنظیمات موجود با نقش تجاری سازگار نیست و باید جداگانه بررسی شوند.',1;
            UPDATE dbo.CrmPartyBrands SET CommercialRelationship=@Relationship,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
            WHERE PartyBrandID=@Link AND CommercialRelationship IS NULL AND CommercialVersion=@ExpectedVersion;
            IF @@ROWCOUNT<>1 THROW 51026,N'ارتباط تغییر کرده است. اطلاعات را تازه‌سازی کنید.',1;
            SELECT @Version=CommercialVersion FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link;
            IF @OwnTransaction=1 COMMIT TRANSACTION;
            IF @SuppressResolutionResult=0 SELECT @Link AS PartyBrandID,CONVERT(varchar(18),@Version,1) AS CommercialVersion;
            RETURN;
        END;

        IF EXISTS (
            SELECT 1 FROM @Scope s
            LEFT JOIN dbo.CrmProvinces p WITH (HOLDLOCK) ON p.ProvinceID=s.ProvinceID
            LEFT JOIN dbo.CrmCounties c WITH (HOLDLOCK) ON c.CountyID=s.CountyID AND c.ProvinceID=s.ProvinceID
            WHERE p.ProvinceID IS NULL OR (s.CountyID IS NOT NULL AND c.CountyID IS NULL))
            THROW 51029, N'استان یا شهرستان انتخاب‌شده معتبر نیست.', 1;

        IF @Link IS NULL
        BEGIN
            INSERT dbo.CrmPartyBrands (PartyID, BrandID, IsActive, CommercialRelationship, DirectSalesEnabled,
                Date_InsertFirst, UserID_InsertFirst)
            VALUES (@PartyID,@BrandID,1,@Relationship,@DirectSales,SYSDATETIME(),@Actor);
            SET @Link=CONVERT(int,SCOPE_IDENTITY());
        END
        ELSE
            UPDATE dbo.CrmPartyBrands SET CommercialRelationship=@Relationship, DirectSalesEnabled=@DirectSales,
                IsActive=CASE WHEN @Relationship='CUSTOMER' THEN 1 ELSE IsActive END,
                Date_LastUpdate=SYSDATETIME(), UserID_LastUpdate=@Actor
            WHERE PartyBrandID=@Link;


        DELETE FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=@Link;
        INSERT dbo.CrmPartyBrandSalesAreas (PartyBrandID,ProvinceID,CountyID)
        SELECT @Link,ProvinceID,CountyID FROM @Scope;

        SELECT @Version=CommercialVersion FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link;
        IF @OwnTransaction=1 COMMIT TRANSACTION;
        SELECT @Link AS PartyBrandID, CONVERT(varchar(18),@Version,1) AS CommercialVersion;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        ELSE IF @OwnTransaction=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION CrmCommercialBrand;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_ResolveLegacyCommercialBrands
 @Actor int,@PartyID int,@Selection nvarchar(max),@Mode varchar(8)='PREVIEW',@ExpectedRole varchar(11)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
    OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
    THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
 IF @Mode IS NULL OR @Mode NOT IN ('PREVIEW','APPLY') OR ISNULL(ISJSON(@Selection,ARRAY),0)<>1
    OR (SELECT COUNT(*) FROM OPENJSON(@Selection)) NOT BETWEEN 1 AND 500
    THROW 51024,N'فهرست ارتباط‌های انتخاب‌شده معتبر نیست.',1;
 DECLARE @Selected TABLE(PartyBrandID int PRIMARY KEY,ExpectedVersion binary(8),RequestedRelationship varchar(11) NULL);
 IF EXISTS(SELECT 1 FROM OPENJSON(@Selection) j OUTER APPLY OPENJSON(j.value) WITH(PartyBrandID int '$.partyBrandId',Version varchar(100) '$.version',Relationship varchar(100) '$.relationship') x
           WHERE x.PartyBrandID IS NULL OR x.PartyBrandID<=0 OR LEN(x.Version)<>18 OR TRY_CONVERT(binary(8),x.Version,1) IS NULL OR (x.Relationship IS NOT NULL AND (x.Relationship COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER') OR LEN(x.Relationship)<>DATALENGTH(x.Relationship))))
    OR EXISTS(SELECT 1 FROM OPENJSON(@Selection) WITH(PartyBrandID int '$.partyBrandId') GROUP BY PartyBrandID HAVING COUNT(*)>1)
    THROW 51024,N'شناسه یا نسخه ارتباط معتبر نیست.',1;
 INSERT @Selected SELECT PartyBrandID,CONVERT(binary(8),Version,1),Relationship FROM OPENJSON(@Selection) WITH(PartyBrandID int '$.partyBrandId',Version varchar(18) '$.version',Relationship varchar(11) '$.relationship');
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID),@Role varchar(11),@PartyActive bit;
 BEGIN TRY
  IF @Mode='APPLY'
  BEGIN
   IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION LegacyBrandResolution;
   EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
   IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
   EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
   IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
   IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
   SELECT @Role=CommercialRole,@PartyActive=IIF(IsActive=1 AND CooperationEndedAt IS NULL,1,0) FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
   IF @Role IS NULL OR @ExpectedRole IS NULL OR @Role<>@ExpectedRole THROW 51026,N'نقش تجاری تغییر کرده است. پیش‌نمایش را دوباره دریافت کنید.',1;
  END
  ELSE SELECT @Role=CommercialRole,@PartyActive=IIF(IsActive=1 AND CooperationEndedAt IS NULL,1,0) FROM dbo.CrmParties WHERE PartyID=@PartyID;
  DECLARE @Results TABLE(PartyBrandID int PRIMARY KEY,BrandID int NULL,BrandName nvarchar(200) NULL,CommercialVersion varchar(18) NULL,
    PrimaryRole varchar(11) NULL,ProposedRelationship varchar(11) NULL,ExistingSupplierName nvarchar(500) NULL,IsActive bit NULL,DirectSalesEnabled bit NULL,SalesAreaCount int NULL,ReasonCode varchar(32),Reason nvarchar(300));
  INSERT @Results
  SELECT chosen.PartyBrandID,pb.BrandID,b.Name,CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1),@Role,proposed.Relationship,owner.SupplierName,pb.IsActive,pb.DirectSalesEnabled,
    (SELECT COUNT(*) FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=pb.PartyBrandID),checks.Code,
    CASE checks.Code WHEN 'MISSING' THEN N'ارتباط برای این طرف‌حساب یافت نشد.' WHEN 'VERSION' THEN N'ارتباط تغییر کرده است. فهرست را تازه‌سازی کنید.'
     WHEN 'ALREADY_TYPED' THEN N'نوع رابطه قبلاً تعیین شده است.' WHEN 'PARTY' THEN N'طرف‌حساب یا نقش تجاری معتبر و فعال نیست.'
     WHEN 'BRAND' THEN N'برند فعال نیست.' WHEN 'DUPLICATE' THEN N'ارتباط دیگری برای همین برند و طرف‌حساب وجود دارد.'
     WHEN 'SUPPLIER_CONFLICT' THEN CONCAT(N'تأمین‌کننده فعلی: «',owner.SupplierName,N'». رابطه نمایندگی فروش قابل انتخاب است.') WHEN 'DEPENDENCY' THEN N'ارتباط به کالا یا سفارش تأمین‌کننده وابسته است.'
     WHEN 'SETTINGS' THEN N'تنظیمات فروش موجود با نقش پیشنهادی ناسازگار است و نیاز به بررسی جداگانه دارد.' ELSE N'قابل تعیین تکلیف' END
  FROM @Selected chosen LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=chosen.PartyBrandID AND pb.PartyID=@PartyID LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
  CROSS APPLY(SELECT COALESCE(chosen.RequestedRelationship,@Role) Relationship) proposed
  OUTER APPLY(SELECT COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) SupplierName FROM dbo.CrmPartyBrands supply
    JOIN dbo.CrmParties p ON p.PartyID=supply.PartyID WHERE supply.BrandID=pb.BrandID AND supply.CommercialRelationship='SUPPLIER' AND supply.PartyID<>@PartyID) owner
  CROSS APPLY(SELECT CASE WHEN pb.PartyBrandID IS NULL THEN 'MISSING' WHEN pb.CommercialVersion<>chosen.ExpectedVersion THEN 'VERSION'
    WHEN pb.CommercialRelationship IS NOT NULL THEN 'ALREADY_TYPED' WHEN ISNULL(@PartyActive,0)=0 OR @Role IS NULL OR NOT ((@Role IN ('SUPPLIER','SALES_AGENT') AND proposed.Relationship IN ('SUPPLIER','SALES_AGENT')) OR (@Role='CUSTOMER' AND proposed.Relationship='CUSTOMER')) THEN 'PARTY'
    WHEN b.IsActive<>1 OR b.BrandID IS NULL THEN 'BRAND' WHEN EXISTS(SELECT 1 FROM dbo.CrmPartyBrands other WHERE other.PartyID=@PartyID AND other.BrandID=pb.BrandID AND other.PartyBrandID<>pb.PartyBrandID) THEN 'DUPLICATE'
    WHEN proposed.Relationship='SUPPLIER' AND owner.SupplierName IS NOT NULL THEN 'SUPPLIER_CONFLICT'
    WHEN proposed.Relationship IN ('SALES_AGENT','CUSTOMER') AND (EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE (o.SupplierPartyID=@PartyID AND o.BrandID=pb.BrandID)
      OR EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg
        WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=@PartyID))) THEN 'DEPENDENCY'
    WHEN (pb.DirectSalesEnabled=1 AND proposed.Relationship<>'SUPPLIER') OR (proposed.Relationship='CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=pb.PartyBrandID)) THEN 'SETTINGS'
    ELSE 'READY' END Code) checks;
  IF @Mode='PREVIEW'
  BEGIN
   SELECT *,CONVERT(bit,IIF(ReasonCode='READY',1,0)) Allowed FROM @Results ORDER BY BrandName,PartyBrandID;
   RETURN;
  END;
  IF EXISTS(SELECT 1 FROM @Results WHERE ReasonCode<>'READY') THROW 51026,N'یکی از ارتباط‌ها دیگر قابل تعیین تکلیف نیست. پیش‌نمایش را دوباره دریافت کنید.',1;
  DECLARE @Applied TABLE(PartyBrandID int,CommercialVersion varchar(18));
  DECLARE @BrandID int,@LinkID int,@Version binary(8),@Relationship varchar(11);
  DECLARE selected_links CURSOR LOCAL FAST_FORWARD FOR SELECT r.BrandID,r.PartyBrandID,s.ExpectedVersion,r.ProposedRelationship FROM @Results r JOIN @Selected s ON s.PartyBrandID=r.PartyBrandID ORDER BY r.BrandID,r.PartyBrandID;
  OPEN selected_links;
  FETCH NEXT FROM selected_links INTO @BrandID,@LinkID,@Version,@Relationship;
  WHILE @@FETCH_STATUS=0
  BEGIN
   EXEC dbo.sp_Crm_SaveCommercialBrand @PartyID=@PartyID,@BrandID=@BrandID,@Relationship=@Relationship,@Actor=@Actor,@ExpectedVersion=@Version,@ResolveLegacyOnly=1,@ExpectedPartyBrandID=@LinkID,@SuppressResolutionResult=1;
   INSERT @Applied SELECT PartyBrandID,CONVERT(varchar(18),CONVERT(binary(8),CommercialVersion),1) FROM dbo.CrmPartyBrands WHERE PartyBrandID=@LinkID;
   FETCH NEXT FROM selected_links INTO @BrandID,@LinkID,@Version,@Relationship;
  END;
  CLOSE selected_links; DEALLOCATE selected_links;
  IF @Own=1 COMMIT;
  SELECT * FROM @Applied ORDER BY PartyBrandID;
 END TRY BEGIN CATCH
  IF @Mode='APPLY'
  BEGIN
   IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
   ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION LegacyBrandResolution;
  END;
  THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveParty
    @PartyID            INT           = NULL,
    @PartyNature        NVARCHAR(20),
    @OfficialName       NVARCHAR(200),
    @TradeName          NVARCHAR(200) = NULL,
    @RegistrationNumber NVARCHAR(50)  = NULL,
    @EconomicCode       NVARCHAR(50)  = NULL,
    @IdentifierNumber   NVARCHAR(20)  = NULL,
    @IdentifierDate     DATE          = NULL,
    @Description        NVARCHAR(MAX) = NULL,
    @DepartmentID       INT           = NULL,
    @PartyTypeID        INT           = NULL,
    @ActivityID         INT           = NULL,
    @UserID             INT,
    @AllowDuplicateName BIT           = 0, -- پچِ ۱۱۴: ۱ = کاربر هشدارِ نامِ تکراری را دیده و ثبت را تأیید کرده است
    -- پچِ ۱۱۹: قطعِ همکاری — NULL = بدونِ تغییر، ۱ = قطعِ همکاری در @CooperationEndedAt، ۰ = برقراریِ دوبارهٔ همکاری
    @CooperationEnded   BIT           = NULL,
    @CooperationEndedAt DATETIME2(0)  = NULL,
    -- پچِ ۱۲۴: شناسه ۱ و ۲ (متنی، اختیاری) — در فرم برایِ طرف‌حسابِ حقیقی
    @Identifier1        NVARCHAR(100) = NULL,
    @Identifier2        NVARCHAR(100) = NULL,
    @SetCommercialRole bit = 0,
    @CommercialRole varchar(100) = NULL,
    @ExpectedCommercialRole varchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @SetCommercialRole=1 AND (
        NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES')))
        THROW 51031,N'شما دسترسی لازم برای تغییر نقش تجاری را ندارید.',1;

    IF @SetCommercialRole=1 AND @CommercialRole IS NOT NULL AND (
        @CommercialRole COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
        OR LEN(@CommercialRole)<>DATALENGTH(@CommercialRole))
    BEGIN SELECT 0 AS Success, N'نقش تجاری نامعتبر است.' AS Message; RETURN; END;

    IF @CooperationEnded = 1 AND @CooperationEndedAt IS NULL
    BEGIN SELECT 0 AS Success, N'تاریخ و ساعتِ قطعِ همکاری الزامی است.' AS Message; RETURN; END

    IF @PartyNature NOT IN (N'INDIVIDUAL', N'LEGAL')
    BEGIN SELECT 0 AS Success, N'ماهیتِ طرف‌حساب نامعتبر است.' AS Message; RETURN; END

    IF NULLIF(LTRIM(RTRIM(@OfficialName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نام الزامی است.' AS Message; RETURN; END

    IF @PartyNature = N'LEGAL' AND NULLIF(LTRIM(RTRIM(@IdentifierNumber)), N'') IS NOT NULL
       AND (LEN(LTRIM(RTRIM(@IdentifierNumber))) <> 11 OR LTRIM(RTRIM(@IdentifierNumber)) COLLATE Latin1_General_BIN LIKE N'%[^0-9]%')
    BEGIN SELECT 0 AS Success, N'شناسهٔ ملی باید دقیقاً ۱۱ رقم باشد.' AS Message; RETURN; END

    -- پچِ ۱۲۳: حقیقی هم می‌تواند کدِ ملی (اختیاری، ۱۰ رقم — بررسی در سرویس) در همین ستون داشته باشد
    SET @IdentifierNumber = NULLIF(LTRIM(RTRIM(@IdentifierNumber)), N'');

    IF @ActivityID IS NOT NULL AND @PartyTypeID IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmActivities WHERE ActivityID = @ActivityID AND PartyTypeID = @PartyTypeID)
    BEGIN SELECT 0 AS Success, N'فعالیتِ انتخاب‌شده متعلق به نوعِ انتخاب‌شده نیست.' AS Message; RETURN; END

    IF @IdentifierNumber IS NOT NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties
        WHERE IdentifierNumber = @IdentifierNumber
          AND (@PartyID IS NULL OR PartyID <> @PartyID)
    )
    BEGIN SELECT 0 AS Success, N'طرف‌حسابی با این شناسه از قبل ثبت شده است.' AS Message; RETURN; END

    -- نامِ تکراری (بینِ همهٔ طرف‌حساب‌ها، فعال و غیرفعال؛ پس از یکسان‌سازی): بدونِ تأییدِ کاربر ثبت نمی‌شود و
    -- هشدار + تعداد و تا ۵ موردِ مشابه برمی‌گردد؛ با @AllowDuplicateName = 1 ثبت/ویرایش انجام می‌شود (پچِ ۱۱۴)
    DECLARE @DupParty NVARCHAR(200), @DupPartyActive BIT;
    SELECT TOP 1 @DupParty = OfficialName, @DupPartyActive = IsActive
    FROM dbo.CrmParties
    WHERE (@PartyID IS NULL OR PartyID <> @PartyID)
      AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)
    ORDER BY IsActive DESC, PartyID;
    IF @DupParty IS NOT NULL AND ISNULL(@AllowDuplicateName, 0) = 0
       /* ویرایش بدونِ تغییرِ نام (مثلاً رکوردی که قبلاً با تأیید ثبت شده) دوباره هشدار نمی‌دهد */
       AND (@PartyID IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)))
    BEGIN
        SELECT 0 AS Success, N'DUPLICATE_NAME' AS ErrorCode,
               N'طرف‌حسابی با نامِ «' + @DupParty + N'» از قبل ثبت شده است' + CASE WHEN @DupPartyActive = 0 THEN N' (غیرفعال)' ELSE N'' END + N'. آیا با همین نام ثبت شود؟' AS Message,
               (SELECT COUNT(*) FROM dbo.CrmParties WHERE (@PartyID IS NULL OR PartyID <> @PartyID) AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)) AS DuplicateCount,
               (SELECT TOP 5 PartyID AS id, OfficialName AS name, CAST(IsActive AS BIT) AS isActive FROM dbo.CrmParties WHERE (@PartyID IS NULL OR PartyID <> @PartyID) AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName) ORDER BY IsActive DESC, PartyID FOR JSON PATH) AS Duplicates;
        RETURN;
    END

    IF @PartyID IS NULL
    BEGIN
        INSERT INTO dbo.CrmParties (
            PartyNature, OfficialName, TradeName, RegistrationNumber, EconomicCode, IdentifierNumber, IdentifierDate,
            Description, DepartmentID, PartyTypeID, ActivityID, IsActive,
            Date_InsertFirst, UserID_InsertFirst, CooperationEndedAt, Identifier1, Identifier2, CommercialRole
        )
        VALUES (
            @PartyNature, @OfficialName, @TradeName, @RegistrationNumber, @EconomicCode, @IdentifierNumber, @IdentifierDate,
            @Description, @DepartmentID, @PartyTypeID, @ActivityID, 1,
            SYSDATETIME(), @UserID, CASE WHEN @CooperationEnded = 1 THEN @CooperationEndedAt END, NULLIF(LTRIM(RTRIM(@Identifier1)), N''), NULLIF(LTRIM(RTRIM(@Identifier2)), N''), CASE WHEN @SetCommercialRole=1 THEN @CommercialRole END
        );

        SELECT 1 AS Success, N'طرف‌حساب ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
        BEGIN SELECT 0 AS Success, N'طرف‌حساب یافت نشد.' AS Message; RETURN; END

        DECLARE @ChangingRole bit=IIF(@SetCommercialRole=1 AND ISNULL(@CommercialRole,'')<>ISNULL(@ExpectedCommercialRole,''),1,0),
                @Own bit=0,@Lock int,@CurrentRole varchar(11),@Found bit=0,@Conflict nvarchar(500),
                @Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID);
        BEGIN TRY
            IF @ChangingRole=1
            BEGIN
                SET @Own=IIF(@@TRANCOUNT=0,1,0);
                IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION PartyCommercialRole;
                EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
                IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
                IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
                    OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
                    THROW 51031,N'شما دسترسی لازم برای تغییر نقش تجاری را ندارید.',1;
                EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
                IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
                SELECT @CurrentRole=CommercialRole,@Found=1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
                IF @Found=0 OR ISNULL(@CurrentRole,'')<>ISNULL(@ExpectedCommercialRole,'')
                    SET @Conflict=N'نقش تجاری هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.';
                ELSE IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) WHERE pb.PartyID=@PartyID
                    AND pb.CommercialRelationship IS NOT NULL AND (@CommercialRole IS NULL OR NOT ((@CommercialRole IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')) OR (@CommercialRole='CUSTOMER' AND pb.CommercialRelationship='CUSTOMER'))))
                    SET @Conflict=N'ارتباط تجاری برند، حتی در وضعیت غیرفعال، با نقش جدید سازگار نیست. ابتدا ارتباط برند را به‌صورت مجاز تعیین تکلیف کنید.';
                ELSE IF EXISTS(SELECT 1 FROM dbo.CommerceProducts p WITH(HOLDLOCK)
                    WHERE p.SupplierPartyID=@PartyID AND p.IsActive=1 AND
                      (ISNULL(@CommercialRole,'') NOT IN ('SUPPLIER','SALES_AGENT') OR (@CommercialRole='SALES_AGENT' AND p.PartyBrandID IS NULL)))
                    SET @Conflict=N'این طرف‌حساب تأمین‌کننده کالای فعال است؛ نقش تجاری جدید با کالاهای فعال سازگار نیست.';
                ELSE IF (IIF(@CurrentRole IS NULL OR @CurrentRole='CUSTOMER',1,0)<>IIF(@CommercialRole IS NULL OR @CommercialRole='CUSTOMER',1,0))
                    AND EXISTS(SELECT 1 FROM dbo.Users u WITH(HOLDLOCK) WHERE u.CrmPartyID=@PartyID AND u.IsActive=1)
                    SET @Conflict=N'حساب مستقیم فعال این طرف‌حساب با نقش تجاری جدید سازگار نیست. ابتدا وضعیت دسترسی آن را تعیین تکلیف کنید.';
                ELSE IF EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK)
                    JOIN dbo.CrmCommercialOperatorAccess a WITH(HOLDLOCK) ON a.RelationID=rel.RelationID AND a.IsActive=1
                    WHERE rel.PartyID=@PartyID AND rel.IsActive=1 AND (
                        @CommercialRole IS NULL OR IIF(@CurrentRole='CUSTOMER',1,0)<>IIF(@CommercialRole='CUSTOMER',1,0)
                        OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(HOLDLOCK) JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=rr.RoleID
                            WHERE rr.RelationID=rel.RelationID AND r.IsActive=1 AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR'))
                        OR EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(HOLDLOCK) JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=rr.RoleID
                            WHERE rr.RelationID=rel.RelationID AND r.IsActive=1 AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
                              AND NOT ((@CommercialRole IN('SUPPLIER','SALES_AGENT') AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR'))
                                    OR ((@CommercialRole IN('CUSTOMER','SALES_AGENT') OR (@CommercialRole='SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=@PartyID AND agentLink.CommercialRelationship='SALES_AGENT'))) AND r.Code=N'PURCHASE_OPERATOR')))))
                    SET @Conflict=N'دسترسی سفارش‌گیری فعال یا نقش عملیاتی یکی از افراد مرتبط با نقش جدید ناسازگار است. ابتدا دسترسی ناسازگار را غیرفعال یا اصلاح کنید.';
                ELSE IF ISNULL(@CommercialRole,'') NOT IN('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(HOLDLOCK)
                    WHERE r.IsActive=1 AND r.DeletedAt IS NULL AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS(
                        SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) WHERE rel.PartyID=@PartyID AND rel.PersonID=r.CrmPersonID AND rel.IsActive=1))))
                    SET @Conflict=N'قواعد فعال مشتریان مجاز فروش با نقش تجاری جدید سازگار نیستند. ابتدا این قواعد را تعیین تکلیف کنید.';
                ELSE IF ISNULL(@CommercialRole,'') NOT IN('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmCustomerMarketers m WITH(HOLDLOCK)
                    JOIN dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) ON rel.PersonID=m.CrmPersonID AND rel.IsActive=1
                    WHERE rel.PartyID=@PartyID AND m.IsActive=1)
                    SET @Conflict=N'تخصیص فعال بازاریاب مشتری با نقش تجاری جدید سازگار نیست. ابتدا تخصیص ناسازگار را تعیین تکلیف کنید.';
                                  ELSE IF @CurrentRole IN ('SUPPLIER','SALES_AGENT') AND ISNULL(@CommercialRole,'') NOT IN ('SUPPLIER','SALES_AGENT') AND
                    (EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=@PartyID)
                     OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories c JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=c.RelationID WHERE rel.PartyID=@PartyID))
                      SET @Conflict=N'ابتدا محدودیت گروه‌های کالایی نماینده و افراد مرتبط را تعیین تکلیف کنید.';
                  ELSE IF @CurrentRole='CUSTOMER' AND ISNULL(@CommercialRole,'')<>'CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmCustomerPurchasePolicies WITH(HOLDLOCK)
                    WHERE PartyID=@PartyID AND (RestrictBrands=1 OR RestrictCategories=1))
                    SET @Conflict=N'محدودیت خرید فعال مشتری با نقش تجاری جدید سازگار نیست. ابتدا محدودیت‌ها را تعیین تکلیف کنید.';
                -- Completed and historical orders and analytical records are never rewritten or used alone to reject a role change.
                IF @Conflict IS NOT NULL
                BEGIN
                    IF @Own=1 ROLLBACK; ELSE ROLLBACK TRANSACTION PartyCommercialRole;
                    SELECT 0 AS Success,@Conflict AS Message; RETURN;
                END;
            END;
            UPDATE dbo.CrmParties
        SET CommercialRole = CASE WHEN @SetCommercialRole=1 THEN @CommercialRole ELSE CommercialRole END,
            PartyNature = @PartyNature, OfficialName = @OfficialName, TradeName = @TradeName, RegistrationNumber = @RegistrationNumber,
            EconomicCode = @EconomicCode, IdentifierNumber = @IdentifierNumber, IdentifierDate = @IdentifierDate,
            Description = @Description, DepartmentID = @DepartmentID, PartyTypeID = @PartyTypeID, ActivityID = @ActivityID,
            Identifier1 = NULLIF(LTRIM(RTRIM(@Identifier1)), N''), Identifier2 = NULLIF(LTRIM(RTRIM(@Identifier2)), N''), -- پچِ ۱۲۴
            CooperationEndedAt = CASE WHEN @CooperationEnded IS NULL THEN CooperationEndedAt WHEN @CooperationEnded = 1 THEN @CooperationEndedAt END,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID

        WHERE PartyID = @PartyID
          AND (@SetCommercialRole=0 OR CommercialRole=@ExpectedCommercialRole
                OR (CommercialRole IS NULL AND @ExpectedCommercialRole IS NULL));
            IF @@ROWCOUNT=0
            BEGIN
                IF @ChangingRole=1 BEGIN IF @Own=1 ROLLBACK; ELSE ROLLBACK TRANSACTION PartyCommercialRole; END;
                SELECT 0 AS Success,N'نقش تجاری هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.' AS Message; RETURN;
            END;
            IF @Own=1 COMMIT;
        END TRY
        BEGIN CATCH
            IF @ChangingRole=1 AND @Own=1 AND XACT_STATE()<>0 ROLLBACK;
            ELSE IF @ChangingRole=1 AND @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION PartyCommercialRole;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'طرف‌حساب ویرایش شد.' AS Message, @PartyID AS PartyID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_DeleteCommercialBrand
    @PartyID int,@PartyBrandID int,@Actor int,@ExpectedVersion binary(8)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;
    DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID),
            @BrandID int,@Relationship varchar(11),@Version binary(8);
    BEGIN TRY
        IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION DeleteCommercialBrand;
        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_DELETE'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
        SELECT @BrandID=BrandID,@Relationship=CommercialRelationship,@Version=CommercialVersion
        FROM dbo.CrmPartyBrands WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND PartyBrandID=@PartyBrandID;
        IF @BrandID IS NULL OR @ExpectedVersion IS NULL OR @Version<>@ExpectedVersion
            THROW 51026,N'ارتباط تغییر کرده یا یافت نشد. فهرست را تازه‌سازی کنید.',1;
        IF EXISTS(SELECT 1 FROM dbo.CommerceProducts WITH(HOLDLOCK) WHERE PartyBrandID=@PartyBrandID)
            THROW 51032,N'این ارتباط به کالاهای ثبت‌شده وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories WITH(HOLDLOCK) WHERE PartyBrandID=@PartyBrandID)
            THROW 51033,N'این ارتباط دارای سوابق تحلیلی برند و دسته‌بندی است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands WITH(HOLDLOCK) WHERE PartyBrandID=@PartyBrandID)
            THROW 51034,N'این ارتباط به دسترسی برند افراد مرتبط وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF EXISTS(SELECT 1 FROM dbo.CommerceOrders o WITH(HOLDLOCK)
            LEFT JOIN dbo.CommerceCheckoutSubmissions s WITH(HOLDLOCK) ON s.SubmissionID=o.SubmissionID
            WHERE (o.BrandID=@BrandID AND (o.SupplierPartyID=@PartyID OR o.OperationalSellerPartyID=@PartyID OR s.OperationalSellerPartyID=@PartyID
                OR (s.Channel='PURCHASE' AND s.CustomerPartyID=@PartyID))) OR EXISTS(
                  SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg
                  WHERE seg.BrandID=@BrandID AND (seg.SupplierID=@PartyID OR o.OperationalSellerPartyID=@PartyID OR s.OperationalSellerPartyID=@PartyID
                    OR (s.Channel='PURCHASE' AND s.CustomerPartyID=@PartyID))))
            THROW 51035,N'این ارتباط دارای سابقه سفارش است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF ISNULL(@Relationship,'')<>'CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations r WITH(HOLDLOCK)
            JOIN dbo.CrmCommercialOperatorAccess a WITH(HOLDLOCK) ON a.RelationID=r.RelationID
            WHERE r.PartyID=@PartyID AND a.AllBrands=1)
            THROW 51036,N'این ارتباط در دسترسی تمام برندهای افراد مرتبط استفاده می‌شود. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF ISNULL(@Relationship,'')<>'CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(HOLDLOCK)
            WHERE (r.BrandID=@BrandID OR r.BrandID IS NULL) AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS(
              SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) WHERE rel.PartyID=@PartyID AND rel.PersonID=r.CrmPersonID))))
            THROW 51037,N'این ارتباط به قواعد مشتریان مجاز وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF ISNULL(@Relationship,'')<>'CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmCustomerMarketers m WITH(HOLDLOCK)
            JOIN dbo.CrmPartyPersonRelations r WITH(HOLDLOCK) ON r.PersonID=m.CrmPersonID
            WHERE r.PartyID=@PartyID AND m.BrandID=@BrandID)
            THROW 51038,N'این ارتباط به تخصیص بازاریاب مشتری وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        DELETE FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=@PartyBrandID;
        DELETE FROM dbo.CrmPartyBrands WHERE PartyBrandID=@PartyBrandID AND PartyID=@PartyID;
        IF @Own=1 COMMIT;
        SELECT @PartyBrandID AS PartyBrandID,N'ارتباط برند حذف شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
        ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION DeleteCommercialBrand;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialOperatorAccess @Actor int,@RelationID int,@OperationContext bit=0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @CanView bit=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')),1,0);
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR (@CanView=0 AND (ISNULL(@OperationContext,0)=0 OR NOT EXISTS(
        SELECT 1 FROM (VALUES(N'VISITOR_ACCOUNT_CREATE'),(N'VISITOR_ACCOUNT_EDIT_ACCESS'),(N'VISITOR_ACCOUNT_TOGGLE_ACCESS'),(N'VISITOR_ACCOUNT_RESET_PASSWORD')) p(Code)
        CROSS APPLY dbo.fn_UserHasPermission(@Actor,p.Code))))
        THROW 51300,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;

    DECLARE @CanScope bit=IIF(@CanView=1 OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS'))
      OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
      OR (EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')) AND NOT EXISTS(SELECT 1 FROM dbo.Users u JOIN dbo.CrmPartyPersonRelations rel ON rel.PersonID=u.CrmPersonID WHERE rel.RelationID=@RelationID)),1,0);
    SELECT rel.RelationID,p.CommercialRole,
           CONVERT(bit,CASE WHEN rel.IsActive=1 AND p.IsActive=1 AND p.CooperationEndedAt IS NULL AND person.IsActive=1 AND person.CooperationEndedAt IS NULL THEN 1 ELSE 0 END) AS RelationReady,ISNULL(cfg.IsActive,0) AS IsActive,ISNULL(cfg.AllBrands,1) AS AllBrands,
           CONVERT(varchar(18),CONVERT(binary(8),cfg.AccessVersion),1) AS AccessVersion,
           CONVERT(bit,CASE WHEN EXISTS (SELECT 1 FROM dbo.CrmCommercialOperatorAccess other
              WHERE other.PersonID=rel.PersonID AND other.RelationID<>rel.RelationID AND other.IsActive=1)
                THEN 1 ELSE 0 END) AS ActiveElsewhere,
           CASE WHEN @CanScope=1 AND (p.CommercialRole='SALES_AGENT' OR (p.CommercialRole='SUPPLIER' AND (EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=p.PartyID AND agentLink.CommercialRelationship='SALES_AGENT') OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories existingCategory WHERE existingCategory.RelationID=rel.RelationID)))) THEN (SELECT ProductCategoryID AS id FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=rel.RelationID ORDER BY ProductCategoryID FOR JSON PATH) END OperatorCategories,
           CASE WHEN @CanScope=1 AND (p.CommercialRole='SALES_AGENT' OR (p.CommercialRole='SUPPLIER' AND (EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=p.PartyID AND agentLink.CommercialRelationship='SALES_AGENT') OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories existingCategory WHERE existingCategory.RelationID=rel.RelationID)))) THEN (SELECT ProductCategoryID AS id FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=p.PartyID ORDER BY ProductCategoryID FOR JSON PATH) END AgentCategories,
           CASE WHEN @CanScope=1 AND (p.CommercialRole='SALES_AGENT' OR (p.CommercialRole='SUPPLIER' AND (EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=p.PartyID AND agentLink.CommercialRelationship='SALES_AGENT') OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories existingCategory WHERE existingCategory.RelationID=rel.RelationID)))) THEN (SELECT c.ProductCategoryID,c.ParentCategoryID,c.Code,c.DisplayName,c.SortOrder,c.IsActive,
               CONVERT(bit,CASE WHEN c.IsActive=1 AND (EXISTS(SELECT 1 FROM dbo.CrmPartyBrands supplyLink WHERE supplyLink.PartyID=p.PartyID AND supplyLink.CommercialRelationship='SUPPLIER' AND supplyLink.IsActive=1) OR NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=p.PartyID)
                  OR EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(c.ProductCategoryID) a JOIN dbo.CrmCommercialAgentAllowedCategories x ON x.PartyID=p.PartyID AND x.ProductCategoryID=a.ProductCategoryID)) THEN 1 ELSE 0 END) AgentAllowed
               FROM dbo.CrmProductCategories c ORDER BY c.SortOrder,c.ProductCategoryID FOR JSON PATH) END CategoryOptions
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmPersons person ON person.PersonID=rel.PersonID
    LEFT JOIN dbo.CrmCommercialOperatorAccess cfg ON cfg.RelationID=rel.RelationID
    WHERE rel.RelationID=@RelationID;

    SELECT r.ContactRoleID,r.DisplayName,r.Code,
           CONVERT(bit,CASE WHEN rr.RelationRoleID IS NULL THEN 0 ELSE 1 END) AS Selected
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmContactRoles r ON r.IsActive=1 AND (
        (p.CommercialRole IN ('SUPPLIER','SALES_AGENT') AND r.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
        OR ((p.CommercialRole IN ('SALES_AGENT','CUSTOMER') OR (p.CommercialRole='SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=p.PartyID AND agentLink.CommercialRelationship='SALES_AGENT'))) AND r.Code=N'PURCHASE_OPERATOR'))
    LEFT JOIN dbo.CrmPartyPersonRelationRoles rr ON rr.RelationID=rel.RelationID AND rr.RoleID=r.ContactRoleID
    WHERE rel.RelationID=@RelationID AND @CanScope=1 ORDER BY r.SortOrder,r.ContactRoleID;

    SELECT pb.PartyBrandID,b.Name AS BrandName,pb.CommercialRelationship,pb.DirectSalesEnabled,
           CONVERT(bit,CASE WHEN selected.PartyBrandID IS NULL THEN 0 ELSE 1 END) AS Selected
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmPartyBrands pb ON pb.PartyID=p.PartyID AND pb.IsActive=1 AND ((p.CommercialRole IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')) OR (p.CommercialRole='CUSTOMER' AND pb.CommercialRelationship='CUSTOMER'))
    JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    LEFT JOIN dbo.CrmCommercialOperatorBrands selected ON selected.RelationID=rel.RelationID AND selected.PartyBrandID=pb.PartyBrandID
    WHERE rel.RelationID=@RelationID AND @CanScope=1 ORDER BY b.Name,pb.PartyBrandID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialOperatorAccess
 @Actor int,@RelationID int,@Active bit,@AllBrands bit=1,@RoleIDs nvarchar(max)=N'[]',
 @PartyBrandIDs nvarchar(max)=N'[]',@ExpectedVersion varchar(18)=NULL,@EditSettings bit=NULL,@CategoryIDs nvarchar(max)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 IF @Active IS NULL OR @AllBrands IS NULL THROW 51301,N'وضعیت دسترسی نامعتبر است.',1;
 DECLARE @RequestedVersion binary(8)=TRY_CONVERT(binary(8),@ExpectedVersion,1);
 IF @ExpectedVersion IS NOT NULL AND (@RequestedVersion IS NULL OR DATALENGTH(@ExpectedVersion)<>18) THROW 51302,N'نسخه دسترسی نامعتبر است.',1;
 IF ISNULL(ISJSON(@RoleIDs,ARRAY),0)<>1 OR ISNULL(ISJSON(@PartyBrandIDs,ARRAY),0)<>1
 OR EXISTS(SELECT 1 FROM OPENJSON(@RoleIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)
 OR EXISTS(SELECT 1 FROM OPENJSON(@PartyBrandIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)
 THROW 51301,N'فهرست نقش یا برند نامعتبر است.',1;
 DECLARE @Roles table(ID int PRIMARY KEY); DECLARE @Brands table(ID int PRIMARY KEY);
 INSERT @Roles SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@RoleIDs);
 INSERT @Brands SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@PartyBrandIDs);
 IF @CategoryIDs IS NOT NULL AND (ISNULL(ISJSON(@CategoryIDs,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@CategoryIDs))>500
   OR EXISTS(SELECT 1 FROM OPENJSON(@CategoryIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)) THROW 51306,N'فهرست گروه‌های کالا نامعتبر است.',1;
 DECLARE @Categories table(ID int PRIMARY KEY);
 INSERT @Categories SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@CategoryIDs);
 SET @EditSettings=ISNULL(@EditSettings,@Active);
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255),@Person int,@Party int,@PartyRole varchar(11),@Version binary(8),
 @CurrentActive bit=0,@CurrentAllBrands bit=1,@CanCreate bit=0,@CanEdit bit=0,@CanToggle bit=0,@Initial bit=0,@Change bit=0;
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION VisitorOperatorAccess;
  EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51302,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) THROW 51300,N'مجوز مدیریت حساب لازم است.',1;
  SET @CanCreate=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')),1,0);
  SET @CanEdit=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')),1,0);
  SET @CanToggle=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS')),1,0);
  IF @CanCreate=0 AND @CanEdit=0 AND @CanToggle=0 THROW 51300,N'مجوز مدیریت حساب لازم است.',1;
  SELECT @Person=PersonID FROM dbo.CrmPartyPersonRelations WHERE RelationID=@RelationID;
  IF @Person IS NULL THROW 51301,N'ارتباط فرد و طرف‌حساب یافت نشد.',1;
  SET @Resource=CONCAT(N'Raga360:visitor-operator:',@Person);
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
  IF @Lock<0 THROW 51302,N'دسترسی این فرد هم‌زمان در حال ویرایش است.',1;
  SELECT @Party=PartyID FROM dbo.CrmPartyPersonRelations WITH(UPDLOCK,HOLDLOCK) WHERE RelationID=@RelationID AND PersonID=@Person AND (@Active=0 OR IsActive=1);
  IF @Party IS NULL THROW 51301,N'ارتباط فعال فرد و طرف‌حساب یافت نشد.',1;
  SELECT @PartyRole=CommercialRole FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party;
  DECLARE @HasAgency bit=IIF(EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=@Party AND agentLink.CommercialRelationship='SALES_AGENT'),1,0),@HasSupply bit=IIF(EXISTS(SELECT 1 FROM dbo.CrmPartyBrands supplyLink WHERE supplyLink.PartyID=@Party AND supplyLink.CommercialRelationship='SUPPLIER' AND supplyLink.IsActive=1),1,0);
  SELECT @Version=AccessVersion,@CurrentActive=IsActive,@CurrentAllBrands=AllBrands FROM dbo.CrmCommercialOperatorAccess WITH(UPDLOCK,HOLDLOCK) WHERE RelationID=@RelationID;
  IF (@Version IS NULL AND @RequestedVersion IS NOT NULL) OR (@Version IS NOT NULL AND (@RequestedVersion IS NULL OR @RequestedVersion<>@Version)) THROW 51302,N'دسترسی تغییر کرده است. اطلاعات را تازه‌سازی کنید.',1;
  IF @Active<>@CurrentActive AND @CanToggle=0 THROW 51300,N'مجوز تغییر وضعیت سفارش‌گیری لازم است.',1;
  IF @Version IS NULL AND @CanCreate=1 AND @CanToggle=1 AND @Active=1
    AND NOT EXISTS(SELECT 1 FROM dbo.Users WITH(HOLDLOCK) WHERE CrmPersonID=@Person) SET @Initial=1;
  IF @CategoryIDs IS NOT NULL
  BEGIN
    IF @EditSettings=0 OR (ISNULL(@PartyRole,'') NOT IN ('SUPPLIER','SALES_AGENT') OR (@PartyRole='SUPPLIER' AND @HasAgency=0 AND NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID))) OR (@CanEdit=0 AND @Initial=0) THROW 51300,N'مجوز ویرایش گروه‌های کالایی فرد لازم است.',1;
    SET @Resource=CONCAT(N'CrmPartyBrandCategory:',@Party);
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
    IF @Lock<0 THROW 51302,N'سامانه مشغول است.',1;
    IF EXISTS(SELECT 1 FROM @Categories x WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=x.ID AND IsActive=1)
      OR (@HasSupply=0 AND EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=@Party)
      AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(x.ID) a JOIN dbo.CrmCommercialAgentAllowedCategories g ON g.PartyID=@Party AND g.ProductCategoryID=a.ProductCategoryID)))
      THROW 51306,N'گروه انتخاب‌شده نامعتبر، غیرفعال یا خارج از محدوده نماینده است.',1;
  END;
  IF @EditSettings=0
  BEGIN
    DELETE FROM @Roles; DELETE FROM @Brands;
    INSERT @Roles SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID
      WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR');
    INSERT @Brands SELECT PartyBrandID FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID;
    SET @AllBrands=@CurrentAllBrands;
  END;
  IF @PartyRole='CUSTOMER' AND (@Active=1 OR @EditSettings=1)
  BEGIN
    DECLARE @PurchaseRole int=(SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code=N'PURCHASE_OPERATOR' AND IsActive=1);
    IF @PurchaseRole IS NULL THROW 51304,N'نقش مسئول خرید فعال نیست.',1;
    DELETE FROM @Roles; DELETE FROM @Brands; INSERT @Roles VALUES(@PurchaseRole); SET @AllBrands=1;
  END;
  IF @EditSettings=1 OR (@Version IS NULL AND @Active=1 AND @PartyRole='CUSTOMER')
  BEGIN
    IF @Version IS NULL OR @AllBrands<>@CurrentAllBrands
     OR EXISTS(SELECT ID FROM @Roles EXCEPT SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR'))
     OR EXISTS(SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR') EXCEPT SELECT ID FROM @Roles)
     OR EXISTS(SELECT ID FROM @Brands EXCEPT SELECT PartyBrandID FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID)
     OR EXISTS(SELECT PartyBrandID FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID EXCEPT SELECT ID FROM @Brands)
    SET @Change=1;
    IF @CategoryIDs IS NOT NULL AND (EXISTS(SELECT ID FROM @Categories EXCEPT SELECT ProductCategoryID FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID)
      OR EXISTS(SELECT ProductCategoryID FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID EXCEPT SELECT ID FROM @Categories)) SET @Change=1;
    IF @Change=1 AND @CanEdit=0 AND @Initial=0 AND NOT (@Version IS NULL AND @PartyRole='CUSTOMER' AND @Active=1 AND @CanToggle=1)
      THROW 51300,N'مجوز ویرایش دسترسی سفارش‌گیری لازم است.',1;
  END;
  IF @Active=1 OR @Change=1
  BEGIN
    IF @PartyRole IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND IsActive=1 AND CooperationEndedAt IS NULL)
      OR NOT EXISTS(SELECT 1 FROM dbo.CrmPersons WITH(HOLDLOCK) WHERE PersonID=@Person AND IsActive=1 AND CooperationEndedAt IS NULL)
      THROW 51301,N'فرد و طرف‌حساب تجاری باید فعال باشند.',1;
    IF @Active=1 AND EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess WITH(UPDLOCK,HOLDLOCK) WHERE PersonID=@Person AND IsActive=1 AND RelationID<>@RelationID)
      THROW 51303,N'ابتدا دسترسی عملیاتی این فرد را در طرف‌حساب قبلی غیرفعال کنید.',1;
    IF NOT EXISTS(SELECT 1 FROM @Roles) OR EXISTS(SELECT 1 FROM @Roles x LEFT JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=x.ID AND r.IsActive=1
      WHERE r.Code IS NULL OR NOT ((@PartyRole IN('SUPPLIER','SALES_AGENT') AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR')) OR ((@PartyRole IN('SALES_AGENT','CUSTOMER') OR (@PartyRole='SUPPLIER' AND @HasAgency=1)) AND r.Code=N'PURCHASE_OPERATOR')))
      THROW 51304,N'نقش عملیاتی با نقش تجاری طرف‌حساب سازگار نیست.',1;
    IF (@AllBrands=1 AND EXISTS(SELECT 1 FROM @Brands)) OR (@AllBrands=0 AND NOT EXISTS(SELECT 1 FROM @Brands))
      OR EXISTS(SELECT 1 FROM @Brands x LEFT JOIN dbo.CrmPartyBrands pb WITH(HOLDLOCK) ON pb.PartyBrandID=x.ID AND pb.PartyID=@Party AND pb.IsActive=1 AND ((@PartyRole IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')) OR (@PartyRole='CUSTOMER' AND pb.CommercialRelationship='CUSTOMER'))
       LEFT JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID AND b.IsActive=1 WHERE b.BrandID IS NULL)
      THROW 51305,N'برند انتخاب‌شده به ارتباط تجاری معتبر همین طرف‌حساب تعلق ندارد.',1;
  END;
  IF @Version IS NULL AND (@Active=1 OR @Change=1)
    INSERT dbo.CrmCommercialOperatorAccess(RelationID,PersonID,IsActive,AllBrands,CreatedBy,CreatedAt,UpdatedBy,UpdatedAt)
      VALUES(@RelationID,@Person,@Active,@AllBrands,@Actor,SYSDATETIME(),@Actor,SYSDATETIME());
  ELSE IF @Version IS NOT NULL AND (@Active<>@CurrentActive OR @Change=1)
    UPDATE dbo.CrmCommercialOperatorAccess SET IsActive=@Active,AllBrands=CASE WHEN @Change=1 THEN @AllBrands ELSE AllBrands END,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE RelationID=@RelationID;
  IF @Change=1
  BEGIN
    DELETE rr FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID
      WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR') AND NOT EXISTS(SELECT 1 FROM @Roles x WHERE x.ID=rr.RoleID);
    INSERT dbo.CrmPartyPersonRelationRoles(RelationID,RoleID,UserID_InsertFirst) SELECT @RelationID,x.ID,@Actor FROM @Roles x
      WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(UPDLOCK,HOLDLOCK) WHERE rr.RelationID=@RelationID AND rr.RoleID=x.ID);
    DELETE FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID;
    INSERT dbo.CrmCommercialOperatorBrands(RelationID,PartyBrandID) SELECT @RelationID,ID FROM @Brands;
  END;
  IF @CategoryIDs IS NOT NULL AND @Change=1
  BEGIN
    DELETE FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID;
    INSERT dbo.CrmCommercialOperatorAllowedCategories(RelationID,ProductCategoryID) SELECT @RelationID,ID FROM @Categories;
  END;
  SELECT @Version=AccessVersion FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=@RelationID;
  IF @Own=1 COMMIT;
  SELECT @RelationID RelationID,CONVERT(varchar(18),@Version,1) AccessVersion;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorOperatorAccess;
  THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialAgentCategoryPolicy @Actor int,@PartyID int
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
 OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW')) THROW 51031,N'مجوز مشاهده لازم است.',1;
 SELECT CONVERT(varchar(18),CONVERT(binary(8),cfg.PolicyVersion),1) PolicyVersion,
   (SELECT ProductCategoryID AS id FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=p.PartyID ORDER BY ProductCategoryID FOR JSON PATH) Categories
 FROM dbo.CrmParties p LEFT JOIN dbo.CrmCommercialAgentCategoryPolicies cfg ON cfg.PartyID=p.PartyID
 WHERE p.PartyID=@PartyID AND (p.CommercialRole='SALES_AGENT' OR (p.CommercialRole='SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=p.PartyID AND agentLink.CommercialRelationship='SALES_AGENT')));
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialAgentCategoryPolicy
 @Actor int,@PartyID int,@CategoryIDs nvarchar(max)=NULL,@ExpectedVersion varchar(18)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 DECLARE @Requested binary(8)=TRY_CONVERT(binary(8),@ExpectedVersion,1);
 IF @ExpectedVersion IS NOT NULL AND (@Requested IS NULL OR DATALENGTH(@ExpectedVersion)<>18) THROW 51026,N'نسخه تنظیمات نامعتبر است.',1;
 IF @CategoryIDs IS NOT NULL AND (ISNULL(ISJSON(@CategoryIDs,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@CategoryIDs))>500
  OR EXISTS(SELECT 1 FROM OPENJSON(@CategoryIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)) THROW 51024,N'فهرست گروه‌ها نامعتبر است.',1;
 DECLARE @C table(ID int PRIMARY KEY);
 INSERT @C SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@CategoryIDs);
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Version binary(8),@Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID);
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION AgentCategories;
  EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
  OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THROW 51031,N'مجوز مدیریت طرف‌حساب لازم است.',1;
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@PartyID AND (CommercialRole='SALES_AGENT' OR (CommercialRole='SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands agentLink WHERE agentLink.PartyID=@PartyID AND agentLink.CommercialRelationship='SALES_AGENT')))) THROW 51024,N'نماینده فروش یافت نشد.',1;
  SELECT @Version=PolicyVersion FROM dbo.CrmCommercialAgentCategoryPolicies WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
  IF (@Version IS NULL AND @Requested IS NOT NULL) OR (@Version IS NOT NULL AND (@Requested IS NULL OR @Version<>@Requested)) THROW 51026,N'تنظیمات هم‌زمان تغییر کرده‌اند؛ صفحه را تازه‌سازی کنید.',1;
  IF @CategoryIDs IS NOT NULL
  BEGIN
   IF EXISTS(SELECT 1 FROM @C x WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=x.ID AND IsActive=1)) THROW 51024,N'گروه انتخاب‌شده نامعتبر یا غیرفعال است.',1;
   IF @Version IS NULL AND EXISTS(SELECT 1 FROM @C) INSERT dbo.CrmCommercialAgentCategoryPolicies(PartyID,UpdatedAt,UpdatedBy) VALUES(@PartyID,SYSDATETIME(),@Actor);
   ELSE IF @Version IS NOT NULL UPDATE dbo.CrmCommercialAgentCategoryPolicies SET UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE PartyID=@PartyID;
   DELETE FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=@PartyID;
   INSERT dbo.CrmCommercialAgentAllowedCategories(PartyID,ProductCategoryID) SELECT @PartyID,ID FROM @C;
  END;
  IF @Own=1 COMMIT;
  SELECT 1 Success,N'گروه‌های کالایی نماینده ذخیره شد.' Message;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION AgentCategories;
  THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetOrderCustomerRules @Actor int,@PersonID int,@PartyID int ,@OperationContext bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR
      (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')) AND
        (ISNULL(@OperationContext,0)=0 OR (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')) AND NOT (
           EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')) AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
           AND NOT EXISTS(SELECT 1 FROM dbo.Users WHERE CrmPersonID=@PersonID)))))
        THROW 51240,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    SELECT r.RuleID,r.BrandID,COALESCE(b.Name,N'همه برندها') BrandName,r.AccessMode,r.IsActive,CONVERT(bit,CASE WHEN r.ScopeSupplierPartyID IS NULL THEN 1 ELSE 0 END) AS RequiresSeller,
        (SELECT t.PartyTypeID,t.IsActive,ct.DisplayName FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID WHERE t.RuleID=r.RuleID AND t.DeletedAt IS NULL FOR JSON PATH) Types,
        (SELECT a.ActivityID,a.IsActive,ca.DisplayName FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID WHERE a.RuleID=r.RuleID AND a.DeletedAt IS NULL FOR JSON PATH) Activities,
        (SELECT x.PartyID,x.IsActive,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmOrderCustomerRuleParties x JOIN dbo.CrmParties p ON p.PartyID=x.PartyID WHERE x.RuleID=r.RuleID AND x.DeletedAt IS NULL AND x.PartyID<>@PartyID FOR JSON PATH) Customers
    FROM dbo.CrmOrderCustomerRules r LEFT JOIN dbo.CrmBrands b ON b.BrandID=r.BrandID
    WHERE r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1))) ORDER BY b.Name,r.AccessMode;
    SELECT b.BrandID,b.Name FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1 AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmParties seller WHERE seller.PartyID=@PartyID AND seller.CommercialRole IN ('SUPPLIER','SALES_AGENT')) ORDER BY b.Name;
    SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
    SELECT a.ActivityID,a.PartyTypeID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
    WHERE a.IsActive=1 AND t.IsActive=1 ORDER BY a.DisplayName;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveOrderCustomerRule
    @Actor int,@PersonID int,@PartyID int,@RuleID int=NULL,@BrandID int=NULL,@Mode varchar(10)=NULL,
    @Types nvarchar(max)=N'[]',@Activities nvarchar(max)=N'[]',@Active bit=1,@Action varchar(8)='SAVE',@Customers nvarchar(max)=N'[]',@CriterionKind varchar(8)=NULL,@CriterionID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;
    DECLARE @OwnRuleTransaction bit=IIF(@@TRANCOUNT=0,1,0);
    BEGIN TRY
    IF @OwnRuleTransaction=1 BEGIN TRAN; ELSE SAVE TRANSACTION VisitorCustomerRule;
    DECLARE @PermissionLock int,@PersonLock nvarchar(255)=CONCAT(N'Raga360:visitor-operator:',@PersonID);
    EXEC @PermissionLock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
    IF @PermissionLock<0 THROW 51302,N'سامانه مشغول است.',1;
    EXEC @PermissionLock=sys.sp_getapplock @Resource=@PersonLock,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
    IF @PermissionLock<0 THROW 51302,N'سامانه مشغول است.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) THROW 51240,N'مجوز مدیریت مشتریان لازم است.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS'))
    BEGIN
        IF NOT (@Action='SAVE' AND @RuleID IS NULL AND @Active=1
          AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE'))
          AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
          AND NOT EXISTS(SELECT 1 FROM dbo.Users WITH(HOLDLOCK) WHERE CrmPersonID=@PersonID)
          AND NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess cfg JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=cfg.RelationID WHERE rel.PersonID=@PersonID AND rel.PartyID=@PartyID)
          AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE CrmPersonID=@PersonID AND ScopeSupplierPartyID=@PartyID AND DeletedAt IS NULL AND AccessMode=@Mode AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL))))
          THROW 51240,N'مجوز ویرایش مشتریان لازم است.',1;
    END;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WITH(HOLDLOCK) WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;

    IF @Action='ASSIGN'
    BEGIN
        UPDATE r SET ScopeSupplierPartyID=@PartyID,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor
        FROM dbo.CrmOrderCustomerRules r WITH(UPDLOCK,HOLDLOCK)
        WHERE r.RuleID=@RuleID AND r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND r.ScopeSupplierPartyID IS NULL
          AND EXISTS (
              SELECT 1 FROM dbo.CrmPartyPersonRelations rel
              JOIN dbo.CrmCommercialOperatorAccess cfg ON cfg.RelationID=rel.RelationID AND cfg.IsActive=1
              JOIN dbo.CrmParties seller ON seller.PartyID=rel.PartyID AND seller.IsActive=1 AND seller.CooperationEndedAt IS NULL
              JOIN dbo.CrmPartyBrands pb ON pb.PartyID=seller.PartyID AND pb.IsActive=1 AND pb.BrandID=r.BrandID
                  AND seller.CommercialRole IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')
              JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
              WHERE rel.PersonID=@PersonID AND rel.PartyID=@PartyID AND rel.IsActive=1);
        IF @@ROWCOUNT<>1 THROW 51241,'Legacy rule requires a valid operational seller for this brand.',1;
        IF @OwnRuleTransaction=1 COMMIT;
        RETURN;
    END;
    IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(UPDLOCK,HOLDLOCK)
        WHERE r.RuleID=@RuleID AND r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND r.ScopeSupplierPartyID=@PartyID) THROW 51241,'Rule not found.',1;
    IF @Action IN ('REMOVE','SETITEM') AND @RuleID IS NOT NULL
    BEGIN
        IF @CriterionKind='CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='SELECTED')
            UPDATE dbo.CrmOrderCustomerRuleParties SET IsActive=CASE WHEN @Action='REMOVE' THEN 0 ELSE @Active END,
                DeletedAt=CASE WHEN @Action='REMOVE' THEN SYSDATETIME() ELSE NULL END
            WHERE RuleID=@RuleID AND PartyID=@CriterionID AND DeletedAt IS NULL;
        ELSE IF @CriterionKind='TYPE' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='CLASSIFIED')
            UPDATE dbo.CrmOrderCustomerRuleTypes SET IsActive=CASE WHEN @Action='REMOVE' THEN 0 ELSE @Active END,
                DeletedAt=CASE WHEN @Action='REMOVE' THEN SYSDATETIME() ELSE NULL END
            WHERE RuleID=@RuleID AND PartyTypeID=@CriterionID AND DeletedAt IS NULL;
        ELSE IF @CriterionKind='ACTIVITY' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='CLASSIFIED')
            UPDATE dbo.CrmOrderCustomerRuleActivities SET IsActive=CASE WHEN @Action='REMOVE' THEN 0 ELSE @Active END,
                DeletedAt=CASE WHEN @Action='REMOVE' THEN SYSDATETIME() ELSE NULL END
            WHERE RuleID=@RuleID AND ActivityID=@CriterionID AND DeletedAt IS NULL;
        ELSE THROW 51241,'Invalid access criterion.',1;
        IF @@ROWCOUNT=0 THROW 51241,'Access criterion not found.',1;
        UPDATE dbo.CrmOrderCustomerRules SET UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    END
    ELSE IF @Action='DELETE' AND @RuleID IS NOT NULL
        UPDATE dbo.CrmOrderCustomerRules SET DeletedAt=SYSDATETIME(),IsActive=0,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    ELSE IF @Action='TOGGLE' AND @RuleID IS NOT NULL
    BEGIN
        IF @Active=1 AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='OWN') THROW 51241,'Replace the legacy access mode.',1;
        UPDATE dbo.CrmOrderCustomerRules SET IsActive=@Active,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    END
    ELSE IF @Action='SAVE'
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties seller WHERE seller.PartyID=@PartyID AND seller.CommercialRole IN ('SUPPLIER','SALES_AGENT')) OR @Mode IS NULL OR @Mode NOT IN ('SELECTED','CLASSIFIED','ALL')
          OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.BrandID=@BrandID AND b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1 AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')))
          OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
            THROW 51241,'Invalid brand or access criteria.',1;
        IF (@Mode='CLASSIFIED' AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Types)) AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Activities)))
          OR (@Mode<>'CLASSIFIED' AND (EXISTS(SELECT 1 FROM OPENJSON(@Types)) OR EXISTS(SELECT 1 FROM OPENJSON(@Activities))))
          OR EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE j.type<>2 OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
          OR EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE j.type<>2 OR NOT EXISTS(SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID WHERE a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1 AND t.IsActive=1))
            THROW 51241,'Invalid classification selection.',1;
        IF ISNULL(ISJSON(@Customers,ARRAY),0)<>1 THROW 51241,'Invalid customer list.',1;
        IF (@Mode='SELECTED' AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Customers)))
           OR (@Mode<>'SELECTED' AND EXISTS(SELECT 1 FROM OPENJSON(@Customers)))
           OR EXISTS(SELECT 1 FROM OPENJSON(@Customers) j WHERE j.type<>2 OR NOT EXISTS (
               SELECT 1 FROM dbo.CrmParties p WITH(HOLDLOCK)
               WHERE p.PartyID=TRY_CONVERT(int,j.value) AND p.PartyID<>@PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL))
            THROW 51241,'Invalid selected customers.',1;
        IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL AND ScopeSupplierPartyID=@PartyID)) AND AccessMode=@Mode)
            THROW 51241,'Existing rule brand and mode cannot be changed.',1;
        IF @RuleID IS NULL AND (@BrandID IS NULL OR @Mode IN ('SELECTED','CLASSIFIED'))
            SELECT @RuleID=RuleID,@Active=IsActive FROM dbo.CrmOrderCustomerRules WITH(UPDLOCK,HOLDLOCK)
            WHERE CrmPersonID=@PersonID AND ScopeSupplierPartyID=@PartyID AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL)) AND AccessMode=@Mode AND DeletedAt IS NULL;
        IF @RuleID IS NULL
        BEGIN
            INSERT dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,ScopeSupplierPartyID,AccessMode,IsActive,CreatedBy) VALUES(@PersonID,@BrandID,@PartyID,@Mode,@Active,@Actor);
            SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
        END
        ELSE UPDATE dbo.CrmOrderCustomerRules SET IsActive=@Active,
            UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
        UPDATE x SET IsActive=1,DeletedAt=NULL FROM dbo.CrmOrderCustomerRuleParties x
        WHERE x.RuleID=@RuleID AND x.DeletedAt IS NOT NULL
            AND EXISTS(SELECT 1 FROM OPENJSON(@Customers) j WHERE TRY_CONVERT(int,j.value)=x.PartyID);
        INSERT dbo.CrmOrderCustomerRuleParties(RuleID,PartyID)
        SELECT DISTINCT @RuleID,TRY_CONVERT(int,j.value) FROM OPENJSON(@Customers) j
        WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleParties x WHERE x.RuleID=@RuleID AND x.PartyID=TRY_CONVERT(int,j.value));
        UPDATE x SET IsActive=1,DeletedAt=NULL FROM dbo.CrmOrderCustomerRuleTypes x
        WHERE x.RuleID=@RuleID AND x.DeletedAt IS NOT NULL
            AND EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE TRY_CONVERT(int,j.value)=x.PartyTypeID);
        INSERT dbo.CrmOrderCustomerRuleTypes(RuleID,PartyTypeID)
        SELECT DISTINCT @RuleID,TRY_CONVERT(int,j.value) FROM OPENJSON(@Types) j
        WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes x WHERE x.RuleID=@RuleID AND x.PartyTypeID=TRY_CONVERT(int,j.value));
        UPDATE x SET IsActive=1,DeletedAt=NULL FROM dbo.CrmOrderCustomerRuleActivities x
        WHERE x.RuleID=@RuleID AND x.DeletedAt IS NOT NULL
            AND EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE TRY_CONVERT(int,j.value)=x.ActivityID);
        INSERT dbo.CrmOrderCustomerRuleActivities(RuleID,ActivityID)
        SELECT DISTINCT @RuleID,TRY_CONVERT(int,j.value) FROM OPENJSON(@Activities) j
        WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities x WHERE x.RuleID=@RuleID AND x.ActivityID=TRY_CONVERT(int,j.value));
    END
    ELSE THROW 51241,'Invalid action.',1;
    IF @OwnRuleTransaction=1 COMMIT;
    END TRY BEGIN CATCH
      IF @OwnRuleTransaction=1 AND XACT_STATE()<>0 ROLLBACK;
      ELSE IF @OwnRuleTransaction=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorCustomerRule;
      THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_ListOrderRuleCandidates @Actor int,@PartyID int,@PersonID int,@BrandID int=NULL,@Search nvarchar(150)=NULL ,@OperationContext bit=0
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR
      (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')) AND
        (ISNULL(@OperationContext,0)=0 OR (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')) AND NOT (
           EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')) AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
           AND NOT EXISTS(SELECT 1 FROM dbo.Users WHERE CrmPersonID=@PersonID)))))
        THROW 51240,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PartyID=@PartyID AND PersonID=@PersonID AND IsActive=1)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1 WHERE pb.PartyID=@PartyID AND pb.BrandID=@BrandID AND pb.IsActive=1 AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')))
 THROW 51241,'Invalid source party or brand.',1;
 SELECT TOP(50) p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmParties p
 WHERE p.PartyID<>@PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 AND (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
 ORDER BY DisplayName,p.PartyID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL,@Actor int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Actor IS NOT NULL AND dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_VIEW')=0 THROW 51177,'Product permission denied.',1;
    SELECT TOP (30) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,OfficialName)>0 OR CHARINDEX(@Search,TradeName)>0)
      AND (CommercialRole IS NULL OR CommercialRole='SUPPLIER' OR EXISTS (
          SELECT 1 FROM dbo.CrmPartyBrands legacy WHERE legacy.PartyID=CrmParties.PartyID
              AND legacy.IsActive=1 AND (legacy.CommercialRelationship IS NULL OR (CrmParties.CommercialRole='SALES_AGENT' AND legacy.CommercialRelationship='SUPPLIER'))))
    ORDER BY label,PartyID;
    IF @Actor IS NULL
    BEGIN
    SELECT pb.PartyBrandID value,b.Name label FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1 ORDER BY b.Name;
    END
    ELSE
    BEGIN
      SELECT pb.PartyBrandID value,b.Name label,pb.BrandID,pb.CommercialRelationship,pb.IsActive LinkActive,b.IsActive BrandActive,
        party.CommercialRole,party.IsActive SupplierActive,party.CooperationEndedAt,
        CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1) CommercialVersion,
        CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THEN 0 ELSE 1 END) CanManageRelationship,
        CONVERT(bit,CASE WHEN pb.IsActive=1 AND b.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER') THEN 1 ELSE 0 END) Selectable
      FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID JOIN dbo.CrmParties party ON party.PartyID=pb.PartyID
      WHERE pb.PartyID=@Party AND ((pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER') AND b.IsActive=1) OR pb.PartyBrandID=@PartyBrand)
      ORDER BY b.Name,pb.PartyBrandID;
    END;
    SELECT c.ProductCategoryID value,c.DisplayName label FROM dbo.CrmProductCategories c WHERE c.IsActive=1
      AND (@PartyBrand IS NULL OR EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
        WHERE pc.ProductCategoryID=c.ProductCategoryID AND pc.IsActive=1 AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND pb.PartyID=@Party AND pb.PartyBrandID=@PartyBrand))
    ORDER BY c.DisplayName;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
END
GO

-- Requires patch 242. The order-page contract remains three result sets.
-- Exact-ID lookups can omit list-only filter options; defaults preserve existing callers.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceOrderPage
 @Actor int,@Mode varchar(8),@Filters nvarchar(max)=N'{}',@Page int=1,@Size int=25,
 @Sort varchar(20)='order',@Direction varchar(4)='desc',@IncludeOptions bit=1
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

 -- Materialize the received-order scope once for this request, retaining the existing
 -- distinction between a forbidden internal viewer and a seller with an empty scope.
 DECLARE @SellerScope table(SellerID int NULL,AllSellers bit NOT NULL);
 DECLARE @AllSellers bit=0;
 IF @Mode='RECEIVED'
 BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
      JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
      JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
      WHERE ur.UserID=@Actor AND ur.IsActive=1 AND m.Url IN ('/commerce/received-orders','commerce/received-orders')
   ) THROW 51330,'Received order menu access is required.',1;
   INSERT @SellerScope(SellerID,AllSellers) SELECT SellerID,AllSellers FROM dbo.fn_CommerceReceivedOrderScope(@Actor);
   IF @Type='INTERNAL' AND NOT EXISTS(SELECT 1 FROM @SellerScope)
     THROW 51330,'Explicit internal order permission is required.',1;
   IF EXISTS(SELECT 1 FROM @SellerScope WHERE AllSellers=1) SET @AllSellers=1;
 END;

 DECLARE @HasIds bit=CASE WHEN EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.ids')) THEN 1 ELSE 0 END;
 DECLARE @Requested table(OrderID bigint PRIMARY KEY);
 IF @HasIds=1
   INSERT @Requested(OrderID) SELECT DISTINCT TRY_CONVERT(bigint,value) FROM OPENJSON(@Filters,'$.ids')
   WHERE TRY_CONVERT(bigint,value) IS NOT NULL;

 -- Only the requested keys are needed for receipt/detail requests. List options deliberately
 -- use the complete authorized key set, even when filters (including ids) narrow the list.
 CREATE TABLE #OrderScope(OrderID bigint NOT NULL PRIMARY KEY);
 IF @HasIds=1 AND ISNULL(@IncludeOptions,1)=0
 BEGIN
   IF @Mode='SHOP'
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.CustomerPartyID=@OwnParty AND s.Channel IN ('SHOP','MARKETER');
   ELSE IF @AllSellers=1
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER');
   ELSE
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER') AND EXISTS(SELECT 1 FROM @SellerScope v
         WHERE v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
 END
 ELSE
 BEGIN
   IF @Mode='SHOP'
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.CustomerPartyID=@OwnParty AND s.Channel IN ('SHOP','MARKETER');
   ELSE IF @AllSellers=1
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER');
   ELSE
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER') AND EXISTS(SELECT 1 FROM @SellerScope v
         WHERE v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
 END;

 DECLARE @Search nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.search')),N''),
    @Number nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.order')),N''),
    @From date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.from')),
    @Through date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.through')),
    @Status nvarchar(4000)=JSON_VALUE(@Filters,'$.status');
 DECLARE @SearchCode nvarchar(150)=TRANSLATE(@Search,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
 SET @Number=TRANSLATE(@Number,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');

 -- Parse the supplied multiselects once. Retain even invalid values so a nonempty
 -- filter can never accidentally become an unrestricted filter.
 DECLARE @Selections table(Kind varchar(16) NOT NULL,TextValue nvarchar(max),IntValue int NULL);
 INSERT @Selections(Kind,TextValue,IntValue)
 SELECT k.Kind,j.value,TRY_CONVERT(int,j.value)
 FROM (VALUES ('statuses'),('customers'),('sellers'),('agents'),('marketers'),('channels'),('brands'),('suppliers')) k(Kind)
 CROSS APPLY OPENJSON(@Filters,'$.'+k.Kind) j;

 -- Separate the key lookup from the optional filters. In particular, keep the exact-id
 -- seek plan independent of a wide list plan and of the number of multiselects.
 CREATE TABLE #Candidates(
   OrderID bigint NOT NULL, CustomerID int NOT NULL, CustomerName nvarchar(200) COLLATE DATABASE_DEFAULT NULL,
   SellerID int NOT NULL, OperationalSellerName nvarchar(4000) COLLATE DATABASE_DEFAULT NULL, SellerRole varchar(11) COLLATE DATABASE_DEFAULT NULL,
   MarketerPersonID int NULL, Channel varchar(8) COLLATE DATABASE_DEFAULT NOT NULL, CreatedAt datetime2(7) NOT NULL,
   PayableRial decimal(38,0) NOT NULL, StatusVersion int NOT NULL, Status varchar(16) COLLATE DATABASE_DEFAULT NOT NULL,
   BrandID int NOT NULL, SupplierID int NOT NULL
 );
 IF @HasIds=1
   INSERT #Candidates
 SELECT o.OrderID,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName),
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName),
    seller.CommercialRole,o.MarketerPersonID,s.Channel,s.CreatedAt,o.PayableRial,o.StatusVersion,
    ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),o.BrandID,o.SupplierPartyID
 FROM @Requested r JOIN #OrderScope v ON v.OrderID=r.OrderID
 JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;
 ELSE
   INSERT #Candidates
 SELECT o.OrderID,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName),
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName),
    seller.CommercialRole,o.MarketerPersonID,s.Channel,s.CreatedAt,o.PayableRial,o.StatusVersion,
    ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),o.BrandID,o.SupplierPartyID
 FROM #OrderScope v
 JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;

 -- Filter only the narrow, authorized candidate rows. An inactive multiselect never
 -- scans its selection table per order; an active one cannot broaden the result.
 SELECT c.*,CAST(NULL AS nvarchar(max)) Segments INTO #Matching
 FROM #Candidates c
 WHERE (@Search IS NULL OR CHARINDEX(@SearchCode,CONVERT(varchar(20),c.OrderID))>0 OR CHARINDEX(@Search,c.OperationalSellerName)>0)
 AND (@Number IS NULL OR CHARINDEX(@Number,CONVERT(varchar(20),c.OrderID))>0)
 AND (@From IS NULL OR c.CreatedAt>=@From) AND (@Through IS NULL OR CONVERT(date,c.CreatedAt)<=@Through)
 AND (@Status IS NULL OR @Status=c.Status);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='statuses')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='statuses' AND TextValue=m.Status);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='customers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='customers' AND IntValue=m.CustomerID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='sellers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='sellers' AND IntValue=m.SellerID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='agents')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='agents' AND IntValue=m.SellerID)
       OR NOT EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE o.OrderID=m.OrderID AND m.Channel='MARKETER' AND (
          EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(SupplierID int '$.group.SupplierPartyID') seg WHERE seg.SupplierID<>m.SellerID)
          OR (JSON_QUERY(o.PricingSnapshot,'$.segments') IS NULL AND o.SupplierPartyID<>m.SellerID)));
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='marketers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='marketers' AND IntValue=m.MarketerPersonID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='channels')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='channels' AND TextValue=m.Channel);

 -- Segment JSON is only loaded for surviving candidates when a segment filter is present.
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind IN ('brands','suppliers'))
   UPDATE m SET Segments=JSON_QUERY(o.PricingSnapshot,'$.segments')
   FROM #Matching m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID;
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='brands')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM (VALUES(1)) v(n)
       OUTER APPLY OPENJSON(m.Segments) WITH(BrandID int '$.group.BrandID') b
       JOIN @Selections j ON j.Kind='brands' AND j.IntValue=COALESCE(b.BrandID,m.BrandID));
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='suppliers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM (VALUES(1)) v(n)
       OUTER APPLY OPENJSON(m.Segments) WITH(SupplierID int '$.group.SupplierPartyID') b
       JOIN @Selections j ON j.Kind='suppliers' AND j.IntValue=COALESCE(b.SupplierID,m.SupplierID));

 SELECT COUNT(*) Total FROM #Matching;
 WITH Sorted AS (
  SELECT m.OrderID,m.CustomerID,m.CustomerName,m.SellerID,m.OperationalSellerName,m.CreatedAt,m.PayableRial,m.StatusVersion,m.Status,ROW_NUMBER() OVER(ORDER BY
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
 SELECT * INTO #PageOrders FROM Sorted WHERE Position BETWEEN (CONVERT(bigint,@Page)-1)*@Size+1 AND CONVERT(bigint,@Page)*@Size;

 -- All expensive detail work is now limited to the requested page.
 SELECT CONVERT(varchar(20),m.OrderID) OrderID,CONVERT(varchar(20),m.CustomerID) CustomerCode,
    m.CustomerName,m.SellerID,m.OperationalSellerName,COALESCE(names.Suppliers,o.SupplierName) SupplierName,COALESCE(names.Brands,o.BrandName) BrandName,
    IIF(o.MarketerPersonID IS NULL,NULL,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),o.ResponsibleName)) MarketerName,o.ResponsibleName,
    s.Channel,m.CreatedAt,s.Payment,(SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount,
    CONVERT(varchar(38),TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial'))) GrossRial,
    CONVERT(varchar(38),TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial'))+
      TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial'))) DiscountRial,CONVERT(varchar(38),m.PayableRial) PayableRial,
    m.Status,s.Notes,o.PricingSnapshot,
    h.ChangedAt StatusChangedAt,IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason
 FROM #PageOrders m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 LEFT JOIN dbo.CrmPersons person ON person.PersonID=o.MarketerPersonID
 LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=m.StatusVersion
 OUTER APPLY(SELECT
    (SELECT STRING_AGG(CONVERT(nvarchar(max),BrandName),N'، ') WITHIN GROUP (ORDER BY BrandName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.BrandName') BrandName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) brands) Brands,
    (SELECT STRING_AGG(CONVERT(nvarchar(max),SupplierName),N'، ') WITHIN GROUP (ORDER BY SupplierName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.SupplierName') SupplierName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) suppliers) Suppliers
 ) names
 ORDER BY m.Position;

 -- Options are a separate lightweight projection over the full authorized scope.
 -- The third result-set schema is preserved even when explicitly omitted.
 IF ISNULL(@IncludeOptions,1)=0
 BEGIN
   SELECT CAST(NULL AS varchar(10)) Kind,CAST(NULL AS int) ID,CAST(NULL AS nvarchar(max)) Label WHERE 1=0;
   RETURN;
 END;
 IF @Mode='SHOP'
 BEGIN
   SELECT 'sellers' Kind,ids.SellerID ID,
      MAX(COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName)) Label
   FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
   JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
   CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
   JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
   LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID
   GROUP BY ids.SellerID ORDER BY Label,ID;
   RETURN;
 END;
 -- Party facets do not require inspecting the person table for every order. The
 -- marketer lookup is limited to rows that actually have a marketer.
 SELECT ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName) SellerName,
       CONVERT(bit,CASE WHEN s.Channel='MARKETER' AND (
         EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(SupplierID int '$.group.SupplierPartyID') seg WHERE seg.SupplierID<>ids.SellerID)
         OR (JSON_QUERY(o.PricingSnapshot,'$.segments') IS NULL AND o.SupplierPartyID<>ids.SellerID)) THEN 1 ELSE 0 END) HasAgencySale,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) CustomerName,o.MarketerPersonID,o.ResponsibleName
 INTO #OptionParties
 FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;
 WITH Options AS (
   SELECT x.Kind,x.ID,x.Label FROM #OptionParties p
   CROSS APPLY(VALUES ('sellers',p.SellerID,p.SellerName),('agents',p.SellerID,p.SellerName),
       ('customers',p.CustomerPartyID,p.CustomerName)) x(Kind,ID,Label)
   WHERE x.Kind<>'agents' OR p.HasAgencySale=1
   UNION ALL
   SELECT 'marketers',p.MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),p.ResponsibleName)
   FROM #OptionParties p LEFT JOIN dbo.CrmPersons person ON person.PersonID=p.MarketerPersonID
   WHERE p.MarketerPersonID IS NOT NULL
   UNION ALL
   SELECT x.Kind,x.ID,x.Label FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
   JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
   JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
   OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') WITH (
      BrandID int '$.group.BrandID',BrandName nvarchar(200) '$.group.BrandName',
      SupplierID int '$.group.SupplierPartyID',SupplierName nvarchar(500) '$.group.SupplierName') b
   CROSS APPLY(VALUES('brands',COALESCE(b.BrandID,o.BrandID),COALESCE(b.BrandName,o.BrandName)),
       ('suppliers',COALESCE(b.SupplierID,o.SupplierPartyID),COALESCE(b.SupplierName,o.SupplierName))) x(Kind,ID,Label)
 )
 SELECT Kind,ID,MAX(Label) Label FROM Options GROUP BY Kind,ID ORDER BY Kind,Label,ID;
END;
GO

CREATE OR ALTER TRIGGER dbo.tr_CrmParties_RecordHistory ON dbo.[CrmParties]
AFTER INSERT, UPDATE, DELETE AS
BEGIN
 SET NOCOUNT ON;
 -- Validate only actual role changes, including every row of a set-based UPDATE.
 -- HOLDLOCK protects the dependent records and empty key ranges until the parent write commits.
 IF UPDATE(CommercialRole)
 BEGIN
  DECLARE @RoleChanges table (PartyID int PRIMARY KEY, OldRole varchar(11) NULL, NewRole varchar(11) NULL);
  INSERT @RoleChanges(PartyID,OldRole,NewRole)
   SELECT i.PartyID,d.CommercialRole,i.CommercialRole
   FROM inserted i JOIN deleted d ON d.PartyID=i.PartyID
   WHERE ISNULL(i.CommercialRole,'')<>ISNULL(d.CommercialRole,'');
  IF EXISTS(SELECT 1 FROM @RoleChanges)
  BEGIN
   IF EXISTS(SELECT 1 FROM @RoleChanges c JOIN dbo.CrmPartyBrands pb WITH(HOLDLOCK) ON pb.PartyID=c.PartyID
      WHERE pb.CommercialRelationship IS NOT NULL AND NOT
       ((ISNULL(c.NewRole,'') IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT'))
         OR (ISNULL(c.NewRole,'')='CUSTOMER' AND pb.CommercialRelationship='CUSTOMER')))
     THROW 51024,N'ارتباط تجاری برند، حتی در وضعیت غیرفعال، با نقش جدید سازگار نیست. ابتدا ارتباط برند را به‌صورت مجاز تعیین تکلیف کنید.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c JOIN dbo.CommerceProducts p WITH(HOLDLOCK) ON p.SupplierPartyID=c.PartyID AND p.IsActive=1
      WHERE ISNULL(c.NewRole,'') NOT IN ('SUPPLIER','SALES_AGENT') OR (c.NewRole='SALES_AGENT' AND p.PartyBrandID IS NULL))
     THROW 51024,N'این طرف‌حساب تأمین‌کننده کالای فعال است؛ نقش تجاری جدید با کالاهای فعال سازگار نیست.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c JOIN dbo.Users u WITH(HOLDLOCK) ON u.CrmPartyID=c.PartyID AND u.IsActive=1
      WHERE IIF(c.OldRole IS NULL OR c.OldRole='CUSTOMER',1,0)<>IIF(c.NewRole IS NULL OR c.NewRole='CUSTOMER',1,0))
     THROW 51024,N'حساب مستقیم فعال این طرف‌حساب با نقش تجاری جدید سازگار نیست. ابتدا وضعیت دسترسی آن را تعیین تکلیف کنید.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c
      JOIN dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) ON rel.PartyID=c.PartyID AND rel.IsActive=1
      JOIN dbo.CrmCommercialOperatorAccess a WITH(HOLDLOCK) ON a.RelationID=rel.RelationID AND a.IsActive=1
      WHERE c.NewRole IS NULL OR IIF(c.OldRole='CUSTOMER',1,0)<>IIF(c.NewRole='CUSTOMER',1,0)
        OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(HOLDLOCK) JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=rr.RoleID
            WHERE rr.RelationID=rel.RelationID AND r.IsActive=1 AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR'))
        OR EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(HOLDLOCK) JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=rr.RoleID
            WHERE rr.RelationID=rel.RelationID AND r.IsActive=1 AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
             AND NOT ((c.NewRole IN ('SUPPLIER','SALES_AGENT') AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR'))
               OR ((c.NewRole IN ('CUSTOMER','SALES_AGENT') OR (c.NewRole='SUPPLIER' AND EXISTS(
                    SELECT 1 FROM dbo.CrmPartyBrands agency WITH(HOLDLOCK) WHERE agency.PartyID=c.PartyID AND agency.CommercialRelationship='SALES_AGENT'))) AND r.Code=N'PURCHASE_OPERATOR'))))
     THROW 51024,N'دسترسی سفارش‌گیری فعال یا نقش عملیاتی یکی از افراد مرتبط با نقش جدید ناسازگار است. ابتدا دسترسی ناسازگار را غیرفعال یا اصلاح کنید.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c JOIN dbo.CrmOrderCustomerRules r WITH(HOLDLOCK) ON r.IsActive=1 AND r.DeletedAt IS NULL
      AND (r.ScopeSupplierPartyID=c.PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS(
          SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) WHERE rel.PartyID=c.PartyID AND rel.PersonID=r.CrmPersonID AND rel.IsActive=1)))
      WHERE ISNULL(c.NewRole,'') NOT IN ('SUPPLIER','SALES_AGENT'))
     THROW 51024,N'قواعد فعال مشتریان مجاز فروش با نقش تجاری جدید سازگار نیستند. ابتدا این قواعد را تعیین تکلیف کنید.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c JOIN dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) ON rel.PartyID=c.PartyID AND rel.IsActive=1
      JOIN dbo.CrmCustomerMarketers m WITH(HOLDLOCK) ON m.CrmPersonID=rel.PersonID AND m.IsActive=1
      WHERE ISNULL(c.NewRole,'') NOT IN ('SUPPLIER','SALES_AGENT'))
     THROW 51024,N'تخصیص فعال بازاریاب مشتری با نقش تجاری جدید سازگار نیست. ابتدا تخصیص ناسازگار را تعیین تکلیف کنید.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c WHERE c.OldRole IN ('SUPPLIER','SALES_AGENT') AND ISNULL(c.NewRole,'') NOT IN ('SUPPLIER','SALES_AGENT')
      AND (EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories g WITH(HOLDLOCK) WHERE g.PartyID=c.PartyID)
       OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories g WITH(HOLDLOCK) JOIN dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) ON rel.RelationID=g.RelationID WHERE rel.PartyID=c.PartyID)))
     THROW 51024,N'ابتدا محدودیت گروه‌های کالایی نماینده و افراد مرتبط را تعیین تکلیف کنید.',1;
   IF EXISTS(SELECT 1 FROM @RoleChanges c JOIN dbo.CrmCustomerPurchasePolicies p WITH(HOLDLOCK) ON p.PartyID=c.PartyID
      WHERE c.OldRole='CUSTOMER' AND ISNULL(c.NewRole,'')<>'CUSTOMER' AND (p.RestrictBrands=1 OR p.RestrictCategories=1))
     THROW 51024,N'محدودیت خرید فعال مشتری با نقش تجاری جدید سازگار نیست. ابتدا محدودیت‌ها را تعیین تکلیف کنید.',1;
  END;
 END;
 INSERT dbo.CrmRecordHistory(EntityType,EntityID,SourceTable,RecordID,ActionType,ChangedBy,FieldName,OldValue,NewValue)
 SELECT scope.EntityType,scope.EntityID,N'CrmParties',COALESCE(i.[PartyID],d.[PartyID]),
 CASE WHEN i.[PartyID] IS NULL THEN 'DELETE' WHEN d.[PartyID] IS NULL THEN 'INSERT' ELSE 'UPDATE' END,
 CASE WHEN d.[PartyID] IS NULL THEN i.UserID_InsertFirst WHEN i.[PartyID] IS NOT NULL THEN i.UserID_LastUpdate ELSE TRY_CONVERT(int,SESSION_CONTEXT(N'CrmDeleteActor')) END,
 f.FieldName,f.OldValue,f.NewValue
 FROM inserted i FULL JOIN deleted d ON d.[PartyID]=i.[PartyID]
 CROSS APPLY (SELECT DISTINCT EntityType,EntityID FROM (VALUES ('PARTY',i.[PartyID]),('PARTY',d.[PartyID])) v(EntityType,EntityID) WHERE EntityID IS NOT NULL) scope
 CROSS APPLY (VALUES (N'OfficialName',CONVERT(nvarchar(max),d.[OfficialName]),CONVERT(nvarchar(max),i.[OfficialName])),
(N'TradeName',CONVERT(nvarchar(max),d.[TradeName]),CONVERT(nvarchar(max),i.[TradeName])),
(N'RegistrationNumber',CONVERT(nvarchar(max),d.[RegistrationNumber]),CONVERT(nvarchar(max),i.[RegistrationNumber])),
(N'EconomicCode',CONVERT(nvarchar(max),d.[EconomicCode]),CONVERT(nvarchar(max),i.[EconomicCode])),
(N'IdentifierNumber',CONVERT(nvarchar(max),d.[IdentifierNumber]),CONVERT(nvarchar(max),i.[IdentifierNumber])),
(N'IdentifierDate',CONVERT(nvarchar(max),d.[IdentifierDate]),CONVERT(nvarchar(max),i.[IdentifierDate])),
(N'Description',CONVERT(nvarchar(max),d.[Description]),CONVERT(nvarchar(max),i.[Description])),
(N'IsActive',CONVERT(nvarchar(max),d.[IsActive]),CONVERT(nvarchar(max),i.[IsActive])),
(N'DepartmentID',CONVERT(nvarchar(max),d.[DepartmentID]),CONVERT(nvarchar(max),i.[DepartmentID])),
(N'PartyTypeID',CONVERT(nvarchar(max),d.[PartyTypeID]),CONVERT(nvarchar(max),i.[PartyTypeID])),
(N'ActivityID',CONVERT(nvarchar(max),d.[ActivityID]),CONVERT(nvarchar(max),i.[ActivityID])),
(N'PartyNature',CONVERT(nvarchar(max),d.[PartyNature]),CONVERT(nvarchar(max),i.[PartyNature])),
(N'CooperationEndedAt',CONVERT(nvarchar(max),d.[CooperationEndedAt]),CONVERT(nvarchar(max),i.[CooperationEndedAt])),
(N'Identifier1',CONVERT(nvarchar(max),d.[Identifier1]),CONVERT(nvarchar(max),i.[Identifier1])),
(N'Identifier2',CONVERT(nvarchar(max),d.[Identifier2]),CONVERT(nvarchar(max),i.[Identifier2]))) f(FieldName,OldValue,NewValue)
 WHERE EXISTS (SELECT f.OldValue COLLATE Latin1_General_100_BIN2,DATALENGTH(f.OldValue) EXCEPT SELECT f.NewValue COLLATE Latin1_General_100_BIN2,DATALENGTH(f.NewValue));
END
GO
