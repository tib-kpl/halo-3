#include "platform_android.h"
#include "port_window.h"
#include "../input/port_input.h"
#include "../xam/guide.h"
#include "../xam/guide_ingame.h"

#include <android/keycodes.h>
#include <jni.h>
#include <pthread.h>
#include <time.h>

static pthread_mutex_t g_pad_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_jni_lock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *g_jvm;
static jobject g_activity_obj;
static jmethodID g_set_capture_method;

// Mouse state shared between NativeActivity input queue and captured pointer JNI callbacks
// (accessed under port_window_input_lock()).
static int32_t g_mouse_buttons;
static int g_mouse_pos_valid;
static float g_mouse_last_x, g_mouse_last_y;
static float g_mouse_scroll_accum;

typedef struct {
    int connected;
    int32_t device;
    unsigned short keys, hat, taps;
    int left_trigger_key, right_trigger_key;
    unsigned char left_trigger, right_trigger;
    unsigned long long last_poll;
    port_input_gamepad state;
} port_android_pad;

static port_android_pad g_pads[PORT_INPUT_USER_COUNT];

static port_android_pad *lookup_pad(int32_t device)
{
    port_android_pad *free_pad = 0;
    for (unsigned i = 0; i < PORT_INPUT_USER_COUNT; i++) {
        port_android_pad *pad = &g_pads[i];
        if (pad->connected && pad->device == device)
            return pad;
        if (!pad->connected && !free_pad)
            free_pad = pad;
    }
    if (free_pad) {
        free_pad->connected = 1;
        free_pad->device = device;
    }
    return free_pad;
}

static unsigned short button_bit(int32_t key)
{
    switch (key) {
    case AKEYCODE_BUTTON_A: return PORT_XINPUT_A;
    case AKEYCODE_BUTTON_B: return PORT_XINPUT_B;
    case AKEYCODE_BUTTON_X: return PORT_XINPUT_X;
    case AKEYCODE_BUTTON_Y: return PORT_XINPUT_Y;
    case AKEYCODE_BUTTON_L1: return PORT_XINPUT_LEFT_SHOULDER;
    case AKEYCODE_BUTTON_R1: return PORT_XINPUT_RIGHT_SHOULDER;
    case AKEYCODE_BUTTON_THUMBL: return PORT_XINPUT_LEFT_THUMB;
    case AKEYCODE_BUTTON_THUMBR: return PORT_XINPUT_RIGHT_THUMB;
    case AKEYCODE_BUTTON_START: return PORT_XINPUT_START;
    case AKEYCODE_BUTTON_SELECT: return PORT_XINPUT_BACK;
    case AKEYCODE_BUTTON_MODE: return PORT_XINPUT_GUIDE;
    case AKEYCODE_DPAD_UP: return PORT_XINPUT_DPAD_UP;
    case AKEYCODE_DPAD_DOWN: return PORT_XINPUT_DPAD_DOWN;
    case AKEYCODE_DPAD_LEFT: return PORT_XINPUT_DPAD_LEFT;
    case AKEYCODE_DPAD_RIGHT: return PORT_XINPUT_DPAD_RIGHT;
    default: return 0;
    }
}

static short stick(float v)
{
    if (v != v) return 0;
    if (v >= 1.0f) return 32767;
    if (v <= -1.0f) return -32768;
    return (short)(v * 32767.0f);
}

static unsigned char trigger(float v)
{
    if (v >= 1.0f) return 255;
    if (!(v > 0.0f)) return 0;
    return (unsigned char)(v * 255.0f);
}

