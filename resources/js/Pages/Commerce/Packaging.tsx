import { InboxOutlined, PlusOutlined } from '@ant-design/icons';
import { Head } from '@inertiajs/react';
import { Alert, Button, Card, Form, Input, Modal, Select, Space, Switch, Tag, message } from 'antd';
import Table from '../../Components/GridTable';
import axios from 'axios';
import { useState } from 'react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import { normalizeForSearch } from '../../Utils/persianSearch';
import { toBool } from '../../Utils/bool';
import PackagingTemplates, { type PackagingTemplate } from './PackagingTemplates';

interface PackagingType {
    PackagingTypeID: number;
    Name: string;
    Description: string | null;
    IsActive: boolean | number;
    IsBase: boolean | number;
}

interface PackagingFields {
    name: string;
    description?: string;
    isActive: boolean;
}

export default function Packaging({ packagingTypes, templates }: { packagingTypes: PackagingType[]; templates: PackagingTemplate[] }) {
    const [items, setItems] = useState(packagingTypes);
    const [search, setSearch] = useState('');
    const [status, setStatus] = useState<'all' | 'active' | 'inactive'>('all');
    const [editing, setEditing] = useState<PackagingType | null | undefined>();
    const [saving, setSaving] = useState(false);
    const [error, setError] = useState('');
    const [form] = Form.useForm<PackagingFields>();
    const [feedback, holder] = message.useMessage();
    const isBase = editing ? toBool(editing.IsBase) : false;
    const filtered = items.filter((item) => normalizeForSearch(item.Name).includes(normalizeForSearch(search))
        && (status === 'all' || toBool(item.IsActive) === (status === 'active')));

    const open = (item: PackagingType | null) => {
        setEditing(item);
        setError('');
        form.setFieldsValue({ name: item?.Name ?? '', description: item?.Description ?? '', isActive: item ? toBool(item.IsActive) : true });
    };

    const save = async (values: PackagingFields) => {
        setSaving(true);
        setError('');
        try {
            const { data } = await axios.request({
                url: editing ? `/commerce/packaging/${editing.PackagingTypeID}` : '/commerce/packaging',
                method: editing ? 'PUT' : 'POST', data: values, headers: { Accept: 'application/json' },
            });
            setItems(data.packagingTypes);
            setEditing(undefined);
            feedback.success(data.message);
        } catch (failure) {
            setError(axios.isAxiosError(failure)
                ? failure.response?.data?.errors?.name?.[0] ?? failure.response?.data?.message ?? 'ذخیره انجام نشد.'
                : 'ذخیره انجام نشد.');
        } finally {
            setSaving(false);
        }
    };

    return (
        <MainLayout>
            {holder}
            <Head title="تعریف بسته‌بندی" />
            <PageHeader icon={<InboxOutlined />} title="تعریف بسته‌بندی"
                actions={<Button type="primary" icon={<PlusOutlined />} onClick={() => open(null)}>افزودن نوع بسته‌بندی</Button>} />
            <Card>
                <Space wrap style={{ marginBottom: 16 }}>
                    <Input aria-label="جست‌وجوی نام" placeholder="جست‌وجوی نام بسته‌بندی" allowClear value={search}
                        onChange={(event) => setSearch(event.target.value)} />
                    <Select aria-label="فیلتر وضعیت" value={status} onChange={setStatus} style={{ minWidth: 130 }}
                        options={[{ value: 'all', label: 'همه وضعیت‌ها' }, { value: 'active', label: 'فعال' }, { value: 'inactive', label: 'غیرفعال' }]} />
                </Space>
                <Table<PackagingType> rowKey="PackagingTypeID" dataSource={filtered} scroll={{ x: 600 }}
                    locale={{ emptyText: 'موردی پیدا نشد' }}
                    columns={[
                        { title: 'نام', key: 'name', render: (_, item) => <Space wrap>{item.Name}{toBool(item.IsBase) && <Tag color="blue">واحد پایه</Tag>}</Space> },
                        { title: 'توضیحات', dataIndex: 'Description', render: (value) => value || '—' },
                        { title: 'وضعیت', key: 'status', render: (_, item) => toBool(item.IsActive) ? <Tag color="green">فعال</Tag> : <Tag>غیرفعال</Tag> },
                        { title: 'عملیات', key: 'actions', render: (_, item) => <Button onClick={() => open(item)}>ویرایش</Button> },
                    ]} />
            </Card>
            <PackagingTemplates initialItems={templates} types={items} />
            <Modal forceRender open={editing !== undefined} title={editing ? 'ویرایش نوع بسته‌بندی' : 'نوع بسته‌بندی جدید'}
                onCancel={() => { if (!saving) setEditing(undefined); }} onOk={() => form.submit()}
                confirmLoading={saving} okText="ذخیره" cancelText="انصراف">
                {error && <Alert type="error" showIcon message={error} />}
                <Form form={form} layout="vertical" onFinish={save} disabled={saving}>
                    <Form.Item name="name" label="نام" rules={[{ required: true, whitespace: true, message: 'نام بسته‌بندی را وارد کنید.' }]}>
                        <Input maxLength={120} disabled={isBase} />
                    </Form.Item>
                    <Form.Item name="description" label="توضیحات"><Input.TextArea rows={3} maxLength={500} /></Form.Item>
                    <Form.Item name="isActive" label="فعال" valuePropName="checked"><Switch disabled={isBase} /></Form.Item>
                </Form>
            </Modal>
        </MainLayout>
    );
}
