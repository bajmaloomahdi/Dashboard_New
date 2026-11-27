-- Offline map definitions and public OCHA / GeoNames reference data.
IF OBJECT_ID(N'dbo.GeoMapDatasets', N'U') IS NULL
    CREATE TABLE dbo.GeoMapDatasets (
        [DatasetKey] varchar(64) NOT NULL,
        [SourceName] nvarchar(100) NOT NULL,
        [Revision] bigint NOT NULL DEFAULT ((0)),
        CONSTRAINT PK_GeoMapDatasets PRIMARY KEY ([DatasetKey])
    );
GO
IF OBJECT_ID(N'dbo.GeoMapRegions', N'U') IS NULL
    CREATE TABLE dbo.GeoMapRegions (
        [DatasetKey] varchar(64) NOT NULL,
        [SourceCode] varchar(40) NOT NULL,
        [RegionLevel] tinyint NOT NULL,
        [ParentCode] varchar(40) NULL,
        [DisplayName] nvarchar(200) NOT NULL,
        CONSTRAINT PK_GeoMapRegions PRIMARY KEY ([DatasetKey],[SourceCode]),
        CONSTRAINT FK_GeoMapRegions_1 FOREIGN KEY ([DatasetKey]) REFERENCES dbo.GeoMapDatasets ([DatasetKey]),
        CONSTRAINT FK_GeoMapRegions_2 FOREIGN KEY ([DatasetKey],[ParentCode]) REFERENCES dbo.GeoMapRegions ([DatasetKey],[SourceCode]),
        CONSTRAINT CK_GeoMapRegionLevel CHECK (RegionLevel BETWEEN 1 AND 3),
        CONSTRAINT CK_GeoMapRegionParent CHECK ((RegionLevel=1 AND ParentCode IS NULL) OR (RegionLevel>1 AND ParentCode IS NOT NULL))
    );
GO
IF OBJECT_ID(N'dbo.GeoMapMappings', N'U') IS NULL
    CREATE TABLE dbo.GeoMapMappings (
        [MappingID] int IDENTITY(1,1) NOT NULL,
        [DatasetKey] varchar(64) NOT NULL,
        [SourceCode] varchar(40) NOT NULL,
        [ProvinceID] int NULL,
        [CountyID] int NULL,
        [CityID] int NULL,
        [ModifiedBy] int NOT NULL,
        [ModifiedAt] datetime2 NOT NULL DEFAULT (sysutcdatetime()),
        CONSTRAINT PK_GeoMapMappings PRIMARY KEY ([MappingID]),
        CONSTRAINT FK_GeoMapMappings_1 FOREIGN KEY ([ProvinceID]) REFERENCES dbo.CrmProvinces ([ProvinceID]),
        CONSTRAINT FK_GeoMapMappings_2 FOREIGN KEY ([CountyID]) REFERENCES dbo.CrmCounties ([CountyID]),
        CONSTRAINT FK_GeoMapMappings_3 FOREIGN KEY ([CityID]) REFERENCES dbo.CrmCities ([CityID]),
        CONSTRAINT FK_GeoMapMappings_4 FOREIGN KEY ([DatasetKey],[SourceCode]) REFERENCES dbo.GeoMapRegions ([DatasetKey],[SourceCode]),
        CONSTRAINT CK_GeoMapMappingsTarget CHECK ((((case when [ProvinceID] IS NULL then (0) else (1) end+case when [CountyID] IS NULL then (0) else (1) end)+case when [CityID] IS NULL then (0) else (1) end)=(1))),
        CONSTRAINT UQ_GeoMapMappingsRegion UNIQUE ([DatasetKey],[SourceCode])
    );
GO
IF OBJECT_ID(N'dbo.GeoMapMappingRequests', N'U') IS NULL
    CREATE TABLE dbo.GeoMapMappingRequests (
        [DatasetKey] varchar(64) NOT NULL,
        [RequestID] uniqueidentifier NOT NULL,
        [ActorID] int NOT NULL,
        [PayloadHash] binary(32) NOT NULL,
        [Revision] bigint NOT NULL,
        [CreatedAt] datetime2 NOT NULL DEFAULT (sysutcdatetime()),
        CONSTRAINT PK_GeoMapMappingRequests PRIMARY KEY ([DatasetKey],[RequestID]),
        CONSTRAINT FK_GeoMapMappingRequests_1 FOREIGN KEY ([DatasetKey]) REFERENCES dbo.GeoMapDatasets ([DatasetKey])
    );
GO
IF OBJECT_ID(N'dbo.GeoMapCityPointState', N'U') IS NULL
    CREATE TABLE dbo.GeoMapCityPointState (
        [DatasetKey] varchar(64) NOT NULL,
        [Revision] bigint NOT NULL,
        CONSTRAINT PK_GeoMapCityPointState PRIMARY KEY ([DatasetKey]),
        CONSTRAINT FK_GeoMapCityPointState_1 FOREIGN KEY ([DatasetKey]) REFERENCES dbo.GeoMapDatasets ([DatasetKey])
    );
GO
IF OBJECT_ID(N'dbo.GeoMapCityPoints', N'U') IS NULL
    CREATE TABLE dbo.GeoMapCityPoints (
        [CityID] int NOT NULL,
        [DatasetKey] varchar(64) NOT NULL,
        [CountyCode] varchar(40) NOT NULL,
        [GeoNameID] int NULL,
        [Latitude] decimal(9,6) NOT NULL,
        [Longitude] decimal(9,6) NOT NULL,
        [ModifiedBy] int NOT NULL,
        [ModifiedAt] datetime2 NOT NULL DEFAULT (sysutcdatetime()),
        CONSTRAINT PK_GeoMapCityPoints PRIMARY KEY ([DatasetKey],[CityID]),
        CONSTRAINT FK_GeoMapCityPoints_1 FOREIGN KEY ([CityID]) REFERENCES dbo.CrmCities ([CityID]),
        CONSTRAINT FK_GeoMapCityPoints_2 FOREIGN KEY ([DatasetKey],[CountyCode]) REFERENCES dbo.GeoMapRegions ([DatasetKey],[SourceCode]),
        CONSTRAINT CK_GeoMapCityPoints_Latitude CHECK (Latitude BETWEEN -90 AND 90),
        CONSTRAINT CK_GeoMapCityPoints_Longitude CHECK (Longitude BETWEEN -180 AND 180)
    );
GO
IF OBJECT_ID(N'dbo.GeoMapCityPointRequests', N'U') IS NULL
    CREATE TABLE dbo.GeoMapCityPointRequests (
        [DatasetKey] varchar(64) NOT NULL,
        [RequestID] uniqueidentifier NOT NULL,
        [ActorID] int NOT NULL,
        [PayloadHash] binary(32) NOT NULL,
        [Revision] bigint NOT NULL,
        [CreatedAt] datetime2 NOT NULL DEFAULT (sysutcdatetime()),
        CONSTRAINT PK_GeoMapCityPointRequests PRIMARY KEY ([DatasetKey],[RequestID]),
        CONSTRAINT FK_GeoMapCityPointRequests_1 FOREIGN KEY ([DatasetKey]) REFERENCES dbo.GeoMapCityPointState ([DatasetKey])
    );
GO
IF OBJECT_ID(N'dbo.GeoMapGeoNameReferences', N'U') IS NULL
    CREATE TABLE dbo.GeoMapGeoNameReferences (
        [DatasetKey] varchar(64) NOT NULL,
        [GeoNameID] int NOT NULL,
        [ReferenceGeoNameID] int NOT NULL,
        CONSTRAINT PK_GeoMapGeoNameReferences PRIMARY KEY ([DatasetKey],[GeoNameID])
    );