static int gamepad_event(AInputEvent *event, int type)
{
    int32_t key = type == AINPUT_EVENT_TYPE_KEY ? AKeyEvent_getKeyCode(event) : AKEYCODE_UNKNOWN;
    unsigned short bit = button_bit(key);
    if (type == AINPUT_EVENT_TYPE_KEY && !bit && key != AKEYCODE_BUTTON_L2 && key != AKEYCODE_BUTTON_R2)
        return 0;
    pthread_mutex_lock(&g_pad_lock);
    port_android_pad *pad = lookup_pad(AInputEvent_getDeviceId(event));
    if (pad) {
        const unsigned short before = pad->state.buttons;
        if (type == AINPUT_EVENT_TYPE_KEY) {
            const int down = AKeyEvent_getAction(event) == AKEY_EVENT_ACTION_DOWN;
            pad->keys = down ? pad->keys | bit : pad->keys & ~bit;
            if (key == AKEYCODE_BUTTON_L2) pad->left_trigger_key = down;
            if (key == AKEYCODE_BUTTON_R2) pad->right_trigger_key = down;
        } else {
            float x = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_HAT_X, 0);
            float y = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_HAT_Y, 0);
            pad->hat = (x < -0.5f ? PORT_XINPUT_DPAD_LEFT : x > 0.5f ? PORT_XINPUT_DPAD_RIGHT : 0) |
                       (y < -0.5f ? PORT_XINPUT_DPAD_UP : y > 0.5f ? PORT_XINPUT_DPAD_DOWN : 0);
            pad->state.thumb_lx = stick(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_X, 0));
            pad->state.thumb_ly = stick(-AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_Y, 0));
            pad->state.thumb_rx = stick(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_Z, 0));
            pad->state.thumb_ry = stick(-AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RZ, 0));
            pad->left_trigger = trigger(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_LTRIGGER, 0));
            pad->right_trigger = trigger(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RTRIGGER, 0));
        }
        pad->state.buttons = pad->keys | pad->hat;
        pad->state.left_trigger = pad->left_trigger_key ? 255 : pad->left_trigger;
        pad->state.right_trigger = pad->right_trigger_key ? 255 : pad->right_trigger;
        pad->taps |= pad->state.buttons & ~before;
    }
    pthread_mutex_unlock(&g_pad_lock);
    return pad != 0;
}

void port_android_set_pointer_capture(int capture)
{
    pthread_mutex_lock(&g_jni_lock);
    JavaVM *vm = g_jvm;
    jobject obj = g_activity_obj;
    jmethodID method = g_set_capture_method;
    if (!vm || !obj || !method) {
        pthread_mutex_unlock(&g_jni_lock);
        return;
    }
    JNIEnv *env = NULL;
    jint status = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) {
            pthread_mutex_unlock(&g_jni_lock);
            return;
        }
    } else if (status != JNI_OK) {
        pthread_mutex_unlock(&g_jni_lock);
        return;
    }
    (*env)->CallVoidMethod(env, obj, method, capture ? JNI_TRUE : JNI_FALSE);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    if (status == JNI_EDETACHED) (*vm)->DetachCurrentThread(vm);
    pthread_mutex_unlock(&g_jni_lock);
}

JNIEXPORT void JNICALL Java_io_github_summers_1aaron_halo3_Halo3GameActivity_nativeAttachActivity(
    JNIEnv *env, jobject thiz)
{
    JavaVM *vm = NULL;
    if ((*env)->GetJavaVM(env, &vm) != JNI_OK || !vm)
        return;
    jclass cls = (*env)->GetObjectClass(env, thiz);
    jmethodID method = cls ? (*env)->GetMethodID(env, cls, "setPointerCapture", "(Z)V") : NULL;
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    if (cls) (*env)->DeleteLocalRef(env, cls);
    jobject global = (*env)->NewGlobalRef(env, thiz);
    pthread_mutex_lock(&g_jni_lock);
    if (g_activity_obj) (*env)->DeleteGlobalRef(env, g_activity_obj);
    g_jvm = vm;
    g_activity_obj = global;
    g_set_capture_method = method;
    pthread_mutex_unlock(&g_jni_lock);
}

JNIEXPORT void JNICALL Java_io_github_summers_1aaron_halo3_Halo3GameActivity_nativeDetachActivity(
    JNIEnv *env, jobject thiz)
{
    (void)thiz;
    pthread_mutex_lock(&g_jni_lock);
    jobject old = g_activity_obj;
    g_activity_obj = NULL;
    g_set_capture_method = NULL;
    g_jvm = NULL;
    pthread_mutex_unlock(&g_jni_lock);
    if (old) (*env)->DeleteGlobalRef(env, old);
}

