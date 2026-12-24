import { useEffect, useMemo, useState } from 'react';
import { Card, Row, Col, Typography, Space, Avatar, Button, Tooltip, List, Tag, Empty, Spin } from 'antd';
import * as AntIcons from '@ant-design/icons';
import {
    AppstoreOutlined,
    BarChartOutlined,
    FileTextOutlined,
    FolderOutlined,
    LayoutOutlined,
    LinkOutlined,
    ArrowLeftOutlined,
    InboxOutlined,
    ThunderboltOutlined,
    CheckCircleOutlined,
    ExpandOutlined,
    CalendarOutlined,
    ClockCircleOutlined,
} from '@ant-design/icons';
import { router, usePage } from '@inertiajs/react';
import MainLayout from '../Layouts/MainLayout';
import CompanyLogo from '../Components/CompanyLogo';
import ChipTabs from '../Components/ChipTabs';
import { useMessageUnread } from '../Utils/useMessageUnread';
import { WILL_NOT_DO_STATUS } from '../Utils/taskStatus';
import { THEME, STYLES } from '../theme';
import { toApiDate } from '../Utils/jalaliCalendar';

const { Title, Text } = Typography;

/* ------------------------------------------------------------------ */
/* تایپ‌ها                                                             */
/* ------------------------------------------------------------------ */

interface HomeTab {
    MenuID: number;
    MenuCode: string;
    MenuTitle: string;
    MenuKind: string;
    Url: string | null;
    Icon: string | null;
    SortOrder: number;
    Description: string | null;
}

interface HomeTabItem {
    TabMenuID: number;
    ItemID: number;
    ItemType: 'MENU' | 'REPORT';
    ItemCode: string;
    ItemTitle: string;
    ItemKind: string;
    Url: string | null;
    Icon: string | null;
    SortOrder: number;
    Description: string | null;
    ReportID: number | null;
    /** عرض پنجره از 24 (اختیاری — اگر ستون PanelWidth اضافه شود) */
    PanelWidth?: number | null;
}

interface PriorityStat {
    msgPriorityID: number | null;
    Code: number | null;
    PriorityName: string;
    PrioritySortOrder: number;
    MessageCount: number;
    WillNotDoCount?: number | string | null;
}

/** یک اولویت فعال از `sp_GetMsgPriorities` (همان ساختار صفحه‌ی «نامه‌ها») */
interface MsgPriority {
    msgPriorityID: number;
    Code: number | null;
    Name: string;
    Description: string | null;
    SortOrder: number;
    IsActive: boolean | number;
}

/* ------------------------------------------------------------------ */
/* استایل                                                              */
/* ------------------------------------------------------------------ */

const DASH_CSS = `
/* پنجره (Panel) */
.dash-panel {
    border-radius: 16px;
    border: 1px solid #EFECFB;
    background: #fff;
    box-shadow: 0 2px 10px rgba(17,24,39,.05);
    height: 100%;
    display: flex;
    flex-direction: column;
    overflow: hidden;
    transition: box-shadow .25s ease, transform .25s ease;
}
.dash-panel:hover {
    box-shadow: 0 10px 26px rgba(102,126,234,.14);
}
.dash-panel-head {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 12px 16px;
    background: linear-gradient(135deg, #F7F5FE 0%, #FFFFFF 100%);
    border-bottom: 1px solid #EFECFB;
}
.dash-panel-body {
    padding: 16px;
    flex: 1;
}

/* کارت میان‌بر داخل پنجره */
.shortcut-row {
    display: flex; align-items: center; gap: 10px;
    padding: 10px 12px; border-radius: 10px;
    border: 1px solid #F3F4F6; background: #FCFCFF;
    cursor: pointer; transition: all .2s ease; margin-bottom: 8px;
}
.shortcut-row:last-child { margin-bottom: 0; }
.shortcut-row:hover { background: #F5F3FF; border-color: #DDD6FE; transform: translateX(-3px); }

/* کارت اولویت پیام */
.priority-card {
    border-radius: 14px; padding: 16px; cursor: pointer;
    transition: all .25s ease; position: relative; overflow: hidden; height: 100%;
}
.priority-card:hover { transform: translateY(-4px); box-shadow: 0 12px 24px rgba(0,0,0,.14); }
.priority-card .pc-glow {
    position: absolute; width: 110px; height: 110px; border-radius: 50%;
    background: rgba(255,255,255,.16); top: -46px; left: -26px;
}
`;

