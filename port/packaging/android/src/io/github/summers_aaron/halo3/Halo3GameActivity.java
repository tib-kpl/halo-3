package io.github.summers_aaron.halo3;

import android.app.NativeActivity;
import android.content.Context;
import android.content.res.Configuration;
import android.hardware.display.DisplayManager;
import android.hardware.input.InputManager;
import android.os.Build;
import android.os.Bundle;
import android.system.ErrnoException;
import android.system.Os;
import java.util.Locale;
import android.view.Display;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;

public final class Halo3GameActivity extends NativeActivity {
    private static native void nativeToggleGuide();
    private native void nativeAttachActivity();
    private native void nativeDetachActivity();
    private static native void nativeCapturedPointer(int action, int buttonState, float dx, float dy, float vscroll);

    private int targetFpsCap = 60;
    private boolean nativeReady;
    private Object backCallback;
    private InputManager inputManager;
    private InputManager.InputDeviceListener inputListener;
    private DisplayManager displayManager;
    private DisplayManager.DisplayListener displayListener;
    private volatile boolean wantPointerCapture;
    private boolean touchpadValid;
    private int touchpadPointerId = MotionEvent.INVALID_POINTER_ID;
    private float touchpadLastX, touchpadLastY;

    @Override protected void onCreate(Bundle state) {
        // NativeActivity starts its game thread in super.onCreate. Pin the same inputs the
        // launcher just verified, including automatic pack selection and relative INI paths.
        String pack = getIntent().getStringExtra("shaderPack");
        String data = getIntent().getStringExtra("userData");
        targetFpsCap = getIntent().getIntExtra("fpsCapHint", 60);
        try {
            if (pack != null) Os.setenv("HALO3_SHADER_PACK", pack, true);
            if (data != null) Os.setenv("HALO3_DATA", data, true);
            Locale loc = Locale.getDefault();
            if (loc != null) {
                String lang = loc.getLanguage();
                String region = loc.getCountry();
                if (lang != null && lang.length() == 2)
                    Os.setenv("HALO3_HOST_LANG", lang.toLowerCase(Locale.ROOT), false);
                if (region != null && region.length() == 2)
                    Os.setenv("HALO3_HOST_REGION", region.toUpperCase(Locale.ROOT), false);
            }
        } catch (ErrnoException e) { throw new IllegalStateException(e); }
        GpuDriverManager.applyEnvironment(this);
        GpuDriverManager.armCrashGuard(this, "game");
        displayManager = (DisplayManager)getSystemService(Context.DISPLAY_SERVICE);
        syncKeepScreenOn();
        super.onCreate(state);
        // NativeActivity opens libhalo3.so via dlopen; explicitly register it with our ClassLoader
        // so JNI lookup resolves Halo3GameActivity's native methods reliably on all Android versions.
        System.loadLibrary("halo3");
        nativeReady = true;
        nativeAttachActivity();
        setupPointerCapture();
        if (displayManager != null) {
            displayListener = new DisplayManager.DisplayListener() {
                @Override public void onDisplayAdded(int displayId) { syncDisplayPolicy(); }
                @Override public void onDisplayRemoved(int displayId) { syncDisplayPolicy(); }
                @Override public void onDisplayChanged(int displayId) { syncDisplayPolicy(); }
            };
            displayManager.registerDisplayListener(displayListener, null);
        }
        if (Build.VERSION.SDK_INT >= 33) {
            backCallback = BackApi33.register(this, this::toggleGuide);
        }
    }

    @Override protected void onDestroy() {
        if (displayManager != null && displayListener != null) {
            displayManager.unregisterDisplayListener(displayListener);
            displayListener = null;
        }
        if (inputManager != null && inputListener != null) {
            inputManager.unregisterInputDeviceListener(inputListener);
            inputListener = null;
        }
        if (Build.VERSION.SDK_INT >= 33 && backCallback != null) {
            BackApi33.unregister(this, backCallback);
            backCallback = null;
        }
        if (nativeReady) nativeDetachActivity();
        nativeReady = false;
        super.onDestroy();
    }

    private void setupPointerCapture() {
        View decor = getWindow().getDecorView();
        if (decor != null) {
            decor.setOnCapturedPointerListener((view, event) -> onCapturedPointer(event));
        }
        inputManager = (InputManager)getSystemService(Context.INPUT_SERVICE);
        if (inputManager != null) {
            inputListener = new InputManager.InputDeviceListener() {
                @Override public void onInputDeviceAdded(int deviceId) { syncPointerCapture(); }
                @Override public void onInputDeviceRemoved(int deviceId) { syncPointerCapture(); }
                @Override public void onInputDeviceChanged(int deviceId) { syncPointerCapture(); }
            };
            inputManager.registerInputDeviceListener(inputListener, null);
        }
    }

