CREATE OR ALTER PROCEDURE dbo.sp_RequestAttachmentCleanup
    @UploadID uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Now datetime2(0) = SYSUTCDATETIME();

    UPDATE dbo.PendingAttachmentUploads
    SET CleanAfter = @Now
    WHERE UploadID = @UploadID AND CleanupOwner IS NULL AND CleanAfter > @Now;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ClaimAttachmentCleanupOne
    @Owner uniqueidentifier,
    @UploadID uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    SET LOCK_TIMEOUT 250;
    DECLARE @Now datetime2(0) = SYSUTCDATETIME();

    UPDATE dbo.PendingAttachmentUploads WITH (ROWLOCK)
    SET CleanupOwner = @Owner, CleanAfter = DATEADD(minute, 10, @Now)
    OUTPUT inserted.UploadID, inserted.DiskName, inserted.FilePath
    WHERE UploadID = @UploadID AND (CleanupOwner IS NULL OR CleanAfter <= @Now);
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ClaimAttachmentCleanup
    @Owner uniqueidentifier,
    @UploadID uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @UploadID IS NOT NULL
    BEGIN
        EXEC dbo.sp_ClaimAttachmentCleanupOne @Owner = @Owner, @UploadID = @UploadID;
        RETURN;
    END;

    DECLARE @Now datetime2(0) = SYSUTCDATETIME();
    ;WITH Candidates AS
    (
        SELECT TOP (50) UploadID, DiskName, FilePath, CleanAfter, CleanupOwner
        FROM dbo.PendingAttachmentUploads WITH (UPDLOCK, READPAST, READCOMMITTEDLOCK)
        WHERE CleanAfter <= @Now
        ORDER BY CleanAfter, UploadID
    )
    UPDATE Candidates
    SET CleanupOwner = @Owner, CleanAfter = DATEADD(minute, 10, @Now)
    OUTPUT inserted.UploadID, inserted.DiskName, inserted.FilePath;
END;
GO
