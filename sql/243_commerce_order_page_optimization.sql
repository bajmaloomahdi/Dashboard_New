-- Requires patch 242. The order-page contract remains three result sets.
-- Exact-ID lookups can omit list-only filter options; defaults preserve existing callers.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceOrderPage
 @Actor int,@Mode varchar(8),@Filters nvarchar(max)=N'{}',@Page int=1,@Size int=25,
 @Sort varchar(20)='order',@Direction varchar(4)='desc',@IncludeOptions bit=1
AS
BEGIN
 SET NOCOUNT ON;
 IF @Mode NOT IN ('RECEIVED','SHOP') OR @Page NOT BETWEEN 1 AND 1000000 OR @Size NOT BETWEEN 1 AND 100
   OR ISNULL(ISJSON(@Filters,OBJECT),0)<>1 OR @Direction NOT IN ('asc','desc')
   THROW 51293,'Invalid order filters.',1;

 DECLARE @Type nvarchar(10),@OwnParty int;
 SELECT @Type=UserType,@OwnParty=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0;
 IF @Type IS NULL OR (@Mode='SHOP' AND (@Type<>'PARTY' OR @OwnParty IS NULL))
   THROW 51330,'Order list access is not available.',1;

 -- Materialize the received-order scope once for this request, retaining the existing
 -- distinction between a forbidden internal viewer and a seller with an empty scope.
 DECLARE @SellerScope table(SellerID int NULL,AllSellers bit NOT NULL);
 DECLARE @AllSellers bit=0;
 IF @Mode='RECEIVED'
 BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
      JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
      JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
      WHERE ur.UserID=@Actor AND ur.IsActive=1 AND m.Url IN ('/commerce/received-orders','commerce/received-orders')
   ) THROW 51330,'Received order menu access is required.',1;
   INSERT @SellerScope(SellerID,AllSellers) SELECT SellerID,AllSellers FROM dbo.fn_CommerceReceivedOrderScope(@Actor);
   IF @Type='INTERNAL' AND NOT EXISTS(SELECT 1 FROM @SellerScope)
     THROW 51330,'Explicit internal order permission is required.',1;
   IF EXISTS(SELECT 1 FROM @SellerScope WHERE AllSellers=1) SET @AllSellers=1;
 END;

 DECLARE @HasIds bit=CASE WHEN EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.ids')) THEN 1 ELSE 0 END;
 DECLARE @Requested table(OrderID bigint PRIMARY KEY);
 IF @HasIds=1
   INSERT @Requested(OrderID) SELECT DISTINCT TRY_CONVERT(bigint,value) FROM OPENJSON(@Filters,'$.ids')
   WHERE TRY_CONVERT(bigint,value) IS NOT NULL;

 -- Only the requested keys are needed for receipt/detail requests. List options deliberately
 -- use the complete authorized key set, even when filters (including ids) narrow the list.
 CREATE TABLE #OrderScope(OrderID bigint NOT NULL PRIMARY KEY);
 IF @HasIds=1 AND ISNULL(@IncludeOptions,1)=0
 BEGIN
   IF @Mode='SHOP'
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.CustomerPartyID=@OwnParty AND s.Channel IN ('SHOP','MARKETER');
   ELSE IF @AllSellers=1
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER');
   ELSE
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER') AND EXISTS(SELECT 1 FROM @SellerScope v
         WHERE v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
 END
 ELSE
 BEGIN
   IF @Mode='SHOP'
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.CustomerPartyID=@OwnParty AND s.Channel IN ('SHOP','MARKETER');
   ELSE IF @AllSellers=1
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER');
   ELSE
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER') AND EXISTS(SELECT 1 FROM @SellerScope v
         WHERE v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
 END;

 DECLARE @Search nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.search')),N''),
    @Number nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.order')),N''),
    @From date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.from')),
    @Through date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.through')),
    @Status nvarchar(4000)=JSON_VALUE(@Filters,'$.status');
 DECLARE @SearchCode nvarchar(150)=TRANSLATE(@Search,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
 SET @Number=TRANSLATE(@Number,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');

 -- Parse the supplied multiselects once. Retain even invalid values so a nonempty
 -- filter can never accidentally become an unrestricted filter.
 DECLARE @Selections table(Kind varchar(16) NOT NULL,TextValue nvarchar(max),IntValue int NULL);
 INSERT @Selections(Kind,TextValue,IntValue)
 SELECT k.Kind,j.value,TRY_CONVERT(int,j.value)
 FROM (VALUES ('statuses'),('customers'),('sellers'),('agents'),('marketers'),('channels'),('brands'),('suppliers')) k(Kind)
 CROSS APPLY OPENJSON(@Filters,'$.'+k.Kind) j;

 -- Separate the key lookup from the optional filters. In particular, keep the exact-id
 -- seek plan independent of a wide list plan and of the number of multiselects.
 CREATE TABLE #Candidates(
   OrderID bigint NOT NULL, CustomerID int NOT NULL, CustomerName nvarchar(200) COLLATE DATABASE_DEFAULT NULL,
   SellerID int NOT NULL, OperationalSellerName nvarchar(4000) COLLATE DATABASE_DEFAULT NULL, SellerRole varchar(11) COLLATE DATABASE_DEFAULT NULL,
   MarketerPersonID int NULL, Channel varchar(8) COLLATE DATABASE_DEFAULT NOT NULL, CreatedAt datetime2(7) NOT NULL,
   PayableRial decimal(38,0) NOT NULL, StatusVersion int NOT NULL, Status varchar(16) COLLATE DATABASE_DEFAULT NOT NULL,
   BrandID int NOT NULL, SupplierID int NOT NULL
 );
 IF @HasIds=1
   INSERT #Candidates
 SELECT o.OrderID,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName),
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName),
    seller.CommercialRole,o.MarketerPersonID,s.Channel,s.CreatedAt,o.PayableRial,o.StatusVersion,
    ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),o.BrandID,o.SupplierPartyID
 FROM @Requested r JOIN #OrderScope v ON v.OrderID=r.OrderID
 JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;
 ELSE
   INSERT #Candidates
 SELECT o.OrderID,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName),
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName),
    seller.CommercialRole,o.MarketerPersonID,s.Channel,s.CreatedAt,o.PayableRial,o.StatusVersion,
    ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),o.BrandID,o.SupplierPartyID
 FROM #OrderScope v
 JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;

 -- Filter only the narrow, authorized candidate rows. An inactive multiselect never
 -- scans its selection table per order; an active one cannot broaden the result.
 SELECT c.*,CAST(NULL AS nvarchar(max)) Segments INTO #Matching
 FROM #Candidates c
 WHERE (@Search IS NULL OR CHARINDEX(@SearchCode,CONVERT(varchar(20),c.OrderID))>0 OR CHARINDEX(@Search,c.OperationalSellerName)>0)
 AND (@Number IS NULL OR CHARINDEX(@Number,CONVERT(varchar(20),c.OrderID))>0)
 AND (@From IS NULL OR c.CreatedAt>=@From) AND (@Through IS NULL OR CONVERT(date,c.CreatedAt)<=@Through)
 AND (@Status IS NULL OR @Status=c.Status);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='statuses')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='statuses' AND TextValue=m.Status);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='customers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='customers' AND IntValue=m.CustomerID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='sellers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='sellers' AND IntValue=m.SellerID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='agents')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='agents' AND IntValue=m.SellerID AND m.SellerRole='SALES_AGENT');
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='marketers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='marketers' AND IntValue=m.MarketerPersonID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='channels')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='channels' AND TextValue=m.Channel);

 -- Segment JSON is only loaded for surviving candidates when a segment filter is present.
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind IN ('brands','suppliers'))
   UPDATE m SET Segments=JSON_QUERY(o.PricingSnapshot,'$.segments')
   FROM #Matching m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID;
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='brands')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM (VALUES(1)) v(n)
       OUTER APPLY OPENJSON(m.Segments) WITH(BrandID int '$.group.BrandID') b
       JOIN @Selections j ON j.Kind='brands' AND j.IntValue=COALESCE(b.BrandID,m.BrandID));
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='suppliers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM (VALUES(1)) v(n)
       OUTER APPLY OPENJSON(m.Segments) WITH(SupplierID int '$.group.SupplierPartyID') b
       JOIN @Selections j ON j.Kind='suppliers' AND j.IntValue=COALESCE(b.SupplierID,m.SupplierID));

 SELECT COUNT(*) Total FROM #Matching;
 WITH Sorted AS (
  SELECT m.OrderID,m.CustomerID,m.CustomerName,m.SellerID,m.OperationalSellerName,m.CreatedAt,m.PayableRial,m.StatusVersion,m.Status,ROW_NUMBER() OVER(ORDER BY
    CASE WHEN @Direction='asc' AND @Sort='order' THEN m.OrderID END,
    CASE WHEN @Direction='desc' AND @Sort='order' THEN m.OrderID END DESC,
    CASE WHEN @Direction='asc' AND @Sort='date' THEN m.CreatedAt END,
    CASE WHEN @Direction='desc' AND @Sort='date' THEN m.CreatedAt END DESC,
    CASE WHEN @Direction='asc' AND @Sort='payable' THEN m.PayableRial END,
    CASE WHEN @Direction='desc' AND @Sort='payable' THEN m.PayableRial END DESC,
    CASE WHEN @Direction='asc' THEN CASE @Sort WHEN 'customer' THEN m.CustomerName WHEN 'seller' THEN m.OperationalSellerName END END,
    CASE WHEN @Direction='desc' THEN CASE @Sort WHEN 'customer' THEN m.CustomerName WHEN 'seller' THEN m.OperationalSellerName END END DESC,
    m.OrderID DESC) AS Position FROM #Matching m
 )
 SELECT * INTO #PageOrders FROM Sorted WHERE Position BETWEEN (CONVERT(bigint,@Page)-1)*@Size+1 AND CONVERT(bigint,@Page)*@Size;

 -- All expensive detail work is now limited to the requested page.
 SELECT CONVERT(varchar(20),m.OrderID) OrderID,CONVERT(varchar(20),m.CustomerID) CustomerCode,
    m.CustomerName,m.SellerID,m.OperationalSellerName,COALESCE(names.Suppliers,o.SupplierName) SupplierName,COALESCE(names.Brands,o.BrandName) BrandName,
    IIF(o.MarketerPersonID IS NULL,NULL,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),o.ResponsibleName)) MarketerName,o.ResponsibleName,
    s.Channel,m.CreatedAt,s.Payment,(SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount,
    CONVERT(varchar(38),TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial'))) GrossRial,
    CONVERT(varchar(38),TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial'))+
      TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial'))) DiscountRial,CONVERT(varchar(38),m.PayableRial) PayableRial,
    m.Status,s.Notes,o.PricingSnapshot,
    h.ChangedAt StatusChangedAt,IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason
 FROM #PageOrders m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 LEFT JOIN dbo.CrmPersons person ON person.PersonID=o.MarketerPersonID
 LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=m.StatusVersion
 OUTER APPLY(SELECT
    (SELECT STRING_AGG(CONVERT(nvarchar(max),BrandName),N'، ') WITHIN GROUP (ORDER BY BrandName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.BrandName') BrandName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) brands) Brands,
    (SELECT STRING_AGG(CONVERT(nvarchar(max),SupplierName),N'، ') WITHIN GROUP (ORDER BY SupplierName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.SupplierName') SupplierName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) suppliers) Suppliers
 ) names
 ORDER BY m.Position;

 -- Options are a separate lightweight projection over the full authorized scope.
 -- The third result-set schema is preserved even when explicitly omitted.
 IF ISNULL(@IncludeOptions,1)=0
 BEGIN
   SELECT CAST(NULL AS varchar(10)) Kind,CAST(NULL AS int) ID,CAST(NULL AS nvarchar(max)) Label WHERE 1=0;
   RETURN;
 END;
 IF @Mode='SHOP'
 BEGIN
   SELECT 'sellers' Kind,ids.SellerID ID,
      MAX(COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName)) Label
   FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
   JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
   CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
   JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
   LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID
   GROUP BY ids.SellerID ORDER BY Label,ID;
   RETURN;
 END;
 -- Party facets do not require inspecting the person table for every order. The
 -- marketer lookup is limited to rows that actually have a marketer.
 SELECT ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName) SellerName,
       seller.CommercialRole,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) CustomerName,o.MarketerPersonID,o.ResponsibleName
 INTO #OptionParties
 FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;
 WITH Options AS (
   SELECT x.Kind,x.ID,x.Label FROM #OptionParties p
   CROSS APPLY(VALUES ('sellers',p.SellerID,p.SellerName),('agents',p.SellerID,p.SellerName),
       ('customers',p.CustomerPartyID,p.CustomerName)) x(Kind,ID,Label)
   WHERE x.Kind<>'agents' OR p.CommercialRole='SALES_AGENT'
   UNION ALL
   SELECT 'marketers',p.MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),p.ResponsibleName)
   FROM #OptionParties p LEFT JOIN dbo.CrmPersons person ON person.PersonID=p.MarketerPersonID
   WHERE p.MarketerPersonID IS NOT NULL
   UNION ALL
   SELECT x.Kind,x.ID,x.Label FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
   JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
   JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
   OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') WITH (
      BrandID int '$.group.BrandID',BrandName nvarchar(200) '$.group.BrandName',
      SupplierID int '$.group.SupplierPartyID',SupplierName nvarchar(500) '$.group.SupplierName') b
   CROSS APPLY(VALUES('brands',COALESCE(b.BrandID,o.BrandID),COALESCE(b.BrandName,o.BrandName)),
       ('suppliers',COALESCE(b.SupplierID,o.SupplierPartyID),COALESCE(b.SupplierName,o.SupplierName))) x(Kind,ID,Label)
 )
 SELECT Kind,ID,MAX(Label) Label FROM Options GROUP BY Kind,ID ORDER BY Kind,Label,ID;
END;
GO
