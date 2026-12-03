// Flutter web bootstrap (template; `flutter build web` fills the {{...}} tokens).
// fontFallbackBaseUrl: the engine's Roboto and Noto fallback fonts come from our own origin
// (build/web/fallback-fonts, filled by tool/fallback_fonts.py), never from Google's font CDN.
// Relative, so it follows the base href.
{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: "fallback-fonts/",
  },
});
