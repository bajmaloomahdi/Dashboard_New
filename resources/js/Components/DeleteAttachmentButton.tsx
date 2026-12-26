import { useState } from 'react';
import { Button } from 'antd';
import { DeleteOutlined } from '@ant-design/icons';
import { askConfirmation } from './Confirmation';
import { requestForm } from '../Utils/formRequest';

export default function DeleteAttachmentButton({ url, name, onDeleted, onError }: {
    url: string;
    name: string;
    onDeleted: () => void;
    onError: (message: string) => void;
}) {
    const [busy, setBusy] = useState(false);

    const remove = async () => {
        setBusy(true);
        try {
            if (!(await askConfirmation({ title: 'حذف پیوست', content: name, okText: 'حذف', cancelText: 'انصراف' }))) return;
            const result = await requestForm(url, 'DELETE');
            if (result.success) onDeleted();
            else onError(result.message);
        } catch {
            onError('ارتباط با سرور برقرار نشد.');
        } finally {
            setBusy(false);
        }
    };

    return <Button size="small" danger icon={<DeleteOutlined />} loading={busy} onClick={remove}>حذف پیوست</Button>;
}
