-- Patch 258: optional, per-file descriptions for messages, comments and product files.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF COL_LENGTH('dbo.MessageAttachments', 'Description') IS NULL
    ALTER TABLE dbo.MessageAttachments ADD Description nvarchar(1000) NULL;
IF COL_LENGTH('dbo.MessageCommentAttachments', 'Description') IS NULL
    ALTER TABLE dbo.MessageCommentAttachments ADD Description nvarchar(1000) NULL;
IF COL_LENGTH('dbo.CommerceProductFiles', 'Description') IS NULL
    ALTER TABLE dbo.CommerceProductFiles ADD Description nvarchar(1000) NULL;
IF (SELECT COUNT(*) FROM sys.columns
    WHERE name = N'Description' AND system_type_id = TYPE_ID(N'nvarchar') AND max_length = 2000 AND is_nullable = 1
      AND object_id IN (OBJECT_ID(N'dbo.MessageAttachments'), OBJECT_ID(N'dbo.MessageCommentAttachments'), OBJECT_ID(N'dbo.CommerceProductFiles'))) <> 3
    THROW 51258, 'Unexpected attachment description column definition.', 1;
GO

ALTER PROCEDURE dbo.sp_InsertMessageAttachment
    @MessageID     INT,
    @FileName      NVARCHAR(255),
    @FileExtension NVARCHAR(20)  = NULL,
    @FileSize      BIGINT,
    @FilePath      NVARCHAR(1000),
    @CreateUser    INT,
    @Description nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Success BIT           = 0;
    DECLARE @Message NVARCHAR(500) = N'';

    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.Messages WHERE MessageID = @MessageID)
        BEGIN
            SELECT 0 AS Success, N'پیام مورد نظر یافت نشد.' AS Message;
            RETURN;
        END

        IF NULLIF(@FileName, N'') IS NULL OR NULLIF(@FilePath, N'') IS NULL
        BEGIN
            SELECT 0 AS Success, N'نام و مسیر فایل الزامی است.' AS Message;
            RETURN;
        END

        INSERT INTO dbo.MessageAttachments
        (
            RowGuid, MessageID, FileName, FileExtension, FileSize, FilePath,
            CreateDate, CreateUser, Description
        )
        VALUES
        (
            NEWID(), @MessageID, @FileName, @FileExtension, @FileSize, @FilePath,
            GETDATE(), @CreateUser, NULLIF(TRIM(@Description), N'')
        );

        SET @Success = 1;
        SET @Message = N'ضمیمه با موفقیت ثبت شد.';
    END TRY
    BEGIN CATCH
        SET @Message = N'خطا در ثبت ضمیمه: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message;
END
GO

ALTER PROCEDURE dbo.sp_InsertMessageCommentAttachment
    @MessageCommentID INT,
    @FileName         NVARCHAR(255),
    @FileExtension    NVARCHAR(20)  = NULL,
    @FileSize         BIGINT,
    @FilePath         NVARCHAR(1000),
    @CreateUser       INT,
    @Description nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Success BIT           = 0;
    DECLARE @Message NVARCHAR(500) = N'';

    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.MessageComments WHERE MessageCommentID = @MessageCommentID)
        BEGIN
            SELECT 0 AS Success, N'توضیح مورد نظر یافت نشد.' AS Message;
            RETURN;
        END

        IF NULLIF(@FileName, N'') IS NULL OR NULLIF(@FilePath, N'') IS NULL
        BEGIN
            SELECT 0 AS Success, N'نام و مسیر فایل الزامی است.' AS Message;
            RETURN;
        END

        INSERT INTO dbo.MessageCommentAttachments
        (
            RowGuid, MessageCommentID, FileName, FileExtension, FileSize, FilePath,
            CreateDate, CreateUser, Description
        )
        VALUES
        (
            NEWID(), @MessageCommentID, @FileName, @FileExtension, @FileSize, @FilePath,
            GETDATE(), @CreateUser, NULLIF(TRIM(@Description), N'')
        );

        SET @Success = 1;
        SET @Message = N'ضمیمه با موفقیت ثبت شد.';
    END TRY
    BEGIN CATCH
        SET @Message = N'خطا در ثبت ضمیمه: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message;
END
GO

ALTER PROCEDURE dbo.sp_GetMessageAttachmentsList
    @MessageID INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        MA.MessageAttachmentID,
        MA.FileName,
        MA.FileExtension,
        MA.FileSize,
        MA.FilePath,
        MA.CreateDate,
        MA.CreateUser,
        LTRIM(CONCAT(U.FirstName, N' ', U.LastName)) AS CreateUserName,
        MA.Description
    FROM dbo.MessageAttachments MA
    LEFT JOIN dbo.Users U ON U.UserID = MA.CreateUser
    WHERE MA.MessageID = @MessageID
    ORDER BY MA.MessageAttachmentID;
END
GO

