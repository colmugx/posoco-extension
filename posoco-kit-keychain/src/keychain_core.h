// Security.framework item operations shared by the MoonBit stub and the
// cetas-js Node-API addon. Header-only on purpose: both consumers compile it
// into their own translation unit, so neither package needs a new build rule.
//
// Callers own every CFString/CFData they pass in and out; this layer only
// builds queries, scopes them to one file-based Keychain, and reports the
// raw OSStatus.

#ifndef POSOCO_KEYCHAIN_CORE_H
#define POSOCO_KEYCHAIN_CORE_H

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(TARGET_OS_OSX) && TARGET_OS_OSX

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>

static OSStatus posoco_kc_user_default_keychain(SecKeychainRef *keychain) {
    // The file-based login Keychain for CLI hosts, never the system domain.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus status = SecKeychainCopyDomainDefault(kSecPreferencesDomainUser, keychain);
#pragma clang diagnostic pop
    if (status == errSecSuccess && *keychain == NULL) {
        return errSecNoDefaultKeychain;
    }
    return status;
}

static CFMutableDictionaryRef posoco_kc_dictionary(void) {
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                     &kCFTypeDictionaryValueCallBacks);
}

static CFMutableDictionaryRef posoco_kc_item_key(CFStringRef service,
                                                 CFStringRef account) {
    CFMutableDictionaryRef item = posoco_kc_dictionary();
    if (item != NULL) {
        CFDictionarySetValue(item, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(item, kSecAttrService, service);
        CFDictionarySetValue(item, kSecAttrAccount, account);
    }
    return item;
}

static OSStatus posoco_kc_scope_query(CFMutableDictionaryRef query,
                                      SecKeychainRef keychain) {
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

// Returns errSecItemNotFound when the item does not exist. On success the
// caller owns *data.
static OSStatus posoco_kc_read_item(SecKeychainRef keychain, CFStringRef service,
                                    CFStringRef account, CFDataRef *data) {
    CFMutableDictionaryRef query = posoco_kc_item_key(service, account);
    if (query == NULL) {
        return errSecAllocate;
    }

    OSStatus status = posoco_kc_scope_query(query, keychain);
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

static OSStatus posoco_kc_write_item(SecKeychainRef keychain, CFStringRef service,
                                     CFStringRef account, CFDataRef data,
                                     CFStringRef label, CFStringRef comment) {
    if (keychain == NULL) {
        return errSecNoDefaultKeychain;
    }
    CFMutableDictionaryRef add = posoco_kc_item_key(service, account);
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

    query = posoco_kc_item_key(service, account);
    updates = posoco_kc_dictionary();
    if (query == NULL || updates == NULL) {
        status = errSecAllocate;
        goto cleanup;
    }
    status = posoco_kc_scope_query(query, keychain);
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

static OSStatus posoco_kc_delete_item(SecKeychainRef keychain, CFStringRef service,
                                      CFStringRef account) {
    CFMutableDictionaryRef query = posoco_kc_item_key(service, account);
    if (query == NULL) {
        return errSecAllocate;
    }
    OSStatus status = posoco_kc_scope_query(query, keychain);
    if (status == errSecSuccess) {
        status = SecItemDelete(query);
    }
    CFRelease(query);
    return status;
}

#endif // TARGET_OS_OSX

#endif // POSOCO_KEYCHAIN_CORE_H
