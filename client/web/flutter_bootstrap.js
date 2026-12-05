// Flutter web bootstrap (template; `flutter build web` fills the {{...}} tokens).
// fontFallbackBaseUrl: the engine's Roboto and Noto fallback fonts come from our own origin
// (build/web/fallback-fonts, filled by tool/fallback_fonts.py), never from Google's font CDN.
// canvasKitBaseUrl: skwasm and CanvasKit are bundled locally (--no-web-resources-cdn), never
// fetched from gstatic. Relative paths follow <base href>.
{{flutter_js}}
{{flutter_build_config}}

// File sizes for the loading screen's progress bar (web/boot.js). tool/build_web.sh replaces
// the next line with lisoBoot.files({...}); a build made any other way shows the bar without a
// percentage.
/* liso-boot-files */

(function () {
  var boot = window.lisoBoot || {
    step: function () {},
    fail: function (e) {
      console.error(e);
    },
  };

  // Safari (macOS and all iOS browsers) is WebKit; Firefox is Gecko. Flutter's default
  // wasmAllowList enables WasmGC only on Blink, falling back to main.dart.js elsewhere.
  // Allow all three engines so Safari 18.2+ and Firefox 147+ run the faster, smaller dart2wasm +
  // skwasm build. Browsers lacking WasmGC/SIMD/js-string/try_table still fall back to dart2js +
  // CanvasKit via Flutter's own feature checks.
  var config = {
    wasmAllowList: { blink: true, gecko: true, webkit: true },
    canvasKitBaseUrl: "canvaskit/",
    fontFallbackBaseUrl: "fallback-fonts/",
  };

  try {
    _flutter.loader
      .load({
        config: config,
        onEntrypointLoaded: function (engineInitializer) {
          boot.step("engine");
          return Promise.resolve()
            .then(function () {
              return engineInitializer.initializeEngine(config);
            })
            .then(function (appRunner) {
              boot.step("app");
              return appRunner.runApp();
            })
            .catch(function (e) {
              boot.fail(e);
            });
        },
      })
      .catch(function (e) {
        boot.fail(e);
      });
  } catch (e) {
    boot.fail(e);
  }
})();