GO
IF COL_LENGTH(N'dbo.GeoMapCityPoints',N'ReferenceGeoNameID') IS NULL
    ALTER TABLE dbo.GeoMapCityPoints ADD ReferenceGeoNameID int NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GeoMap_GetCityPoints @DatasetKey varchar(64), @CountyCode varchar(40)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Revision bigint;
 BEGIN TRAN;
 SELECT @Revision=Revision FROM dbo.GeoMapDatasets WITH (HOLDLOCK) WHERE DatasetKey=@DatasetKey;
 SELECT @Revision=Revision FROM dbo.GeoMapCityPointState WITH (HOLDLOCK) WHERE DatasetKey=@DatasetKey;
 SELECT CONVERT(varchar(20),@Revision) AS revision, COALESCE((
  SELECT c.CityID AS id,c.DisplayName AS name,co.DisplayName AS county,pr.DisplayName AS province,
   m.SourceCode AS countyCode,r.ParentCode AS provinceCode,
   p.GeoNameID AS sourceId,p.Longitude AS lng,p.Latitude AS lat,
   CASE WHEN p.CityID IS NULL THEN 'empty' WHEN p.CountyCode=m.SourceCode THEN 'connected' ELSE 'conflict' END AS status
  FROM dbo.CrmCities c JOIN dbo.CrmCounties co ON co.CountyID=c.CountyID JOIN dbo.CrmProvinces pr ON pr.ProvinceID=co.ProvinceID
  LEFT JOIN dbo.GeoMapMappings m ON m.DatasetKey=@DatasetKey AND m.CountyID=co.CountyID
  LEFT JOIN dbo.GeoMapRegions r ON r.DatasetKey=m.DatasetKey AND r.SourceCode=m.SourceCode
  LEFT JOIN dbo.GeoMapCityPoints p ON p.DatasetKey=@DatasetKey AND p.CityID=c.CityID
  WHERE @CountyCode IS NULL OR (m.SourceCode=@CountyCode AND p.CountyCode=m.SourceCode)
  ORDER BY c.DisplayName,c.CityID FOR JSON PATH
 ),N'[]') AS cities WHERE @Revision IS NOT NULL;
 COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GeoMap_GetMappings @DatasetKey varchar(64)
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Revision bigint;
 BEGIN TRAN;
 SELECT @Revision=Revision FROM dbo.GeoMapDatasets WITH (HOLDLOCK) WHERE DatasetKey=@DatasetKey;
 SELECT CONVERT(varchar(20), @Revision) AS revision,
 COALESCE(JSON_QUERY((SELECT SourceCode AS code, RegionLevel AS level, ParentCode AS parent, DisplayName AS name
  FROM dbo.GeoMapRegions WHERE DatasetKey=@DatasetKey ORDER BY RegionLevel, DisplayName FOR JSON PATH)), N'[]') AS regions,
 COALESCE(JSON_QUERY((SELECT CASE WHEN ProvinceID IS NOT NULL THEN 1 WHEN CountyID IS NOT NULL THEN 2 ELSE 3 END AS level,
  COALESCE(ProvinceID,CountyID,CityID) AS id, SourceCode AS code
  FROM dbo.GeoMapMappings WHERE DatasetKey=@DatasetKey FOR JSON PATH)), N'[]') AS mappings
 FROM dbo.GeoMapDatasets WITH (HOLDLOCK) WHERE DatasetKey=@DatasetKey;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GeoMap_GetStatistics
 @DatasetKey varchar(64), @ProvinceCode varchar(40)=NULL, @CountyCode varchar(40)=NULL,
 @Population bit=0, @TypeIds nvarchar(max)=N'[]', @BrandIds nvarchar(max)=N'[]'
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @CountyID int;
 SELECT @CountyID=m.CountyID FROM dbo.GeoMapMappings m
 JOIN dbo.GeoMapRegions r ON r.DatasetKey=m.DatasetKey AND r.SourceCode=m.SourceCode
 WHERE m.DatasetKey=@DatasetKey AND m.SourceCode=@CountyCode AND r.RegionLevel=2 AND r.ParentCode=@ProvinceCode;

 CREATE TABLE #Areas(AreaKey varchar(48) COLLATE DATABASE_DEFAULT PRIMARY KEY, Level tinyint NOT NULL, LocalID int NULL, DisplayName nvarchar(200) NOT NULL, Population bigint NULL);
 INSERT #Areas(AreaKey,Level,LocalID,DisplayName)
 SELECT r.SourceCode,r.RegionLevel,COALESCE(m.ProvinceID,m.CountyID),r.DisplayName
 FROM dbo.GeoMapRegions r
 LEFT JOIN dbo.GeoMapMappings m ON m.DatasetKey=r.DatasetKey AND m.SourceCode=r.SourceCode
 WHERE r.DatasetKey=@DatasetKey AND (
 (@ProvinceCode IS NULL AND r.RegionLevel=1) OR
 (@ProvinceCode IS NOT NULL AND ((r.RegionLevel=1 AND r.SourceCode=@ProvinceCode) OR (r.RegionLevel=2 AND r.ParentCode=@ProvinceCode))));
 INSERT #Areas(AreaKey,Level,LocalID,DisplayName)
 SELECT CONCAT('city:',CityID),3,CityID,DisplayName FROM dbo.CrmCities WHERE CountyID=@CountyID;

 IF @Population=1
 BEGIN
  ;WITH cityTotals AS (
   SELECT ci.CityID,ci.CountyID,co.ProvinceID,CONVERT(bigint,ci.Population) AS Population
   FROM dbo.CrmCities ci JOIN dbo.CrmCounties co ON co.CountyID=ci.CountyID WHERE ci.Population IS NOT NULL
  ), totals AS (
   SELECT l.Level,l.LocalID,SUM(c.Population) AS Population
   FROM cityTotals c CROSS APPLY (VALUES(1,c.ProvinceID),(2,c.CountyID),(3,c.CityID)) l(Level,LocalID)
   JOIN #Areas a ON a.Level=l.Level AND a.LocalID=l.LocalID
   GROUP BY l.Level,l.LocalID
  )
  UPDATE a SET Population=t.Population FROM #Areas a JOIN totals t ON t.Level=a.Level AND t.LocalID=a.LocalID;
 END;

 DECLARE @Metrics table(Kind char(1), MetricID int, PRIMARY KEY(Kind,MetricID));
 INSERT @Metrics
 SELECT 't',t.PartyTypeID FROM dbo.CrmPartyTypes t
 WHERE t.IsActive=1 AND EXISTS(SELECT 1 FROM OPENJSON(@TypeIds) j WHERE TRY_CONVERT(int,j.value)=t.PartyTypeID)
 UNION ALL
 SELECT 'b',b.BrandID FROM dbo.CrmBrands b
 WHERE b.IsActive=1 AND EXISTS(SELECT 1 FROM OPENJSON(@BrandIds) j WHERE TRY_CONVERT(int,j.value)=b.BrandID);

 CREATE TABLE #Counts(AreaKey varchar(48) COLLATE DATABASE_DEFAULT, Kind char(1) COLLATE DATABASE_DEFAULT, MetricID int, Value bigint, PRIMARY KEY(AreaKey,Kind,MetricID));
 IF EXISTS(SELECT 1 FROM @Metrics)
 BEGIN
  ;WITH district AS (
   SELECT ad.PartyID,ci.CityID,co.CountyID,COALESCE(co.ProvinceID,ad.ProvinceID) ProvinceID
   FROM dbo.CrmAddresses ad
   JOIN dbo.CrmParties p ON p.PartyID=ad.PartyID AND p.IsActive=1
   LEFT JOIN dbo.CrmCities ci ON ci.CityID=ad.CityID
   LEFT JOIN dbo.CrmCounties co ON co.CountyID=COALESCE(ci.CountyID,ad.CountyID)
   WHERE ad.IsActive=1
  ), areaParties AS (
   SELECT DISTINCT a.AreaKey,d.PartyID
   FROM district d CROSS APPLY(VALUES(1,d.ProvinceID),(2,d.CountyID),(3,d.CityID)) l(Level,LocalID)
   JOIN #Areas a ON a.Level=l.Level AND a.LocalID=l.LocalID
  ), memberships AS (
   SELECT ap.AreaKey,ap.PartyID,m.Kind,m.MetricID
   FROM areaParties ap JOIN dbo.CrmPartyClassifications cl ON cl.PartyID=ap.PartyID AND cl.IsActive=1
   JOIN @Metrics m ON m.Kind='t' AND m.MetricID=cl.PartyTypeID
   UNION ALL
   SELECT ap.AreaKey,ap.PartyID,m.Kind,m.MetricID
   FROM areaParties ap JOIN dbo.CrmPartyBrands pb ON pb.PartyID=ap.PartyID
   JOIN @Metrics m ON m.Kind='b' AND m.MetricID=pb.BrandID
   WHERE EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories bc WHERE bc.PartyBrandID=pb.PartyBrandID AND bc.IsActive=1)
  )
  INSERT #Counts SELECT AreaKey,Kind,MetricID,COUNT_BIG(DISTINCT PartyID)
  FROM memberships GROUP BY AreaKey,Kind,MetricID;
 END;

 SELECT a.AreaKey AS [key], a.Level AS level,a.DisplayName AS name,CONVERT(bit,CASE WHEN a.LocalID IS NULL THEN 0 ELSE 1 END) AS linked,
 a.Population AS population,
 COALESCE((SELECT m.Kind AS kind,m.MetricID AS id,ISNULL(c.Value,0) AS value
 FROM @Metrics m LEFT JOIN #Counts c ON c.AreaKey=a.AreaKey AND c.Kind=m.Kind AND c.MetricID=m.MetricID
 WHERE a.LocalID IS NOT NULL FOR JSON PATH),N'[]') AS metrics
 FROM #Areas a ORDER BY a.Level,a.DisplayName,a.AreaKey;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GeoMap_ImportRegions @DatasetKey varchar(64), @SourceName nvarchar(100), @Regions nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 BEGIN TRAN;
 IF EXISTS (SELECT 1 FROM dbo.GeoMapDatasets WITH (UPDLOCK,HOLDLOCK) WHERE DatasetKey=@DatasetKey)
  THROW 51081, 'Dataset already exists.', 1;
 INSERT dbo.GeoMapDatasets(DatasetKey,SourceName) VALUES(@DatasetKey,@SourceName);
 DECLARE @Rows table(Code varchar(40) PRIMARY KEY, Level tinyint, Parent varchar(40), Name nvarchar(200));
 INSERT @Rows SELECT code,level,parent,name FROM OPENJSON(@Regions) WITH (code varchar(40),level tinyint,parent varchar(40),name nvarchar(200));
 DECLARE @Level tinyint=1;
 WHILE @Level<=3
 BEGIN
  INSERT dbo.GeoMapRegions(DatasetKey,SourceCode,RegionLevel,ParentCode,DisplayName)
  SELECT @DatasetKey, r.Code, r.Level, r.Parent, r.Name FROM @Rows r
  WHERE r.Level=@Level AND (@Level=1 OR EXISTS(SELECT 1 FROM dbo.GeoMapRegions p WHERE p.DatasetKey=@DatasetKey AND p.SourceCode=r.Parent AND p.RegionLevel=@Level-1));
  IF @@ROWCOUNT<>(SELECT COUNT(*) FROM @Rows WHERE Level=@Level)
   THROW 51081, 'Invalid region hierarchy.', 1;
  SET @Level+=1;
 END
 COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GeoMap_SaveCityPoints
 @DatasetKey varchar(64), @ActorID int, @Revision bigint, @RequestID uniqueidentifier, @Changes nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 DECLARE @Current bigint,@Hash binary(32)=HASHBYTES('SHA2_256',CONCAT(@Revision,':',@Changes));
 DECLARE @Edits table(id int PRIMARY KEY,countyCode varchar(40),sourceId int,referenceId int,lat decimal(9,6),lng decimal(9,6),deleted bit NOT NULL);
 INSERT @Edits (id,countyCode,sourceId,lat,lng,deleted) SELECT id,countyCode,sourceId,lat,lng,deleted FROM OPENJSON(@Changes)
 WITH(id int,countyCode varchar(40),sourceId int,lat decimal(9,6),lng decimal(9,6),deleted bit);
 IF NOT EXISTS(SELECT 1 FROM @Edits) THROW 51084,'Empty point batch.',1;
 BEGIN TRAN;
 SELECT @Current=Revision FROM dbo.GeoMapDatasets WITH (HOLDLOCK) WHERE DatasetKey=@DatasetKey;
 SET @Current=NULL;
 SELECT @Current=Revision FROM dbo.GeoMapCityPointState WITH (XLOCK,HOLDLOCK) WHERE DatasetKey=@DatasetKey;
 IF @Current IS NULL THROW 51084,'Unknown dataset.',1;
 IF EXISTS(SELECT 1 FROM dbo.GeoMapCityPointRequests WHERE DatasetKey=@DatasetKey AND RequestID=@RequestID)
 BEGIN
  IF NOT EXISTS(SELECT 1 FROM dbo.GeoMapCityPointRequests WHERE DatasetKey=@DatasetKey AND RequestID=@RequestID AND ActorID=@ActorID AND PayloadHash=@Hash)
   THROW 51085,'Request ID reused.',1;
  SELECT CONVERT(varchar(20),Revision) AS revision FROM dbo.GeoMapCityPointRequests WHERE DatasetKey=@DatasetKey AND RequestID=@RequestID;
  COMMIT;
  RETURN;
 END;
 IF @Current<>@Revision THROW 51085,'Stale revision.',1;
 UPDATE e SET referenceId=COALESCE(r.ReferenceGeoNameID,e.sourceId)
 FROM @Edits e LEFT JOIN dbo.GeoMapGeoNameReferences r
 ON r.DatasetKey=@DatasetKey AND r.GeoNameID=e.sourceId;
 IF EXISTS(SELECT 1 FROM @Edits e
 LEFT JOIN dbo.CrmCities c WITH (HOLDLOCK) ON c.CityID=e.id
 LEFT JOIN dbo.GeoMapMappings m ON m.DatasetKey=@DatasetKey AND m.CountyID=c.CountyID
 WHERE c.CityID IS NULL OR (e.deleted=0 AND (m.SourceCode IS NULL OR e.countyCode IS NULL OR e.countyCode<>m.SourceCode
 OR e.lat IS NULL OR e.lng IS NULL OR e.lat NOT BETWEEN -90 AND 90 OR e.lng NOT BETWEEN -180 AND 180)))
 THROW 51084,'Invalid city or county mapping.',1;
 IF EXISTS(SELECT 1 FROM @Edits WHERE deleted=0 AND referenceId IS NOT NULL GROUP BY referenceId HAVING COUNT(*)>1)
 OR EXISTS(SELECT 1 FROM @Edits e JOIN dbo.GeoMapCityPoints p ON p.DatasetKey=@DatasetKey AND p.ReferenceGeoNameID=e.referenceId
 WHERE e.deleted=0 AND NOT EXISTS(SELECT 1 FROM @Edits x WHERE x.id=p.CityID))
 THROW 51084,'GeoNames point already used.',1;
 DELETE p FROM dbo.GeoMapCityPoints p JOIN @Edits e ON e.id=p.CityID WHERE p.DatasetKey=@DatasetKey;
 INSERT dbo.GeoMapCityPoints(CityID,DatasetKey,CountyCode,GeoNameID,ReferenceGeoNameID,Latitude,Longitude,ModifiedBy)
 SELECT id,@DatasetKey,countyCode,sourceId,referenceId,lat,lng,@ActorID FROM @Edits WHERE deleted=0;
 SET @Current+=1;
 UPDATE dbo.GeoMapCityPointState SET Revision=@Current WHERE DatasetKey=@DatasetKey;
 INSERT dbo.GeoMapCityPointRequests(DatasetKey,RequestID,ActorID,PayloadHash,Revision) VALUES(@DatasetKey,@RequestID,@ActorID,@Hash,@Current);
 COMMIT;
 SELECT CONVERT(varchar(20),@Current) AS revision;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GeoMap_SaveMappings
 @DatasetKey varchar(64), @ActorID int, @Revision bigint, @RequestID uniqueidentifier, @Changes nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 DECLARE @Current bigint, @Hash binary(32)=HASHBYTES('SHA2_256',CONCAT(CONVERT(varchar(20),@Revision),':',@Changes));
 DECLARE @Edits table(Level tinyint NOT NULL, Id int NOT NULL, Code varchar(40) NULL, PRIMARY KEY(Level,Id));
 DECLARE @Final table(Level tinyint NOT NULL, Id int NOT NULL, Code varchar(40) NOT NULL, PRIMARY KEY(Level,Id));
 INSERT @Edits SELECT level,id,code FROM OPENJSON(@Changes) WITH(level tinyint,id int,code varchar(40));
 IF NOT EXISTS(SELECT 1 FROM @Edits) THROW 51081,'Empty batch.',1;
 BEGIN TRAN;
 SELECT @Current=Revision FROM dbo.GeoMapDatasets WITH (XLOCK,HOLDLOCK) WHERE DatasetKey=@DatasetKey;
 IF @Current IS NULL THROW 51081,'Dataset not found.',1;
 IF EXISTS(SELECT 1 FROM dbo.GeoMapMappingRequests WHERE DatasetKey=@DatasetKey AND RequestID=@RequestID)
 BEGIN
  IF NOT EXISTS(SELECT 1 FROM dbo.GeoMapMappingRequests WHERE DatasetKey=@DatasetKey AND RequestID=@RequestID AND ActorID=@ActorID AND PayloadHash=@Hash)
   THROW 51082,'Request ID already used.',1;
  SELECT CONVERT(varchar(20),Revision) AS revision FROM dbo.GeoMapMappingRequests WHERE DatasetKey=@DatasetKey AND RequestID=@RequestID;
  COMMIT;
  RETURN;
 END
 IF @Current<>@Revision THROW 51082,'Mapping revision changed.',1;
 IF EXISTS(SELECT 1 FROM @Edits e WHERE NOT (
   (e.Level=1 AND EXISTS(SELECT 1 FROM dbo.CrmProvinces WITH (HOLDLOCK) WHERE ProvinceID=e.Id))
   OR (e.Level=2 AND EXISTS(SELECT 1 FROM dbo.CrmCounties WITH (HOLDLOCK) WHERE CountyID=e.Id))
   OR (e.Level=3 AND EXISTS(SELECT 1 FROM dbo.CrmCities WITH (HOLDLOCK) WHERE CityID=e.Id))))
  THROW 51081,'Unknown geography record.',1;
 INSERT @Final SELECT k.Level,k.Id,m.SourceCode
 FROM dbo.GeoMapMappings m
 CROSS APPLY (VALUES(CASE WHEN ProvinceID IS NOT NULL THEN 1 WHEN CountyID IS NOT NULL THEN 2 ELSE 3 END, COALESCE(ProvinceID,CountyID,CityID))) k(Level,Id)
 WHERE m.DatasetKey=@DatasetKey AND NOT EXISTS(SELECT 1 FROM @Edits e WHERE e.Level=k.Level AND e.Id=k.Id);
 INSERT @Final SELECT Level,Id,Code FROM @Edits WHERE Code IS NOT NULL;
 IF EXISTS(SELECT 1 FROM @Final GROUP BY Code HAVING COUNT(*)>1) THROW 51081,'Duplicate source mapping.',1;
 IF EXISTS(
  SELECT 1 FROM @Final f
  LEFT JOIN dbo.GeoMapRegions r ON r.DatasetKey=@DatasetKey AND r.SourceCode=f.Code AND r.RegionLevel=f.Level
  LEFT JOIN dbo.CrmCounties c WITH (HOLDLOCK) ON f.Level=2 AND c.CountyID=f.Id
  LEFT JOIN dbo.CrmCities t WITH (HOLDLOCK) ON f.Level=3 AND t.CityID=f.Id
  LEFT JOIN @Final p ON p.Level=f.Level-1 AND p.Id=COALESCE(c.ProvinceID,t.CountyID)
  WHERE r.SourceCode IS NULL OR (f.Level>1 AND (p.Code IS NULL OR p.Code<>r.ParentCode))
 ) THROW 51081,'Invalid boundary or parent mapping. Include affected children in the same batch.',1;
 DELETE m FROM dbo.GeoMapMappings m INNER JOIN @Edits e
 ON (e.Level=1 AND e.Id=m.ProvinceID) OR (e.Level=2 AND e.Id=m.CountyID) OR (e.Level=3 AND e.Id=m.CityID)
 WHERE m.DatasetKey=@DatasetKey;
 INSERT dbo.GeoMapMappings(DatasetKey,SourceCode,ProvinceID,CountyID,CityID,ModifiedBy)
 SELECT @DatasetKey, Code, CASE WHEN Level=1 THEN Id END, CASE WHEN Level=2 THEN Id END, CASE WHEN Level=3 THEN Id END, @ActorID
 FROM @Edits WHERE Code IS NOT NULL;
 SET @Current+=1;
 UPDATE dbo.GeoMapDatasets SET Revision=@Current WHERE DatasetKey=@DatasetKey;
 INSERT dbo.GeoMapMappingRequests(DatasetKey,RequestID,ActorID,PayloadHash,Revision) VALUES(@DatasetKey,@RequestID,@ActorID,@Hash,@Current);
 COMMIT;
 SELECT CONVERT(varchar(20),@Current) AS revision;
