#include <jni.h>
#include <stdint.h>
#include <stdlib.h>

#include "pbkdf2_sha256.h"

static void zero_bytes(void *ptr, size_t len) {
    if (ptr == NULL || len == 0) return;
    volatile uint8_t *p = (volatile uint8_t *)ptr;
    while (len--) *p++ = 0;
}

JNIEXPORT jboolean JNICALL
Java_com_mossapps_locker_MainActivity_nativePbkdf2SelfTest(
        JNIEnv *env, jobject thiz) {
    (void)env;
    (void)thiz;
    return latch_pbkdf2_selftest() == 0 ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jbyteArray JNICALL
Java_com_mossapps_locker_MainActivity_nativePbkdf2(
        JNIEnv *env, jobject thiz, jbyteArray password_array,
        jbyteArray salt_array, jint iterations, jint key_length) {
    (void)thiz;
    if (password_array == NULL || salt_array == NULL || iterations <= 0 ||
        key_length <= 0) {
        return NULL;
    }

    jsize password_len = (*env)->GetArrayLength(env, password_array);
    jsize salt_len = (*env)->GetArrayLength(env, salt_array);
    if (password_len < 0 || salt_len < 0) return NULL;

    uint8_t *password = NULL;
    uint8_t *salt = NULL;
    uint8_t *derived = NULL;
    jbyteArray result = NULL;

    if (password_len > 0) {
        password = (uint8_t *)malloc((size_t)password_len);
        if (password == NULL) goto done;
    }
    if (salt_len > 0) {
        salt = (uint8_t *)malloc((size_t)salt_len);
        if (salt == NULL) goto done;
    }
    derived = (uint8_t *)malloc((size_t)key_length);
    if (derived == NULL) goto done;

    if (password_len > 0) {
        (*env)->GetByteArrayRegion(env, password_array, 0, password_len,
                                   (jbyte *)password);
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
            goto done;
        }
    }
    if (salt_len > 0) {
        (*env)->GetByteArrayRegion(env, salt_array, 0, salt_len, (jbyte *)salt);
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
            goto done;
        }
    }

    if (latch_pbkdf2_hmac_sha256(password, (size_t)password_len, salt,
                                 (size_t)salt_len, (uint32_t)iterations,
                                 (uint32_t)key_length, derived) != 0) {
        goto done;
    }

    result = (*env)->NewByteArray(env, key_length);
    if (result == NULL) goto done;
    (*env)->SetByteArrayRegion(env, result, 0, key_length,
                               (const jbyte *)derived);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, result);
        result = NULL;
    }

done:
    if (derived != NULL) {
        zero_bytes(derived, (size_t)key_length);
        free(derived);
    }
    if (salt != NULL) {
        zero_bytes(salt, (size_t)salt_len);
        free(salt);
    }
    if (password != NULL) {
        zero_bytes(password, (size_t)password_len);
        free(password);
    }
    return result;
}
