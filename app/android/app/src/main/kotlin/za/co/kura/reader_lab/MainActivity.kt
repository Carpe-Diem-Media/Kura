package za.co.kura.reader_lab

import com.ryanheise.audioservice.AudioServiceFragmentActivity

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kura/storage")
            .setMethodCallHandler { call, result ->
                if (call.method == "free") result.success(filesDir.usableSpace)
                else result.notImplemented()
            }
    }
}
