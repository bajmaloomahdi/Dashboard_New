-- Raga Visitor phase 2. Requires enterprise schema through patch 223.
-- Use the current CRM permissions, role assignments and authenticated account links.
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;

IF OBJECT_ID(N'dbo.CrmPartyBrandSalesAreas',N'U') IS NULL
    OR COL_LENGTH(N'dbo.CrmParties',N'CommercialRole') IS NULL
    THROW 51000,'Visitor phase one schema is required.',1;
IF NOT EXISTS (SELECT 1 FROM dbo.CrmContactRoles WHERE Code=N'101' AND IsActive=1)
    THROW 51000,'The existing sales manager role must be available.',1;

IF OBJECT_ID(N'dbo.UQ_CrmPartyPersonRelations_RelationPerson',N'UQ') IS NULL
    ALTER TABLE dbo.CrmPartyPersonRelations ADD CONSTRAINT UQ_CrmPartyPersonRelations_RelationPerson UNIQUE (RelationID,PersonID);

IF OBJECT_ID(N'dbo.CrmCommercialOperatorAccess',N'U') IS NULL
    CREATE TABLE dbo.CrmCommercialOperatorAccess (
        RelationID int NOT NULL CONSTRAINT PK_CrmCommercialOperatorAccess PRIMARY KEY,
        PersonID int NOT NULL,
        IsActive bit NOT NULL,
        AllBrands bit NOT NULL,
        AccessVersion rowversion NOT NULL,
        CreatedBy int NOT NULL,
        CreatedAt datetime2(0) NOT NULL,
        UpdatedBy int NOT NULL,
        UpdatedAt datetime2(0) NOT NULL,
        CONSTRAINT FK_CrmCommercialOperatorAccess_RelationPerson FOREIGN KEY (RelationID,PersonID)
            REFERENCES dbo.CrmPartyPersonRelations (RelationID,PersonID)
    );
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.CrmCommercialOperatorAccess') AND name=N'UX_CrmCommercialOperatorAccess_ActivePerson')
    CREATE UNIQUE INDEX UX_CrmCommercialOperatorAccess_ActivePerson
        ON dbo.CrmCommercialOperatorAccess(PersonID) WHERE IsActive=1;

IF OBJECT_ID(N'dbo.CrmCommercialOperatorBrands',N'U') IS NULL
    CREATE TABLE dbo.CrmCommercialOperatorBrands (
        RelationID int NOT NULL,
        PartyBrandID int NOT NULL,
        CONSTRAINT PK_CrmCommercialOperatorBrands PRIMARY KEY (RelationID,PartyBrandID),
        CONSTRAINT FK_CrmCommercialOperatorBrands_Access FOREIGN KEY (RelationID)
            REFERENCES dbo.CrmCommercialOperatorAccess (RelationID),
        CONSTRAINT FK_CrmCommercialOperatorBrands_PartyBrand FOREIGN KEY (PartyBrandID)
            REFERENCES dbo.CrmPartyBrands (PartyBrandID)
    );

INSERT dbo.CrmContactRoles (Code, DisplayName, SortOrder)
SELECT seed.Code, seed.DisplayName, seed.SortOrder
FROM (VALUES (N'MARKETER',N'بازاریاب',10), (N'SALES_OPERATOR',N'اپراتور فروش',11),
    (N'PURCHASE_OPERATOR',N'مسئول خرید',12)) seed(Code,DisplayName,SortOrder)
WHERE NOT EXISTS (SELECT 1 FROM dbo.CrmContactRoles r WITH (UPDLOCK,HOLDLOCK) WHERE r.Code=seed.Code);

IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE object_id=OBJECT_ID(N'dbo.CK_CrmOrderCustomerRules_BrandScope',N'C')
        AND definition LIKE N'% AND %')
    ALTER TABLE dbo.CrmOrderCustomerRules DROP CONSTRAINT CK_CrmOrderCustomerRules_BrandScope;
IF OBJECT_ID(N'dbo.CK_CrmOrderCustomerRules_BrandScope',N'C') IS NULL
    ALTER TABLE dbo.CrmOrderCustomerRules WITH CHECK ADD CONSTRAINT CK_CrmOrderCustomerRules_BrandScope
        CHECK (BrandID IS NOT NULL OR ScopeSupplierPartyID IS NOT NULL);