END
GO

-- Public source identifiers and labels only. No CRM rows or mappings are seeded.
IF NOT EXISTS (SELECT 1 FROM dbo.GeoMapDatasets WHERE DatasetKey='irn-ocha-v01')
BEGIN
    DECLARE @Regions table (code varchar(40), level tinyint, parent varchar(40), name nvarchar(200));
    INSERT @Regions VALUES
        (N'IR001',1,NULL,N'البرز'),
        (N'IR002',1,NULL,N'اردبیل'),
        (N'IR003',1,NULL,N'بوشهر'),
        (N'IR004',1,NULL,N'چهارمحال و بختیاری'),
        (N'IR005',1,NULL,N'آذربایجان شرقی'),
        (N'IR006',1,NULL,N'فارس'),
        (N'IR007',1,NULL,N'گیلان'),
        (N'IR008',1,NULL,N'گلستان'),
        (N'IR009',1,NULL,N'همدان'),
        (N'IR010',1,NULL,N'هرمزگان'),
        (N'IR011',1,NULL,N'ایلام'),
        (N'IR012',1,NULL,N'اصفهان'),
        (N'IR013',1,NULL,N'کرمان'),
        (N'IR014',1,NULL,N'کرمانشاه'),
        (N'IR015',1,NULL,N'خوزستان'),
        (N'IR016',1,NULL,N'کهگیلویه و بویراحمد'),
        (N'IR017',1,NULL,N'کردستان'),
        (N'IR018',1,NULL,N'لرستان'),
        (N'IR019',1,NULL,N'مرکزی'),
        (N'IR020',1,NULL,N'مازندران'),
        (N'IR021',1,NULL,N'خراسان شمالی'),
        (N'IR022',1,NULL,N'قزوین'),
        (N'IR023',1,NULL,N'قم'),
        (N'IR024',1,NULL,N'خراسان رضوی'),
        (N'IR025',1,NULL,N'سمنان'),
        (N'IR026',1,NULL,N'سیستان و بلوچستان'),
        (N'IR027',1,NULL,N'خراسان جنوبی'),
        (N'IR028',1,NULL,N'تهران'),
        (N'IR029',1,NULL,N'آذربایجان غربی'),
        (N'IR030',1,NULL,N'یزد'),
        (N'IR031',1,NULL,N'زنجان'),
        (N'IR001001',2,N'IR001',N'شهرستان اشتهارد'),
        (N'IR001002',2,N'IR001',N'شهرستان فردیس'),
        (N'IR001003',2,N'IR001',N'شهرستان کرج'),
        (N'IR001004',2,N'IR001',N'شهرستان نظرآباد'),
        (N'IR001005',2,N'IR001',N'شهرستان ساوجبلاغ'),
        (N'IR001006',2,N'IR001',N'شهرستان طالقان'),
        (N'IR002001',2,N'IR002',N'شهرستان اردبیل'),
        (N'IR002002',2,N'IR002',N'شهرستان بیلهسوار'),
        (N'IR002003',2,N'IR002',N'شهرستان گرمی'),
        (N'IR002004',2,N'IR002',N'شهرستان خلخال'),
        (N'IR002005',2,N'IR002',N'شهرستان کوثر'),
        (N'IR002006',2,N'IR002',N'شهرستان مشگینشهر'),
        (N'IR002007',2,N'IR002',N'شهرستان نمین'),
        (N'IR002008',2,N'IR002',N'شهرستان نیر'),
        (N'IR002009',2,N'IR002',N'شهرستان پارس آباد'),
        (N'IR002010',2,N'IR002',N'شهرستان سرعین'),
        (N'IR003001',2,N'IR003',N'شهرستان عسلویه'),
        (N'IR003002',2,N'IR003',N'شهرستان بوشهر'),
        (N'IR003003',2,N'IR003',N'شهرستان دشتستان'),
        (N'IR003004',2,N'IR003',N'شهرستان دشتی'),
        (N'IR003006',2,N'IR003',N'شهرستان دیر'),
        (N'IR003005',2,N'IR003',N'شهرستان دیلم'),
        (N'IR003007',2,N'IR003',N'شهرستان گناوه'),
        (N'IR003008',2,N'IR003',N'شهرستان جم'),
        (N'IR003009',2,N'IR003',N'شهرستان کنگان'),
        (N'IR003010',2,N'IR003',N'شهرستان تنگستان'),
        (N'IR004001',2,N'IR004',N'شهرستان اردل'),
        (N'IR004002',2,N'IR004',N'شهرستان بن'),
        (N'IR004003',2,N'IR004',N'شهرستان بروجن'),
        (N'IR004004',2,N'IR004',N'شهرستان فارسان'),
        (N'IR004005',2,N'IR004',N'شهرستان کیار'),
        (N'IR004006',2,N'IR004',N'شهرستان کوهرنگ'),
        (N'IR004007',2,N'IR004',N'شهرستان لردگان'),
        (N'IR004008',2,N'IR004',N'شهرستان سامان'),
        (N'IR004009',2,N'IR004',N'شهرستان شهرکرد'),
        (N'IR005001',2,N'IR005',N'شهرستان اهر'),
        (N'IR005002',2,N'IR005',N'شهرستان عجبشیر'),
        (N'IR005003',2,N'IR005',N'شهرستان آذرشهر'),
        (N'IR005004',2,N'IR005',N'شهرستان بناب'),
        (N'IR005005',2,N'IR005',N'شهرستان بستان آباد'),
        (N'IR005006',2,N'IR005',N'شهرستان چاراویماق'),
        (N'IR005007',2,N'IR005',N'شهرستان هشترود'),
        (N'IR005008',2,N'IR005',N'شهرستان هریس'),
        (N'IR005009',2,N'IR005',N'شهرستان جلفا'),
        (N'IR005010',2,N'IR005',N'شهرستان کلیبر'),
        (N'IR005011',2,N'IR005',N'شهرستان خداآفرین'),
        (N'IR005012',2,N'IR005',N'شهرستان ملکان'),
        (N'IR005013',2,N'IR005',N'شهرستان مراغه'),
        (N'IR005014',2,N'IR005',N'شهرستان مرند'),
        (N'IR005015',2,N'IR005',N'شهرستان میانه'),
        (N'IR005016',2,N'IR005',N'شهرستان اسکو'),
        (N'IR005017',2,N'IR005',N'شهرستان سراب'),
        (N'IR005018',2,N'IR005',N'شهرستان شبستر'),
        (N'IR005019',2,N'IR005',N'شهرستان تبریز'),
        (N'IR005020',2,N'IR005',N'شهرستان ورزقان'),
        (N'IR006001',2,N'IR006',N'شهرستان آباده'),
        (N'IR006002',2,N'IR006',N'شهرستان ارسنجان'),
        (N'IR006003',2,N'IR006',N'شهرستان بوانات'),
        (N'IR006004',2,N'IR006',N'شهرستان داراب'),
        (N'IR006005',2,N'IR006',N'شهرستان اقلید'),
        (N'IR006006',2,N'IR006',N'شهرستان استهبان'),
        (N'IR006007',2,N'IR006',N'شهرستان فراشبند'),
        (N'IR006008',2,N'IR006',N'شهرستان فسا'),
        (N'IR006009',2,N'IR006',N'شهرستان فیروزآباد'),
        (N'IR006010',2,N'IR006',N'شهرستان گراش'),
        (N'IR006011',2,N'IR006',N'شهرستان جهرم'),
        (N'IR006012',2,N'IR006',N'شهرستان کوار'),
        (N'IR006013',2,N'IR006',N'شهرستان کازرون'),
        (N'IR006014',2,N'IR006',N'شهرستان خرامه'),
        (N'IR006015',2,N'IR006',N'شهرستان خنج'),
        (N'IR006016',2,N'IR006',N'شهرستان خرمبید'),
        (N'IR006017',2,N'IR006',N'شهرستان لامرد'),
        (N'IR006018',2,N'IR006',N'شهرستان لارستان'),
        (N'IR006019',2,N'IR006',N'شهرستان ممسنی'),
        (N'IR006020',2,N'IR006',N'شهرستان مرودشت'),
        (N'IR006021',2,N'IR006',N'شهرستان مهر'),
        (N'IR006022',2,N'IR006',N'شهرستان نی ریز'),
        (N'IR006023',2,N'IR006',N'شهرستان پاسارگاد'),
        (N'IR006024',2,N'IR006',N'شهرستان قیروکارزین'),
        (N'IR006025',2,N'IR006',N'شهرستان رستم'),
        (N'IR006026',2,N'IR006',N'شهرستان سروستان'),
        (N'IR006027',2,N'IR006',N'شهرستان سپیدان'),
        (N'IR006028',2,N'IR006',N'شهرستان شیراز'),
        (N'IR006029',2,N'IR006',N'شهرستان زریندشت'),
        (N'IR007001',2,N'IR007',N'شهرستان املش'),
        (N'IR007002',2,N'IR007',N'شهرستان آستانه اشرفیه'),
        (N'IR007003',2,N'IR007',N'شهرستان آستارا'),
        (N'IR007004',2,N'IR007',N'شهرستان بندر انزلی'),
        (N'IR007005',2,N'IR007',N'شهرستان فومن'),
        (N'IR007006',2,N'IR007',N'شهرستان لاهیجان'),
        (N'IR007007',2,N'IR007',N'شهرستان لنگرود'),
        (N'IR007008',2,N'IR007',N'شهرستان ماسال'),
        (N'IR007009',2,N'IR007',N'شهرستان رشت'),
        (N'IR007010',2,N'IR007',N'شهرستان رضوانشهر'),
        (N'IR007011',2,N'IR007',N'شهرستان رودبار'),
        (N'IR007012',2,N'IR007',N'شهرستان رودسر'),
        (N'IR007013',2,N'IR007',N'شهرستان شفت'),
        (N'IR007014',2,N'IR007',N'شهرستان سیاهکل'),
        (N'IR007015',2,N'IR007',N'شهرستان صومعه سرا'),
        (N'IR007016',2,N'IR007',N'شهرستان طوالش'),
        (N'IR008001',2,N'IR008',N'شهرستان علی آباد'),
        (N'IR008002',2,N'IR008',N'شهرستان آق قلا'),
        (N'IR008003',2,N'IR008',N'شهرستان آزادشهر'),
        (N'IR008004',2,N'IR008',N'شهرستان بندر گز'),
        (N'IR008014',2,N'IR008',N'شهرستان ترکمن'),
        (N'IR008005',2,N'IR008',N'شهرستان گالیکش'),
        (N'IR008006',2,N'IR008',N'شهرستان گمیشان'),
        (N'IR008007',2,N'IR008',N'شهرستان گنبد کاووس'),
        (N'IR008008',2,N'IR008',N'شهرستان گرگان'),
        (N'IR008009',2,N'IR008',N'شهرستان کلاله'),
        (N'IR008010',2,N'IR008',N'شهرستان کردکوی'),
        (N'IR008011',2,N'IR008',N'شهرستان مراوهتپه'),
        (N'IR008012',2,N'IR008',N'شهرستان مینودشت'),
        (N'IR008013',2,N'IR008',N'شهرستان رامیان'),
        (N'IR009001',2,N'IR009',N'شهرستان اسدآباد'),
        (N'IR009002',2,N'IR009',N'شهرستان بهار'),
        (N'IR009003',2,N'IR009',N'شهرستان فامنین'),
        (N'IR009004',2,N'IR009',N'شهرستان همدان'),
        (N'IR009005',2,N'IR009',N'شهرستان کبودرآهنگ'),
        (N'IR009006',2,N'IR009',N'شهرستان ملایر'),
        (N'IR009007',2,N'IR009',N'شهرستان نهاوند'),
        (N'IR009008',2,N'IR009',N'شهرستان رزن'),
        (N'IR009009',2,N'IR009',N'شهرستان تویسرکان'),
        (N'IR010001',2,N'IR010',N'شهرستان ابوموسی'),
        (N'IR010002',2,N'IR010',N'شهرستان بندرعباس'),
        (N'IR010003',2,N'IR010',N'شهرستان بندر لنگه'),
        (N'IR010004',2,N'IR010',N'شهرستان بشاگرد'),
        (N'IR010005',2,N'IR010',N'شهرستان بستک'),
        (N'IR010006',2,N'IR010',N'شهرستان حاجیآباد'),
        (N'IR010007',2,N'IR010',N'شهرستان جاسک'),
        (N'IR010008',2,N'IR010',N'شهرستان خمیر'),
        (N'IR010009',2,N'IR010',N'شهرستان میناب'),
        (N'IR010010',2,N'IR010',N'شهرستان پارسیان'),
        (N'IR010011',2,N'IR010',N'شهرستان قشم'),
        (N'IR010012',2,N'IR010',N'شهرستان رودان'),
        (N'IR010013',2,N'IR010',N'شهرستان سیریک'),
        (N'IR011001',2,N'IR011',N'شهرستان آبدانان'),
        (N'IR011002',2,N'IR011',N'شهرستان بدره'),
        (N'IR011004',2,N'IR011',N'شهرستان درهشهر'),
        (N'IR011005',2,N'IR011',N'شهرستان دهلران'),
        (N'IR011006',2,N'IR011',N'شهرستان ایوان'),
        (N'IR011007',2,N'IR011',N'شهرستان ایلام'),
        (N'IR011008',2,N'IR011',N'شهرستان ملکشاهی'),
        (N'IR011009',2,N'IR011',N'شهرستان مهران'),
        (N'IR011003',2,N'IR011',N'شهرستان چرداول'),
        (N'IR011010',2,N'IR011',N'شهرستان سیروان'),
        (N'IR012001',2,N'IR012',N'شهرستان آران وبیدگل'),
        (N'IR012002',2,N'IR012',N'شهرستان اردستان'),
        (N'IR012004',2,N'IR012',N'شهرستان بوئین ومیاندشت'),
        (N'IR012003',2,N'IR012',N'شهرستان برخوار'),
        (N'IR012005',2,N'IR012',N'شهرستان چادگان'),
        (N'IR012006',2,N'IR012',N'شهرستان دهاقان'),
        (N'IR012007',2,N'IR012',N'شهرستان فلاورجان'),
        (N'IR012008',2,N'IR012',N'شهرستان فریدن'),
        (N'IR012009',2,N'IR012',N'شهرستان فریدون شهر'),
        (N'IR012010',2,N'IR012',N'شهرستان گلپایگان'),
        (N'IR012011',2,N'IR012',N'شهرستان اصفهان'),
        (N'IR012012',2,N'IR012',N'شهرستان کاشان'),
        (N'IR012013',2,N'IR012',N'شهرستان خوانسار'),
        (N'IR012014',2,N'IR012',N'شهرستان خمینی شهر'),
        (N'IR012015',2,N'IR012',N'شهرستان خوروبیابانک'),
        (N'IR012016',2,N'IR012',N'شهرستان لنجان'),
        (N'IR012017',2,N'IR012',N'شهرستان مبارکه'),
        (N'IR012018',2,N'IR012',N'شهرستان نائین'),
        (N'IR012019',2,N'IR012',N'شهرستان نجف آباد'),
        (N'IR012020',2,N'IR012',N'شهرستان نطنز'),
        (N'IR012022',2,N'IR012',N'شهرستان سمیرم'),
        (N'IR012023',2,N'IR012',N'شهرستان شاهین شهرومیمه'),
        (N'IR012021',2,N'IR012',N'شهرستان شهرضا'),
        (N'IR012024',2,N'IR012',N'شهرستان تیران وکرون'),
        (N'IR013001',2,N'IR013',N'شهرستان انار'),
        (N'IR013002',2,N'IR013',N'شهرستان عنبرآباد'),
        (N'IR013003',2,N'IR013',N'شهرستان ارزوئیه'),
        (N'IR013004',2,N'IR013',N'شهرستان بافت'),
        (N'IR013005',2,N'IR013',N'شهرستان بم'),
        (N'IR013006',2,N'IR013',N'شهرستان بردسیر'),
        (N'IR013007',2,N'IR013',N'شهرستان فهرج'),
        (N'IR013008',2,N'IR013',N'شهرستان فاریاب'),
        (N'IR013009',2,N'IR013',N'شهرستان قلعهگنج'),
        (N'IR013010',2,N'IR013',N'شهرستان جیرفت'),
        (N'IR013011',2,N'IR013',N'شهرستان کهنوج'),
        (N'IR013012',2,N'IR013',N'شهرستان کرمان'),
        (N'IR013013',2,N'IR013',N'شهرستان کوهبنان'),
        (N'IR013014',2,N'IR013',N'شهرستان منوجان'),
        (N'IR013015',2,N'IR013',N'شهرستان نرماشیر'),
        (N'IR013016',2,N'IR013',N'شهرستان رابر'),
        (N'IR013017',2,N'IR013',N'شهرستان رفسنجان'),
        (N'IR013018',2,N'IR013',N'شهرستان راور'),
        (N'IR013019',2,N'IR013',N'شهرستان ریگان'),
        (N'IR013020',2,N'IR013',N'شهرستان رودبار جنوب'),
        (N'IR013021',2,N'IR013',N'شهرستان شهربابک'),
        (N'IR013022',2,N'IR013',N'شهرستان سیرجان'),
        (N'IR013023',2,N'IR013',N'شهرستان زرند'),
        (N'IR014001',2,N'IR014',N'شهرستان دالاهو'),
        (N'IR014003',2,N'IR014',N'شهرستان گیلانغرب'),
        (N'IR014004',2,N'IR014',N'شهرستان هرسین'),
        (N'IR014002',2,N'IR014',N'شهرستان اسلام آبادغرب'),
        (N'IR014005',2,N'IR014',N'شهرستان جوانرود'),
        (N'IR014006',2,N'IR014',N'شهرستان کنگاور'),
        (N'IR014007',2,N'IR014',N'شهرستان کرمانشاه'),
        (N'IR014008',2,N'IR014',N'شهرستان پاوه'),
        (N'IR014009',2,N'IR014',N'شهرستان قصر شیرین'),
        (N'IR014010',2,N'IR014',N'شهرستان روانسر'),
        (N'IR014011',2,N'IR014',N'شهرستان صحنه'),
        (N'IR014013',2,N'IR014',N'شهرستان سرپل ذهاب'),
        (N'IR014012',2,N'IR014',N'شهرستان ثلاث باباجانی'),
        (N'IR014014',2,N'IR014',N'شهرستان سنقر'),
        (N'IR015001',2,N'IR015',N'شهرستان آبادان'),
        (N'IR015002',2,N'IR015',N'شهرستان آغاجاری'),
        (N'IR015003',2,N'IR015',N'شهرستان اهواز'),
        (N'IR015004',2,N'IR015',N'شهرستان اندیکا'),
        (N'IR015005',2,N'IR015',N'شهرستان اندیمشک'),
        (N'IR015006',2,N'IR015',N'شهرستان باغملک'),
        (N'IR015008',2,N'IR015',N'شهرستان باوی'),
        (N'IR015009',2,N'IR015',N'شهرستان بهبهان'),
        (N'IR015010',2,N'IR015',N'شهرستان دشت آزادگان'),
        (N'IR015011',2,N'IR015',N'شهرستان دزفول'),
        (N'IR015012',2,N'IR015',N'شهرستان گتوند'),
        (N'IR015013',2,N'IR015',N'شهرستان هفتکل'),
        (N'IR015014',2,N'IR015',N'شهرستان حمیدیه'),
        (N'IR015015',2,N'IR015',N'شهرستان هندیجان'),
        (N'IR015016',2,N'IR015',N'شهرستان هویزه'),
        (N'IR015017',2,N'IR015',N'شهرستان ایذه'),
        (N'IR015018',2,N'IR015',N'شهرستان کارون'),
        (N'IR015019',2,N'IR015',N'شهرستان خرمشهر'),
        (N'IR015020',2,N'IR015',N'شهرستان لالی'),
        (N'IR015007',2,N'IR015',N'شهرستان بندر ماهشهر'),
        (N'IR015021',2,N'IR015',N'شهرستان مسجدسلیمان'),
        (N'IR015022',2,N'IR015',N'شهرستان امیدیه'),
        (N'IR015023',2,N'IR015',N'شهرستان رامهرمز'),
        (N'IR015024',2,N'IR015',N'شهرستان رامشیر'),
        (N'IR015025',2,N'IR015',N'شهرستان شادگان'),
        (N'IR015026',2,N'IR015',N'شهرستان شوش'),
        (N'IR015027',2,N'IR015',N'شهرستان شوشتر'),
        (N'IR016001',2,N'IR016',N'شهرستان بهمئی'),
        (N'IR016002',2,N'IR016',N'شهرستان باشت'),
        (N'IR016004',2,N'IR016',N'شهرستان چرام'),
        (N'IR016005',2,N'IR016',N'شهرستان دنا'),
        (N'IR016006',2,N'IR016',N'شهرستان گچساران'),
        (N'IR016007',2,N'IR016',N'شهرستان کهگیلویه'),
        (N'IR016008',2,N'IR016',N'شهرستان لنده'),
        (N'IR016003',2,N'IR016',N'شهرستان بویراحمد'),
        (N'IR017001',2,N'IR017',N'شهرستان بانه'),
        (N'IR017002',2,N'IR017',N'شهرستان بیجار'),
        (N'IR017003',2,N'IR017',N'شهرستان دهگلان'),
        (N'IR017004',2,N'IR017',N'شهرستان دیواندره'),
        (N'IR017006',2,N'IR017',N'شهرستان کامیاران'),
        (N'IR017007',2,N'IR017',N'شهرستان مریوان'),
        (N'IR017005',2,N'IR017',N'شهرستان قروه'),
        (N'IR017008',2,N'IR017',N'شهرستان سنندج'),
        (N'IR017009',2,N'IR017',N'شهرستان سقز'),
        (N'IR017010',2,N'IR017',N'شهرستان سروآباد'),
        (N'IR018001',2,N'IR018',N'شهرستان الیگودرز'),
        (N'IR018002',2,N'IR018',N'شهرستان ازنا'),
        (N'IR018003',2,N'IR018',N'شهرستان بروجرد'),
        (N'IR018004',2,N'IR018',N'شهرستان دلفان'),
        (N'IR018006',2,N'IR018',N'شهرستان دورود'),
        (N'IR018005',2,N'IR018',N'شهرستان دوره'),
        (N'IR018007',2,N'IR018',N'شهرستان خرمآباد'),
        (N'IR018008',2,N'IR018',N'شهرستان کوهدشت'),
        (N'IR018009',2,N'IR018',N'شهرستان پلدختر'),
        (N'IR018010',2,N'IR018',N'شهرستان رومشکان'),
        (N'IR018011',2,N'IR018',N'شهرستان سلسله'),
        (N'IR019001',2,N'IR019',N'شهرستان اراک'),
        (N'IR019002',2,N'IR019',N'شهرستان آشتیان'),
        (N'IR019003',2,N'IR019',N'شهرستان دلیجان'),
        (N'IR019004',2,N'IR019',N'شهرستان فراهان'),
        (N'IR019005',2,N'IR019',N'شهرستان خمین'),
        (N'IR019006',2,N'IR019',N'شهرستان خنداب'),
        (N'IR019007',2,N'IR019',N'شهرستان کمیجان'),
        (N'IR019008',2,N'IR019',N'شهرستان محلات'),
        (N'IR019009',2,N'IR019',N'شهرستان ساوه'),
        (N'IR019010',2,N'IR019',N'شهرستان شازند'),
        (N'IR019011',2,N'IR019',N'شهرستان تفرش'),
        (N'IR019012',2,N'IR019',N'شهرستان زرندیه'),
        (N'IR020001',2,N'IR020',N'شهرستان عباس آباد'),
        (N'IR020002',2,N'IR020',N'شهرستان آمل'),
        (N'IR020003',2,N'IR020',N'شهرستان بابل'),
        (N'IR020004',2,N'IR020',N'شهرستان بابلسر'),
        (N'IR020005',2,N'IR020',N'شهرستان بهشهر'),
        (N'IR020006',2,N'IR020',N'شهرستان چالوس'),
        (N'IR020007',2,N'IR020',N'شهرستان فریدونکنار'),
        (N'IR020008',2,N'IR020',N'شهرستان گلوگاه'),
        (N'IR020010',2,N'IR020',N'شهرستان جویبار'),
        (N'IR020011',2,N'IR020',N'شهرستان کلاردشت'),
        (N'IR020012',2,N'IR020',N'شهرستان محمودآباد'),
        (N'IR020013',2,N'IR020',N'شهرستان میاندورود'),
        (N'IR020014',2,N'IR020',N'شهرستان نکا'),
        (N'IR020019',2,N'IR020',N'شهرستان سوادکوه شمالی'),
        (N'IR020015',2,N'IR020',N'شهرستان نوشهر'),
        (N'IR020016',2,N'IR020',N'شهرستان نور'),
        (N'IR020009',2,N'IR020',N'شهرستان قائمشهر'),
        (N'IR020017',2,N'IR020',N'شهرستان رامسر'),
        (N'IR020018',2,N'IR020',N'شهرستان ساری'),
        (N'IR020020',2,N'IR020',N'شهرستان سوادکوه'),
        (N'IR020021',2,N'IR020',N'شهرستان سیمرغ'),
        (N'IR020022',2,N'IR020',N'شهرستان تنکابن'),
        (N'IR021001',2,N'IR021',N'شهرستان بجنورد'),
        (N'IR021002',2,N'IR021',N'شهرستان اسفراین'),
        (N'IR021003',2,N'IR021',N'شهرستان فاروج'),
        (N'IR021004',2,N'IR021',N'شهرستان گرمه'),
        (N'IR021005',2,N'IR021',N'شهرستان جاجرم'),
        (N'IR021006',2,N'IR021',N'شهرستان مانه وسملقان'),
        (N'IR021007',2,N'IR021',N'شهرستان رازوجرگلان'),
        (N'IR021008',2,N'IR021',N'شهرستان شیروان'),
        (N'IR022001',2,N'IR022',N'شهرستان آبیک'),
        (N'IR022002',2,N'IR022',N'شهرستان البرز'),
        (N'IR022003',2,N'IR022',N'شهرستان آوج'),
        (N'IR022004',2,N'IR022',N'شهرستان بوئین زهرا'),
        (N'IR022005',2,N'IR022',N'شهرستان قزوین'),
        (N'IR022006',2,N'IR022',N'شهرستان تاکستان'),
        (N'IR023001',2,N'IR023',N'شهرستان قم'),
        (N'IR024001',2,N'IR024',N'شهرستان بجستان'),
        (N'IR024002',2,N'IR024',N'شهرستان باخرز'),
        (N'IR024003',2,N'IR024',N'شهرستان بردسکن'),
        (N'IR024005',2,N'IR024',N'شهرستان چناران'),
        (N'IR024006',2,N'IR024',N'شهرستان درگز'),
        (N'IR024007',2,N'IR024',N'شهرستان داورزن'),
        (N'IR024008',2,N'IR024',N'شهرستان فریمان'),
        (N'IR024009',2,N'IR024',N'شهرستان فیروزه'),
        (N'IR024010',2,N'IR024',N'شهرستان گناباد'),
        (N'IR024011',2,N'IR024',N'شهرستان جغتای'),
        (N'IR024012',2,N'IR024',N'شهرستان جوین'),
        (N'IR024013',2,N'IR024',N'شهرستان کلات'),
        (N'IR024014',2,N'IR024',N'شهرستان کاشمر'),
        (N'IR024015',2,N'IR024',N'شهرستان خواف'),
        (N'IR024016',2,N'IR024',N'شهرستان خلیل آباد'),
        (N'IR024017',2,N'IR024',N'شهرستان خوشاب'),
        (N'IR024018',2,N'IR024',N'شهرستان مه ولات'),
        (N'IR024019',2,N'IR024',N'شهرستان مشهد'),
        (N'IR024020',2,N'IR024',N'شهرستان نیشابور'),
        (N'IR024021',2,N'IR024',N'شهرستان قوچان'),
        (N'IR024022',2,N'IR024',N'شهرستان رشتخوار'),
        (N'IR024023',2,N'IR024',N'شهرستان سبزوار'),
        (N'IR024024',2,N'IR024',N'شهرستان سرخس'),
        (N'IR024025',2,N'IR024',N'شهرستان تایباد'),
        (N'IR024026',2,N'IR024',N'شهرستان تربت حیدریه'),
        (N'IR024027',2,N'IR024',N'شهرستان تربت جام'),
        (N'IR024004',2,N'IR024',N'شهرستان بینالود'),
        (N'IR024028',2,N'IR024',N'شهرستان زاوه'),
        (N'IR025001',2,N'IR025',N'شهرستان آرادان'),
        (N'IR025002',2,N'IR025',N'شهرستان دامغان'),
        (N'IR025003',2,N'IR025',N'شهرستان گرمسار'),
        (N'IR025004',2,N'IR025',N'شهرستان مهدی شهر'),
        (N'IR025005',2,N'IR025',N'شهرستان میامی'),
        (N'IR025006',2,N'IR025',N'شهرستان سمنان'),
        (N'IR025008',2,N'IR025',N'شهرستان شاهرود'),
        (N'IR025009',2,N'IR025',N'شهرستان سرخه'),
        (N'IR026001',2,N'IR026',N'شهرستان چابهار'),
        (N'IR026002',2,N'IR026',N'شهرستان دلگان'),
        (N'IR026003',2,N'IR026',N'شهرستان فنوج'),
        (N'IR026013',2,N'IR026',N'شهرستان قصرقند'),
        (N'IR026004',2,N'IR026',N'شهرستان هامون'),
        (N'IR026005',2,N'IR026',N'شهرستان هیرمند'),
        (N'IR026006',2,N'IR026',N'شهرستان ایرانشهر'),
        (N'IR026007',2,N'IR026',N'شهرستان خاش'),
        (N'IR026008',2,N'IR026',N'شهرستان کنارک'),
        (N'IR026009',2,N'IR026',N'شهرستان مهرستان'),
        (N'IR026010',2,N'IR026',N'شهرستان میرجاوه'),
        (N'IR026011',2,N'IR026',N'شهرستان نیکشهر'),
        (N'IR026012',2,N'IR026',N'شهرستان نیمروز'),
        (N'IR026014',2,N'IR026',N'شهرستان سراوان'),
        (N'IR026015',2,N'IR026',N'شهرستان سرباز'),
        (N'IR026016',2,N'IR026',N'شهرستان سیب وسوران'),
        (N'IR026017',2,N'IR026',N'شهرستان زابل'),
        (N'IR026019',2,N'IR026',N'شهرستان زاهدان'),
        (N'IR026018',2,N'IR026',N'شهرستان زهک'),
        (N'IR027001',2,N'IR027',N'شهرستان بیرجند'),
        (N'IR027002',2,N'IR027',N'شهرستان بشرویه'),
        (N'IR027003',2,N'IR027',N'شهرستان درمیان'),
        (N'IR027004',2,N'IR027',N'شهرستان فردوس'),
        (N'IR027006',2,N'IR027',N'شهرستان خوسف'),
        (N'IR027007',2,N'IR027',N'شهرستان نهبندان'),
        (N'IR027005',2,N'IR027',N'شهرستان قائنات'),
        (N'IR027008',2,N'IR027',N'شهرستان سرایان'),
        (N'IR027009',2,N'IR027',N'شهرستان سربیشه'),
        (N'IR027010',2,N'IR027',N'شهرستان طبس'),
        (N'IR027011',2,N'IR027',N'شهرستان زیرکوه'),
        (N'IR028001',2,N'IR028',N'شهرستان بهارستان'),
        (N'IR028002',2,N'IR028',N'شهرستان دماوند'),
        (N'IR028003',2,N'IR028',N'شهرستان فیروزکوه'),
        (N'IR028005',2,N'IR028',N'شهرستان اسلامشهر'),
        (N'IR028006',2,N'IR028',N'شهرستان ملارد'),
        (N'IR028007',2,N'IR028',N'شهرستان پاکدشت'),
        (N'IR028008',2,N'IR028',N'شهرستان پردیس'),
        (N'IR028009',2,N'IR028',N'شهرستان پیشوا'),
        (N'IR028004',2,N'IR028',N'شهرستان قرچک'),
        (N'IR028011',2,N'IR028',N'شهرستان ری'),
        (N'IR028012',2,N'IR028',N'شهرستان رباط کریم'),
        (N'IR028010',2,N'IR028',N'شهرستان قدس'),
        (N'IR028013',2,N'IR028',N'شهرستان شهریار'),
        (N'IR028014',2,N'IR028',N'شهرستان شمیرانات'),
        (N'IR028015',2,N'IR028',N'شهرستان تهران'),
        (N'IR028016',2,N'IR028',N'شهرستان ورامین'),
        (N'IR029002',2,N'IR029',N'شهرستان بوکان'),
        (N'IR029003',2,N'IR029',N'شهرستان چالدران'),
        (N'IR029004',2,N'IR029',N'شهرستان چایپاره'),
        (N'IR029005',2,N'IR029',N'شهرستان خوی'),
        (N'IR029006',2,N'IR029',N'شهرستان مهاباد'),
        (N'IR029007',2,N'IR029',N'شهرستان ماکو'),
        (N'IR029008',2,N'IR029',N'شهرستان میاندوآب'),
        (N'IR029009',2,N'IR029',N'شهرستان نقده'),
        (N'IR029001',2,N'IR029',N'شهرستان اشنویه'),
        (N'IR029010',2,N'IR029',N'شهرستان پیرانشهر'),
        (N'IR029011',2,N'IR029',N'شهرستان پلدشت'),
        (N'IR029012',2,N'IR029',N'شهرستان سلماس'),
        (N'IR029013',2,N'IR029',N'شهرستان سردشت'),
        (N'IR029014',2,N'IR029',N'شهرستان شاهیندژ'),
        (N'IR029015',2,N'IR029',N'شهرستان شوط'),
        (N'IR029016',2,N'IR029',N'شهرستان تکاب'),
        (N'IR029017',2,N'IR029',N'شهرستان ارومیه'),
        (N'IR030001',2,N'IR030',N'شهرستان ابرکوه'),
        (N'IR030002',2,N'IR030',N'شهرستان اردکان'),
        (N'IR030003',2,N'IR030',N'شهرستان اشکذر'),
        (N'IR030004',2,N'IR030',N'شهرستان بافق'),
        (N'IR030005',2,N'IR030',N'شهرستان بهاباد'),
        (N'IR030006',2,N'IR030',N'شهرستان خاتم'),
        (N'IR030007',2,N'IR030',N'شهرستان مهریز'),
        (N'IR030008',2,N'IR030',N'شهرستان میبد'),
        (N'IR030009',2,N'IR030',N'شهرستان تفت'),
        (N'IR030010',2,N'IR030',N'شهرستان یزد'),
        (N'IR031001',2,N'IR031',N'شهرستان ابهر'),
        (N'IR031002',2,N'IR031',N'شهرستان ایجرود'),
        (N'IR031003',2,N'IR031',N'شهرستان خدابنده'),
        (N'IR031004',2,N'IR031',N'شهرستان خرمدره'),
        (N'IR031005',2,N'IR031',N'شهرستان ماه نشان'),
        (N'IR031006',2,N'IR031',N'شهرستان سلطانیه'),
        (N'IR031007',2,N'IR031',N'شهرستان طارم'),
        (N'IR031008',2,N'IR031',N'شهرستان زنجان');
    DECLARE @RegionsJson nvarchar(max) = (SELECT * FROM @Regions FOR JSON PATH);
    EXEC dbo.sp_GeoMap_ImportRegions 'irn-ocha-v01', N'OCHA / HDX Iran administrative boundaries', @RegionsJson;
