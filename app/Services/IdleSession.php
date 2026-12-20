<?php

namespace App\Services;

use Illuminate\Http\Request;
use Illuminate\Support\Facades\Cache;

final class IdleSession
{
    public const KEY = 'auth.idle_session';
    public const ATTRIBUTE = 'idleSession';
    public const HEADER = 'X-Raga-Idle-Session';
    public const EXPIRED_HEADER = 'X-Raga-Session-Expired';
    public const MESSAGE = 'به دلیل عدم فعالیت، لطفاً مجدداً وارد شوید';

    private function key(string $token): string
    {
        return 'auth.idle.'.$token;
    }

    private function retention(): int
    {
        // Keep expired markers beyond the session transport lifetime, including in-flight requests.
        return max(1440, (int) config('session.lifetime') + 60) * 60;
    }

    public function timeoutSeconds(): int
    {
        return (int) config('session.idle_timeout', 60) * 60;
    }

    private function newDeadline(): int
    {
        return now()->timestamp + $this->timeoutSeconds();
    }

    public function begin(Request $request): void
    {
        $token = hash('sha256', $request->session()->getId());
        $request->session()->put(self::KEY, $token);
        Cache::put($this->key($token), $this->newDeadline(), $this->retention());
    }

    public function deadline(string $token): ?int
    {
        if (! preg_match('/\A[a-f0-9]{64}\z/D', $token)) {
            return null;
        }

        $deadline = Cache::get($this->key($token));

        return is_int($deadline) ? $deadline : null;
    }

    public function inspect(Request $request): array
    {
        $token = $request->session()->get(self::KEY);
        if (! is_string($token)) {
            // Existing authenticated sessions are initialized once without allowing stale requests to reset their deadline.
            $token = hash('sha256', $request->session()->getId());
            Cache::add($this->key($token), $this->newDeadline(), $this->retention());
            $request->session()->put(self::KEY, $token);
        }

        $deadline = $this->deadline($token) ?? 0;
        if ($deadline <= now()->timestamp) {
            // A heartbeat from another tab may be committing at the boundary.
            $deadline = Cache::lock($this->key($token).'.lock', 10)->block(3, fn () => $this->deadline($token) ?? 0);
        }

        return $this->state($token, $deadline);
    }

    public function state(string $token, int $deadline): array
    {
        return ['token' => $token, 'expiresAt' => $deadline, 'serverTime' => now()->timestamp, 'timeoutSeconds' => $this->timeoutSeconds()];
    }

    public function touch(string $token, int $activityAge = 0): array
    {
        return Cache::lock($this->key($token).'.lock', 10)->block(3, function () use ($token, $activityAge) {
            $deadline = $this->deadline($token) ?? 0;
            if ($deadline > now()->timestamp) {
                // A delayed heartbeat must not extend past the last interaction it represents.
                $deadline = max($deadline, $this->newDeadline() - max(0, $activityAge));
                Cache::put($this->key($token), $deadline, $this->retention());
            }

            return $this->state($token, $deadline);
        });
    }

    public function revoke(Request $request): void
    {
        $token = $request->session()->get(self::KEY);
        if (is_string($token)) {
            Cache::lock($this->key($token).'.lock', 10)->block(3, function () use ($token) {
                Cache::put($this->key($token), -1, $this->retention());
            });
        }
    }
}
