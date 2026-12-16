import { requestForm } from '../../Utils/formRequest';
import type { FormRequestResult } from '../../Utils/formRequest';

export type CrmApiResult = FormRequestResult;

/** Pass a signal to cancel an older lookup or FormData to upload a file. */
export function crmApi(url: string, method: 'GET' | 'POST' | 'PUT' = 'GET', body?: unknown, signal?: AbortSignal): Promise<CrmApiResult> {
    return requestForm(url, method, body, signal);
}
