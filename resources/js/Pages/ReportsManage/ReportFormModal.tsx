import { ChartChoices, type ChartLayout } from '../SalesReport/Chart';
import axios from 'axios';
import { useEffect, useState } from 'react';
import { Alert, Modal, Form, Input, Row, Col, Button, Typography, Select, InputNumber, Switch, Divider, message } from 'antd';
import {
    BarChartOutlined,
    SaveOutlined,
    CloseOutlined,
    DatabaseOutlined,
    ClockCircleOutlined,
    FileExcelOutlined,
} from '@ant-design/icons';
import { usePage, useForm } from '@inertiajs/react';

const { Text } = Typography;

type PivotParameter = { field: string; title: string; operator: string; required: boolean; default?: string[]; master?: number };
type DefaultLayout = { rows: string[]; columns: string[]; values: string[]; filters: string[]; criteria: Record<string, string[]>; aggregation: 'SUM' };
const emptyDefault: DefaultLayout = { rows: [], columns: [], values: [], filters: [], criteria: {}, aggregation: 'SUM' };
interface Report {
    ReportID: number;
    MenuID: number;
    ReportCode: string;
    ReportTitle: string;
    ProcedureName: string;
    ReportType?: string;
    ViewSchema?: string;
    ViewName?: string;
    PivotConfig?: string;
    CommandTimeout: number;
    AllowExcel: boolean | number;
    AllowPdf: boolean | number;
    AllowPrint: boolean | number;
    CacheDuration: number;
    Description: string | null;
}

interface MenuOption {
    MenuID: number;
    MenuTitle: string;
    MenuKind: string;
    Level: number;
}

interface ReportFormModalProps {
    open: boolean;
    onClose: () => void;
    editingReport: Report | null;
    availableMenus: MenuOption[];
}

const toBool = (value: any): boolean => Number(value) === 1;

