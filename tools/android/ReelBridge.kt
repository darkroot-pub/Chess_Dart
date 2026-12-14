package com.darkroot.darkchess

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.provider.OpenableColumns
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

/**
 * Video export for the admin "Reel Studio": H.264 video from RGBA frames sent by Dart, AAC audio from PCM, muxed into
 * an MP4 and saved to Movies/DarkChess. Everything uses the phone's own MediaCodec/MediaMuxer (no extra library).
 */
class ReelBridge(private val activity: Activity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val io = Executors.newSingleThreadExecutor()
    private val channel = MethodChannel(messenger, "darkchess/reel")

    private var vCodec: MediaCodec? = null
    private var vMuxer: MediaMuxer? = null
    private var vSurface: Surface? = null
    private var vBitmap: Bitmap? = null
    private var vTrack = -1
    private var vStarted = false
    private var vFrames = 0L
    private var vFps = 30
    private val vInfo = MediaCodec.BufferInfo()

    private var pending: MethodChannel.Result? = null
    private val pickCode = 7421

    init {
        channel.setMethodCallHandler(this)
    }

    // ------------------------------------------------------------------ file picker (music, intro pictures / video)
    private fun pick(kind: String, multiple: Boolean, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "A file picker is already open", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
        intent.addCategory(Intent.CATEGORY_OPENABLE)
        intent.type = when (kind) {
            "audio" -> "audio/*"
            "video" -> "video/*"
            else -> "image/*"
        }
        if (multiple) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        pending = result
        activity.startActivityForResult(intent, pickCode)
    }

    /** Called by MainActivity. Copies the chosen files into the app cache so Dart can read them by path. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != pickCode) return false
        val res = pending
        pending = null
        if (res == null) return true
        if (resultCode != Activity.RESULT_OK || data == null) {
            res.success(ArrayList<HashMap<String, String>>())
            return true
        }
        val uris = ArrayList<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
        } else if (data.data != null) {
            uris.add(data.data!!)
        }
        io.execute {
            try {
                val out = ArrayList<HashMap<String, String>>()
                for ((i, uri) in uris.withIndex()) {
                    var name = "file"
                    activity.contentResolver.query(uri, null, null, null, null)?.use { c ->
                        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0 && c.moveToFirst()) name = c.getString(idx) ?: "file"
                    }
                    val dest = File(activity.cacheDir, "reel_pick_" + System.nanoTime() + "_" + i)
                    activity.contentResolver.openInputStream(uri)!!.use { input ->
                        dest.outputStream().use { input.copyTo(it) }
                    }
                    val m = HashMap<String, String>()
                    m["path"] = dest.absolutePath
                    m["name"] = name
                    out.add(m)
                }
                activity.runOnUiThread { res.success(out) }
            } catch (e: Throwable) {
                activity.runOnUiThread { res.error("pick", e.message ?: e.toString(), null) }
            }
        }
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "pickFile") {
            pick(call.argument<String>("kind") ?: "image", call.argument<Boolean>("multiple") ?: false, result)
            return
        }
        io.execute {
            try {
                var out: Any? = null
                when (call.method) {
                    "videoStart" -> videoStart(
                        call.argument<String>("path")!!,
                        call.argument<Int>("width")!!,
                        call.argument<Int>("height")!!,
                        call.argument<Int>("fps")!!,
                        call.argument<Int>("bitrate")!!
                    )
                    "videoFrame" -> videoFrame(call.argument<ByteArray>("rgba")!!)
                    "videoFinish" -> videoFinish()
                    "videoAbort" -> videoAbort()
                    "audioEncode" -> audioEncode(
                        call.argument<String>("path")!!,
                        call.argument<ByteArray>("pcm")!!,
                        call.argument<Int>("sampleRate")!!
                    )
                    "mux" -> mux(
                        call.argument<String>("video")!!,
                        call.argument<String>("audio")!!,
                        call.argument<String>("out")!!
                    )
                    "saveToGallery" -> out = saveToGallery(call.argument<String>("path")!!, call.argument<String>("name")!!)
                    "share" -> share(call.argument<String>("uri")!!)
                    "audioInfo" -> out = audioInfo(call.argument<String>("path")!!)
                    "decodeAudio" -> out = decodeAudio(
                        call.argument<String>("path")!!,
                        call.argument<Double>("start")!!,
                        call.argument<Double>("seconds")!!
                    )
                    "videoFrames" -> out = videoFrames(call.argument<String>("path")!!, call.argument<Int>("count")!!)
                    else -> {
                        activity.runOnUiThread { result.notImplemented() }
                        return@execute
                    }
                }
                activity.runOnUiThread { result.success(out) }
            } catch (e: Throwable) {
                videoAbort()
                activity.runOnUiThread { result.error("reel", e.message ?: e.toString(), null) }
            }
        }
    }

    // ------------------------------------------------------------------ video
    private fun videoStart(path: String, w: Int, h: Int, fps: Int, bitrate: Int) {
        videoAbort()
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h)
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        format.setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
        format.setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        vSurface = codec.createInputSurface()
        codec.start()
        vCodec = codec
        File(path).delete()
        vMuxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        vTrack = -1
        vStarted = false
        vFrames = 0
        vFps = fps
        vBitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    }

    private fun videoFrame(rgba: ByteArray) {
        val bmp = vBitmap ?: throw IllegalStateException("Encoder not started")
        val surface = vSurface ?: throw IllegalStateException("Encoder not started")
        bmp.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
        val canvas = surface.lockHardwareCanvas()
        try {
            canvas.drawBitmap(bmp, 0f, 0f, null)
        } finally {
            surface.unlockCanvasAndPost(canvas)
        }
        drain(false)
    }

    private fun drain(end: Boolean) {
        val codec = vCodec ?: return
        val muxer = vMuxer ?: return
        if (end) codec.signalEndOfInputStream()
        var spins = 0
        while (true) {
            val idx = codec.dequeueOutputBuffer(vInfo, if (end) 10000L else 0L)
            if (idx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!end) return
                spins++
                if (spins > 1000) return
            } else if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                vTrack = muxer.addTrack(codec.outputFormat)
                muxer.start()
                vStarted = true
            } else if (idx >= 0) {
                val buf = codec.getOutputBuffer(idx)
                if ((vInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) vInfo.size = 0
                if (buf != null && vInfo.size > 0 && vStarted) {
                    buf.position(vInfo.offset)
                    buf.limit(vInfo.offset + vInfo.size)
                    // frames were rendered faster than real time: stamp them at an exact frame rate
                    vInfo.presentationTimeUs = vFrames * 1000000L / vFps
                    vFrames++
                    muxer.writeSampleData(vTrack, buf, vInfo)
                }
                val eos = (vInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                codec.releaseOutputBuffer(idx, false)
                if (eos) return
            }
        }
    }

    private fun videoFinish() {
        drain(true)
        videoAbort()
    }

    private fun videoAbort() {
        try { vCodec?.stop() } catch (e: Throwable) {}
        try { vCodec?.release() } catch (e: Throwable) {}
        try { vSurface?.release() } catch (e: Throwable) {}
        try { if (vStarted) vMuxer?.stop() } catch (e: Throwable) {}
        try { vMuxer?.release() } catch (e: Throwable) {}
        try { vBitmap?.recycle() } catch (e: Throwable) {}
        vCodec = null
        vSurface = null
        vMuxer = null
        vBitmap = null
        vStarted = false
    }

    // ------------------------------------------------------------------ audio
    private fun audioEncode(path: String, pcm: ByteArray, sampleRate: Int) {
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, 1)
        format.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
        format.setInteger(MediaFormat.KEY_BIT_RATE, 128000)
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        File(path).delete()
        val muxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var track = -1
        var started = false
        val info = MediaCodec.BufferInfo()
        var offset = 0
        var inputDone = false
        var outputDone = false
        try {
            while (!outputDone) {
                if (!inputDone) {
                    val ii = codec.dequeueInputBuffer(10000L)
                    if (ii >= 0) {
                        val ib = codec.getInputBuffer(ii)!!
                        ib.clear()
                        val n = (minOf(ib.capacity(), pcm.size - offset) / 2) * 2
                        if (n <= 0) {
                            val endUs = (pcm.size / 2L) * 1000000L / sampleRate
                            codec.queueInputBuffer(ii, 0, 0, endUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            ib.put(pcm, offset, n)
                            val pts = (offset / 2L) * 1000000L / sampleRate
                            codec.queueInputBuffer(ii, 0, n, pts, 0)
                            offset += n
                        }
                    }
                }
                val oi = codec.dequeueOutputBuffer(info, 10000L)
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    track = muxer.addTrack(codec.outputFormat)
                    muxer.start()
                    started = true
                } else if (oi >= 0) {
                    val ob = codec.getOutputBuffer(oi)
                    if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) info.size = 0
                    if (ob != null && info.size > 0 && started) {
                        ob.position(info.offset)
                        ob.limit(info.offset + info.size)
                        muxer.writeSampleData(track, ob, info)
                    }
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outputDone = true
                    codec.releaseOutputBuffer(oi, false)
                }
            }
        } finally {
            try { codec.stop() } catch (e: Throwable) {}
            codec.release()
            try { if (started) muxer.stop() } catch (e: Throwable) {}
            muxer.release()
        }
    }

    // ------------------------------------------------------------------ mux video + audio
    private fun firstTrack(ex: MediaExtractor, prefix: String): Int {
        for (i in 0 until ex.trackCount) {
            val mime = ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith(prefix)) return i
        }
        throw IllegalStateException("No $prefix track in the file")
    }

    private fun writeOne(ex: MediaExtractor, muxer: MediaMuxer, track: Int, buf: ByteBuffer, info: MediaCodec.BufferInfo) {
        buf.clear()
        val size = ex.readSampleData(buf, 0)
        if (size < 0) return
        info.offset = 0
        info.size = size
        info.presentationTimeUs = ex.sampleTime
        info.flags = if ((ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
        muxer.writeSampleData(track, buf, info)
    }

    private fun mux(video: String, audio: String, out: String) {
        File(out).delete()
        val vEx = MediaExtractor()
        val aEx = MediaExtractor()
        val muxer = MediaMuxer(out, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var started = false
        try {
            vEx.setDataSource(video)
            aEx.setDataSource(audio)
            val vIn = firstTrack(vEx, "video/")
            val aIn = firstTrack(aEx, "audio/")
            vEx.selectTrack(vIn)
            aEx.selectTrack(aIn)
            val vOut = muxer.addTrack(vEx.getTrackFormat(vIn))
            val aOut = muxer.addTrack(aEx.getTrackFormat(aIn))
            muxer.start()
            started = true
            val buf = ByteBuffer.allocate(1 shl 20)
            val info = MediaCodec.BufferInfo()
            while (true) {
                val vt = vEx.sampleTime
                val at = aEx.sampleTime
                if (vt < 0 && at < 0) break
                if (at < 0 || (vt >= 0 && vt <= at)) {
                    writeOne(vEx, muxer, vOut, buf, info)
                    vEx.advance()
                } else {
                    writeOne(aEx, muxer, aOut, buf, info)
                    aEx.advance()
                }
            }
        } finally {
            try { if (started) muxer.stop() } catch (e: Throwable) {}
            muxer.release()
            vEx.release()
            aEx.release()
        }
    }

    // ------------------------------------------------------------------ gallery + share
    private fun saveToGallery(path: String, name: String): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return path
        val resolver = activity.contentResolver
        val values = ContentValues()
        values.put(MediaStore.Video.Media.DISPLAY_NAME, name)
        values.put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
        values.put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/DarkChess")
        values.put(MediaStore.Video.Media.IS_PENDING, 1)
        val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Could not create the video in Movies")
        resolver.openOutputStream(uri)!!.use { os ->
            File(path).inputStream().use { it.copyTo(os) }
        }
        values.clear()
        values.put(MediaStore.Video.Media.IS_PENDING, 0)
        resolver.update(uri, values, null, null)
        return uri.toString()
    }

    private fun share(uri: String) {
        val intent = Intent(Intent.ACTION_SEND)
        intent.type = "video/mp4"
        intent.putExtra(Intent.EXTRA_STREAM, Uri.parse(uri))
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val chooser = Intent.createChooser(intent, "Share video")
        chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.runOnUiThread { activity.startActivity(chooser) }
    }

    // ------------------------------------------------------------------ own music: length + decode to 44.1 kHz mono PCM
    private fun audioInfo(path: String): HashMap<String, Any> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            val ms = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val m = HashMap<String, Any>()
            m["seconds"] = ms / 1000.0
            return m
        } finally {
            r.release()
        }
    }

    private fun decodeAudio(path: String, startSec: Double, seconds: Double): ByteArray {
        val target = (seconds * 44100).toInt()
        val out = ShortArray(target)
        val ex = MediaExtractor()
        ex.setDataSource(path)
        val track = firstTrack(ex, "audio/")
        ex.selectTrack(track)
        val fmt = ex.getTrackFormat(track)
        val mime = fmt.getString(MediaFormat.KEY_MIME)!!
        var rate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var floatPcm = false
        if (startSec > 0.05) ex.seekTo((startSec * 1000000.0).toLong(), MediaExtractor.SEEK_TO_CLOSEST_SYNC)
        val codec = MediaCodec.createDecoderByType(mime)
        codec.configure(fmt, null, null, 0)
        codec.start()
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        var inFrames = 0L
        var spins = 0
        try {
            while (!outputDone) {
                if (!inputDone) {
                    val ii = codec.dequeueInputBuffer(10000L)
                    if (ii >= 0) {
                        val ib = codec.getInputBuffer(ii)!!
                        val size = ex.readSampleData(ib, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(ii, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(ii, 0, size, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val oi = codec.dequeueOutputBuffer(info, 10000L)
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val nf = codec.outputFormat
                    rate = nf.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = nf.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    floatPcm = nf.containsKey("pcm-encoding") && nf.getInteger("pcm-encoding") == 4
                } else if (oi >= 0) {
                    val ob = codec.getOutputBuffer(oi)
                    if (ob != null && info.size > 0) {
                        ob.position(info.offset)
                        ob.limit(info.offset + info.size)
                        ob.order(ByteOrder.LITTLE_ENDIAN)
                        val bytesPer = if (floatPcm) 4 else 2
                        val frames = info.size / (bytesPer * channels)
                        val ratio = 44100.0 / rate
                        for (f in 0 until frames) {
                            var acc = 0.0
                            for (c in 0 until channels) {
                                acc += if (floatPcm) ob.getFloat() * 32767.0 else ob.getShort().toDouble()
                            }
                            val v = (acc / channels).toInt().coerceIn(-32768, 32767).toShort()
                            val o0 = Math.floor((inFrames + f) * ratio).toInt()
                            val o1 = Math.floor((inFrames + f + 1) * ratio).toInt()
                            var o = o0
                            while (o < o1) {
                                if (o in 0 until target) out[o] = v
                                o++
                            }
                        }
                        inFrames += frames
                    }
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outputDone = true
                    codec.releaseOutputBuffer(oi, false)
                    if (Math.floor(inFrames * (44100.0 / rate)) >= target) outputDone = true
                } else if (oi == MediaCodec.INFO_TRY_AGAIN_LATER && inputDone) {
                    spins++
                    if (spins > 300) outputDone = true
                }
            }
        } finally {
            try { codec.stop() } catch (e: Throwable) {}
            codec.release()
            ex.release()
        }
        val bb = ByteBuffer.allocate(target * 2).order(ByteOrder.LITTLE_ENDIAN)
        bb.asShortBuffer().put(out)
        return bb.array()
    }

    // ------------------------------------------------------------------ own intro video: a few frames as JPEG
    private fun videoFrames(path: String, count: Int): ArrayList<ByteArray> {
        val r = MediaMetadataRetriever()
        val out = ArrayList<ByteArray>()
        try {
            r.setDataSource(path)
            val durMs = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 1000L
            for (i in 0 until count) {
                val frac = 0.10 + 0.78 * (i.toDouble() / Math.max(1, count - 1))
                var bmp = r.getFrameAtTime((durMs * frac * 1000.0).toLong(), MediaMetadataRetriever.OPTION_CLOSEST_SYNC) ?: continue
                val longest = Math.max(bmp.width, bmp.height)
                if (longest > 1920) {
                    val s = 1920.0 / longest
                    bmp = Bitmap.createScaledBitmap(bmp, (bmp.width * s).toInt(), (bmp.height * s).toInt(), true)
                }
                val bos = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, 88, bos)
                out.add(bos.toByteArray())
            }
        } finally {
            r.release()
        }
        return out
    }
}
