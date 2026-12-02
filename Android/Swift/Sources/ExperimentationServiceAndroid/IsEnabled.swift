import FeatureFlags
import Foundation
import JSONVendorModule
import jni

/// `FeatureFlags.isEnabled(document, key, default)` in the Android app
/// (`com.example.experimentationservice.FeatureFlags`): a Boolean flag's value, answered by a
/// ``JSONVendor`` over a JSON document of flag values.
///
/// - Parameters:
///   - environment: The calling thread's JNI environment.
///   - document: The JSON document of flag values, a Java string.
///   - key: The flag's key, a Java string.
///   - defaultValue: The value when the document has no Boolean for `key`.
/// - Returns: The flag's value. When `document` isn't a JSON object (`MalformedDocument`),
///   `JNI_FALSE`, with an `IllegalArgumentException` thrown into Java.
@_cdecl("Java_com_example_experimentationservice_FeatureFlags_isEnabled")
public func isEnabled(
    _ environment: UnsafeMutablePointer<JNIEnv?>,
    _: jclass,
    _ document: jstring,
    _ key: jstring,
    _ defaultValue: jboolean
) -> jboolean {
    // The VM fills every attached thread's function table, and every entry this calls; a missing
    // one is a broken VM that no caller could recover from, so the force unwraps trap.
    let functions = environment.pointee!.pointee
    guard let documentCharacters = functions.GetStringUTFChars!(environment, document, nil) else {
        return jboolean(JNI_FALSE)  // The VM has thrown OutOfMemoryError.
    }
    defer { functions.ReleaseStringUTFChars!(environment, document, documentCharacters) }
    guard let keyCharacters = functions.GetStringUTFChars!(environment, key, nil) else {
        return jboolean(JNI_FALSE)  // The VM has thrown OutOfMemoryError.
    }
    defer { functions.ReleaseStringUTFChars!(environment, key, keyCharacters) }
    do {
        let vendor = try JSONVendor(Data(String(cString: documentCharacters).utf8), name: "android")
        let flag = FeatureFlag(String(cString: keyCharacters), default: defaultValue != jboolean(JNI_FALSE))
        return FlagClient(vendor: vendor).value(of: flag) ? jboolean(JNI_TRUE) : jboolean(JNI_FALSE)
    } catch {
        let exception = functions.FindClass!(environment, "java/lang/IllegalArgumentException")
        _ = functions.ThrowNew!(environment, exception, "The document isn't a JSON object.")
        return jboolean(JNI_FALSE)
    }
}
