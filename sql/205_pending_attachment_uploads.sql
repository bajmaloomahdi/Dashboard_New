IF OBJECT_ID(N'dbo.PendingAttachmentUploads', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.PendingAttachmentUploads
    (
        UploadID uniqueidentifier NOT NULL PRIMARY KEY,
        DiskName varchar(10) NOT NULL CHECK (DiskName IN ('public', 'local')),
        FilePath nvarchar(400) NOT NULL UNIQUE,
        CleanAfter datetime2(0) NOT NULL,
        CleanupOwner uniqueidentifier NULL
    );
    CREATE INDEX IX_PendingAttachmentUploads_CleanAfter ON dbo.PendingAttachmentUploads(CleanAfter);
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_TrackAttachmentUpload
    @UploadID uniqueidentifier,
    @FilePath nvarchar(400),
    @DiskName varchar(10)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.PendingAttachmentUploads(UploadID, DiskName, FilePath, CleanAfter)
    VALUES (@UploadID, @DiskName, @FilePath, DATEADD(hour, 24, SYSUTCDATETIME()));
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CommitAttachmentUpload
    @UploadID uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT = 0 THROW 51000, 'An attachment requires a metadata transaction.', 1;
    DELETE dbo.PendingAttachmentUploads WHERE UploadID = @UploadID AND CleanupOwner IS NULL;
    IF @@ROWCOUNT = 0 THROW 51000, 'Attachment upload is no longer pending.', 1;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ClaimAttachmentCleanup
    @Owner uniqueidentifier,
    @UploadID uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Now datetime2(0) = SYSUTCDATETIME();
    ;WITH Candidates AS
    (
        SELECT TOP (50) UploadID, DiskName, FilePath, CleanAfter, CleanupOwner
        FROM dbo.PendingAttachmentUploads WITH (UPDLOCK, READPAST, READCOMMITTEDLOCK)
        WHERE (@UploadID IS NULL AND CleanAfter <= @Now)
           OR (@UploadID = UploadID AND (CleanupOwner IS NULL OR CleanAfter <= @Now))
        ORDER BY CleanAfter, UploadID
    )
    UPDATE Candidates
    SET CleanupOwner = @Owner, CleanAfter = DATEADD(minute, 10, @Now)
    OUTPUT inserted.UploadID, inserted.DiskName, inserted.FilePath;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CompleteAttachmentCleanup
    @Owner uniqueidentifier,
    @UploadID uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DELETE dbo.PendingAttachmentUploads WHERE UploadID = @UploadID AND CleanupOwner = @Owner;
END;
GO
