import Foundation

#if canImport(UIKit)
@_silgen_name("FacetPopupShieldSetOverrideCallback")
func FacetPopupShieldSetOverrideCallback(_ callback: (@convention(c) () -> Int32)?)

@_silgen_name("FacetPopupShieldApplyPersistedConfig")
func FacetPopupShieldApplyPersistedConfig()

@_silgen_name("FacetPopupShieldPasteboardBlockedCount")
func FacetPopupShieldPasteboardBlockedCount() -> Int32

@_silgen_name("FacetPopupShieldPermissionDeniedCount")
func FacetPopupShieldPermissionDeniedCount() -> Int32

/// 参数是被拦的类别（"permission" / "pasteboard"）。
@_silgen_name("FacetPopupShieldSetInterceptCallback")
func FacetPopupShieldSetInterceptCallback(_ callback: (@convention(c) (UnsafePointer<CChar>) -> Void)?)

/**
 * planning/188 §4.4.1 #2 —— 放行模式下的权限弹窗预告信号。参数是权限类别。
 *
 * 补声明：此前只有 .h 里有，`Facet.swift` 又不 import FacetSDKObjC，于是 SPM 那套
 * 双 target 布局下编不过（`cannot find ... in scope`）。CocoaPods 把 swift/h/m 塞进同一个
 * pod target 并 DEFINES_MODULE，umbrella header 让 ObjC 符号全模块可见，所以 demo 一直是好的，
 * 破的只有 SPM——也就是 `swift test` 那条路。
 */
@_silgen_name("FacetPopupShieldSetPermissionSignalCallback")
func FacetPopupShieldSetPermissionSignalCallback(_ callback: (@convention(c) (UnsafePointer<CChar>) -> Void)?)
#endif
