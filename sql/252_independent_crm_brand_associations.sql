-- Patch 252: independent CRM brand associations. Requires patch 251.
-- No data conversion. Retain existing CRM_ONLY records; all new links require CUSTOMER or an explicit operational relationship.
ALTER TABLE dbo.CrmPartyBrands DROP CONSTRAINT CK_CrmPartyBrands_CommercialRelationship;
ALTER TABLE dbo.CrmPartyBrands WITH CHECK ADD CONSTRAINT CK_CrmPartyBrands_CommercialRelationship
 CHECK (CommercialRelationship IN ('SUPPLIER','SALES_AGENT','CUSTOMER','CRM_ONLY') AND LEN(CommercialRelationship)=DATALENGTH(CommercialRelationship));
GO
CREATE OR ALTER TRIGGER dbo.tr_CrmPartyBrands_RequireCommercialRelationship
ON dbo.CrmPartyBrands
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted i JOIN dbo.CrmParties p WITH(HOLDLOCK) ON p.PartyID=i.PartyID WHERE p.CommercialRole IS NULL)
        THROW 51024,N'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.',1;
    IF EXISTS (SELECT 1 FROM inserted i JOIN dbo.CrmParties p ON p.PartyID=i.PartyID
        WHERE i.CommercialRelationship NOT IN ('CRM_ONLY') AND NOT ((ISNULL(p.CommercialRole,'') IN ('SUPPLIER','SALES_AGENT') AND i.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')) OR (ISNULL(p.CommercialRole,'')='CUSTOMER' AND i.CommercialRelationship='CUSTOMER')))
        THROW 51024,N'نوع ارتباط با نقش تجاری طرف‌حساب سازگار نیست.',1;
    IF EXISTS (SELECT 1 FROM inserted i LEFT JOIN deleted d ON d.PartyBrandID=i.PartyBrandID
        WHERE i.CommercialRelationship='CRM_ONLY' AND (i.DirectSalesEnabled=1 OR d.PartyBrandID IS NULL OR ISNULL(d.CommercialRelationship,'')<>'CRM_ONLY'
          OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.PartyBrandID=i.PartyBrandID)
          OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=i.PartyBrandID)))
        THROW 51024,N'ارتباط عملیاتی را نمی‌توان به ارتباط تحلیلی تبدیل کرد.',1;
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
                    AND pb.CommercialRelationship IS NOT NULL AND pb.CommercialRelationship<>'CRM_ONLY' AND (@CommercialRole IS NULL OR NOT ((@CommercialRole IN ('SUPPLIER','SALES_AGENT') AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')) OR (@CommercialRole='CUSTOMER' AND pb.CommercialRelationship='CUSTOMER'))))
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
      WHERE pb.CommercialRelationship IS NOT NULL AND pb.CommercialRelationship<>'CRM_ONLY' AND NOT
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialBrands @PartyID int,@Actor int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
    SELECT pb.PartyBrandID, pb.BrandID, b.Name AS BrandName, pb.IsActive,
           pb.CommercialRelationship, pb.DirectSalesEnabled,
           CONVERT(bit,CASE WHEN pb.CommercialRelationship IS NULL AND (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))) THEN 1 ELSE 0 END) AS NeedsCommercialResolution,
           CONVERT(bit,CASE WHEN (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))) THEN 1 ELSE 0 END) AS IsMarketAssociation,
           CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1) AS CommercialVersion,
           (SELECT a.ProvinceID AS provinceId,a.CountyID AS countyId
            FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=pb.PartyBrandID
            ORDER BY a.ProvinceID,a.CountyID FOR JSON PATH, INCLUDE_NULL_VALUES) AS SalesAreas,
           (SELECT STRING_AGG(CONVERT(nvarchar(max),p.DisplayName+N' ـ '+COALESCE(c.DisplayName,N'تمام شهرستان‌ها')),N'، ')
            WITHIN GROUP (ORDER BY p.DisplayName,c.DisplayName)
            FROM dbo.CrmPartyBrandSalesAreas a
            JOIN dbo.CrmProvinces p ON p.ProvinceID=a.ProvinceID
            LEFT JOIN dbo.CrmCounties c ON c.CountyID=a.CountyID AND c.ProvinceID=a.ProvinceID
            WHERE a.PartyBrandID=pb.PartyBrandID) AS SalesAreaSummary
    FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@PartyID ORDER BY b.Name,pb.PartyBrandID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCustomerMarketAssociations @PartyID int,@Actor int
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
  OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW'))
  THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID) RETURN;
 SELECT COALESCE((SELECT BrandID AS id FROM dbo.CrmPartyBrands pb WHERE PartyID=@PartyID AND IsActive=1 AND (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))) ORDER BY BrandID FOR JSON PATH),N'[]') AS Brands,
        COALESCE((SELECT ProductCategoryID AS id FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID ORDER BY ProductCategoryID FOR JSON PATH),N'[]') AS Categories;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCustomerMarketAssociations
 @PartyID int,@Actor int,@Brands nvarchar(max),@Categories nvarchar(max),@ExpectedBrands nvarchar(max),@ExpectedCategories nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 IF ISNULL(ISJSON(@Brands,ARRAY),0)<>1 OR ISNULL(ISJSON(@Categories,ARRAY),0)<>1
 OR ISNULL(ISJSON(@ExpectedBrands,ARRAY),0)<>1 OR ISNULL(ISJSON(@ExpectedCategories,ARRAY),0)<>1
 OR EXISTS(SELECT 1 FROM OPENJSON(@Brands) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@Categories) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@ExpectedBrands) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@ExpectedCategories) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
  THROW 51024,N'فهرست برند یا دسته‌بندی نامعتبر است.',1;
 DECLARE @B table(ID int PRIMARY KEY); DECLARE @C table(ID int PRIMARY KEY); DECLARE @EB table(ID int PRIMARY KEY); DECLARE @EC table(ID int PRIMARY KEY);
 INSERT @B SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@Brands);
 INSERT @C SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@Categories);
 INSERT @EB SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@ExpectedBrands);
 INSERT @EC SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@ExpectedCategories);
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255)=N'CrmPartyBrandCategory:'+CONVERT(nvarchar(20),@PartyID);
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION CustomerMarket;
  EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
  OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
  THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND IsActive=1 AND CommercialRole='CUSTOMER')
   THROW 51024,N'طرف‌حساب فعال یافت نشد.',1;
  IF EXISTS(SELECT BrandID FROM dbo.CrmPartyBrands pb WHERE PartyID=@PartyID AND IsActive=1 AND (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))) EXCEPT SELECT ID FROM @EB)
  OR EXISTS(SELECT ID FROM @EB EXCEPT SELECT BrandID FROM dbo.CrmPartyBrands pb WHERE PartyID=@PartyID AND IsActive=1 AND (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))))
  OR EXISTS(SELECT ProductCategoryID FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID EXCEPT SELECT ID FROM @EC)
  OR EXISTS(SELECT ID FROM @EC EXCEPT SELECT ProductCategoryID FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID)
   THROW 51026,N'اطلاعات هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.',1;
  IF EXISTS(SELECT 1 FROM @B x WHERE NOT EXISTS(SELECT 1 FROM @EB WHERE ID=x.ID) AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=x.ID AND IsActive=1))
  OR EXISTS(SELECT 1 FROM @C x WHERE NOT EXISTS(SELECT 1 FROM @EC WHERE ID=x.ID) AND NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID=x.ID AND IsActive=1))
   THROW 51024,N'برند یا دسته‌بندی انتخاب‌شده فعال نیست.',1;
  -- Market writes only touch analytical links. Typed operational links remain intact.
  IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WITH(UPDLOCK,HOLDLOCK) JOIN @B b ON b.ID=pb.BrandID WHERE pb.PartyID=@PartyID AND NOT (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))))
   THROW 51028,N'برند دارای ارتباط عملیاتی است؛ اطلاعات تحلیلی آن را در گرید ثبت کنید.',1;
  UPDATE pbc SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  FROM dbo.CrmPartyBrandCategories pbc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pbc.PartyBrandID
  WHERE pb.PartyID=@PartyID AND pbc.IsActive=1 AND (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))) AND pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID);
  UPDATE pb SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.IsActive=1 AND (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID))))) AND NOT EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID);
  DECLARE @NewLinks table(PartyBrandID int PRIMARY KEY);
  UPDATE pb SET IsActive=1,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  OUTPUT inserted.PartyBrandID INTO @NewLinks
  FROM dbo.CrmPartyBrands pb JOIN @B b ON b.ID=pb.BrandID WHERE pb.PartyID=@PartyID AND pb.IsActive=0 AND (ISNULL(pb.CommercialRelationship,'') IN ('CRM_ONLY','CUSTOMER') OR (pb.CommercialRelationship IS NULL AND NOT (EXISTS(SELECT 1 FROM dbo.CommerceProducts x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorBrands x WHERE x.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders x WHERE (x.SupplierPartyID=pb.PartyID AND x.BrandID=pb.BrandID) OR EXISTS(SELECT 1 FROM OPENJSON(x.PricingSnapshot,'$.segments') WITH(BrandID int '$.group.BrandID',SupplierID int '$.group.SupplierPartyID') seg WHERE seg.BrandID=pb.BrandID AND seg.SupplierID=pb.PartyID)))));
  INSERT dbo.CrmPartyBrands(PartyID,BrandID,IsActive,CommercialRelationship,DirectSalesEnabled,Date_InsertFirst,UserID_InsertFirst)
  OUTPUT inserted.PartyBrandID INTO @NewLinks
  SELECT @PartyID,b.ID,1,'CUSTOMER',0,SYSDATETIME(),@Actor FROM @B b
  WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=b.ID);
  -- The category-free analytical row keeps the classic brand map and market counts in sync.
  INSERT dbo.CrmPartyBrandCategories(PartyBrandID,ProductCategoryID,EntryDate,ExitDate,SharePercent,IsActive,Date_InsertFirst,UserID_InsertFirst)
  SELECT n.PartyBrandID,NULL,NULL,NULL,0,1,SYSDATETIME(),@Actor FROM @NewLinks n
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=n.PartyBrandID AND pb.CommercialRelationship IN ('CRM_ONLY','CUSTOMER')
  WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories d WHERE d.PartyBrandID=n.PartyBrandID AND d.IsActive=1);
  DELETE FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID AND NOT EXISTS(SELECT 1 FROM @C WHERE ID=ProductCategoryID);
  INSERT dbo.CrmPartyProductCategories(PartyID,ProductCategoryID,CreatedBy)
  SELECT @PartyID,c.ID,@Actor FROM @C c WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyProductCategories x WHERE x.PartyID=@PartyID AND x.ProductCategoryID=c.ID);
  IF @Own=1 COMMIT;
  SELECT 1 AS Success,N'اطلاعات تحلیلی ذخیره شد.' AS Message;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION CustomerMarket;
  THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SavePartyBrandCategory
    @PartyBrandCategoryID INT          = NULL,
    @PartyID              INT          = NULL,
    @BrandID              INT          = NULL,
    @ProductCategoryID    INT          = NULL,
    @EntryDate            DATE         = NULL,
    @ExitDate             DATE         = NULL,
    @SharePercent         DECIMAL(5,2) = 0,
    @UserID               INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;

    SET @SharePercent = ISNULL(@SharePercent, 0);
    IF @BrandID IS NULL
    BEGIN SELECT 0 AS Success, N'برند الزامی است.' AS Message; RETURN; END
    IF @EntryDate IS NOT NULL AND @ExitDate IS NOT NULL AND @ExitDate < @EntryDate
    BEGIN SELECT 0 AS Success, N'تاریخِ خروج نمی‌تواند قبل از تاریخِ ورود باشد.' AS Message; RETURN; END
    IF @SharePercent < 0 OR @SharePercent > 100
    BEGIN SELECT 0 AS Success, N'درصد باید بین ۰ تا ۱۰۰ باشد.' AS Message; RETURN; END

    DECLARE @IsActive BIT = 1, @CurBrandID INT, @CurCategoryID INT, @Exists BIT = 0;

    IF @PartyBrandCategoryID IS NOT NULL
    BEGIN
        SELECT @Exists = 1, @PartyID = pb.PartyID, @CurBrandID = pb.BrandID, @CurCategoryID = pbc.ProductCategoryID, @IsActive = pbc.IsActive
        FROM dbo.CrmPartyBrandCategories pbc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID = pbc.PartyBrandID
        WHERE pbc.PartyBrandCategoryID = @PartyBrandCategoryID;
        IF @Exists = 0
        BEGIN SELECT 0 AS Success, N'ردیف یافت نشد.' AS Message; RETURN; END
    END
    ELSE IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
    BEGIN SELECT 0 AS Success, N'طرف‌حسابِ مربوطه یافت نشد.' AS Message; RETURN; END

    -- مقدارِ تازه (ایجاد یا تغییر در ویرایش) باید فعال باشد؛ مقدارِ فعلیِ بدون تغییر حتی اگر غیرفعال شده باشد مجاز است
    IF (@PartyBrandCategoryID IS NULL OR @BrandID <> @CurBrandID)
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WHERE BrandID = @BrandID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'برندِ انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END
    IF @ProductCategoryID IS NOT NULL
       AND (@PartyBrandCategoryID IS NULL OR ISNULL(@CurCategoryID, 0) <> @ProductCategoryID)
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ProductCategoryID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'دسته‌بندیِ انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END

    DECLARE @Resource NVARCHAR(255) = N'CrmPartyBrandCategory:' + CAST(@PartyID AS NVARCHAR(20));
    DECLARE @Msg NVARCHAR(400), @Lock INT, @PartyBrandID INT, @NewID INT;

    BEGIN TRY
        BEGIN TRAN;

        EXEC @Lock = sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @Lock < 0
        BEGIN
            COMMIT TRAN; -- هیچ نوشتنی انجام نشده؛ فقط قفل آزاد می‌شود (ROLLBACK تراکنشِ بیرونیِ فراخوان را هم برمی‌گرداند)
            SELECT 0 AS Success, N'سامانه مشغول است؛ لطفاً دوباره تلاش کنید.' AS Message; RETURN;
        END

        DECLARE @Role varchar(11);
        SELECT @Role=CommercialRole FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
        IF @Role IS NULL
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.' AS Message; RETURN; END;

        SELECT @PartyBrandID = PartyBrandID FROM dbo.CrmPartyBrands WITH(UPDLOCK,HOLDLOCK) WHERE PartyID = @PartyID AND BrandID = @BrandID;

        IF EXISTS (SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@PartyBrandID AND CommercialRelationship='CUSTOMER' AND IsActive=0)
        BEGIN
            COMMIT TRAN;
            SELECT 0 AS Success,N'ابتدا ارتباط برند مشتری را فعال کنید.' AS Message; RETURN;
        END;
        IF @PartyBrandCategoryID IS NOT NULL
            SELECT @IsActive=IsActive FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID=@PartyBrandCategoryID;

        -- ردیفِ غیرفعال در قواعد شمرده نمی‌شود؛ قواعد هنگامِ فعال‌سازیِ دوباره بررسی می‌شوند
        IF @IsActive = 1
        BEGIN
            EXEC dbo.sp_Crm_CheckPartyBrandCategoryRules @PartyID, @PartyBrandID, @ProductCategoryID, @EntryDate, @ExitDate, @SharePercent, @PartyBrandCategoryID, @Msg OUTPUT;
            IF @Msg IS NOT NULL
            BEGIN
                COMMIT TRAN; -- هیچ نوشتنی انجام نشده؛ فقط قفل آزاد می‌شود
                SELECT 0 AS Success, @Msg AS Message; RETURN;
            END
        END

        -- ارتباطِ داخلیِ Party↔Brand: اگر نبود ساخته، اگر غیرفعال بود (برایِ ردیفِ فعال) فعال می‌شود؛ ارتباطِ قبلی هرگز حذف نمی‌شود
        IF @PartyBrandID IS NULL
        BEGIN
            IF @Role<>'CUSTOMER'
            BEGIN COMMIT TRAN; SELECT 0 AS Success,N'ابتدا ارتباط تجاری این برند را در تب برندها ثبت کنید.' AS Message; RETURN; END;
            INSERT dbo.CrmPartyBrands(PartyID,BrandID,IsActive,CommercialRelationship,DirectSalesEnabled,Date_InsertFirst,UserID_InsertFirst)
            VALUES(@PartyID,@BrandID,1,'CUSTOMER',0,SYSDATETIME(),@UserID);
            SET @PartyBrandID=CONVERT(int,SCOPE_IDENTITY());
        END
        ELSE IF @IsActive = 1
            UPDATE dbo.CrmPartyBrands SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0 AND CommercialRelationship='CRM_ONLY';

        IF @PartyBrandCategoryID IS NULL
        BEGIN
            INSERT INTO dbo.CrmPartyBrandCategories (PartyBrandID, ProductCategoryID, EntryDate, ExitDate, SharePercent, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@PartyBrandID, @ProductCategoryID, @EntryDate, @ExitDate, @SharePercent, 1, SYSDATETIME(), @UserID);
            SET @NewID = CAST(SCOPE_IDENTITY() AS INT);

            COMMIT TRAN;
            SELECT 1 AS Success, N'برند برایِ طرف‌حساب ثبت شد.' AS Message, @NewID AS PartyBrandCategoryID;
        END
        ELSE
        BEGIN
            UPDATE dbo.CrmPartyBrandCategories
            SET PartyBrandID = @PartyBrandID, ProductCategoryID = @ProductCategoryID,
                EntryDate = @EntryDate, ExitDate = @ExitDate, SharePercent = @SharePercent,
                Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
            WHERE PartyBrandCategoryID = @PartyBrandCategoryID;

            IF @CurBrandID<>@BrandID
                UPDATE pb SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@UserID
                FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=@CurBrandID AND pb.CommercialRelationship='CRM_ONLY'
                AND pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories d WHERE d.PartyBrandID=pb.PartyBrandID AND d.IsActive=1);

            COMMIT TRAN;
            SELECT 1 AS Success, N'ردیف ویرایش شد.' AS Message, @PartyBrandCategoryID AS PartyBrandCategoryID;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SELECT 0 AS Success, N'خطا در ذخیره: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_TogglePartyBrandCategoryActive
    @PartyBrandCategoryID INT,
    @UserID               INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
    DECLARE @Current BIT, @PartyID INT, @PartyBrandID INT, @CategoryID INT, @EntryDate DATE, @ExitDate DATE, @Percent DECIMAL(5,2),
            @BrandActive BIT, @CategoryActive BIT;

    SELECT @Current = pbc.IsActive, @PartyID = pb.PartyID, @PartyBrandID = pbc.PartyBrandID, @CategoryID = pbc.ProductCategoryID,
           @EntryDate = pbc.EntryDate, @ExitDate = pbc.ExitDate, @Percent = pbc.SharePercent,
           @BrandActive = b.IsActive, @CategoryActive = c.IsActive
    FROM dbo.CrmPartyBrandCategories pbc
    JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID = pbc.PartyBrandID
    JOIN dbo.CrmBrands b ON b.BrandID = pb.BrandID
    LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID = pbc.ProductCategoryID
    WHERE pbc.PartyBrandCategoryID = @PartyBrandCategoryID;

    IF @Current IS NULL
    BEGIN SELECT 0 AS Success, N'ردیف یافت نشد.' AS Message; RETURN; END
    IF @Current = 0 AND @BrandActive = 0
    BEGIN SELECT 0 AS Success, N'برند غیرفعال است؛ ابتدا برند را فعال کنید.' AS Message; RETURN; END
    IF @Current = 0 AND @CategoryID IS NOT NULL AND @CategoryActive = 0
    BEGIN SELECT 0 AS Success, N'دسته‌بندی غیرفعال است؛ ابتدا دسته‌بندی را فعال کنید.' AS Message; RETURN; END

    DECLARE @Resource NVARCHAR(255) = N'CrmPartyBrandCategory:' + CAST(@PartyID AS NVARCHAR(20));
    DECLARE @Msg NVARCHAR(400), @Lock INT;

    BEGIN TRY
        BEGIN TRAN;

        EXEC @Lock = sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @Lock < 0
        BEGIN
            COMMIT TRAN;
            SELECT 0 AS Success, N'سامانه مشغول است؛ لطفاً دوباره تلاش کنید.' AS Message; RETURN;
        END

        IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole IS NOT NULL)
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.' AS Message; RETURN; END;
        SET @Current=NULL;
        SELECT @Current=pbc.IsActive,@PartyBrandID=pb.PartyBrandID,@CategoryID=pbc.ProductCategoryID,
               @EntryDate=pbc.EntryDate,@ExitDate=pbc.ExitDate,@Percent=pbc.SharePercent,
               @BrandActive=b.IsActive,@CategoryActive=c.IsActive
        FROM dbo.CrmPartyBrandCategories pbc
        JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pbc.PartyBrandID
        JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
        LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=pbc.ProductCategoryID
        WHERE pbc.PartyBrandCategoryID=@PartyBrandCategoryID AND pb.PartyID=@PartyID;
        IF @Current IS NULL
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'ردیف یافت نشد.' AS Message; RETURN; END
        IF @Current=0 AND (@BrandActive=0 OR (@CategoryID IS NOT NULL AND @CategoryActive=0))
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'برند یا دسته‌بندی غیرفعال است.' AS Message; RETURN; END
        IF EXISTS (SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@PartyBrandID AND CommercialRelationship='CUSTOMER' AND IsActive=0)
        BEGIN
            COMMIT TRAN;
            SELECT 0 AS Success,N'ابتدا ارتباط برند مشتری را فعال کنید.' AS Message; RETURN;
        END;
        IF @Current = 0
        BEGIN
            EXEC dbo.sp_Crm_CheckPartyBrandCategoryRules @PartyID, @PartyBrandID, @CategoryID, @EntryDate, @ExitDate, @Percent, @PartyBrandCategoryID, @Msg OUTPUT;
            IF @Msg IS NOT NULL
            BEGIN
                COMMIT TRAN;
                SELECT 0 AS Success, @Msg AS Message; RETURN;
            END

            UPDATE dbo.CrmPartyBrands SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0 AND CommercialRelationship='CRM_ONLY';
        END

        UPDATE dbo.CrmPartyBrandCategories
        SET IsActive = CASE WHEN IsActive = 1 THEN 0 ELSE 1 END,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyBrandCategoryID = @PartyBrandCategoryID;

        IF @Current=1 AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories WHERE PartyBrandID=@PartyBrandID AND IsActive=1)
            UPDATE dbo.CrmPartyBrands SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@UserID
            WHERE PartyBrandID=@PartyBrandID AND CommercialRelationship='CRM_ONLY' AND IsActive=1;

        COMMIT TRAN;
        SELECT 1 AS Success,
               CASE WHEN @Current = 1 THEN N'ردیف غیرفعال شد.' ELSE N'ردیف فعال شد.' END AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SELECT 0 AS Success, N'خطا در تغییرِ وضعیت: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SavePartyBrand
    @PartyID INT,
    @BrandID INT,
    @UserID  INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER')
    BEGIN SELECT 0 AS Success,N'ابتدا نقش تجاری مشتری را مشخص کنید یا از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;
    IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WHERE BrandID = @BrandID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'برندِ انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END

    DECLARE @LinkID INT, @LinkActive BIT;
    SELECT @LinkID = PartyBrandID, @LinkActive = IsActive FROM dbo.CrmPartyBrands WHERE PartyID = @PartyID AND BrandID = @BrandID;

    IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@LinkID AND ISNULL(CommercialRelationship,'') NOT IN ('CRM_ONLY','CUSTOMER'))
    BEGIN SELECT 0 AS Success,N'از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;

    IF @LinkID IS NOT NULL AND @LinkActive = 1
    BEGIN SELECT 0 AS Success, N'این برند قبلاً به این طرف‌حساب مرتبط شده است.' AS Message; RETURN; END

    IF @LinkID IS NOT NULL
    BEGIN
        UPDATE dbo.CrmPartyBrands
        SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyBrandID = @LinkID AND CommercialRelationship IN ('CRM_ONLY','CUSTOMER');
        IF @@ROWCOUNT=0 BEGIN SELECT 0 AS Success,N'ارتباط تجاری تغییر کرده است.' AS Message; RETURN; END;

        SELECT 1 AS Success, N'ارتباطِ برند دوباره فعال شد.' AS Message, @LinkID AS PartyBrandID;
        RETURN;
    END

    INSERT INTO dbo.CrmPartyBrands (PartyID, BrandID, IsActive, CommercialRelationship, Date_InsertFirst, UserID_InsertFirst)
    VALUES (@PartyID, @BrandID, 1, 'CUSTOMER', SYSDATETIME(), @UserID);

    SELECT 1 AS Success, N'برند به طرف‌حساب مرتبط شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyBrandID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SyncPartyBrands
    @PartyID     INT,
    @BrandIDsCsv NVARCHAR(MAX) = NULL,
    @UserID      INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER')
    BEGIN SELECT 0 AS Success,N'ابتدا نقش تجاری مشتری را مشخص کنید یا از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;

    DECLARE @Brands TABLE (BrandID INT PRIMARY KEY);
    INSERT INTO @Brands (BrandID)
    SELECT DISTINCT CAST(value AS INT) FROM STRING_SPLIT(ISNULL(@BrandIDsCsv, N''), ',') WHERE NULLIF(LTRIM(RTRIM(value)), N'') IS NOT NULL;

    -- برندِ غیرفعال فقط وقتی مجاز است که همین حالا ارتباطِ فعال داشته باشد (انتخابِ قبلی حفظ شود، انتخابِ تازه نه)
    IF EXISTS (
        SELECT 1 FROM @Brands s
        LEFT JOIN dbo.CrmBrands b ON b.BrandID = s.BrandID
        WHERE b.BrandID IS NULL
           OR (b.IsActive = 0 AND NOT EXISTS (
                SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID = @PartyID AND pb.BrandID = s.BrandID AND pb.IsActive = 1))
    )
    BEGIN SELECT 0 AS Success, N'یک یا چند برندِ انتخاب‌شده نامعتبر یا غیرفعال است.' AS Message; RETURN; END

    BEGIN TRY
        BEGIN TRAN;
        IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WITH(UPDLOCK,HOLDLOCK) WHERE pb.PartyID=@PartyID AND ISNULL(pb.CommercialRelationship,'') NOT IN ('CRM_ONLY','CUSTOMER')
            AND ((pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @Brands b WHERE b.BrandID=pb.BrandID)) OR
                 (pb.IsActive=0 AND EXISTS(SELECT 1 FROM @Brands b WHERE b.BrandID=pb.BrandID))))
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;

        UPDATE dbo.CrmPartyBrands
        SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyID = @PartyID AND IsActive = 1 AND CommercialRelationship IN ('CRM_ONLY','CUSTOMER') AND BrandID NOT IN (SELECT BrandID FROM @Brands);

        UPDATE pb
        SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        FROM dbo.CrmPartyBrands pb
        JOIN @Brands s ON s.BrandID = pb.BrandID
        WHERE pb.PartyID = @PartyID AND pb.IsActive = 0 AND pb.CommercialRelationship IN ('CRM_ONLY','CUSTOMER');

        INSERT INTO dbo.CrmPartyBrands (PartyID, BrandID, IsActive, CommercialRelationship, Date_InsertFirst, UserID_InsertFirst)
        SELECT @PartyID, s.BrandID, 1, 'CUSTOMER', SYSDATETIME(), @UserID
        FROM @Brands s
        WHERE NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID = @PartyID AND pb.BrandID = s.BrandID);

        COMMIT TRAN;
        SELECT 1 AS Success, N'برندهایِ طرف‌حساب به‌روزرسانی شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SELECT 0 AS Success, N'خطا در ذخیرهٔ برندها: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_TogglePartyBrandActive
    @PartyBrandID INT,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
    DECLARE @Current BIT, @BrandActive BIT;
    SELECT @Current = pb.IsActive, @BrandActive = b.IsActive
    FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID = pb.BrandID
    WHERE pb.PartyBrandID = @PartyBrandID;

    IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@PartyBrandID AND ISNULL(CommercialRelationship,'') NOT IN ('CRM_ONLY','CUSTOMER'))
    BEGIN SELECT 0 AS Success,N'از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;
    IF @Current IS NULL
    BEGIN SELECT 0 AS Success, N'ارتباط یافت نشد.' AS Message; RETURN; END
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb JOIN dbo.CrmParties p ON p.PartyID=pb.PartyID WHERE pb.PartyBrandID=@PartyBrandID AND p.CommercialRole='CUSTOMER')
    BEGIN SELECT 0 AS Success,N'ابتدا نقش تجاری مشتری را مشخص کنید یا از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;
    IF @Current = 0 AND @BrandActive = 0
    BEGIN SELECT 0 AS Success, N'برند غیرفعال است؛ ابتدا برند را فعال کنید.' AS Message; RETURN; END

    UPDATE dbo.CrmPartyBrands
    SET IsActive = CASE WHEN IsActive = 1 THEN 0 ELSE 1 END,
        Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE PartyBrandID = @PartyBrandID AND CommercialRelationship IN ('CRM_ONLY','CUSTOMER');
    IF @@ROWCOUNT=0 BEGIN SELECT 0 AS Success,N'ارتباط تجاری تغییر کرده است.' AS Message; RETURN; END;

    SELECT 1 AS Success,
           CASE WHEN @Current = 1 THEN N'ارتباطِ برند غیرفعال شد.' ELSE N'ارتباطِ برند فعال شد.' END AS Message;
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
        IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole IS NOT NULL)
            THROW 51024,N'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.',1;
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
        ELSE IF ISNULL(@Relationship,'') NOT IN ('CUSTOMER','CRM_ONLY') AND EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations r WITH(HOLDLOCK)
            JOIN dbo.CrmCommercialOperatorAccess a WITH(HOLDLOCK) ON a.RelationID=r.RelationID
            WHERE r.PartyID=@PartyID AND a.AllBrands=1)
            THROW 51036,N'این ارتباط در دسترسی تمام برندهای افراد مرتبط استفاده می‌شود. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF ISNULL(@Relationship,'') NOT IN ('CUSTOMER','CRM_ONLY') AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(HOLDLOCK)
            WHERE (r.BrandID=@BrandID OR r.BrandID IS NULL) AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS(
              SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) WHERE rel.PartyID=@PartyID AND rel.PersonID=r.CrmPersonID))))
            THROW 51037,N'این ارتباط به قواعد مشتریان مجاز وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.',1;
        ELSE IF ISNULL(@Relationship,'') NOT IN ('CUSTOMER','CRM_ONLY') AND EXISTS(SELECT 1 FROM dbo.CrmCustomerMarketers m WITH(HOLDLOCK)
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_DeleteRecord
    @EntityCode NVARCHAR(50),
    @RecordID   INT,
    @UserID     INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Map TABLE (Code NVARCHAR(50) NULL, TableName SYSNAME PRIMARY KEY, Label NVARCHAR(100));
    INSERT INTO @Map (Code, TableName, Label) VALUES
        (N'PARTY',                N'CrmParties',                      N'طرف‌حساب'),
        (N'PERSON',               N'CrmPersons',                      N'شخص'),
        (N'BRAND',                N'CrmBrands',                       N'برند'),
        (NULL,                   N'CrmPartyBrands',                  N'برندِ طرف‌حساب'),
        (N'PARTY_BRAND_CATEGORY', N'CrmPartyBrandCategories',         N'گروهِ کالاییِ برند'),
        (N'ADDRESS',              N'CrmAddresses',                    N'آدرس'),
        (N'CONTACT',              N'CrmContacts',                     N'اطلاعاتِ تماس'),
        (N'RELATION',             N'CrmPartyPersonRelations',         N'فرد مرتبط'),
        (N'CLASSIFICATION',       N'CrmPartyClassifications',         N'دسته‌بندیِ طرف‌حساب'),
        (N'INTERACTION',          N'CrmInteractions',                 N'تعامل'),
        (N'PRODUCT_CATEGORY',     N'CrmProductCategories',            N'گروهِ کالایی'),
        (N'DEPARTMENT',           N'CrmDepartments',                  N'دپارتمان'),
        (N'PARTY_TYPE',           N'CrmPartyTypes',                   N'نوع'),
        (N'ACTIVITY',             N'CrmActivities',                   N'فعالیت'),
        (N'TITLE',                N'CrmTitles',                       N'عنوان'),
        (N'POSITION',             N'CrmPositions',                    N'سمت'),
        (N'CONTACT_ROLE',         N'CrmContactRoles',                 N'نقش'),
        (N'CONTACT_TYPE',         N'CrmContactTypes',                 N'نوعِ تماس'),
        (N'ADDRESS_TITLE',        N'CrmAddressTitles',                N'عنوانِ آدرس'),
        (N'INTERACTION_TYPE',     N'CrmInteractionTypes',             N'نوعِ تعامل'),
        (N'OWNERSHIP_TYPE',       N'CrmOwnershipTypes',               N'نوعِ مالکیت'),
        (N'PROVINCE',             N'CrmProvinces',                    N'استان'),
        (N'COUNTY',               N'CrmCounties',                     N'شهرستان'),
        (N'CITY',                 N'CrmCities',                       N'شهر'),
        (N'NEIGHBORHOOD',         N'CrmNeighborhoods',                N'محله'),
        (N'MUNICIPAL_ZONE',       N'CrmMunicipalZones',               N'منطقهٔ شهرداری'),
        -- فقط برچسب (در پیامِ وابستگی‌ها)، از این مسیر حذف نمی‌شوند
        (NULL, N'CrmCommercialAgentCategoryPolicies', N'تنظیمات گروه نماینده'),
        (NULL, N'CrmCommercialAgentAllowedCategories', N'گروه‌های مجاز نماینده'),
        (NULL, N'CrmCommercialOperatorAllowedCategories', N'گروه‌های مجاز ویزیتور'),
        (NULL, N'CrmPartyImages',                  N'تصاویر'),
        (NULL, N'CrmPartyAttachments',             N'فایل‌هایِ پیوست'),
        (NULL, N'CrmInteractionAttachments',       N'پیوست‌هایِ تعامل'),
        (NULL, N'CrmPartyRoles',                   N'نقش‌هایِ طرف‌حساب'),
        (NULL, N'CrmPartyPositions',               N'سمت‌هایِ طرف‌حساب'),
        (NULL, N'CrmPartyPersonRelationRoles',     N'نقش‌هایِ فرد مرتبط'),
        (NULL, N'CrmPartyPersonRelationPositions', N'سمت‌هایِ فرد مرتبط'),
        (NULL, N'CrmPartySupplementaryInfo',       N'اطلاعاتِ تکمیلی'),
        (NULL, N'Projects',                        N'پروژه‌ها'),
        (NULL, N'ProjectContractors',              N'پیمانکارانِ پروژه');

    DECLARE @Table SYSNAME, @Label NVARCHAR(100);
    SELECT @Table = TableName, @Label = Label FROM @Map WHERE Code = @EntityCode;
    IF @Table IS NULL
    BEGIN SELECT 0 AS Success, N'نوعِ اطلاعاتِ انتخاب‌شده برایِ حذف معتبر نیست.' AS Message; RETURN; END

    DECLARE @TableID INT = OBJECT_ID(N'dbo.' + QUOTENAME(@Table));
    DECLARE @Pk SYSNAME = (
        SELECT TOP 1 c.name
        FROM sys.indexes i
        JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
        JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
        WHERE i.object_id = @TableID AND i.is_primary_key = 1
    );

    DECLARE @Sql NVARCHAR(MAX), @Cnt INT;
    SET @Sql = N'SELECT @c = COUNT(*) FROM dbo.' + QUOTENAME(@Table) + N' WHERE ' + QUOTENAME(@Pk) + N' = @id';
    EXEC sp_executesql @Sql, N'@c INT OUTPUT, @id INT', @c = @Cnt OUTPUT, @id = @RecordID;
    IF @Cnt = 0
    BEGIN SELECT 0 AS Success, N'«' + @Label + N'» یافت نشد.' AS Message; RETURN; END

    -- انتخاب‌هایِ متعلق به خودِ رکورد که همراهش حذف می‌شوند
    -- OwnedWhere (اختیاری، با alias ِ t): فقط ردیف‌هایِ منطبق متعلق‌اند و بقیه وابستگی حساب می‌شوند
    DECLARE @Owned TABLE (TableName SYSNAME, ColName SYSNAME, OwnedWhere NVARCHAR(400) NULL);
    DECLARE @OrphanPartyBrand NVARCHAR(400) = N'(t.CommercialRelationship IS NULL OR t.CommercialRelationship=''CRM_ONLY'') AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = t.PartyBrandID)';
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmPartyRoles', N'PartyID', NULL), (N'CrmPartyPositions', N'PartyID', NULL),
                                  (N'CrmPartySupplementaryInfo', N'PartyID', NULL), (N'CrmPartyBrands', N'PartyID', @OrphanPartyBrand);
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmCommercialAgentCategoryPolicies',N'PartyID',N'NOT EXISTS (SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories x WHERE x.PartyID=t.PartyID)');
    IF @EntityCode = N'BRAND'
        INSERT INTO @Owned VALUES (N'CrmPartyBrands', N'BrandID', @OrphanPartyBrand);
    IF @EntityCode = N'RELATION'
        INSERT INTO @Owned VALUES (N'CrmPartyPersonRelationRoles', N'RelationID', NULL), (N'CrmPartyPersonRelationPositions', N'RelationID', NULL);

    -- ردیفِ «برندِ طرف‌حساب»: ارتباطِ داخلیِ Party↔Brand اگر بعد از حذف بی‌ردیف شود، همراهش حذف می‌شود
    DECLARE @ParentPartyBrandID INT = NULL;
    IF @EntityCode = N'PARTY_BRAND_CATEGORY'
        SELECT @ParentPartyBrandID = PartyBrandID FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID = @RecordID;

    -- وابستگی‌ها: همهٔ FKهایِ ارجاع‌دهنده به این جدول، به‌جز انتخاب‌هایِ متعلق
    DECLARE @Deps TABLE (TableName SYSNAME, Cnt INT);
    DECLARE @Child SYSNAME, @Col SYSNAME, @OwnedWhere NVARCHAR(400), @IsOwned BIT;
    DECLARE fk CURSOR LOCAL FAST_FORWARD FOR
        SELECT x.Child, x.Col, o.OwnedWhere, CASE WHEN o.TableName IS NULL THEN 0 ELSE 1 END
        FROM (
            SELECT DISTINCT OBJECT_NAME(fkc.parent_object_id) AS Child, COL_NAME(fkc.parent_object_id, fkc.parent_column_id) AS Col
            FROM sys.foreign_key_columns fkc
            WHERE fkc.referenced_object_id = @TableID
              AND COL_NAME(fkc.referenced_object_id,fkc.referenced_column_id) = @Pk
        ) x
        LEFT JOIN @Owned o ON o.TableName = x.Child AND o.ColName = x.Col
        WHERE o.TableName IS NULL OR o.OwnedWhere IS NOT NULL;
    OPEN fk;
    FETCH NEXT FROM fk INTO @Child, @Col, @OwnedWhere, @IsOwned;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Sql = N'SELECT @c = COUNT(*) FROM dbo.' + QUOTENAME(@Child) + N' t WHERE t.' + QUOTENAME(@Col) + N' = @id'
                 + CASE WHEN @IsOwned = 1 THEN N' AND NOT (' + @OwnedWhere + N')' ELSE N'' END;
        EXEC sp_executesql @Sql, N'@c INT OUTPUT, @id INT', @c = @Cnt OUTPUT, @id = @RecordID;
        IF @Cnt > 0
        BEGIN
            IF EXISTS (SELECT 1 FROM @Deps WHERE TableName = @Child)
                UPDATE @Deps SET Cnt = Cnt + @Cnt WHERE TableName = @Child;
            ELSE
                INSERT INTO @Deps (TableName, Cnt) VALUES (@Child, @Cnt);
        END
        FETCH NEXT FROM fk INTO @Child, @Col, @OwnedWhere, @IsOwned;
    END
    CLOSE fk;
    DEALLOCATE fk;

    IF EXISTS (SELECT 1 FROM @Deps)
    BEGIN
        DECLARE @List NVARCHAR(MAX) = (
            SELECT STRING_AGG(ISNULL(m.Label, d.TableName) + N' (' + CAST(d.Cnt AS NVARCHAR(10)) + N')', N'، ')
            FROM @Deps d LEFT JOIN @Map m ON m.TableName = d.TableName
        );
        SELECT 0 AS Success,
               N'این «' + @Label + N'» قابلِ حذف نیست چون در این بخش‌ها استفاده شده است: ' + @List
               + N'. ابتدا آن‌ها را حذف کنید یا به‌جایِ حذف، رکورد را غیرفعال کنید.' AS Message;
        RETURN;
    END

    DECLARE @PreviousDeleteActor sql_variant = SESSION_CONTEXT(N'CrmDeleteActor');
    BEGIN TRY
        BEGIN TRAN;
        IF @EntityCode=N'PARTY_BRAND_CATEGORY' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories d JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=d.PartyBrandID JOIN dbo.CrmParties p WITH(UPDLOCK,HOLDLOCK) ON p.PartyID=pb.PartyID WHERE d.PartyBrandCategoryID=@RecordID AND p.CommercialRole IS NULL)
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.' AS Message; RETURN; END;
        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@UserID;

        DECLARE @OT SYSNAME, @OC SYSNAME, @OW NVARCHAR(400);
        DECLARE own CURSOR LOCAL FAST_FORWARD FOR SELECT TableName, ColName, OwnedWhere FROM @Owned;
        OPEN own;
        FETCH NEXT FROM own INTO @OT, @OC, @OW;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @Sql = N'DELETE t FROM dbo.' + QUOTENAME(@OT) + N' t WHERE t.' + QUOTENAME(@OC) + N' = @id'
                     + CASE WHEN @OW IS NOT NULL THEN N' AND (' + @OW + N')' ELSE N'' END;
            EXEC sp_executesql @Sql, N'@id INT', @id = @RecordID;
            FETCH NEXT FROM own INTO @OT, @OC, @OW;
        END
        CLOSE own;
        DEALLOCATE own;

        SET @Sql = N'DELETE FROM dbo.' + QUOTENAME(@Table) + N' WHERE ' + QUOTENAME(@Pk) + N' = @id';
        EXEC sp_executesql @Sql, N'@id INT', @id = @RecordID;

        IF @ParentPartyBrandID IS NOT NULL
            DELETE FROM dbo.CrmPartyBrands
            WHERE PartyBrandID = @ParentPartyBrandID AND CommercialRelationship='CRM_ONLY'
              AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = @ParentPartyBrandID);

        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@PreviousDeleteActor;
        COMMIT TRAN;
        SELECT 1 AS Success, N'«' + @Label + N'» حذف شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@PreviousDeleteActor;
        SELECT 0 AS Success, N'خطا در حذفِ «' + @Label + N'»: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetParties
    @SearchText      NVARCHAR(200) = NULL,
    @IsActive        BIT           = NULL,
    @DepartmentID    INT           = NULL,
    @PartyNature     NVARCHAR(20)  = NULL,
    @CooperationEnded BIT          = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.PartyID, p.PartyNature, p.CommercialRole, p.OfficialName, p.TradeName, p.RegistrationNumber, p.EconomicCode,
           p.IdentifierNumber, p.IdentifierDate, p.Description,
           p.DepartmentID, p.PartyTypeID, p.ActivityID, p.IsActive, p.CooperationEndedAt, -- پچِ ۱۱۹
           p.Identifier1, p.Identifier2, -- پچِ ۱۲۴
           p.Date_InsertFirst, p.UserID_InsertFirst, p.Date_LastUpdate, p.UserID_LastUpdate,
           NULLIF(LTRIM(RTRIM(CONCAT(creator.FirstName, N' ', creator.LastName))), N'') AS CreatedByName,
           ISNULL(p.OfficialName, N'') AS DisplayName,
           d.DisplayName AS DepartmentName,
           pt.DisplayName AS PartyTypeName,
           a.DisplayName AS ActivityName,
           -- پچِ ۱۱۵: همهٔ نوع‌ها و فعالیت‌هایِ طبقه‌بندی‌هایِ فعالِ طرف‌حساب (به ترتیبِ ثبت) برایِ ستون‌هایِ جدایِ گرید
           (SELECT N'[' + STRING_AGG(N'"' + STRING_ESCAPE(x.n, 'json') + N'"', N',') WITHIN GROUP (ORDER BY x.o) + N']'
              FROM (SELECT LTRIM(RTRIM(t.DisplayName)) AS n, MIN(c.ClassificationID) AS o
                      FROM dbo.CrmPartyClassifications c JOIN dbo.CrmPartyTypes t ON t.PartyTypeID = c.PartyTypeID
                     WHERE c.PartyID = p.PartyID AND c.IsActive = 1 GROUP BY LTRIM(RTRIM(t.DisplayName))) x) AS PartyTypeNames,
           (SELECT N'[' + STRING_AGG(N'"' + STRING_ESCAPE(x.n, 'json') + N'"', N',') WITHIN GROUP (ORDER BY x.o) + N']'
              FROM (SELECT LTRIM(RTRIM(t.DisplayName)) AS n, MIN(c.ClassificationID) AS o
                      FROM dbo.CrmPartyClassifications c JOIN dbo.CrmActivities t ON t.ActivityID = c.ActivityID
                     WHERE c.PartyID = p.PartyID AND c.IsActive = 1 GROUP BY LTRIM(RTRIM(t.DisplayName))) x) AS ActivityNames,
           (SELECT COUNT(DISTINCT pb.BrandID) FROM dbo.CrmPartyBrands pb
              WHERE pb.PartyID=p.PartyID AND ((pb.CommercialRelationship IN ('CUSTOMER','CRM_ONLY') AND pb.IsActive=1) OR
              ((pb.CommercialRelationship IS NULL OR pb.CommercialRelationship NOT IN ('CUSTOMER','CRM_ONLY')) AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories pbc WHERE pbc.PartyBrandID=pb.PartyBrandID AND pbc.IsActive=1)))) AS ActiveBrandCount,
           (SELECT N'['+STRING_AGG(CONVERT(nvarchar(max),N'"'+STRING_ESCAPE(b.Name,'json')+N'"'),N',')+N']'
              FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID WHERE pb.PartyID=p.PartyID AND (pb.IsActive=1 OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories d WHERE d.PartyBrandID=pb.PartyBrandID AND d.IsActive=1))) AS MarketBrandNames,
           (SELECT N'['+STRING_AGG(CONVERT(nvarchar(max),N'"'+STRING_ESCAPE(c.DisplayName,'json')+N'"'),N',')+N']'
              FROM dbo.CrmPartyProductCategories pc JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=pc.ProductCategoryID WHERE pc.PartyID=p.PartyID) AS MarketCategoryNames,
           (SELECT COUNT(*) FROM dbo.CrmAddresses ad WHERE ad.PartyID = p.PartyID AND ad.IsActive = 1) AS ActiveAddressCount,
           (SELECT COUNT(*) FROM dbo.CrmContacts c WHERE c.PartyID = p.PartyID AND c.IsActive = 1) AS ActiveContactCount,
           (SELECT COUNT(*) FROM dbo.CrmPartyClassifications pc WHERE pc.PartyID = p.PartyID AND pc.IsActive = 1) AS ClassificationCount,
           pc1.ContactValue AS PrimaryContactValue, pc1.Extension AS PrimaryContactExtension, pc1.TypeName AS PrimaryContactType, mobile.ContactValue AS PrimaryMobile,
           LTRIM(RTRIM(ISNULL(pcti.DisplayName + N' ', N'') + LTRIM(pcper.FirstName + N' ' + pcper.LastName))) AS PrimaryContactPersonName,
           pa1.ProvinceName AS PrimaryAddressProvince, pa1.CountyName AS PrimaryAddressCounty, pa1.CityName AS PrimaryAddressCity,
           NULLIF(pa1.AddressText, N'') AS PrimaryAddressText, pa1.TitleName AS PrimaryAddressTitle
    FROM dbo.CrmParties p
    LEFT JOIN dbo.Users creator ON creator.UserID = p.UserID_InsertFirst
    LEFT JOIN dbo.CrmDepartments d ON d.DepartmentID = p.DepartmentID
    LEFT JOIN dbo.CrmPartyTypes pt ON pt.PartyTypeID = p.PartyTypeID
    LEFT JOIN dbo.CrmActivities a ON a.ActivityID = p.ActivityID
    -- تماسِ اصلی برایِ کارتِ فهرست: «تماسِ اصلی»ِ فعال، وگرنه موبایل، تلفن، ایمیل و بعد بقیه
    OUTER APPLY (
        SELECT TOP 1 c.ContactValue, c.Extension, LTRIM(RTRIM(t.DisplayName)) AS TypeName, c.RelatedPersonID
        FROM dbo.CrmContacts c
        JOIN dbo.CrmContactTypes t ON t.ContactTypeID = c.ContactTypeID
        WHERE c.PartyID = p.PartyID AND c.IsActive = 1
        ORDER BY c.IsPrimary DESC, CASE LTRIM(RTRIM(t.DisplayName)) WHEN N'موبایل' THEN 0 WHEN N'تلفن' THEN 1 WHEN N'ایمیل' THEN 2 ELSE 3 END, c.ContactID
    ) pc1
    OUTER APPLY (
        SELECT TOP (1) c.ContactValue
        FROM dbo.CrmContacts c
        JOIN dbo.CrmContactTypes t ON t.ContactTypeID = c.ContactTypeID
        WHERE c.IsActive = 1 AND c.PartyID = p.PartyID AND LTRIM(RTRIM(t.DisplayName)) = N'موبایل'
        ORDER BY c.IsPrimary DESC, c.ContactID
    ) mobile
    -- نامِ مخاطب بالایِ تماسِ اصلی: مخاطبی که همین تماس به او مرتبط است، وگرنه «مخاطبِ اصلی»ِ فعالِ طرف‌حساب
    OUTER APPLY (
        SELECT TOP 1 x.PersonID
        FROM (
            SELECT pc1.RelatedPersonID AS PersonID, 0 AS Ord WHERE pc1.RelatedPersonID IS NOT NULL
            UNION ALL
            SELECT r.PersonID, 1 FROM dbo.CrmPartyPersonRelations r
            WHERE r.PartyID = p.PartyID AND r.IsActive = 1 AND r.IsPrimaryContact = 1
        ) x
        ORDER BY x.Ord
    ) pcx
    LEFT JOIN dbo.CrmPersons pcper ON pcper.PersonID = pcx.PersonID
    LEFT JOIN dbo.CrmTitles pcti ON pcti.TitleID = pcper.TitleID
    -- آدرسِ اصلی برایِ نمایِ جدولی: اولین آدرسِ فعال (به ترتیبِ ثبت)
    OUTER APPLY (
        SELECT TOP 1 gp.DisplayName AS ProvinceName, gco.DisplayName AS CountyName, gc.DisplayName AS CityName, ad.AddressText, adt.DisplayName AS TitleName
        FROM dbo.CrmAddresses ad
        LEFT JOIN dbo.CrmProvinces gp ON gp.ProvinceID = ad.ProvinceID
        LEFT JOIN dbo.CrmCounties gco ON gco.CountyID = ad.CountyID -- پچِ ۱۱۸
        LEFT JOIN dbo.CrmCities gc ON gc.CityID = ad.CityID
        LEFT JOIN dbo.CrmAddressTitles adt ON adt.AddressTitleID = ad.AddressTitleID
        WHERE ad.PartyID = p.PartyID AND ad.IsActive = 1
        ORDER BY ad.AddressID
    ) pa1
    WHERE (@SearchText IS NULL OR @SearchText = N''
           OR p.OfficialName LIKE N'%' + @SearchText + N'%'
           OR p.TradeName LIKE N'%' + @SearchText + N'%'
           OR p.IdentifierNumber LIKE N'%' + @SearchText + N'%')
      AND (@IsActive IS NULL OR p.IsActive = @IsActive)
      AND (@DepartmentID IS NULL OR p.DepartmentID = @DepartmentID)
      AND (@PartyNature IS NULL OR p.PartyNature = @PartyNature)
      AND (@CooperationEnded IS NULL
           OR (@CooperationEnded = 1 AND p.CooperationEndedAt IS NOT NULL)
           OR (@CooperationEnded = 0 AND p.CooperationEndedAt IS NULL))
    ORDER BY p.Date_InsertFirst DESC;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetBrands
    @SearchText NVARCHAR(200) = NULL,
    @IsActive   BIT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.BrandID, b.Name, b.Name AS DisplayName, b.Description, b.IsActive,
           b.LogoPath, b.LogoMimeType,
           b.Date_InsertFirst, b.UserID_InsertFirst, b.Date_LastUpdate, b.UserID_LastUpdate,
           (SELECT COUNT(DISTINCT pb.PartyID) FROM dbo.CrmPartyBrands pb
              WHERE pb.BrandID=b.BrandID AND (pb.IsActive=1 OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories pbc WHERE pbc.PartyBrandID=pb.PartyBrandID AND pbc.IsActive=1))) AS ActivePartyCount
    FROM dbo.CrmBrands b
    WHERE (@SearchText IS NULL OR @SearchText = N''
           OR b.Name LIKE N'%' + @SearchText + N'%'
           OR b.Description LIKE N'%' + @SearchText + N'%')
      AND (@IsActive IS NULL OR b.IsActive = @IsActive)
    ORDER BY b.Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetBrandParties
    @BrandID INT
