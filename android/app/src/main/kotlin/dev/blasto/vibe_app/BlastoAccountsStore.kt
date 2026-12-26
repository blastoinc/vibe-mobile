package dev.blasto.vibe_app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

object BlastoAccountsStore {
    const val KEY = "blasto_accounts_v1"
    private const val PREFS = "blasto_accounts"
    private const val ALIAS = "dev.blasto.shared.accounts"
    private val peers = listOf(
        "dev.blasto.vibe_app",
        "dev.blasto.bots_app",
        "dev.blasto.pulse_mobile",
        "dev.blasto.command.center",
    )

    fun read(context: Context): String {
        val stored = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY, null) ?: return ""
        return decrypt(stored)
    }

    fun write(context: Context, json: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY, encrypt(json))
            .apply()
    }

    fun peers(context: Context): List<String> {
        val found = mutableListOf<String>()
        for (packageName in peers) {
            if (packageName == context.packageName) continue
            val uri = android.net.Uri.parse("content://$packageName.blasto_accounts/accounts")
            try {
                context.contentResolver.query(uri, arrayOf("json"), null, null, null)
                    ?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            val json = cursor.getString(0)
                            if (!json.isNullOrBlank()) found.add(json)
                        }
                    }
            } catch (_: Exception) {
                // A peer app may be missing or signed with another key.
            }
        }
        return found
    }

    fun merge(local: String, peers: List<String>): String {
        var store = parse(local)
        for (peer in peers) store = merge(store, parse(peer))
        return store.toString()
    }

    private fun parse(json: String): JSONObject {
        return try {
            if (json.isBlank()) empty() else JSONObject(json)
        } catch (_: Exception) {
            empty()
        }
    }

    private fun empty() = JSONObject()
        .put("activeAccountId", "")
        .put("accounts", JSONArray())

    private fun merge(local: JSONObject, peer: JSONObject): JSONObject {
        val byId = linkedMapOf<String, JSONObject>()
        fun take(store: JSONObject) {
            val accounts = store.optJSONArray("accounts") ?: return
            for (i in 0 until accounts.length()) {
                val account = accounts.optJSONObject(i) ?: continue
                val id = account.optString("id")
                if (id.isBlank()) continue
                val current = byId[id]
                if (current == null || newer(account, current)) byId[id] = account
            }
        }
        take(local)
        take(peer)
        val accounts = JSONArray()
        for (account in byId.values) accounts.put(account)
        var active = local.optString("activeAccountId")
        if (active.isBlank() || !byId.containsKey(active)) {
            active = peer.optString("activeAccountId")
        }
        if (active.isBlank() || !byId.containsKey(active)) {
            active = byId.keys.firstOrNull() ?: ""
        }
        return JSONObject()
            .put("activeAccountId", active)
            .put("accounts", accounts)
    }

    private fun newer(next: JSONObject, current: JSONObject): Boolean {
        val nextTime = next.optString("expiresAt").ifBlank { next.optString("addedAt") }
        val currentTime = current.optString("expiresAt").ifBlank { current.optString("addedAt") }
        return nextTime >= currentTime
    }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }

    private fun encrypt(plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(iv + encrypted, Base64.NO_WRAP)
    }

    private fun decrypt(stored: String): String {
        return try {
            val raw = Base64.decode(stored, Base64.NO_WRAP)
            if (raw.size < 13) return stored
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw.copyOfRange(0, 12)))
            String(cipher.doFinal(raw.copyOfRange(12, raw.size)), Charsets.UTF_8)
        } catch (_: Exception) {
            stored
        }
    }
}
