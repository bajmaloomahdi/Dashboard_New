import { Alert, Button, Card, Input, InputNumber, Modal, Select, Space, Tag } from 'antd';
import Table from '../../Components/GridTable';
import axios from 'axios';
import { useState } from 'react';
import { toBool } from '../../Utils/bool';
import { gregorianToJalaliDateTimeDisplay } from '../../Utils/jalali';
import { normalizeForSearch } from '../../Utils/persianSearch';

type TypeOption = { PackagingTypeID: number; Name: string; IsBase: boolean | number; IsActive: boolean | number };
export type PackagingTemplate = {
    TemplateID: number;
    Name: string;
    IsActive: boolean | number;
    FirstUsedAt: string | null;
    CreatedByName?: string | null;
    CreatedAt?: string | null;
    UpdatedByName?: string | null;
    UpdatedAt?: string | null;
    VersionToken: string;
    Levels: { PackagingTypeID: number; Name: string; Factor: number }[];
};
type Level = { packagingTypeId?: number; factor: number | null };
type Draft = { id?: number; name: string; isActive: boolean; levels: Level[]; renameVersion?: string };

function auditDetails(user?: string | null, timestamp?: string | null) {
    const date = timestamp ? gregorianToJalaliDateTimeDisplay(timestamp) : '';
    if (!user && !date) return 'ثبت نشده';

    return <Space direction="vertical" size={0}>
        <span>{user || 'نام کاربر در دسترس نیست'}</span>
        {date && <bdi dir="ltr">{date}</bdi>}
    </Space>;
}

function editDetails(item: PackagingTemplate) {
    if (item.CreatedAt && item.UpdatedAt === item.CreatedAt && item.UpdatedByName === item.CreatedByName) {
        return 'ویرایشی ثبت نشده';
    }

    return auditDetails(item.UpdatedByName, item.UpdatedAt);
}

function formatPackagingChain(levels: PackagingTemplate['Levels'], number: Intl.NumberFormat, typeNames: ReadonlyMap<number, string>): string {
    let quantity = 1;
    return [...levels].reverse().map((level) => {
        const name = typeNames.get(Number(level.PackagingTypeID)) ?? level.Name;
        const term = `${number.format(quantity)} ${name}`;
        quantity *= level.Factor;
        return term;
    }).join(' = ');
}

