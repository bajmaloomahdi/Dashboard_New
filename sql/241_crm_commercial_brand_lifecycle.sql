-- Requires patches 223, 238, 239 and 240. No existing records are modified during installation.

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialBrands @PartyID int,@Actor int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
    SELECT pb.PartyBrandID, pb.BrandID, b.Name AS BrandName, pb.IsActive,
           pb.CommercialRelationship, pb.DirectSalesEnabled,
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialBrand
    @PartyID int,
    @BrandID int,
    @Relationship varchar(100),
    @Actor int,
    @ExpectedVersion binary(8) = NULL,
    @DirectSales bit = 0,
    @Areas nvarchar(max) = N'[]',
    @Active bit = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;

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
        OR EXISTS (SELECT 1 FROM @Scope GROUP BY ProvinceID HAVING COUNT(*) > 1 AND COUNT(CountyID) < COUNT(*))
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
        WHERE PartyID = @PartyID AND (IsActive = 1 OR @Active=0);
        IF @Role IS NULL OR @Role <> @Relationship
            THROW 51024, N'نقش تجاری طرف‌حساب با نوع رابطه سازگار نیست.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WITH (UPDLOCK,HOLDLOCK) WHERE BrandID=@BrandID AND (IsActive=1 OR @Active=0))
            THROW 51025, N'برند فعال یافت نشد.', 1;

        SELECT @Link = PartyBrandID, @Version = CommercialVersion, @SavedRelationship=CommercialRelationship,@CurrentActive=IsActive
        FROM dbo.CrmPartyBrands WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID=@PartyID AND BrandID=@BrandID;
        IF (@Link IS NULL AND @ExpectedVersion IS NOT NULL)
            OR (@Link IS NOT NULL AND (@ExpectedVersion IS NULL OR @ExpectedVersion <> @Version))
            THROW 51026, N'رابطه تغییر کرده است. اطلاعات را تازه‌سازی کنید.', 1;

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

        IF @Relationship='SUPPLIER' AND EXISTS (
            SELECT 1 FROM dbo.CrmPartyBrands
            WHERE BrandID=@BrandID AND CommercialRelationship='SUPPLIER' AND PartyID<>@PartyID)
            THROW 51027, N'برای این برند قبلاً تأمین‌کننده تعیین شده است.', 1;

        IF @Relationship IN ('SALES_AGENT','CUSTOMER') AND ISNULL(@SavedRelationship,'')<>@Relationship AND (
            EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH (HOLDLOCK) WHERE PartyBrandID=@Link)
            OR EXISTS (SELECT 1 FROM dbo.CommerceOrders WITH (HOLDLOCK) WHERE BrandID=@BrandID AND SupplierPartyID=@PartyID))
            THROW 51028, N'این ارتباط به کالا یا سفارش تأمین‌کننده وابسته است و نمی‌تواند به نمایندگی یا ارتباط مشتری تبدیل شود.', 1;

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
            WHERE o.BrandID=@BrandID AND (o.SupplierPartyID=@PartyID OR o.OperationalSellerPartyID=@PartyID OR s.OperationalSellerPartyID=@PartyID
                OR (s.Channel='PURCHASE' AND s.CustomerPartyID=@PartyID)))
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

        SELECT @PartyBrandID = PartyBrandID FROM dbo.CrmPartyBrands WHERE PartyID = @PartyID AND BrandID = @BrandID;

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
            COMMIT TRAN;
            SELECT 0 AS Success, N'ابتدا نوع ارتباط تجاری این برند را در بخش ارتباط‌های تجاری ثبت کنید.' AS Message;
            RETURN;
        END
        ELSE IF @IsActive = 1
            UPDATE dbo.CrmPartyBrands SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0 AND CommercialRelationship IS NULL;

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
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0 AND CommercialRelationship IS NULL;
        END

        UPDATE dbo.CrmPartyBrandCategories
        SET IsActive = CASE WHEN IsActive = 1 THEN 0 ELSE 1 END,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyBrandCategoryID = @PartyBrandCategoryID;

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

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
    BEGIN SELECT 0 AS Success, N'طرف‌حسابِ مربوطه یافت نشد.' AS Message; RETURN; END
    IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WHERE BrandID = @BrandID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'برندِ انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END

    DECLARE @LinkID INT, @LinkActive BIT;
    SELECT @LinkID = PartyBrandID, @LinkActive = IsActive FROM dbo.CrmPartyBrands WHERE PartyID = @PartyID AND BrandID = @BrandID;

    IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@LinkID AND CommercialRelationship IS NOT NULL)
    BEGIN SELECT 0 AS Success,N'از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;

    IF @LinkID IS NOT NULL AND @LinkActive = 1
    BEGIN SELECT 0 AS Success, N'این برند قبلاً به این طرف‌حساب مرتبط شده است.' AS Message; RETURN; END

    IF @LinkID IS NOT NULL
    BEGIN
        UPDATE dbo.CrmPartyBrands
        SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyBrandID = @LinkID AND CommercialRelationship IS NULL;
        IF @@ROWCOUNT=0 BEGIN SELECT 0 AS Success,N'ارتباط تجاری تغییر کرده است.' AS Message; RETURN; END;

        SELECT 1 AS Success, N'ارتباطِ برند دوباره فعال شد.' AS Message, @LinkID AS PartyBrandID;
        RETURN;
    END

    INSERT INTO dbo.CrmPartyBrands (PartyID, BrandID, IsActive, Date_InsertFirst, UserID_InsertFirst)
    VALUES (@PartyID, @BrandID, 1, SYSDATETIME(), @UserID);

    SELECT 1 AS Success, N'برند به طرف‌حساب مرتبط شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyBrandID;
