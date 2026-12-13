/*
 * hd_port.h — Cross-platform portability shims for MSVC (Windows) and POSIX (macOS/Linux).
 * Provides once-init, rwlock, thread-local storage with destructor, atomic fetch-add,
 * trailing-zero count, 16-byte stack alignment, and M_PI without requiring <pthread.h>
 * or GCC-only builtins on Windows cl.exe.
 */

#ifndef HOLODISC_PORT_H
#define HOLODISC_PORT_H

#ifndef _USE_MATH_DEFINES
#define _USE_MATH_DEFINES
#endif

#include <math.h>
#include <stddef.h>
#include <stdint.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* =========================================================================
 * Compiler intrinsics & alignment
 * ========================================================================= */

#if defined(_MSC_VER)
#include <intrin.h>
#define HD_ALIGN16_ARRAY(type, name, count) __declspec(align(16)) type name[count]
#ifndef __restrict
#define __restrict __restrict
#endif

static __inline int hd_ctz32(uint32_t x) {
    unsigned long idx = 0;
    if (_BitScanForward(&idx, (unsigned long)x)) {
        return (int)idx;
    }
    return 32;
}
#else
#define HD_ALIGN16_ARRAY(type, name, count) type name[count] __attribute__((aligned(16)))

static inline int hd_ctz32(uint32_t x) {
    return __builtin_ctz(x);
}
#endif

/* =========================================================================
 * Threading primitives (Windows Win32 API vs POSIX pthread)
 * ========================================================================= */

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

typedef INIT_ONCE hd_once_t;
#define HD_ONCE_INIT INIT_ONCE_STATIC_INIT

static __inline BOOL CALLBACK hd_win_once_trampoline(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    void (*fn)(void) = (void (*)(void))param;
    (void)once;
    (void)ctx;
    fn();
    return TRUE;
}

static __inline void hd_call_once(hd_once_t *once, void (*fn)(void)) {
    InitOnceExecuteOnce(once, hd_win_once_trampoline, (PVOID)fn, NULL);
}

typedef SRWLOCK hd_rwlock_t;
#define HD_RWLOCK_INIT SRWLOCK_INIT

static __inline void hd_rwlock_init(hd_rwlock_t *lock) {
    InitializeSRWLock(lock);
}
static __inline void hd_rwlock_rdlock(hd_rwlock_t *lock) {
    AcquireSRWLockShared(lock);
}
static __inline void hd_rwlock_rdunlock(hd_rwlock_t *lock) {
    ReleaseSRWLockShared(lock);
}
static __inline void hd_rwlock_wrlock(hd_rwlock_t *lock) {
    AcquireSRWLockExclusive(lock);
}
static __inline void hd_rwlock_wrunlock(hd_rwlock_t *lock) {
    ReleaseSRWLockExclusive(lock);
}

typedef DWORD hd_tls_key_t;

static __inline void hd_tls_key_create(hd_tls_key_t *key, void (WINAPI *dtor)(void *)) {
    *key = FlsAlloc((PFLS_CALLBACK_FUNCTION)dtor);
}
static __inline void *hd_tls_get(hd_tls_key_t key) {
    return FlsGetValue(key);
}
static __inline void hd_tls_set(hd_tls_key_t key, void *val) {
    FlsSetValue(key, val);
}
#define HD_TLS_DTOR_CALLCONV WINAPI

static __inline int32_t hd_atomic_fetch_add_i32(int32_t *ptr, int32_t delta) {
    return (int32_t)InterlockedExchangeAdd((volatile LONG *)ptr, (LONG)delta);
}

#else /* POSIX */

#include <pthread.h>

typedef pthread_once_t hd_once_t;
#define HD_ONCE_INIT PTHREAD_ONCE_INIT

static inline void hd_call_once(hd_once_t *once, void (*fn)(void)) {
    pthread_once(once, fn);
}

typedef pthread_rwlock_t hd_rwlock_t;
#define HD_RWLOCK_INIT PTHREAD_RWLOCK_INITIALIZER

static inline void hd_rwlock_init(hd_rwlock_t *lock) {
    pthread_rwlock_init(lock, NULL);
}
static inline void hd_rwlock_rdlock(hd_rwlock_t *lock) {
    pthread_rwlock_rdlock(lock);
}
static inline void hd_rwlock_rdunlock(hd_rwlock_t *lock) {
    pthread_rwlock_unlock(lock);
}
static inline void hd_rwlock_wrlock(hd_rwlock_t *lock) {
    pthread_rwlock_wrlock(lock);
}
static inline void hd_rwlock_wrunlock(hd_rwlock_t *lock) {
    pthread_rwlock_unlock(lock);
}

typedef pthread_key_t hd_tls_key_t;

static inline void hd_tls_key_create(hd_tls_key_t *key, void (*dtor)(void *)) {
    pthread_key_create(key, dtor);
}
static inline void *hd_tls_get(hd_tls_key_t key) {
    return pthread_getspecific(key);
}
static inline void hd_tls_set(hd_tls_key_t key, void *val) {
    pthread_setspecific(key, val);
}
#define HD_TLS_DTOR_CALLCONV

static inline int32_t hd_atomic_fetch_add_i32(int32_t *ptr, int32_t delta) {
    return __atomic_fetch_add(ptr, delta, __ATOMIC_RELAXED);
}

#endif /* _WIN32 */

#endif /* HOLODISC_PORT_H */
