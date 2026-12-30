// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package org.openremote.native_plugin

/** Pure-Kotlin metadata snapshot of an Android MediaCodecInfo entry for selection and fallback. */
internal data class CodecCandidate(
    val name: String,
    val canonicalName: String = name,
    val isEncoder: Boolean = false,
    val isHardware: Boolean,
    val isSoftware: Boolean = !isHardware,
    val isAlias: Boolean = false,
    val securePlaybackRequired: Boolean = false,
    val securePlaybackSupported: Boolean = false,
    val supportsLowLatency: Boolean = false,
)

internal data class DecoderCandidatePlan(
    val hardware: List<CodecCandidate>,
    val software: List<CodecCandidate>,
)

internal data class DecoderFormatOptions(
    val priorityRealtime: Boolean,
    val lowLatency: Boolean,
)

/**
 * Identifies secure/DRM codec names (e.g. `c2.qti.avc.decoder.secure`,
 * `OMX.hisi.video.decoder.avc.secure`, `OMX.vendor.avc_secure`) that reject
 * clear video streams without a MediaCrypto.
 */
internal fun isSecureCodecName(name: String): Boolean {
    if (name.isEmpty()) return false
    val lower = name.lowercase()
    if (lower.endsWith(".secure") || lower.contains(".secure.")) return true
    var start = 0
    for (i in 0..lower.length) {
        if (i == lower.length || lower[i] == '.' || lower[i] == '_' || lower[i] == '-') {
            if (i - start == 6 && lower.regionMatches(start, "secure", 0, 6)) return true
            start = i + 1
        }
    }
    return false
}

internal fun isSecureDecoder(candidate: CodecCandidate): Boolean =
    candidate.securePlaybackRequired ||
        isSecureCodecName(candidate.name) ||
        isSecureCodecName(candidate.canonicalName)

/** Pre-Android-Q heuristic for built-in software video decoders. */
internal fun isKnownSoftwareCodecName(name: String): Boolean =
    name.startsWith("OMX.google.", ignoreCase = true) ||
        name.startsWith("c2.android.", ignoreCase = true) ||
        name.startsWith("OMX.ffmpeg.", ignoreCase = true) ||
        name.startsWith("c2.ffmpeg.", ignoreCase = true)

/**
 * Filters out encoders and secure/DRM codecs, deduplicates aliases pointing to
 * the same canonical codec (preferring the canonical non-alias entry), and
 * preserves system preference order within hardware and software groups while
 * deprioritizing codecs advertising optional secure playback.
 */
internal fun planDecoderCandidates(candidates: List<CodecCandidate>): DecoderCandidatePlan {
    val deduped = LinkedHashMap<String, CodecCandidate>()
    for (candidate in candidates) {
        if (candidate.isEncoder || isSecureDecoder(candidate)) continue
        val key = candidate.canonicalName.ifEmpty { candidate.name }.lowercase()
        val existing = deduped[key]
        if (existing == null || (existing.isAlias && !candidate.isAlias)) {
            deduped[key] = candidate
        }
    }
    val comparator = compareBy<CodecCandidate>(
        { it.securePlaybackSupported },
        { it.isAlias },
    )
    val usable = deduped.values
    val hardware = usable.filter { it.isHardware && !it.isSoftware }.sortedWith(comparator)
    val software = usable.filter { it.isSoftware || !it.isHardware }.sortedWith(comparator)
    return DecoderCandidatePlan(hardware = hardware, software = software)
}

/**
 * Returns the ordered MediaFormat tuning attempts for one decoder candidate:
 * 1. Real-time priority, plus low-latency only on Android 11+ hardware codecs
 *    that explicitly advertise `FEATURE_LowLatency`.
 * 2. Plain base MediaFormat with optional tuning keys omitted, in case an OEM
 *    decoder throws `CodecException` on `KEY_LOW_LATENCY` or `KEY_PRIORITY`.
 */
internal fun formatAttemptsFor(
    isHardware: Boolean,
    supportsLowLatency: Boolean,
    softwareDecodeRequested: Boolean,
    sdkInt: Int,
): List<DecoderFormatOptions> {
    val enableLowLatency =
        isHardware && !softwareDecodeRequested && sdkInt >= 30 && supportsLowLatency
    return listOf(
        DecoderFormatOptions(priorityRealtime = true, lowLatency = enableLowLatency),
        DecoderFormatOptions(priorityRealtime = false, lowLatency = false),
    )
}