END;
IF (SELECT COUNT(*) FROM dbo.GeoMapRegions WHERE DatasetKey='irn-ocha-v01' AND RegionLevel=1)<>31
 OR (SELECT COUNT(*) FROM dbo.GeoMapRegions WHERE DatasetKey='irn-ocha-v01' AND RegionLevel=2)<>429
    THROW 51081, 'Unexpected OCHA reference dataset. Existing mappings were preserved.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.GeoMapCityPointState WHERE DatasetKey='irn-ocha-v01')
    INSERT dbo.GeoMapCityPointState (DatasetKey,Revision) VALUES ('irn-ocha-v01',0);
GO
DECLARE @References table(DatasetKey varchar(64), GeoNameID int, ReferenceGeoNameID int, PRIMARY KEY (DatasetKey,GeoNameID));
INSERT @References VALUES
        ('irn-ocha-v01',14276,14276),
        ('irn-ocha-v01',33525,143129),
        ('irn-ocha-v01',116745,116745),
        ('irn-ocha-v01',117599,14276),
        ('irn-ocha-v01',118367,118367),
        ('irn-ocha-v01',120369,116745),
        ('irn-ocha-v01',120695,9260882),
        ('irn-ocha-v01',121861,121861),
        ('irn-ocha-v01',121966,121966),
        ('irn-ocha-v01',125028,9478811),
        ('irn-ocha-v01',125236,125236),
        ('irn-ocha-v01',125438,125438),
        ('irn-ocha-v01',125439,125438),
        ('irn-ocha-v01',127834,127834),
        ('irn-ocha-v01',128476,6861211),
        ('irn-ocha-v01',129479,129479),
        ('irn-ocha-v01',130242,6746969),
        ('irn-ocha-v01',135878,135878),
        ('irn-ocha-v01',140839,140839),
        ('irn-ocha-v01',143129,143129),
        ('irn-ocha-v01',403656,403656),
        ('irn-ocha-v01',418851,418851),
        ('irn-ocha-v01',1159431,1159431),
        ('irn-ocha-v01',6650455,127834),
        ('irn-ocha-v01',6652974,121966),
        ('irn-ocha-v01',6654648,140839),
        ('irn-ocha-v01',6663030,121861),
        ('irn-ocha-v01',6666859,118367),
        ('irn-ocha-v01',6667066,418851),
        ('irn-ocha-v01',6746708,135878),
        ('irn-ocha-v01',6746969,6746969),
        ('irn-ocha-v01',6861211,6861211),
        ('irn-ocha-v01',7047716,1159431),
        ('irn-ocha-v01',7537092,125236),
        ('irn-ocha-v01',9260882,9260882),
        ('irn-ocha-v01',9277719,403656),
        ('irn-ocha-v01',9478811,9478811),
        ('irn-ocha-v01',11473468,129479);
