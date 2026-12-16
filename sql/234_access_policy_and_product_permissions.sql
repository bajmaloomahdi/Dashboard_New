-- Serialize authorization edits, split product access and enforce revoked sales grants.
-- Reuse the enterprise UserRoles (UserID, RoleID) unique index without changing it.
SET NOCOUNT ON;
IF @@TRANCOUNT = 0 THROW 51640, 'Run this batch within the patch transaction.', 1;

IF NOT EXISTS (
    SELECT 1 FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.key_ordinal=1
    JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
    WHERE i.object_id=OBJECT_ID(N'dbo.UserRoles') AND i.name=N'UQ_UserRole'
      AND i.is_disabled=0 AND i.is_hypothetical=0 AND i.has_filter=0 AND c.name=N'UserID'
)
    THROW 51642, 'The existing UQ_UserRole index must be enabled and lead with UserID.', 1;

DECLARE @MigrationLock int;
EXEC @MigrationLock = sys.sp_getapplock
    @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive', @LockOwner='Transaction', @LockTimeout=10000;
IF @MigrationLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;

DECLARE @Codes table (Code nvarchar(100) PRIMARY KEY, Title nvarchar(100));
INSERT @Codes (Code,Title) VALUES
    (N'COMMERCE_PRODUCT_VIEW', N'مشاهده کالا'),
    (N'COMMERCE_PRODUCT_CREATE', N'ثبت کالا'),
    (N'COMMERCE_PRODUCT_EDIT', N'ویرایش کالا'),
    (N'COMMERCE_PRODUCT_FILE_DELETE', N'حذف ضمیمه کالا'),
    (N'COMMERCE_PRODUCT_MANAGE_SHOP', N'مدیریت نمایش کالا در فروشگاه');

DECLARE @Existing int = (SELECT COUNT(*) FROM @Codes c JOIN dbo.Permissions p ON p.PermissionCode=c.Code);
IF @Existing NOT IN (0,5) THROW 51641, 'Partial commerce product permission configuration.', 1;

IF @Existing=0
BEGIN
    DECLARE @LegacyRoles table (RoleID int PRIMARY KEY);
    INSERT @LegacyRoles
    SELECT DISTINCT rm.RoleID FROM dbo.RoleMenus rm
    JOIN dbo.Menu m ON m.MenuID=rm.MenuID
    WHERE rm.IsActive=1 AND rm.CanView=1 AND m.IsActive=1 AND m.IsVisible=1
      AND TRIM('/' FROM m.Url) COLLATE Latin1_General_100_BIN2=N'commerce/products';

    INSERT dbo.Permissions (PermissionCode,PermissionName,PermissionGroup,IsActive)
    SELECT Code,Title,N'COMMERCE',1 FROM @Codes;

    INSERT dbo.RolePermissions (RoleID,PermissionID,CanAccess,IsActive)
    SELECT r.RoleID,p.PermissionID,1,1 FROM @LegacyRoles r CROSS JOIN @Codes c
    JOIN dbo.Permissions p ON p.PermissionCode=c.Code;
END;
GO
CREATE OR ALTER FUNCTION dbo.fn_CommerceProductHasAccess (@Actor int,@PermissionCode nvarchar(100))
RETURNS bit
AS
BEGIN
    IF EXISTS (
        SELECT 1 FROM dbo.Users u
        JOIN dbo.UserRoles ur ON ur.UserID=u.UserID AND ur.IsActive=1
        JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
        JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID AND rp.IsActive=1 AND rp.CanAccess=1
        JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID AND p.IsActive=1
        WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0 AND p.PermissionCode=@PermissionCode
    )
    AND EXISTS (
        SELECT 1 FROM dbo.UserRoles ur
        JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
        JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
        JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
        WHERE ur.UserID=@Actor AND ur.IsActive=1
          AND TRIM('/' FROM m.Url) COLLATE Latin1_General_100_BIN2=N'commerce/products'
    ) RETURN 1;

    RETURN 0;