int port_android_key_code(int32_t key)
{
    if (key >= AKEYCODE_A && key <= AKEYCODE_Z)
        return k_port_key_a + (key - AKEYCODE_A);
    if (key >= AKEYCODE_0 && key <= AKEYCODE_9)
        return k_port_key_0 + (key - AKEYCODE_0);
    if (key >= AKEYCODE_NUMPAD_0 && key <= AKEYCODE_NUMPAD_9)
        return k_port_key_0 + (key - AKEYCODE_NUMPAD_0);
    if (key >= AKEYCODE_F1 && key <= AKEYCODE_F12)
        return k_port_key_f1 + (key - AKEYCODE_F1);
    switch (key) {
    case AKEYCODE_ESCAPE: return k_port_key_escape;
    case AKEYCODE_TAB: return k_port_key_tab;
    case AKEYCODE_SPACE: return k_port_key_space;
    case AKEYCODE_ENTER:
    case AKEYCODE_NUMPAD_ENTER: return k_port_key_return;
    case AKEYCODE_DEL: return k_port_key_backspace;
    case AKEYCODE_DPAD_UP: return k_port_key_up;
    case AKEYCODE_DPAD_DOWN: return k_port_key_down;
    case AKEYCODE_DPAD_LEFT: return k_port_key_left;
    case AKEYCODE_DPAD_RIGHT: return k_port_key_right;
    case AKEYCODE_SHIFT_LEFT: return k_port_key_lshift;
    case AKEYCODE_SHIFT_RIGHT: return k_port_key_rshift;
    case AKEYCODE_CTRL_LEFT: return k_port_key_lctrl;
    case AKEYCODE_CTRL_RIGHT: return k_port_key_rctrl;
    case AKEYCODE_ALT_LEFT: return k_port_key_lalt;
    case AKEYCODE_ALT_RIGHT: return k_port_key_ralt;
    case AKEYCODE_CAPS_LOCK: return k_port_key_capslock;
    case AKEYCODE_MOVE_HOME: return k_port_key_home;
    case AKEYCODE_MOVE_END: return k_port_key_end;
    case AKEYCODE_INSERT: return k_port_key_insert;
    case AKEYCODE_FORWARD_DEL: return k_port_key_delete;
    case AKEYCODE_PAGE_UP: return k_port_key_pageup;
    case AKEYCODE_PAGE_DOWN: return k_port_key_pagedown;
    case AKEYCODE_GRAVE: return k_port_key_grave;
    case AKEYCODE_MINUS: return k_port_key_minus;
    case AKEYCODE_EQUALS: return k_port_key_equals;
    case AKEYCODE_LEFT_BRACKET: return k_port_key_lbracket;
    case AKEYCODE_RIGHT_BRACKET: return k_port_key_rbracket;
    case AKEYCODE_BACKSLASH: return k_port_key_backslash;
    case AKEYCODE_SEMICOLON: return k_port_key_semicolon;
    case AKEYCODE_APOSTROPHE: return k_port_key_apostrophe;
    case AKEYCODE_COMMA: return k_port_key_comma;
    case AKEYCODE_PERIOD: return k_port_key_period;
    case AKEYCODE_SLASH: return k_port_key_slash;
    default: return k_port_key_none;
    }
}