IF EXISTS (SELECT 1 FROM @References s JOIN dbo.GeoMapGeoNameReferences r ON r.DatasetKey=s.DatasetKey AND r.GeoNameID=s.GeoNameID
           WHERE r.ReferenceGeoNameID<>s.ReferenceGeoNameID)
    THROW 51084,'Conflicting GeoNames equivalence reference.',1;
INSERT dbo.GeoMapGeoNameReferences(DatasetKey,GeoNameID,ReferenceGeoNameID)
SELECT s.DatasetKey,s.GeoNameID,s.ReferenceGeoNameID FROM @References s
WHERE NOT EXISTS(SELECT 1 FROM dbo.GeoMapGeoNameReferences r WHERE r.DatasetKey=s.DatasetKey AND r.GeoNameID=s.GeoNameID);
GO
IF EXISTS (
    SELECT 1 FROM dbo.GeoMapCityPoints p
    LEFT JOIN dbo.GeoMapGeoNameReferences r ON r.DatasetKey=p.DatasetKey AND r.GeoNameID=p.GeoNameID
    WHERE p.GeoNameID IS NOT NULL
    GROUP BY p.DatasetKey,COALESCE(r.ReferenceGeoNameID,p.GeoNameID) HAVING COUNT(*)>1
)
    THROW 51084,'Conflicting GeoNames links. Resolve explicitly before rerunning the upgrade.',1;