IF EXISTS (SELECT 1 FROM sys.indexes i JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
    WHERE i.object_id=OBJECT_ID(N'dbo.CrmOrderCustomerRules') AND i.name=N'UX_CrmOrderCustomerRules_Mode'
      AND ic.key_ordinal=2 AND COL_NAME(ic.object_id,ic.column_id)=N'BrandID')
    DROP INDEX UX_CrmOrderCustomerRules_Mode ON dbo.CrmOrderCustomerRules;
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.CrmOrderCustomerRules') AND name=N'UX_CrmOrderCustomerRules_Mode')
    CREATE UNIQUE INDEX UX_CrmOrderCustomerRules_Mode ON dbo.CrmOrderCustomerRules(CrmPersonID,ScopeSupplierPartyID,BrandID,AccessMode)
        WHERE DeletedAt IS NULL AND BrandID IS NOT NULL;

IF COL_LENGTH(N'dbo.CommerceCheckoutSubmissions',N'OperationalSellerPartyID') IS NULL
    ALTER TABLE dbo.CommerceCheckoutSubmissions ADD OperationalSellerPartyID int NULL
        CONSTRAINT FK_CommerceCheckoutSubmissions_OperationalSeller REFERENCES dbo.CrmParties(PartyID);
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
    JOIN dbo.CrmPartyBrands pb ON pb.PartyID=seller.PartyID AND pb.IsActive=1 AND pb.CommercialRelationship=seller.CommercialRole
    JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0
      AND (seller.CommercialRole='SALES_AGENT' OR (seller.CommercialRole='SUPPLIER' AND pb.DirectSalesEnabled=1))
      AND EXISTS (
          SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr
          JOIN dbo.CrmContactRoles role ON role.ContactRoleID=rr.RoleID AND role.IsActive=1
          WHERE rr.RelationID=rel.RelationID AND role.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
      AND (access.AllBrands=1 OR EXISTS (
          SELECT 1 FROM dbo.CrmCommercialOperatorBrands allowed
          WHERE allowed.RelationID=rel.RelationID AND allowed.PartyBrandID=pb.PartyBrandID))
);
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCommercialCustomerInArea(@CustomerPartyID int,@PartyBrandID int)
RETURNS TABLE
AS RETURN
(
    SELECT primaryAddress.AddressID
    FROM (
        SELECT TOP (1) a.AddressID,a.ProvinceID,a.CountyID
        FROM dbo.CrmAddresses a
        WHERE a.PartyID=@CustomerPartyID AND a.IsActive=1 ORDER BY a.AddressID
    ) primaryAddress
    JOIN dbo.CrmCounties county ON county.CountyID=primaryAddress.CountyID
        AND county.ProvinceID=primaryAddress.ProvinceID AND county.IsActive=1
    JOIN dbo.CrmProvinces province ON province.ProvinceID=primaryAddress.ProvinceID AND province.IsActive=1
    WHERE EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandSalesAreas area
        WHERE area.PartyBrandID=@PartyBrandID AND area.ProvinceID=primaryAddress.ProvinceID
          AND (area.CountyID IS NULL OR area.CountyID=primaryAddress.CountyID))
);
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCommercialSalesProducts(@Actor int)
RETURNS TABLE
AS RETURN
(
    SELECT p.ProductID,p.SupplierPartyID,scope.BrandID,scope.BrandName,scope.SellerPartyID
    FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
    JOIN dbo.CrmPartyBrands supply ON supply.BrandID=scope.BrandID AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'
    JOIN dbo.CrmParties supplier ON supplier.PartyID=supply.PartyID AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL
    JOIN dbo.CommerceProducts p ON p.PartyBrandID=supply.PartyBrandID AND p.SupplierPartyID=supplier.PartyID AND p.IsActive=1
);
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCommercialSalesCustomers(@Actor int,@BrandID int,@CustomerPartyID int)
RETURNS TABLE
AS RETURN
(
    SELECT DISTINCT p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) AS DisplayName,
           scope.BrandID,scope.SellerPartyID
    FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
    JOIN dbo.Users u ON u.UserID=@Actor
    JOIN dbo.CrmOrderCustomerRules r ON r.CrmPersonID=u.CrmPersonID AND r.ScopeSupplierPartyID=scope.SellerPartyID
        AND (r.BrandID=scope.BrandID OR r.BrandID IS NULL) AND r.IsActive=1 AND r.DeletedAt IS NULL
    JOIN dbo.CrmParties p ON p.PartyID<>scope.SellerPartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
    CROSS APPLY dbo.fn_CrmCommercialCustomerInArea(p.PartyID,scope.PartyBrandID) area
    WHERE (@BrandID IS NULL OR scope.BrandID=@BrandID) AND (@CustomerPartyID IS NULL OR p.PartyID=@CustomerPartyID)
      AND (
        r.AccessMode='ALL'
        OR (r.AccessMode='SELECTED' AND EXISTS (SELECT 1 FROM dbo.CrmOrderCustomerRuleParties x
             WHERE x.RuleID=r.RuleID AND x.PartyID=p.PartyID AND x.IsActive=1 AND x.DeletedAt IS NULL))
        OR (r.AccessMode='CLASSIFIED'
          AND (NOT EXISTS (SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes t WHERE t.RuleID=r.RuleID)
             OR EXISTS (SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes t
                        JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=t.PartyTypeID
                        JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID AND ct.IsActive=1
                        WHERE t.RuleID=r.RuleID AND t.IsActive=1 AND t.DeletedAt IS NULL AND c.PartyID=p.PartyID AND c.IsActive=1))
          AND (NOT EXISTS (SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities a WHERE a.RuleID=r.RuleID)
             OR EXISTS (SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities a
                        JOIN dbo.CrmPartyClassifications c ON c.ActivityID=a.ActivityID
                        JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID AND ca.IsActive=1
                        JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=ca.PartyTypeID AND ct.IsActive=1
                        WHERE a.RuleID=r.RuleID AND a.IsActive=1 AND a.DeletedAt IS NULL AND c.PartyID=p.PartyID AND c.IsActive=1)))
      )
);
GO

