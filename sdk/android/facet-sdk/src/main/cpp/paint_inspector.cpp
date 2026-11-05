#include <jni.h>
#include <jvmti.h>
#include <cstring>

namespace {
jfieldID overlay_field = nullptr;
jfieldID decor_menu_field = nullptr;
jfieldID decor_fallback_field = nullptr;
jfieldID fallback_drawable_field = nullptr;
jfieldID attach_field = nullptr;
jfieldID root_field = nullptr;
jfieldID receiver_field = nullptr;
jfieldID channel_field = nullptr;
jmethodID channel_name = nullptr;
jfieldID listener_info_field = nullptr;
jfieldID touch_listener_field = nullptr;

jfieldID find_field(jvmtiEnv* tooling, JNIEnv* env, const char* cls, const char* target, const char* type) {
    jclass owner = env->FindClass(cls);
    if (owner == nullptr) { env->ExceptionClear(); return nullptr; }
    jint count = 0;
    jfieldID* fields = nullptr;
    jfieldID result = nullptr;
    if (tooling->GetClassFields(owner, &count, &fields) == JVMTI_ERROR_NONE) {
        for (jint i = 0; i < count; ++i) {
            char* name = nullptr;
            char* signature = nullptr;
            if (tooling->GetFieldName(owner, fields[i], &name, &signature, nullptr) == JVMTI_ERROR_NONE &&
                name != nullptr && signature != nullptr && std::strcmp(name, target) == 0 && std::strcmp(signature, type) == 0) result = fields[i];
            if (name != nullptr) tooling->Deallocate(reinterpret_cast<unsigned char*>(name));
            if (signature != nullptr) tooling->Deallocate(reinterpret_cast<unsigned char*>(signature));
            if (result != nullptr) break;
        }
        tooling->Deallocate(reinterpret_cast<unsigned char*>(fields));
    }
    env->DeleteLocalRef(owner);
    return result;
}
}

// Debug.attachJvmtiAgent enforces Android's debuggable-app boundary. No events,
// breakpoints, retransformation, setters or hidden-API policy changes are used.
extern "C" JNIEXPORT jint JNICALL Agent_OnAttach(JavaVM* vm, char*, void*) {
    jvmtiEnv* tooling = nullptr;
    JNIEnv* env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void**>(&tooling), JVMTI_VERSION_1_2) != JNI_OK ||
        vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    overlay_field = find_field(tooling, env, "android/view/View", "mOverlay", "Landroid/view/ViewOverlay;");
    decor_menu_field = find_field(tooling, env, "com/android/internal/policy/DecorView", "mMenuBackground", "Landroid/graphics/drawable/Drawable;");
    decor_fallback_field = find_field(tooling, env, "com/android/internal/policy/DecorView", "mBackgroundFallback", "Lcom/android/internal/widget/BackgroundFallback;");
    fallback_drawable_field = find_field(tooling, env, "com/android/internal/widget/BackgroundFallback", "mBackgroundFallback", "Landroid/graphics/drawable/Drawable;");
    attach_field = find_field(tooling, env, "android/view/View", "mAttachInfo", "Landroid/view/View$AttachInfo;");
    listener_info_field = find_field(tooling, env, "android/view/View", "mListenerInfo", "Landroid/view/View$ListenerInfo;");
    touch_listener_field = find_field(tooling, env, "android/view/View$ListenerInfo", "mOnTouchListener", "Landroid/view/View$OnTouchListener;");
    root_field = find_field(tooling, env, "android/view/View$AttachInfo", "mViewRootImpl", "Landroid/view/ViewRootImpl;");
    receiver_field = find_field(tooling, env, "android/view/ViewRootImpl", "mInputEventReceiver", "Landroid/view/ViewRootImpl$WindowInputEventReceiver;");
    channel_field = find_field(tooling, env, "android/view/InputEventReceiver", "mInputChannel", "Landroid/view/InputChannel;");
    jclass channel_class = env->FindClass("android/view/InputChannel");
    if (channel_class != nullptr) {
        jint count = 0;
        jmethodID* methods = nullptr;
        if (tooling->GetClassMethods(channel_class, &count, &methods) == JVMTI_ERROR_NONE) {
            for (jint i = 0; i < count; ++i) {
                char* name = nullptr;
                char* signature = nullptr;
                if (tooling->GetMethodName(methods[i], &name, &signature, nullptr) == JVMTI_ERROR_NONE &&
                    name != nullptr && signature != nullptr && std::strcmp(name, "getName") == 0 &&
                    std::strcmp(signature, "()Ljava/lang/String;") == 0) channel_name = methods[i];
                if (name != nullptr) tooling->Deallocate(reinterpret_cast<unsigned char*>(name));
                if (signature != nullptr) tooling->Deallocate(reinterpret_cast<unsigned char*>(signature));
            }
            tooling->Deallocate(reinterpret_cast<unsigned char*>(methods));
        }
        env->DeleteLocalRef(channel_class);
    } else env->ExceptionClear();
    // Field IDs remain valid JNI IDs until their declaring class is unloaded.
    tooling->DisposeEnvironment();
    return overlay_field != nullptr ? JNI_OK : JNI_ERR;
}

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM*, void*) { return JNI_VERSION_1_6; }

