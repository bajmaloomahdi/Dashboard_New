-- Patch 253: bound initial Visitor customer results on SQL Server.
-- Depends on 228; legacy callers retain the original 50-row limit.
CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorAuthorizedCustomers
    @Actor int,@Brand int=NULL,@Search nvarchar(150)=NULL,@Recent nvarchar(max)=NULL,@Size int=50
AS
BEGIN
    SET NOCOUNT ON;
    IF @Size IS NULL OR @Size NOT BETWEEN 1 AND 50 THROW 51293,'Invalid customer search size.',1;
    ;WITH Customers AS (
        SELECT DISTINCT TOP (@Size) eligible.PartyID,eligible.DisplayName,recent.Position
        FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,NULL) eligible
        JOIN dbo.CrmParties p ON p.PartyID=eligible.PartyID
        OUTER APPLY(SELECT MIN(TRY_CONVERT(int,[key])) Position FROM OPENJSON(@Recent)
            WHERE TRY_CONVERT(int,value)=eligible.PartyID) recent
        WHERE (@Recent IS NULL OR recent.Position IS NOT NULL)
            AND (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0
                 OR CONVERT(varchar(20),p.PartyID)=TRANSLATE(LTRIM(RTRIM(@Search)),N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789'))
        ORDER BY recent.Position,eligible.DisplayName,eligible.PartyID
    )
    SELECT c.PartyID,CONVERT(varchar(20),c.PartyID) AS CustomerCode,c.DisplayName,address.AddressText,contact.ContactValue
    FROM Customers c
    OUTER APPLY(SELECT TOP(1) a.AddressText FROM dbo.CrmAddresses a
        WHERE a.PartyID=c.PartyID AND a.IsActive=1 ORDER BY a.AddressID) address
    OUTER APPLY(SELECT TOP(1) d.ContactValue FROM dbo.CrmContacts d
        WHERE d.PartyID=c.PartyID AND d.IsActive=1 ORDER BY d.IsPrimary DESC,d.ContactID) contact
    ORDER BY c.Position,c.DisplayName,c.PartyID;
END;
GO