    private boolean hasMouseDevice() {
        for (int id : InputDevice.getDeviceIds()) {
            if (id <= 0) continue;
            InputDevice dev = InputDevice.getDevice(id);
            if (dev == null) continue;
            int src = dev.getSources();
            if ((src & InputDevice.SOURCE_MOUSE) == InputDevice.SOURCE_MOUSE ||
                (src & InputDevice.SOURCE_TOUCHPAD) == InputDevice.SOURCE_TOUCHPAD) {
                return true;
            }
        }
        return false;
    }

    // Called via JNI from native when gameplay vs menu/Guide cursor mode changes.
    @SuppressWarnings("unused")
    void setPointerCapture(final boolean capture) {
        wantPointerCapture = capture;
        runOnUiThread(this::syncPointerCapture);
    }

    private void syncPointerCapture() {
        View decor = getWindow().getDecorView();
        if (decor == null) return;
        boolean shouldCapture = wantPointerCapture && hasWindowFocus() && hasMouseDevice();
        if (shouldCapture) {
            if (!decor.hasPointerCapture()) {
                decor.setFocusable(true);
                decor.setFocusableInTouchMode(true);
                decor.requestFocus();
                decor.requestPointerCapture();
            }
        } else if (decor.hasPointerCapture()) {
            touchpadValid = false;
            touchpadPointerId = MotionEvent.INVALID_POINTER_ID;
            decor.releasePointerCapture();
        }
    }