UPDATE p SET ReferenceGeoNameID=COALESCE(r.ReferenceGeoNameID,p.GeoNameID)
FROM dbo.GeoMapCityPoints p
LEFT JOIN dbo.GeoMapGeoNameReferences r ON r.DatasetKey=p.DatasetKey AND r.GeoNameID=p.GeoNameID
WHERE p.GeoNameID IS NOT NULL AND p.ReferenceGeoNameID IS NULL;
IF OBJECT_ID(N'dbo.CK_GeoMapCityPoints_ReferenceGeoName', N'C') IS NULL
    ALTER TABLE dbo.GeoMapCityPoints ADD CONSTRAINT CK_GeoMapCityPoints_ReferenceGeoName
        CHECK ((GeoNameID IS NULL AND ReferenceGeoNameID IS NULL)
            OR (GeoNameID IS NOT NULL AND ReferenceGeoNameID IS NOT NULL AND ReferenceGeoNameID>0));

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.GeoMapCityPoints') AND name=N'UX_GeoMapCityPoints_ReferenceGeoName')
    CREATE UNIQUE INDEX UX_GeoMapCityPoints_ReferenceGeoName ON dbo.GeoMapCityPoints([DatasetKey],[ReferenceGeoNameID]) WHERE ([ReferenceGeoNameID] IS NOT NULL);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.GeoMapCityPoints') AND name=N'UX_GeoMapCityPoints_Source')
    CREATE UNIQUE INDEX UX_GeoMapCityPoints_Source ON dbo.GeoMapCityPoints([DatasetKey],[GeoNameID]) WHERE ([GeoNameID] IS NOT NULL);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.GeoMapMappings') AND name=N'UX_GeoMapMappingsCity')
    CREATE UNIQUE INDEX UX_GeoMapMappingsCity ON dbo.GeoMapMappings([DatasetKey],[CityID]) WHERE ([CityID] IS NOT NULL);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.GeoMapMappings') AND name=N'UX_GeoMapMappingsCounty')
    CREATE UNIQUE INDEX UX_GeoMapMappingsCounty ON dbo.GeoMapMappings([DatasetKey],[CountyID]) WHERE ([CountyID] IS NOT NULL);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.GeoMapMappings') AND name=N'UX_GeoMapMappingsProvince')
    CREATE UNIQUE INDEX UX_GeoMapMappingsProvince ON dbo.GeoMapMappings([DatasetKey],[ProvinceID]) WHERE ([ProvinceID] IS NOT NULL);
