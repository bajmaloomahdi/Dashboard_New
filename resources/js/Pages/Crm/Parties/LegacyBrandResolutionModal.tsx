import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import { useEffect, useState } from 'react';
import { Alert, Button, Modal, Select, Space, Tag, Typography } from 'antd';
import Table from '../../../Components/GridTable';
import { crmApi } from '../../../Components/Crm/crmApi';
import { toBool } from '../../../Utils/bool';
import { commercialRoles, commercialRelationshipOptions, type CommercialRole } from './commercialRoles';

export type LegacyBrandSelection = { partyBrandId: number; version: string; relationship?: CommercialRole };
type PreviewRow = {
    PartyBrandID: number; BrandName: string | null; PrimaryRole: CommercialRole | null;
    ProposedRelationship: CommercialRole | null; ExistingSupplierName: string | null;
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
    const [excluded, setExcluded] = useState<number[]>([]);
    const [requested, setRequested] = useState(selection);
    const [loading, setLoading] = useState(true);
    const [saving, setSaving] = useState(false);
    const [error, setError] = useState('');
    const url = `/crm/parties/${partyId}/commercial-brands/resolve-legacy`;
    useEffect(() => {
        const abort = new AbortController();
        setLoading(true);
        setError('');
        crmApi(url, 'POST', { mode: 'PREVIEW', selection: requested }, abort.signal).then(result => {
            if (abort.signal.aborted) return;
            if (!result.ok || !result.success) { setError(result.message || 'پیش‌نمایش دریافت نشد.'); return; }
            const items: PreviewRow[] = result.items;
            setRows(items);
        }).catch(() => { if (!abort.signal.aborted) setError('ارتباط با سرور برقرار نشد.'); })
            .finally(() => { if (!abort.signal.aborted) setLoading(false); });
        return () => abort.abort();
    }, [url, requested]);

    const selected = rows.filter(row => toBool(row.Allowed) && !excluded.includes(Number(row.PartyBrandID))).map(row => Number(row.PartyBrandID));

    function chooseRelationship(row: PreviewRow, relationship: CommercialRole) {
        setLoading(true);
        setRequested(current => current.map(item => item.partyBrandId === Number(row.PartyBrandID) ? { ...item, relationship } : item));
    }

    async function apply() {
        const chosen = rows.filter(row => toBool(row.Allowed) && selected.includes(Number(row.PartyBrandID)));
        if (!chosen.length || saving || loading || !chosen[0].PrimaryRole) return;
        setSaving(true); setError('');
        try {
            const result = await crmApi(url, 'POST', {
                mode: 'APPLY', expectedRole: chosen[0].PrimaryRole,
                selection: chosen.map(row => ({ partyBrandId: Number(row.PartyBrandID), version: row.CommercialVersion, relationship: row.ProposedRelationship })),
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
                rowSelection={{ selectedRowKeys: selected, getCheckboxProps: row => ({ disabled: saving || loading || !toBool(row.Allowed) }),
                    onChange: keys => setExcluded(current => [...current.filter(id => !rows.some(row => Number(row.PartyBrandID) === id && toBool(row.Allowed))),
                        ...rows.filter(row => toBool(row.Allowed) && !keys.map(Number).includes(Number(row.PartyBrandID))).map(row => Number(row.PartyBrandID))]) }}
                columns={[
                    { title: 'برند', dataIndex: 'BrandName', render: (name, row) => name ?? row.PartyBrandID },
                    { title: 'نوع رابطه', render: (_, row) => <Select aria-label={`نوع ارتباط ${row.BrandName ?? row.PartyBrandID}`}
                        style={{ minWidth: 140 }} value={row.ProposedRelationship ?? undefined} disabled={loading || saving || !commercialRelationshipOptions(row.PrimaryRole).length}
                        options={commercialRelationshipOptions(row.PrimaryRole).map(value => ({ value, label: commercialRoles[value] }))}
                        onChange={value => chooseRelationship(row, value)} /> },
                    { title: 'تأمین‌کننده فعلی دیگر', dataIndex: 'ExistingSupplierName', render: name => name || '—' },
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
        {canManage && <PartyTabActions>
            <Button type="primary" disabled={!current.length} onClick={() => setPreview(current.map(link => ({ partyBrandId: Number(link.PartyBrandID), version: link.CommercialVersion })))}>تعیین تکلیف گروهی</Button>
            <Button onClick={() => setSelected(legacy.map(link => Number(link.PartyBrandID)))}>انتخاب همه ارتباط‌های تعیین تکلیف نشده</Button>
            <Select mode="multiple" aria-label="ارتباط‌های تعیین تکلیف نشده" placeholder="انتخاب ارتباط‌ها" value={current.map(link => Number(link.PartyBrandID))}
                style={{ minWidth: 250 }} options={legacy.map(link => ({ value: Number(link.PartyBrandID), label: link.BrandName }))}
                showSearch optionFilterProp="label" onChange={setSelected} />
        </PartyTabActions>}
        {preview && <LegacyBrandResolutionModal partyId={partyId} selection={preview} onClose={() => setPreview(undefined)} onResolved={() => { setSelected([]); onResolved(); }} />}
    </Space>;
}
