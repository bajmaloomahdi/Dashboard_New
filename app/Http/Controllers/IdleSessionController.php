<?php

namespace App\Http\Controllers;

use App\Http\Middleware\ExpireIdleSession;
use App\Services\IdleSession;
use Illuminate\Http\Request;

final class IdleSessionController extends Controller
{
    public function status(Request $request, IdleSession $idle, ExpireIdleSession $middleware)
    {
        $state = $request->attributes->get(IdleSession::ATTRIBUTE);
        if ($request->isMethod('POST')) {
            $input = $request->validate(['activityAge' => 'sometimes|integer|min:0|max:'.$idle->timeoutSeconds()]);
            $state = $idle->touch($state['token'], (int) ($input['activityAge'] ?? 0));
        }
        if ($state['expiresAt'] <= $state['serverTime']) {
            return $middleware->expiredResponse($request, $state['expiresAt'] !== -1);
        }

        return response()->json($state)->header('Cache-Control', 'private, no-store');
    }
}
