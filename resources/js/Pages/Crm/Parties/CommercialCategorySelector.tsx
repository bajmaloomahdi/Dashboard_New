import { Alert, Radio, Space, TreeSelect, Typography } from 'antd';
import { useState } from 'react';
import { toTreeSelectData, type ProductCategoryRow, type CategoryTreeSelectNode } from '../../../Components/Crm/productCategoryTree';
import { toBool } from '../../../Utils/bool';

export type CommercialCategory = ProductCategoryRow & { AgentAllowed?: boolean | number | string };

export function categoryIds(json?: string | null): number[] {
    return (JSON.parse(json || '[]') as { id: number }[]).map(row => Number(row.id));
}

export function sameCategoryIds(left: number[], right: number[]): boolean {
    return left.length === right.length && left.every(id => right.includes(id));
}

export default function CommercialCategorySelector({ value, categories, agentCategories, disabled, onChange }: {
    value: number[];
    categories: CommercialCategory[];
    agentCategories?: number[];
    disabled: boolean;
    onChange: (ids: number[]) => void;
}) {
    const [choosingEmpty, setChoosingEmpty] = useState(false);
    const selected = value.length > 0 || choosingEmpty;
    const unavailable = new Set(categories.filter(row => row.AgentAllowed !== undefined && !toBool(row.AgentAllowed)).map(row => Number(row.ProductCategoryID)));
    const restrictTree = (nodes: CategoryTreeSelectNode[]): CategoryTreeSelectNode[] => nodes.map(node => ({
        ...node, disabled: node.disabled || unavailable.has(node.value),
        title: unavailable.has(node.value) ? `${node.title} (خارج از محدوده نماینده)` : node.title,
        children: node.children ? restrictTree(node.children) : undefined,
    }));
    const blockedSelected = value.some(id => unavailable.has(id) || !categories.some(row => Number(row.ProductCategoryID) === id && toBool(row.IsActive)));

    return <Space orientation="vertical" style={{ width: '100%' }}>
        {agentCategories !== undefined && <Typography.Text type="secondary">
            محدوده نماینده: {agentCategories.length ? agentCategories.map(id => categories.find(row => Number(row.ProductCategoryID) === id)?.DisplayName ?? String(id)).join('، ') : 'همه گروه‌های کالا'}
        </Typography.Text>}
        <Radio.Group aria-label="محدوده گروه‌های کالا" value={selected ? 'selected' : 'all'} disabled={disabled}
            onChange={event => {
                setChoosingEmpty(event.target.value === 'selected' && value.length === 0);
                if (event.target.value === 'all') onChange([]);
            }}>
            <Radio value="all">همه گروه‌های کالا</Radio>
            <Radio value="selected">فقط گروه‌های انتخاب‌شده</Radio>
        </Radio.Group>
        {selected && <TreeSelect multiple allowClear showSearch aria-label="گروه‌های کالایی مجاز" treeNodeFilterProp="title"
            maxTagCount="responsive" style={{ width: '100%' }} placeholder="انتخاب گروه‌ها و زیرگروه‌ها"
            treeData={restrictTree(toTreeSelectData(categories))} value={value} disabled={disabled}
            onChange={(ids: number[]) => { setChoosingEmpty(false); onChange(ids); }} />}
        {blockedSelected && <Alert showIcon type="warning" message="برخی گروه‌های قبلی اکنون غیرفعال یا خارج از محدوده نماینده هستند. تا تغییر صریح تنظیمات، محدودیت قبلی حفظ می‌شود." />}
    </Space>;
}
