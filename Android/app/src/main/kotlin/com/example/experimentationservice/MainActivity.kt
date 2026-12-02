package com.example.experimentationservice

import android.app.Activity
import android.os.Bundle
import android.view.Gravity
import android.widget.TextView

/** The app's one screen: a flag's value from the library. */
class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val enabled = FeatureFlags.isEnabled(DOCUMENT, "new-checkout", default = false)
        setContentView(
            TextView(this).apply {
                id = R.id.flag
                gravity = Gravity.CENTER
                textSize = 24f
                text = if (enabled) "New checkout: on" else "New checkout: off"
            },
        )
    }

    private companion object {
        /** The flag values the app ships with. */
        const val DOCUMENT = """{"new-checkout": true}"""
    }
}
