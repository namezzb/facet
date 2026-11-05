package com.facet.sdk

import android.content.Context
import android.view.View
import android.widget.CheckBox
import android.widget.Checkable
import android.widget.CheckedTextView
import android.widget.Switch
import android.widget.ToggleButton
import androidx.test.platform.app.InstrumentationRegistry
import com.facet.sdk.transport.DisplayItem
import com.facet.sdk.transport.MessageCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/** Exercise real Android controls through the production traversal and wire codec. */
@Suppress("DEPRECATION")
class CheckedStateCaptureTest {
    @Test
    fun testCheckedStateSurvivesCaptureAndToggle() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            val context = instrumentation.targetContext
            val server = WebSocketServer(context, FacetConfiguration())
            // Keep the traversal private: test both full and minimal capture through the same entry.
            val capture = WebSocketServer::class.java.declaredMethods.single { it.name == "displayItem" }
                .apply { isAccessible = true }
            val controls = listOf(
                CheckBox(context), Switch(context), ToggleButton(context), CheckedTextView(context),
                CustomCheckableView(context),
            )
            for (minimal in listOf(false, true)) {
                for (view in controls + View(context)) {
                    for (checked in listOf(true, false)) {
                        view.isSelected = !checked
                        (view as? Checkable)?.isChecked = checked
                        val item = capture.invoke(server, view, null, null, null, null, minimal, null) as DisplayItem
                        val json = MessageCodec.displayItemJson(item)
                        assertEquals(!checked, json.getBoolean("selected"))
                        if (view is Checkable) {
                            assertEquals("${view.javaClass.simpleName}, minimal=$minimal", checked, json.getBoolean("checked"))
                        } else {
                            assertFalse(json.has("checked"))
                        }
                    }
                }
            }
        }
    }

    private class CustomCheckableView(context: Context) : View(context), Checkable {
        private var value = false
        override fun isChecked(): Boolean = value
        override fun setChecked(checked: Boolean) { value = checked }
        override fun toggle() { value = !value }
    }
}