static int android_guide_key(int32_t key, int32_t meta, unsigned long *character)
{
    *character = 0;
    const int shift = (meta & AMETA_SHIFT_ON) != 0;
    const int ctrl = (meta & AMETA_CTRL_ON) != 0;
    const int caps = (meta & AMETA_CAPS_LOCK_ON) != 0;
    if (ctrl && key == AKEYCODE_V) return GUIDE_KEY_PASTE;
    if (shift && key == AKEYCODE_INSERT) return GUIDE_KEY_PASTE;
    switch (key) {
    case AKEYCODE_DPAD_UP: return GUIDE_KEY_UP;
    case AKEYCODE_DPAD_DOWN: return GUIDE_KEY_DOWN;
    case AKEYCODE_DPAD_LEFT: return GUIDE_KEY_LEFT;
    case AKEYCODE_DPAD_RIGHT: return GUIDE_KEY_RIGHT;
    case AKEYCODE_PAGE_UP: return GUIDE_KEY_PAGE_UP;
    case AKEYCODE_PAGE_DOWN: return GUIDE_KEY_PAGE_DOWN;
    case AKEYCODE_ENTER:
    case AKEYCODE_NUMPAD_ENTER: return GUIDE_KEY_ACCEPT;
    case AKEYCODE_ESCAPE: return GUIDE_KEY_BACK;
    case AKEYCODE_DEL: return GUIDE_KEY_ERASE;
    case AKEYCODE_TAB: return shift ? GUIDE_KEY_PREVIOUS_TAB : GUIDE_KEY_NEXT_TAB;
    case AKEYCODE_MOVE_HOME:
    case AKEYCODE_GRAVE: return GUIDE_KEY_CLOSE;
    case AKEYCODE_SPACE: *character = ' '; return GUIDE_KEY_CHARACTER;
    default: break;
    }
    if (ctrl) return -1;
    if (key >= AKEYCODE_A && key <= AKEYCODE_Z) {
        *character = (unsigned long)((shift ^ caps ? 'A' : 'a') + (key - AKEYCODE_A));
        return GUIDE_KEY_CHARACTER;
    }
    if (key >= AKEYCODE_0 && key <= AKEYCODE_9) {
        static const char shifted[] = ")!@#$%^&*(";
        int idx = key - AKEYCODE_0;
        *character = (unsigned long)(shift ? shifted[idx] : ('0' + idx));
        return GUIDE_KEY_CHARACTER;
    }
    if (key >= AKEYCODE_NUMPAD_0 && key <= AKEYCODE_NUMPAD_9) {
        *character = (unsigned long)('0' + (key - AKEYCODE_NUMPAD_0));
        return GUIDE_KEY_CHARACTER;
    }
    char ch = 0;
    switch (key) {
    case AKEYCODE_MINUS: ch = shift ? '_' : '-'; break;
    case AKEYCODE_EQUALS: ch = shift ? '+' : '='; break;
    case AKEYCODE_LEFT_BRACKET: ch = shift ? '{' : '['; break;
    case AKEYCODE_RIGHT_BRACKET: ch = shift ? '}' : ']'; break;
    case AKEYCODE_BACKSLASH: ch = shift ? '|' : '\\'; break;
    case AKEYCODE_SEMICOLON: ch = shift ? ':' : ';'; break;
    case AKEYCODE_APOSTROPHE: ch = shift ? '"' : '\''; break;
    case AKEYCODE_COMMA: ch = shift ? '<' : ','; break;
    case AKEYCODE_PERIOD: ch = shift ? '>' : '.'; break;
    case AKEYCODE_SLASH: ch = shift ? '?' : '/'; break;
    case AKEYCODE_AT: ch = '@'; break;
    case AKEYCODE_POUND: ch = '#'; break;
    case AKEYCODE_STAR: ch = '*'; break;
    case AKEYCODE_PLUS: ch = '+'; break;
    default: return -1;
    }
    *character = (unsigned long)(unsigned char)ch;
    return GUIDE_KEY_CHARACTER;
}

static int keyboard_event(AInputEvent *event)
{
    const int32_t action = AKeyEvent_getAction(event);
    if (action != AKEY_EVENT_ACTION_DOWN && action != AKEY_EVENT_ACTION_UP)
        return 0;
    const int down = action == AKEY_EVENT_ACTION_DOWN;
    const int repeat = down && AKeyEvent_getRepeatCount(event) > 0;
    const int32_t keycode = AKeyEvent_getKeyCode(event);
    const int pk = port_android_key_code(keycode);
    const int guide = guide_ingame_input();
    if (guide) {
        unsigned long ch = 0;
        const int gkey = android_guide_key(keycode, AKeyEvent_getMetaState(event), &ch);
        if (gkey >= 0)
            guide_ingame_key_action(gkey, ch, !down ? GUIDE_KEY_RELEASED : repeat ? GUIDE_KEY_REPEATED : GUIDE_KEY_PRESSED);
        if (!down && pk != k_port_key_none) {
            port_window_input_lock();
            port_input_key((enum e_port_key)pk, 0);
            port_window_input_unlock();
        }
        return (pk != k_port_key_none || gkey >= 0) ? 1 : 0;
    }
    if (pk == k_port_key_none)
        return 0;
    port_window_input_lock();
    port_input_key((enum e_port_key)pk, down);
    port_window_input_unlock();
    return 1;
}

