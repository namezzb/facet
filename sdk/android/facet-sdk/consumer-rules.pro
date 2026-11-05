# App-side adapters register themselves into this SDK reflectively, by string name:
#
#   Class.forName("com.facet.sdk.DevicePluginRuntime")
#       .getField("INSTANCE")
#       .getMethod("register", Class.forName("com.facet.sdk.DevicePluginCapability"))
#
# so these class names and members must survive the host's R8. The classes also carry
# @Keep, because a host that consumes the AAR without honouring consumerProguardFiles
# (Youku is one) would otherwise rename them and every registration fails silently with
# ClassNotFoundException.
-keep class com.facet.sdk.DevicePluginRuntime { *; }
-keep interface com.facet.sdk.DevicePluginCapability { *; }
-keep class com.facet.sdk.ViewDataProviderRegistry { *; }
-keep interface com.facet.sdk.FacetViewDataProvider { *; }
-keep class com.facet.sdk.Facet { *; }
-keep class com.facet.sdk.paint.AndroidPaintInspector { *; }

# Optional business collector factory. Facet loads this single bootstrap class by name, then
# registers every returned collector as an individual entry in its own CollectorRegistry.
-keep class * implements com.facet.sdk.virtualview.VirtualViewCollector { *; }