/**
 * Executes SDR decoder startup with ordered fallback:
 * - Normal (hardware-first) mode:
 *   1. Candidate hardware decoders on native `SurfaceView` (when attached),
 *      each with capability-gated low-latency then plain base format retry.
 *   2. If all hardware candidates fail on `nativeSurface`, fall back to the
 *      compatibility `SurfaceTexture` and retry candidate hardware decoders.
 *   3. If all hardware decoders still fail and [allowSoftwareFallback] is true
 *      (H.264/H.265 SDR), automatically fall back to software decoders on the
 *      compatibility `SurfaceTexture`, then system default as a last resort.
 *   4. On devices with zero hardware decoders for the codec, try software on
 *      the current surface first before falling back off `nativeSurface`.
 * - Explicit software mode:
 *   Try software decoders on the current surface, falling back from
 *   `nativeSurface` to compatibility `SurfaceTexture` if needed.
 */
internal fun openSdrDecoderWithFallback(
    plan: DecoderCandidatePlan,
    allowSoftwareFallback: Boolean,
    softwareDecodeRequested: Boolean,
    hasNativeSurface: Boolean,
    sdkInt: Int,
    tryNamedCandidate: (candidate: CodecCandidate, options: DecoderFormatOptions, useNativeSurface: Boolean) -> Boolean,
    trySystemDefault: (options: DecoderFormatOptions, useNativeSurface: Boolean) -> Boolean,
    fallbackFromNativeSurface: () -> Boolean,
): Boolean {
    fun tryCandidates(list: List<CodecCandidate>, useNativeSurface: Boolean): Boolean {
        for (candidate in list) {
            val attempts = formatAttemptsFor(
                isHardware = candidate.isHardware && !candidate.isSoftware,
                supportsLowLatency = candidate.supportsLowLatency,
                softwareDecodeRequested = softwareDecodeRequested,
                sdkInt = sdkInt,
            )
            for (options in attempts) {
                if (tryNamedCandidate(candidate, options, useNativeSurface)) return true
            }
        }
        return false
    }

    fun tryDefault(useNativeSurface: Boolean): Boolean {
        val attempts = listOf(
            DecoderFormatOptions(priorityRealtime = true, lowLatency = false),
            DecoderFormatOptions(priorityRealtime = false, lowLatency = false),
        )
        for (options in attempts) {
            if (trySystemDefault(options, useNativeSurface)) return true
        }
        return false
    }

    if (softwareDecodeRequested) {
        if (!allowSoftwareFallback) return false
        val primary = if (plan.software.isNotEmpty()) plan.software else plan.hardware
        if (hasNativeSurface) {
            if (primary.isNotEmpty() && tryCandidates(primary, useNativeSurface = true)) return true
            if (primary.isEmpty() && tryDefault(useNativeSurface = true)) return true
            if (!fallbackFromNativeSurface()) return false
        }
        if (primary.isNotEmpty() && tryCandidates(primary, useNativeSurface = false)) return true
        return primary.isEmpty() && tryDefault(useNativeSurface = false)
    }

    // Hardware-first SDR mode.
    if (hasNativeSurface) {
        if (plan.hardware.isNotEmpty()) {
            if (tryCandidates(plan.hardware, useNativeSurface = true)) return true
            if (!fallbackFromNativeSurface()) return false
            // Native SurfaceView hardware attempts failed; retry hardware on
            // compatibility SurfaceTexture before falling back to software.
            if (tryCandidates(plan.hardware, useNativeSurface = false)) return true
            if (!allowSoftwareFallback) return false
            if (tryCandidates(plan.software, useNativeSurface = false)) return true
            return tryDefault(useNativeSurface = false)
        }
        // Device exposes no hardware decoder for this MIME.
        if (!allowSoftwareFallback) return false
        if (plan.software.isNotEmpty()) {
            if (tryCandidates(plan.software, useNativeSurface = true)) return true
        } else {
            if (tryDefault(useNativeSurface = true)) return true
        }
        if (!fallbackFromNativeSurface()) return false
        if (plan.software.isNotEmpty() && tryCandidates(plan.software, useNativeSurface = false)) return true
        return tryDefault(useNativeSurface = false)
    }

    // Already targeting compatibility SurfaceTexture (no nativeSurface attached).
    if (plan.hardware.isNotEmpty() && tryCandidates(plan.hardware, useNativeSurface = false)) return true
    if (!allowSoftwareFallback) return false
    if (plan.software.isNotEmpty() && tryCandidates(plan.software, useNativeSurface = false)) return true
    return tryDefault(useNativeSurface = false)
}

/**
 * Safely parses display width and height from an Annex B H.264 or H.265 SPS
 * NAL unit (without start code). Returns null on any malformed, truncated, or
 * out-of-range input so callers can fall back to 1920x1080 without throwing.
 */
