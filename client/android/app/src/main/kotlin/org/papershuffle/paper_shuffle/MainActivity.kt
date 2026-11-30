package org.papershuffle.paper_shuffle

import android.app.Activity
import android.content.Intent
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private var pendingExport: Pair<ByteArray, MethodChannel.Result>? = null
    private val exportRequest = 710
    private val sessionAlias = "paper-shuffle-session"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "paper_shuffle/session")
            .setMethodCallHandler { call, result ->
                val preferences = getSharedPreferences(sessionAlias, MODE_PRIVATE)
                try {
                    when (call.method) {
                        "read" -> {
                            val encryptedToken = preferences.getString("token", null)
                            val iv = preferences.getString("iv", null)
                            if (encryptedToken == null || iv == null) {
                                result.success(null)
                            } else {
                                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                                cipher.init(Cipher.DECRYPT_MODE, sessionKey(),
                                    GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)))
                                result.success(String(cipher.doFinal(Base64.decode(encryptedToken, Base64.NO_WRAP)), Charsets.UTF_8))
                            }
                        }
                        "write" -> {
                            val token = call.arguments as String
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.ENCRYPT_MODE, sessionKey())
                            val saved = preferences.edit()
                                .putString("token", Base64.encodeToString(cipher.doFinal(token.toByteArray()), Base64.NO_WRAP))
                                .putString("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
                                .commit()
                            if (saved) result.success(null)
                            else result.error("credential", "无法保存会话", null)
                        }
                        "delete" -> {
                            if (preferences.edit().clear().commit()) result.success(null)
                            else result.error("credential", "无法清除会话", null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("credential", "无法访问安全会话", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "paper_shuffle/files")
            .setMethodCallHandler { call, result ->
                val data = call.argument<ByteArray>("bytes")
                when {
                    call.method != "export" -> result.notImplemented()
                    data == null -> result.error("export", "缺少文件内容", null)
                    pendingExport != null -> result.error("export", "已有文件正在导出", null)
                    else -> {
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType(call.argument<String>("mime") ?: "application/octet-stream")
                            .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                        pendingExport = Pair(data, result)
                        try {
                            startActivityForResult(intent, exportRequest)
                        } catch (error: Exception) {
                            pendingExport = null
                            result.error("export", "无法打开文件选择器", null)
                        }
                    }
                }
            }
    }

    private fun sessionKey(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(sessionAlias, null) as? SecretKey
        if (existing != null) return existing
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply {
                init(KeyGenParameterSpec.Builder(
                    sessionAlias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            }.generateKey()
    }

    @Deprecated("Android activity result callback used by FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != exportRequest) return
        val (bytes, result) = pendingExport ?: return
        pendingExport = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return
        }
        try {
            val output = contentResolver.openOutputStream(uri)
                ?: throw IllegalStateException("No output stream")
            output.use { it.write(bytes) }
            result.success(true)
        } catch (error: Exception) {
            result.error("export", "无法写入选定文件", null)
        }
    }
}
