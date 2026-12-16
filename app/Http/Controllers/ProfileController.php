<?php

namespace App\Http\Controllers;

use App\Models\User;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;
use Illuminate\Validation\ValidationException;
use Inertia\Inertia;

class ProfileController extends Controller
{
    /**
     * نمایش صفحه تغییر کلمه عبور
     */
    public function showChangePassword(Request $request)
    {
        return Inertia::render('Profile/ChangePassword', [
            'required' => $request->user()->MustChangePassword,
        ]);
    }

    /**
     * تغییر کلمه عبور
     */
    public function changePassword(Request $request)
    {
        $validated = $request->validate([
            'current_password' => 'required|string',
            'new_password' => 'required|string|min:6',
            'confirm_password' => 'required|string|same:new_password',
        ], [
            'current_password.required' => 'کلمه عبور فعلی الزامی است',
            'new_password.required' => 'کلمه عبور جدید الزامی است',
            'new_password.min' => 'کلمه عبور جدید باید حداقل 6 کاراکتر باشد',
            'confirm_password.required' => 'تکرار کلمه عبور الزامی است',
            'confirm_password.same' => 'تکرار کلمه عبور با کلمه عبور جدید مطابقت ندارد',
        ]);

        $user = Auth::user();
        $wasRequired = $user->MustChangePassword;

        // چک کردن کلمه عبور فعلی
        if (!Hash::check($validated['current_password'], $user->PasswordHash)) {
            throw ValidationException::withMessages([
                'current_password' => 'کلمه عبور فعلی اشتباه است',
            ]);
        }

        // چک کردن تفاوت رمز جدید با فعلی
        if (Hash::check($validated['new_password'], $user->PasswordHash)) {
            throw ValidationException::withMessages([
                'new_password' => 'کلمه عبور جدید نباید با کلمه عبور فعلی یکسان باشد',
            ]);
        }

        // هش کردن رمز جدید
        $newPasswordHash = Hash::make($validated['new_password']);

        // ✅ اجرای SP
        $result = DB::select(
            'EXEC sp_ChangeUserPassword 
                @UserID = ?, 
                @NewPasswordHash = ?, 
                @ModifyUser = ?,
                @ExpectedPasswordHash = ?',
            [
                $user->UserID,
                $newPasswordHash,
                $user->UserID,
                $user->PasswordHash,
            ]
        );

        $response = (array) ($result[0] ?? []);

        if (empty($response['Success'])) {
            if ($request->expectsJson()) {
                return response()->json(['message' => $response['Message'] ?? 'خطا در تغییر کلمه عبور'], 422);
            }
            return back()->with('error', $response['Message'] ?? 'خطا در تغییر کلمه عبور');
        }

        $request->session()->migrate(true);
        $request->session()->put(User::SESSION_VERSION_KEY, (int) $response['SessionVersion']);
        $user->forceFill([
            'PasswordHash' => $newPasswordHash,
            'MustChangePassword' => false,
            'SessionVersion' => (int) $response['SessionVersion'],
        ]);
        if ($wasRequired) {
            $visitor = $request->session()->pull('auth.password_change_visitor', false);
            $destination = $visitor ? 'visitor.app' : 'dashboard';

            if ($request->expectsJson()) {
                return response()->json([
                    'message' => $response['Message'] ?? 'کلمه عبور با موفقیت تغییر کرد.',
                    'redirect' => route($destination, absolute: false),
                ]);
            }

            return redirect()->route($destination)->with('success', $response['Message']);
        }

        if ($request->expectsJson()) {
            return response()->json(['message' => $response['Message'] ?? 'کلمه عبور با موفقیت تغییر کرد.']);
        }
        return back()->with('success', $response['Message']);
    }
}
