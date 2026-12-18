-- Requires patch 223. Existing records are preserved.
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'dbo.CrmPartyBrands') AND name=N'CK_CrmPartyBrands_CommercialRelationship')
    ALTER TABLE dbo.CrmPartyBrands DROP CONSTRAINT CK_CrmPartyBrands_CommercialRelationship;
ALTER TABLE dbo.CrmPartyBrands WITH CHECK ADD CONSTRAINT CK_CrmPartyBrands_CommercialRelationship CHECK (
    CommercialRelationship IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
    AND LEN(CommercialRelationship)=DATALENGTH(CommercialRelationship));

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
    SET XACT_ABORT ON;

    IF @Relationship IS NULL OR @Relationship COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
        OR LEN(@Relationship) <> DATALENGTH(@Relationship)
        THROW 51020, N'نوع رابطه تجاری نامعتبر است.', 1;
    IF @DirectSales IS NULL OR (@DirectSales = 1 AND @Relationship <> 'SUPPLIER')
        THROW 51021, N'فروش مستقیم فقط برای تأمین‌کننده مجاز است.', 1;
    IF ISNULL(ISJSON(@Areas),0) <> 1 OR LEFT(LTRIM(@Areas),1) <> '['
        THROW 51022, N'فهرست محدوده‌های فروش نامعتبر است.', 1;

    IF @Active IS NOT NULL AND @Relationship <> 'CUSTOMER'
        THROW 51024, N'تغییر وضعیت از این مسیر فقط برای ارتباط مشتری مجاز است.', 1;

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
        IF @Relationship='CUSTOMER'
        BEGIN
            DECLARE @Resource nvarchar(255)=N'CrmPartyBrandCategory:'+CONVERT(nvarchar(20),@PartyID), @Lock int;
            EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
            IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
        END;

        DECLARE @Role varchar(11), @Link int, @Version binary(8), @SavedRelationship varchar(11);
        SELECT @Role = CommercialRole FROM dbo.CrmParties WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID = @PartyID AND IsActive = 1;
        IF @Role IS NULL OR @Role <> @Relationship
            THROW 51024, N'نقش تجاری طرف‌حساب با نوع رابطه سازگار نیست.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WITH (UPDLOCK,HOLDLOCK) WHERE BrandID=@BrandID AND (IsActive=1 OR @Active=0))
            THROW 51025, N'برند فعال یافت نشد.', 1;

        SELECT @Link = PartyBrandID, @Version = CommercialVersion, @SavedRelationship=CommercialRelationship
        FROM dbo.CrmPartyBrands WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID=@PartyID AND BrandID=@BrandID;
        IF (@Link IS NULL AND @ExpectedVersion IS NOT NULL)
            OR (@Link IS NOT NULL AND (@ExpectedVersion IS NULL OR @ExpectedVersion <> @Version))
            THROW 51026, N'رابطه تغییر کرده است. اطلاعات را تازه‌سازی کنید.', 1;

        IF @Active=0 AND (@Link IS NULL OR @SavedRelationship IS NULL OR @SavedRelationship<>'CUSTOMER')
            THROW 51024,N'ارتباط مشتری برای حذف یافت نشد.',1;

        IF @Relationship='SUPPLIER' AND EXISTS (
            SELECT 1 FROM dbo.CrmPartyBrands
            WHERE BrandID=@BrandID AND CommercialRelationship='SUPPLIER' AND PartyID<>@PartyID)
            THROW 51027, N'برای این برند قبلاً تأمین‌کننده تعیین شده است.', 1;

        IF @Relationship IN ('SALES_AGENT','CUSTOMER') AND (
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
                IsActive=CASE WHEN @Relationship='CUSTOMER' THEN ISNULL(@Active,1) ELSE IsActive END,
                Date_LastUpdate=SYSDATETIME(), UserID_LastUpdate=@Actor
            WHERE PartyBrandID=@Link;

        IF @Relationship='CUSTOMER' AND @Active=0
            UPDATE dbo.CrmPartyBrandCategories SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
            WHERE PartyBrandID=@Link AND IsActive=1;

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
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0;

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
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0;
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

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (30) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,OfficialName)>0 OR CHARINDEX(@Search,TradeName)>0)
      AND (CommercialRole IS NULL OR CommercialRole='SUPPLIER' OR EXISTS (
          SELECT 1 FROM dbo.CrmPartyBrands legacy WHERE legacy.PartyID=CrmParties.PartyID
              AND legacy.IsActive=1 AND legacy.CommercialRelationship IS NULL))
    ORDER BY label,PartyID;
    SELECT pb.PartyBrandID value,b.Name label FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1 ORDER BY b.Name;
    SELECT c.ProductCategoryID value,c.DisplayName label FROM dbo.CrmProductCategories c WHERE c.IsActive=1
      AND (@PartyBrand IS NULL OR EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
        WHERE pc.ProductCategoryID=c.ProductCategoryID AND pc.IsActive=1 AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND pb.PartyID=@Party AND pb.PartyBrandID=@PartyBrand))
    ORDER BY c.DisplayName;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
END

GO
