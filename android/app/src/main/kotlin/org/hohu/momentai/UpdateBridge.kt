package org.hohu.momentai

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

internal fun cachedUpdateApk(cacheDir: File, code: Int, digest: String): File {
    require(code > 0 && digest.matches(Regex("[a-f0-9]{64}")))
    // Android may alias the app cache root. Reject links below that trusted root.
    val apk = File(cacheDir.canonicalFile, "MomentAIUpdates/$code-$digest.apk")
    require(apk.canonicalFile == apk && apk.isFile)
    return apk
}

/** Never accepts a file path, package name or installer intent from a feed. */
internal class UpdateBridge(private val activity: Activity, messenger: BinaryMessenger, private val busy: () -> Boolean) {
    private val pm = activity.packageManager
    private val id = activity.packageName
    private val direct by lazy {
        id == "org.hohu.momentai" &&
            pm.getPackageInfo(id, PackageManager.GET_PERMISSIONS)
                .requestedPermissions.orEmpty().contains(Manifest.permission.REQUEST_INSTALL_PACKAGES)
    }

    init {
        MethodChannel(messenger, "org.hohu.momentai/updates").setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> result.success(mapOf("direct" to direct, "sdk" to Build.VERSION.SDK_INT))
                "verify", "install" -> {
                    if (!direct) {
                        result.error("unsupported", null, null)
                        return@setMethodCallHandler
                    }
                    Thread({
                        val file = runCatching { verify(call) }.getOrNull()
                        activity.runOnUiThread {
                            when {
                                file == null -> result.error("invalid", null, null)
                                call.method == "verify" -> result.success(null)
                                activity.isDestroyed || activity.isFinishing || !activity.hasWindowFocus() || busy() ->
                                    result.error("busy", null, null)
                                else -> openInstaller(file, result)
                            }
                        }
                    }, "momentai-verify-apk").start()
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun verify(call: MethodCall): File {
        val digest = requireNotNull(call.argument<String>("sha256"))
        val code = requireNotNull(call.argument<Int>("build"))
        val apk = cachedUpdateApk(activity.cacheDir, code, digest)
        val hash = MessageDigest.getInstance("SHA-256")
        apk.inputStream().buffered().use { input ->
            val buffer = ByteArray(65536)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                hash.update(buffer, 0, n)
            }
        }
        require(hash.digest().joinToString("") { "%02x".format(it) } == digest)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val candidate = requireNotNull(pm.getPackageArchiveInfo(apk.path, flags))
        val installed = pm.getPackageInfo(id, flags)
        require(candidate.packageName == id && candidate.versionName == call.argument<String>("version"))
        require(candidate.code() == code.toLong() && installed.code() < candidate.code())
        val signers = installed.signers()
        require(signers.isNotEmpty() && signers == candidate.signers())
        return apk
    }

    @Suppress("DEPRECATION")
    private fun PackageInfo.code() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) longVersionCode else versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun PackageInfo.signers() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        signingInfo?.apkContentsSigners.orEmpty().toSet()
    } else {
        signatures.orEmpty().toSet()
    }

    private fun openInstaller(file: File, result: MethodChannel.Result) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !pm.canRequestPackageInstalls()) {
                activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", id, null)))
                result.error("permission", null, null)
                return
            }
            val uri = FileProvider.getUriForFile(activity, "$id.exports", file)
            activity.startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            )
            result.success(null)
        } catch (_: Exception) {
            result.error("cannot_open", null, null)
        }
    }
}