extern "C" JNIEXPORT jint JNICALL
Java_com_facet_sdk_paint_AndroidPaintInspector_nativeTouchListenerState(JNIEnv* env, jclass, jobject view) {
    if (listener_info_field == nullptr || touch_listener_field == nullptr || view == nullptr) return 0;
    jobject info = env->GetObjectField(view, listener_info_field);
    jobject listener = info == nullptr ? nullptr : env->GetObjectField(info, touch_listener_field);
    jint state = listener == nullptr ? 1 : 2;
    if (env->ExceptionCheck()) { env->ExceptionClear(); state = 0; }
    if (listener != nullptr) env->DeleteLocalRef(listener);
    if (info != nullptr) env->DeleteLocalRef(info);
    return state;
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_facet_sdk_paint_AndroidPaintInspector_nativeWindowChannelName(JNIEnv* env, jclass, jobject view) {
    if (attach_field == nullptr || root_field == nullptr || receiver_field == nullptr ||
        channel_field == nullptr || channel_name == nullptr || view == nullptr) return nullptr;
    jobject attach = env->GetObjectField(view, attach_field);
    jobject root = attach == nullptr ? nullptr : env->GetObjectField(attach, root_field);
    jobject receiver = root == nullptr ? nullptr : env->GetObjectField(root, receiver_field);
    jobject channel = receiver == nullptr ? nullptr : env->GetObjectField(receiver, channel_field);
    auto name = channel == nullptr ? nullptr : static_cast<jstring>(env->CallObjectMethod(channel, channel_name));
    if (env->ExceptionCheck()) { env->ExceptionClear(); name = nullptr; }
    if (channel != nullptr) env->DeleteLocalRef(channel);
    if (receiver != nullptr) env->DeleteLocalRef(receiver);
    if (root != nullptr) env->DeleteLocalRef(root);
    if (attach != nullptr) env->DeleteLocalRef(attach);
    return name;
}

extern "C" JNIEXPORT jint JNICALL
Java_com_facet_sdk_paint_AndroidPaintInspector_nativeOverlayState(JNIEnv* env, jclass, jobject view) {
    if (overlay_field == nullptr || view == nullptr) return 0;
    jobject overlay = env->GetObjectField(view, overlay_field);
    if (env->ExceptionCheck()) { env->ExceptionClear(); return 0; }
    const jint state = overlay == nullptr ? 1 : 2;
    if (overlay != nullptr) env->DeleteLocalRef(overlay);
    return state;
}

extern "C" JNIEXPORT jobjectArray JNICALL
Java_com_facet_sdk_paint_AndroidPaintInspector_nativeDecorDrawables(JNIEnv* env, jclass, jobject view) {
    if (decor_menu_field == nullptr || decor_fallback_field == nullptr || fallback_drawable_field == nullptr || view == nullptr) return nullptr;
    jclass owner = env->FindClass("com/android/internal/policy/DecorView");
    if (owner == nullptr) { env->ExceptionClear(); return nullptr; }
    const bool valid_owner = env->IsInstanceOf(view, owner);
    env->DeleteLocalRef(owner);
    if (!valid_owner) return nullptr;
    jobject menu = env->GetObjectField(view, decor_menu_field);
    jobject fallback = env->GetObjectField(view, decor_fallback_field);
    jobject drawable = fallback == nullptr ? nullptr : env->GetObjectField(fallback, fallback_drawable_field);
    if (env->ExceptionCheck()) { env->ExceptionClear(); return nullptr; }
    jclass type = env->FindClass("android/graphics/drawable/Drawable");
    if (type == nullptr) { env->ExceptionClear(); return nullptr; }
    jobjectArray result = env->NewObjectArray(2, type, nullptr);
    if (result != nullptr) {
        env->SetObjectArrayElement(result, 0, menu);
        env->SetObjectArrayElement(result, 1, drawable);
    }
    if (menu != nullptr) env->DeleteLocalRef(menu);
    if (fallback != nullptr) env->DeleteLocalRef(fallback);
    if (drawable != nullptr) env->DeleteLocalRef(drawable);
    env->DeleteLocalRef(type);
    return result;
}
