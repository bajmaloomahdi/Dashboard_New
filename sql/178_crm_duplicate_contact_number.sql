-- Requires patch 166. Preserve all other logic and the existing confirmation contract.
DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.sp_Crm_SaveContact',N'P'));
DECLARE @FirstToken int=PATINDEX(N'%[^ '+NCHAR(9)+NCHAR(10)+NCHAR(13)+N']%',ISNULL(@Definition,N''));
SET @Definition=SUBSTRING(@Definition,@FirstToken,2147483647);
DECLARE @Header nvarchar(100);
SELECT TOP (1) @Header=Candidate
FROM (VALUES
    (N'CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveContact'),
    (N'CREATE PROCEDURE dbo.sp_Crm_SaveContact'),
    (N'CREATE   PROCEDURE dbo.sp_Crm_SaveContact'),
    (N'ALTER PROCEDURE dbo.sp_Crm_SaveContact')
) AS Headers(Candidate)
WHERE LEFT(@Definition,LEN(Candidate))=Candidate
ORDER BY LEN(Candidate) DESC;
IF @Header IS NULL THROW 51000,'Unexpected sp_Crm_SaveContact definition.',1;

IF CHARINDEX(N'A numeric contact value is checked independently of the contact label.',@Definition)>0
    RETURN;

DECLARE @Start int=CHARINDEX(N'        IF @TypeName = N''تلفن''',@Definition);
DECLARE @Finish int=CHARINDEX(N'        IF @ContactID IS NULL',@Definition,@Start+1);
IF @Start=0 OR @Finish<=@Start
    OR CHARINDEX(N'CrmMobileUnique',SUBSTRING(@Definition,@Start,@Finish-@Start))=0
    OR CHARINDEX(N'DUPLICATE_LANDLINE',SUBSTRING(@Definition,@Start,@Finish-@Start))=0
    THROW 51000,'Expected duplicate checks from patch 166 were not found.',1;

SET @Definition=STUFF(@Definition,@Start,@Finish-@Start,N'        -- A numeric contact value is checked independently of the contact label.
        IF LTRIM(RTRIM(@ContactValue)) COLLATE Latin1_General_BIN NOT LIKE N''%[^0-9]%''
        BEGIN
            DECLARE @LandlineLock INT;
            EXEC @LandlineLock = sys.sp_getapplock @Resource = N''CrmLandlineDuplicate'',
                @LockMode = N''Exclusive'', @LockOwner = N''Transaction'', @LockTimeout = 10000;
            IF @LandlineLock < 0 THROW 51000, N''بررسی شماره ممکن نشد. دوباره تلاش کنید.'', 1;

            IF ISNULL(@AllowDuplicateLandline, 0) = 0 AND EXISTS (
                SELECT 1 FROM dbo.CrmContacts AS c
                WHERE c.IsActive = 1
                  AND (@ContactID IS NULL OR c.ContactID <> @ContactID)
                  AND (
                      c.ContactValue = LTRIM(RTRIM(@ContactValue))
                      OR (LEN(@ContactValue) = 11 AND LEFT(@ContactValue, 2) = N''09''
                          AND dbo.fn_Crm_NormalizeMobile(c.ContactValue) = @ContactValue)
                  )
                  AND ISNULL(LTRIM(RTRIM(c.Extension)), N'''') = ISNULL(LTRIM(RTRIM(@Extension)), N'''')
            )
            BEGIN
                COMMIT TRAN;
                SELECT 0 AS Success, N''DUPLICATE_LANDLINE'' AS ErrorCode,
                    N''این شماره با همین داخلی قبلاً ثبت شده است. ثبت شود؟'' AS Message;
                RETURN;
            END
        END

');
SET @Definition=STUFF(@Definition,1,LEN(@Header),N'ALTER PROCEDURE dbo.sp_Crm_SaveContact');
EXEC sys.sp_executesql @Definition;