CREATE OR ALTER FUNCTION dbo.fn_CommerceMarketerBrands(@Actor int)
 RETURNS TABLE AS RETURN
 (
  SELECT scope.PartyBrandID,scope.BrandID,scope.SellerPartyID AS SupplierPartyID,scope.BrandName
  FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=scope.PartyBrandID AND pb.CommercialRelationship='SUPPLIER'
 );
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialOperatorAccess
    @Actor int,
    @RelationID int,
    @Active bit,
    @AllBrands bit = 1,
    @RoleIDs nvarchar(max) = N'[]',
    @PartyBrandIDs nvarchar(max) = N'[]',
    @ExpectedVersion varchar(18) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@Actor, N'CRM_MANAGE_PARTIES'))
        THROW 51300, N'مجوز مدیریت طرف‌حساب لازم است.', 1;
    IF @Active IS NULL OR @AllBrands IS NULL
        THROW 51301, N'وضعیت دسترسی نامعتبر است.', 1;

    DECLARE @RequestedVersion binary(8) = TRY_CONVERT(binary(8), @ExpectedVersion, 1);
    IF @ExpectedVersion IS NOT NULL AND (@RequestedVersion IS NULL OR DATALENGTH(@ExpectedVersion)<>18)
        THROW 51302, N'نسخه دسترسی نامعتبر است.', 1;
    IF ISNULL(ISJSON(@RoleIDs),0)<>1 OR LEFT(LTRIM(@RoleIDs),1)<>N'['
       OR ISNULL(ISJSON(@PartyBrandIDs),0)<>1 OR LEFT(LTRIM(@PartyBrandIDs),1)<>N'['
        THROW 51301, N'فهرست نقش یا برند نامعتبر است.', 1;

    DECLARE @Roles table (ID int NOT NULL PRIMARY KEY);
    DECLARE @Brands table (ID int NOT NULL PRIMARY KEY);
    IF EXISTS (SELECT 1 FROM OPENJSON(@RoleIDs) WHERE type<>2 OR TRY_CONVERT(int,value) IS NULL OR TRY_CONVERT(int,value)<=0)
        OR EXISTS (SELECT 1 FROM OPENJSON(@PartyBrandIDs) WHERE type<>2 OR TRY_CONVERT(int,value) IS NULL OR TRY_CONVERT(int,value)<=0)
        THROW 51301, N'شناسه نقش یا برند نامعتبر است.', 1;
    INSERT @Roles SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@RoleIDs);
    INSERT @Brands SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@PartyBrandIDs);

    DECLARE @OwnTransaction bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    DECLARE @Person int,@Party int,@PartyRole varchar(11),@Version binary(8),@Lock int,@Resource nvarchar(255);
    BEGIN TRY
        IF @OwnTransaction=1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION VisitorOperatorAccess;

        SELECT @Person=PersonID FROM dbo.CrmPartyPersonRelations WHERE RelationID=@RelationID;
        IF @Person IS NULL THROW 51301, N'ارتباط فرد و طرف‌حساب یافت نشد.', 1;
        SET @Resource=CONCAT(N'Raga360:visitor-operator:',@Person);
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
        IF @Lock<0 THROW 51302, N'دسترسی این فرد هم‌زمان در حال ویرایش است.', 1;

        SELECT @Party=PartyID FROM dbo.CrmPartyPersonRelations WITH(UPDLOCK,HOLDLOCK)
        WHERE RelationID=@RelationID AND PersonID=@Person AND (@Active=0 OR IsActive=1);
        IF @Party IS NULL THROW 51301, N'ارتباط فعال فرد و طرف‌حساب یافت نشد.', 1;

        SELECT @Version=AccessVersion FROM dbo.CrmCommercialOperatorAccess WITH(UPDLOCK,HOLDLOCK)
        WHERE RelationID=@RelationID;
        IF (@Version IS NULL AND @RequestedVersion IS NOT NULL)
           OR (@Version IS NOT NULL AND (@RequestedVersion IS NULL OR @RequestedVersion<>@Version))
            THROW 51302, N'دسترسی تغییر کرده است. اطلاعات را تازه‌سازی کنید.', 1;

        IF @Active=1
        BEGIN
            SELECT @PartyRole=CommercialRole FROM dbo.CrmParties WITH(HOLDLOCK)
            WHERE PartyID=@Party AND IsActive=1 AND CooperationEndedAt IS NULL;
            IF @PartyRole IS NULL OR NOT EXISTS (
                SELECT 1 FROM dbo.CrmPersons WITH(HOLDLOCK)
                WHERE PersonID=@Person AND IsActive=1 AND CooperationEndedAt IS NULL)
                THROW 51301, N'فرد و طرف‌حساب تجاری باید فعال باشند.', 1;

            IF EXISTS (
                SELECT 1 FROM dbo.CrmCommercialOperatorAccess WITH(UPDLOCK,HOLDLOCK)
                WHERE PersonID=@Person AND IsActive=1 AND RelationID<>@RelationID)
                THROW 51303, N'ابتدا دسترسی عملیاتی این فرد را در طرف‌حساب قبلی غیرفعال کنید.', 1;

            IF NOT EXISTS (SELECT 1 FROM @Roles) OR EXISTS (
                SELECT 1 FROM @Roles x LEFT JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=x.ID AND r.IsActive=1
                WHERE r.Code IS NULL OR NOT (
                    (@PartyRole IN ('SUPPLIER','SALES_AGENT') AND r.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
                    OR (@PartyRole IN ('SALES_AGENT','CUSTOMER') AND r.Code=N'PURCHASE_OPERATOR')))
                THROW 51304, N'نقش عملیاتی با نقش تجاری طرف‌حساب سازگار نیست.', 1;

            IF (@AllBrands=1 AND EXISTS(SELECT 1 FROM @Brands))
               OR (@AllBrands=0 AND NOT EXISTS(SELECT 1 FROM @Brands))
               OR EXISTS (
                    SELECT 1 FROM @Brands x
                    LEFT JOIN dbo.CrmPartyBrands pb WITH(HOLDLOCK) ON pb.PartyBrandID=x.ID
                       AND pb.PartyID=@Party AND pb.IsActive=1 AND pb.CommercialRelationship=@PartyRole
                    LEFT JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID AND b.IsActive=1
                    WHERE b.BrandID IS NULL)
                THROW 51305, N'برند انتخاب‌شده به ارتباط تجاری معتبر همین طرف‌حساب تعلق ندارد.', 1;

            IF @Version IS NULL
                INSERT dbo.CrmCommercialOperatorAccess(RelationID,PersonID,IsActive,AllBrands,CreatedBy,CreatedAt,UpdatedBy,UpdatedAt)
                VALUES(@RelationID,@Person,1,@AllBrands,@Actor,SYSDATETIME(),@Actor,SYSDATETIME());
            ELSE
                UPDATE dbo.CrmCommercialOperatorAccess SET IsActive=1,AllBrands=@AllBrands,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME()
                WHERE RelationID=@RelationID;

            DELETE rr FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID
            WHERE rr.RelationID=@RelationID AND r.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
              AND NOT EXISTS (SELECT 1 FROM @Roles x WHERE x.ID=rr.RoleID);
            INSERT dbo.CrmPartyPersonRelationRoles(RelationID,RoleID,UserID_InsertFirst)
            SELECT @RelationID,x.ID,@Actor FROM @Roles x
            WHERE NOT EXISTS (SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(UPDLOCK,HOLDLOCK)
                WHERE rr.RelationID=@RelationID AND rr.RoleID=x.ID);

            DELETE FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID;
            INSERT dbo.CrmCommercialOperatorBrands(RelationID,PartyBrandID) SELECT @RelationID,ID FROM @Brands;
        END
        ELSE IF @Version IS NOT NULL
            UPDATE dbo.CrmCommercialOperatorAccess SET IsActive=0,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE RelationID=@RelationID;

        SELECT @Version=AccessVersion FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=@RelationID;
        IF @OwnTransaction=1 COMMIT TRANSACTION;
        SELECT @RelationID AS RelationID,CONVERT(varchar(18),@Version,1) AS AccessVersion;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        ELSE IF @OwnTransaction=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorOperatorAccess;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialOperatorAccess @Actor int,@RelationID int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@Actor, N'CRM_MANAGE_PARTIES'))
        THROW 51300, N'مجوز مدیریت طرف‌حساب لازم است.', 1;

    SELECT rel.RelationID,p.CommercialRole,ISNULL(cfg.IsActive,0) AS IsActive,ISNULL(cfg.AllBrands,1) AS AllBrands,
           CONVERT(varchar(18),CONVERT(binary(8),cfg.AccessVersion),1) AS AccessVersion,
           CONVERT(bit,CASE WHEN EXISTS (SELECT 1 FROM dbo.CrmCommercialOperatorAccess other
              WHERE other.PersonID=rel.PersonID AND other.RelationID<>rel.RelationID AND other.IsActive=1)
                THEN 1 ELSE 0 END) AS ActiveElsewhere
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    LEFT JOIN dbo.CrmCommercialOperatorAccess cfg ON cfg.RelationID=rel.RelationID
    WHERE rel.RelationID=@RelationID;

    SELECT r.ContactRoleID,r.DisplayName,
           CONVERT(bit,CASE WHEN rr.RelationRoleID IS NULL THEN 0 ELSE 1 END) AS Selected
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmContactRoles r ON r.IsActive=1 AND (
        (p.CommercialRole IN ('SUPPLIER','SALES_AGENT') AND r.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
        OR (p.CommercialRole IN ('SALES_AGENT','CUSTOMER') AND r.Code=N'PURCHASE_OPERATOR'))
    LEFT JOIN dbo.CrmPartyPersonRelationRoles rr ON rr.RelationID=rel.RelationID AND rr.RoleID=r.ContactRoleID
    WHERE rel.RelationID=@RelationID ORDER BY r.SortOrder,r.ContactRoleID;

    SELECT pb.PartyBrandID,b.Name AS BrandName,
           CONVERT(bit,CASE WHEN selected.PartyBrandID IS NULL THEN 0 ELSE 1 END) AS Selected
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmPartyBrands pb ON pb.PartyID=p.PartyID AND pb.IsActive=1 AND pb.CommercialRelationship=p.CommercialRole
    JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    LEFT JOIN dbo.CrmCommercialOperatorBrands selected ON selected.RelationID=rel.RelationID AND selected.PartyBrandID=pb.PartyBrandID
    WHERE rel.RelationID=@RelationID ORDER BY b.Name,pb.PartyBrandID;
END;
GO

CREATE OR ALTER TRIGGER dbo.tr_CrmContactRoles_ProtectVisitorRoles ON dbo.CrmContactRoles
AFTER UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1 FROM deleted d LEFT JOIN inserted i ON i.ContactRoleID=d.ContactRoleID
        WHERE d.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
          AND (i.ContactRoleID IS NULL OR i.Code<>d.Code OR i.DisplayName<>d.DisplayName OR i.IsActive<>d.IsActive))
        THROW 51306, N'نقش عملیاتی سیستمی قابل تغییر یا حذف نیست.', 1;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetOrderCustomerRules @Actor int,@PersonID int,@PartyID int
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    SELECT r.RuleID,r.BrandID,COALESCE(b.Name,N'همه برندها') BrandName,r.AccessMode,r.IsActive,CONVERT(bit,CASE WHEN r.ScopeSupplierPartyID IS NULL THEN 1 ELSE 0 END) AS RequiresSeller,
        (SELECT t.PartyTypeID,t.IsActive,ct.DisplayName FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID WHERE t.RuleID=r.RuleID AND t.DeletedAt IS NULL FOR JSON PATH) Types,
        (SELECT a.ActivityID,a.IsActive,ca.DisplayName FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID WHERE a.RuleID=r.RuleID AND a.DeletedAt IS NULL FOR JSON PATH) Activities,
        (SELECT x.PartyID,x.IsActive,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmOrderCustomerRuleParties x JOIN dbo.CrmParties p ON p.PartyID=x.PartyID WHERE x.RuleID=r.RuleID AND x.DeletedAt IS NULL AND x.PartyID<>@PartyID FOR JSON PATH) Customers
    FROM dbo.CrmOrderCustomerRules r LEFT JOIN dbo.CrmBrands b ON b.BrandID=r.BrandID
    WHERE r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1))) ORDER BY b.Name,r.AccessMode;
    SELECT b.BrandID,b.Name FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1 ORDER BY b.Name;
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
    SET XACT_ABORT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    BEGIN TRAN;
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
                  AND pb.CommercialRelationship=seller.CommercialRole
              JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
              WHERE rel.PersonID=@PersonID AND rel.PartyID=@PartyID AND rel.IsActive=1);
        IF @@ROWCOUNT<>1 THROW 51241,'Legacy rule requires a valid operational seller for this brand.',1;
        COMMIT;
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
        IF @Mode IS NULL OR @Mode NOT IN ('SELECTED','CLASSIFIED','ALL')
          OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.BrandID=@BrandID AND b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1))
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
    COMMIT;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetAuthorizedOrderCustomers
    @Actor int,@BrandID int,@PartyID int=NULL,@Search nvarchar(150)=NULL,
    @RequireSupplierScope bit=0,@SupplierID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT TOP (50) eligible.PartyID,eligible.DisplayName
    FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@BrandID,@PartyID) eligible
    JOIN dbo.CrmParties p ON p.PartyID=eligible.PartyID
    WHERE (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
        AND (@SupplierID IS NULL OR EXISTS (SELECT 1 FROM dbo.CrmPartyBrands supply
            WHERE supply.BrandID=eligible.BrandID AND supply.PartyID=@SupplierID
                AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'))
    ORDER BY eligible.DisplayName,eligible.PartyID;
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

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceMarketerCheckoutOptions
 @Actor int,@BrandID int=NULL,@CustomerSearch nvarchar(150)=NULL,@ProductSearch nvarchar(150)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Scope table(PartyBrandID int PRIMARY KEY,BrandID int,SupplierPartyID int,BrandName nvarchar(200));
 INSERT @Scope SELECT PartyBrandID,BrandID,SellerPartyID,BrandName FROM dbo.fn_CrmCommercialSalesBrands(@Actor);
 IF @BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM @Scope WHERE BrandID=@BrandID)
  THROW 51335,'A brand is outside the order entry scope.',1;

 SELECT DISTINCT BrandID,BrandName FROM @Scope ORDER BY BrandName,BrandID;
 EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@BrandID,@Search=@CustomerSearch,@RequireSupplierScope=1;

 DECLARE @Products table(ProductID int PRIMARY KEY,ProductCode nvarchar(100),Name nvarchar(250),BrandName nvarchar(200));
 INSERT @Products SELECT TOP(50) p.ProductID,p.ProductCode,p.Name,s.BrandName
 FROM dbo.CommerceProducts p JOIN dbo.fn_CrmCommercialSalesProducts(@Actor) s ON s.ProductID=p.ProductID
 WHERE p.IsActive=1 AND (@BrandID IS NULL OR s.BrandID=@BrandID)
 AND (@ProductSearch IS NULL OR CHARINDEX(@ProductSearch,p.Name)>0 OR CHARINDEX(@ProductSearch,p.ProductCode)>0)
 AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l
            JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
            WHERE l.ProductID=p.ProductID AND l.CanOrder=1)
 ORDER BY p.Name,p.ProductID;
 SELECT ProductID,ProductCode,Name,BrandName FROM @Products ORDER BY Name,ProductID;
 SELECT l.ProductID,u.PackagingTypeID,u.Name
 FROM @Products p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 ORDER BY l.ProductID,l.Position;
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
 IF @Channel='MARKETER'
 BEGIN
  SELECT @AccessRelation=a.RelationID FROM dbo.Users u
  JOIN dbo.CrmCommercialOperatorAccess a WITH(UPDLOCK,HOLDLOCK) ON a.PersonID=u.CrmPersonID AND a.IsActive=1
  WHERE u.UserID=@Actor AND u.IsActive=1;
  SELECT @Seller=MIN(SellerPartyID) FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE RelationID=@AccessRelation;
  IF @Seller IS NULL THROW 51330,'An active commercial seller is required.',1;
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
     WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID)) ORDER BY o.OrderID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders @Actor int, @Mode varchar(8)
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
    WHERE @Active = 1 AND (
        (@Mode = 'CUSTOMER' AND (@OwnParty = s.CustomerPartyID OR (s.ActorUserID = @Actor AND (s.Channel<>'MARKETER' OR EXISTS(
           SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID)))))
        OR (@Mode = 'SUPPLIER' AND (@CanViewAll = 1 OR EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
           WHERE scope.SellerPartyID=COALESCE(s.OperationalSellerPartyID,o.SupplierPartyID) AND scope.BrandID=o.BrandID)))
    )
    ORDER BY o.OrderID DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetContactRoles
    @SearchText NVARCHAR(200) = NULL,
    @IsActive   BIT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ContactRoleID, Code, DisplayName, SortOrder, IsActive,
           Date_InsertFirst, UserID_InsertFirst, Date_LastUpdate, UserID_LastUpdate
    FROM dbo.CrmContactRoles r
    WHERE (@SearchText IS NULL OR @SearchText = N''
           OR r.DisplayName LIKE N'%' + @SearchText + N'%'
           OR r.Code LIKE N'%' + @SearchText + N'%')
      AND (@IsActive IS NULL OR r.IsActive = @IsActive)
    ORDER BY CASE WHEN r.SortOrder > 0 THEN r.SortOrder ELSE TRY_CONVERT(int,r.Code) END, TRY_CONVERT(int,r.Code), r.ContactRoleID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetPartyRoles
    @PartyID INT
