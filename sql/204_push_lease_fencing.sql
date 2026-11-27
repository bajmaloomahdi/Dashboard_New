-- Validate the owner and expiry under the same lock as each delivery change.
/* قبل از ارسال به یک دستگاه: ردیفِ ارسال «SENDING» ثبت (Commit) می‌شود. اگر پردازش بعد از پذیرش توسطِ سرویسِ Push و
   قبل از ثبتِ نتیجه متوقف شود، این ردیف SENDING می‌ماند و پس از انقضایِ Lease دوباره ارسال می‌شود (At-least-once). */
CREATE OR ALTER PROCEDURE dbo.sp_Push_BeginDelivery
    @PushOutboxID       BIGINT,
    @PushSubscriptionID INT,
    @Worker             NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    IF NOT EXISTS (
        SELECT 1 FROM dbo.PushOutbox WITH (UPDLOCK, HOLDLOCK)
        WHERE PushOutboxID = @PushOutboxID AND Status = 'SENDING'
          AND LockedBy = @Worker AND LockedUntil > SYSDATETIME()
    )
    BEGIN
        COMMIT;
        SELECT 0 AS Success, N'LEASE_LOST' AS Message;
        RETURN;
    END;

    UPDATE dbo.PushDeliveries WITH (UPDLOCK, HOLDLOCK)
    SET Status = 'SENDING', Attempts = Attempts + 1, LastAttemptAt = SYSDATETIME(), Date_LastUpdate = SYSDATETIME()
    WHERE PushOutboxID = @PushOutboxID AND PushSubscriptionID = @PushSubscriptionID AND Status NOT IN ('SENT', 'EXPIRED', 'FAILED');
    IF @@ROWCOUNT = 0 AND NOT EXISTS (SELECT 1 FROM dbo.PushDeliveries WHERE PushOutboxID = @PushOutboxID AND PushSubscriptionID = @PushSubscriptionID)
        INSERT INTO dbo.PushDeliveries (PushOutboxID, PushSubscriptionID, Status, Attempts, LastAttemptAt)
        VALUES (@PushOutboxID, @PushSubscriptionID, 'SENDING', 1, SYSDATETIME());
    COMMIT;
    IF EXISTS (SELECT 1 FROM dbo.PushDeliveries WHERE PushOutboxID = @PushOutboxID AND PushSubscriptionID = @PushSubscriptionID AND Status = 'SENDING')
        SELECT 1 AS Success, N'OK' AS Message;
    ELSE
        SELECT 0 AS Success, N'ALREADY_FINAL' AS Message;
END
GO

/* نتیجهٔ ارسال به یک دستگاه + وضعیتِ اشتراک (404/410 → غیرفعال؛ بقیهٔ دستگاه‌ها دست نمی‌خورند). */
CREATE OR ALTER PROCEDURE dbo.sp_Push_RecordDelivery
    @PushOutboxID       BIGINT,
    @PushSubscriptionID INT,
    @Worker             NVARCHAR(100),
    @Status             VARCHAR(20),   -- SENT / RETRY / FAILED / EXPIRED
    @HttpStatus         INT            = NULL,
    @Error              NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @Status NOT IN ('SENT', 'RETRY', 'FAILED', 'EXPIRED')
    BEGIN SELECT 0 AS Success, N'وضعیتِ نامعتبر.' AS Message; RETURN; END
    BEGIN TRAN;
    IF NOT EXISTS (
        SELECT 1 FROM dbo.PushOutbox WITH (UPDLOCK, HOLDLOCK)
        WHERE PushOutboxID = @PushOutboxID AND Status = 'SENDING'
          AND LockedBy = @Worker AND LockedUntil > SYSDATETIME()
    )
    BEGIN
        COMMIT;
        SELECT 0 AS Success, N'LEASE_LOST' AS Message;
        RETURN;
    END;


    UPDATE dbo.PushDeliveries
    SET Status = @Status, HttpStatus = @HttpStatus, LastError = LEFT(@Error, 1000),
        SentAt = CASE WHEN @Status = 'SENT' THEN SYSDATETIME() ELSE SentAt END, Date_LastUpdate = SYSDATETIME()
    WHERE PushOutboxID = @PushOutboxID AND PushSubscriptionID = @PushSubscriptionID;

    UPDATE dbo.PushSubscriptions
    SET LastSuccessAt = CASE WHEN @Status = 'SENT' THEN SYSDATETIME() ELSE LastSuccessAt END,
        FailureCount = CASE WHEN @Status = 'SENT' THEN 0 ELSE FailureCount + 1 END,
        LastFailureAt = CASE WHEN @Status = 'SENT' THEN LastFailureAt ELSE SYSDATETIME() END,
        LastError = CASE WHEN @Status = 'SENT' THEN NULL ELSE LEFT(@Error, 500) END,
        IsActive = CASE WHEN @Status = 'EXPIRED' THEN 0 ELSE IsActive END,
        DeactivatedAt = CASE WHEN @Status = 'EXPIRED' THEN SYSDATETIME() ELSE DeactivatedAt END,
        DeactivationReason = CASE WHEN @Status = 'EXPIRED' THEN N'EXPIRED' ELSE DeactivationReason END,
        Date_LastUpdate = SYSDATETIME()
    WHERE PushSubscriptionID = @PushSubscriptionID;
    COMMIT;
    SELECT 1 AS Success, N'OK' AS Message;
