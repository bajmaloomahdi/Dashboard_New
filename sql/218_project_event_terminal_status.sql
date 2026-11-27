CREATE OR ALTER PROCEDURE dbo.sp_UpdateProject
    @ProjectID          BIGINT,
    @ProjectCode        NVARCHAR(50),
    @ProjectTitle       NVARCHAR(250),
    @Description        NVARCHAR(MAX) = NULL,
    @StartDate          DATE = NULL,
    @PlannedEndDate     DATE = NULL,
    @ActualEndDate      DATE = NULL,
    @ProjectStatusID    INT,
    @ProjectPriorityID  INT = NULL,
    @ProgressPercent    DECIMAL(5,2) = 0,
    @IsActive           BIT = 1,
    @ModifyUser         INT = NULL,
    @ParentProjectID    BIGINT = NULL,
    @SetParentProject   BIT = 0,
    @DepartmentID       INT = NULL,
    @SetDepartment      BIT = 0,
    @ExpectedEditVersion char(16) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @OwnEventTransaction bit = 0, @EventSavepoint bit = 0;
    BEGIN TRY
        IF @SetDepartment = 1 AND @DepartmentID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmDepartments WHERE DepartmentID=@DepartmentID AND IsActive=1)
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'دپارتمان انتخاب‌شده فعال یا معتبر نیست.' AS Message, CAST(1 AS BIT) AS DepartmentError;
            RETURN;
        END;
        IF @SetParentProject = 1
        BEGIN
            IF @@TRANCOUNT = 0 THROW 51000, 'Parent updates require a transaction.', 1;
            DECLARE @LockResult int;
            EXEC @LockResult = sys.sp_getapplock @Resource = N'Raga360:project-parent',
                @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 5000;
            IF @LockResult < 0 THROW 51000, 'Could not lock the project hierarchy.', 1;
            IF @ParentProjectID IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM dbo.Projects parent WHERE parent.ProjectID = @ParentProjectID AND (parent.UserID_InsertFirst = @ModifyUser OR EXISTS (SELECT 1 FROM dbo.ProjectMembers m WHERE m.ProjectID = parent.ProjectID AND m.UserID = @ModifyUser AND m.IsActive = 1))
        )
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'پروژهٔ والد یافت نشد یا قابل دسترسی نیست.' AS Message, CAST(1 AS BIT) AS ParentError;
            RETURN;
        END;
            DECLARE @Ancestor bigint = @ParentProjectID;
            WHILE @Ancestor IS NOT NULL
            BEGIN
                IF @Ancestor = @ProjectID
                BEGIN
                    SELECT CAST(0 AS BIT) AS Success, N'این انتخاب در سلسله‌مراتب پروژه‌ها چرخه ایجاد می‌کند.' AS Message, CAST(1 AS BIT) AS ParentError;
                    RETURN;
                END;
                SELECT @Ancestor = ParentProjectID FROM dbo.Projects WHERE ProjectID = @Ancestor;
            END;
        END;
        IF EXISTS (SELECT 1 FROM dbo.Projects WHERE ProjectCode = @ProjectCode AND ProjectID <> @ProjectID)
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'کد پروژه تکراری است.' AS Message;
            RETURN;
        END

        DECLARE @PreviousStatus TABLE (ProjectStatusID int NOT NULL);
        DECLARE @EventStatus nvarchar(20) = CASE @ProjectStatusID WHEN 3 THEN N'DONE' WHEN 5 THEN N'CANCELLED' END;
        IF @EventStatus IS NOT NULL
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @OwnEventTransaction = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION ProjectEventStatus;
                SET @EventSavepoint = 1;
            END;
        END;

        UPDATE dbo.Projects SET
            DepartmentID       = CASE WHEN @SetDepartment = 1 THEN @DepartmentID ELSE DepartmentID END,
            ParentProjectID    = CASE WHEN @SetParentProject = 1 THEN @ParentProjectID ELSE ParentProjectID END,
            ProjectCode        = @ProjectCode,
            ProjectTitle       = @ProjectTitle,
            Description        = @Description,
            StartDate          = @StartDate,
            PlannedEndDate     = @PlannedEndDate,
            ActualEndDate      = @ActualEndDate,
            ProjectStatusID    = @ProjectStatusID,
            ProjectPriorityID  = @ProjectPriorityID,
            ProgressPercent    = @ProgressPercent,
            IsActive           = @IsActive,
            Date_LastUpdate    = SYSDATETIME(),
            UserID_LastUpdate  = @ModifyUser
        OUTPUT deleted.ProjectStatusID INTO @PreviousStatus
        WHERE ProjectID = @ProjectID
          AND (@ExpectedEditVersion IS NULL OR EditVersion = CONVERT(binary(8), @ExpectedEditVersion, 2));

        IF NOT EXISTS (SELECT 1 FROM @PreviousStatus)
        BEGIN
            IF @OwnEventTransaction = 1 ROLLBACK TRANSACTION;
            SELECT CAST(0 AS BIT) AS Success, N'پروژه تغییر کرده است. صفحه را تازه کنید و دوباره تلاش کنید.' AS Message, CAST(1 AS BIT) AS VersionConflict;
            RETURN;
        END;

        IF @EventStatus IS NOT NULL AND EXISTS (SELECT 1 FROM @PreviousStatus WHERE ProjectStatusID <> @ProjectStatusID)
        BEGIN
            UPDATE e SET Status = @EventStatus, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @ModifyUser
            FROM dbo.CalendarEvents AS e
            WHERE e.IsActive = 1 AND e.Status IN (N'CONFIRMED', N'TENTATIVE')
              AND (EXISTS (
                  SELECT 1 FROM dbo.CalendarEventLinks AS link WITH (HOLDLOCK)
                  WHERE link.EventID = e.EventID AND link.LinkType = N'PROJECT'
                    AND link.EntityID = @ProjectID AND link.IsActive = 1
              ) OR EXISTS (
                  SELECT 1 FROM dbo.ProjectDeadlineEvents AS deadline
                  WHERE deadline.ProjectID = @ProjectID AND deadline.EventID = e.EventID
              ))
              AND NOT EXISTS (
                  SELECT 1 FROM dbo.CalendarEventLinks AS other WITH (HOLDLOCK)
                  WHERE other.EventID = e.EventID AND other.LinkType = N'PROJECT'
                    AND other.EntityID <> @ProjectID AND other.IsActive = 1
              );
        END;
        IF @OwnEventTransaction = 1 COMMIT TRANSACTION;

        SELECT CAST(1 AS BIT) AS Success, N'پروژه با موفقیت ویرایش شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF @OwnEventTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF @EventSavepoint = 1 AND XACT_STATE() = 1 ROLLBACK TRANSACTION ProjectEventStatus;
        ELSE IF XACT_STATE() = -1 THROW;
        SELECT CAST(0 AS BIT) AS Success, N'خطا در ویرایش پروژه: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
