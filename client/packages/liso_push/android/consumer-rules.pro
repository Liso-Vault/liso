# The push provider is created by reflection from the manifest meta-data
# "com.liso.push.PROVIDER" (LisoPushPlugin.loadProvider), so R8 must keep its constructor.
-keep class * implements com.liso.push.LisoPushProvider { public <init>(); }