internal fun parseVideoDimensions(hevc: Boolean, sps: ByteArray): Pair<Int, Int>? =
    runCatching {
        if (hevc) parseHevcSpsDimensions(sps) else parseAvcSpsDimensions(sps)
    }.getOrNull()

private fun unescapeRbsp(nal: ByteArray, offset: Int): ByteArray {
    if (offset >= nal.size) return ByteArray(0)
    val out = ByteArray(nal.size - offset)
    var outLen = 0
    var zeros = 0
    for (i in offset until nal.size) {
        val b = nal[i].toInt() and 0xff
        if (zeros >= 2 && b == 0x03) {
            zeros = 0
            continue
        }
        out[outLen++] = b.toByte()
        zeros = if (b == 0) zeros + 1 else 0
    }
    return if (outLen == out.size) out else out.copyOf(outLen)
}

private class SpsBitReader(private val data: ByteArray) {
    private var bitPos = 0
    private val totalBits = data.size * 8

    fun readBit(): Int {
        if (bitPos >= totalBits) throw IllegalStateException("eof")
        val byteVal = data[bitPos ushr 3].toInt() and 0xff
        val shift = 7 - (bitPos and 7)
        bitPos++
        return (byteVal ushr shift) and 1
    }

    fun readBits(count: Int): Int {
        if (count < 0 || count > 31 || bitPos + count > totalBits) {
            throw IllegalStateException("eof")
        }
        var result = 0
        for (i in 0 until count) {
            result = (result shl 1) or readBit()
        }
        return result
    }

    fun skipBits(count: Int) {
        if (count < 0 || bitPos + count > totalBits) {
            throw IllegalStateException("eof")
        }
        bitPos += count
    }

    fun readUE(): Int {
        var leadingZeros = 0
        while (readBit() == 0) {
            leadingZeros++
            if (leadingZeros > 30) throw IllegalStateException("ue_overflow")
        }
        if (leadingZeros == 0) return 0
        val suffix = readBits(leadingZeros)
        return ((1 shl leadingZeros) - 1) + suffix
    }

    fun readSE(): Int {
        val codeNum = readUE()
        val sign = if ((codeNum and 1) != 0) 1 else -1
        return sign * ((codeNum + 1) ushr 1)
    }
}

private fun parseAvcSpsDimensions(sps: ByteArray): Pair<Int, Int>? {
    if (sps.size < 4 || (sps[0].toInt() and 0x1f) != 7) return null
    val r = SpsBitReader(unescapeRbsp(sps, 1))
    val profileIdc = r.readBits(8)
    r.skipBits(8) // constraint_set flags + reserved_zero_2bits
    r.skipBits(8) // level_idc
    r.readUE() // seq_parameter_set_id

    var chromaFormatIdc = 1
    var separateColourPlane = false
    if (profileIdc == 100 || profileIdc == 110 || profileIdc == 122 || profileIdc == 244 ||
        profileIdc == 44 || profileIdc == 83 || profileIdc == 86 || profileIdc == 118 ||
        profileIdc == 128 || profileIdc == 138 || profileIdc == 139 || profileIdc == 134 ||
        profileIdc == 135
    ) {
        chromaFormatIdc = r.readUE()
        if (chromaFormatIdc !in 0..3) return null
        if (chromaFormatIdc == 3) separateColourPlane = r.readBit() == 1
        r.readUE() // bit_depth_luma_minus8
        r.readUE() // bit_depth_chroma_minus8
        r.skipBits(1) // qpprime_y_zero_transform_bypass_flag
        if (r.readBit() == 1) { // seq_scaling_matrix_present_flag
            val listCount = if (chromaFormatIdc != 3) 8 else 12
            for (i in 0 until listCount) {
                if (r.readBit() == 1) {
                    val listSize = if (i < 6) 16 else 64
                    var lastScale = 8
                    var nextScale = 8
                    for (j in 0 until listSize) {
                        if (nextScale != 0) {
                            val deltaScale = r.readSE()
                            nextScale = (lastScale + deltaScale + 256) % 256
                        }
                        lastScale = if (nextScale == 0) lastScale else nextScale
                    }
                }
            }
        }
    }

    r.readUE() // log2_max_frame_num_minus4
    when (r.readUE()) { // pic_order_cnt_type
        0 -> r.readUE() // log2_max_pic_order_cnt_lsb_minus4
        1 -> {
            r.skipBits(1) // delta_pic_order_always_zero_flag
            r.readSE() // offset_for_non_ref_pic
            r.readSE() // offset_for_top_to_bottom_field
            val numRefFrames = r.readUE()
            if (numRefFrames < 0 || numRefFrames > 255) return null
            for (i in 0 until numRefFrames) r.readSE()
        }
        2 -> {}
        else -> return null
    }
    r.readUE() // max_num_ref_frames
    r.skipBits(1) // gaps_in_frame_num_value_allowed_flag

    val picWidthInMbsMinus1 = r.readUE().toLong()
    val picHeightInMapUnitsMinus1 = r.readUE().toLong()
    val frameMbsOnlyFlag = r.readBit().toLong()
    if (frameMbsOnlyFlag == 0L) r.skipBits(1) // mb_adaptive_frame_field_flag
    r.skipBits(1) // direct_8x8_inference_flag

    var cropLeft = 0L
    var cropRight = 0L
    var cropTop = 0L
    var cropBottom = 0L
    if (r.readBit() == 1) { // frame_cropping_flag
        cropLeft = r.readUE().toLong()
        cropRight = r.readUE().toLong()
        cropTop = r.readUE().toLong()
        cropBottom = r.readUE().toLong()
    }

    val codedW = (picWidthInMbsMinus1 + 1L) * 16L
    val codedH = (2L - frameMbsOnlyFlag) * (picHeightInMapUnitsMinus1 + 1L) * 16L
    val chromaArrayType = if (separateColourPlane) 0 else chromaFormatIdc
    val subWidthC = if (chromaArrayType == 1 || chromaArrayType == 2) 2L else 1L
    val subHeightC = if (chromaArrayType == 1) 2L else 1L
    val cropUnitX = if (chromaArrayType == 0) 1L else subWidthC
    val cropUnitY = (if (chromaArrayType == 0) 1L else subHeightC) * (2L - frameMbsOnlyFlag)

    val width = codedW - (cropLeft + cropRight) * cropUnitX
    val height = codedH - (cropTop + cropBottom) * cropUnitY
    if (width !in 16L..8192L || height !in 16L..8192L) return null
    return width.toInt() to height.toInt()
}