END
GO

-- مجموعهٔ برندهایِ فعالِ یک طرف‌حساب را با فهرستِ داده‌شده هم‌سان می‌کند (هم‌الگو با sp_Crm_SaveRelationRoles)؛
-- حذفِ فیزیکی ندارد: ارتباطِ انتخاب‌نشده غیرفعال، و ارتباطِ غیرفعالِ انتخاب‌شده دوباره فعال می‌شود.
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

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
    BEGIN SELECT 0 AS Success, N'طرف‌حسابِ مربوطه یافت نشد.' AS Message; RETURN; END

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
        IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WITH(UPDLOCK,HOLDLOCK) WHERE pb.PartyID=@PartyID AND pb.CommercialRelationship IS NOT NULL
            AND ((pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @Brands b WHERE b.BrandID=pb.BrandID)) OR
                 (pb.IsActive=0 AND EXISTS(SELECT 1 FROM @Brands b WHERE b.BrandID=pb.BrandID))))
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;

        UPDATE dbo.CrmPartyBrands
        SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyID = @PartyID AND IsActive = 1 AND CommercialRelationship IS NULL AND BrandID NOT IN (SELECT BrandID FROM @Brands);

        UPDATE pb
        SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        FROM dbo.CrmPartyBrands pb
        JOIN @Brands s ON s.BrandID = pb.BrandID
        WHERE pb.PartyID = @PartyID AND pb.IsActive = 0 AND pb.CommercialRelationship IS NULL;

        INSERT INTO dbo.CrmPartyBrands (PartyID, BrandID, IsActive, Date_InsertFirst, UserID_InsertFirst)
        SELECT @PartyID, s.BrandID, 1, SYSDATETIME(), @UserID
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

    IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@PartyBrandID AND CommercialRelationship IS NOT NULL)
    BEGIN SELECT 0 AS Success,N'از فرم ارتباط تجاری برند استفاده کنید.' AS Message; RETURN; END;
    IF @Current IS NULL
    BEGIN SELECT 0 AS Success, N'ارتباط یافت نشد.' AS Message; RETURN; END
    IF @Current = 0 AND @BrandActive = 0
    BEGIN SELECT 0 AS Success, N'برند غیرفعال است؛ ابتدا برند را فعال کنید.' AS Message; RETURN; END

    UPDATE dbo.CrmPartyBrands
    SET IsActive = CASE WHEN IsActive = 1 THEN 0 ELSE 1 END,
        Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE PartyBrandID = @PartyBrandID AND CommercialRelationship IS NULL;
    IF @@ROWCOUNT=0 BEGIN SELECT 0 AS Success,N'ارتباط تجاری تغییر کرده است.' AS Message; RETURN; END;

    SELECT 1 AS Success,
           CASE WHEN @Current = 1 THEN N'ارتباطِ برند غیرفعال شد.' ELSE N'ارتباطِ برند فعال شد.' END AS Message;
