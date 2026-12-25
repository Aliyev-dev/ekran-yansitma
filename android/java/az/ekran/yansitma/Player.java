package az.ekran.yansitma;

import android.media.*;
import android.os.Build;
import android.view.Surface;
import java.nio.ByteBuffer;

/** H.264 kadrlarını planşetin video çipi ilə açır və dərhal ekrana verir. */
final class Player {
    interface Shown { void frame(int seq); }
    private final MediaCodec codec;
    private final Thread output;
    private volatile boolean running = true;

    Player(Surface surface, int w, int h, byte[] sps, byte[] pps, Shown shown) throws Exception {
        MediaFormat f = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h);
        f.setByteBuffer("csd-0", ByteBuffer.wrap(sps));
        f.setByteBuffer("csd-1", ByteBuffer.wrap(pps));
        f.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, Math.max(1 << 20, w * h));
        f.setInteger(MediaFormat.KEY_PRIORITY, 0);
        codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC);
        if (Build.VERSION.SDK_INT >= 30 && codec.getCodecInfo().getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
                .isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)) {
            f.setInteger(MediaFormat.KEY_LOW_LATENCY, 1);
        }
        try {
            codec.configure(f, surface, null, 0);
            codec.start();
        } catch (Exception e) { codec.release(); throw e; }
        output = new Thread(() -> {
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            try {
                while (running) {
                    int i = codec.dequeueOutputBuffer(info, 20_000);
                    if (i < 0) continue;
                    codec.releaseOutputBuffer(i, true);
                    shown.frame((int) info.presentationTimeUs);     // vaxt yerinə kadrın nömrəsi
                }
            } catch (IllegalStateException e) { running = false; }
        }, "decoder");
        output.setPriority(Thread.MAX_PRIORITY);
        output.start();
    }

    /** false: dekoder dayanıb, yenisi lazımdır. */
    boolean feed(byte[] m, int from, int seq) {
        try {
            for (int tries = 0; running && tries < 50; tries++) {
                int i = codec.dequeueInputBuffer(20_000);
                if (i < 0) continue;
                ByteBuffer b = codec.getInputBuffer(i);
                if (m.length - from > b.capacity()) return false;
                b.clear();
                b.put(m, from, m.length - from);
                codec.queueInputBuffer(i, 0, m.length - from, seq & 0xffffffffL, 0);
                return true;
            }
        } catch (IllegalStateException e) { /* aşağıda false */ }
        return false;
    }

    void close() {
        running = false;
        try { output.join(500); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        try { codec.stop(); } catch (IllegalStateException e) { /* artıq dayanıb */ }
        codec.release();
    }

    /** Video çipinin bu ölçüdə bacardığı kadr sayı; dəstəkləmirsə 0. */
    static int maxFps(int w, int h) {
        int best = 0;
        for (MediaCodecInfo c : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (c.isEncoder() || (Build.VERSION.SDK_INT >= 29 && c.isSoftwareOnly())) continue;
            try {
                MediaCodecInfo.VideoCapabilities v = c.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).getVideoCapabilities();
                if (v.isSizeSupported(w, h)) best = Math.max(best, v.getSupportedFrameRatesFor(w, h).getUpper().intValue());
            } catch (IllegalArgumentException e) { /* bu kodek H.264 deyil */ }
        }
        return Math.min(best, 240);
    }
}