/* ------------------------------------------------------------------ */
/* کمکی‌ها                                                             */
/* ------------------------------------------------------------------ */

const renderIcon = (name: string | null, style: React.CSSProperties = {}) => {
    if (!name) return <AppstoreOutlined style={style} />;
    const key = name.endsWith('Outlined') ? name : `${name}Outlined`;
    const IconComponent = (AntIcons as any)[key];
    return IconComponent ? <IconComponent style={style} /> : <AppstoreOutlined style={style} />;
};

const itemTypeMeta = (item: HomeTabItem) => {
    if (item.ItemType === 'REPORT') {
        return { color: '#7C3AED', gradient: 'linear-gradient(135deg, #8B5CF6 0%, #6D28D9 100%)', label: 'گزارش', icon: <BarChartOutlined /> };
    }
    switch (item.ItemKind) {
        case 'FOLDER':
            return { color: '#D97706', gradient: 'linear-gradient(135deg, #FBBF24 0%, #D97706 100%)', label: 'پوشه', icon: <FolderOutlined /> };
        case 'LINK':
            return { color: '#0891B2', gradient: 'linear-gradient(135deg, #22D3EE 0%, #0891B2 100%)', label: 'لینک', icon: <LinkOutlined /> };
        default:
            return { color: '#2563EB', gradient: 'linear-gradient(135deg, #60A5FA 0%, #2563EB 100%)', label: 'صفحه', icon: <FileTextOutlined /> };
    }
};

const priorityTheme = (sortOrder: number, maxSort: number) => {
    if (sortOrder === 0) {
        return { gradient: 'linear-gradient(135deg, #9CA3AF 0%, #6B7280 100%)', shadow: 'rgba(107,114,128,.35)' };
    }
    const ratio = maxSort <= 1 ? 1 : (sortOrder - 1) / (maxSort - 1);
    if (ratio >= 0.75) return { gradient: 'linear-gradient(135deg, #F87171 0%, #DC2626 100%)', shadow: 'rgba(220,38,38,.35)' };
    if (ratio >= 0.5)  return { gradient: 'linear-gradient(135deg, #FB923C 0%, #EA580C 100%)', shadow: 'rgba(234,88,12,.35)' };
    if (ratio >= 0.25) return { gradient: 'linear-gradient(135deg, #FBBF24 0%, #D97706 100%)', shadow: 'rgba(217,119,6,.35)' };
    return { gradient: 'linear-gradient(135deg, #34D399 0%, #059669 100%)', shadow: 'rgba(5,150,105,.35)' };
};

/* ------------------------------------------------------------------ */
/* پوسته‌ی پنجره                                                       */
/* ------------------------------------------------------------------ */

interface PanelProps {
    title: string;
    icon: React.ReactNode;
    accent: string;
    extraText?: string;
    onOpen?: () => void;
    children: React.ReactNode;
}

function Panel({ title, icon, accent, extraText, onOpen, children }: PanelProps) {
    return (
        <div className="dash-panel">
            <div className="dash-panel-head">
                <div
                    style={{
                        width: 34, height: 34, borderRadius: 10,
                        background: accent, color: '#fff',
                        display: 'flex', alignItems: 'center', justifyContent: 'center',
                        fontSize: 16, flexShrink: 0,
                    }}
                >
                    {icon}
                </div>
                <div style={{ flex: 1, minWidth: 0 }}>
                    <Text strong style={{ fontSize: 14 }}>{title}</Text>
                    {extraText && (
                        <div>
                            <Text type="secondary" style={{ fontSize: 11 }}>{extraText}</Text>
                        </div>
                    )}
                </div>
                {onOpen && (
                    <Tooltip title="باز کردن">
                        <Button
                            type="text"
                            size="small"
                            icon={<ExpandOutlined />}
                            style={{ color: THEME.primary }}
                            onClick={onOpen}
                        />
                    </Tooltip>
                )}
            </div>
            <div className="dash-panel-body">{children}</div>
        </div>
    );
}

