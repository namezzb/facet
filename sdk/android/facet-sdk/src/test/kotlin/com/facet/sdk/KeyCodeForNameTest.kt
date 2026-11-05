package com.facet.sdk

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * planning/301 §9.10 —— 键名清单是**跨语言的两份**：这里一份，
 * `packages/protocol/src/types.ts` 的 `INPUT_KEY_NAMES` 一份，谁也不校验谁。
 * 这块已经因此错过两次，两次都不报错、只是静默不生效：
 *
 *   - SDK 接了协议里没有的 `dpadCenter` —— server 用 `E_INPUT_BAD_COMMAND` 挡在门外，
 *     那条分支永远走不到（实测过），却让人以为 TV 确认键有两个名字可用；
 *   - SDK 漏接了协议里有的 `menu` —— 传过来落 `else`，静默 return false。
 *
 * 所以这组用例照着协议那份清单逐个钉：**协议里有的都要能解出来，协议里没有的一律 null。**
 */
class KeyCodeForNameTest {

    /** 与 `INPUT_KEY_NAMES` 逐字对齐（改协议时这里必须跟着改，否则下面的用例会红）。 */
    private val protocolKeyNames = listOf(
        "backspace", "enter", "tab", "escape", "back", "home", "recent",
        "dpadUp", "dpadDown", "dpadLeft", "dpadRight", "ok", "menu",
    )

    /** 方向键不走 keycode 映射——它们要复刻焦点移动语义，见 `dispatchDirectionKey`。 */
    private val handledElsewhere = setOf("dpadUp", "dpadDown", "dpadLeft", "dpadRight")

    @Test
    fun `协议里的每个键名都解得出 keycode（方向键除外，它们另有出路）`() {
        for (name in protocolKeyNames) {
            if (name in handledElsewhere) continue
            assertEquals("协议声明了 $name，SDK 却解不出来——传过去会静默 return false", true, keyCodeForName(name) != null)
        }
    }

    @Test
    fun `TV 确认键是 ok，且只有 ok`() {
        assertEquals(KeyEvent.KEYCODE_DPAD_CENTER, keyCodeForName("ok"))
        // `dpadCenter` 不在协议清单里：接了它只会多一条永远走不到的分支。
        assertNull(keyCodeForName("dpadCenter"))
    }

    @Test
    fun `menu 接上了——它一直在协议里却从没被处理过`() {
        assertEquals(KeyEvent.KEYCODE_MENU, keyCodeForName("menu"))
    }

    @Test
    fun `escape 与 back 是同一个键；不认识的名字回 null 而不是猜`() {
        assertEquals(keyCodeForName("back"), keyCodeForName("escape"))
        assertNull(keyCodeForName("volumeUp"))
        assertNull(keyCodeForName(""))
        assertNull(keyCodeForName("OK"))
    }
}
