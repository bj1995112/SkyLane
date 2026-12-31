package com.skylane.app

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 出口风险检测自备 API key 的安全存储：Android Keystore
 * 生成 AES-256-GCM 密钥（不出安全硬件/系统密钥库），
 * 密文（IV + ciphertext，Base64）存应用私有
 * SharedPreferences。key 明文不落盘、不进备份、不打日志；
 * Dart 侧见 lib/data/exit_risk_keys.dart。
 *
 * 通道 com.skylane.app/secure_keys：
 * - read {name} -> String?（无值/解密失败返回 null 并清掉坏数据）
 * - write {name, value}（value 空 = 删除）
 */
object SecureKeyStore {

    private const val CHANNEL = "com.skylane.app/secure_keys"
    private const val PREFS = "skylane_secure_keys"
    private const val KEY_ALIAS = "skylane_exit_risk_keys"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val GCM_TAG_BITS = 128

    fun register(context: Context, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                val name = call.argument<String>("name")
                if (name.isNullOrBlank()) {
                    result.error("bad_args", "name is required", null)
                    return@setMethodCallHandler
                }
                try {
                    when (call.method) {
                        "read" -> result.success(read(context, name))
                        "write" -> {
                            write(context, name, call.argument<String>("value") ?: "")
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    // 不回传异常细节里可能带的值；Dart 侧据此降级内存并明示。
                    result.error("secure_store_failed", e.javaClass.simpleName, null)
                }
            }
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let {
            return it.secretKey
        }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    setUnlockedDeviceRequired(false)
                }
            }
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun read(context: Context, name: String): String? {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val stored = prefs.getString(name, null) ?: return null
        return try {
            val parts = stored.split(":", limit = 2)
            if (parts.size != 2) throw IllegalArgumentException("shape")
            val iv = Base64.decode(parts[0], Base64.NO_WRAP)
            val ciphertext = Base64.decode(parts[1], Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                secretKey(),
                GCMParameterSpec(GCM_TAG_BITS, iv),
            )
            String(cipher.doFinal(ciphertext), Charsets.UTF_8)
        } catch (e: Exception) {
            // 密钥轮换/数据损坏：清掉坏密文，按未填写处理，
            // 不把异常抛给用户假装还有 key。
            prefs.edit().remove(name).apply()
            null
        }
    }

    private fun write(context: Context, name: String, value: String) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (value.isBlank()) {
            prefs.edit().remove(name).apply()
            return
        }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val stored = Base64.encodeToString(iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(ciphertext, Base64.NO_WRAP)
        prefs.edit().putString(name, stored).apply()
    }
}
