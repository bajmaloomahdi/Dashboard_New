<?php

use App\Http\Controllers\AuthController;
use App\Http\Controllers\CalendarController;
use App\Http\Controllers\Commerce\DiscountController;
use App\Http\Controllers\Commerce\GiftController;
use App\Http\Controllers\Commerce\OrderSimulatorController;
use App\Http\Controllers\Commerce\PricingController;
use App\Http\Controllers\Commerce\ReceivedOrderStatusController;
use App\Http\Controllers\Commerce\ShopController;
use App\Http\Controllers\Commerce\VisitorController;
use App\Http\Controllers\Commerce\ProductController;
use App\Http\Controllers\MasterParameterController;
use App\Http\Controllers\MenuController;
use App\Http\Controllers\MessageController;
use App\Http\Controllers\NotificationSnoozeController;
use App\Http\Controllers\MessageStatusController;
use App\Http\Controllers\MessageTemplateController;
use App\Http\Controllers\MessageTypeController;
use App\Http\Controllers\OrganizationalUnitController;
use App\Http\Controllers\PositionController;
use App\Http\Controllers\ProfileController;
use App\Http\Controllers\ReportController;
use App\Http\Controllers\ReportManagementController;
use App\Http\Controllers\RoleController;
use App\Http\Controllers\UserController;
use App\Http\Controllers\UserPositionController;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Route;
use Inertia\Inertia;
use App\Http\Controllers\CompanyController;
use App\Http\Controllers\Crm\CrmAddressController;
use App\Http\Controllers\Crm\CrmBrandController;
use App\Http\Controllers\Crm\CrmDeleteController;
use App\Http\Controllers\Crm\CrmClassificationController;
use App\Http\Controllers\Crm\CrmContactController;
use App\Http\Controllers\Crm\CrmDirectoryController;
use App\Http\Controllers\Crm\CrmGeographyController;
use App\Http\Controllers\Crm\GeoMapStatisticsController;
use App\Services\Crm\GeographyAccess;
use App\Http\Middleware\RequireMenuAccess;
use App\Http\Controllers\Crm\CrmInteractionController;
use App\Http\Controllers\Crm\CrmProductCategoryController;
use App\Http\Controllers\Crm\CrmPartyClassificationController;
use App\Http\Controllers\Crm\CrmPartyController;
use App\Http\Controllers\Crm\CrmPersonController;
use App\Http\Controllers\MsgPriorityController;
use App\Http\Controllers\ProjectsController;
use App\Http\Controllers\Process\ProcessConditionFieldController;
use App\Http\Controllers\Process\ProcessDefinitionController;
use App\Http\Controllers\Process\ProcessEntityTypeController;
use App\Http\Controllers\Process\ProcessInstanceController;
use App\Http\Controllers\Process\ProcessLetterTemplateController;
use App\Http\Controllers\Process\ProcessTemplateParameterController;
use App\Http\Controllers\Process\ProcessVersionController;
use App\Http\Controllers\Workflow\WorkflowCategoryController;
use App\Http\Controllers\Workflow\WorkflowConditionFieldController;
use App\Http\Controllers\Workflow\WorkflowDefinitionController;
use App\Http\Controllers\Workflow\WorkflowEntityTypeController;
use App\Http\Controllers\Workflow\WorkflowLetterTemplateController;
use App\Http\Controllers\Workflow\WorkflowRuntimeController;
use App\Http\Controllers\Workflow\WorkflowTemplateParameterController;
use App\Http\Controllers\Workflow\WorkflowTaskController;
use App\Http\Controllers\Workflow\WorkflowVersionController;

/*
|--------------------------------------------------------------------------
| Web Routes
|--------------------------------------------------------------------------
*/

// --- مسیرهای مهمان (بدون نیاز به لاگین) ---
Route::middleware('guest')->group(function () {
    Route::get('/login', [AuthController::class, 'showLogin'])->name('login');
    Route::post('/login', [AuthController::class, 'login']);
    Route::post('/visitor/login', [AuthController::class, 'login'])->name('visitor.login.submit');
});

Route::redirect('/visitor', '/visitor/app')->name('visitor.root');
Route::get('/visitor/login', [VisitorController::class, 'login'])->name('visitor.login');
Route::get('/visitor/manifest.webmanifest', fn () => response()->file(
    public_path('visitor-assets/manifest.webmanifest'),
    ['Content-Type' => 'application/manifest+json; charset=UTF-8'],
))->name('visitor.manifest');
Route::match(['get', 'post'], '/session/activity', [\App\Http\Controllers\IdleSessionController::class, 'status'])->middleware('auth')->name('session.activity');
Route::match(['get', 'post'], '/visitor/session/activity', [\App\Http\Controllers\IdleSessionController::class, 'status'])->middleware('auth')->name('visitor.session.activity');
Route::prefix('visitor')->name('visitor.')->middleware('auth')->controller(VisitorController::class)->group(function () {
    Route::get('/app', 'screen')->name('app');
    Route::get('/catalog', 'products')->name('catalog');
    Route::get('/home-catalog', 'homeCatalog')->name('home-catalog');
    Route::get('/customers', 'customers')->name('customers');
    Route::get('/customers/recent', 'recentCustomers')->name('customers.recent');
    Route::get('/orders', 'history')->name('orders');
    Route::get('/orders/seller-options', 'historySellerOptions')->name('orders.seller-options');
    Route::get('/orders/purchases', 'recentPurchases')->name('orders.purchases');
    Route::get('/orders/{order}/repeat', 'repeatOrder')->whereNumber('order')->name('orders.repeat');
    Route::get('/notifications', 'notifications')->name('notifications');
    Route::get('/banners/{banner}', 'bannerImage')->name('banner');
    Route::get('/brands/{brand}/logo', 'brandLogo')->whereNumber('brand')->name('logo');
    Route::get('/products/{product}/images', 'productImages')->whereNumber('product')->name('images');
    Route::get('/products/{product}/images/{file}', 'image')->whereNumber(['product', 'file'])->name('image');
    Route::get('/products/{product}/offers', 'offers')->whereNumber('product')->name('offers');
    Route::post('/products/{product}/validate-selection', 'validateCatalogSelection')->whereNumber('product')->name('validate-selection');
    Route::post('/calculate', 'calculateCheckout')->name('calculate');
    Route::post('/confirm', 'confirmCheckout')->name('confirm');
    Route::post('/logout', [AuthController::class, 'logout'])->block()->name('logout');
    Route::post('/push/subscriptions/list', [\App\Http\Controllers\PushSubscriptionController::class, 'index'])->block()->name('push.list');
    Route::post('/push/subscriptions', [\App\Http\Controllers\PushSubscriptionController::class, 'store'])->block()->name('push.store');
    Route::get('/push/receiver', [\App\Http\Controllers\PushSubscriptionController::class, 'visitorReceiver'])->block()->name('push.receiver');
});

