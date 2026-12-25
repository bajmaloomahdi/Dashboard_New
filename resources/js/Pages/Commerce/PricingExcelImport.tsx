import { Alert, Button, Descriptions, Modal, Select, Space, Upload } from 'antd';
import { UploadOutlined } from '@ant-design/icons';
import type { AxiosInstance } from 'axios';
import { useEffect, useState } from 'react';
import GridTable from '../../Components/GridTable';
import { readPricingExcel, type ImportIssue } from './pricingExcel';

type Supplier = { PartyID: number | string; SupplierName: string };
type Preview = {
    total: number; valid: number; invalid: number; newProducts: number; updatedProducts: number;
    capacityExceeded: boolean; issues: ImportIssue[]; token: string | null;
};

export default function PricingExcelImport<Detail>({ api, url, revision, onClose, onImported, errorText }: {
    api: AxiosInstance;
    url: string;
    revision: string;
    onClose: () => void;
    onImported: (detail: Detail) => void;
    errorText: (failure: unknown) => string;
}) {
    const [supplier, setSupplier] = useState<Supplier | null | undefined>();
    const [options, setOptions] = useState<Supplier[]>([]);
    const [search, setSearch] = useState('');
    const [loadingSuppliers, setLoadingSuppliers] = useState(false);
    const [file, setFile] = useState<File>();
    const [preview, setPreview] = useState<Preview>();
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');

    useEffect(() => {
        const abort = new AbortController();
        setLoadingSuppliers(true);
        const timer = setTimeout(() => {
            api.get<{ suppliers: Supplier[]; suggestedSupplierId: number | string | null }>(url + '/import-suppliers', {
                params: { search }, signal: abort.signal,
            }).then(({ data }) => {
                if (abort.signal.aborted) return;
                setOptions(data.suppliers);
                if (!search) setSupplier(current => current === undefined
                    ? data.suppliers.find(row => Number(row.PartyID) === Number(data.suggestedSupplierId)) ?? null : current);
            }).catch(failure => {
                if (!abort.signal.aborted) setError(errorText(failure));
            }).finally(() => { if (!abort.signal.aborted) setLoadingSuppliers(false); });
        }, 300);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [api, url, search, errorText]);

    const suppliers = supplier && !options.some(row => Number(row.PartyID) === Number(supplier.PartyID)) ? [supplier, ...options] : options;

    async function check() {
        if (!supplier || !file) return;
        setBusy(true); setError(''); setPreview(undefined);
        try {
            const workbook = await readPricingExcel(file);
            const { data } = await api.post<Preview>(url + '/import-preview', {
                supplierId: Number(supplier.PartyID), revision, rows: workbook.rows,
            });
            const issues = new Map(data.issues.map(issue => [issue.row, issue]));
            workbook.issues.forEach(issue => issues.set(issue.row, issue));
            setPreview({ ...data, issues: [...issues.values()].sort((a, b) => a.row - b.row),
                token: issues.size ? null : data.token });
        } catch (failure) {
            setError(failure instanceof Error && !('isAxiosError' in failure) ? failure.message : errorText(failure));
        } finally { setBusy(false); }
    }

    async function commit() {
        if (!preview?.token || preview.issues.length || preview.capacityExceeded) return;
        setBusy(true); setError('');
        try {
            const { data } = await api.post<Detail>(url + '/import', { token: preview.token });
            onImported(data);
        } catch (failure) {
            setError(errorText(failure));
            setPreview(current => current && { ...current, token: null });
        } finally { setBusy(false); }
    }

    return <Modal open width={760} centered title="ورود قیمت پایه از اکسل" mask={{ closable: false }}
        onCancel={busy ? undefined : onClose} closable={!busy} keyboard={!busy}
        footer={<Space wrap>
            <Button onClick={onClose} disabled={busy}>انصراف</Button>
            <Button type="primary" loading={busy} disabled={!supplier || !file || !!preview?.token}
                onClick={() => void check()}>بررسی فایل</Button>
            <Button type="primary" disabled={!preview?.token || busy} onClick={() => void commit()}>ثبت اقلام در پیش‌نویس</Button>
        </Space>}>
        <Space orientation="vertical" size="middle" style={{ width: '100%' }}>
            <label>تأمین‌کننده <span aria-hidden="true">*</span>
                <Select aria-label="تأمین‌کننده" aria-required allowClear disabled={busy}
                    placeholder="نام تأمین‌کننده را جست‌وجو کنید" loading={loadingSuppliers} style={{ width: '100%' }}
                    value={supplier ? Number(supplier.PartyID) : undefined}
                    options={suppliers.map(item => ({ value: Number(item.PartyID), label: item.SupplierName }))}
                    showSearch={{ onSearch: value => setSearch(value.slice(0, 150)), filterOption: false }}
                    onChange={value => {
                        setSupplier(suppliers.find(row => Number(row.PartyID) === value) ?? null);
                        setPreview(undefined); setError(''); setSearch('');
                    }} />
            </label>
            <Upload accept=".xlsx" maxCount={1} showUploadList={false} disabled={busy} beforeUpload={selected => {
                setFile(selected); setPreview(undefined); setError('');
                return Upload.LIST_IGNORE;
            }}>
                <Button icon={<UploadOutlined />} disabled={busy}>انتخاب فایل XLSX</Button>
            </Upload>
            {file && <div><bdi>{file.name}</bdi></div>}
            <span>قیمت‌ها به ریال و برای واحد «عدد» هستند. هر فایل تا ۱۰۰۰ ردیف.</span>
            {error && <Alert type="error" showIcon message={error} />}
            {preview && <>
                <Descriptions title="پیش‌نمایش ورود" size="small" bordered column={{ xs: 1, sm: 2, md: 3 }} items={[
                    { key: 'total', label: 'کل ردیف‌ها', children: preview.total.toLocaleString('fa-IR') },
                    { key: 'valid', label: 'ردیف معتبر', children: preview.valid.toLocaleString('fa-IR') },
                    { key: 'invalid', label: 'ردیف دارای خطا', children: preview.invalid.toLocaleString('fa-IR') },
                    { key: 'new', label: 'کالای جدید', children: preview.newProducts.toLocaleString('fa-IR') },
                    { key: 'updated', label: 'کالای قابل به‌روزرسانی', children: preview.updatedProducts.toLocaleString('fa-IR') },
                ]} />
                {preview.capacityExceeded && <Alert type="error" showIcon message="تعداد اقلام قیمت سند پس از ورود از سقف ۲۵۰۰ بیشتر می‌شود." />}
                {preview.issues.length > 0 && <GridTable rowKey="row" size="small" pagination={{ pageSize: 10 }} dataSource={preview.issues} columns={[
                    { title: 'ردیف اکسل', dataIndex: 'row', width: 90 },
                    { title: 'کد کالا', dataIndex: 'code', width: 120, render: code => <bdi>{code ?? '—'}</bdi> },
                    { title: 'علت خطا', dataIndex: 'reason' },
                ]} />}
            </>}
        </Space>
    </Modal>;
}
