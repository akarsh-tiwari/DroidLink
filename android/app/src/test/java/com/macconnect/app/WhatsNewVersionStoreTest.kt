// Built with DroidLink by Vaibhav Tripathi.
package com.macconnect.app

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.macconnect.app.ui.WhatsNewVersionStore
import com.macconnect.app.ui.currentReleaseWhatsNewHighlights
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WhatsNewVersionStoreTest {

    @Test
    fun `shows once per version and persists lastSeenWhatsNewVersion`() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val prefs = context.getSharedPreferences("whats_new_test_prefs", Context.MODE_PRIVATE)
        prefs.edit().clear().commit()

        assertEquals("3.1.0", WhatsNewVersionStore.CURRENT_VERSION)
        assertEquals("lastSeenWhatsNewVersion", WhatsNewVersionStore.KEY_LAST_SEEN_VERSION)
        assertTrue(WhatsNewVersionStore.shouldShowOnLaunch(prefs))

        prefs.edit().putString(WhatsNewVersionStore.KEY_LAST_SEEN_VERSION, "3.0.0").commit()
        assertTrue(WhatsNewVersionStore.shouldShowOnLaunch(prefs))

        WhatsNewVersionStore.markSeen(prefs)
        assertEquals("3.1.0", prefs.getString(WhatsNewVersionStore.KEY_LAST_SEEN_VERSION, null))
        assertFalse(WhatsNewVersionStore.shouldShowOnLaunch(prefs))

        assertTrue(WhatsNewVersionStore.shouldShowOnLaunch(prefs, installedVersion = "3.2.0"))
    }

    @Test
    fun `current release highlights are concise and exclude prior version history`() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        assertTrue(currentReleaseWhatsNewHighlights.size in 3..7)

        val forbiddenLegacyMarkers = listOf("v1.", "v2.", "2.5.0", "3.0.0", "Previous Updates")
        currentReleaseWhatsNewHighlights.forEach { item ->
            val title = context.getString(item.titleRes)
            val desc = context.getString(item.descriptionRes)
            forbiddenLegacyMarkers.forEach { marker ->
                assertFalse("Title must not contain legacy marker '$marker': $title", title.contains(marker, ignoreCase = true))
                assertFalse("Desc must not contain legacy marker '$marker': $desc", desc.contains(marker, ignoreCase = true))
            }
        }
    }
}