END;
GO
-- ساخت نسخه کامل
CREATE OR ALTER PROCEDURE dbo.sp_InsertRole
    @RoleName NVARCHAR(100),
    @Description NVARCHAR(500) = NULL,
    @CreateUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AllocationSavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
        DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_InsertRole';
        DECLARE @AllocationLock int;
        EXEC @AllocationLock = sys.sp_getapplock
            @Resource = @AllocationResource, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

        -- چک کردن تکراری نبودن نام نقش
        IF EXISTS (SELECT 1 FROM Roles WHERE RoleName = @RoleName)
        BEGIN
            SELECT
                0 AS Success,
                'نام نقش قبلاً ثبت شده است' AS Message,
                NULL AS RoleID,
                NULL AS RoleCode;
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- محاسبه کد بعدی (شروع از 101)
        DECLARE @NextCode INT;

        SELECT @NextCode = ISNULL(MAX(CAST(RoleCode AS INT)), 100) + 1
        FROM Roles
        WHERE ISNUMERIC(RoleCode) = 1;

        IF @NextCode < 101
            SET @NextCode = 101;

        -- درج نقش جدید
        INSERT INTO Roles (
            RowGuid,
            RoleCode,
            RoleName,
            Description,
            CreateDate,
            CreateUser,
            IsActive
        )
        VALUES (
            NEWID(),
            CAST(@NextCode AS NVARCHAR(50)),
            @RoleName,
            @Description,
            GETDATE(),
            @CreateUser,
            1
        );
        IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
        THROW;
    END CATCH;

    -- برگرداندن نتیجه موفق
    SELECT
        1 AS Success,
        'نقش با موفقیت ایجاد شد' AS Message,
        SCOPE_IDENTITY() AS RoleID,
        @NextCode AS RoleCode;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_UpdateRole
    @RoleID INT,
    @RoleName NVARCHAR(100),
    @Description NVARCHAR(500) = NULL,
    @ModifyUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AccessPolicySavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;


        -- چک کردن وجود نقش
        IF NOT EXISTS (SELECT 1 FROM Roles WHERE RoleID = @RoleID)
        BEGIN
            SELECT 
                0 AS Success,
                'نقش مورد نظر یافت نشد' AS Message;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- چک کردن تکراری نبودن نام
        IF EXISTS (
            SELECT 1 FROM Roles 
            WHERE RoleName = @RoleName AND RoleID <> @RoleID
        )
        BEGIN
            SELECT 
                0 AS Success,
                'این نام قبلاً برای نقش دیگری ثبت شده است' AS Message;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- به‌روزرسانی
        UPDATE Roles
        SET 
            RoleName = @RoleName,
            Description = @Description,
            ModifyDate = GETDATE(),
            ModifyUser = @ModifyUser
        WHERE RoleID = @RoleID;

        SELECT 
            1 AS Success,
            'نقش با موفقیت به‌روزرسانی شد' AS Message,
            @RoleID AS RoleID;
        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AccessPolicySavepoint;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_ToggleRoleActive
    @RoleID INT,
    @ModifyUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AccessPolicySavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;


        -- چک کردن وجود نقش
        IF NOT EXISTS (SELECT 1 FROM Roles WHERE RoleID = @RoleID)
        BEGIN
            SELECT 
                0 AS Success,
                'نقش مورد نظر یافت نشد' AS Message,
                NULL AS NewStatus;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- تغییر وضعیت (Toggle)
        UPDATE Roles
        SET 
            IsActive = CASE WHEN IsActive = 1 THEN 0 ELSE 1 END,
            ModifyDate = GETDATE(),
            ModifyUser = @ModifyUser
        WHERE RoleID = @RoleID;

        -- گرفتن وضعیت جدید
        DECLARE @NewStatus BIT;
        SELECT @NewStatus = IsActive FROM Roles WHERE RoleID = @RoleID;

        SELECT 
            1 AS Success,
            CASE 
                WHEN @NewStatus = 1 THEN 'نقش با موفقیت فعال شد'
                ELSE 'نقش با موفقیت غیرفعال شد'
            END AS Message,
            @NewStatus AS NewStatus;
        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AccessPolicySavepoint;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_InsertUserRole
    @UserID INT,
    @RoleID INT,
    @CreateUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AccessPolicySavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;


        -- جلوگیری از تکرار (اگر قبلاً این نقش رو داشت)
        IF EXISTS (
            SELECT 1 FROM UserRoles 
            WHERE UserID = @UserID 
              AND RoleID = @RoleID
        )
        BEGIN
            -- اگر وجود داشت ولی غیرفعال بود، فعالش کن
            UPDATE UserRoles 
            SET IsActive = 1,
                ModifyDate = GETDATE(),
                ModifyUser = @CreateUser
            WHERE UserID = @UserID 
              AND RoleID = @RoleID;

            SELECT 'UPDATED' AS Result;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- اضافه کردن نقش جدید به کاربر
        INSERT INTO UserRoles (
            UserID,
            RoleID,
            CreateDate,
            RowGuid,
            CreateUser,
            IsActive
        )
        VALUES (
            @UserID,
            @RoleID,
            GETDATE(),
            NEWID(),
            @CreateUser,
            1
        );

        SELECT 
            SCOPE_IDENTITY() AS UserRoleID,
            'INSERTED' AS Result;
        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AccessPolicySavepoint;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveUserRoles
    @UserID INT,
    @RoleIDs NVARCHAR(MAX),
    @ModifyUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AccessPolicySavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;


        -- چک کردن وجود کاربر
        IF NOT EXISTS (SELECT 1 FROM Users WHERE UserID = @UserID)
        BEGIN
            SELECT 
                0 AS Success,
                'کاربر مورد نظر یافت نشد' AS Message;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- تبدیل رشته کاما به جدول موقت
        DECLARE @SelectedRoles TABLE (RoleID INT);

        IF @RoleIDs IS NOT NULL AND LEN(@RoleIDs) > 0
        BEGIN
            INSERT INTO @SelectedRoles (RoleID)
            SELECT CAST(value AS INT)
            FROM STRING_SPLIT(@RoleIDs, ',')
            WHERE ISNUMERIC(value) = 1;
        END

        -- ابتدا همه نقش‌های فعلی این کاربر رو غیرفعال کن
        UPDATE UserRoles
        SET 
            IsActive = 0,
            ModifyDate = GETDATE(),
            ModifyUser = @ModifyUser
        WHERE UserID = @UserID
          AND IsActive = 1;

        -- برای نقش‌های انتخاب‌شده: اگر رکورد قبلی وجود داره، فعالش کن
        UPDATE ur
        SET 
            IsActive = 1,
            ModifyDate = GETDATE(),
            ModifyUser = @ModifyUser
        FROM UserRoles ur
        INNER JOIN @SelectedRoles s ON s.RoleID = ur.RoleID
        WHERE ur.UserID = @UserID;

        -- اگر رکورد قبلی وجود نداره، اضافه کن
        INSERT INTO UserRoles (
            UserID,
            RoleID,
            CreateDate,
            RowGuid,
            CreateUser,
            IsActive
        )
        SELECT 
            @UserID,
            s.RoleID,
            GETDATE(),
            NEWID(),
            @ModifyUser,
            1
        FROM @SelectedRoles s
        WHERE NOT EXISTS (
            SELECT 1 FROM UserRoles ur 
            WHERE ur.UserID = @UserID AND ur.RoleID = s.RoleID
        );

        -- تعداد نقش‌های فعال
        DECLARE @ActiveCount INT;
        SELECT @ActiveCount = COUNT(*) 
        FROM UserRoles 
        WHERE UserID = @UserID AND IsActive = 1;

        SELECT 
            1 AS Success,
            'نقش‌های کاربر با موفقیت به‌روزرسانی شد' AS Message,
            @ActiveCount AS ActiveRolesCount;
        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AccessPolicySavepoint;
        THROW;
    END CATCH;
