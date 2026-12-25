import { toEnglishDigits } from '../../Utils/jalali';

const headers = ['کد کالا', 'قیمت فروش', 'قیمت مصرف‌کننده'];
export const pricingExcelLimit = 1000;

type ImportRow = { row: number; code: string | null; sale: string | null; consumer: string | null };
export type ImportIssue = { row: number; code: string | null; reason: string };

function priceText(value: unknown): string | null {
    if (typeof value === 'number') {
        return Number.isSafeInteger(value) && value >= 0 && value <= 999999999999999 ? String(value) : null;
    }
    if (typeof value !== 'string') return null;
    const digits = toEnglishDigits(value.trim()).replace(/[٬\u00a0\u202f ]/g, ',');
    if (!/^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)$/.test(digits)) return null;
    const normalized = digits.replaceAll(',', '').replace(/^0+(?=[0-9])/, '');
    return normalized.length <= 19 ? normalized : null;
}

const blank = (value: unknown) => value == null || (typeof value === 'string' && !value.trim());
const formula = (value: unknown) => typeof value === 'object' && value !== null && ('formula' in value || 'sharedFormula' in value);

export async function readPricingExcel(file: File): Promise<{ rows: ImportRow[]; issues: ImportIssue[] }> {
    if (!/\.xlsx$/i.test(file.name)) throw new Error('فقط فایل XLSX قابل بررسی است.');
    if (file.size > 5 * 1024 * 1024) throw new Error('حجم فایل باید حداکثر ۵ مگابایت باشد.');
    const { default: ExcelJS } = await import('exceljs');
    const book = new ExcelJS.Workbook();
    try {
        await book.xlsx.load(await file.arrayBuffer());
    } catch {
        throw new Error('فایل XLSX قابل خواندن نیست.');
    }
    if (book.worksheets.length !== 1) throw new Error('فایل باید یک برگه مطابق نمونه داشته باشد.');
    const sheet = book.worksheets[0];
    const headings = sheet.getRow(1);
    let additionalHeadings = false;
    headings.eachCell((cell, column) => { if (column > 3 && !blank(cell.value)) additionalHeadings = true; });
    if (additionalHeadings || headers.some((label, index) => {
        const value = headings.getCell(index + 1).value;
        return typeof value !== 'string' || value.trim() !== label;
    })) throw new Error('عنوان و ترتیب سه ستون باید مطابق فایل نمونه باشند.');

    const rows: ImportRow[] = [];
    const issues: ImportIssue[] = [];
    sheet.eachRow((row, number) => {
        if (number === 1) return;
        let hasExtra = false;
        row.eachCell((cell, column) => { if (column > 3 && !blank(cell.value)) hasExtra = true; });
        const [codeCell, saleCell, consumerCell] = [1, 2, 3].map(column => row.getCell(column).value);
        if (!hasExtra && [codeCell, saleCell, consumerCell].every(blank)) return;
        if (rows.length >= pricingExcelLimit) throw new Error('فایل بیش از ۱۰۰۰ ردیف غیرخالی دارد.');
        const displayCode = typeof codeCell === 'string' || typeof codeCell === 'number' ? String(codeCell).trim() : null;
        const code = typeof codeCell === 'string' && codeCell.trim().length <= 80 ? codeCell.trim() || null : null;
        const sale = priceText(saleCell);
        const consumer = blank(consumerCell) ? null : priceText(consumerCell);
        const reason = hasExtra ? 'ردیف دارای مقدار خارج از سه ستون تعریف‌شده است.'
            : [codeCell, saleCell, consumerCell].some(formula) ? 'سلول فرمول‌دار مجاز نیست.'
            : typeof codeCell === 'number' ? 'قالب کد کالا را Text کنید و کد را با صفرهای ابتدا دوباره وارد کنید.'
            : !code ? 'کد کالا باید متن غیرخالی و حداکثر ۸۰ نویسه باشد.'
            : sale === null ? 'قیمت فروش نامعتبر است. قیمت‌های بیش از ۱۵ رقم را به‌صورت متن وارد کنید.'
            : !blank(consumerCell) && consumer === null ? 'قیمت مصرف‌کننده نامعتبر است. قیمت‌های بیش از ۱۵ رقم را به‌صورت متن وارد کنید.'
            : null;
        if (reason) issues.push({ row: number, code: displayCode?.slice(0, 80) ?? null, reason });
        // Keep the row in SQL validation so duplicates are detected across the entire worksheet.
        rows.push({ row: number, code, sale: reason ? null : sale, consumer });
    });
    if (!rows.length) throw new Error('فایل هیچ ردیف قیمتی ندارد.');
    return { rows, issues };
}

export async function downloadPricingExcelSample() {
    const { default: ExcelJS } = await import('exceljs');
    const book = new ExcelJS.Workbook();
    const sheet = book.addWorksheet('قیمت پایه', { views: [{ rightToLeft: true }] });
    sheet.addRow(headers).font = { bold: true };
    sheet.getColumn(1).numFmt = '@';
    sheet.columns.forEach(column => { column.width = 22; });
    sheet.addRows([['1001', 250000, 320000], ['1002', 180000, 230000]]);
    const href = URL.createObjectURL(new Blob([new Uint8Array(await book.xlsx.writeBuffer())], {
        type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    }));
    const link = document.createElement('a');
    link.href = href;
    link.download = 'نمونه-قیمت-پایه.xlsx';
    link.click();
    setTimeout(() => URL.revokeObjectURL(href), 1000);
}