END
GO

/* پایانِ پردازشِ یک Outbox. فقط صاحبِ Lease می‌تواند آن را ببندد (نتیجهٔ پردازشگرِ دیرمانده نادیده گرفته می‌شود).
   @Outcome: RETRY (بازگشت به صف با تأخیر) / DONE (SENT اگر دستِ‌کم یک دستگاه پذیرفت، وگرنه FAILED) / یکی از وضعیت‌هایِ SKIPPED_*. */
CREATE OR ALTER PROCEDURE dbo.sp_Push_CompleteOutbox
    @PushOutboxID      BIGINT,
    @Worker            NVARCHAR(100),
    @Outcome           VARCHAR(30),
    @RetryAfterSeconds INT            = NULL,
    @Error             NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Now DATETIME2(0) = SYSDATETIME();
    DECLARE @Rows INT = 0;
    BEGIN TRAN;
    IF @Outcome = 'RETRY'
    BEGIN
        UPDATE dbo.PushOutbox
        SET Status = 'PENDING', NextAttemptAt = DATEADD(SECOND, ISNULL(@RetryAfterSeconds, 60), @Now),
            LockedBy = NULL, LockedUntil = NULL, LastError = LEFT(@Error, 1000), Date_LastUpdate = @Now
        WHERE PushOutboxID = @PushOutboxID AND Status = 'SENDING' AND LockedBy = @Worker AND LockedUntil > SYSDATETIME();
        SET @Rows = @@ROWCOUNT;
    END
    ELSE
    BEGIN
        DECLARE @Final VARCHAR(30) = CASE
            WHEN @Outcome = 'DONE' THEN CASE WHEN EXISTS (SELECT 1 FROM dbo.PushDeliveries WHERE PushOutboxID = @PushOutboxID AND Status = 'SENT')
                                             THEN 'SENT' ELSE 'FAILED' END
            ELSE @Outcome END;
        UPDATE dbo.PushOutbox
        SET Status = @Final, LockedBy = NULL, LockedUntil = NULL, LastError = LEFT(@Error, 1000), CompletedAt = @Now,
            SentAt = CASE WHEN @Final = 'SENT' THEN ISNULL(SentAt, @Now) ELSE SentAt END, Date_LastUpdate = @Now
        WHERE PushOutboxID = @PushOutboxID AND Status = 'SENDING' AND LockedBy = @Worker AND LockedUntil > SYSDATETIME();
        SET @Rows = @@ROWCOUNT;
        IF @Rows > 0
            UPDATE dbo.PushDeliveries SET Status = 'FAILED', Date_LastUpdate = @Now
            WHERE PushOutboxID = @PushOutboxID AND Status IN ('SENDING', 'RETRY');
    END
    COMMIT;
    IF @Rows = 0
    BEGIN SELECT 0 AS Success, N'LEASE_LOST' AS Message; RETURN; END
    SELECT 1 AS Success, N'OK' AS Message;
END
GO
