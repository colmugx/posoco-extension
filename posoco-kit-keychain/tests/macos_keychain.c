#define _DARWIN_C_SOURCE
#include "../src/keychain_stub.c"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int failures;

static int expect_status(const char *operation, OSStatus actual, OSStatus expected) {
    if (actual == expected) return 1;
    fprintf(stderr, "%s: OSStatus %d (expected %d)\n", operation, (int)actual, (int)expected);
    failures++;
    return 0;
}

static int expect_absent(SecKeychainRef keychain, moonbit_string_t service,
                         moonbit_string_t account) {
    int32_t status;
    moonbit_bytes_t value = read_from_keychain(keychain, service, account, &status);
    moonbit_decref(value);
    return expect_status("absent read", status, errSecItemNotFound);
}

static void expect_value(SecKeychainRef keychain, moonbit_string_t service,
                         moonbit_string_t account, moonbit_bytes_t expected) {
    int32_t status;
    moonbit_bytes_t value = read_from_keychain(keychain, service, account, &status);
    if (expect_status("read", status, errSecSuccess) &&
        (Moonbit_array_length(value) != Moonbit_array_length(expected) ||
         memcmp(value, expected, (size_t)Moonbit_array_length(expected)) != 0)) {
        fputs("read: bytes did not match the fixture\n", stderr);
        failures++;
    }
    moonbit_decref(value);
}

static int metadata_matches(CFStringRef actual, CFStringRef expected) {
    // The file-based shim can omit an attribute that was explicitly cleared.
    return actual == NULL ? CFStringGetLength(expected) == 0 : CFEqual(actual, expected);
}

