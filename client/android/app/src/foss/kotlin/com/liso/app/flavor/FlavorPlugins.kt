// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.flavor

import io.flutter.embedding.engine.FlutterEngine

/** foss flavor: Google-free replacements registered next to GeneratedPluginRegistrant. */
object FlavorPlugins {
    fun register(engine: FlutterEngine) {
        engine.plugins.add(FossQrScanner())
    }
}
