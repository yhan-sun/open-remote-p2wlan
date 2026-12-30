// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package org.openremote.native_plugin

import android.content.Context
import java.util.concurrent.atomic.AtomicBoolean

/**
 * JNI bridge to the in-process Go `internal/viewer` shared library
 * (`libopenremote_viewer_core.so`, built by `scripts/build-android-core.sh`).
 */
internal object OpenRemoteViewerCore {
    const val KIND_ENDED = 0
    const val KIND_VIDEO = 1
    const val KIND_AUDIO = 2
    const val KIND_COMMAND = 3
    const val KIND_VIDEO_AV1 = 5
    const val KIND_VIDEO_TIMED = 8
    const val KIND_VIDEO_AV1_TIMED = 9
    const val KIND_VIDEO_MULTISCREEN = 10
    const val KIND_VIDEO_WINDOW = 11
    const val KIND_WINDOW_CONTROL = 12
    const val KIND_CLIPBOARD = 6

    private val providerRegistered = AtomicBoolean(false)

    val loaded: Boolean = try {
        System.loadLibrary("openremote_viewer_core")
        true
    } catch (_: UnsatisfiedLinkError) {
        false
    }

    fun init(context: Context) {
        AndroidNetworkInterfaces.init(context)
        ensureNetworkProvider()
    }

    fun ensureNetworkProvider() {
        if (!loaded) return
        if (providerRegistered.compareAndSet(false, true)) {
            try {
                nativeInitNetworkProvider()
            } catch (_: Throwable) {
                providerRegistered.set(false)
            }
        }
    }

    @JvmStatic
    fun collectNetworkInterfacesJson(): String = AndroidNetworkInterfaces.collectJson()

    @JvmStatic
    external fun nativeInitNetworkProvider()

    @JvmStatic external fun nativeLogStart(directory: String)
    interface FrameListener {
        fun onFrame(kind: Int, data: ByteArray?)
    }

    @JvmStatic
    external fun nativePrepareInitial(origin: String, network: Long)

    @JvmStatic
    external fun nativeStart(origin: String, codecs: String, listener: FrameListener): Long

    @JvmStatic
    external fun nativeSend(handle: Long, data: ByteArray): Boolean

    @JvmStatic
    external fun nativeStop(handle: Long)
}