// Synchronizes Android button bitmask transitions into port_input_mouse_button().
// Returns a guide press button (1=left, 2=middle, 3=right) when `guide` is active, else 0.
static int sync_mouse_buttons_locked(int32_t state, int guide)
{
    static const struct { int32_t mask; enum e_port_mouse_button btn; int guide_btn; } k_map[] = {
        { AMOTION_EVENT_BUTTON_PRIMARY, k_port_mouse_left, 1 },
        { AMOTION_EVENT_BUTTON_SECONDARY, k_port_mouse_right, 3 },
        { AMOTION_EVENT_BUTTON_TERTIARY, k_port_mouse_middle, 2 },
        { AMOTION_EVENT_BUTTON_BACK, k_port_mouse_4, 0 },
        { AMOTION_EVENT_BUTTON_FORWARD, k_port_mouse_5, 0 },
    };
    const int32_t changed = state ^ g_mouse_buttons;
    g_mouse_buttons = state;
    int guide_press = 0;
    for (unsigned i = 0; i < sizeof(k_map) / sizeof(k_map[0]); ++i) {
        if ((changed & k_map[i].mask) == 0)
            continue;
        const int down = (state & k_map[i].mask) != 0;
        if (guide) {
            if (down && k_map[i].guide_btn != 0 && guide_press == 0)
                guide_press = k_map[i].guide_btn;
            if (!down)
                port_input_mouse_button(k_map[i].btn, 0);
        } else {
            port_input_mouse_button(k_map[i].btn, down);
        }
    }
    return guide_press;
}

static int take_scroll_notches_locked(float vscroll)
{
    if (vscroll == 0.0f)
        return 0;
    g_mouse_scroll_accum += vscroll;
    const int notches = (int)g_mouse_scroll_accum;
    g_mouse_scroll_accum -= (float)notches;
    return notches;
}

JNIEXPORT void JNICALL Java_io_github_summers_1aaron_halo3_Halo3GameActivity_nativeCapturedPointer(
    JNIEnv *env, jclass type, jint action, jint button_state, jfloat dx, jfloat dy, jfloat vscroll)
{
    (void)env;
    (void)type;
    if (guide_ingame_input() || !port_input_mouse_capture()) {
        port_window_input_lock();
        sync_mouse_buttons_locked(0, 0);
        port_window_input_unlock();
        port_android_set_pointer_capture(0);
        return;
    }
    port_window_input_lock();
    sync_mouse_buttons_locked((int32_t)button_state, 0);
    if (dx != 0.0f || dy != 0.0f)
        port_input_mouse_raw_motion((double)dx, (double)dy);
    if (action == AMOTION_EVENT_ACTION_SCROLL && vscroll != 0.0f) {
        const int notches = take_scroll_notches_locked(vscroll);
        if (notches != 0)
            port_input_mouse_wheel(notches);
    }
    port_window_input_unlock();
}

