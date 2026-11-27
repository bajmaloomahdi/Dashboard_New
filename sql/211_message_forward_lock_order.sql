CREATE OR ALTER PROCEDURE dbo.sp_ForwardMessage
    @MessageID    INT,
    @FromUserID   INT,
    @ToUserID     INT,
    @Description  NVARCHAR(1000) = NULL,
    @CreateUser   INT,
    @RequestID    uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Success BIT = 0;
    DECLARE @SqlErrorNumber int = NULL;
    DECLARE @Message NVARCHAR(500) = N'';
    DECLARE @ReferralStatusID INT;
    DECLARE @IsTask BIT = 0;
    DECLARE @LastToUserID INT;

    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.Messages WHERE MessageID = @MessageID)
        BEGIN
            SELECT 0 AS Success, N'پیام مورد نظر یافت نشد.' AS Message;
            RETURN;
        END

        -- فقط وظیفه قابل ارجاع است
        SELECT @IsTask = CASE WHEN MT.MessageTypeName = N'وظیفه' THEN 1 ELSE 0 END
        FROM dbo.Messages M
        JOIN dbo.MessageTypes MT ON MT.MessageTypeID = M.MessageTypeID
        WHERE M.MessageID = @MessageID;

        IF @IsTask = 0
        BEGIN
            SELECT 0 AS Success, N'فقط پیام‌های وظیفه قابل ارجاع هستند.' AS Message;
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @ToUserID AND IsActive = 1)
        BEGIN
            SELECT 0 AS Success, N'گیرنده جدید نامعتبر است.' AS Message;
            RETURN;
        END

        IF @ToUserID = @FromUserID
        BEGIN
            SELECT 0 AS Success, N'نمی‌توانید وظیفه را به خودتان ارجاع دهید.' AS Message;
            RETURN;
        END

        BEGIN TRAN;
        DECLARE @LockedMessageID int;
        SELECT @LockedMessageID = MessageID FROM dbo.Messages WITH (UPDLOCK, HOLDLOCK) WHERE MessageID = @MessageID;
        IF @LockedMessageID IS NULL
        BEGIN
            ROLLBACK;
            SELECT 0 AS Success, N'پیام مورد نظر یافت نشد.' AS Message;
            RETURN;
        END;

        IF @RequestID IS NOT NULL AND EXISTS (
            SELECT 1 FROM dbo.MessageDetails WHERE MessageID = @MessageID AND FromUserID = @FromUserID AND RequestID = @RequestID
        )
        BEGIN
            COMMIT;
            SELECT 1 AS Success, N'وظیفه با موفقیت ارجاع شد.' AS Message;
            RETURN;
        END;

        -- فقط آخرین گیرنده فعلی می‌تواند ارجاع دهد
        SELECT TOP 1 @LastToUserID = MD.ToUserID
        FROM dbo.MessageDetails MD
        WHERE MD.MessageID = @MessageID
        ORDER BY MD.CreateDate DESC, MD.MessageDetailID DESC;

        IF @LastToUserID IS NOT NULL AND @LastToUserID <> @FromUserID
        BEGIN
            ROLLBACK;
            SELECT 0 AS Success, N'فقط آخرین گیرنده وظیفه می‌تواند آن را ارجاع دهد.' AS Message;
            RETURN;
        END

        -- ========== مجوز ارجاع ==========
        DECLARE @IsFromManager BIT = 0;
        SELECT @IsFromManager = 1
        FROM dbo.UserPositions UP
        JOIN dbo.Positions P ON P.PositionID = UP.PositionID
        WHERE UP.UserID = @FromUserID AND UP.IsActive = 1
          AND P.IsUnitManager = 1 AND P.IsActive = 1;

        IF @IsFromManager = 0
        BEGIN
            -- کاربر عادی: گیرنده باید هم‌واحدی باشد (کارمند یا مدیر همون واحد)
            IF NOT EXISTS (
                SELECT 1
                FROM dbo.UserPositions UP_From
                JOIN dbo.UserPositions UP_To ON UP_To.UnitID = UP_From.UnitID
                WHERE UP_From.UserID = @FromUserID AND UP_From.IsActive = 1
                  AND UP_To.UserID = @ToUserID AND UP_To.IsActive = 1
            )
            BEGIN
                ROLLBACK;
                SELECT 0 AS Success, N'کاربر عادی فقط می‌تواند به هم‌واحدی‌ها یا مدیر واحد خود ارجاع دهد.' AS Message;
                RETURN;
            END
        END

        -- وضعیت «ارجاع»
        SELECT @ReferralStatusID = MessageStatusID
        FROM dbo.MessageStatuses
        WHERE MessageStatusName = N'ارجاع' AND IsActive = 1;
        IF @ReferralStatusID IS NULL
            SET @ReferralStatusID = 2;

        -- Read the other participants before taking the new MessageDetails write lock.
        -- Both participants introduced by the next row are already excluded here.
        EXEC dbo.sp_NotifyMessageParticipants @MessageID = @MessageID, @ExceptUserID = @FromUserID, @AlsoExceptUserID = @ToUserID;

        INSERT INTO dbo.MessageDetails
        (
            RowGuid, MessageID, FromUserID, ToUserID, MessageStatusID,
            Description, CreateDate, CreateUser, RequestID
        )
        VALUES
        (
            NEWID(), @MessageID, @FromUserID, @ToUserID, @ReferralStatusID,
            @Description, GETDATE(), @CreateUser, @RequestID
        );

        INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
        VALUES (@ToUserID, @MessageID, GETDATE(), 0);

        COMMIT;

        SET @Success = 1;
        SET @Message = N'وظیفه با موفقیت ارجاع شد.';
    END TRY
    BEGIN CATCH
        SET @SqlErrorNumber = ERROR_NUMBER();
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در ارجاع وظیفه: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message, @SqlErrorNumber AS ErrorNumber;
END
GO
