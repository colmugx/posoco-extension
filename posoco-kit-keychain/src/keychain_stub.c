#include <moonbit.h>

#include <stdint.h>

#define POSOCO_KEYCHAIN_UNSUPPORTED INT32_MIN

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(TARGET_OS_OSX) && TARGET_OS_OSX
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>

// Emit Mach-O linker options only in the macOS object, not in the package manifest.
__asm__(".linker_option \"-framework\", \"CoreFoundation\"");
__asm__(".linker_option \"-framework\", \"Security\"");

static OSStatus user_default_keychain(SecKeychainRef *keychain) {
    // This is the file-based Keychain for CLI hosts, not the system domain.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus status = SecKeychainCopyDomainDefault(kSecPreferencesDomainUser, keychain);
#pragma clang diagnostic pop
    if (status == errSecSuccess && *keychain == NULL) {
        return errSecNoDefaultKeychain;
    }
    return status;
}

static CFMutableDictionaryRef dictionary(void) {
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                     &kCFTypeDictionaryValueCallBacks);
}

static CFStringRef text(moonbit_string_t value) {
    // A leading U+FEFF is part of the identifier, not a byte-order mark.
    return CFStringCreateWithCharacters(NULL, value, Moonbit_array_length(value));
}

static CFMutableDictionaryRef item_key(CFStringRef service, CFStringRef account) {
    CFMutableDictionaryRef item = dictionary();
    if (item != NULL) {
        CFDictionarySetValue(item, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(item, kSecAttrService, service);
        CFDictionarySetValue(item, kSecAttrAccount, account);
    }
    return item;
}

static OSStatus scope_query(CFMutableDictionaryRef query, SecKeychainRef keychain) {
    if (keychain == NULL) {
        return errSecNoDefaultKeychain;
    }
    // kSecUseKeychain scopes adds only; searches must never use the ambient list.
    const void *targets[] = { keychain };
    CFArrayRef search = CFArrayCreate(NULL, targets, 1, &kCFTypeArrayCallBacks);
    if (search == NULL) {
        return errSecAllocate;
    }
    CFDictionarySetValue(query, kSecMatchSearchList, search);
    CFRelease(search);
    return errSecSuccess;
}

static OSStatus read_item(SecKeychainRef keychain, CFStringRef service,
                          CFStringRef account, CFDataRef *data) {
    CFMutableDictionaryRef query = item_key(service, account);
    if (query == NULL) {
        return errSecAllocate;
    }

    OSStatus status = scope_query(query, keychain);
    if (status == errSecSuccess) {
        CFTypeRef result = NULL;
        CFDictionarySetValue(query, kSecReturnData, kCFBooleanTrue);
        CFDictionarySetValue(query, kSecMatchLimit, kSecMatchLimitOne);
        status = SecItemCopyMatching(query, &result);
        if (status == errSecSuccess) {
            if (result != NULL && CFGetTypeID(result) == CFDataGetTypeID()) {
                *data = (CFDataRef)result;
                result = NULL;
            } else {
                status = errSecDecode;
            }
        }
        if (result != NULL) {
            CFRelease(result);
        }
    }
    CFRelease(query);
    return status;
}

static OSStatus write_item(SecKeychainRef keychain, CFStringRef service,
                           CFStringRef account, CFDataRef data,
                           CFStringRef label, CFStringRef comment) {
    if (keychain == NULL) {
        return errSecNoDefaultKeychain;
    }
    CFMutableDictionaryRef add = item_key(service, account);
    if (add == NULL) {
        return errSecAllocate;
    }
    CFMutableDictionaryRef updates = NULL;
    CFMutableDictionaryRef query = NULL;
    CFStringRef default_label = NULL;
    OSStatus status = errSecAllocate;

    if (label == NULL) {
        default_label = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@: %@"), service, account);
        if (default_label == NULL) {
            goto cleanup;
        }
    }
    CFDictionarySetValue(add, kSecUseKeychain, keychain);
    CFDictionarySetValue(add, kSecValueData, data);
    CFDictionarySetValue(add, kSecAttrLabel, label != NULL ? label : default_label);
    if (comment != NULL) {
        CFDictionarySetValue(add, kSecAttrComment, comment);
    }
    status = SecItemAdd(add, NULL);
    if (status != errSecDuplicateItem) {
        goto cleanup;
    }

    query = item_key(service, account);
    updates = dictionary();
    if (query == NULL || updates == NULL) {
        status = errSecAllocate;
        goto cleanup;
    }
    status = scope_query(query, keychain);
    if (status != errSecSuccess) {
        goto cleanup;
    }
    CFDictionarySetValue(updates, kSecValueData, data);
    if (label != NULL) {
        CFDictionarySetValue(updates, kSecAttrLabel, label);
    }
    if (comment != NULL) {
        CFDictionarySetValue(updates, kSecAttrComment, comment);
    }
    status = SecItemUpdate(query, updates);
    if (status == errSecItemNotFound) {
        // A concurrent deletion can race the failed add. Retry only once.
        status = SecItemAdd(add, NULL);
    }

cleanup:
    if (default_label != NULL) CFRelease(default_label);
    if (updates != NULL) CFRelease(updates);
    if (query != NULL) CFRelease(query);
    CFRelease(add);
    return status;
}

static OSStatus delete_item(SecKeychainRef keychain, CFStringRef service,
                            CFStringRef account) {
    CFMutableDictionaryRef query = item_key(service, account);
    if (query == NULL) {
        return errSecAllocate;
    }
    OSStatus status = scope_query(query, keychain);
    if (status == errSecSuccess) {
        status = SecItemDelete(query);
    }
    CFRelease(query);
    return status;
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
    *status = read_item(keychain, svc, acct, &data);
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
        status = write_item(keychain, svc, acct, data, name, note);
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
    OSStatus status = svc != NULL && acct != NULL ? delete_item(keychain, svc, acct) : errSecAllocate;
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
    *status = user_default_keychain(&keychain);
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
    OSStatus status = user_default_keychain(&keychain);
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
    OSStatus status = user_default_keychain(&keychain);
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
