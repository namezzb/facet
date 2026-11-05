package com.facet.sdk

import android.view.Window

/** SDK-owned observation wrapper: touch return values come directly from this delegate. */
internal interface PassiveWindowCallback {
    val delegate: Window.Callback
}
