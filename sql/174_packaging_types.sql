IF OBJECT_ID(N'dbo.PackagingTypes', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.PackagingTypes (
        PackagingTypeID int IDENTITY PRIMARY KEY,
        Name nvarchar(120) NOT NULL,
        Description nvarchar(500) NULL,
        IsActive bit NOT NULL DEFAULT 1,
        IsBase bit NOT NULL DEFAULT 0,
        CreatedAt datetime2(0) NOT NULL DEFAULT SYSDATETIME(),
        CreatedBy int NULL,
        UpdatedAt datetime2(0) NULL,
        UpdatedBy int NULL,
        CONSTRAINT UQ_PackagingTypes_Name UNIQUE (Name),
        CONSTRAINT CK_PackagingTypes_Base CHECK (
            (IsBase = 1 AND IsActive = 1 AND Name = N'عدد') OR (IsBase = 0 AND Name <> N'عدد')
        )
    );
END;
IF NOT EXISTS (SELECT 1 FROM dbo.PackagingTypes WHERE IsBase = 1)
    INSERT dbo.PackagingTypes (Name, IsBase) VALUES (N'عدد', 1);
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetPackagingTypes
    @Search nvarchar(120) = NULL, @IsActive bit = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT PackagingTypeID, Name, Description, IsActive, IsBase
    FROM dbo.PackagingTypes
    WHERE (@Search IS NULL OR CHARINDEX(@Search, Name) > 0)
      AND (@IsActive IS NULL OR IsActive = @IsActive)
    ORDER BY IsBase DESC, Name;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SavePackagingType
    @PackagingTypeID int = NULL, @Name nvarchar(120),
    @Description nvarchar(500) = NULL, @IsActive bit, @UserID int
AS
BEGIN
    SET NOCOUNT ON;
    SET @Name = NULLIF(TRIM(@Name), N'');
    SET @Description = NULLIF(TRIM(@Description), N'');
    IF @Name IS NULL OR @IsActive IS NULL
    BEGIN SELECT 0 AS Success, N'نام و وضعیت بسته‌بندی را مشخص کنید.' AS Message; RETURN; END;

    BEGIN TRY
        IF @PackagingTypeID IS NULL
        BEGIN
            IF @Name = N'عدد'
            BEGIN SELECT 0 AS Success, N'این نام قبلاً ثبت شده است.' AS Message; RETURN; END;
            INSERT dbo.PackagingTypes (Name, Description, IsActive, CreatedBy)
            VALUES (@Name, @Description, @IsActive, @UserID);
        END
        ELSE
        BEGIN
            UPDATE dbo.PackagingTypes
            SET Name = @Name, Description = @Description, IsActive = @IsActive,
                UpdatedAt = SYSDATETIME(), UpdatedBy = @UserID
            WHERE PackagingTypeID = @PackagingTypeID
              AND ((IsBase = 1 AND @Name = N'عدد' AND @IsActive = 1)
                   OR (IsBase = 0 AND @Name <> N'عدد'));
            IF @@ROWCOUNT = 0
            BEGIN SELECT 0 AS Success, N'رکورد پیدا نشد یا تغییر نام و وضعیت واحد پایه مجاز نیست.' AS Message; RETURN; END;
        END;
        SELECT 1 AS Success, N'نوع بسته‌بندی ذخیره شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() NOT IN (2601, 2627) THROW;
        SELECT 0 AS Success, N'این نام قبلاً ثبت شده است.' AS Message;
    END CATCH;
END
GO