static int mouse_event(AInputEvent *event, int is_relative)
{
    const int action = AMotionEvent_getAction(event) & AMOTION_EVENT_ACTION_MASK;
    const int32_t buttons = AMotionEvent_getButtonState(event);
    const float vscroll = action == AMOTION_EVENT_ACTION_SCROLL
                              ? AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_VSCROLL, 0)
                              : 0.0f;

    if (is_relative) {
        double dx = 0.0, dy = 0.0;
        if (action == AMOTION_EVENT_ACTION_MOVE) {
            const size_t hist = AMotionEvent_getHistorySize(event);
            for (size_t i = 0; i < hist; ++i) {
                dx += (double)AMotionEvent_getHistoricalX(event, 0, i);
                dy += (double)AMotionEvent_getHistoricalY(event, 0, i);
            }
            dx += (double)AMotionEvent_getX(event, 0);
            dy += (double)AMotionEvent_getY(event, 0);
        }
        port_window_input_lock();
        sync_mouse_buttons_locked(buttons, 0);
        if (dx != 0.0 || dy != 0.0)
            port_input_mouse_raw_motion(dx, dy);
        if (vscroll != 0.0f) {
            const int notches = take_scroll_notches_locked(vscroll);
            if (notches != 0)
                port_input_mouse_wheel(notches);
        }
        port_window_input_unlock();
        return 1;
    }

    unsigned int width = 0, height = 0;
    port_window_extent(&width, &height, 0);
    const float fx = AMotionEvent_getX(event, 0);
    const float fy = AMotionEvent_getY(event, 0);
    const int x = (int)fx, y = (int)fy;
    const int guide = guide_ingame_input();
    const int capture = !guide && port_input_mouse_capture();

    if (capture) {
        if (action == AMOTION_EVENT_ACTION_DOWN || action == AMOTION_EVENT_ACTION_BUTTON_PRESS ||
            action == AMOTION_EVENT_ACTION_MOVE || action == AMOTION_EVENT_ACTION_HOVER_MOVE)
            port_android_set_pointer_capture(1);
        const float rx = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RELATIVE_X, 0);
        const float ry = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RELATIVE_Y, 0);
        port_window_input_lock();
        sync_mouse_buttons_locked(buttons, 0);
        if (rx != 0.0f || ry != 0.0f) {
            port_input_mouse_raw_motion((double)rx, (double)ry);
        } else if (action == AMOTION_EVENT_ACTION_MOVE || action == AMOTION_EVENT_ACTION_HOVER_MOVE) {
            if (g_mouse_pos_valid)
                port_input_mouse_motion((int)(fx - g_mouse_last_x), (int)(fy - g_mouse_last_y));
            g_mouse_last_x = fx;
            g_mouse_last_y = fy;
            g_mouse_pos_valid = 1;
        } else if (action == AMOTION_EVENT_ACTION_HOVER_ENTER || action == AMOTION_EVENT_ACTION_DOWN) {
            g_mouse_last_x = fx;
            g_mouse_last_y = fy;
            g_mouse_pos_valid = 1;
        } else if (action == AMOTION_EVENT_ACTION_HOVER_EXIT || action == AMOTION_EVENT_ACTION_CANCEL) {
            g_mouse_pos_valid = 0;
        }
        if (vscroll != 0.0f) {
            const int notches = take_scroll_notches_locked(vscroll);
            if (notches != 0)
                port_input_mouse_wheel(notches);
        }
        port_window_input_unlock();
        return 1;
    }

    int guide_press = 0;
    int notches = 0;
    port_window_input_lock();
    g_mouse_pos_valid = 0;
    if (!guide && width && height)
        port_input_mouse_position(x, y, (int)width, (int)height);
    guide_press = sync_mouse_buttons_locked(buttons, guide);
    if (vscroll != 0.0f) {
        notches = take_scroll_notches_locked(vscroll);
        if (!guide && notches != 0)
            port_input_mouse_wheel(notches);
    }
    port_window_input_unlock();

    if (guide && width && height) {
        if (action == AMOTION_EVENT_ACTION_HOVER_MOVE || action == AMOTION_EVENT_ACTION_MOVE ||
            action == AMOTION_EVENT_ACTION_DOWN || action == AMOTION_EVENT_ACTION_BUTTON_PRESS)
            guide_ingame_pointer(GUIDE_POINTER_MOVE, 0, x, y, (int)width, (int)height);
        if (guide_press != 0)
            guide_ingame_pointer(GUIDE_POINTER_PRESS, guide_press, x, y, (int)width, (int)height);
        while (notches != 0) {
            guide_ingame_pointer(GUIDE_POINTER_WHEEL, notches > 0 ? -1 : 1, x, y, (int)width, (int)height);
            notches += notches > 0 ? -1 : 1;
        }
    }
    return 1;
}

void port_android_toggle_guide(void)
{
    if (guide_showing())
        guide_key(GUIDE_KEY_CLOSE, 0);
    else
        guide_button(0);
}

JNIEXPORT void JNICALL Java_io_github_summers_1aaron_halo3_Halo3GameActivity_nativeToggleGuide(
    JNIEnv *env, jclass type)
{
    (void)env;
    (void)type;
    port_android_toggle_guide();
}

