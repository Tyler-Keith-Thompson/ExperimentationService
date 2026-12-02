package com.example.experimentationservice

/** The library's feature flags, from its Swift half (Android/Swift) through JNI. */
object FeatureFlags {
    init {
        System.loadLibrary("ExperimentationServiceAndroid")
    }

    /**
     * The value of the Boolean flag [key] in [document], a JSON object of flag values, or
     * [default] when the document has no Boolean for it.
     *
     * @throws IllegalArgumentException when [document] isn't a JSON object.
     */
    @JvmStatic
    external fun isEnabled(document: String, key: String, default: Boolean): Boolean
}