static void expect_metadata(SecKeychainRef keychain, CFStringRef service, CFStringRef account,
                            CFStringRef label, CFStringRef comment) {
    CFMutableDictionaryRef query = item_key(service, account);
    CFTypeRef result = NULL;
    if (query == NULL) {
        fputs("allocate metadata query\n", stderr);
        failures++;
        return;
    }
    if (expect_status("scope metadata query", scope_query(query, keychain), errSecSuccess)) {
        CFDictionarySetValue(query, kSecReturnAttributes, kCFBooleanTrue);
        CFDictionarySetValue(query, kSecMatchLimit, kSecMatchLimitOne);
        if (expect_status("read metadata", SecItemCopyMatching(query, &result), errSecSuccess)) {
            if (result == NULL || CFGetTypeID(result) != CFDictionaryGetTypeID()) {
                fputs("read metadata: expected an attribute dictionary\n", stderr);
                failures++;
            } else {
                CFStringRef actual_label = CFDictionaryGetValue(result, kSecAttrLabel);
                CFStringRef actual_comment = CFDictionaryGetValue(result, kSecAttrComment);
                if (!metadata_matches(actual_label, label)) {
                    fputs("label did not match the fixture\n", stderr);
                    failures++;
                }
                if (!metadata_matches(actual_comment, comment)) {
                    fputs("comment did not match the fixture\n", stderr);
                    failures++;
                }
            }
        }
    }
    if (result != NULL) CFRelease(result);
    CFRelease(query);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static OSStatus create_fixture(const char *path, SecKeychainRef *out) {
    const char password[] = "test-keychain-only";
    return SecKeychainCreate(path, sizeof(password) - 1, password, false, NULL, out);
}

static void remove_fixture(SecKeychainRef keychain, const char *path) {
    if (keychain == NULL) return;
    if (!expect_status("delete temporary Keychain", SecKeychainDelete(keychain), errSecSuccess)) {
        fprintf(stderr, "temporary Keychain cleanup failed for %s\n", path);
    }
    CFRelease(keychain);
}

static int snapshot_settings(SecKeychainRef *keychain, CFArrayRef *search) {
    OSStatus status = SecKeychainCopyDomainDefault(kSecPreferencesDomainUser, keychain);
    if (status != errSecNoDefaultKeychain &&
        !expect_status("snapshot default Keychain setting", status, errSecSuccess)) return 0;
    return expect_status("snapshot search-list setting",
                         SecKeychainCopyDomainSearchList(kSecPreferencesDomainUser, search),
                         errSecSuccess);
}
#pragma clang diagnostic pop

static int settings_equal(CFTypeRef a, CFTypeRef b) {
    return a == b || (a != NULL && b != NULL && CFEqual(a, b));
}

static moonbit_string_t to_moonbit_string(CFStringRef string) {
    CFIndex length = CFStringGetLength(string);
    moonbit_string_t units = moonbit_make_string_raw((int32_t)length);
    if (length > 0) CFStringGetCharacters(string, CFRangeMake(0, length), units);
    return units;
}

static void exercise_fixtures(SecKeychainRef first, SecKeychainRef second) {
    const CFStringRef service = CFSTR("posoco-keychain-fixture-应用-🔐");
    const CFStringRef account = CFSTR("账户");
    const CFStringRef label = CFSTR("explicit label");
    const CFStringRef comment = CFSTR("fixture metadata");
    const CFStringRef default_label = CFSTR("posoco-keychain-fixture-应用-🔐: 账户");
    moonbit_string_t svc = to_moonbit_string(service);
    moonbit_string_t bom_svc = to_moonbit_string(CFSTR("\uFEFFposoco-keychain-fixture-应用-🔐"));
    moonbit_string_t acct = to_moonbit_string(account);
    moonbit_string_t name = to_moonbit_string(label);
    moonbit_string_t note = to_moonbit_string(comment);
    moonbit_string_t empty = moonbit_make_string_raw(0);
    moonbit_bytes_t bytes = moonbit_make_bytes_raw(65536);
    for (int32_t i = 0; i < Moonbit_array_length(bytes); i++) bytes[i] = (uint8_t)i;
    const UInt8 other_payload[] = { 'a', '\0', '"', '\\', '\n', 0xff };
    moonbit_bytes_t other = moonbit_make_bytes_raw(sizeof(other_payload));
    memcpy(other, other_payload, sizeof(other_payload));

    if (!expect_absent(first, svc, acct) ||
        !expect_status("first add", write_to_keychain(first, svc, acct, bytes, name, note, 3), errSecSuccess) ||
        !expect_absent(second, svc, acct) ||
        !expect_status("second add", write_to_keychain(second, svc, acct, other, empty, note, 2), errSecSuccess)) {
        goto cleanup;
    }
    expect_value(first, svc, acct, bytes);
    expect_value(second, svc, acct, other);
    expect_absent(first, bom_svc, acct);
    expect_metadata(second, service, account, default_label, comment);
    if (!expect_status("update without metadata", write_to_keychain(first, svc, acct, other, empty, empty, 0), errSecSuccess)) {
        goto cleanup;
    }
    expect_value(first, svc, acct, other);
    expect_metadata(first, service, account, label, comment);
    if (!expect_status("update with explicit metadata", write_to_keychain(first, svc, acct, bytes, empty, empty, 3), errSecSuccess)) {
        goto cleanup;
    }
    expect_value(first, svc, acct, bytes);
    expect_value(second, svc, acct, other);
    expect_metadata(first, service, account, CFSTR(""), CFSTR(""));
    expect_metadata(second, service, account, default_label, comment);
    expect_status("scoped delete", delete_from_keychain(first, svc, acct), errSecSuccess);
    expect_absent(first, svc, acct);
    expect_status("second delete", delete_from_keychain(first, svc, acct), errSecItemNotFound);
    expect_value(second, svc, acct, other);
    if (expect_status("add service with leading U+FEFF",
                      write_to_keychain(second, bom_svc, acct, bytes, name, note, 3), errSecSuccess)) {
        expect_value(second, bom_svc, acct, bytes);
        expect_value(second, svc, acct, other);
        expect_status("delete only service with leading U+FEFF",
                      delete_from_keychain(second, bom_svc, acct), errSecSuccess);
        expect_value(second, svc, acct, other);
    }

cleanup:
    moonbit_decref(empty);
    moonbit_decref(note);
    moonbit_decref(name);
    moonbit_decref(acct);
    moonbit_decref(bom_svc);
    moonbit_decref(svc);
    moonbit_decref(other);
    moonbit_decref(bytes);
}

int main(int argc, char **argv) {
    if (argc != 2 || chdir(argv[1]) != 0) {
        fputs("expected a private scratch directory\n", stderr);
        return 1;
    }
    // The login.keychain name can cause macOS to register the fixture in user settings.
    char *directory = getcwd(NULL, 0);
    char *first_path = NULL;
    char *second_path = NULL;
    SecKeychainRef old_default = NULL, new_default = NULL;
    CFArrayRef old_search = NULL, new_search = NULL;
    SecKeychainRef first = NULL, second = NULL;

    if (directory == NULL ||
        asprintf(&first_path, "%s/fixture-one.keychain", directory) < 0 ||
        asprintf(&second_path, "%s/fixture-two.keychain", directory) < 0) {
        fputs("could not construct fixture paths\n", stderr);
        failures++;
        goto cleanup;
    }
    if (strstr(directory, "/login.keychain") != NULL ||
        access(first_path, F_OK) == 0 || access(second_path, F_OK) == 0) {
        fputs("fixture directory is not isolated\n", stderr);
        failures++;
        goto cleanup;
    }
    if (!snapshot_settings(&old_default, &old_search)) goto cleanup;
    if (!expect_status("create first Keychain", create_fixture(first_path, &first), errSecSuccess) ||
        !expect_status("create second Keychain", create_fixture(second_path, &second), errSecSuccess)) {
        goto cleanup;
    }
    if (first == NULL || second == NULL || CFEqual(first, second) ||
        settings_equal(first, old_default) || settings_equal(second, old_default) ||
        CFArrayContainsValue(old_search, CFRangeMake(0, CFArrayGetCount(old_search)), first) ||
        CFArrayContainsValue(old_search, CFRangeMake(0, CFArrayGetCount(old_search)), second)) {
        fputs("fixtures are not distinct from each other and the user settings\n", stderr);
        failures++;
        goto cleanup;
    }
    if (!snapshot_settings(&new_default, &new_search)) goto cleanup;
    if (!settings_equal(old_default, new_default) || !settings_equal(old_search, new_search)) {
        fputs("creating fixture Keychains changed the default or search list\n", stderr);
        failures++;
        goto cleanup;
    }
    exercise_fixtures(first, second);

cleanup:
    remove_fixture(second, second_path);
    remove_fixture(first, first_path);
    if (new_search != NULL) CFRelease(new_search);
    if (new_default != NULL) CFRelease(new_default);
    if (old_search != NULL) {
        new_default = NULL;
        new_search = NULL;
        if (snapshot_settings(&new_default, &new_search) &&
            (!settings_equal(old_default, new_default) || !settings_equal(old_search, new_search))) {
            fputs("fixture run changed default Keychain or search-list settings\n", stderr);
            failures++;
        }
        if (new_search != NULL) CFRelease(new_search);
        if (new_default != NULL) CFRelease(new_default);
        CFRelease(old_search);
    }
    if (old_default != NULL) CFRelease(old_default);
    free(second_path);
    free(first_path);
    free(directory);
    if (failures == 0) puts("macOS Keychain integration passed");
    return failures != 0;
}