export default function PackagingTemplates({ initialItems, types }: { initialItems: PackagingTemplate[]; types: TypeOption[] }) {
    const [items, setItems] = useState(initialItems);
    const [search, setSearch] = useState('');
    const [status, setStatus] = useState('all');
    const [draft, setDraft] = useState<Draft | null>(null);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const editingItem = draft?.id ? items.find((item) => item.TemplateID === draft.id) : undefined;
    const number = new Intl.NumberFormat('fa-IR');
    const typeNames = new Map(types.map(type => [Number(type.PackagingTypeID), type.Name]));
    const visible = items.filter((item) => normalizeForSearch(item.Name).includes(normalizeForSearch(search))
        && (status === 'all' || toBool(item.IsActive) === (status === 'active')));

    function open(item?: PackagingTemplate, copy = false) {
        setError('');
        setDraft({
            id: copy ? undefined : item?.TemplateID, name: copy ? '' : item?.Name ?? '',
            isActive: copy || !item || toBool(item.IsActive),
            levels: item ? item.Levels.slice(1).reverse().map((level) => ({
                packagingTypeId: Number(level.PackagingTypeID), factor: Number(level.Factor),
            })) : [{ factor: 1 }],
        });
    }

    function openRename(item: PackagingTemplate) {
        setError('');
        setDraft({ id: item.TemplateID, name: item.Name, isActive: toBool(item.IsActive), levels: [], renameVersion: item.VersionToken });
    }

    async function submit(values: object, id?: number, partial = false) {
        setBusy(true);
        setError('');
        try {
            const { data } = await axios.request({
                url: '/commerce/packaging/templates' + (id ? `/${id}` : ''),
                method: partial ? 'PATCH' : id ? 'PUT' : 'POST',
                data: values, headers: { Accept: 'application/json' },
            });
            setItems(data.templates);
            setDraft(null);
        } catch (failure) {
            const errors = axios.isAxiosError(failure) ? failure.response?.data?.errors as Record<string, string[]> | undefined : undefined;
            setError(errors?.template?.[0] ?? 'ذخیره انجام نشد. نام و سطح‌های بسته‌بندی را بررسی کنید.');
        } finally {
            setBusy(false);
        }
    }

    const total = draft?.levels.reduce((product, level) => product * (level.factor ?? 0), 1) ?? 0;
    const renaming = draft?.renameVersion !== undefined;
    const valid = !!draft?.name.trim() && (renaming || (draft.levels.every((level) => level.packagingTypeId && level.factor && level.factor >= 1 && level.factor <= 1000000)
        && new Set(draft.levels.map((level) => level.packagingTypeId)).size === draft.levels.length && total <= 1000000000000));
    const updateLevel = (index: number, patch: Partial<Level>) => setDraft((current) => current && ({
        ...current, levels: current.levels.map((level, position) => position === index ? { ...level, ...patch } : level),
    }));

    return <Card title="الگوهای بسته‌بندی" style={{ marginTop: 16 }}
        extra={<Button type="primary" disabled={busy} onClick={() => open()}>افزودن الگو</Button>}>
        {!draft && error && <Alert showIcon type="error" message={error} />}
        <Space wrap style={{ marginBottom: 12 }}>
            <Input aria-label="جست‌وجوی الگو" placeholder="جست‌وجوی نام الگو" allowClear value={search} onChange={(e) => setSearch(e.target.value)} />
            <Select aria-label="وضعیت الگو" style={{ minWidth: 140 }} value={status} onChange={setStatus}
                options={[{ value: 'all', label: 'همه وضعیت‌ها' }, { value: 'active', label: 'فعال' }, { value: 'inactive', label: 'غیرفعال' }]} />
        </Space>
        <Table<PackagingTemplate> rowKey="TemplateID" dataSource={visible} scroll={{ x: 960 }} locale={{ emptyText: 'الگویی پیدا نشد' }} columns={[
            { title: 'نام', dataIndex: 'Name' },
            { title: 'زنجیره', render: (_, item) => <bdi dir="rtl">{formatPackagingChain(item.Levels, number, typeNames)}</bdi> },
            { title: 'تعداد واحد پایه', render: (_, item) => number.format(item.Levels.reduce((product, level) => product * level.Factor, 1)) },
            { title: 'وضعیت', render: (_, item) => <Space wrap>
                <Tag color={toBool(item.IsActive) ? 'green' : undefined}>{toBool(item.IsActive) ? 'فعال' : 'غیرفعال'}</Tag>
                {item.FirstUsedAt && <Tag>ساختار قفل‌شده</Tag>}
            </Space> },
            { title: 'ایجاد', key: 'created', render: (_, item) => auditDetails(item.CreatedByName, item.CreatedAt) },
            { title: 'آخرین ویرایش', key: 'updated', render: (_, item) => editDetails(item) },
            { title: 'عملیات', render: (_, item) => <Space wrap>
                {!item.FirstUsedAt && <Button disabled={busy} onClick={() => open(item)}>ویرایش</Button>}
                <Button disabled={busy} onClick={() => openRename(item)}>ویرایش نام</Button>
                <Button disabled={busy} onClick={() => open(item, true)}>کپی</Button>
                <Button disabled={busy} onClick={() => void submit({ isActive: !toBool(item.IsActive) }, item.TemplateID, true)}>
                    {toBool(item.IsActive) ? 'غیرفعال کردن' : 'فعال کردن'}
                </Button>
            </Space> },
        ]} />
        <Modal title={renaming ? 'ویرایش نام الگوی بسته‌بندی' : draft?.id ? 'ویرایش الگو' : 'الگوی بسته‌بندی جدید'} open={!!draft}
            okText="ذخیره" cancelText="انصراف" confirmLoading={busy} okButtonProps={{ disabled: !valid }}
            onCancel={() => { if (!busy) setDraft(null); }}
            onOk={() => {
                if (valid && draft && !busy) {
                    if (renaming) {
                        void submit({ renameOnly: true, name: draft.name, version: draft.renameVersion }, draft.id, true);
                    } else {
                        void submit({ name: draft.name, isActive: draft.isActive, levels: [...draft.levels].reverse() }, draft.id);
                    }
                }
            }}>
            {draft && <Space direction="vertical" style={{ width: '100%' }}>
                {error && <Alert showIcon type="error" message={error} />}
                <Input aria-label="نام الگو" placeholder="نام الگو" maxLength={120} value={draft.name} disabled={busy}
                    onChange={(e) => setDraft({ ...draft, name: e.target.value })} />
                {!renaming && <>
                <span>از بزرگ‌ترین بسته شروع کنید. ضریب هر ردیف، تعداد واحدهای ردیف بعدی در یک بسته از همان ردیف است.</span>
                {draft.levels.map((level, index) => <Space key={index} wrap>
                    <Select aria-label={`نوع سطح ${index + 1}`} placeholder="نوع بسته‌بندی" style={{ width: 160 }}
                        value={level.packagingTypeId} disabled={busy} onChange={(id) => updateLevel(index, { packagingTypeId: id })}
                        options={types.filter((type) => !toBool(type.IsBase) && (toBool(type.IsActive) || Number(type.PackagingTypeID) === level.packagingTypeId))
                            .map((type) => ({ value: Number(type.PackagingTypeID), label: type.Name, disabled: !toBool(type.IsActive) }))} />
                    <InputNumber aria-label={`ضریب سطح ${index + 1}`} min={1} max={1000000} precision={0}
                        value={level.factor} disabled={busy} onChange={(factor) => updateLevel(index, { factor })} />
                    <span>
                        {index === draft.levels.length - 1 ? 'عدد' :
                            types.find((type) => Number(type.PackagingTypeID) === draft.levels[index + 1]?.packagingTypeId)?.Name ?? 'واحد سطح بعد'}
                        {' در هر '}
                        {types.find((type) => Number(type.PackagingTypeID) === level.packagingTypeId)?.Name ?? 'بسته'}
                    </span>
                    <Button disabled={busy || draft.levels.length === 1} onClick={() => setDraft({ ...draft, levels: draft.levels.filter((_, i) => i !== index) })}>حذف سطح</Button>
                </Space>)}
                <Button disabled={busy || draft.levels.length >= 7} onClick={() => setDraft({ ...draft, levels: [...draft.levels, { factor: 1 }] })}>افزودن سطح</Button>
                <Tag color="blue">واحد پایه: عدد</Tag>
                <span>تعداد واحد پایه در بزرگ‌ترین بسته: {number.format(total)}</span>
                </>}
                {editingItem && <Space direction="vertical" size="middle">
                    <Space align="start">
                        <strong>ایجاد</strong>
                        {auditDetails(editingItem.CreatedByName, editingItem.CreatedAt)}
                    </Space>
                    <Space align="start">
                        <strong>آخرین ویرایش</strong>
                        {editDetails(editingItem)}
                    </Space>
                </Space>}
            </Space>}
        </Modal>
    </Card>;
}
