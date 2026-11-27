-- Persist a completed letter request in the same transaction as the letter.
IF OBJECT_ID(N'dbo.WorkflowLetterRequests', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.WorkflowLetterRequests
    (
        UserID int NOT NULL,
        RequestID uniqueidentifier NOT NULL,
        ResponseJson nvarchar(max) NOT NULL,
        CONSTRAINT PK_WorkflowLetterRequests PRIMARY KEY (UserID, RequestID),
        CONSTRAINT CK_WorkflowLetterRequests_Json CHECK (ISJSON(ResponseJson) = 1)
    );
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Wf_LetterRequest
    @UserID int,
    @RequestID uniqueidentifier,
    @ResponseJson nvarchar(max) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT = 0 THROW 51000, 'Letter requests require a transaction.', 1;

    DECLARE @Resource nvarchar(255) = CONCAT(N'Raga360:workflow-letter:', @UserID, N':', @RequestID);
    DECLARE @LockResult int;
    EXEC @LockResult = sys.sp_getapplock
        @Resource = @Resource, @LockMode = 'Exclusive',
        @LockOwner = 'Transaction', @LockTimeout = 15000;
    IF @LockResult < 0 THROW 51000, 'Could not lock letter request.', 1;

    IF @ResponseJson IS NULL
        SELECT ResponseJson FROM dbo.WorkflowLetterRequests
        WHERE UserID = @UserID AND RequestID = @RequestID;
    ELSE
        INSERT dbo.WorkflowLetterRequests(UserID, RequestID, ResponseJson)
        VALUES (@UserID, @RequestID, @ResponseJson);
END;
GO

IF COL_LENGTH(N'dbo.Reminders', N'PopupOwner') IS NULL
    ALTER TABLE dbo.Reminders ADD PopupOwner uniqueidentifier NULL,
        PopupDueAt datetime2(7) NULL, PopupLockedUntil datetime2(7) NULL;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ClaimReminderPopup
    @UserID int,
    @ReminderID int,
    @DueAt datetime2(7),
    @Owner uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Now datetime2(7) = SYSDATETIME();

    UPDATE dbo.Reminders
    SET PopupOwner = @Owner, PopupDueAt = @DueAt, PopupLockedUntil = DATEADD(second, 60, @Now)
    WHERE ReminderID = @ReminderID AND UserID = @UserID
      AND IsActive = 1 AND IsSent = 0
      AND COALESCE(SnoozedUntil, RemindAt) = @DueAt AND @DueAt <= @Now
      AND (PopupOwner = @Owner OR PopupLockedUntil <= @Now OR PopupOwner IS NULL OR PopupDueAt <> @DueAt);

    SELECT @@ROWCOUNT AS Claimed;
END;
GO
