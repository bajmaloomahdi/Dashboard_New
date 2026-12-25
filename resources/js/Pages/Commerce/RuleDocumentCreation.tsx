import { CalendarOutlined, CloseOutlined } from '@ant-design/icons';
import { Button, Card, Col, Descriptions, Row, Space, TimePicker } from 'antd';
import type { TableProps } from 'antd';
import dayjs from 'dayjs';
import { useMemo, useState } from 'react';
import DatePicker, { type DateObject } from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import persianFa from 'react-date-object/locales/persian_fa';
import 'react-multi-date-picker/styles/backgrounds/bg-dark.css';
import { FilterHeader, TextFilterInput } from '../../Components/Crm/tableFilters';
import { useGridTheme } from '../../Components/GridTheme';
import { dateToGregorianISO, gregorianToJalaliDisplay, parseServerDateTime } from '../../Utils/jalali';

export type RuleProvince = { ProvinceID: number; DisplayName: string };
export type DocumentAudit = {
    CreatedAt?: string | null;
    CreatedByFullName?: string | null;
    ApprovedAt?: string | null;
    ApprovedByFullName?: string | null;
};
type AuditFilters = Record<
    'createdFrom' | 'createdThrough' | 'createdTime' | 'createdBySearch'
    | 'approvedFrom' | 'approvedThrough' | 'approvedTime' | 'approvedBySearch',
    string | null
>;
export const emptyAuditFilters: AuditFilters = {
    createdFrom: null, createdThrough: null, createdTime: null, createdBySearch: null,
    approvedFrom: null, approvedThrough: null, approvedTime: null, approvedBySearch: null,
};

const dateLabel = (value?: string | null) => gregorianToJalaliDisplay(value?.slice(0, 10) ?? null);
const timeLabel = (value?: string | null) => value?.match(/^[0-9-]+[ T](\d{2}:\d{2}:\d{2})/)?.[1] ?? '';
export const provinceLabels = (provinces: RuleProvince[]) => provinces.map(({ ProvinceID, DisplayName }) => ({ value: ProvinceID, label: DisplayName }));

function CreationDateFilter({ label, from, through, onChange }: {
    label: string;
    from: string | null;
    through: string | null;
    onChange: (from: string | null, through: string | null) => void;
}) {
    const { dark } = useGridTheme();
    const committed = useMemo(() => from && through ? [parseServerDateTime(from), parseServerDateTime(through)] : [], [from, through]);
    const [pending, setPending] = useState<DateObject[] | null>(null);
    const clear = () => {
        setPending(null);
        onChange(null, null);
    };

    return <FilterHeader label={label}>
        <Space.Compact style={{ width: '100%' }}>
            <DatePicker range value={pending ?? committed} editable={false} portal
                calendar={persian} locale={persianFa} format="YYYY/MM/DD" calendarPosition="bottom-right"
                className={dark ? 'bg-dark' : undefined}
                onClose={() => setPending(null)}
                onChange={(dates) => {
                    if (!dates?.length) {
                        clear();
                        return;
                    }
                    setPending(dates);
                    if (dates.length === 2) {
                        onChange(dateToGregorianISO(dates[0].toDate()), dateToGregorianISO(dates[1].toDate()));
                    }
                }}
                containerStyle={{ flex: 1, minWidth: 0 }}
                render={(_, openCalendar) => <Button size="small" block icon={<CalendarOutlined />} onClick={openCalendar}
                    aria-label={'انتخاب بازه ' + label}>
                    {from && through ? <bdi>{dateLabel(from)} – {dateLabel(through)}</bdi> : 'انتخاب بازه'}
                </Button>}
            />
            {from && through && <Button size="small" icon={<CloseOutlined />} aria-label={'پاک کردن بازه ' + label} onClick={clear} />}
        </Space.Compact>
    </FilterHeader>;
}

function AuditTimeFilter({ label, value, onChange }: { label: string; value: string | null; onChange: (value: string | null) => void }) {
    return <FilterHeader label={label}>
        <TimePicker size="small" placeholder={label} format="HH:mm:ss" allowClear
            value={value ? dayjs(`2000-01-01T${value}`) : null}
            onChange={time => onChange(time?.format('HH:mm:ss') ?? null)} />
    </FilterHeader>;
}

export function DocumentAuditHeader({ document }: { document: DocumentAudit }) {
    return <Row gutter={[12, 12]} style={{ marginBottom: 16 }}>
        {[
            { title: 'اطلاعات ایجاد', dateTime: document.CreatedAt, name: document.CreatedByFullName, role: 'ایجادکننده' },
            { title: 'اطلاعات تأیید', dateTime: document.ApprovedAt, name: document.ApprovedByFullName, role: 'تأییدکننده' },
        ].map(({ title, dateTime, name, role }) => <Col key={title} xs={24} sm={12}>
            <Card title={title} size="small">
                <Descriptions size="small" column={1} items={[
                    { key: 'date', label: 'تاریخ', children: <bdi>{dateLabel(dateTime)}</bdi> },
                    { key: 'time', label: 'ساعت', children: <bdi>{timeLabel(dateTime)}</bdi> },
                    { key: 'name', label: role, children: name },
                ]} />
            </Card>
        </Col>)}
    </Row>;
}

export function documentAuditColumns<T extends DocumentAudit>(
    value: AuditFilters, onChange: (filters: Partial<AuditFilters>) => void,
): NonNullable<TableProps<T>['columns']> {
    return [
        { key: 'created', width: 225, sorter: true,
            title: <CreationDateFilter label="تاریخ ایجاد" from={value.createdFrom} through={value.createdThrough}
                onChange={(createdFrom, createdThrough) => onChange({ createdFrom, createdThrough })} />,
            render: (_, row) => <bdi>{dateLabel(row.CreatedAt)}</bdi> },
        { key: 'createdTime', width: 135, sorter: true,
            title: <AuditTimeFilter label="ساعت ایجاد" value={value.createdTime} onChange={createdTime => onChange({ createdTime })} />,
            render: (_, row) => <bdi>{timeLabel(row.CreatedAt)}</bdi> },
        { key: 'createdBy', width: 165, sorter: true,
            title: <FilterHeader label="ایجادکننده"><TextFilterInput placeholder="نام ایجادکننده" value={value.createdBySearch ?? ''}
                onChange={name => onChange({ createdBySearch: name.slice(0, 200) || null })} /></FilterHeader>,
            render: (_, row) => row.CreatedByFullName },
        { key: 'approved', width: 225, sorter: true,
            title: <CreationDateFilter label="تاریخ تأیید" from={value.approvedFrom} through={value.approvedThrough}
                onChange={(approvedFrom, approvedThrough) => onChange({ approvedFrom, approvedThrough })} />,
            render: (_, row) => <bdi>{dateLabel(row.ApprovedAt)}</bdi> },
        { key: 'approvedTime', width: 135, sorter: true,
            title: <AuditTimeFilter label="ساعت تأیید" value={value.approvedTime} onChange={approvedTime => onChange({ approvedTime })} />,
            render: (_, row) => <bdi>{timeLabel(row.ApprovedAt)}</bdi> },
        { key: 'approvedBy', width: 165, sorter: true,
            title: <FilterHeader label="تأییدکننده"><TextFilterInput placeholder="نام تأییدکننده" value={value.approvedBySearch ?? ''}
                onChange={name => onChange({ approvedBySearch: name.slice(0, 200) || null })} /></FilterHeader>,
            render: (_, row) => row.ApprovedByFullName },
    ];
}
