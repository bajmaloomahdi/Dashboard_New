DECLARE @folder int, @page int;
IF NOT EXISTS (SELECT 1 FROM dbo.Roles WHERE RoleID = 1 AND IsActive = 1)
    THROW 51000, 'Active administrator role not found.', 1;

SELECT @folder = MenuID FROM dbo.Menu
WHERE ParentID IS NULL AND MenuTitle = N'بازرگانی و فروش' AND MenuKind = N'FOLDER' AND IsActive = 1;
IF @folder IS NULL
    EXEC dbo.sp_InsertMenu @ParentID = NULL, @MenuTitle = N'بازرگانی و فروش',
        @MenuKind = N'FOLDER', @Icon = N'ShoppingCartOutlined', @SortOrder = 80;

SELECT @folder = MenuID FROM dbo.Menu
WHERE ParentID IS NULL AND MenuTitle = N'بازرگانی و فروش' AND MenuKind = N'FOLDER' AND IsActive = 1;
IF @folder IS NULL THROW 51001, 'Commerce menu was not created.', 1;

IF NOT EXISTS (SELECT 1 FROM dbo.Menu WHERE Url = N'/commerce/packaging')
    EXEC dbo.sp_InsertMenu @ParentID = @folder, @MenuTitle = N'تعریف بسته‌بندی',
        @MenuKind = N'PAGE', @Url = N'/commerce/packaging', @Icon = N'InboxOutlined', @SortOrder = 1;

SELECT @page = MenuID FROM dbo.Menu
WHERE ParentID = @folder AND Url = N'/commerce/packaging' AND IsActive = 1;
IF @page IS NULL THROW 51002, 'Packaging submenu was not created under the commerce menu.', 1;

INSERT INTO dbo.RoleMenus (RoleID, MenuID, CanView, IsActive)
SELECT 1, ids.MenuID, 1, 1
FROM (VALUES (@folder), (@page)) AS ids(MenuID)
WHERE NOT EXISTS (SELECT 1 FROM dbo.RoleMenus rm WHERE rm.RoleID = 1 AND rm.MenuID = ids.MenuID);
GO
