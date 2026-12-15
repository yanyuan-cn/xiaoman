package com.xiaoman.xiaoman

import android.app.Activity
import android.app.RecoverableSecurityException
import android.content.IntentSender
import android.net.Uri
import android.os.Build
import android.provider.MediaStore

/**
 * Deletes a gallery image picked through SAF.
 *
 * The picker gives us a read-only grant, so a plain delete usually throws.
 * On Android 10 we surface the system RecoverableSecurityException prompt;
 * on Android 11+ we fall back to MediaStore.createDeleteRequest(), which
 * shows the system delete confirmation dialog.
 */
object Gallery {
    const val REQ_DELETE = 4305

    private var pending: ((Boolean) -> Unit)? = null

    fun delete(activity: Activity, uriString: String, callback: (Boolean) -> Unit) {
        val uri: Uri = try {
            Uri.parse(uriString)
        } catch (e: Exception) {
            callback(false)
            return
        }
        pending = callback
        val cr = activity.contentResolver
        try {
            val rows = cr.delete(uri, null, null)
            if (rows > 0) {
                finish(true)
                return
            }
        } catch (e: SecurityException) {
            if (Build.VERSION.SDK_INT >= 29 && e is RecoverableSecurityException) {
                if (startIntentSender(activity, e.userAction.actionIntent.intentSender)) {
                    return
                }
            }
        } catch (e: Exception) {
            finish(false)
            return
        }
        if (Build.VERSION.SDK_INT >= 30) {
            try {
                val pi = MediaStore.createDeleteRequest(cr, listOf(uri))
                if (startIntentSender(activity, pi.intentSender)) return
            } catch (e: Exception) {
                // fall through
            }
        }
        finish(false)
    }

    private fun startIntentSender(activity: Activity, sender: IntentSender?): Boolean {
        if (sender == null) return false
        return try {
            activity.startIntentSenderForResult(sender, REQ_DELETE, null, 0, 0, 0)
            true
        } catch (e: Exception) {
            false
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int) {
        if (requestCode == REQ_DELETE) {
            finish(resultCode == Activity.RESULT_OK)
        }
    }

    private fun finish(ok: Boolean) {
        val cb = pending
        pending = null
        cb?.invoke(ok)
    }
}
