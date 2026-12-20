import { useEffect, useState } from 'react';
import { Alert, Button, Modal, Select, Space, Tag, Typography } from 'antd';
import Table from '../../../Components/GridTable';
import { crmApi } from '../../../Components/Crm/crmApi';
import { toBool } from '../../../Utils/bool';
import { commercialRoles } from './commercialRoles';

export type LegacyBrandSelection = { partyBrandId: number; version: string };
type PreviewRow = {
    PartyBrandID: number; BrandName: string | null; ProposedRelationship: keyof typeof commercialRoles | null;
    IsActive: boolean; DirectSalesEnabled: boolean; SalesAreaCount: number; Allowed: boolean;
    ReasonCode: string; Reason: string; CommercialVersion: string | null;
};
type LegacyLink = {
    PartyBrandID: number; BrandName: string; CommercialVersion: string;
    CommercialRelationship: string | null;
};

export function LegacyBrandResolutionModal({ partyId, selection, onClose, onResolved }: {
    partyId: number; selection: LegacyBrandSelection[]; onClose: () => void; onResolved: () => void;
}) {
    const [rows, setRows] = useState<PreviewRow[]>([]);
    const [selected, setSelected] = useState<number[]>([]);
    const [loading, setLoading] = useState(true);
    const [saving, setSaving] = useState(false);
    const [error, setError] = useState('');
    const url = `/crm/parties/${partyId}/commercial-brands/resolve-legacy`;
    useEffect(() => {
        const abort = new AbortController();
        crmApi(url, 'POST', { mode: 'PREVIEW', selection }, abort.signal).then(result => {
            if (abort.signal.aborted) return;
            if (!result.ok || !result.success) { setError(result.message || 'پیش‌نمایش دریافت نشد.'); return; }
            const items: PreviewRow[] = result.items;
            setRows(items);
            setSelected(items.filter(item => toBool(item.Allowed)).map(item => Number(item.PartyBrandID)));
        }).catch(() => { if (!abort.signal.aborted) setError('ارتباط با سرور برقرار نشد.'); })
            .finally(() => { if (!abort.signal.aborted) setLoading(false); });
        return () => abort.abort();
    }, [url, selection]);

    async function apply() {
        const chosen = rows.filter(row => toBool(row.Allowed) && selected.includes(Number(row.PartyBrandID)));
        if (!chosen.length || saving || !chosen[0].ProposedRelationship) return;
        setSaving(true); setError('');
        try {
            const result = await crmApi(url, 'POST', {
                mode: 'APPLY', expectedRole: chosen[0].ProposedRelationship,
                selection: chosen.map(row => ({ partyBrandId: Number(row.PartyBrandID), version: row.CommercialVersion })),
            });
            if (!result.ok || !result.success) { setError(result.message || 'تعیین تکلیف انجام نشد.'); return; }
            onResolved();
            onClose();
        } catch { setError('ارتباط با سرور برقرار نشد. برای مشاهده وضعیت به‌روز، فهرست را تازه‌سازی کنید.'); }
        finally { setSaving(false); }
    }

    return <Modal open centered width={950} title="پیش‌نمایش تعیین تکلیف ارتباط برند" maskClosable={false} keyboard={!saving}
        okText="تأیید و تعیین تکلیف انتخاب‌شده‌ها" cancelText="انصراف" onCancel={() => !saving && onClose()}
        confirmLoading={saving} okButtonProps={{ disabled: loading || selected.length === 0 || !!error }} onOk={() => void apply()}>
        <Space direction="vertical" style={{ width: '100%' }}>
            <Alert type="info" showIcon message="فقط نوع رابطه ارتباط‌های انتخاب‌شده تعیین می‌شود. وضعیت فعالیت، محدوده فروش، فروش مستقیم و سوابق تحلیلی حفظ می‌شوند." />
            {error && <Alert type="error" showIcon message={error} />}
            <Table rowKey={row => Number(row.PartyBrandID)} size="small" pagination={false} dataSource={rows} loading={loading} scroll={{ x: 'max-content' }}
                rowSelection={{ selectedRowKeys: selected, getCheckboxProps: row => ({ disabled: saving || !toBool(row.Allowed) }),
                    onChange: keys => setSelected(keys.map(Number)) }}
                columns={[
                    { title: 'برند', dataIndex: 'BrandName', render: (name, row) => name ?? row.PartyBrandID },
                    { title: 'رابطه پیشنهادی', render: (_, row) => row.ProposedRelationship ? commercialRoles[row.ProposedRelationship] : '—' },
                    { title: 'وضعیت فعلی', render: (_, row) => toBool(row.IsActive) ? 'فعال' : 'غیرفعال' },
                    { title: 'فروش مستقیم', render: (_, row) => toBool(row.DirectSalesEnabled) ? 'فعال' : 'غیرفعال' },
                    { title: 'تعداد محدوده‌ها', dataIndex: 'SalesAreaCount' },
                    { title: 'نتیجه', render: (_, row) => <Tag color={toBool(row.Allowed) ? 'green' : 'red'}>{row.Reason}</Tag> },
                ]} />
            <Typography.Text>{new Intl.NumberFormat('fa-IR').format(selected.length)} ارتباط برای ثبت انتخاب شده است.</Typography.Text>
        </Space>
    </Modal>;
}

export default function LegacyBrandResolutionActions({ partyId, links, canManage, onResolved }: {
    partyId: number; links: LegacyLink[]; canManage: boolean; onResolved: () => void;
}) {
    const legacy = links.filter(link => link.CommercialRelationship == null);
    const [selected, setSelected] = useState<number[]>([]);
    const [preview, setPreview] = useState<LegacyBrandSelection[]>();
    const current = legacy.filter(link => selected.includes(Number(link.PartyBrandID)));
    if (!legacy.length) return null;
    return <Space direction="vertical" size={8} style={{ width: '100%' }}>
        <Alert type="warning" showIcon message={`${new Intl.NumberFormat('fa-IR').format(legacy.length)} ارتباط برند تعیین تکلیف نشده`} />
        {canManage && <Space wrap>
            <Select mode="multiple" aria-label="ارتباط‌های تعیین تکلیف نشده" placeholder="انتخاب ارتباط‌ها" value={current.map(link => Number(link.PartyBrandID))}
                style={{ minWidth: 250 }} options={legacy.map(link => ({ value: Number(link.PartyBrandID), label: link.BrandName }))}
                showSearch optionFilterProp="label" onChange={setSelected} />
            <Button onClick={() => setSelected(legacy.map(link => Number(link.PartyBrandID)))}>انتخاب همه ارتباط‌های تعیین تکلیف نشده</Button>
            <Button type="primary" disabled={!current.length} onClick={() => setPreview(current.map(link => ({ partyBrandId: Number(link.PartyBrandID), version: link.CommercialVersion })))}>تعیین تکلیف گروهی</Button>
        </Space>}
        {preview && <LegacyBrandResolutionModal partyId={partyId} selection={preview} onClose={() => setPreview(undefined)} onResolved={() => { setSelected([]); onResolved(); }} />}
    </Space>;
}