ALTER PROCEDURE dbo.sp_GetMessageCommentAttachments
    @MessageCommentID INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        MCA.MessageCommentAttachmentID,
        MCA.MessageCommentID,
        MCA.FileName,
        MCA.FileExtension,
        MCA.FileSize,
        MCA.FilePath,
        MCA.CreateDate,
        MCA.CreateUser,
        LTRIM(CONCAT(U.FirstName, N' ', U.LastName)) AS CreateUserName,
        MCA.Description
    FROM dbo.MessageCommentAttachments MCA
    LEFT JOIN dbo.Users U ON U.UserID = MCA.CreateUser
    WHERE MCA.MessageCommentID = @MessageCommentID
    ORDER BY MCA.MessageCommentAttachmentID;
END
GO

ALTER PROCEDURE dbo.sp_GetMessageCommentAttachmentsBatch
    @Ids nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        MCA.MessageCommentAttachmentID,
        MCA.MessageCommentID,
        MCA.FileName,
        MCA.FileExtension,
        MCA.FileSize,
        MCA.FilePath,
        MCA.CreateDate,
        MCA.CreateUser,
        LTRIM(CONCAT(U.FirstName, N' ', U.LastName)) AS CreateUserName,
        MCA.Description
    FROM dbo.MessageCommentAttachments MCA
    LEFT JOIN dbo.Users U ON U.UserID = MCA.CreateUser
    WHERE MCA.MessageCommentID IN (SELECT TRY_CONVERT(int, [value]) FROM OPENJSON(@Ids))
    ORDER BY MCA.MessageCommentAttachmentID;
END
GO

ALTER PROCEDURE dbo.sp_SaveCommerceProductFile
    @ProductID int,@Action varchar(12),@Actor int,@FileID int=NULL,@IsImage bit=NULL,
    @OriginalName nvarchar(255)=NULL,@StorageKey varchar(180)=NULL,@Mime varchar(120)=NULL,@Size int=NULL,@Images nvarchar(max)=NULL,@Primary int=NULL,
    @Description nvarchar(1000)=NULL, @ExpectedDescription nvarchar(1000)=NULL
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
        INSERT dbo.CommerceProductFiles(ProductID,IsImage,IsPrimary,SortOrder,OriginalName,StorageKey,MimeType,SizeBytes,CreatedBy,Description)
        VALUES (@ProductID,@IsImage,IIF(@IsImage=1 AND @Count=0,1,0),IIF(@IsImage=1,@Count+1,0),@OriginalName,@StorageKey,@Mime,@Size,@Actor,NULLIF(TRIM(@Description), N''));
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
    ELSE IF @Action='description'
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND FileID=@FileID)
            THROW 51174,'File not found.',1;
        UPDATE dbo.CommerceProductFiles
        SET Description=NULLIF(TRIM(@Description), N'')
        WHERE ProductID=@ProductID AND FileID=@FileID
          AND ((Description=@ExpectedDescription) OR (Description IS NULL AND @ExpectedDescription IS NULL));
        IF @@ROWCOUNT=0 THROW 51258,'File description changed.',1;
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

ALTER PROCEDURE dbo.sp_GetCommerceProductFiles @ProductID int,@FileID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT FileID, ProductID, IsImage, IsPrimary, SortOrder, OriginalName, StorageKey,
           MimeType, SizeBytes, CreatedBy, CreatedAt, Description
    FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND (@FileID IS NULL OR FileID=@FileID)
    ORDER BY IsImage DESC,SortOrder,FileID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_UpdateMessageAttachmentDescription
    @MessageID int,
    @AttachmentID int,
    @UserID int,
    @Description nvarchar(1000) = NULL,
    @ExpectedDescription nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Access table (Revision varchar(20), NotificationID varchar(20));
    INSERT @Access EXEC dbo.sp_GetPersonalCartableMessageState @UserID, @MessageID;
    IF NOT EXISTS (SELECT 1 FROM @Access) OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
    BEGIN SELECT 0 AS Updated; RETURN; END;

    UPDATE a SET Description = NULLIF(TRIM(@Description), N'')
    FROM dbo.MessageAttachments a
    WHERE a.MessageID = @MessageID AND a.MessageAttachmentID = @AttachmentID AND a.CreateUser = @UserID
      AND ((a.Description = @ExpectedDescription) OR (a.Description IS NULL AND @ExpectedDescription IS NULL));
    SELECT @@ROWCOUNT AS Updated;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_UpdateMessageCommentAttachmentDescription
    @MessageID int,
    @CommentID int,
    @AttachmentID int,
    @UserID int,
    @Description nvarchar(1000) = NULL,
    @ExpectedDescription nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Access table (Revision varchar(20), NotificationID varchar(20));
    INSERT @Access EXEC dbo.sp_GetPersonalCartableMessageState @UserID, @MessageID;
    IF NOT EXISTS (SELECT 1 FROM @Access) OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
    BEGIN SELECT 0 AS Updated; RETURN; END;

    UPDATE a SET Description = NULLIF(TRIM(@Description), N'')
    FROM dbo.MessageCommentAttachments a
    INNER JOIN dbo.MessageComments c ON c.MessageCommentID = a.MessageCommentID
    WHERE c.MessageID = @MessageID AND c.MessageCommentID = @CommentID AND a.MessageCommentAttachmentID = @AttachmentID AND a.CreateUser = @UserID
      AND ((a.Description = @ExpectedDescription) OR (a.Description IS NULL AND @ExpectedDescription IS NULL));
    SELECT @@ROWCOUNT AS Updated;
END;
GO