int32_t port_android_input(AInputEvent *event)
{
    const int type = AInputEvent_getType(event);
    const int32_t source = AInputEvent_getSource(event);
    // Map Android Back button to toggle the Xbox Guide instead of killing the game.
    if (type == AINPUT_EVENT_TYPE_KEY && AKeyEvent_getKeyCode(event) == AKEYCODE_BACK) {
        if (AKeyEvent_getAction(event) == AKEY_EVENT_ACTION_DOWN && AKeyEvent_getRepeatCount(event) == 0)
            port_android_toggle_guide();
        return 1;
    }
    if ((type == AINPUT_EVENT_TYPE_KEY && ((source & AINPUT_SOURCE_GAMEPAD) == AINPUT_SOURCE_GAMEPAD ||
                                         (source & AINPUT_SOURCE_DPAD) == AINPUT_SOURCE_DPAD)) ||
        (type == AINPUT_EVENT_TYPE_MOTION && (source & AINPUT_SOURCE_JOYSTICK) == AINPUT_SOURCE_JOYSTICK)) {
        if (gamepad_event(event, type))
            return 1;
    }
    if (type == AINPUT_EVENT_TYPE_KEY)
        return keyboard_event(event);
    if (type != AINPUT_EVENT_TYPE_MOTION)
        return 0;
    if ((source & AINPUT_SOURCE_MOUSE_RELATIVE) == AINPUT_SOURCE_MOUSE_RELATIVE)
        return mouse_event(event, 1);
    if ((source & AINPUT_SOURCE_MOUSE) == AINPUT_SOURCE_MOUSE ||
        (source & AINPUT_SOURCE_TOUCHPAD) == AINPUT_SOURCE_TOUCHPAD)
        return mouse_event(event, 0);
    if ((source & AINPUT_SOURCE_TOUCHSCREEN) != AINPUT_SOURCE_TOUCHSCREEN)
        return 0;
    const int action = AMotionEvent_getAction(event) & AMOTION_EVENT_ACTION_MASK;
    if (guide_ingame_input()) {
        unsigned int width = 0, height = 0;
        port_window_extent(&width, &height, 0);
        if (!width || !height)
            return 1;
        const int x = (int)AMotionEvent_getX(event, 0), y = (int)AMotionEvent_getY(event, 0);
        if (action == AMOTION_EVENT_ACTION_DOWN) {
            guide_ingame_pointer(GUIDE_POINTER_MOVE, 0, x, y, (int)width, (int)height);
            guide_ingame_pointer(GUIDE_POINTER_PRESS, 1, x, y, (int)width, (int)height);
        } else if (action == AMOTION_EVENT_ACTION_MOVE) {
            guide_ingame_pointer(GUIDE_POINTER_MOVE, 0, x, y, (int)width, (int)height);
        }
        return 1;
    }
    if (action == AMOTION_EVENT_ACTION_CANCEL || action == AMOTION_EVENT_ACTION_UP) {
        port_window_input_lock();
        port_input_mouse_button(k_port_mouse_left, 0);
        port_window_input_unlock();
        return 1;
    }
    if (port_input_mouse_capture() || (action != AMOTION_EVENT_ACTION_MOVE && action != AMOTION_EVENT_ACTION_DOWN))
        return 0;
    unsigned int width, height;
    port_window_extent(&width, &height, 0);
    if (!width || !height)
        return 0;
    port_window_input_lock();
    port_input_mouse_position((int)AMotionEvent_getX(event, 0), (int)AMotionEvent_getY(event, 0), (int)width, (int)height);
    if (action == AMOTION_EVENT_ACTION_DOWN)
        port_input_mouse_button(k_port_mouse_left, 1);
    port_window_input_unlock();
    return 1;
}

int port_input_hardware_state(unsigned long user, port_input_gamepad *out, int poll)
{
    if (user >= PORT_INPUT_USER_COUNT)
        return 0;
    pthread_mutex_lock(&g_pad_lock);
    port_android_pad *pad = &g_pads[user];
    *out = pad->state;
    if (poll && pad->connected) {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        unsigned long long ms = (unsigned long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
        if (ms - pad->last_poll <= PORT_INPUT_TAP_WINDOW_MS)
            out->buttons |= pad->taps;
        pad->last_poll = ms;
        pad->taps = 0;
    }
    int connected = pad->connected;
    pthread_mutex_unlock(&g_pad_lock);
    return connected;
}

int port_input_hardware_vibration(unsigned long user, unsigned short left, unsigned short right)
{
    (void)left;
    (void)right;
    port_input_gamepad state;
    return port_input_hardware_state(user, &state, 0);
}

void port_input_hardware_shutdown(void)
{
    pthread_mutex_lock(&g_pad_lock);
    for (unsigned i = 0; i < PORT_INPUT_USER_COUNT; i++)
        g_pads[i] = (port_android_pad){0};
    pthread_mutex_unlock(&g_pad_lock);
    port_window_input_lock();
    g_mouse_buttons = 0;
    g_mouse_pos_valid = 0;
    g_mouse_scroll_accum = 0.0f;
    port_window_input_unlock();
}