AS
BEGIN
    SET NOCOUNT ON;
    -- ترتیب: SortOrder > 0 ⇒ همان SortOrder؛ SortOrder = 0 ⇒ کد (Code)؛ هم‌ارزها ⇒ کد، سپس شناسه
    SELECT pr.PartyRoleID, pr.PartyID, cr.ContactRoleID AS RoleID, cr.Code, cr.DisplayName, cr.SortOrder, cr.IsActive
    FROM dbo.CrmPartyRoles pr
    JOIN dbo.CrmContactRoles cr ON cr.ContactRoleID = pr.RoleID
    WHERE pr.PartyID = @PartyID
    ORDER BY CASE WHEN cr.SortOrder > 0 THEN cr.SortOrder ELSE TRY_CONVERT(int,cr.Code) END, TRY_CONVERT(int,cr.Code), cr.ContactRoleID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetPartyRelations
    @PartyID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.RelationID, r.PartyID, r.PersonID, r.PositionID, r.IsPrimaryContact, r.IsActive,
           r.Date_InsertFirst, r.UserID_InsertFirst, r.Date_LastUpdate, r.UserID_LastUpdate,
           per.FirstName AS PersonFirstName, per.LastName AS PersonLastName,
           LTRIM(per.FirstName + N' ' + per.LastName) AS PersonName,
           (
               SELECT STRING_AGG(pos.DisplayName, N'، ') WITHIN GROUP (ORDER BY CASE WHEN pos.SortOrder > 0 THEN pos.SortOrder ELSE CAST(pos.Code AS INT) END, CAST(pos.Code AS INT), pos.PositionID)
               FROM dbo.CrmPartyPersonRelationPositions rp
               JOIN dbo.CrmPositions pos ON pos.PositionID = rp.PositionID
               WHERE rp.RelationID = r.RelationID
           ) AS PositionName,
           (
               SELECT STRING_AGG(cr.DisplayName, N'، ') WITHIN GROUP (ORDER BY CASE WHEN cr.SortOrder > 0 THEN cr.SortOrder ELSE TRY_CONVERT(int,cr.Code) END, TRY_CONVERT(int,cr.Code), cr.ContactRoleID)
               FROM dbo.CrmPartyPersonRelationRoles rr
               JOIN dbo.CrmContactRoles cr ON cr.ContactRoleID = rr.RoleID
               WHERE rr.RelationID = r.RelationID
           ) AS RoleNames,
           ph.ContactValue AS PrimaryPhone, ph.Extension AS PrimaryPhoneExtension, ph.TypeName AS PrimaryPhoneType
    FROM dbo.CrmPartyPersonRelations r
    JOIN dbo.CrmPersons per ON per.PersonID = r.PersonID
    -- شمارهٔ تماسِ اصلیِ مخاطب: موبایل/تلفنِ فعالِ خودِ شخص یا تماس‌هایِ همین طرف‌حساب که به او مرتبط شده‌اند؛
    -- اولویت با «تماسِ اصلی»، بعد شمارهٔ خودِ شخص، بعد موبایل.
    OUTER APPLY (
        SELECT TOP 1 c.ContactValue, c.Extension, LTRIM(RTRIM(t.DisplayName)) AS TypeName
        FROM dbo.CrmContacts c
        JOIN dbo.CrmContactTypes t ON t.ContactTypeID = c.ContactTypeID AND LTRIM(RTRIM(t.DisplayName)) IN (N'موبایل', N'تلفن')
        WHERE c.IsActive = 1
          AND (c.PersonID = r.PersonID OR (c.PartyID = r.PartyID AND c.RelatedPersonID = r.PersonID))
        ORDER BY c.IsPrimary DESC, CASE WHEN c.PersonID = r.PersonID THEN 0 ELSE 1 END,
                 CASE WHEN LTRIM(RTRIM(t.DisplayName)) = N'موبایل' THEN 0 ELSE 1 END, c.ContactID
    ) ph
    WHERE r.PartyID = @PartyID
    ORDER BY r.IsPrimaryContact DESC, r.RelationID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetPersonRelations
    @PersonID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.RelationID, r.PartyID, r.PersonID, r.PositionID, r.IsPrimaryContact, r.IsActive,
           r.Date_InsertFirst, r.UserID_InsertFirst, r.Date_LastUpdate, r.UserID_LastUpdate,
           p.PartyNature, ISNULL(p.OfficialName, N'') AS PartyDisplayName,
           (
               SELECT STRING_AGG(pos.DisplayName, N'، ') WITHIN GROUP (ORDER BY CASE WHEN pos.SortOrder > 0 THEN pos.SortOrder ELSE CAST(pos.Code AS INT) END, CAST(pos.Code AS INT), pos.PositionID)
               FROM dbo.CrmPartyPersonRelationPositions rp
               JOIN dbo.CrmPositions pos ON pos.PositionID = rp.PositionID
               WHERE rp.RelationID = r.RelationID
           ) AS PositionName,
           (
               SELECT STRING_AGG(cr.DisplayName, N'، ') WITHIN GROUP (ORDER BY CASE WHEN cr.SortOrder > 0 THEN cr.SortOrder ELSE TRY_CONVERT(int,cr.Code) END, TRY_CONVERT(int,cr.Code), cr.ContactRoleID)
               FROM dbo.CrmPartyPersonRelationRoles rr
               JOIN dbo.CrmContactRoles cr ON cr.ContactRoleID = rr.RoleID
               WHERE rr.RelationID = r.RelationID
           ) AS RoleNames
    FROM dbo.CrmPartyPersonRelations r
    JOIN dbo.CrmParties p ON p.PartyID = r.PartyID
    WHERE r.PersonID = @PersonID
    ORDER BY r.IsPrimaryContact DESC, r.RelationID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveContactRole
    @ContactRoleID INT           = NULL,
    @DisplayName   NVARCHAR(200),
    @SortOrder     INT           = 0,
    @UserID        INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @ContactRoleID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveContactRole';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode6 INT;
            SELECT @NextCode6 = ISNULL(MAX(TRY_CONVERT(int,Code)), 100) + 1 FROM dbo.CrmContactRoles WHERE ISNUMERIC(Code) = 1;
            IF @NextCode6 < 101 SET @NextCode6 = 101;

            INSERT INTO dbo.CrmContactRoles (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode6 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'نقش ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ContactRoleID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmContactRoles WHERE ContactRoleID = @ContactRoleID)
        BEGIN SELECT 0 AS Success, N'نقش یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmContactRoles
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE ContactRoleID = @ContactRoleID;

        SELECT 1 AS Success, N'نقش ویرایش شد.' AS Message, @ContactRoleID AS ContactRoleID;
    END
END
GO