END;
GO
-- ---------- ذخیره دسترسی‌های یک نقش (هم‌الگو با sp_SaveRoleMenus) ----------
CREATE OR ALTER PROCEDURE dbo.[sp_SaveRolePermissions]
    @RoleID        INT,
    @PermissionIDs NVARCHAR(MAX),
    @ModifyUser    INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AccessPolicySavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;


        IF NOT EXISTS (SELECT 1 FROM dbo.Roles WHERE RoleID = @RoleID)
        BEGIN
            SELECT 0 AS Success, N'نقش مورد نظر یافت نشد' AS Message;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        DECLARE @Selected TABLE (PermissionID INT);
        IF @PermissionIDs IS NOT NULL AND LEN(@PermissionIDs) > 0
        BEGIN
            INSERT INTO @Selected (PermissionID)
            SELECT CAST(value AS INT) FROM STRING_SPLIT(@PermissionIDs, ',') WHERE ISNUMERIC(value) = 1;
        END

        UPDATE dbo.RolePermissions
        SET CanAccess = 0, ModifyDate = SYSDATETIME(), ModifyUser = @ModifyUser
        WHERE RoleID = @RoleID AND IsActive = 1;

        UPDATE rp
        SET CanAccess = 1, IsActive = 1, ModifyDate = SYSDATETIME(), ModifyUser = @ModifyUser
        FROM dbo.RolePermissions rp
        INNER JOIN @Selected s ON s.PermissionID = rp.PermissionID
        WHERE rp.RoleID = @RoleID;

        INSERT INTO dbo.RolePermissions (RoleID, PermissionID, CanAccess, CreateDate, RowGuid, IsActive, CreateUser)
        SELECT @RoleID, s.PermissionID, 1, SYSDATETIME(), NEWID(), 1, @ModifyUser
        FROM @Selected s
        WHERE NOT EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleID = @RoleID AND rp.PermissionID = s.PermissionID);

        DECLARE @Cnt INT;
        SELECT @Cnt = COUNT(*) FROM dbo.RolePermissions WHERE RoleID = @RoleID AND IsActive = 1 AND CanAccess = 1;

        SELECT 1 AS Success, N'دسترسی‌های عملیاتی با موفقیت به‌روزرسانی شد' AS Message, @Cnt AS ActivePermissionsCount;
        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AccessPolicySavepoint;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveRoleUsers
    @RoleID INT,
    @UserIDs NVARCHAR(MAX),
    @ModifyUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AccessPolicySavepoint;
        DECLARE @AccessLock int;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Exclusive',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;


        IF NOT EXISTS (SELECT 1 FROM dbo.Roles WHERE RoleID = @RoleID)
        BEGIN
            SELECT 0 AS Success, N'نقش مورد نظر یافت نشد' AS Message;
            IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        DECLARE @Selected TABLE (UserID INT);
        IF @UserIDs IS NOT NULL AND LEN(@UserIDs) > 0
        BEGIN
            INSERT INTO @Selected (UserID)
            SELECT CAST(value AS INT) FROM STRING_SPLIT(@UserIDs, ',') WHERE ISNUMERIC(value) = 1;
        END


            UPDATE dbo.UserRoles
            SET IsActive = 0, ModifyDate = GETDATE(), ModifyUser = @ModifyUser
            WHERE RoleID = @RoleID AND IsActive = 1;

            UPDATE ur
            SET IsActive = 1, ModifyDate = GETDATE(), ModifyUser = @ModifyUser
            FROM dbo.UserRoles ur
            INNER JOIN @Selected s ON s.UserID = ur.UserID
            WHERE ur.RoleID = @RoleID;

            INSERT INTO dbo.UserRoles (UserID, RoleID, CreateDate, RowGuid, CreateUser, IsActive)
            SELECT s.UserID, @RoleID, GETDATE(), NEWID(), @ModifyUser, 1
            FROM @Selected s
            WHERE NOT EXISTS (
                SELECT 1 FROM dbo.UserRoles ur WHERE ur.RoleID = @RoleID AND ur.UserID = s.UserID
            );


        DECLARE @ActiveCount INT;
        SELECT @ActiveCount = COUNT(*) FROM dbo.UserRoles WHERE RoleID = @RoleID AND IsActive = 1;

        SELECT 1 AS Success, N'کاربرانِ این نقش با موفقیت به‌روزرسانی شد' AS Message, @ActiveCount AS ActiveUsersCount;
        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AccessPolicySavepoint;
        SELECT 0 AS Success, N'خطا در ذخیره: ' + ERROR_MESSAGE() AS Message;
        RETURN;
    END CATCH;