private fun parseHevcSpsDimensions(sps: ByteArray): Pair<Int, Int>? {
    if (sps.size < 16 || ((sps[0].toInt() ushr 1) and 0x3f) != 33) return null
    val r = SpsBitReader(unescapeRbsp(sps, 2))
    r.skipBits(4) // sps_video_parameter_set_id
    val maxSubLayersMinus1 = r.readBits(3)
    if (maxSubLayersMinus1 > 6) return null
    r.skipBits(1) // sps_temporal_id_nesting_flag

    // profile_tier_level(profilePresentFlag = 1, maxNumSubLayersMinus1)
    r.skipBits(88) // general_profile_space(2) + tier(1) + idc(5) + compat(32) + constraints(48)
    r.skipBits(8) // general_level_idc
    if (maxSubLayersMinus1 > 0) {
        val subProfile = BooleanArray(maxSubLayersMinus1)
        val subLevel = BooleanArray(maxSubLayersMinus1)
        for (i in 0 until maxSubLayersMinus1) {
            subProfile[i] = r.readBit() == 1
            subLevel[i] = r.readBit() == 1
        }
        r.skipBits((8 - maxSubLayersMinus1) * 2) // reserved_zero_2bits
        for (i in 0 until maxSubLayersMinus1) {
            if (subProfile[i]) r.skipBits(88)
            if (subLevel[i]) r.skipBits(8)
        }
    }

    r.readUE() // sps_seq_parameter_set_id
    val chromaFormatIdc = r.readUE()
    if (chromaFormatIdc !in 0..3) return null
    if (chromaFormatIdc == 3) r.skipBits(1) // separate_colour_plane_flag

    val picWidth = r.readUE().toLong()
    val picHeight = r.readUE().toLong()
    var cropLeft = 0L
    var cropRight = 0L
    var cropTop = 0L
    var cropBottom = 0L
    if (r.readBit() == 1) { // conformance_window_flag
        cropLeft = r.readUE().toLong()
        cropRight = r.readUE().toLong()
        cropTop = r.readUE().toLong()
        cropBottom = r.readUE().toLong()
    }

    val subWidthC = if (chromaFormatIdc == 1 || chromaFormatIdc == 2) 2L else 1L
    val subHeightC = if (chromaFormatIdc == 1) 2L else 1L
    val width = picWidth - (cropLeft + cropRight) * subWidthC
    val height = picHeight - (cropTop + cropBottom) * subHeightC
    if (width !in 16L..8192L || height !in 16L..8192L) return null
    return width.toInt() to height.toInt()
}