// --- مسیرهای احراز هویت‌شده ---
Route::middleware('auth')->group(function () {
    Route::get('/geo-map', function () {
        abort_unless(GeographyAccess::mapEnabled(), 404);
        abort_unless(GeographyAccess::canViewMap((int) auth()->id()), 403);

        return \Inertia\Inertia::render('GeoMap/Index');
    })->name('geo-map.preview');
    Route::get('/geo-map/options', [GeoMapStatisticsController::class, 'options'])->name('geo-map.options');
    Route::post('/geo-map/statistics', [GeoMapStatisticsController::class, 'statistics'])->name('geo-map.statistics');
    Route::prefix('shop')->controller(ShopController::class)->group(function () {
        Route::get('/', 'page')->name('shop');
        Route::get('/checkout', 'checkout')->name('shop.checkout');
        Route::post('/checkout/groups', 'checkoutGroups')->name('shop.checkout.groups');
        Route::post('/checkout/calculate', 'calculateCheckout')->name('shop.checkout.calculate');
        Route::post('/checkout/confirm', 'confirmCheckout')->name('shop.checkout.confirm');
        Route::get('/orders', 'orders')->name('shop.orders');
        Route::get('/banners/{banner}', 'bannerImage')->name('shop.banner-image');
        Route::get('/catalog', 'catalog')->name('shop.catalog');
        Route::get('/catalog/creation-dates', 'creationDates')->name('shop.creation-dates');
        Route::get('/brands/{brand}/logo', 'brandLogo')->whereNumber('brand')->name('shop.brand-logo');
        Route::get('/products/{product}', 'product')->whereNumber('product')->name('shop.product');
        Route::get('/products/{product}/images/{file}', 'image')->whereNumber(['product', 'file'])->name('shop.image');
    });
    Route::prefix('commerce/shop-banners')->controller(ShopController::class)->group(function () {
        Route::get('/', 'manageBanners')->name('commerce.shop-banners');
        Route::post('/', 'addBanner')->name('commerce.shop-banners.store');
        Route::patch('/{banner}', 'updateBannerLink')->name('commerce.shop-banners.link');
        Route::patch('/{banner}/order', 'updateBannerOrder')->name('commerce.shop-banners.order');
        Route::delete('/{banner}', 'removeBanner')->name('commerce.shop-banners.destroy');
    });
    Route::prefix('commerce/checkout')->controller(ShopController::class)->group(function () {
        Route::get('/', 'marketerCheckout')->name('commerce.checkout.page');
        Route::get('/options', 'marketerCheckoutOptions')->name('commerce.checkout.options');
        Route::post('/calculate', 'calculateCheckout')->name('commerce.checkout.calculate');
        Route::post('/confirm', 'confirmCheckout')->name('commerce.checkout.confirm');
    });
    Route::get('/commerce/received-orders', [ShopController::class, 'receivedOrders'])->name('commerce.received-orders');
    Route::get('/commerce/received-orders/party-options', [ShopController::class, 'receivedOrderPartyOptions'])->name('commerce.received-orders.party-options');
    Route::get('/commerce/received-orders/{order}', [ReceivedOrderStatusController::class, 'show'])
        ->where('order', '[1-9][0-9]{0,18}')->name('commerce.received-orders.show');
    Route::patch('/commerce/received-orders/{order}/status', [ReceivedOrderStatusController::class, 'update'])
        ->where('order', '[1-9][0-9]{0,18}')->name('commerce.received-orders.status');
    Route::prefix('commerce/order-simulator')->controller(OrderSimulatorController::class)->group(function () {
        Route::get('/', 'page')->name('commerce.order-simulator');
        Route::get('/lookups', 'lookups');
        Route::post('/calculate', 'calculate');
        Route::get('/products/{product}/defaults', 'productDefaults')->whereNumber('product');
        Route::get('/conditions/{kind}/{document}/{rule}', 'conditions')
            ->whereIn('kind', ['price', 'gift', 'discount'])->whereNumber(['document', 'rule']);
    });
    Route::prefix('commerce/gifts')->controller(GiftController::class)->group(function () {
        Route::get('/', 'page')->name('commerce.gifts');
        Route::get('/models', 'models');
        Route::post('/models', 'version');
        Route::post('/models/{model}/status', 'modelStatus')->whereNumber('model');
        Route::get('/documents', 'documents');
        Route::post('/documents', 'save');
        Route::get('/lookups', 'lookups');
        Route::post('/preview', 'preview');
        Route::get('/documents/{document}', 'show')->whereNumber('document');
        Route::put('/documents/{document}', 'save')->whereNumber('document');
        Route::post('/documents/{document}/status', 'status')->whereNumber('document');
        Route::post('/documents/{document}/rules', 'rule')->whereNumber('document');
        Route::put('/documents/{document}/rules/{rule}', 'rule')->whereNumber(['document', 'rule']);
        Route::delete('/documents/{document}/rules/{rule}', 'remove')->whereNumber(['document', 'rule']);
    });
    Route::prefix('commerce/discounts')->controller(DiscountController::class)->group(function () {
        Route::get('/', 'page')->name('commerce.discounts');
        Route::get('/models', 'models');
        Route::post('/models', 'version');
        Route::post('/models/{model}/status', 'modelStatus')->whereNumber('model');
        Route::get('/documents', 'documents');
        Route::post('/documents', 'save');
        Route::get('/lookups', 'lookups');
        Route::post('/preview', 'preview');
        Route::get('/documents/{document}', 'show')->whereNumber('document');
        Route::put('/documents/{document}', 'save')->whereNumber('document');
        Route::post('/documents/{document}/status', 'status')->whereNumber('document');
        Route::post('/documents/{document}/rules', 'rule')->whereNumber('document');
        Route::put('/documents/{document}/rules/{rule}', 'rule')->whereNumber(['document', 'rule']);
        Route::delete('/documents/{document}/rules/{rule}', 'remove')->whereNumber(['document', 'rule']);
    });
    Route::prefix('commerce/pricing')->controller(PricingController::class)->group(function () {
        Route::get('/', 'page')->name('commerce.pricing');
        Route::get('/data', 'index');
        Route::get('/lookups', 'lookups');
        Route::get('/history', 'history');
        Route::post('/preview', 'preview');
        Route::post('/', 'save');
        Route::get('/{document}', 'show')->whereNumber('document');
        Route::get('/{document}/import-suppliers', 'importSuppliers')->whereNumber('document');
        Route::post('/{document}/import-preview', 'previewImport')->whereNumber('document');
        Route::post('/{document}/import', 'commitImport')->whereNumber('document');
        Route::put('/{document}', 'save')->whereNumber('document');
        Route::post('/{document}/status', 'status')->whereNumber('document');
    });
    Route::prefix('commerce/products')->controller(ProductController::class)->group(function () {
        Route::get('/', 'page')->name('commerce.products');
        Route::get('/data', 'index');
        Route::get('/lookups', 'lookups');
        Route::get('/templates', 'templates');
        Route::post('/', 'save');
        Route::get('/{product}', 'show')->whereNumber('product');
        Route::put('/{product}', 'save')->whereNumber('product');
        Route::put('/{product}/packaging', 'packaging')->whereNumber('product');
        Route::post('/{product}/files', 'upload')->whereNumber('product');
        Route::get('/{product}/files/{file}', 'download')->whereNumber(['product', 'file']);
        Route::put('/{product}/files/{file}/description', 'updateFileDescription')->whereNumber(['product', 'file']);
        Route::delete('/{product}/files/{file}', 'removeFile')->whereNumber(['product', 'file']);
        Route::put('/{product}/images/order', 'imageOrder')->whereNumber('product');
        Route::put('/{product}/shop-visibility', 'shopVisibility')->whereNumber('product');
    });
    Route::get('/commerce/packaging', \App\Http\Controllers\Commerce\PackagingController::class)
        ->name('commerce.packaging');
    Route::post('/commerce/packaging', [\App\Http\Controllers\Commerce\PackagingController::class, 'save']);
    Route::put('/commerce/packaging/{id}', [\App\Http\Controllers\Commerce\PackagingController::class, 'save'])->whereNumber('id');
    Route::post('/commerce/packaging/templates', [\App\Http\Controllers\Commerce\PackagingController::class, 'saveTemplate']);
    Route::match(['put', 'patch'], '/commerce/packaging/templates/{id}', [\App\Http\Controllers\Commerce\PackagingController::class, 'saveTemplate'])->whereNumber('id');

    Route::match(['get', 'put', 'delete'], '/grid-column-preferences/{gridKey}', \App\Http\Controllers\GridColumnPreferenceController::class)
        ->where('gridKey', '[a-z0-9._-]{1,128}');

    // جست‌وجویِ سراسری — پیش‌فرض خاموش (GLOBAL_SEARCH_ENABLED)؛ خاموش = 404
    // پاسخِ JSONِ خالص است؛ HandleInertiaRequests لازم نیست (و هدرِ Vary را بازنویسی می‌کند).
    // POST + CSRF (میان‌افزارِ web): متنِ جست‌وجو هرگز در URL، لاگِ وب‌سرور، Referer یا session نمی‌آید.
    Route::post('/global-search', \App\Http\Controllers\GlobalSearchController::class)
        ->middleware([\App\Http\Middleware\EnsureGlobalSearchEnabled::class, \App\Http\Middleware\ThrottleGlobalSearch::class])
        ->withoutMiddleware([\App\Http\Middleware\HandleInertiaRequests::class])
        ->name('global-search');

    // داشبورد
    Route::get('/dashboard', function () {
        $userId = Auth::id();

        $homeTabs     = DB::select('EXEC sp_GetUserHomeTabs @UserID = ?', [$userId]);
        $homeTabItems = DB::select('EXEC sp_GetUserHomeTabItems @UserID = ?', [$userId]);
        $messageStats = DB::select('EXEC sp_GetUserMessagePriorityStats @UserID = ?', [$userId]);

        // لیست کامل اولویت‌های فعال (همان SP صفحه‌ی «نامه‌ها») تا کارت‌های اولویت در
        // داشبورد همیشه نمایش داده شوند، حتی وقتی هیچ پیامی برای کاربر نیست.
        $priorities   = DB::select('EXEC sp_GetMsgPriorities @SearchText = ?, @IsActive = ?', [null, 1]);

        // آیا کاربر دسترسی مشاهده‌ی تقویم را دارد؟ (کارت «رویدادهای امروز من» در داشبورد)
        $calPerm = DB::select('EXEC sp_CheckUserPermission @UserID = ?, @PermissionCode = ?', [$userId, 'CALENDAR_VIEW']);
        $canViewCalendar = (bool) ($calPerm[0]->HasPermission ?? 0);

        return Inertia::render('Dashboard', [
            'homeTabs'             => $homeTabs,
            'homeTabItems'         => $homeTabItems,
            'messagePriorityStats' => $messageStats,
            'priorities'           => $priorities,
            'canViewCalendar'      => $canViewCalendar,
        ]);
    })->name('dashboard');

    // کاربران
    Route::prefix('users')->name('users.')->middleware(RequireMenuAccess::class.':users')->group(function () {
        Route::get('/', [UserController::class, 'index'])->name('index');
        Route::get('/crm-options', [UserController::class, 'crmOptions'])->name('crm-options');
        Route::post('/', [UserController::class, 'store'])->name('store');
        Route::put('/{id}', [UserController::class, 'update'])->name('update');
        Route::post('/{id}/toggle', [UserController::class, 'toggleActive'])->name('toggle');
        Route::get('/{id}/roles', [UserController::class, 'roles'])->name('roles');
        Route::post('/{id}/roles', [UserController::class, 'saveRoles'])->name('save-roles');
        Route::post('/{id}/reset-password', [UserController::class, 'resetPassword'])->name('reset-password');
        Route::get('/{id}/positions', [UserPositionController::class, 'index'])->name('positions.index');
        Route::post('/{id}/positions', [UserPositionController::class, 'store'])->name('positions.store');
    });

    // نقش‌ها
    Route::prefix('roles')->name('roles.')->middleware(RequireMenuAccess::class.':roles')->group(function () {
        Route::get('/', [RoleController::class, 'index'])->name('index');
        Route::post('/', [RoleController::class, 'store'])->name('store');
        Route::put('/{id}', [RoleController::class, 'update'])->name('update');
        Route::post('/{id}/toggle', [RoleController::class, 'toggleActive'])->name('toggle');
        Route::get('/{id}/permissions', [RoleController::class, 'permissions'])->name('permissions');
        Route::post('/{id}/menus', [RoleController::class, 'saveMenus'])->name('save-menus');
        Route::post('/{id}/reports', [RoleController::class, 'saveReports'])->name('save-reports');
        Route::post('/{id}/permissions', [RoleController::class, 'savePermissions'])->name('save-permissions');
        Route::get('/{id}/users', [RoleController::class, 'users'])->name('users');
        Route::post('/{id}/users', [RoleController::class, 'saveUsers'])->name('save-users');
    });

    // منوها
    Route::prefix('menus')->name('menus.')->middleware(RequireMenuAccess::class.':menus')->group(function () {
        Route::get('/', [MenuController::class, 'index'])->name('index');
        Route::get('/parent-options', [MenuController::class, 'parentOptions'])->name('parent-options');
        Route::post('/', [MenuController::class, 'store'])->name('store');
        Route::put('/{id}', [MenuController::class, 'update'])->name('update');
        Route::post('/{id}/toggle', [MenuController::class, 'toggleActive'])->name('toggle');
    });

    // پارامترهای پایه
    Route::prefix('master-parameters')->name('master-parameters.')->middleware(RequireMenuAccess::class.':master-parameters')->group(function () {
        Route::get('/', [MasterParameterController::class, 'index'])->name('index');
        Route::post('/', [MasterParameterController::class, 'store'])->name('store');
        Route::put('/{id}', [MasterParameterController::class, 'update'])->name('update');
        Route::post('/{id}/toggle', [MasterParameterController::class, 'toggleActive'])->name('toggle');
    });

    // مدیریت گزارش‌ها
    Route::prefix('reports-manage')->name('reports-manage.')->group(function () {
        Route::get('/pivot-fields', [\App\Http\Controllers\PivotReportSource::class, 'metadata'])->name('pivot-fields');
        Route::get('/', [ReportManagementController::class, 'index'])->name('index');
        Route::post('/', [ReportManagementController::class, 'store'])->name('store');
        Route::put('/{id}', [ReportManagementController::class, 'update'])->name('update');
        Route::post('/{id}/toggle', [ReportManagementController::class, 'toggleActive'])->name('toggle');
        Route::get('/{id}/parameters', [ReportManagementController::class, 'parameters'])->name('parameters');
        Route::post('/{id}/parameters', [ReportManagementController::class, 'saveParameters'])->name('parameters.save');
        Route::put('/{id}/parameters/{paramId}', [ReportManagementController::class, 'updateParameterSettings'])->name('parameters.settings');
    });

    Route::get('/sales-report', [\App\Http\Controllers\SalesReportController::class, 'show'])->name('sales-report.show');
    Route::get('/sales-report/filter-options', [\App\Http\Controllers\SalesReportController::class, 'filterOptions'])->middleware('throttle:60,1')->name('sales-report.filter-options');
    Route::post('/sales-report/execute', [\App\Http\Controllers\SalesReportController::class, 'execute'])->middleware('throttle:60,1')->name('sales-report.execute');

    // گزارش‌ها
    Route::prefix('reports')->name('reports.')->group(function () {
        Route::get('/lookup', [ReportController::class, 'lookup'])->name('lookup');
        Route::get('/{code}', [ReportController::class, 'show'])->name('show');
        Route::post('/{code}/execute', [ReportController::class, 'execute'])->name('execute');
        Route::post('/{code}/pivot-options', [ReportController::class, 'pivotOptions'])->middleware('throttle:60,1')->name('pivot-options');
        Route::get('/{code}/layout', [\App\Http\Controllers\ReportLayoutController::class, 'show']);
        Route::put('/{code}/layout', [\App\Http\Controllers\ReportLayoutController::class, 'store']);
    });

    // واحدهای سازمانی
    Route::prefix('organizational-units')->name('organizational-units.')->controller(OrganizationalUnitController::class)
        ->middleware(RequireMenuAccess::class.':organizational-units')->group(function () {
            Route::get('/', 'index')->name('index');
            Route::post('/', 'store')->name('store');
            Route::put('/{unit}', 'update')->name('update');
            Route::post('/{unit}/toggle', 'toggleActive')->name('toggle');
        });

    // سمت‌ها
    Route::controller(PositionController::class)->middleware(RequireMenuAccess::class.':positions')->group(function () {
        Route::get('positions', 'index')->name('positions.index');
        Route::post('positions', 'store')->name('positions.store');
        Route::put('positions/{position}', 'update')->name('positions.update');
        Route::post('positions/{position}/toggle', 'toggleActive')->name('positions.toggle');
    });

    // انواع پیام
    Route::prefix('message-types')->name('message-types.')->controller(MessageTypeController::class)
        ->middleware(RequireMenuAccess::class.':message-types')->group(function () {
            Route::get('/', 'index')->name('index');
            Route::post('/', 'store')->name('store');
            Route::put('/{id}', 'update')->name('update');
            Route::post('/{id}/toggle', 'toggleActive')->name('toggle');
        });

    // وضعیت‌های پیام
    Route::prefix('message-statuses')->name('message-statuses.')->controller(MessageStatusController::class)
        ->middleware(RequireMenuAccess::class.':message-statuses')->group(function () {
            Route::get('/', 'index')->name('index');
            Route::post('/', 'store')->name('store');
            Route::put('/{id}', 'update')->name('update');
            Route::post('/{id}/toggle', 'toggleActive')->name('toggle');
        });

    // پیام‌ها
    Route::get('messages', [MessageController::class, 'index'])->name('messages.index');
    Route::get('messages/sent', [MessageController::class, 'index'])->name('messages.sent')->defaults('mode', 'sent');
    Route::get('messages/create', [MessageController::class, 'create'])->name('messages.create');
    Route::get('messages/archive', [MessageController::class, 'archive'])->name('messages.archive');
    Route::post('messages', [MessageController::class, 'store'])->name('messages.store');
    Route::post('messages/from-template', [MessageTemplateController::class, 'store'])->name('messages.from-template');
    // اعلانِ زندهٔ داخلِ برنامه (نامه/وظیفهٔ تازه یا تغییر رویِ آن) + شمارندهٔ زنگوله — فقط اعلان‌هایِ خودِ کاربر
    Route::get('messages/notifications/recent', [MessageController::class, 'recentNotifications'])->name('messages.notifications.recent');
    // پچِ ۱۳۲ — «بعداً یادآوری کن» رویِ هر اعلان (نامه، دعوت، لغو، فعالیتِ رویداد، اعلانِ عمومی)
    Route::post('notifications/snooze', [NotificationSnoozeController::class, 'store'])->name('notifications.snooze');
    Route::get('notifications/snoozes/due', [NotificationSnoozeController::class, 'due'])->name('notifications.snoozes.due');
    Route::post('notifications/snoozes/{id}/shown', [NotificationSnoozeController::class, 'shown'])->whereNumber('id')->name('notifications.snoozes.shown');
    Route::get('messages/{id}',[MessageController::class, 'show'])->name('messages.show');
    Route::post('messages/{id}/seen', [MessageController::class, 'markSeen'])->name('messages.seen');
    Route::post('messages/{id}/status', [MessageController::class, 'changeStatus'])->name('messages.change-status');
    Route::post('messages/{id}/forward', [MessageController::class, 'forward'])->name('messages.forward');
    Route::post('messages/{id}/comment', [MessageController::class, 'addComment'])->name('messages.comment');
    Route::post('messages/{id}/copy', [MessageController::class, 'addCopy'])->name('messages.copy');
    Route::get('messages/{id}/attachments/{attachmentId}', [MessageController::class, 'downloadAttachment'])->name('messages.attachments.show');
    Route::get('messages/{id}/comments/{commentId}/attachments/{attachmentId}', [MessageController::class, 'downloadCommentAttachment'])->name('messages.comment-attachments.show');
    Route::delete('messages/{id}/attachments/{attachmentId}', [MessageController::class, 'destroyAttachment'])
        ->whereNumber(['id', 'attachmentId'])->name('messages.attachments.destroy');
    Route::delete('messages/{id}/comments/{commentId}/attachments/{attachmentId}', [MessageController::class, 'destroyCommentAttachment'])
        ->whereNumber(['id', 'commentId', 'attachmentId'])->name('messages.comment-attachments.destroy');
    Route::put('messages/{id}/attachments/{attachmentId}/description', [MessageController::class, 'updateAttachmentDescription'])
        ->whereNumber(['id', 'attachmentId'])->name('messages.attachments.description');
    Route::put('messages/{id}/comments/{commentId}/attachments/{attachmentId}/description', [MessageController::class, 'updateCommentAttachmentDescription'])
        ->whereNumber(['id', 'commentId', 'attachmentId'])->name('messages.comment-attachments.description');

    // Web Push — اشتراکِ دستگاه‌هایِ خودِ کاربر (اعلان در زمانِ بسته‌بودنِ برنامه)
    Route::get('push/config', [\App\Http\Controllers\PushSubscriptionController::class, 'config'])->name('push.config');
    // endpoint در بدنه (نه Query String) تا در لاگِ سرور ثبت نشود
    Route::post('push/subscriptions/list', [\App\Http\Controllers\PushSubscriptionController::class, 'index'])->name('push.subscriptions.index');
    Route::post('push/subscriptions', [\App\Http\Controllers\PushSubscriptionController::class, 'store'])->name('push.subscriptions.store');
    Route::post('push/subscriptions/unsubscribe', [\App\Http\Controllers\PushSubscriptionController::class, 'unsubscribe'])->name('push.subscriptions.unsubscribe');
    Route::post('push/test', [\App\Http\Controllers\PushSubscriptionController::class, 'test'])->name('push.test');
    // اعلانِ عمومی (فقط با دسترسیِ PUSH_BROADCAST — در Controller بررسی می‌شود)
    Route::get('push/broadcasts', [\App\Http\Controllers\PushBroadcastController::class, 'index'])->name('push.broadcasts.index');
    Route::get('push/broadcasts/users', [\App\Http\Controllers\PushBroadcastController::class, 'users'])->name('push.broadcasts.users');
    Route::get('push/broadcasts/list', [\App\Http\Controllers\PushBroadcastController::class, 'list'])->name('push.broadcasts.list');
    Route::post('push/broadcasts/preview', [\App\Http\Controllers\PushBroadcastController::class, 'preview'])->name('push.broadcasts.preview');
    Route::post('push/broadcasts', [\App\Http\Controllers\PushBroadcastController::class, 'store'])->middleware('throttle:10,1')->name('push.broadcasts.store');


    // اولویت‌های پیام
    Route::prefix('msg-priorities')->name('msg-priorities.')->controller(MsgPriorityController::class)
        ->middleware(RequireMenuAccess::class.':msg-priorities')->group(function () {
            Route::get('/', 'index')->name('index');
            Route::post('/', 'store')->name('store');
            Route::put('/{id}', 'update')->name('update');
            Route::post('/{id}/toggle', 'toggleActive')->name('toggle');
        });


    // ───────────────────────── پروژه‌ها ─────────────────────────
    Route::get('/projects', [ProjectsController::class, 'index'])->name('projects.index');
    Route::post('/projects', [ProjectsController::class, 'store'])->name('projects.store');
    Route::get('/projects/{id}', [ProjectsController::class, 'show'])->name('projects.show');
    Route::put('/projects/{id}', [ProjectsController::class, 'update'])->name('projects.update');
    Route::patch('/projects/{id}/status', [ProjectsController::class, 'update'])->whereNumber('id')->name('projects.status.update');
    Route::patch('/projects/{id}/parent', [ProjectsController::class, 'update'])->whereNumber('id')->name('projects.parent.update');
    Route::post('/projects/{id}/toggle', [ProjectsController::class, 'toggleActive'])->name('projects.toggle-active');
    Route::get('/projects/{id}/members', [ProjectsController::class, 'members'])->name('projects.members');
    Route::post('/projects/{id}/members', [ProjectsController::class, 'addMember'])->name('projects.members.add');
    Route::delete('/projects/{id}/members', [ProjectsController::class, 'removeMember'])->name('projects.members.remove');

    Route::get('/projects/{id}/contractors', [ProjectsController::class, 'contractors'])->name('projects.contractors');
    // پچِ ۱۳۸ — تبِ «رویدادها»ی پروژه (دستورکار)
    Route::get('/projects/{id}/events', [CalendarController::class, 'projectEvents'])->whereNumber('id')->name('projects.events');
    Route::get('/calendar/crm-events/{kind}/{id}', [CalendarController::class, 'crmEvents'])
        ->whereIn('kind', ['party', 'person'])->whereNumber('id')->name('calendar.crm-events');
    Route::get('/calendar/related-attachments/{kind}/{id}', [CalendarController::class, 'relatedAttachments'])
        ->whereIn('kind', ['event', 'project', 'message'])->whereNumber('id');
    Route::get('/projects/{id}/contractors/search', [ProjectsController::class, 'searchContractorCandidates'])->name('projects.contractors.search');
    Route::post('/projects/{id}/contractors', [ProjectsController::class, 'addContractor'])->name('projects.contractors.add');
    Route::delete('/projects/{id}/contractors', [ProjectsController::class, 'removeContractor'])->name('projects.contractors.remove');
    Route::post('/projects/{id}/contractors/{partyId}/interactions', [ProjectsController::class, 'storeContractorInteraction'])
        ->whereNumber('id')->whereNumber('partyId')->name('projects.contractors.interactions.store');
    Route::get('/projects/{id}/owner/party-brands', [ProjectsController::class, 'ownerPartyBrands'])
        ->whereNumber('id')->name('projects.owner.party-brands');
    Route::post('/projects/{id}/owner', [ProjectsController::class, 'saveOwner'])
        ->whereNumber('id')->name('projects.owner.save');
    Route::post('/projects/{id}/tasks', [ProjectsController::class, 'createTask'])->name('projects.tasks.store');
    Route::get('/projects/{id}/tasks', [ProjectsController::class, 'tasks'])->name('projects.tasks.index');
    Route::get('/projects/{id}/comments', [ProjectsController::class, 'comments'])->name('projects.comments.index');
    Route::post('/projects/{id}/comments', [ProjectsController::class, 'addComment'])->name('projects.comments.store');
    Route::put('/projects/{id}/activity/{kind}/{itemId}', [ProjectsController::class, 'updateCommentOrAttachment'])
        ->whereIn('kind', ['comment', 'file'])->whereNumber(['id', 'itemId'])->name('projects.activity.update');
    Route::delete('/projects/{id}/attachments/{attachmentId}', [ProjectsController::class, 'destroyAttachment'])
        ->whereNumber(['id', 'attachmentId'])->name('projects.attachments.destroy');
    Route::get('/projects/{id}/attachments/{attachmentId}', [ProjectsController::class, 'downloadAttachment'])->name('projects.attachments.show');


    // ───────────────────────── تقویم و یادآوری‌ها ─────────────────────────
    Route::get('/calendar', [CalendarController::class, 'index'])->name('calendar.index');
    Route::get('/calendar/events', [CalendarController::class, 'events'])->name('calendar.events');
    Route::put('/calendar/color-palette', [CalendarController::class, 'saveColorPalette'])->name('calendar.color-palette');

    // یادآوری‌ها (قبل از مسیرهای {id} رویداد تا تداخل نداشته باشند)
    Route::get('/calendar/reminders/due', [CalendarController::class, 'dueReminders'])->name('calendar.reminders.due');
    Route::get('/calendar/invitations', [CalendarController::class, 'pendingInvitations'])->name('calendar.invitations.index');
    Route::get('/calendar/notices', [CalendarController::class, 'notices'])->name('calendar.notices.index');
    Route::post('/calendar/events/{id}/status', [CalendarController::class, 'setStatus'])->whereNumber('id')->name('calendar.events.status');
    Route::post('/calendar/events/{id}/attachments', [CalendarController::class, 'storeAttachments'])->whereNumber('id')->name('calendar.events.attachments.store');
    // اطلاع‌هایِ فعالیتِ رویداد (پچِ ۱۳۰)
    Route::get('/calendar/activity', [CalendarController::class, 'activity'])->name('calendar.activity.index');
    // پچِ ۱۳۸ — پروژه‌هایِ قابلِ اتصال به رویداد
    Route::get('/calendar/link-projects', [CalendarController::class, 'linkProjects'])->name('calendar.link-projects');
    // توضیحاتِ رویداد (پچِ ۱۲۹)
    // جست‌وجو در «توضیحات»ِ رویدادها (موضوع و متن در مرورگر جست‌وجو می‌شوند؛ توضیحات فقط در سرور)
    Route::post('/calendar/search-comments', [CalendarController::class, 'searchComments'])->name('calendar.search-comments');
    Route::get('/calendar/events/{id}/comments', [CalendarController::class, 'comments'])->whereNumber('id')->name('calendar.events.comments.index');
    Route::post('/calendar/events/{id}/comments', [CalendarController::class, 'storeComment'])->whereNumber('id')->name('calendar.events.comments.store');
    // پچِ ۱۳۷ — ویرایشِ متنِ توضیح، موضوع/متنِ رویداد و توضیحِ ضمیمه
    Route::delete('/calendar/events/{id}/comments/{commentId}', [CalendarController::class, 'destroyComment'])->whereNumber('id')->whereNumber('commentId')->name('calendar.events.comments.destroy');
    Route::put('/calendar/events/{id}/comments/{commentId}', [CalendarController::class, 'updateComment'])->whereNumber('id')->whereNumber('commentId')->name('calendar.events.comments.update');
    Route::post('/calendar/events/{id}/content', [CalendarController::class, 'updateContent'])->whereNumber('id')->name('calendar.events.content');
    Route::delete('/calendar/events/{id}/attachments/{attachmentId}', [CalendarController::class, 'destroyAttachment'])
        ->whereNumber(['id', 'attachmentId'])->name('calendar.events.attachments.destroy');
    Route::post('/calendar/events/{id}/attachments/{attachmentId}/description', [CalendarController::class, 'attachmentDescription'])
        ->whereNumber('id')->whereNumber('attachmentId')->name('calendar.events.attachments.description');
    Route::get('/calendar/event-attachments/{attachmentId}/download', [CalendarController::class, 'downloadAttachment'])->whereNumber('attachmentId')->name('calendar.event-attachments.download');
    // تقویمِ مشترک: منابع (اشتراک‌گذاشته‌شده با من + واحدهایِ من)، تقویمِ واحد، اشتراکِ تقویمِ شخصی
    Route::get('/calendar/sources', [CalendarController::class, 'sources'])->name('calendar.sources');
    Route::get('/calendar/units/{unitId}/events', [CalendarController::class, 'unitEvents'])->whereNumber('unitId')->name('calendar.units.events');
    Route::get('/calendar/shares', [CalendarController::class, 'shares'])->name('calendar.shares.index');
    Route::post('/calendar/shares', [CalendarController::class, 'storeShare'])->name('calendar.shares.store');
    Route::delete('/calendar/shares/{id}', [CalendarController::class, 'destroyShare'])->whereNumber('id')->name('calendar.shares.destroy');
    Route::get('/calendar/reminders', [CalendarController::class, 'myReminders'])->name('calendar.reminders.index');
    Route::post('/calendar/reminders/standalone', [CalendarController::class, 'storeStandaloneReminder'])->name('calendar.reminders.standalone.store');
    Route::put('/calendar/reminders/standalone/{id}', [CalendarController::class, 'updateStandaloneReminder'])->name('calendar.reminders.standalone.update');
    Route::post('/calendar/reminders/{id}/seen', [CalendarController::class, 'markReminderSeen'])->name('calendar.reminders.seen');
    // تعویقِ یادآوری (پچِ ۱۳۱): «چند دقیقهٔ دیگر دوباره یادآوری کن»
    Route::post('/calendar/reminders/{id}/snooze', [CalendarController::class, 'snoozeReminder'])->whereNumber('id')->name('calendar.reminders.snooze');
    Route::delete('/calendar/reminders/{id}', [CalendarController::class, 'destroyReminder'])->name('calendar.reminders.destroy');

    // رویدادها
    Route::get('/calendar/events/{id}', [CalendarController::class, 'show'])->name('calendar.events.show');
    Route::post('/calendar/events', [CalendarController::class, 'store'])->name('calendar.events.store');
    Route::post('/calendar/events/save-with-attachments/{id?}', [CalendarController::class, 'saveWithAttachments'])->whereNumber('id');
    Route::put('/calendar/events/{id}/occurrence', [CalendarController::class, 'updateOccurrence'])->whereNumber('id');
    Route::put('/calendar/events/{id}', [CalendarController::class, 'update'])->name('calendar.events.update');
    // جابه‌جایی/تغییرِ مدت با Drag & Drop — فقط شروع و پایان
    Route::post('/calendar/events/{id}/move', [CalendarController::class, 'move'])->name('calendar.events.move');
    Route::delete('/calendar/events/{id}', [CalendarController::class, 'destroy'])->name('calendar.events.destroy');
    Route::post('/calendar/events/{id}/respond', [CalendarController::class, 'respond'])->name('calendar.events.respond');
    Route::post('/calendar/events/{id}/reminder', [CalendarController::class, 'saveMyEventReminder'])->name('calendar.events.reminder');

    // ───────────────────────── موتورِ فرایند (Workflow API) ─────────────────────────
    Route::prefix('workflow')->name('workflow.')->group(function () {

        // --- تعریفِ فرایندها ---
        Route::get('definitions', [WorkflowDefinitionController::class, 'index'])->name('definitions.index');
        Route::post('definitions', [WorkflowDefinitionController::class, 'store'])->name('definitions.store');
        Route::get('definitions/{definitionId}', [WorkflowDefinitionController::class, 'show'])
            ->whereNumber('definitionId')->name('definitions.show');
        Route::post('definitions/{definitionId}/toggle', [WorkflowDefinitionController::class, 'toggleActive'])
            ->whereNumber('definitionId')->name('definitions.toggle');
        Route::post('definitions/{definitionId}/versions', [WorkflowVersionController::class, 'createDraft'])
            ->whereNumber('definitionId')->name('versions.draft');
        Route::get('definitions/{definitionId}/templates', [WorkflowLetterTemplateController::class, 'forDefinition'])
            ->whereNumber('definitionId')->name('definitions.templates');
        Route::get('definitions/{definitionId}/preview-assignees', [WorkflowRuntimeController::class, 'previewAssignees'])
            ->whereNumber('definitionId')->name('definitions.preview-assignees');

        // --- دسته‌بندیِ فرایندها ---
        Route::get('categories', [WorkflowCategoryController::class, 'index'])->name('categories.index');
        Route::post('categories', [WorkflowCategoryController::class, 'store'])->name('categories.store');
        Route::post('categories/{categoryId}/toggle', [WorkflowCategoryController::class, 'toggleActive'])
            ->whereNumber('categoryId')->name('categories.toggle');

        // --- Registryِ نوعِ موجودیت‌ها (WorkflowEntityTypes) ---
        Route::get('entity-types', [WorkflowEntityTypeController::class, 'index'])->name('entity-types.index');
        Route::post('entity-types', [WorkflowEntityTypeController::class, 'store'])->name('entity-types.store');
        Route::post('entity-types/{entityTypeId}/toggle', [WorkflowEntityTypeController::class, 'toggleActive'])
            ->whereNumber('entityTypeId')->name('entity-types.toggle');

        // --- Registryِ پارامترهایِ Template (TemplateParameters) — مستقل از Condition Engine ---
        Route::get('template-parameters', [WorkflowTemplateParameterController::class, 'index'])->name('template-parameters.index');
        Route::post('template-parameters', [WorkflowTemplateParameterController::class, 'store'])->name('template-parameters.store');
        Route::post('template-parameters/{templateParameterId}/toggle', [WorkflowTemplateParameterController::class, 'toggleActive'])
            ->whereNumber('templateParameterId')->name('template-parameters.toggle');

        // --- Registryِ قالب‌هایِ نامه (LetterTemplates) — مستقل از Condition Engine ---
        Route::get('templates', [WorkflowLetterTemplateController::class, 'index'])->name('templates.index');
        Route::post('templates', [WorkflowLetterTemplateController::class, 'store'])->name('templates.store');
        Route::post('templates/{letterTemplateId}/toggle', [WorkflowLetterTemplateController::class, 'toggleActive'])
            ->whereNumber('letterTemplateId')->name('templates.toggle');
        Route::post('templates/{letterTemplateId}/render', [WorkflowLetterTemplateController::class, 'render'])
            ->whereNumber('letterTemplateId')->name('templates.render');
        Route::post('templates/{letterTemplateId}/resolve-preview', [WorkflowLetterTemplateController::class, 'resolvePreview'])
            ->whereNumber('letterTemplateId')->name('templates.resolve-preview');

        // --- ثبتِ نامهٔ فرایندی + شروعِ Workflow (Message «وظیفه» + CC + Adopt + Start، یک Transaction) ---
        Route::post('letters', [WorkflowRuntimeController::class, 'startLetter'])->name('letters.start');

        // --- فیلدهایِ شرط (Condition Engine — Global Registry، مثلِ template-parameters) ---
        Route::get('condition-fields', [WorkflowConditionFieldController::class, 'index'])->name('condition-fields.index');
        Route::post('condition-fields', [WorkflowConditionFieldController::class, 'store'])->name('condition-fields.store');
        Route::post('condition-fields/{fieldId}/toggle', [WorkflowConditionFieldController::class, 'toggleActive'])
            ->whereNumber('fieldId')->name('condition-fields.toggle');

        // --- سازگاریِ عقب‌رو: Designer UIِ فعلی هنوز مسیرِ definition-scoped قدیمی را صدا می‌زند؛
        // definitionId در این دو Route فقط در URL باقی مانده و در منطق استفاده نمی‌شود
        // (نگاه کن به WorkflowConditionFieldController::indexForDefinition/storeForDefinition).
        Route::get('definitions/{definitionId}/condition-fields', [WorkflowConditionFieldController::class, 'indexForDefinition'])
            ->whereNumber('definitionId')->name('condition-fields.index-legacy');
        Route::post('definitions/{definitionId}/condition-fields', [WorkflowConditionFieldController::class, 'storeForDefinition'])
            ->whereNumber('definitionId')->name('condition-fields.store-legacy');

        // --- نسخه‌ها ---
        Route::prefix('versions/{versionId}')->whereNumber('versionId')->name('versions.')->group(function () {
            Route::get('/', [WorkflowVersionController::class, 'show'])->name('show');
            Route::get('graph', [WorkflowVersionController::class, 'graph'])->name('graph');
            Route::get('steps', [WorkflowVersionController::class, 'steps'])->name('steps');
            Route::get('actions', [WorkflowVersionController::class, 'actions'])->name('actions');
            Route::get('assignments', [WorkflowVersionController::class, 'assignments'])->name('assignments');
            Route::get('transitions', [WorkflowVersionController::class, 'transitions'])->name('transitions');
            Route::put('graph', [WorkflowVersionController::class, 'saveGraph'])->name('graph.save');
            Route::post('validate', [WorkflowVersionController::class, 'validateGraph'])->name('validate');
            Route::post('clone', [WorkflowVersionController::class, 'clone'])->name('clone');
            Route::post('publish', [WorkflowVersionController::class, 'publish'])->name('publish');
        });

        // --- زمانِ اجرا ---
        Route::post('instances', [WorkflowRuntimeController::class, 'start'])->name('instances.start');
        Route::get('instances/{instanceId}', [WorkflowRuntimeController::class, 'show'])
            ->whereNumber('instanceId')->name('instances.show');
        Route::get('instances/{instanceId}/history', [WorkflowRuntimeController::class, 'history'])
            ->whereNumber('instanceId')->name('instances.history');

        // --- چرخهٔ حیاتِ Instance ---
        Route::post('instances/{instanceId}/cancel', [WorkflowRuntimeController::class, 'cancel'])
            ->whereNumber('instanceId')->name('instances.cancel');
        Route::post('instances/{instanceId}/suspend', [WorkflowRuntimeController::class, 'suspend'])
            ->whereNumber('instanceId')->name('instances.suspend');
        Route::post('instances/{instanceId}/resume', [WorkflowRuntimeController::class, 'resume'])
            ->whereNumber('instanceId')->name('instances.resume');

        // --- تسکِ مرحله (بر مبنای MessageID) — کارتابل از /messages می‌آید، اینجا فقط نمای workflow ---
        Route::get('messages/{messageId}', [WorkflowTaskController::class, 'show'])
            ->whereNumber('messageId')->name('messages.show');
        Route::post('messages/{messageId}/actions', [WorkflowTaskController::class, 'act'])
            ->whereNumber('messageId')->name('messages.act');
        Route::post('messages/{messageId}/forward', [WorkflowTaskController::class, 'forward'])
            ->whereNumber('messageId')->name('messages.forward');
        Route::post('messages/{messageId}/delegate', [WorkflowTaskController::class, 'delegate'])
            ->whereNumber('messageId')->name('messages.delegate');
        Route::post('messages/{messageId}/revoke-delegation', [WorkflowTaskController::class, 'revokeDelegation'])
            ->whereNumber('messageId')->name('messages.revoke-delegation');
    });

    // ───────────────────────── موتورِ فرایند (صفحاتِ Inertia) ─────────────────────────
    // عمداً پیشوندی جدا از workflow/* دارد؛ آن مسیر همیشه JSON است (shouldRenderJsonWhen
    // در bootstrap/app.php) و برایِ رندرِ صفحه مناسب نیست. اکشن‌ها (Cancel/Suspend/Resume/…)
    // همچنان از سمتِ کلاینت مستقیماً به همان /workflow/* می‌روند.
    Route::prefix('process')->name('process.')->group(function () {
        Route::get('definitions', [ProcessDefinitionController::class, 'index'])->name('definitions.index');
        Route::get('definitions/{definitionId}/open', [ProcessDefinitionController::class, 'open'])
            ->whereNumber('definitionId')->name('definitions.open');
        Route::get('definitions/{definitionId}', [ProcessDefinitionController::class, 'show'])
            ->whereNumber('definitionId')->name('definitions.show');
        Route::get('instances', [ProcessInstanceController::class, 'index'])->name('instances.index');
        Route::get('instances/{instanceId}', [ProcessInstanceController::class, 'show'])
            ->whereNumber('instanceId')->name('instances.show');
        Route::get('versions/{versionId}', [ProcessVersionController::class, 'show'])
            ->whereNumber('versionId')->name('versions.show');
        Route::get('entity-types', [ProcessEntityTypeController::class, 'index'])->name('entity-types.index');
        Route::get('template-parameters', [ProcessTemplateParameterController::class, 'index'])->name('template-parameters.index');
        Route::get('condition-fields', [ProcessConditionFieldController::class, 'index'])->name('condition-fields.index');
        Route::get('templates', [ProcessLetterTemplateController::class, 'index'])->name('templates.index');
    });

    // ───────────────────────── CRM — Master Data (فازِ ۱) ─────────────────────────
    Route::prefix('crm')->name('crm.')->group(function () {
        Route::prefix('parties/{party}/people/{person}/order-customers')
            ->where(['party' => '[0-9]+', 'person' => '[0-9]+'])
            ->controller(\App\Http\Controllers\Crm\CrmOrderCustomerAccessController::class)->group(function () {
                Route::get('/', 'show');
                Route::get('/candidates', 'candidates');
                Route::post('/rules', 'rule');
                Route::post('/assignment', 'assignment');
            });
        Route::get('order-customers', [\App\Http\Controllers\Crm\CrmOrderCustomerAccessController::class, 'customers']);
        // حذفِ عمومیِ اطلاعاتِ CRM — دسترسیِ واحدِ CRM_DELETE
        Route::post('delete/{entity}/{id}', [CrmDeleteController::class, 'destroy'])
            ->where('entity', '[a-z-]+')->whereNumber('id')->name('delete');
        Route::get('classification', [CrmClassificationController::class, 'page'])->name('classification.page');
        Route::get('classification/departments', [CrmClassificationController::class, 'departmentsIndex'])->name('classification.departments.index');
        Route::post('classification/departments', [CrmClassificationController::class, 'departmentsStore'])->name('classification.departments.store');
        Route::post('classification/departments/{departmentId}/toggle', [CrmClassificationController::class, 'departmentsToggle'])
            ->whereNumber('departmentId')->name('classification.departments.toggle');
        Route::get('classification/party-types', [CrmClassificationController::class, 'partyTypesIndex'])->name('classification.party-types.index');
        Route::post('classification/party-types', [CrmClassificationController::class, 'partyTypesStore'])->name('classification.party-types.store');
        Route::post('classification/party-types/{partyTypeId}/toggle', [CrmClassificationController::class, 'partyTypesToggle'])
            ->whereNumber('partyTypeId')->name('classification.party-types.toggle');
        Route::get('classification/activities', [CrmClassificationController::class, 'activitiesIndex'])->name('classification.activities.index');
        Route::post('classification/activities', [CrmClassificationController::class, 'activitiesStore'])->name('classification.activities.store');
        Route::post('classification/activities/{activityId}/toggle', [CrmClassificationController::class, 'activitiesToggle'])
            ->whereNumber('activityId')->name('classification.activities.toggle');

        Route::get('geography', [CrmGeographyController::class, 'page'])->name('geography.page');
        Route::get('geography/map-mappings', [CrmGeographyController::class, 'mapMappings'])->name('geography.map-mappings.index');
        Route::post('geography/map-mappings', [CrmGeographyController::class, 'saveMapMappings'])->name('geography.map-mappings.save');
        Route::post('geography/map-connections', [CrmGeographyController::class, 'saveMapConnections'])->name('geography.map-connections.save');
        Route::get('geography/map-city-points', [CrmGeographyController::class, 'cityPoints'])->name('geography.city-points.index');
        Route::get('geography/map-city-points/{cityId}', [CrmGeographyController::class, 'cityPointOptions'])->whereNumber('cityId')->name('geography.city-points.options');
        Route::post('geography/map-city-points', [CrmGeographyController::class, 'saveCityPoints'])->name('geography.city-points.save');
        Route::get('geography/provinces', [CrmGeographyController::class, 'provincesIndex'])->name('geography.provinces.index');
        Route::post('geography/provinces', [CrmGeographyController::class, 'provincesStore'])->name('geography.provinces.store');
        Route::post('geography/provinces/{provinceId}/toggle', [CrmGeographyController::class, 'provincesToggle'])
            ->whereNumber('provinceId')->name('geography.provinces.toggle');
        Route::get('geography/counties', [CrmGeographyController::class, 'countiesIndex'])->name('geography.counties.index');
        Route::post('geography/counties', [CrmGeographyController::class, 'countiesStore'])->name('geography.counties.store');
        Route::post('geography/counties/{countyId}/toggle', [CrmGeographyController::class, 'countiesToggle'])
            ->whereNumber('countyId')->name('geography.counties.toggle');
        Route::get('geography/cities', [CrmGeographyController::class, 'citiesIndex'])->name('geography.cities.index');
        Route::post('geography/cities', [CrmGeographyController::class, 'citiesStore'])->name('geography.cities.store');
        Route::post('geography/cities/{cityId}/toggle', [CrmGeographyController::class, 'citiesToggle'])
            ->whereNumber('cityId')->name('geography.cities.toggle');
        Route::get('geography/neighborhoods', [CrmGeographyController::class, 'neighborhoodsIndex'])->name('geography.neighborhoods.index');
        Route::post('geography/neighborhoods', [CrmGeographyController::class, 'neighborhoodsStore'])->name('geography.neighborhoods.store');
        Route::post('geography/neighborhoods/{neighborhoodId}/toggle', [CrmGeographyController::class, 'neighborhoodsToggle'])
            ->whereNumber('neighborhoodId')->name('geography.neighborhoods.toggle');
        Route::get('geography/municipal-zones', [CrmGeographyController::class, 'municipalZonesIndex'])->name('geography.municipal-zones.index');
        Route::post('geography/municipal-zones', [CrmGeographyController::class, 'municipalZonesStore'])->name('geography.municipal-zones.store');
        Route::post('geography/municipal-zones/{municipalZoneId}/toggle', [CrmGeographyController::class, 'municipalZonesToggle'])
            ->whereNumber('municipalZoneId')->name('geography.municipal-zones.toggle');

        Route::get('directory', [CrmDirectoryController::class, 'page'])->name('directory.page');
        Route::get('directory/titles', [CrmDirectoryController::class, 'titlesIndex'])->name('directory.titles.index');
        Route::post('directory/titles', [CrmDirectoryController::class, 'titlesStore'])->name('directory.titles.store');
        Route::post('directory/titles/{titleId}/toggle', [CrmDirectoryController::class, 'titlesToggle'])
            ->whereNumber('titleId')->name('directory.titles.toggle');
        Route::get('directory/positions', [CrmDirectoryController::class, 'positionsIndex'])->name('directory.positions.index');
        Route::post('directory/positions', [CrmDirectoryController::class, 'positionsStore'])->name('directory.positions.store');
        Route::post('directory/positions/{positionId}/toggle', [CrmDirectoryController::class, 'positionsToggle'])
            ->whereNumber('positionId')->name('directory.positions.toggle');
        Route::get('directory/contact-roles', [CrmDirectoryController::class, 'contactRolesIndex'])->name('directory.contact-roles.index');
        Route::post('directory/contact-roles', [CrmDirectoryController::class, 'contactRolesStore'])->name('directory.contact-roles.store');
        Route::post('directory/contact-roles/{contactRoleId}/toggle', [CrmDirectoryController::class, 'contactRolesToggle'])
            ->whereNumber('contactRoleId')->name('directory.contact-roles.toggle');
        Route::get('directory/contact-types', [CrmDirectoryController::class, 'contactTypesIndex'])->name('directory.contact-types.index');
        Route::post('directory/contact-types', [CrmDirectoryController::class, 'contactTypesStore'])->name('directory.contact-types.store');
        Route::post('directory/contact-types/{contactTypeId}/toggle', [CrmDirectoryController::class, 'contactTypesToggle'])
            ->whereNumber('contactTypeId')->name('directory.contact-types.toggle');
        Route::get('directory/address-titles', [CrmDirectoryController::class, 'addressTitlesIndex'])->name('directory.address-titles.index');
        Route::post('directory/address-titles', [CrmDirectoryController::class, 'addressTitlesStore'])->name('directory.address-titles.store');
        Route::post('directory/address-titles/{addressTitleId}/toggle', [CrmDirectoryController::class, 'addressTitlesToggle'])
            ->whereNumber('addressTitleId')->name('directory.address-titles.toggle');
        Route::get('directory/interaction-types', [CrmDirectoryController::class, 'interactionTypesIndex'])->name('directory.interaction-types.index');
        Route::post('directory/interaction-types', [CrmDirectoryController::class, 'interactionTypesStore'])->name('directory.interaction-types.store');
        Route::post('directory/interaction-types/{interactionTypeId}/toggle', [CrmDirectoryController::class, 'interactionTypesToggle'])
            ->whereNumber('interactionTypeId')->name('directory.interaction-types.toggle');
        Route::get('directory/ownership-types', [CrmDirectoryController::class, 'ownershipTypesIndex'])->name('directory.ownership-types.index');
        Route::post('directory/ownership-types', [CrmDirectoryController::class, 'ownershipTypesStore'])->name('directory.ownership-types.store');
        Route::post('directory/ownership-types/{ownershipTypeId}/toggle', [CrmDirectoryController::class, 'ownershipTypesToggle'])
            ->whereNumber('ownershipTypeId')->name('directory.ownership-types.toggle');

        // ───────────────── فازِ ۲: طرف‌حساب و موجودیت‌هایِ وابسته ─────────────────
        Route::get('parties', [CrmPartyController::class, 'page'])->name('parties.page');
        Route::get('parties-list', [CrmPartyController::class, 'index'])->name('parties.index');
        Route::get('party-options', [CrmPartyController::class, 'options'])->name('parties.options');
        Route::get('history/{entityType}/{entityId}', [\App\Http\Controllers\Crm\CrmRecordHistoryController::class, 'index'])
            ->whereIn('entityType', ['party', 'person'])->whereNumber('entityId');
        Route::get('parties/{partyId}', [CrmPartyController::class, 'show'])->whereNumber('partyId')->name('parties.show');
        Route::post('parties', [CrmPartyController::class, 'store'])->name('parties.store');
        Route::post('parties/{partyId}/toggle', [CrmPartyController::class, 'toggleActive'])
            ->whereNumber('partyId')->name('parties.toggle');
        Route::post('parties/{partyId}/cooperation', [CrmPartyController::class, 'setCooperation'])
            ->whereNumber('partyId')->name('parties.cooperation');
        Route::post('parties/{partyId}/user', [CrmPartyController::class, 'setUser'])
            ->whereNumber('partyId')->name('parties.user');
        Route::get('linkable-users', [CrmPartyController::class, 'linkableUsers'])->name('linkable-users');
        Route::get('parties/{partyId}/roles-positions', [CrmPartyController::class, 'rolesPositions'])
            ->whereNumber('partyId')->name('parties.roles-positions');

        Route::get('classifications', [CrmPartyClassificationController::class, 'index'])->name('classifications.index'); // ?partyId=
        Route::post('classifications', [CrmPartyClassificationController::class, 'store'])->name('classifications.store');
        Route::post('classifications/{classificationId}/toggle', [CrmPartyClassificationController::class, 'toggleActive'])
            ->whereNumber('classificationId')->name('classifications.toggle');

        Route::get('interactions', [CrmInteractionController::class, 'index'])->name('interactions.index'); // ?partyId=&type=&status=&projectId=
        Route::post('interactions', [CrmInteractionController::class, 'store'])->name('interactions.store');
        Route::get('parties/{partyId}/related-person-options', [CrmInteractionController::class, 'relatedPersonOptions'])
            ->whereNumber('partyId')->name('interactions.related-person-options');
        Route::get('parties/{partyId}/projects', [CrmInteractionController::class, 'projectsForParty'])
            ->whereNumber('partyId')->name('parties.projects');
        Route::post('interactions/{interactionId}/status', [CrmInteractionController::class, 'setStatus'])
            ->whereNumber('interactionId')->name('interactions.status');
        Route::post('interactions/{interactionId}/attachments', [CrmInteractionController::class, 'storeAttachments'])
            ->whereNumber('interactionId')->name('interactions.attachments.store');
        Route::put('interactions/{interactionId}/attachments/{attachmentId}', [CrmInteractionController::class, 'updateAttachmentDescription'])
            ->whereNumber(['interactionId', 'attachmentId'])->name('interactions.attachments.update');
        Route::get('interaction-attachments/{attachmentId}/download', [CrmInteractionController::class, 'downloadAttachment'])
            ->whereNumber('attachmentId')->name('interaction-attachments.download');
        Route::post('interaction-attachments/{attachmentId}/delete', [CrmInteractionController::class, 'destroyAttachment'])
            ->whereNumber('attachmentId')->name('interaction-attachments.delete');
        Route::post('interactions/{interactionId}/toggle', [CrmInteractionController::class, 'toggleActive'])
            ->whereNumber('interactionId')->name('interactions.toggle');

        Route::get('brands-page', [CrmBrandController::class, 'page'])->name('brands.page');
        Route::get('brands', [CrmBrandController::class, 'index'])->name('brands.index'); // ?search=&isActive=
        Route::get('brands/{brandId}', [CrmBrandController::class, 'show'])->whereNumber('brandId')->name('brands.show');
        Route::post('brands', [CrmBrandController::class, 'store'])->name('brands.store');
        Route::get('brands/{brandId}/logo', [CrmBrandController::class, 'logo'])->whereNumber('brandId')->name('brands.logo');
        Route::post('brands/{brandId}/toggle', [CrmBrandController::class, 'toggleActive'])
            ->whereNumber('brandId')->name('brands.toggle');
        // سهمِ برند در دستهٔ محصول — فقط از تبِ «برندها»ی جزئیاتِ طرف‌حساب
        Route::get('party-brand-categories', [CrmPartyController::class, 'brandCategoriesIndex'])->name('party-brand-categories.index'); // ?partyId=
        Route::get('parties/{partyId}/commercial-brands', [CrmPartyController::class, 'commercialBrandsIndex'])
            ->whereNumber('partyId')->name('parties.commercial-brands.index');
        Route::post('parties/{partyId}/commercial-brands', [CrmPartyController::class, 'commercialBrandsStore'])
            ->whereNumber('partyId')->name('parties.commercial-brands.store');
        Route::post('parties/{partyId}/commercial-brands/resolve-legacy', [CrmPartyController::class, 'resolveLegacyCommercialBrands'])
            ->whereNumber('partyId')->name('parties.commercial-brands.resolve-legacy');
        Route::post('parties/{partyId}/commercial-brands/{partyBrandId}/delete', [CrmPartyController::class, 'commercialBrandsDelete'])
            ->whereNumber('partyId')->whereNumber('partyBrandId')->name('parties.commercial-brands.delete');
        Route::get('parties/{partyId}/customer-market', [CrmPartyController::class, 'customerMarketAssociations'])->whereNumber('partyId');
        Route::post('parties/{partyId}/customer-market', [CrmPartyController::class, 'saveCustomerMarketAssociations'])->whereNumber('partyId');
        Route::get('parties/{partyId}/purchase-policy', [CrmPartyController::class, 'customerPurchasePolicy'])->whereNumber('partyId');
        Route::post('parties/{partyId}/purchase-policy', [CrmPartyController::class, 'saveCustomerPurchasePolicy'])->whereNumber('partyId');
        Route::get('parties/{partyId}/agent-category-policy', [CrmPartyController::class, 'commercialAgentCategoryPolicy'])->whereNumber('partyId');
        Route::post('parties/{partyId}/agent-category-policy', [CrmPartyController::class, 'saveCommercialAgentCategoryPolicy'])->whereNumber('partyId');
        Route::get('parties/{partyId}/supplier-category-policy', [CrmPartyController::class, 'supplierCategoryPolicy'])->whereNumber('partyId');
        Route::post('parties/{partyId}/supplier-category-policy/preview', [CrmPartyController::class, 'previewSupplierCategoryPolicy'])->whereNumber('partyId');
        Route::post('parties/{partyId}/supplier-category-policy', [CrmPartyController::class, 'saveSupplierCategoryPolicy'])->whereNumber('partyId');
        Route::post('party-brand-categories', [CrmPartyController::class, 'brandCategoriesStore'])->name('party-brand-categories.store');
        Route::post('party-brand-categories/{partyBrandCategoryId}/toggle', [CrmPartyController::class, 'brandCategoriesToggle'])
            ->whereNumber('partyBrandCategoryId')->name('party-brand-categories.toggle');

        // تصاویرِ طرف‌حساب (تبِ «ضمائم و سایر ویژگی‌ها») — مشاهده با CRM_VIEW، افزودن/حذف/ویرایشِ توضیح با CRM_MANAGE_PARTIES
        Route::get('parties/{partyId}/images', [CrmPartyController::class, 'imagesIndex'])
            ->whereNumber('partyId')->name('parties.images.index');
        Route::post('parties/{partyId}/images', [CrmPartyController::class, 'imagesStore'])
            ->whereNumber('partyId')->name('parties.images.store');
        Route::post('party-images/{imageId}/delete', [CrmPartyController::class, 'imagesDestroy'])
            ->whereNumber('imageId')->name('party-images.delete');
        Route::post('party-images/{imageId}/description', [CrmPartyController::class, 'imagesUpdateDescription'])
            ->whereNumber('imageId')->name('party-images.update-description');
        Route::get('party-images/{imageId}', [CrmPartyController::class, 'imageShow'])
            ->whereNumber('imageId')->name('party-images.show');
        // فایل‌هایِ پیوستِ طرف‌حساب (غیر از تصاویر) — مشاهده/دانلود با CRM_VIEW، افزودن/حذف/ویرایشِ توضیح با CRM_MANAGE_PARTIES
        Route::get('parties/{partyId}/attachments', [CrmPartyController::class, 'attachmentsIndex'])
            ->whereNumber('partyId')->name('parties.attachments.index');
        Route::post('parties/{partyId}/attachments', [CrmPartyController::class, 'attachmentsStore'])
            ->whereNumber('partyId')->name('parties.attachments.store');
        Route::post('party-attachments/{attachmentId}/delete', [CrmPartyController::class, 'attachmentsDestroy'])
            ->whereNumber('attachmentId')->name('party-attachments.delete');
        Route::post('party-attachments/{attachmentId}/description', [CrmPartyController::class, 'attachmentsUpdateDescription'])
            ->whereNumber('attachmentId')->name('party-attachments.update-description');
        Route::get('party-attachments/{attachmentId}/download', [CrmPartyController::class, 'attachmentDownload'])
            ->whereNumber('attachmentId')->name('party-attachments.download');
        // اطلاعاتِ تکمیلیِ طرف‌حساب — مشاهده با CRM_VIEW، ثبت/ویرایش با CRM_MANAGE_PARTIES
        Route::get('parties/{partyId}/supplementary-info', [CrmPartyController::class, 'supplementaryInfoShow'])
            ->whereNumber('partyId')->name('parties.supplementary-info.show');
        Route::post('parties/{partyId}/supplementary-info', [CrmPartyController::class, 'supplementaryInfoStore'])
            ->whereNumber('partyId')->name('parties.supplementary-info.store');

        Route::get('product-categories', [CrmProductCategoryController::class, 'page'])->name('product-categories.page');
        Route::get('product-categories-list', [CrmProductCategoryController::class, 'index'])->name('product-categories.index'); // ?search=&isActive=
        Route::post('product-categories', [CrmProductCategoryController::class, 'store'])->name('product-categories.store');
        Route::post('product-categories/{productCategoryId}/toggle', [CrmProductCategoryController::class, 'toggleActive'])
            ->whereNumber('productCategoryId')->name('product-categories.toggle');

        Route::get('addresses', [CrmAddressController::class, 'index'])->name('addresses.index'); // ?partyId=
        Route::get('addresses/counties', [CrmAddressController::class, 'countiesByProvince'])->name('addresses.counties'); // ?provinceId=
        Route::get('addresses/cities', [CrmAddressController::class, 'citiesByCounty'])->name('addresses.cities'); // ?countyId=
        Route::get('addresses/neighborhoods', [CrmAddressController::class, 'neighborhoodsByCity'])->name('addresses.neighborhoods'); // ?cityId=
        Route::get('addresses/municipal-zones', [CrmAddressController::class, 'municipalZones'])->name('addresses.municipal-zones');
        Route::get('addresses/location-search', [CrmAddressController::class, 'locationSearch'])
            ->middleware('throttle:60,1')->name('addresses.location-search'); // ?term=&city= — proxyِ «تبدیل آدرس به نقطه» نشان
        Route::post('addresses', [CrmAddressController::class, 'store'])->name('addresses.store');
        Route::post('addresses/{addressId}/toggle', [CrmAddressController::class, 'toggleActive'])
            ->whereNumber('addressId')->name('addresses.toggle');

        Route::get('contacts', [CrmContactController::class, 'index'])->name('contacts.index'); // ?partyId=
        Route::post('contacts', [CrmContactController::class, 'store'])->name('contacts.store');
        Route::post('contacts/{contactId}/toggle', [CrmContactController::class, 'toggleActive'])
            ->whereNumber('contactId')->name('contacts.toggle');

        Route::get('persons-page', [CrmPersonController::class, 'page'])->name('persons.page');
        Route::get('persons', [CrmPersonController::class, 'index'])->name('persons.index'); // ?search=
        Route::get('persons/{personId}', [CrmPersonController::class, 'show'])->whereNumber('personId')->name('persons.show');
        Route::get('persons/{personId}/party-options', [CrmPersonController::class, 'partyOptions'])->whereNumber('personId')->name('persons.party-options');
        Route::post('persons', [CrmPersonController::class, 'store'])->name('persons.store');
        Route::post('persons/{personId}/toggle', [CrmPersonController::class, 'toggleActive'])
            ->whereNumber('personId')->name('persons.toggle');
        Route::post('persons/{personId}/cooperation', [CrmPersonController::class, 'setCooperation'])
            ->whereNumber('personId')->name('persons.cooperation');
        Route::post('persons/{personId}/user', [CrmPersonController::class, 'setUser'])
            ->whereNumber('personId')->name('persons.user');

        Route::get('relations', [CrmPersonController::class, 'relationsIndex'])->name('relations.index'); // ?partyId=
        Route::get('relations/{relationId}/roles', [CrmPersonController::class, 'relationRoles'])
            ->whereNumber('relationId')->name('relations.roles');
        Route::get('relations/{relationId}/commercial-access', [\App\Http\Controllers\Crm\CrmOrderCustomerAccessController::class, 'operatorAccess'])
            ->whereNumber('relationId')->name('relations.commercial-access.show');
        Route::post('relations/{relationId}/commercial-access', [\App\Http\Controllers\Crm\CrmOrderCustomerAccessController::class, 'saveOperatorAccess'])
            ->whereNumber('relationId')->name('relations.commercial-access.save');
        Route::prefix('relations/{relationId}/commercial-account')->whereNumber('relationId')
            ->controller(\App\Http\Controllers\Crm\CrmOrderCustomerAccessController::class)->group(function () {
                Route::get('/', 'commercialAccount')->name('relations.commercial-account.show');
                Route::get('/operation-context', 'commercialAccountContext')->name('relations.commercial-account.context');
                Route::post('/', 'saveCommercialAccount')->name('relations.commercial-account.save');
                Route::post('/reset-password', 'resetCommercialAccountPassword')->name('relations.commercial-account.reset');
            });
        Route::post('relations', [CrmPersonController::class, 'relationsStore'])->name('relations.store');
        Route::post('relations/{relationId}/toggle', [CrmPersonController::class, 'relationsToggle'])
            ->whereNumber('relationId')->name('relations.toggle');
    });

    // تنظیمات شرکت
    Route::middleware(RequireMenuAccess::class.':company')->group(function () {
        Route::get('company', [CompanyController::class, 'index'])->name('company.index');
        Route::post('company', [CompanyController::class, 'store'])->name('company.store');
    });

    // پروفایل
    Route::get('/change-password', [ProfileController::class, 'showChangePassword'])->name('profile.change-password');
    Route::post('/change-password', [ProfileController::class, 'changePassword'])->name('profile.change-password.update');

    // خروج
    Route::post('/logout', [AuthController::class, 'logout'])->block()->name('logout');
    
});

// لوگو و فاوآیکون شرکت
Route::get('company/logo', [CompanyController::class, 'logo'])->name('company.logo');
Route::get('company/favicon', [CompanyController::class, 'favicon'])->name('company.favicon');
Route::get('company/pwa-icon/{size}', [CompanyController::class, 'pwaIcon'])->whereNumber('size')->name('company.pwa-icon');
Route::get('manifest.json', [CompanyController::class, 'manifest'])->name('company.manifest');

// مسیر اصلی → لاگین
Route::get('/', function () {
    return redirect()->route('login');
});