END
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCustomerPurchaseProductAllowed(@PartyID int,@ProductID int)
RETURNS TABLE AS RETURN
(
 WITH Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CommerceProducts p
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1 WHERE p.ProductID=@ProductID
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 )
 SELECT p.ProductID FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmCustomerPurchasePolicies policy ON policy.PartyID=@PartyID
   AND EXISTS(SELECT 1 FROM dbo.CrmParties c WHERE c.PartyID=@PartyID AND c.CommercialRole='CUSTOMER')
 WHERE p.ProductID=@ProductID
 AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands supply WHERE supply.PartyBrandID=p.PartyBrandID AND supply.IsActive=0)
 AND (ISNULL(policy.RestrictBrands,0)=0 OR EXISTS(
    SELECT 1 FROM dbo.CrmCustomerPurchaseAllowedBrands allowed
    JOIN dbo.CrmPartyBrands pb ON pb.BrandID=allowed.BrandID AND pb.PartyBrandID=p.PartyBrandID AND pb.IsActive=1
    JOIN dbo.CrmBrands b ON b.BrandID=allowed.BrandID AND b.IsActive=1
    WHERE allowed.PartyID=@PartyID))
 AND (ISNULL(policy.RestrictCategories,0)=0 OR EXISTS(
    SELECT 1 FROM dbo.CrmCustomerPurchaseAllowedCategories allowed JOIN Ancestors a ON a.ProductCategoryID=allowed.ProductCategoryID
    WHERE allowed.PartyID=@PartyID))
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCustomerMarketAssociations @PartyID int,@Actor int
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
  OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW'))
  THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER') RETURN;
 SELECT COALESCE((SELECT BrandID AS id FROM dbo.CrmPartyBrands WHERE PartyID=@PartyID AND IsActive=1 ORDER BY BrandID FOR JSON PATH),N'[]') AS Brands,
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
  IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER' AND IsActive=1)
   THROW 51024,N'طرف‌حساب مشتری فعال یافت نشد.',1;
  IF EXISTS(SELECT BrandID FROM dbo.CrmPartyBrands WHERE PartyID=@PartyID AND IsActive=1 EXCEPT SELECT ID FROM @EB)
  OR EXISTS(SELECT ID FROM @EB EXCEPT SELECT BrandID FROM dbo.CrmPartyBrands WHERE PartyID=@PartyID AND IsActive=1)
  OR EXISTS(SELECT ProductCategoryID FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID EXCEPT SELECT ID FROM @EC)
  OR EXISTS(SELECT ID FROM @EC EXCEPT SELECT ProductCategoryID FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID)
   THROW 51026,N'اطلاعات هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.',1;
  IF EXISTS(SELECT 1 FROM @B x WHERE NOT EXISTS(SELECT 1 FROM @EB WHERE ID=x.ID) AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=x.ID AND IsActive=1))
  OR EXISTS(SELECT 1 FROM @C x WHERE NOT EXISTS(SELECT 1 FROM @EC WHERE ID=x.ID) AND NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID=x.ID AND IsActive=1))
   THROW 51024,N'برند یا دسته‌بندی انتخاب‌شده فعال نیست.',1;
  -- Do not alter a legacy relation that is still in use as a supplier.
  IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.CommercialRelationship IS NULL
    AND ((pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID)) OR (pb.IsActive=0 AND EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID)))
    AND (EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.PartyBrandID=pb.PartyBrandID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE o.SupplierPartyID=@PartyID AND o.BrandID=pb.BrandID)
        OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=pb.PartyBrandID)))
   THROW 51028,N'ارتباط قدیمی دارای وابستگی تجاری است و قابل تغییر نیست.',1;
  UPDATE pb SET IsActive=0,CommercialRelationship='CUSTOMER',Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID);
  UPDATE pb SET IsActive=1,CommercialRelationship='CUSTOMER',Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  FROM dbo.CrmPartyBrands pb JOIN @B b ON b.ID=pb.BrandID WHERE pb.PartyID=@PartyID AND pb.IsActive=0;
  INSERT dbo.CrmPartyBrands(PartyID,BrandID,IsActive,CommercialRelationship,DirectSalesEnabled,Date_InsertFirst,UserID_InsertFirst)
  SELECT @PartyID,b.ID,1,'CUSTOMER',0,SYSDATETIME(),@Actor FROM @B b
  WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=b.ID);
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
                    AND pb.CommercialRelationship IS NOT NULL AND (@CommercialRole IS NULL OR pb.CommercialRelationship<>@CommercialRole))
                    SET @Conflict=N'ارتباط تجاری برند، حتی در وضعیت غیرفعال، با نقش جدید سازگار نیست. ابتدا ارتباط برند را به‌صورت مجاز تعیین تکلیف کنید.';
                ELSE IF ISNULL(@CommercialRole,'')<>'SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CommerceProducts p WITH(HOLDLOCK)
                    WHERE p.SupplierPartyID=@PartyID AND p.IsActive=1)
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
                                    OR (@CommercialRole IN('CUSTOMER','SALES_AGENT') AND r.Code=N'PURCHASE_OPERATOR')))))
                    SET @Conflict=N'دسترسی سفارش‌گیری فعال یا نقش عملیاتی یکی از افراد مرتبط با نقش جدید ناسازگار است. ابتدا دسترسی ناسازگار را غیرفعال یا اصلاح کنید.';
                ELSE IF ISNULL(@CommercialRole,'') NOT IN('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(HOLDLOCK)
                    WHERE r.IsActive=1 AND r.DeletedAt IS NULL AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS(
                        SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) WHERE rel.PartyID=@PartyID AND rel.PersonID=r.CrmPersonID AND rel.IsActive=1))))
                    SET @Conflict=N'قواعد فعال مشتریان مجاز فروش با نقش تجاری جدید سازگار نیستند. ابتدا این قواعد را تعیین تکلیف کنید.';
                ELSE IF ISNULL(@CommercialRole,'') NOT IN('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmCustomerMarketers m WITH(HOLDLOCK)
                    JOIN dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) ON rel.PersonID=m.CrmPersonID AND rel.IsActive=1
                    WHERE rel.PartyID=@PartyID AND m.IsActive=1)
                    SET @Conflict=N'تخصیص فعال بازاریاب مشتری با نقش تجاری جدید سازگار نیست. ابتدا تخصیص ناسازگار را تعیین تکلیف کنید.';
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
