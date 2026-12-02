package com.example.experimentationservice

import android.widget.TextView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith

// Instrumented tests, on an emulator or a device (`just android-test`): the library's Swift code
// runs in the app's process, through JNI.
@RunWith(AndroidJUnit4::class)
class FeatureFlagsTest {
    @Test
    fun aFlagInTheDocumentHasTheDocumentsValue() {
        val expected = true

        val actual = FeatureFlags.isEnabled("""{"new-checkout": true}""", "new-checkout", default = false)

        assertEquals(expected, actual)
    }

    @Test
    fun aFlagMissingFromTheDocumentHasItsDefault() {
        val expected = true

        val actual = FeatureFlags.isEnabled("""{"dark-mode": false}""", "new-checkout", default = true)

        assertEquals(expected, actual)
    }

    @Test
    fun aDocumentThatIsNotAJsonObjectThrowsIllegalArgumentException() {
        val document = "[true]"

        assertThrows(IllegalArgumentException::class.java) {
            FeatureFlags.isEnabled(document, "new-checkout", default = false)
        }
    }

    @Test
    fun theScreenShowsTheFlagsValue() {
        val expected = "New checkout: on"

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { activity ->
                val actual = activity.findViewById<TextView>(R.id.flag).text.toString()

                assertEquals(expected, actual)
            }
        }
    }
}