GO
DECLARE @Parent int, @MapMenu int, @ParentCount int, @MapCount int;
SELECT @Parent=MIN(MenuID),@ParentCount=COUNT(*)
FROM dbo.Menu WHERE IsActive=1 AND LTRIM(RTRIM(MenuTitle))=N'گزارشات پویا' AND NULLIF(TRIM(Url),N'') IS NULL;
IF @ParentCount<>1 THROW 51086,'Identify a unique active Dynamic Reports menu before running this patch.',1;
SELECT @MapMenu=MIN(MenuID),@MapCount=COUNT(*) FROM dbo.Menu WHERE TRIM('/' FROM LTRIM(RTRIM(Url)))=N'geo-map';
IF @MapCount>1 THROW 51086,'Multiple geo-map menu items already exist.',1;
IF @MapCount=0
BEGIN
    EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'نقشه تعاملی',@MenuKind=N'PAGE',
        @Url=N'/geo-map',@Icon=N'EnvironmentOutlined',@SortOrder=1;
    SELECT @MapMenu=MenuID FROM dbo.Menu WHERE ParentID=@Parent AND Url=N'/geo-map' AND IsActive=1;
END;
IF @MapMenu IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Menu WHERE MenuID=@MapMenu AND ParentID=@Parent AND IsActive=1)
    THROW 51086,'Existing geo-map menu must be active under Dynamic Reports.',1;
INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT r.RoleID,@MapMenu,1,1 FROM dbo.Roles r
WHERE r.IsActive=1 AND REPLACE(REPLACE(TRIM(r.RoleName),N'ي',N'ی'),N'ك',N'ک')=N'مدیر سیستم'
 AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus rm WHERE rm.RoleID=r.RoleID AND rm.MenuID=@MapMenu);
