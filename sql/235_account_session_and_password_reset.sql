-- Deploy with the password/session application changes.
-- Session version zero remains valid for existing, unchanged accounts.
-- Existing password hashes, account states and permission assignments are preserved.
IF COL_LENGTH('dbo.Users', 'MustChangePassword') IS NULL
    ALTER TABLE dbo.Users ADD MustChangePassword bit NOT NULL
        CONSTRAINT DF_Users_MustChangePassword DEFAULT (0);

IF COL_LENGTH('dbo.Users', 'SessionVersion') IS NULL
    ALTER TABLE dbo.Users ADD SessionVersion bigint NOT NULL
        CONSTRAINT DF_Users_SessionVersion DEFAULT (0);
GO
CREATE OR ALTER PROCEDURE dbo.sp_ResetUserPassword
    @UserID int,
    @PasswordHash nvarchar(255),
    @ModifyUser int
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(@PasswordHash, N'') IS NULL
    BEGIN
        SELECT 0 AS Success, N'هش رمز موقت نامعتبر است.' AS Message;
        RETURN;
    END;

    UPDATE dbo.Users
    SET PasswordHash = @PasswordHash,
        MustChangePassword = 1,
        SessionVersion = SessionVersion + 1,
        RememberToken = NULL,
        IsLocked = 0,
        FailedLoginCount = 0,
        ModifyDate = GETDATE(),
        ModifyUser = @ModifyUser
    WHERE UserID = @UserID;

    IF @@ROWCOUNT = 0
        SELECT 0 AS Success, N'کاربر مورد نظر یافت نشد.' AS Message;
    ELSE
        SELECT 1 AS Success, N'رمز موقت اختصاصی ایجاد شد.' AS Message;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_ChangeUserPassword
    @UserID int,
    @NewPasswordHash nvarchar(255),
    @ModifyUser int = NULL,
    @ExpectedPasswordHash nvarchar(255) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Updated table (SessionVersion bigint NOT NULL);
    UPDATE dbo.Users
    SET PasswordHash = @NewPasswordHash,
        MustChangePassword = 0,
        SessionVersion = SessionVersion + 1,
        RememberToken = NULL,
        ModifyDate = GETDATE(),
        ModifyUser = @ModifyUser
    OUTPUT inserted.SessionVersion INTO @Updated (SessionVersion)
    WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0
      AND NULLIF(@NewPasswordHash, N'') IS NOT NULL
      AND CONVERT(varbinary(510), PasswordHash) = CONVERT(varbinary(510), @ExpectedPasswordHash);

    IF @@ROWCOUNT = 0
        SELECT 0 AS Success, N'تغییر رمز انجام نشد. دوباره وارد شوید و تلاش کنید.' AS Message;
    ELSE
        SELECT 1 AS Success, N'کلمه عبور با موفقیت تغییر یافت.' AS Message, SessionVersion FROM @Updated;
END;