/* ------------------------------------------------------------------ */
/* محتوای پنجره: پیام‌های من                                           */
/* ------------------------------------------------------------------ */

interface PriorityRow {
    id: number | null;
    name: string;
    sortOrder: number;
    count: number;
}

function MyMessagesContent({
    stats,
    priorities,
}: {
    stats: PriorityStat[];
    priorities: MsgPriority[];
}) {
    const statList = stats || [];

    // درایور sqlsrv مقادیر عددی را به‌صورت رشته برمی‌گرداند ⇒ همه‌جا صریحاً به عدد تبدیل می‌شود.
    const num = (v: unknown) => Number(v ?? 0) || 0;

    // شمارش هر اولویت از روی stats؛ کلید = msgPriorityID (به‌صورت عدد)
    const countByPriority = new Map<number, number>();
    statList.forEach((s) => {
        if (s.msgPriorityID !== null && s.msgPriorityID !== undefined) {
            const key = num(s.msgPriorityID);
            countByPriority.set(key, (countByPriority.get(key) || 0) + num(s.MessageCount));
        }
    });

    // منبع اصلی کارت‌ها = لیست کامل اولویت‌های فعال (از DB).
    const byId = new Map<number, PriorityRow>();
    (priorities || []).forEach((p) => {
        const id = num(p.msgPriorityID);
        byId.set(id, {
            id,
            name: p.Name,
            sortOrder: num(p.SortOrder),
            count: countByPriority.get(id) || 0,
        });
    });

    // ایمنی: اولویتی که در stats شمارش دارد ولی در لیست فعال نیست (مثلاً بعداً غیرفعال شده
    // ولی پیام قدیمی دارد) هم اضافه شود تا count واقعی گم نشود.
    statList.forEach((s) => {
        if (s.msgPriorityID === null || s.msgPriorityID === undefined) return;
        const id = num(s.msgPriorityID);
        if (!byId.has(id) && num(s.MessageCount) > 0) {
            byId.set(id, { id, name: s.PriorityName, sortOrder: num(s.PrioritySortOrder), count: num(s.MessageCount) });
        }
    });

    // مرتب بر اساس SortOrder واقعی (نزولی — بالاترین اولویت اول).
    const rows: PriorityRow[] = [...byId.values()].sort((a, b) => b.sortOrder - a.sortOrder);

    // ردیف «بدون اولویت» فقط اگر واقعاً آیتمی بدون اولویت وجود داشته باشد.
    const noPriority = statList.find(
        (s) => (s.msgPriorityID === null || s.msgPriorityID === undefined) && num(s.MessageCount) > 0,
    );
    if (noPriority) {
        rows.push({
            id: null,
            name: noPriority.PriorityName || 'بدون اولویت',
            sortOrder: 0,
            count: num(noPriority.MessageCount),
        });
    }

    const total = rows.reduce((sum, r) => sum + r.count, 0);
    const maxSort = Math.max(1, ...rows.map((r) => r.sortOrder));

    // اگر هیچ اولویت فعالی در سیستم تعریف نشده باشد (حالت نادر) پیام وضعیت نشان بده.
    if (rows.length === 0) {
        return (
            <div
                style={{
                    background: 'linear-gradient(180deg, #F0FDF4 0%, #FFFFFF 100%)',
                    border: '1px dashed #86EFAC',
                    borderRadius: 12, padding: '32px 20px', textAlign: 'center',
                }}
            >
                <CheckCircleOutlined style={{ fontSize: 38, color: '#10B981', marginBottom: 10 }} />
                <Text strong style={{ display: 'block', fontSize: 14 }}>
                    پیام رسیدگی‌نشده‌ای ندارید
                </Text>
                <Text type="secondary" style={{ fontSize: 12 }}>همه‌چیز مرتب است 🎉</Text>
            </div>
        );
    }

    return (
        <>
        {total === 0 && (
            <div
                style={{
                    display: 'flex', alignItems: 'center', gap: 8,
                    background: 'linear-gradient(180deg, #F0FDF4 0%, #FFFFFF 100%)',
                    border: '1px dashed #86EFAC',
                    borderRadius: 12, padding: '10px 14px', marginBottom: 12,
                }}
            >
                <CheckCircleOutlined style={{ fontSize: 18, color: '#10B981' }} />
                <Text style={{ fontSize: 12 }}>پیام رسیدگی‌نشده‌ای ندارید — همه‌چیز مرتب است 🎉</Text>
            </div>
        )}
        <Row gutter={[12, 12]}>
            {rows.map((row) => {
                // کارت اولویت همیشه رنگی و با آیکون است — count صفر فقط عددش صفر است،
                // ظاهر کارت تغییری نمی‌کند.
                const th = priorityTheme(row.sortOrder, maxSort);

                return (
                    <Col xs={12} md={8} xl={6} key={row.id ?? 'none'}>
                        <div
                            className="priority-card"
                            style={{
                                background: th.gradient,
                                boxShadow: `0 8px 18px ${th.shadow}`,
                                border: '1px solid transparent',
                            }}
                            onClick={() =>
                                router.visit(
                                    row.id
                                        ? `/messages?msg_priority_id=${row.id}`
                                        : '/messages'
                                )
                            }
                        >
                            <div className="pc-glow" />
                            <div style={{ position: 'relative' }}>
                                <Space size={5}>
                                    <ThunderboltOutlined
                                        style={{ fontSize: 13, color: 'rgba(255,255,255,.9)' }}
                                    />
                                    <Text
                                        style={{
                                            fontSize: 12, fontWeight: 600,
                                            color: 'rgba(255,255,255,.95)',
                                        }}
                                    >
                                        {row.name}
                                    </Text>
                                </Space>
                                <div style={{ marginTop: 8, display: 'flex', alignItems: 'baseline', gap: 5 }}>
                                    <span
                                        style={{
                                            fontSize: 26, fontWeight: 800, lineHeight: 1,
                                            color: '#fff', fontFamily: 'monospace',
                                        }}
                                    >
                                        {row.count}
                                    </span>
                                    <span style={{ fontSize: 11, color: 'rgba(255,255,255,.85)' }}>
                                        پیام
                                    </span>
                                </div>
                            </div>
                        </div>
                    </Col>
                );
            })}
        </Row>
        </>
    );
}

