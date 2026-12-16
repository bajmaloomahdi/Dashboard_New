import { requestForm } from '../../Utils/formRequest';
import type { FormRequestResult } from '../../Utils/formRequest';

export interface WorkflowApiResult extends FormRequestResult {
    concurrency?: boolean;
}

export function wfApi(url: string, method: 'GET' | 'POST' | 'PUT' = 'GET', body?: unknown): Promise<WorkflowApiResult> {
    return requestForm(url, method, body);
}