export default function ReportFormModal({ open, onClose, editingReport, availableMenus }: ReportFormModalProps) {
    const [form] = Form.useForm();
    const [feedback, feedbackHolder] = message.useMessage();
    const [saveError, setSaveError] = useState('');
    const masterOptions = (usePage().props.pivotMasters ?? []) as {MasterParameterID:number; ParameterCaption:string}[];
    const isEdit = !!editingReport;

    const [chartMeasures, setChartMeasures] = useState<string[]>([]);
    const { data, setData, post, put, processing, errors, reset, clearErrors, transform } = useForm({
        MenuID: null as number | null,
        ReportCode: '',
        ReportTitle: '',
        ProcedureName: '',
        ReportType: 'NORMAL', ViewSchema: 'dbo', ViewName: '', PivotConfig: { fields: [] as {name:string; label:string}[], parameters: [] as PivotParameter[], defaultLayout: undefined as DefaultLayout | undefined, chartDefault: undefined as ChartLayout | undefined },
        CommandTimeout: 120,
        AllowExcel: true,
        AllowPdf: false,
        AllowPrint: false,
        CacheDuration: 0,
        Description: '',
    });

    const menuOptions = availableMenus.filter(
        (m) => m.MenuKind === 'REPORT' || m.MenuKind === 'PAGE' || m.MenuKind === 'FOLDER'
    );

    useEffect(() => {
        if (open) {
            if (editingReport) {
                const formData = {
                    MenuID: editingReport.MenuID,
                    ReportCode: editingReport.ReportCode || '',
                    ReportTitle: editingReport.ReportTitle || '',
                    ProcedureName: editingReport.ProcedureName || '',
                    ReportType: editingReport.ReportType ?? 'NORMAL', ViewSchema: editingReport.ViewSchema ?? 'dbo', ViewName: editingReport.ViewName ?? '', PivotConfig: editingReport.PivotConfig ? ((config) => editingReport.ReportType === 'CHART' ? {...config, chartDefault: config.defaultLayout, defaultLayout: undefined} : config)(JSON.parse(editingReport.PivotConfig)) : {fields: [], parameters: []},
                    CommandTimeout: editingReport.CommandTimeout || 120,
                    AllowExcel: toBool(editingReport.AllowExcel),
                    AllowPdf: toBool(editingReport.AllowPdf),
                    AllowPrint: toBool(editingReport.AllowPrint),
                    CacheDuration: editingReport.CacheDuration || 0,
                    Description: editingReport.Description || '',
                };
                setData(formData);
                form.setFieldsValue(formData);
            } else {
                const defaultData = {
                    MenuID: null,
                    ReportCode: '',
                    ReportTitle: '',
                    ProcedureName: '',
        ReportType: 'NORMAL', ViewSchema: 'dbo', ViewName: '', PivotConfig: { fields: [] as {name:string; label:string}[], parameters: [] as PivotParameter[], defaultLayout: undefined, chartDefault: undefined },
                    CommandTimeout: 120,
                    AllowExcel: true,
                    AllowPdf: false,
                    AllowPrint: false,
                    CacheDuration: 0,
                    Description: '',
                };
                setData(defaultData);
                form.setFieldsValue(defaultData);
            }
            clearErrors();
        }
    }, [open, editingReport]);

    useEffect(() => {
        setChartMeasures([]);
        if (!open || data.ReportType !== 'CHART' || !data.ViewName || !data.PivotConfig.fields.length) return;
        const request = new AbortController();
        axios.get('/reports-manage/pivot-fields', {
            params: { ViewSchema: data.ViewSchema, ViewName: data.ViewName }, signal: request.signal,
        }).then(({data: columns}) => {
            if (!request.signal.aborted) setChartMeasures(columns.filter(({kind}: {kind:string}) => /^(bigint|int|smallint|tinyint|decimal|numeric)$/.test(kind)).map(({name}: {name:string}) => name));
        }).catch(() => {});
        return () => request.abort();
    }, [open, data.ReportType, data.ViewSchema, data.ViewName, data.PivotConfig.fields.length]);

    const handleSubmit = () => {
        setSaveError('');
        form.validateFields().then(() => {
            const options = {
                preserveScroll: true,
                onSuccess: () => {
                    handleClose();
                    void feedback.success('گزارش با موفقیت ذخیره شد.');
                },
                onError: (validationErrors: Record<string, string>) => {
                    const reason = Object.values(validationErrors)[0] || 'ذخیرهٔ گزارش انجام نشد.';
                    setSaveError(reason);
                    void feedback.error(reason);
                },
            };

            transform(({PivotConfig: {chartDefault, ...config}, ...rest}) => ({...rest, PivotConfig: rest.ReportType === 'CHART' ? {...config, defaultLayout: chartDefault} : config}));
            if (isEdit) {
                put(`/reports-manage/${editingReport!.ReportID}`, options);
            } else {
                post('/reports-manage', options);
            }
        }).catch((failure) => {
            const errorFields = failure?.errorFields;
            const reason = errorFields?.[0]?.errors?.[0] || 'ارسال گزارش برای ذخیره انجام نشد.';
            setSaveError(reason);
            void feedback.error(reason);
            if (errorFields?.length) form.scrollToField(errorFields[0].name, { focus: true });
        });
    };

    const handleClose = () => {
        setSaveError('');
        form.resetFields();
        reset();
        clearErrors();
        onClose();
    };

    return (<>
        {feedbackHolder}
        <Modal
            title={
                <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                    <BarChartOutlined style={{ color: '#722ed1', fontSize: 20 }} />
                    <span>{isEdit ? 'ویرایش گزارش' : 'ایجاد گزارش جدید'}</span>
                </div>
            }
            open={open}
            onCancel={handleClose}
            width={800}
            className="responsive-modal"
            footer={[
                <Button
                    key="cancel"
                    icon={<CloseOutlined />}
                    onClick={handleClose}
                    disabled={processing}
                >
                    انصراف
                </Button>,
                <Button
                    key="submit"
                    type="primary"
                    icon={<SaveOutlined />}
                    loading={processing}
                    onClick={handleSubmit}
                    style={{
                        background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
                        border: 'none',
                    }}
                >
                    {isEdit ? 'ذخیره تغییرات' : 'ایجاد گزارش'}
                </Button>,
            ]}
            styles={{ body: { paddingTop: 24 } }}
        >
            {saveError && <Alert type="error" showIcon message={saveError} style={{ marginBottom: 16 }} />}
            <Form form={form} layout="vertical" requiredMark>
                <Row gutter={16}>
                    <Col span={24}>
                        <Form.Item
                            label="منوی مربوطه"
                            name="MenuID"
                            rules={[{ required: true, message: 'انتخاب منو الزامی است' }]}
                            validateStatus={errors.MenuID ? 'error' : ''}
                            help={errors.MenuID}
                            extra="گزارش زیر این منو نمایش داده می‌شود"
                        >
                            <Select
                                value={data.MenuID}
                                onChange={(value) => setData('MenuID', value)}
                                size="large"
                                showSearch
                                placeholder="انتخاب منو..."
                                optionFilterProp="label"
                                options={menuOptions.map((m) => ({
                                    value: m.MenuID,
                                    label: `${'— '.repeat(m.Level - 1)}${m.MenuTitle}`,
                                }))}
                            />
                        </Form.Item>
                    </Col>

                    <Col xs={24} md={12}>
                        <Form.Item
                            label="کد گزارش"
                            name="ReportCode"
                            rules={[
                                { required: true, message: 'کد گزارش الزامی است' },
                                { max: 50, message: 'حداکثر 50 کاراکتر' },
                            ]}
                            validateStatus={errors.ReportCode ? 'error' : ''}
                            help={errors.ReportCode}
                            extra="مثلاً: rpt_101"
                        >
                            <Input
                                placeholder="rpt_xxx"
                                value={data.ReportCode}
                                onChange={(e) => setData('ReportCode', e.target.value)}
                                size="large"
                                dir="ltr"
                            />
                        </Form.Item>
                    </Col>

                    <Col span={24}>
                        <Form.Item label="نوع گزارش">
                            <Select value={data.ReportType} onChange={(value) => setData('ReportType', value)} options={[
                                {value:'NORMAL',label:'گزارش عادی'}, {value:'PIVOT',label:'گزارش پویا'}, {value:'CHART',label:'گزارش نموداری'},
                            ]} />
                        </Form.Item>
                        {data.ReportType !== 'NORMAL' ? <div>
                            <Form.Item label="Schema"><Input value={data.ViewSchema} onChange={(e) => setData({...data, ViewSchema:e.target.value, PivotConfig:{fields:[],parameters:[],defaultLayout:undefined,chartDefault:undefined}})} /></Form.Item>
                            <Form.Item label="نام View"><Input value={data.ViewName} onChange={(e) => setData({...data, ViewName:e.target.value, PivotConfig:{fields:[],parameters:[],defaultLayout:undefined,chartDefault:undefined}})} /></Form.Item>
                            <Button onClick={async () => {
                                try {
                                    const response = await axios.get('/reports-manage/pivot-fields',{params:{ViewSchema:data.ViewSchema,ViewName:data.ViewName}});
                                    setChartMeasures(response.data.filter(({kind}: {kind:string}) => /^(bigint|int|smallint|tinyint|decimal|numeric)$/.test(kind)).map(({name}: {name:string})=>name));
                                    const fields = response.data.map(({name}: {name:string}) => data.PivotConfig.fields.find((field) => field.name === name) ?? {name,label:name});
                                    setData('PivotConfig',{ ...data.PivotConfig, fields, parameters:data.PivotConfig.parameters.filter((parameter) => fields.some((field: {name:string}) => field.name === parameter.field)) });
                                    form.setFields([{name:'ViewName',errors:fields.length ? [] : ['View یا ستون قابل استفاده پیدا نشد']}]);
                                } catch { form.setFields([{name:'ViewName',errors:['خواندن ستون‌ها انجام نشد']}]); }
                            }}>شناسایی ستون‌ها</Button>
                            {Object.entries(errors).filter(([key]) => key.startsWith('PivotConfig') || key.startsWith('View')).map(([key,value]) => <div key={key} role="alert">{value}</div>)}
                            {data.PivotConfig.fields.map((field,index) => <Form.Item key={field.name} label={field.name}>
                                <Input value={field.label} onChange={(e) => setData('PivotConfig',{...data.PivotConfig,fields:data.PivotConfig.fields.map((item,i)=>i===index ? {...item,label:e.target.value}:item)})} />
                            </Form.Item>)}
                            <Divider>چیدمان پیش‌فرض</Divider>
                            {data.ReportType === 'CHART' ? <ChartChoices
                                value={data.PivotConfig.chartDefault ?? {type:'column',series:[],limit:20,sort:'dimension'}}
                                change={chartDefault=>setData('PivotConfig',{...data.PivotConfig,chartDefault})}
                                fields={data.PivotConfig.fields.map(f=>f.name)}
                                fieldLabels={Object.fromEntries(data.PivotConfig.fields.map(f=>[f.name,f.label]))}
                                measureFields={chartMeasures.filter(name=>data.PivotConfig.fields.some(field=>field.name===name))}
                            /> : (['rows','columns','values','filters'] as const).map((zone,index)=><Form.Item key={zone} label={['ردیف‌ها','ستون‌ها','مقادیر (جمع)','فیلترها'][index]}>
                                <Select mode="multiple" value={data.PivotConfig.defaultLayout?.[zone] ?? []} maxCount={{rows:5,columns:5,values:2,filters:13}[zone]}
                                    options={data.PivotConfig.fields.map(f=>({value:f.name,label:f.label}))}
                                    onChange={value=>setData('PivotConfig',{...data.PivotConfig,defaultLayout:{...(data.PivotConfig.defaultLayout??emptyDefault),[zone]:value}})} />
                            </Form.Item>)}
                            <Button disabled={!data.PivotConfig.fields.length} onClick={()=>{
                                const field=data.PivotConfig.fields.find(f=>!data.PivotConfig.parameters.some(p=>p.field===f.name));
                                if(field) setData('PivotConfig',{...data.PivotConfig,parameters:[...data.PivotConfig.parameters,{field:field.name,title:field.label,operator:'eq',required:false}]});
                            }}>افزودن پارامتر</Button>
                            {data.PivotConfig.parameters.map((parameter,index)=>{
                                const change=(patch:Partial<PivotParameter>)=>setData('PivotConfig',{...data.PivotConfig,parameters:data.PivotConfig.parameters.map((p,i)=>i===index?{...p,...patch}:p)});
                                return <fieldset key={index} style={{marginBlock:12,padding:16,minWidth:0,border:'1px solid #ccd6e2',borderRadius:8}}>
                                    <Row gutter={16}>
                                        <Col xs={24} md={12}>
                                            <Form.Item label="ستون پارامتر">
                                                <Select aria-label="ستون پارامتر" value={parameter.field} onChange={field=>change({field})} options={data.PivotConfig.fields.map(f=>({value:f.name,label:f.label}))}/>
                                            </Form.Item>
                                        </Col>
                                        <Col xs={24} md={12}>
                                            <Form.Item label="عنوان پارامتر">
                                                <Input aria-label="عنوان پارامتر" value={parameter.title} onChange={e=>change({title:e.target.value})}/>
                                            </Form.Item>
                                        </Col>
                                        <Col xs={24} md={8}>
                                            <Form.Item label="عملگر">
                                                <Select aria-label="عملگر" value={parameter.operator} options={[
                                                    { value: 'eq', label: 'برابر' },
                                                    { value: 'gt', label: 'بزرگ‌تر از' },
                                                    { value: 'lt', label: 'کوچک‌تر از' },
                                                    { value: 'between', label: 'بین دو مقدار' },
                                                    { value: 'in', label: 'عضو فهرست' },
                                                ]} onChange={operator=>change({operator})}/>
                                            </Form.Item>
                                        </Col>
                                        <Col xs={24} md={16}>
                                            <Form.Item label="پارامتر مستر">
                                                <Select aria-label="پارامتر مستر" allowClear showSearch optionFilterProp="label" value={parameter.master} onChange={master=>change({master})} options={masterOptions.map(item=>({value:item.MasterParameterID,label:item.ParameterCaption}))}/>
                                            </Form.Item>
                                        </Col>
                                        <Col span={24}>
                                            <Form.Item label="مقادیر پیش‌فرض">
                                                <Select mode="tags" aria-label="مقادیر پیش‌فرض" value={parameter.default??[]} onChange={value=>change({default:value})}/>
                                            </Form.Item>
                                        </Col>
                                    </Row>
                                    <Row justify="space-between" align="middle" gutter={[12, 8]}>
                                        <Col><Switch aria-label="پارامتر اجباری" checked={parameter.required} onChange={required=>change({required})}/> اجباری</Col>
                                        <Col><Button danger onClick={()=>setData('PivotConfig',{...data.PivotConfig,parameters:data.PivotConfig.parameters.filter((_,i)=>i!==index)})}>حذف</Button></Col>
                                    </Row>
                                </fieldset>;
                            })}
                        </div> : (
                        <Form.Item
                            label="نام Stored Procedure"
                            name="ProcedureName"
                            rules={[
                                { required: true, message: 'نام SP الزامی است' },
                                { max: 200, message: 'حداکثر 200 کاراکتر' },
                            ]}
                            validateStatus={errors.ProcedureName ? 'error' : ''}
                            help={errors.ProcedureName}
                            extra="نام SP در دیتابیس"
                        >
                            <Input
                                prefix={<DatabaseOutlined style={{ color: '#bfbfbf' }} />}
                                placeholder="sp_report_name"
                                value={data.ProcedureName}
                                onChange={(e) => setData('ProcedureName', e.target.value)}
                                size="large"
                                dir="ltr"
                            />
                        </Form.Item>
                        )}
                    </Col>

                    <Col span={24}>
                        <Form.Item
                            label="عنوان گزارش"
                            name="ReportTitle"
                            rules={[
                                { required: true, message: 'عنوان گزارش الزامی است' },
                                { max: 200, message: 'حداکثر 200 کاراکتر' },
                            ]}
                            validateStatus={errors.ReportTitle ? 'error' : ''}
                            help={errors.ReportTitle}
                        >
                            <Input
                                prefix={<BarChartOutlined style={{ color: '#bfbfbf' }} />}
                                placeholder="مثلاً: گزارش فروش ماهانه"
                                value={data.ReportTitle}
                                onChange={(e) => setData('ReportTitle', e.target.value)}
                                size="large"
                            />
                        </Form.Item>
                    </Col>

                    <Col xs={24} md={12}>
                        <Form.Item
                            label="زمان انتظار (ثانیه)"
                            name="CommandTimeout"
                            extra="حداقل 30، حداکثر 600"
                        >
                            <InputNumber
                                prefix={<ClockCircleOutlined style={{ color: '#bfbfbf' }} />}
                                value={data.CommandTimeout}
                                onChange={(value) => setData('CommandTimeout', value ?? 120)}
                                size="large"
                                style={{ width: '100%' }}
                                min={30}
                                max={600}
                                placeholder="120"
                            />
                        </Form.Item>
                    </Col>

                    <Col xs={24} md={12}>
                        <Form.Item
                            label="مدت کش (دقیقه)"
                            name="CacheDuration"
                            extra="0 = بدون کش"
                        >
                            <InputNumber
                                value={data.CacheDuration}
                                onChange={(value) => setData('CacheDuration', value ?? 0)}
                                size="large"
                                style={{ width: '100%' }}
                                min={0}
                                placeholder="0"
                            />
                        </Form.Item>
                    </Col>
                </Row>

                <Divider style={{ margin: '8px 0 16px' }}>خروجی‌های مجاز</Divider>

                <Row gutter={16}>
                    <Col xs={24} md={8}>
                        <Form.Item label="خروجی Excel" name="AllowExcel">
                            <Switch
                                checked={data.AllowExcel}
                                onChange={(checked) => setData('AllowExcel', checked)}
                                checkedChildren={<FileExcelOutlined />}
                                unCheckedChildren="خیر"
                            />
                        </Form.Item>
                    </Col>

                    <Col xs={24} md={8}>
                        <Form.Item label="خروجی PDF" name="AllowPdf">
                            <Switch
                                checked={data.AllowPdf}
                                onChange={(checked) => setData('AllowPdf', checked)}
                                checkedChildren="بله"
                                unCheckedChildren="خیر"
                                disabled
                            />
                        </Form.Item>
                    </Col>

                    <Col xs={24} md={8}>
                        <Form.Item label="چاپ" name="AllowPrint">
                            <Switch
                                checked={data.AllowPrint}
                                onChange={(checked) => setData('AllowPrint', checked)}
                                checkedChildren="بله"
                                unCheckedChildren="خیر"
                                disabled
                            />
                        </Form.Item>
                    </Col>

                    <Col span={24}>
                        <Form.Item
                            label="توضیحات"
                            name="Description"
                            rules={[{ max: 500, message: 'حداکثر 500 کاراکتر' }]}
                        >
                            <Input.TextArea
                                placeholder="توضیحات اختیاری..."
                                value={data.Description}
                                onChange={(e) => setData('Description', e.target.value)}
                                rows={3}
                                maxLength={500}
                                showCount
                            />
                        </Form.Item>
                    </Col>
                </Row>
            </Form>
        </Modal>
    </>
    );
}