/* ------------------------------------------------------------------ */
/* محتوای پنجره: میان‌برها (زیرمنوهای یک پوشه یا گزارش‌ها)              */
/* ------------------------------------------------------------------ */

function ShortcutContent({ items }: { items: HomeTabItem[] }) {
    return (
        <div>
            {items.map((item) => {
                const meta = itemTypeMeta(item);
                return (
                    <div
                        key={`${item.ItemType}-${item.ItemID}`}
                        className="shortcut-row"
                        onClick={() => item.Url && router.visit(item.Url)}
                    >
                        <div
                            style={{
                                width: 34, height: 34, borderRadius: 9,
                                background: meta.gradient, color: '#fff',
                                display: 'flex', alignItems: 'center', justifyContent: 'center',
                                fontSize: 15, flexShrink: 0,
                            }}
                        >
                            {item.Icon ? renderIcon(item.Icon) : meta.icon}
                        </div>
                        <div style={{ flex: 1, minWidth: 0 }}>
                            <Text strong style={{ fontSize: 13, display: 'block' }}>{item.ItemTitle}</Text>
                            <Text type="secondary" style={{ fontSize: 11, fontFamily: 'monospace', direction: 'ltr' }}>
                                {item.ItemCode}
                            </Text>
                        </div>
                        <ArrowLeftOutlined style={{ color: meta.color, fontSize: 12 }} />
                    </div>
                );
            })}
        </div>
    );
}

/* ------------------------------------------------------------------ */
/* محتوای پنجره: رویدادهای امروز من                                    */
/* ------------------------------------------------------------------ */

