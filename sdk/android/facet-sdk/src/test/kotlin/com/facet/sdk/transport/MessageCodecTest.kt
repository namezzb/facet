package com.facet.sdk.transport

import com.facet.sdk.IvarTrace
import com.facet.sdk.VirtualViewNodeProjector
import com.facet.sdk.virtualview.VirtualViewCollectorDescriptor
import com.facet.sdk.virtualview.VirtualViewKind
import com.facet.sdk.virtualview.VirtualViewNode
import com.facet.sdk.virtualview.VirtualViewRect
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class MessageCodecTest {
    @Test
    fun encodesQualifiedTraceHostWithoutChangingDisplayNameOrInventingMissingIdentity() {
        val item = VirtualViewNodeProjector.project(
            descriptor = VirtualViewCollectorDescriptor(id = "test.trace", displayName = "Trace"),
            nodes = listOf(VirtualViewNode(id = "label", className = "View",
                frame = VirtualViewRect(0.0, 0.0, 10.0, 10.0))),
            hostIdentity = 7,
        ).single().copy(ivarTraces = listOf(
            IvarTrace("Host", "own", "", "example.First\$Host"),
            IvarTrace("Host", "inherited", "superview", "example.Second\$Host"),
            IvarTrace("Host", "unqualified", ""),
        ))
        val response = JSONObject(MessageCodec.encodeResponse(9, MessageCodec.displayItemJson(item)))
        val traces = response.getJSONObject("result").getJSONArray("ivarTraces")
        assertEquals("Host", traces.getJSONObject(0).getString("hostClassName"))
        assertEquals("example.First\$Host", traces.getJSONObject(0).getString("qualifiedHostClassName"))
        assertEquals("Host", traces.getJSONObject(1).getString("hostClassName"))
        assertEquals("example.Second\$Host", traces.getJSONObject(1).getString("qualifiedHostClassName"))
        assertEquals("superview", traces.getJSONObject(1).getString("relation"))
        assertFalse(traces.getJSONObject(2).has("qualifiedHostClassName"))
        assertFalse(MessageCodec.displayItemJson(item.copy(ivarTraces = null)).has("ivarTraces"))
    }

    @Test
    fun preservesCheckedTrueFalseAndUnreportedIndependentlyOfSelected() {
        val item = VirtualViewNodeProjector.project(
            descriptor = VirtualViewCollectorDescriptor(id = "test.checkable", displayName = "Checkable"),
            nodes = listOf(VirtualViewNode(id = "control", className = "View",
                frame = VirtualViewRect(x = 0.0, y = 0.0, width = 100.0, height = 40.0))),
            hostIdentity = 7,
        ).single()

        for (checked in listOf(true, false)) {
            val json = MessageCodec.displayItemJson(item.copy(checked = checked, selected = !checked))
            assertEquals(checked, json.getBoolean("checked"))
            assertEquals(!checked, json.getBoolean("selected"))
        }
        assertFalse(MessageCodec.displayItemJson(item.copy(selected = true)).has("checked"))
        val snapshot = MessageCodec.hierarchySnapshotResultJson(HierarchySnapshotResult(
            appInfo = HierarchyAppInfo(deviceType = "android", screenScale = 1f, appState = "foreground"),
            displayItems = emptyList(),
        ))
        assertEquals("full", snapshot.getJSONObject("stateCoverage").getString("checked"))
    }

    @Test
    fun encodesGenericVirtualViewCollectorProperties() {
        val item = VirtualViewNodeProjector.project(
            descriptor = VirtualViewCollectorDescriptor(
                id = "business.demo",
                displayName = "Demo Business",
            ),
            nodes = listOf(VirtualViewNode(
                id = "title",
                className = "Business.Title",
                frame = VirtualViewRect(x = 1.0, y = 2.0, width = 30.0, height = 12.0),
                properties = mapOf("businessValue" to 42),
            )),
            hostIdentity = 7,
        ).single()

        val json = MessageCodec.displayItemJson(item)

        assertEquals("virtual-view", json.getString("source"))
        val properties = json.getJSONObject("properties")
        assertEquals("business.demo", properties.getString("virtualView.collector.id"))
        assertEquals(42, properties.getInt("businessValue"))
    }

    @Test
    fun encodesVirtualViewNodeKindStyleAndAssociatedData() {
        // LightWidget 预渲染卡片里的一张图与一行字：采集器直接读元素属性填样式，字挂一条软绑定
        val items = VirtualViewNodeProjector.project(
            descriptor = VirtualViewCollectorDescriptor(id = "youku.lightwidget", displayName = "LightWidget"),
            nodes = listOf(
                VirtualViewNode(
                    id = "e0", className = "dev.fixture.light.image.YKPreRenderImage",
                    frame = VirtualViewRect(x = 0.0, y = 0.0, width = 181.0, height = 102.0),
                    kind = VirtualViewKind.IMAGE, cornerRadius = 4f, imageUrl = "https://img/x.jpg",
                ),
                VirtualViewNode(
                    id = "e1", className = "dev.fixture.light.text.YKPreRenderText",
                    frame = VirtualViewRect(x = 0.0, y = 108.0, width = 126.0, height = 18.0),
                    text = "纪念抗战胜利80周年", kind = VirtualViewKind.TEXT,
                    textColor = 0xFFFFFFFF.toInt(), textSize = 14f, textWeight = 500,
                    associatedData = listOf(com.facet.sdk.AssociatedDataCategory(
                        name = "facet.design-tokens",
                        fields = mapOf("textStyle.fontSize" to mapOf("token" to "posteritem_maintitle", "via" to "trace", "soft" to true)),
                    )),
                ),
                VirtualViewNode(id = "e2", className = "Mystery", frame = VirtualViewRect(0.0, 0.0, 1.0, 1.0), kind = "sticker"),
            ),
            hostIdentity = 7,
        )
        val image = MessageCodec.displayItemJson(items[0])
        assertEquals("image", image.getString("kind"))
        assertEquals("https://img/x.jpg", image.getString("imgUrl"))
        assertEquals(4.0, image.getDouble("cornerRadius"), 0.0)
        val text = MessageCodec.displayItemJson(items[1])
        assertEquals("text", text.getString("kind"))
        assertEquals("#FFFFFFFF", text.getString("textColor"))
        assertEquals(14.0, text.getDouble("textSize"), 0.0)
        assertEquals(500, text.getInt("textWeight"))
        assertEquals("facet.design-tokens", text.getJSONArray("associatedData").getJSONObject(0).getString("name"))
        // 不认识的 kind 不上报，交给 gateway 按类名推断
        assertEquals(false, MessageCodec.displayItemJson(items[2]).has("kind"))
    }

    @Test
    fun preservesFocusAndInputStatesIncludingFalse() {
        val item = VirtualViewNodeProjector.project(
            descriptor = VirtualViewCollectorDescriptor(id = "test.input", displayName = "Input"),
            nodes = listOf(VirtualViewNode(id = "input", className = "EditText",
                frame = VirtualViewRect(x = 0.0, y = 0.0, width = 100.0, height = 40.0))),
            hostIdentity = 7,
        ).single().copy(focusable = true, focused = false, editable = false, placeholder = "搜索", value = "")
        val json = MessageCodec.displayItemJson(item)
        assertEquals(true, json.getBoolean("focusable"))
        assertEquals(false, json.getBoolean("focused"))
        assertEquals(false, json.getBoolean("editable"))
        assertEquals("搜索", json.getString("placeholder"))
        assertEquals("", json.getString("value"))
    }

    @Test
    fun decodesRequestAndEncodesResponse() {
        val request = MessageCodec.decodeRequest(
            """{"type":"request","method":"inputCommand","tag":3,"params":{"command":{"kind":"tap","x":1,"y":2}}}"""
        )

        assertEquals("request", request.type)
        assertEquals("inputCommand", request.method)
        assertEquals(3, request.tag)
        assertEquals("tap", request.params?.getJSONObject("command")?.getString("kind"))

        val response = JSONObject(
            MessageCodec.encodeResponse(
                3,
                MessageCodec.getDeviceInfoResultJson(
                    GetDeviceInfoResult(
                        deviceType = "android",
                        deviceModel = "Pixel",
                        osVersion = "15",
                        appBundleId = "com.facet.demo.video",
                        appVersion = "1",
                        screenWidth = 1080,
                        screenHeight = 2400,
                        screenScale = 3f,
                        sdkVersion = 1,
                        applicationDeviceId = "UTDID-ANDROID-1",
                        applicationState = 0,
                    )
                ),
            )
        )

        assertEquals("response", response.getString("type"))
        assertEquals(3, response.getInt("tag"))
        assertEquals("android", response.getJSONObject("result").getString("deviceType"))
        assertEquals("UTDID-ANDROID-1", response.getJSONObject("result").getString("applicationDeviceId"))
        // 包版本缺省取构建时注入的 BuildConfig（MTL 发布为 MUPP_VERSION_NAME），与线协议版本分开报。
        assertEquals(com.facet.sdk.BuildConfig.SDK_PACKAGE_VERSION, response.getJSONObject("result").getString("sdkPackageVersion"))
        assertEquals(1, response.getJSONObject("result").getInt("sdkVersion"))
    }

    /** planning/208：`screenWidth/Height` 是显示屏，app 窗口走 `windowScreenFrame`。 */
    @Test
    fun encodesDeviceInfoWindowScreenFrame() {
        val windowed = MessageCodec.getDeviceInfoResultJson(
            GetDeviceInfoResult(
                deviceType = "android",
                deviceModel = "Pad 7",
                osVersion = "15",
                appBundleId = "com.facet.demo.video",
                appVersion = "1",
                screenWidth = 1164,
                screenHeight = 777,
                screenScale = 2.75f,
                windowScreenFrame = RectPayload(x = 27.3, y = 40.0, width = 540.0, height = 720.0),
                sdkVersion = 1,
                applicationState = 0,
            )
        )
        assertEquals(1164, windowed.getInt("screenWidth"))
        val frame = windowed.getJSONObject("windowScreenFrame")
        assertEquals(27.3, frame.getDouble("x"), 0.001)
        assertEquals(540.0, frame.getDouble("width"), 0.001)

        val fullscreen = MessageCodec.getDeviceInfoResultJson(
            GetDeviceInfoResult(
                deviceType = "android",
                deviceModel = "Pad 7",
                osVersion = "15",
                appBundleId = "com.facet.demo.video",
                appVersion = "1",
                screenWidth = 1164,
                screenHeight = 777,
                screenScale = 2.75f,
                sdkVersion = 1,
                applicationState = 0,
            )
        )
        assertFalse(fullscreen.has("windowScreenFrame"))
        assertFalse(fullscreen.has("appBuildId"))
    }

    /** 宿主经 `Facet.setAppBuildId` 给的 CI 构建标识随 getDeviceInfo 报，进快照的 `app.buildId`。 */
    @Test
    fun encodesDeviceInfoAppBuildId() {
        val json = MessageCodec.getDeviceInfoResultJson(
            GetDeviceInfoResult(
                deviceType = "android",
                deviceModel = "MI 8",
                osVersion = "10",
                appBundleId = "dev.fixture.phone",
                appVersion = "11.2.16.9445",
                appBuildId = "59280822",
                screenWidth = 393,
                screenHeight = 851,
                screenScale = 2.75f,
                sdkVersion = 1,
                applicationState = 0,
            )
        )
        assertEquals("59280822", json.getString("appBuildId"))
    }

    @Test
    fun encodesHierarchyWindowScreenFrame() {
        val json = MessageCodec.hierarchySnapshotResultJson(
            HierarchySnapshotResult(
                appInfo = HierarchyAppInfo(
                    deviceType = "android",
                    screenScale = 3f,
                    appState = "foreground",
                ),
                displayItems = emptyList(),
                windowScreenFrame = RectPayload(x = 0.0, y = 12.5, width = 762.0, height = 360.0),
            )
        )

        val frame = json.getJSONObject("windowScreenFrame")
        assertEquals(0.0, frame.getDouble("x"), 0.001)
        assertEquals(12.5, frame.getDouble("y"), 0.001)
        assertEquals(762.0, frame.getDouble("width"), 0.001)
        assertEquals(360.0, frame.getDouble("height"), 0.001)
    }

    @Test
    fun encodesInputCommandMismatch() {
        val expected = RuntimeNodeIdentity(
            runtimeId = "@ios-1",
            className = "android.widget.Button",
            frame = HitFramePayload(x = 10.0, y = 20.0, w = 100.0, h = 44.0),
            accessibilityId = "submit",
            text = "Submit",
        )
        val got = RuntimeNodeIdentity(
            runtimeId = "@ios-2",
            className = "android.widget.FrameLayout",
            frame = HitFramePayload(x = 0.0, y = 0.0, w = 360.0, h = 640.0),
        )

        val json = MessageCodec.inputCommandResultJson(
            InputCommandResult(
                success = false,
                guardPassed = false,
                expected = expected,
                got = got,
                mismatch = InputMismatch(
                    expected = expected,
                    got = got,
                    reason = "expectedRuntimeId mismatch",
                ),
            )
        )

        assertFalse(json.getBoolean("success"))
        assertFalse(json.getBoolean("guardPassed"))
        assertEquals("@ios-1", json.getJSONObject("expected").getString("runtimeId"))
        assertEquals("@ios-2", json.getJSONObject("got").getString("runtimeId"))
        val mismatch = json.getJSONObject("mismatch")
        assertEquals("expectedRuntimeId mismatch", mismatch.getString("reason"))
        assertEquals("android.widget.Button", mismatch.getJSONObject("expected").getString("className"))
        assertEquals(100.0, mismatch.getJSONObject("expected").getJSONObject("frame").getDouble("w"), 0.001)
        assertEquals(640.0, mismatch.getJSONObject("got").getJSONObject("frame").getDouble("h"), 0.001)
    }
}