    private boolean onCapturedPointer(MotionEvent event) {
        if (!nativeReady) return false;
        int action = event.getActionMasked();
        int buttons = event.getButtonState();
        float vscroll = action == MotionEvent.ACTION_SCROLL
                ? event.getAxisValue(MotionEvent.AXIS_VSCROLL) : 0.0f;
        float dx = 0.0f, dy = 0.0f;
        int source = event.getSource();
        if ((source & InputDevice.SOURCE_MOUSE_RELATIVE) == InputDevice.SOURCE_MOUSE_RELATIVE) {
            if (action == MotionEvent.ACTION_MOVE) {
                int history = event.getHistorySize();
                for (int i = 0; i < history; i++) {
                    dx += event.getHistoricalX(i);
                    dy += event.getHistoricalY(i);
                }
                dx += event.getX();
                dy += event.getY();
            }
        } else if ((source & InputDevice.SOURCE_TOUCHPAD) == InputDevice.SOURCE_TOUCHPAD) {
            if (action == MotionEvent.ACTION_DOWN) {
                touchpadPointerId = event.getPointerId(0);
                touchpadLastX = event.getX();
                touchpadLastY = event.getY();
                touchpadValid = true;
            } else if (action == MotionEvent.ACTION_MOVE) {
                int idx = event.findPointerIndex(touchpadPointerId);
                if (idx >= 0) {
                    float x = event.getX(idx), y = event.getY(idx);
                    if (touchpadValid) {
                        dx = x - touchpadLastX;
                        dy = y - touchpadLastY;
                    }
                    touchpadLastX = x;
                    touchpadLastY = y;
                    touchpadValid = true;
                }
            } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                touchpadValid = false;
                touchpadPointerId = MotionEvent.INVALID_POINTER_ID;
            }
        }
        nativeCapturedPointer(action, buttons, dx, dy, vscroll);
        return true;
    }

    private void toggleGuide() {
        if (nativeReady) nativeToggleGuide();
    }

    @Override @SuppressWarnings("deprecation")
    public void onBackPressed() {
        toggleGuide();
    }

    private static final class BackApi33 {
        static Object register(android.app.Activity activity, Runnable onBack) {
            android.window.OnBackInvokedCallback cb = onBack::run;
            activity.getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, cb);
            return cb;
        }
        static void unregister(android.app.Activity activity, Object cb) {
            activity.getOnBackInvokedDispatcher().unregisterOnBackInvokedCallback(
                    (android.window.OnBackInvokedCallback)cb);
        }
    }

    @Override protected void onResume() {
        super.onResume();
        syncDisplayPolicy();
    }

    @Override public void onConfigurationChanged(Configuration config) {
        super.onConfigurationChanged(config);
        syncDisplayPolicy();
    }

    @SuppressWarnings("deprecation")
    private boolean hasExternalDisplay() {
        Display own = Build.VERSION.SDK_INT >= 30 ? getDisplay() : getWindowManager().getDefaultDisplay();
        if (own != null && own.getDisplayId() != Display.DEFAULT_DISPLAY)
            return true;
        if (displayManager == null)
            displayManager = (DisplayManager)getSystemService(Context.DISPLAY_SERVICE);
        if (displayManager == null)
            return false;
        Display[] presentations = displayManager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION);
        if (presentations != null) {
            for (Display d : presentations) {
                if (d != null && d.getDisplayId() != Display.DEFAULT_DISPLAY && d.getState() != Display.STATE_OFF)
                    return true;
            }
        }
        return false;
    }

    private void syncKeepScreenOn() {
        // Avoid holding FLAG_KEEP_SCREEN_ON when an external USB-C display or XR glasses is
        // connected so handhelds can turn off their built-in panel without being forced awake.
        boolean keepOn = !hasExternalDisplay();
        int flags = getWindow().getAttributes().flags;
        boolean hasFlag = (flags & WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) != 0;
        if (keepOn && !hasFlag) {
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        } else if (!keepOn && hasFlag) {
            getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        }
    }

    private void syncDisplayPolicy() {
        syncKeepScreenOn();
        requestHighRefreshRate();
    }

    @SuppressWarnings("deprecation")
    private void requestHighRefreshRate() {
        WindowManager.LayoutParams lp = getWindow().getAttributes();
        if (hasExternalDisplay()) {
            // Do not push display mode overrides while an external display/XR glasses is active,
            // as SurfaceFlinger mode switches can wake the built-in screen.
            if (lp.preferredDisplayModeId != 0 || lp.preferredRefreshRate != 0.0f) {
                lp.preferredDisplayModeId = 0;
                lp.preferredRefreshRate = 0.0f;
                getWindow().setAttributes(lp);
            }
            return;
        }
        Display display = Build.VERSION.SDK_INT >= 30 ? getDisplay() : getWindowManager().getDefaultDisplay();
        if (display == null) return;
        Display.Mode current = display.getMode();
        Display.Mode best = current;
        if (targetFpsCap <= 0) {
            // Uncapped: pick highest available refresh rate at the current physical resolution.
            for (Display.Mode m : display.getSupportedModes()) {
                if (m.getPhysicalWidth() == current.getPhysicalWidth() &&
                    m.getPhysicalHeight() == current.getPhysicalHeight() &&
                    m.getRefreshRate() > best.getRefreshRate()) {
                    best = m;
                }
            }
        } else {
            // Capped (e.g. 60 FPS): pick the lowest refresh mode >= targetFpsCap (at least 60 Hz)
            // so 120 Hz phones don't burn display DPU & SurfaceFlinger power at double the game rate.
            float want = Math.max(60.0f, (float)targetFpsCap);
            Display.Mode match = null;
            for (Display.Mode m : display.getSupportedModes()) {
                if (m.getPhysicalWidth() != current.getPhysicalWidth() ||
                    m.getPhysicalHeight() != current.getPhysicalHeight()) continue;
                float hz = m.getRefreshRate();
                if (hz + 0.5f >= want && (match == null || hz < match.getRefreshRate()))
                    match = m;
            }
            if (match != null) best = match;
        }
        if (lp.preferredDisplayModeId != best.getModeId() || lp.preferredRefreshRate != best.getRefreshRate()) {
            lp.preferredDisplayModeId = best.getModeId();
            lp.preferredRefreshRate = best.getRefreshRate();
            getWindow().setAttributes(lp);
        }
    }

    // Called via JNI from native when the in-game fps_cap setting changes live.
    @SuppressWarnings("unused")
    void updateTargetFpsCap(final int fpsCap) {
        if (targetFpsCap == fpsCap) return;
        targetFpsCap = fpsCap;
        runOnUiThread(this::requestHighRefreshRate);
    }

    // Queried by native_app_glue when the window or display configuration changes.
    long physicalDisplaySize() {
        Display.Mode mode = DisplayResolutions.mode(this);
        if (mode == null) return 0L;
        return ((long)mode.getPhysicalWidth() << 32) | mode.getPhysicalHeight();
    }

    @Override @SuppressWarnings("deprecation")
    public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        syncPointerCapture();
        if (!focused) return;
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController bars = getWindow().getInsetsController();
            if (bars != null) {
                bars.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                bars.hide(WindowInsets.Type.systemBars());
            }
        } else {
            getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_FULLSCREEN |
                    View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY);
        }
    }
}