interface TodayEvent {
    EventID: number;
    OccurrenceKey: string;
    Title: string;
    StartDateTime: string;
    EndDateTime: string;
    IsAllDay: boolean | number;
    Color: string;
    Status: 'CONFIRMED' | 'TENTATIVE' | 'CANCELLED' | 'DONE';
    MyRelation: 'CREATOR' | 'OWNER' | 'ATTENDEE' | 'NONE';
}

const REL_LABEL: Record<string, string> = {
    CREATOR: 'ساخته‌ی شما',
    OWNER: 'به عهده‌ی شما',
    ATTENDEE: 'دعوت‌شده',
};

function hhmm(dt: string): string {
    const d = new Date(dt);
    return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}

function TodayEventsContent() {
    const [loading, setLoading] = useState(true);
    const [events, setEvents] = useState<TodayEvent[]>([]);

    useEffect(() => {
        const today = toApiDate(new Date());
        const params = new URLSearchParams({ from: today, to: today });
        fetch(`/calendar/events?${params.toString()}`, {
            headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' },
            credentials: 'same-origin',
        })
            .then((r) => (r.ok ? r.json() : { events: [] }))
            .then((data) => setEvents(data.events || []))
            .catch(() => setEvents([]))
            .finally(() => setLoading(false));
    }, []);

    const sorted = [...events].sort((a, b) => {
        const aAll = Number(a.IsAllDay) === 1 ? 0 : 1;
        const bAll = Number(b.IsAllDay) === 1 ? 0 : 1;
        if (aAll !== bAll) return aAll - bAll;
        return new Date(a.StartDateTime).getTime() - new Date(b.StartDateTime).getTime();
    });

    if (loading) {
        return (
            <div style={{ textAlign: 'center', padding: 24 }}>
                <Spin />
            </div>
        );
    }

    if (sorted.length === 0) {
        return (
            <div
                style={{
                    background: 'linear-gradient(180deg, #F5F3FF 0%, #FFFFFF 100%)',
                    border: '1px dashed #DDD6FE',
                    borderRadius: 12,
                    padding: '28px 20px',
                    textAlign: 'center',
                }}
            >
                <CalendarOutlined style={{ fontSize: 34, color: THEME.primary, marginBottom: 8 }} />
                <Text strong style={{ display: 'block', fontSize: 14 }}>
                    امروز رویدادی ندارید
                </Text>
                <Text type="secondary" style={{ fontSize: 12 }}>
                    برای افزودن رویداد به تقویم بروید
                </Text>
            </div>
        );
    }

    return (
        <List
            dataSource={sorted}
            split={false}
            renderItem={(ev) => {
                const allDay = Number(ev.IsAllDay) === 1;
                return (
                    <div
                        className="shortcut-row"
                        onClick={() => router.visit('/calendar')}
                        style={{ opacity: ev.Status === 'CANCELLED' ? 0.6 : 1 }}
                    >
                        <span
                            style={{
                                width: 10,
                                height: 10,
                                borderRadius: '50%',
                                background: ev.Color || THEME.primary,
                                flexShrink: 0,
                            }}
                        />
                        <div
                            style={{
                                fontFamily: 'monospace',
                                direction: 'ltr',
                                fontSize: 12,
                                minWidth: allDay ? 62 : 90,
                                color: THEME.textSecondary,
                                textAlign: 'center',
                            }}
                        >
                            {allDay ? 'تمام‌روز' : `${hhmm(ev.StartDateTime)}–${hhmm(ev.EndDateTime)}`}
                        </div>
                        <div style={{ flex: 1, minWidth: 0 }}>
                            <Text
                                strong
                                style={{
                                    fontSize: 13,
                                    display: 'block',
                                    textDecoration: ev.Status === 'CANCELLED' ? 'line-through' : 'none',
                                }}
                            >
                                {ev.Title}
                            </Text>
                            {REL_LABEL[ev.MyRelation] && (
                                <Text type="secondary" style={{ fontSize: 11 }}>
                                    {REL_LABEL[ev.MyRelation]}
                                </Text>
                            )}
                        </div>
                        {ev.Status === 'TENTATIVE' && (
                            <Tag color="warning" style={{ borderRadius: 6, fontSize: 10 }}>
                                موقت
                            </Tag>
                        )}
                        {ev.Status === 'DONE' && (
                            <Tag color="success" style={{ borderRadius: 6, fontSize: 10 }}>
                                انجام شده
                            </Tag>
                        )}
                        <ArrowLeftOutlined style={{ color: THEME.primary, fontSize: 12 }} />
                    </div>
                );
            }}
        />
    );
}

