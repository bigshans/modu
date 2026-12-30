//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <file_selector_linux/file_selector_plugin.h>
#include <url_launcher_linux/url_launcher_plugin.h>
#include <wayland_native_view/wayland_native_view_plugin.h>
#include <webkit_webview/webkit_webview_plugin.h>
#include <webview_all_linux/webview_all_linux_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) file_selector_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "FileSelectorPlugin");
  file_selector_plugin_register_with_registrar(file_selector_linux_registrar);
  g_autoptr(FlPluginRegistrar) url_launcher_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "UrlLauncherPlugin");
  url_launcher_plugin_register_with_registrar(url_launcher_linux_registrar);
  g_autoptr(FlPluginRegistrar) wayland_native_view_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "WaylandNativeViewPlugin");
  wayland_native_view_plugin_register_with_registrar(wayland_native_view_registrar);
  g_autoptr(FlPluginRegistrar) webkit_webview_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "WebkitWebviewPlugin");
  webkit_webview_plugin_register_with_registrar(webkit_webview_registrar);
  g_autoptr(FlPluginRegistrar) webview_all_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "WebviewAllLinuxPlugin");
  webview_all_linux_plugin_register_with_registrar(webview_all_linux_registrar);
}
