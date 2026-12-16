export const FORM_FORBIDDEN_MESSAGE = 'دسترسی لازم برای انجام این عملیات را ندارید.';
export const FORM_NOT_FOUND_MESSAGE = 'مورد درخواستی یافت نشد یا دیگر در دسترس نیست.';

export interface FormRequestResult {
    ok: boolean;
    status: number;
    success: boolean;
    message: string;
    [key: string]: any;
}

export async function readFormResponse(response: Response): Promise<FormRequestResult> {
    // A denied submission can be rejected immediately, even if its body is HTML or still streaming.
    if (response.status === 403) {
        return { ok: false, status: 403, success: false, message: FORM_FORBIDDEN_MESSAGE };
    }
    if (response.status === 404) {
        return { ok: false, status: 404, success: false, message: FORM_NOT_FOUND_MESSAGE };
    }

    const body = await response.json().catch(() => null);
    const data = body && typeof body === 'object' && !Array.isArray(body) ? body : {};

    return {
        ...data,
        ok: response.ok,
        status: response.status,
        success: response.ok && Boolean(data.success),
        message: data.message || (response.ok ? 'عملیات انجام شد.' : 'خطا در ارتباط با سرور'),
    };
}

export async function requestForm(url: string, method: string, body?: unknown, signal?: AbortSignal): Promise<FormRequestResult> {
    const cookie = document.cookie.match(/(?:^|;\s*)XSRF-TOKEN=([^;]+)/);
    const isForm = body instanceof FormData;
    const response = await fetch(url, {
        signal,
        method,
        headers: {
            'X-XSRF-TOKEN': cookie ? decodeURIComponent(cookie[1]) : '',
            'X-Requested-With': 'XMLHttpRequest',
            ...(isForm ? {} : { 'Content-Type': 'application/json' }),
            Accept: 'application/json',
        },
        credentials: 'same-origin',
        body: isForm ? body : body === undefined ? undefined : JSON.stringify(body),
    });

    return readFormResponse(response);
}