/* ------------------------------------------------------------------ */
/* صفحه داشبورد                                                        */
/* ------------------------------------------------------------------ */

export default function Dashboard() {
    const { auth, company, homeTabs, homeTabItems, messagePriorityStats, priorities, canViewCalendar } =
        usePage().props as any;

    const tabs: HomeTab[] = homeTabs || [];
    const items: HomeTabItem[] = homeTabItems || [];
    const stats: PriorityStat[] = messagePriorityStats || [];
    const priorityList: MsgPriority[] = priorities || [];

    const { total: unreadTotal } = useMessageUnread();

    const [activeKey, setActiveKey] = useState<string>(
        tabs.length ? String(tabs[0].MenuID) : ''
    );

    const itemsByTab = useMemo(() => {
        const map: Record<number, HomeTabItem[]> = {};
        items.forEach((item) => {
            if (!map[item.TabMenuID]) map[item.TabMenuID] = [];
            map[item.TabMenuID].push(item);
        });
        return map;
    }, [items]);

    /**
     * آیا این تب پنجره «پیام‌های من» (کارت‌های اولویت) را دارد؟
     * تشخیص صریح بر اساس Url / MenuCode مربوط به my-messages، یا عنوان تب
     * «کارهای روزانه من». (fallback قبلی روی تب اول — index === 0 — حذف شده تا
     * پنجره به اشتباه در تب‌های نامرتبط ظاهر نشود.)
     */
    const hasMessagesPanel = (tab: HomeTab) => {
        const key = `${tab.Url || ''} ${tab.MenuCode || ''}`.toLowerCase();
        if (key.includes('my-messages') || key.includes('mymessages') || key.includes('daily-tasks')) {
            return true;
        }
        return (tab.MenuTitle || '').includes('کارهای روزانه من');
    };

    /**
     * ساخت پنجره‌های یک تب
     * - پنجره پیام‌های من (فقط در تبی که با my-messages / mymessages مشخص شده باشد)
     * - هر «پوشه» ⇒ یک پنجره که میان‌برهای داخلش را نشان می‌دهد
     * - گزارش‌ها و صفحه‌ها ⇒ داخل یک پنجره «میان‌برها»
     */
    const buildPanels = (tab: HomeTab) => {
        const tabItems = itemsByTab[tab.MenuID] || [];
        const panels: { key: string; span: number; node: React.ReactNode }[] = [];

        if (hasMessagesPanel(tab)) {
            panels.push({
                key: 'w-messages',
                span: 24,
                node: (
                    <Panel
                        title="پیام‌های من"
                        icon={<InboxOutlined />}
                        accent={THEME.primaryGradient}
                        extraText="نیازمند رسیدگی · بر اساس اولویت"
                        onOpen={() => router.visit('/messages')}
                    >
                        <MyMessagesContent stats={stats} priorities={priorityList} />
                        {stats[0]?.WillNotDoCount != null && (
                            <Tag style={{ marginBlockStart: 12 }}>
                                {WILL_NOT_DO_STATUS} · {Number(stats[0].WillNotDoCount).toLocaleString('fa-IR')}
                            </Tag>
                        )}
                    </Panel>
                ),
            });

            // کارت «رویدادهای امروز من» — دقیقاً زیر کارت پیام‌های من (فقط با دسترسی تقویم)
            if (canViewCalendar) {
                panels.push({
                    key: 'w-today-events',
                    span: 24,
                    node: (
                        <Panel
                            title="رویدادهای امروز من"
                            icon={<CalendarOutlined />}
                            accent="linear-gradient(135deg, #34D399 0%, #059669 100%)"
                            extraText="از تقویم شما"
                            onOpen={() => router.visit('/calendar')}
                        >
                            <TodayEventsContent />
                        </Panel>
                    ),
                });
            }
        }

        const reports = tabItems.filter((i) => i.ItemType === 'REPORT');
        const folders = tabItems.filter((i) => i.ItemType === 'MENU' && i.ItemKind === 'FOLDER');
        const pages = tabItems.filter((i) => i.ItemType === 'MENU' && i.ItemKind !== 'FOLDER');

        // هر پوشه یک پنجره مستقل
        folders.forEach((folder) => {
            const children = items.filter((i) => i.TabMenuID === folder.ItemID);
            panels.push({
                key: `folder-${folder.ItemID}`,
                span: folder.PanelWidth || 12,
                node: (
                    <Panel
                        title={folder.ItemTitle}
                        icon={folder.Icon ? renderIcon(folder.Icon) : <FolderOutlined />}
                        accent="linear-gradient(135deg, #FBBF24 0%, #D97706 100%)"
                        extraText={`${children.length} مورد`}
                        onOpen={folder.Url ? () => router.visit(folder.Url!) : undefined}
                    >
                        {children.length ? (
                            <ShortcutContent items={children} />
                        ) : (
                            <Text type="secondary" style={{ fontSize: 12 }}>موردی ثبت نشده است</Text>
                        )}
                    </Panel>
                ),
            });
        });

        // پنجره گزارش‌ها
        if (reports.length) {
            panels.push({
                key: 'reports',
                span: 12,
                node: (
                    <Panel
                        title="گزارش‌ها"
                        icon={<BarChartOutlined />}
                        accent="linear-gradient(135deg, #8B5CF6 0%, #6D28D9 100%)"
                        extraText={`${reports.length} گزارش`}
                    >
                        <ShortcutContent items={reports} />
                    </Panel>
                ),
            });
        }

        // پنجره میان‌برها (صفحه‌ها)
        if (pages.length) {
            panels.push({
                key: 'pages',
                span: 12,
                node: (
                    <Panel
                        title="میان‌برها"
                        icon={<AppstoreOutlined />}
                        accent="linear-gradient(135deg, #60A5FA 0%, #2563EB 100%)"
                        extraText={`${pages.length} مورد`}
                    >
                        <ShortcutContent items={pages} />
                    </Panel>
                ),
            });
        }

        return panels;
    };

    // داده‌ی هر تب: پنجره‌ها یک‌بار ساخته می‌شود و هم برای شمارنده‌ی چیپ و هم برای بدنه استفاده می‌شود
    const tabsData = tabs.map((tab) => ({
        tab,
        panels: buildPanels(tab),
    }));

    // آیتم‌های نوار تب به‌شکل چیپ — همان الگوی ChipTabs در «نامه‌ها» و «پروژه‌ها»
    // تب پیام‌ها از شمارندهٔ سربرگ استفاده می‌کند. تب‌های دیگر تعداد پنجره‌ها را نشان می‌دهند.
    const tabDefs = tabsData.map(({ tab, panels }) => ({
        key: String(tab.MenuID),
        label: tab.MenuTitle,
        icon: renderIcon(tab.Icon),
        count: (hasMessagesPanel(tab) ? unreadTotal : panels.length) || null,
    }));

    const activeTabData =
        tabsData.find((d) => String(d.tab.MenuID) === activeKey) ?? tabsData[0];

    const renderTabBody = (tab: HomeTab, panels: ReturnType<typeof buildPanels>) => (
        <div>
            {tab.Description && (
                <div
                    style={{
                        background: '#F7F5FE', border: '1px solid #EFECFB',
                        borderRadius: 10, padding: '10px 14px', marginBottom: 16,
                    }}
                >
                    <Text type="secondary" style={{ fontSize: 13 }}>{tab.Description}</Text>
                </div>
            )}

            {panels.length === 0 ? (
                <div
                    style={{
                        background: 'linear-gradient(180deg, #FAFAFF 0%, #FFFFFF 100%)',
                        border: '1px dashed #DDD6FE',
                        borderRadius: 14, padding: '48px 24px', textAlign: 'center',
                    }}
                >
                    <div
                        style={{
                            width: 64, height: 64, borderRadius: 18, margin: '0 auto 16px',
                            background: THEME.primaryGradientLight,
                            display: 'flex', alignItems: 'center', justifyContent: 'center',
                            fontSize: 28, color: THEME.primary,
                        }}
                    >
                        <LayoutOutlined />
                    </div>
                    <Text strong style={{ display: 'block', fontSize: 15 }}>
                        این تب هنوز پنجره‌ای ندارد
                    </Text>
                    <Text type="secondary" style={{ fontSize: 12 }}>
                        در «مدیریت گزارشات» یا «مدیریت منوها»، منوی والد را «{tab.MenuTitle}» انتخاب کنید
                    </Text>
                </div>
            ) : (
                <Row gutter={[16, 16]}>
                    {panels.map((p) => (
                        <Col xs={24} lg={p.span} key={p.key}>
                            {p.node}
                        </Col>
                    ))}
                </Row>
            )}
        </div>
    );

    return (
        <MainLayout>
            <style>{DASH_CSS}</style>

            {/* هدر خوشامدگویی */}
            <Card
                style={{ marginBottom: 24, ...STYLES.card, background: THEME.primaryGradient, border: 'none' }}
                styles={{ body: { padding: 24 } }}
            >
                <Row align="middle" justify="space-between">
                    <Col>
                        <Space size="middle">
                            <Avatar
                                size={64}
                                style={{
                                    background: 'rgba(255,255,255,0.2)',
                                    border: '3px solid rgba(255,255,255,0.4)',
                                    fontSize: 28, fontWeight: 'bold',
                                }}
                            >
                                {auth?.user?.FirstName?.charAt(0) || 'م'}
                            </Avatar>
                            <div>
                                <Title level={3} style={{ color: '#fff', margin: 0 }}>
                                    سلام {auth?.user?.FullName || 'کاربر'} 👋
                                </Title>
                                <Text style={{ color: 'rgba(255,255,255,0.9)', fontSize: 14 }}>
                                    خلاصه فعالیت‌های امروز شما
                                </Text>
                            </div>
                        </Space>
                    </Col>
                    <Col>
                        <CompanyLogo
                            hasLogo={company?.LogoMimeType}
                            variant="welcome"
                            fallback="📊"
                        />
                    </Col>
                </Row>
            </Card>

            {/* تب‌های صفحه اصلی */}
            <Card style={STYLES.card} styles={{ body: { padding: '16px 20px 24px' } }}>
                {tabs.length === 0 ? (
                    <div style={{ padding: '60px 24px', textAlign: 'center' }}>
                        <div
                            style={{
                                width: 80, height: 80, borderRadius: 22, margin: '0 auto 20px',
                                background: THEME.primaryGradientLight,
                                display: 'flex', alignItems: 'center', justifyContent: 'center',
                                fontSize: 34, color: THEME.primary,
                            }}
                        >
                            <LayoutOutlined />
                        </div>
                        <Title level={5} style={{ marginBottom: 6 }}>
                            هنوز تبی برای شما تعریف نشده است
                        </Title>
                        <Text type="secondary" style={{ fontSize: 13 }}>
                            در «مدیریت منوها» یک منو از نوع «تب صفحه اصلی (TAB)» بسازید
                            و در «نقش‌ها» به آن دسترسی بدهید
                        </Text>
                    </div>
                ) : (
                    <>
                        <div
                            style={{
                                display: 'flex', alignItems: 'center', gap: 6, marginBottom: 12,
                            }}
                        >
                            <LayoutOutlined style={{ color: THEME.primary }} />
                            <Text type="secondary" style={{ fontSize: 12 }}>
                                {tabs.length} تب
                            </Text>
                        </div>

                        <ChipTabs
                            items={tabDefs}
                            activeKey={activeKey}
                            onChange={setActiveKey}
                        />

                        {activeTabData && renderTabBody(activeTabData.tab, activeTabData.panels)}
                    </>
                )}
            </Card>
        </MainLayout>
    );
}