AS
BEGIN
    SET NOCOUNT ON;
    -- Each PartyID/BrandID pair is unique. Retain inactive links and relationship history.
    SELECT p.PartyID, ISNULL(p.OfficialName, N'') AS PartyDisplayName, p.PartyNature, p.IsActive AS PartyIsActive,
           p.CooperationEndedAt, pb.CommercialRelationship, pb.IsActive AS BrandLinkIsActive,
           CASE WHEN pb.CommercialRelationship='SUPPLIER' THEN 'SUPPLIER'
                WHEN pb.CommercialRelationship='SALES_AGENT' THEN 'SALES_AGENT'
                WHEN pb.CommercialRelationship='CUSTOMER' OR p.CommercialRole='CUSTOMER' THEN 'CUSTOMER'
                ELSE 'OTHER' END AS BrandPartyGroup,
           CASE WHEN details.ActiveRowCount=0 AND pb.IsActive=1 AND pb.CommercialRelationship IN ('CUSTOMER','CRM_ONLY') THEN 1 ELSE details.ActiveRowCount END AS ActiveRowCount
    FROM dbo.CrmPartyBrands pb
    JOIN dbo.CrmParties p ON p.PartyID=pb.PartyID
    CROSS APPLY (SELECT COUNT(*) AS ActiveRowCount FROM dbo.CrmPartyBrandCategories c
                 WHERE c.PartyBrandID=pb.PartyBrandID AND c.IsActive=1) details
    WHERE pb.BrandID=@BrandID
    ORDER BY p.OfficialName,p.PartyID;
END
GO