END;
GO
-- ---------- لیست کدهای دسترسی یک کاربر ----------
CREATE OR ALTER PROCEDURE dbo.[sp_GetUserPermissions]
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @OwnAccessTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @AccessLock int;
    BEGIN TRY
        IF @OwnAccessTransaction = 1 BEGIN TRANSACTION;
        EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;

        SELECT DISTINCT p.PermissionCode, p.PermissionName, p.PermissionGroup
        FROM dbo.RolePermissions rp
        INNER JOIN dbo.Permissions p ON p.PermissionID = rp.PermissionID
        INNER JOIN dbo.UserRoles ur WITH (FORCESEEK (UQ_UserRole (UserID))) ON ur.RoleID = rp.RoleID
        INNER JOIN dbo.Roles r ON r.RoleID = ur.RoleID
        WHERE ur.UserID = @UserID
          AND p.IsActive = 1
          AND rp.IsActive = 1
          AND rp.CanAccess = 1
          AND ur.IsActive = 1
          AND r.IsActive = 1;

        IF @OwnAccessTransaction = 1 COMMIT TRANSACTION;
        ELSE EXEC sys.sp_releaseapplock @Resource=N'Raga360:AccessPolicy', @LockOwner='Transaction';
    END TRY
    BEGIN CATCH
        IF @OwnAccessTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 AND @AccessLock >= 0
            EXEC sys.sp_releaseapplock @Resource=N'Raga360:AccessPolicy', @LockOwner='Transaction';
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RequireCommerceGiftPermission @Actor int,@Code nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID
 JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID
 JOIN dbo.Users u ON u.UserID=ur.UserID
 WHERE ur.UserID=@Actor AND p.PermissionCode=@Code AND u.IsActive=1 AND ur.IsActive=1 AND r.IsActive=1 AND rp.IsActive=1 AND rp.CanAccess=1 AND p.IsActive=1)
  THROW 51270,'Gift permission denied.',1;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RequireCommerceDiscountPermission @Actor int,@Code nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID
 JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID
 JOIN dbo.Users u ON u.UserID=ur.UserID
 WHERE ur.UserID=@Actor AND p.PermissionCode=@Code AND u.IsActive=1 AND ur.IsActive=1 AND r.IsActive=1 AND rp.IsActive=1 AND rp.CanAccess=1 AND p.IsActive=1)
  THROW 51280,'Gift permission denied.',1;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceProduct
    @ProductID int,@Party int,@Code nvarchar(80),@Name nvarchar(200),@ShortName nvarchar(100),@Barcode nvarchar(100),
    @Description nvarchar(2000),@PartyBrand int,@Category int,@Active bit,@Actor int,@MinimumPurchaseQuantity int=NULL,@SetMinimum bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @PermissionCode nvarchar(100) = CASE WHEN @ProductID IS NULL THEN N'COMMERCE_PRODUCT_CREATE' ELSE N'COMMERCE_PRODUCT_EDIT' END;
    DECLARE @AccessLock int;
    EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
        @LockOwner='Transaction', @LockTimeout=10000;
    IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
    IF dbo.fn_CommerceProductHasAccess(@Actor,@PermissionCode)=0
        THROW 51177,'Commerce product permission denied.',1;
    SET @Code=TRIM(@Code);
    SET @Name=TRIM(@Name);
    IF NULLIF(@Code,N'') IS NULL OR NULLIF(@Name,N'') IS NULL THROW 51170,'Required fields.',1;
    IF @MinimumPurchaseQuantity<=0 THROW 51170,'Invalid minimum purchase quantity.',1;
    IF @ProductID IS NULL AND @PartyBrand IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND CommercialRole='SALES_AGENT')
        BEGIN
            COMMIT;
            SELECT 0 AS Success, N'نماینده فروش نمی‌تواند تأمین‌کننده کالای بدون برند باشد.' AS Message;
            RETURN;
        END;
    IF @ProductID IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND IsActive=1)
        THROW 51171,'Invalid supplier.',1;
    IF @ProductID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party)
        THROW 51171,'Supplier cannot be changed.',1;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1)
        THROW 51172,'Invalid brand.',1;
    IF @Category IS NOT NULL AND (
        NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=@Category AND IsActive=1)
        OR (@PartyBrand IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories WITH(HOLDLOCK)
                    WHERE PartyBrandID=@PartyBrand AND ProductCategoryID=@Category AND IsActive=1)))
        THROW 51172,'Invalid category.',1;
    IF @ProductID IS NULL
    BEGIN
        INSERT dbo.CommerceProducts(SupplierPartyID,ProductCode,Name,ShortName,Barcode,Description,PartyBrandID,ProductCategoryID,IsActive,CreatedBy,CreatedAt,MinimumPurchaseQuantity)
        VALUES (@Party,@Code,@Name,@ShortName,@Barcode,@Description,@PartyBrand,@Category,@Active,@Actor,SYSDATETIME(),@MinimumPurchaseQuantity);
        SET @ProductID=CONVERT(int,SCOPE_IDENTITY());
        INSERT dbo.CommerceProductPackagingLevels(ProductID,Position,PackagingTypeID,Factor,CanOrder)
        SELECT @ProductID,0,PackagingTypeID,1,1 FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
        IF @@ROWCOUNT<>1 THROW 51173,'Base unit is missing.',1;
    END
    ELSE
        UPDATE dbo.CommerceProducts SET ProductCode=@Code,Name=@Name,ShortName=@ShortName,Barcode=@Barcode,Description=@Description,
            PartyBrandID=@PartyBrand,ProductCategoryID=@Category,IsActive=@Active,MinimumPurchaseQuantity=CASE WHEN @SetMinimum=1 THEN @MinimumPurchaseQuantity ELSE MinimumPurchaseQuantity END,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME()
        WHERE ProductID=@ProductID;
    COMMIT;
    SELECT @ProductID ProductID;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceProductPackaging
    @ProductID int,@TemplateID int,@Replace bit,@Orderable nvarchar(max),@Actor int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @AccessLock int;
    EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
        @LockOwner='Transaction', @LockTimeout=10000;
    IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
    IF dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_EDIT')=0
        THROW 51177,'Commerce product permission denied.',1;
    IF ISNULL(ISJSON(@Orderable,ARRAY),0)<>1 THROW 51173,'Invalid orderable levels.',1;
    IF NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID)
        THROW 51174,'Product not found.',1;
    DECLARE @Levels TABLE(Position int PRIMARY KEY, PackagingTypeID int, Factor int);
    IF @Replace=0
        INSERT @Levels SELECT Position,PackagingTypeID,Factor FROM dbo.CommerceProductPackagingLevels WHERE ProductID=@ProductID;
    ELSE IF @TemplateID IS NULL
        INSERT @Levels SELECT 0,PackagingTypeID,1 FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.PackagingTemplates WITH(UPDLOCK,HOLDLOCK) WHERE TemplateID=@TemplateID AND IsActive=1)
            THROW 51173,'Invalid packaging template.',1;
        INSERT @Levels SELECT Position,PackagingTypeID,Factor FROM dbo.PackagingTemplateLevels WHERE TemplateID=@TemplateID;
        UPDATE dbo.PackagingTemplates SET FirstUsedAt=SYSDATETIME(),FirstUsedBy=@Actor
        WHERE TemplateID=@TemplateID AND FirstUsedAt IS NULL;
    END;
    IF NOT EXISTS (SELECT 1 FROM @Levels l JOIN dbo.PackagingTypes t ON t.PackagingTypeID=l.PackagingTypeID
                   WHERE l.Position=0 AND l.Factor=1 AND t.IsBase=1)
        OR EXISTS (SELECT 1 FROM OPENJSON(@Orderable) j WHERE j.type<>2 OR NOT EXISTS (SELECT 1 FROM @Levels l WHERE l.Position=TRY_CONVERT(int,j.value)))
        THROW 51173,'Invalid packaging levels.',1;
    DELETE FROM dbo.CommerceProductPackagingLevels WHERE ProductID=@ProductID;
    INSERT dbo.CommerceProductPackagingLevels(ProductID,Position,PackagingTypeID,Factor,CanOrder)
    SELECT @ProductID,l.Position,l.PackagingTypeID,l.Factor,
        CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(@Orderable) j WHERE TRY_CONVERT(int,j.value)=l.Position) THEN 1 ELSE 0 END
    FROM @Levels l;
    UPDATE dbo.CommerceProducts SET TemplateID=CASE WHEN @Replace=1 THEN @TemplateID ELSE TemplateID END,
        UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE ProductID=@ProductID;
    COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceProductFile
    @ProductID int,@Action varchar(12),@Actor int,@FileID int=NULL,@IsImage bit=NULL,
    @OriginalName nvarchar(255)=NULL,@StorageKey varchar(180)=NULL,@Mime varchar(120)=NULL,@Size int=NULL,@Images nvarchar(max)=NULL,@Primary int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @PermissionCode nvarchar(100) = CASE WHEN @Action='delete' THEN N'COMMERCE_PRODUCT_FILE_DELETE' ELSE N'COMMERCE_PRODUCT_EDIT' END;
    DECLARE @AccessLock int;
    EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
        @LockOwner='Transaction', @LockTimeout=10000;
    IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
    IF dbo.fn_CommerceProductHasAccess(@Actor,@PermissionCode)=0
        THROW 51177,'Commerce product permission denied.',1;
    IF NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID)
        THROW 51174,'Product not found.',1;
    DECLARE @Removed varchar(180);
    IF @Action='add'
    BEGIN
        DECLARE @Count int=(SELECT COUNT(*) FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND IsImage=1);
        IF @IsImage=1 AND @Count>=10 THROW 51175,'Too many images.',1;
        INSERT dbo.CommerceProductFiles(ProductID,IsImage,IsPrimary,SortOrder,OriginalName,StorageKey,MimeType,SizeBytes,CreatedBy)
        VALUES (@ProductID,@IsImage,IIF(@IsImage=1 AND @Count=0,1,0),IIF(@IsImage=1,@Count+1,0),@OriginalName,@StorageKey,@Mime,@Size,@Actor);
    END
    ELSE IF @Action='delete'
    BEGIN
        DECLARE @WasPrimary bit;
        SELECT @Removed=StorageKey,@WasPrimary=IsPrimary FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND FileID=@FileID;
        IF @Removed IS NULL THROW 51174,'File not found.',1;
        DELETE FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND FileID=@FileID;
        IF @WasPrimary=1
            UPDATE dbo.CommerceProductFiles SET IsPrimary=1 WHERE FileID=(SELECT TOP(1) FileID FROM dbo.CommerceProductFiles
                WHERE ProductID=@ProductID AND IsImage=1 ORDER BY SortOrder,FileID);
        ;WITH Images AS (SELECT SortOrder,ROW_NUMBER() OVER(ORDER BY SortOrder,FileID) Position FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND IsImage=1)
        UPDATE Images SET SortOrder=Position;
    END
    ELSE IF @Action='images'
    BEGIN
        IF ISNULL(ISJSON(@Images,ARRAY),0)<>1 THROW 51175,'Invalid image order.',1;
        DECLARE @Orders TABLE(FileID int PRIMARY KEY,Position int);
        INSERT @Orders SELECT TRY_CONVERT(int,value),CONVERT(int,[key])+1 FROM OPENJSON(@Images);
        IF @Primary IS NULL OR NOT EXISTS (SELECT 1 FROM @Orders WHERE FileID=@Primary)
          OR (SELECT COUNT(*) FROM @Orders)<>(SELECT COUNT(*) FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND IsImage=1)
          OR EXISTS (SELECT 1 FROM @Orders o WHERE NOT EXISTS (SELECT 1 FROM dbo.CommerceProductFiles f WHERE f.ProductID=@ProductID AND f.FileID=o.FileID AND f.IsImage=1))
            THROW 51175,'Invalid image order.',1;
        UPDATE dbo.CommerceProductFiles SET IsPrimary=0 WHERE ProductID=@ProductID AND IsPrimary=1;
        UPDATE f SET SortOrder=o.Position,IsPrimary=IIF(f.FileID=@Primary,1,0)
        FROM dbo.CommerceProductFiles f JOIN @Orders o ON o.FileID=f.FileID WHERE f.ProductID=@ProductID;
    END
    ELSE THROW 51175,'Invalid file action.',1;
    UPDATE dbo.CommerceProducts SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE ProductID=@ProductID;
    COMMIT;
    SELECT @Removed StorageKey;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceProductShopVisibility
 @ProductID int,@Featured bit,@Recent bit,@ExpectedFeatured bit,@ExpectedRecent bit,@Actor int
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 BEGIN TRAN;
    DECLARE @AccessLock int;
    EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
        @LockOwner='Transaction', @LockTimeout=10000;
    IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
    IF dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_MANAGE_SHOP')=0
        THROW 51177,'Commerce product permission denied.',1;
 UPDATE dbo.CommerceProducts SET ShowInShopFeatured=@Featured,ShowInShopRecent=@Recent,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor
 WHERE ProductID=@ProductID AND ShowInShopFeatured=@ExpectedFeatured AND ShowInShopRecent=@ExpectedRecent;
 DECLARE @Applied int=@@ROWCOUNT;
 COMMIT;
 SELECT @Applied AS Applied;
END;
