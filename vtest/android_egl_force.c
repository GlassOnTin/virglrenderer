/* Force-link EGL and GLES2 on Android.
 * Epoxy uses dlopen("libEGL.so") at runtime, but Android's linker
 * namespace restricts which .so files are visible to dlopen.
 * By directly referencing symbols from libEGL and libGLESv2,
 * the linker includes them as NEEDED, making them available
 * in the process image for epoxy's dispatch. */
#include <EGL/egl.h>
#include <GLES2/gl2.h>

/* Volatile function pointers prevent the linker from optimizing away
 * the references as dead code. */
volatile void *_android_force_egl[] = {
    (void *)eglGetDisplay,
    (void *)eglInitialize,
    (void *)eglCreateContext,
    (void *)eglMakeCurrent,
    (void *)glGetString,
    (void *)glClear,
};
