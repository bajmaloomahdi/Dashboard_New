-- Return the file displaced by the actual write, including under concurrency.
-- @SetLogo = 1 → LogoPath/LogoMimeType با مقدارِ داده‌شده جایگزین می‌شوند (NULL = حذفِ لوگو)؛ @SetLogo = 0 → لوگو دست نمی‌خورد.
-- OldLogoPath برمی‌گردد تا لایهٔ PHP فایلِ قبلی را فقط بعد از ذخیرهٔ موفق حذف کند.
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveBrand
    @BrandID      INT           = NULL,
    @Name         NVARCHAR(200),
    @Description  NVARCHAR(MAX) = NULL,
    @UserID       INT,
    @SetLogo      BIT           = 0,
    @LogoPath     NVARCHAR(500) = NULL,
    @LogoMimeType NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @Name = LTRIM(RTRIM(@Name));
    IF NULLIF(@Name, N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ برند الزامی است.' AS Message; RETURN; END
    IF EXISTS (SELECT 1 FROM dbo.CrmBrands WHERE Name = @Name AND BrandID <> ISNULL(@BrandID, 0))
    BEGIN SELECT 0 AS Success, N'برندی با این نام قبلاً ثبت شده است.' AS Message; RETURN; END
    IF @SetLogo = 1 AND ((@LogoPath IS NULL AND @LogoMimeType IS NOT NULL) OR (@LogoPath IS NOT NULL AND @LogoMimeType IS NULL))
    BEGIN SELECT 0 AS Success, N'اطلاعاتِ لوگو ناقص است.' AS Message; RETURN; END

    IF @BrandID IS NULL
    BEGIN
        INSERT INTO dbo.CrmBrands (Name, Description, LogoPath, LogoMimeType, IsActive, Date_InsertFirst, UserID_InsertFirst)
        VALUES (@Name, @Description,
                CASE WHEN @SetLogo = 1 THEN @LogoPath END, CASE WHEN @SetLogo = 1 THEN @LogoMimeType END,
                1, SYSDATETIME(), @UserID);

        SELECT 1 AS Success, N'برند ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS BrandID, CAST(NULL AS NVARCHAR(500)) AS OldLogoPath;
    END
    ELSE
    BEGIN
        DECLARE @Previous TABLE (LogoPath nvarchar(500));

        UPDATE dbo.CrmBrands
        SET Name = @Name, Description = @Description,
            LogoPath = CASE WHEN @SetLogo = 1 THEN @LogoPath ELSE LogoPath END,
            LogoMimeType = CASE WHEN @SetLogo = 1 THEN @LogoMimeType ELSE LogoMimeType END,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        OUTPUT deleted.LogoPath INTO @Previous
        WHERE BrandID = @BrandID;

        IF @@ROWCOUNT = 0
        BEGIN SELECT 0 AS Success, N'برند یافت نشد.' AS Message; RETURN; END

        DECLARE @OldLogoPath nvarchar(500) = (SELECT LogoPath FROM @Previous);
        SELECT 1 AS Success, N'برند ویرایش شد.' AS Message, @BrandID AS BrandID,
               CASE WHEN @SetLogo = 1 THEN @OldLogoPath END AS OldLogoPath;
    END
END
GO

-- حذفِ قطعیِ ردیف؛ FilePath برمی‌گردد تا لایهٔ PHP فایل را فقط بعد از حذفِ موفق پاک کند.
CREATE OR ALTER PROCEDURE dbo.sp_Crm_DeleteInteractionAttachment
    @InteractionAttachmentID INT,
    @UserID                  INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Deleted TABLE (InteractionID int, FilePath nvarchar(1000));

    DELETE dbo.CrmInteractionAttachments
    OUTPUT deleted.InteractionID, deleted.FilePath INTO @Deleted
    WHERE InteractionAttachmentID = @InteractionAttachmentID;
    IF @@ROWCOUNT = 0
    BEGIN SELECT 0 AS Success, N'پیوست یافت نشد.' AS Message; RETURN; END

    SELECT 1 AS Success, N'پیوست حذف شد.' AS Message, InteractionID, FilePath
    FROM @Deleted;
END
GO
