#include <moonbit.h>

#include <stdint.h>

#define POSOCO_KEYCHAIN_UNSUPPORTED INT32_MIN

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(TARGET_OS_OSX) && TARGET_OS_OSX
#include "keychain_core.h"

// Emit Mach-O linker options only in the macOS object, not in the package manifest.
__asm__(".linker_option \"-framework\", \"CoreFoundation\"");
__asm__(".linker_option \"-framework\", \"Security\"");

static CFStringRef text(moonbit_string_t value) {
    // A leading U+FEFF is part of the identifier, not a byte-order mark.
    return CFStringCreateWithCharacters(NULL, value, Moonbit_array_length(value));
}

static moonbit_bytes_t read_from_keychain(
    SecKeychainRef keychain, moonbit_string_t service, moonbit_string_t account,
    int32_t *status
) {
    CFStringRef svc = text(service);
    CFStringRef acct = text(account);
    CFDataRef data = NULL;
    moonbit_bytes_t result = NULL;

    if (svc == NULL || acct == NULL) {
        *status = errSecAllocate;
        goto cleanup;
    }
    *status = posoco_kc_read_item(keychain, svc, acct, &data);
    if (*status == errSecSuccess) {
        CFIndex count = CFDataGetLength(data);
        if (count < 0 || count > INT32_MAX) {
            *status = errSecDecode;
        } else {
            result = moonbit_make_bytes_raw((int32_t)count);
            if (count > 0) {
                CFDataGetBytes(data, CFRangeMake(0, count), result);
            }
        }
    }

cleanup:
    if (data != NULL) CFRelease(data);
    if (svc != NULL) CFRelease(svc);
    if (acct != NULL) CFRelease(acct);
    return result != NULL ? result : moonbit_make_bytes(0, 0);
}

static OSStatus write_to_keychain(
    SecKeychainRef keychain, moonbit_string_t service, moonbit_string_t account,
    moonbit_bytes_t value, moonbit_string_t label, moonbit_string_t comment,
    int32_t metadata
) {
    CFStringRef svc = text(service);
    CFStringRef acct = text(account);
    CFDataRef data = CFDataCreate(NULL, value, Moonbit_array_length(value));
    CFStringRef name = (metadata & 1) != 0 ? text(label) : NULL;
    CFStringRef note = (metadata & 2) != 0 ? text(comment) : NULL;
    OSStatus status;
    if (svc == NULL || acct == NULL || data == NULL ||
        ((metadata & 1) != 0 && name == NULL) || ((metadata & 2) != 0 && note == NULL)) {
        status = errSecAllocate;
    } else {
        status = posoco_kc_write_item(keychain, svc, acct, data, name, note);
    }

    if (data != NULL) CFRelease(data);
    if (note != NULL) CFRelease(note);
    if (name != NULL) CFRelease(name);
    if (svc != NULL) CFRelease(svc);
    if (acct != NULL) CFRelease(acct);
    return status;
}

static OSStatus delete_from_keychain(SecKeychainRef keychain, moonbit_string_t service,
                                     moonbit_string_t account) {
    CFStringRef svc = text(service);
    CFStringRef acct = text(account);
    OSStatus status = svc != NULL && acct != NULL ? posoco_kc_delete_item(keychain, svc, acct) : errSecAllocate;
    if (svc != NULL) CFRelease(svc);
    if (acct != NULL) CFRelease(acct);
    return status;
}

MOONBIT_FFI_EXPORT int32_t posoco_keychain_supported(void) {
    return 1;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t posoco_keychain_read(
    moonbit_string_t service, moonbit_string_t account, int32_t *status
) {
    SecKeychainRef keychain = NULL;
    *status = posoco_kc_user_default_keychain(&keychain);
    moonbit_bytes_t result = *status == errSecSuccess
        ? read_from_keychain(keychain, service, account, status)
        : moonbit_make_bytes(0, 0);
    if (keychain != NULL) CFRelease(keychain);
    return result;
}

MOONBIT_FFI_EXPORT int32_t posoco_keychain_write(
    moonbit_string_t service, moonbit_string_t account, moonbit_bytes_t value,
    moonbit_string_t label, moonbit_string_t comment, int32_t metadata
) {
    SecKeychainRef keychain = NULL;
    OSStatus status = posoco_kc_user_default_keychain(&keychain);
    if (status == errSecSuccess) {
        status = write_to_keychain(keychain, service, account, value, label, comment, metadata);
    }
    if (keychain != NULL) CFRelease(keychain);
    return status;
}

MOONBIT_FFI_EXPORT int32_t posoco_keychain_delete(
    moonbit_string_t service, moonbit_string_t account
) {
    SecKeychainRef keychain = NULL;
    OSStatus status = posoco_kc_user_default_keychain(&keychain);
    if (status == errSecSuccess) {
        status = delete_from_keychain(keychain, service, account);
    }
    if (keychain != NULL) CFRelease(keychain);
    return status;
}

#else

MOONBIT_FFI_EXPORT int32_t posoco_keychain_supported(void) {
    return 0;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t posoco_keychain_read(
    moonbit_string_t service, moonbit_string_t account, int32_t *status
) {
    (void)service;
    (void)account;
    *status = POSOCO_KEYCHAIN_UNSUPPORTED;
    return moonbit_make_bytes(0, 0);
}

MOONBIT_FFI_EXPORT int32_t posoco_keychain_write(
    moonbit_string_t service, moonbit_string_t account, moonbit_bytes_t value,
    moonbit_string_t label, moonbit_string_t comment, int32_t metadata
) {
    (void)service;
    (void)account;
    (void)value;
    (void)label;
    (void)comment;
    (void)metadata;
    return POSOCO_KEYCHAIN_UNSUPPORTED;
}

MOONBIT_FFI_EXPORT int32_t posoco_keychain_delete(moonbit_string_t service,
                                                 moonbit_string_t account) {
    (void)service;
    (void)account;
    return POSOCO_KEYCHAIN_UNSUPPORTED;
}

#endif
