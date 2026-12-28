package cd.maniemalibertes.livredecaisse

import android.os.Build
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// « Fragment » : la fenêtre d'empreinte l'exige.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Même nom que dans lib/data/app_preview.dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "livre_de_caisse/app_preview")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hide" -> {
                        hidePreview(call.arguments == true)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** Image de l'application parmi les applications ouvertes. */
    private fun hidePreview(hidden: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!hidden)
        } else if (hidden) {
            // Seul moyen avant Android 13 : empêche aussi les captures d'écran.
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }
}
