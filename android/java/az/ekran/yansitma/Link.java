package az.ekran.yansitma;

import java.io.*;
import java.math.BigInteger;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.interfaces.ECPublicKey;
import java.security.spec.*;
import java.util.Arrays;
import javax.crypto.*;
import javax.crypto.spec.*;

/** Mac ilə şifrəli bağlantı. Mac-dakı qarşılığı: mac/Link.swift. Android-dən asılı deyil. */
final class Link implements Closeable {
    interface Store { byte[] get(byte[] mac); void put(byte[] mac, byte[] key); }
    interface Prompt { void show(String code, String macName); boolean accepted() throws InterruptedException; }

    private static final int MAX_FRAME = 8 << 20;
    private final Socket socket;
    private final DataInputStream in;
    private final OutputStream out;
    private SecretKeySpec sendKey, recvKey;
    private long sendCount, recvCount;

    /** Tanışlığı bitirir və hazır bağlantı qaytarır; alınmasa, xəta atır. */
    Link(Socket socket, byte[] me, int fps1920, int fps2304, int fps2560, Store store, Prompt prompt) throws Exception {
        this.socket = socket;
        socket.setTcpNoDelay(true);
        socket.setSoTimeout(5000);
        in = new DataInputStream(new BufferedInputStream(socket.getInputStream(), 1 << 16));
        out = socket.getOutputStream();

        byte[] m1 = readRaw(256);
        if (m1.length < 52 || !Arrays.equals(cut(m1, 0, 4), utf("EKR1"))) throw new IOException("version");
        byte[] mac = cut(m1, 4, 16), commit = cut(m1, 20, 32);
        String name = new String(m1, 52, m1.length - 52, StandardCharsets.UTF_8).replaceAll("\\p{Cntrl}", "");

        KeyPairGenerator gen = KeyPairGenerator.getInstance("EC");
        gen.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair mine = gen.generateKeyPair();
        ECParameterSpec curve = ((ECPublicKey) mine.getPublic()).getParams();
        byte[] nonce = new byte[16];
        new SecureRandom().nextBytes(nonce);
        byte[] old = store.get(mac);
        byte[] m2 = join(encode((ECPublicKey) mine.getPublic()), nonce, me, new byte[] {(byte) (old != null ? 1 : 0)}, u16(fps2304 << 8 | fps1920), u16(fps2560));
        writeRaw(m2);
        byte[] m3 = readRaw(256);
        if (m3.length != 81 || !MessageDigest.isEqual(sha(m3), commit)) throw new IOException("commit");

        KeyAgreement ka = KeyAgreement.getInstance("ECDH");
        ka.init(mine.getPrivate());
        ka.doPhase(decode(cut(m3, 0, 65), curve), true);
        byte[] th = sha(join(u32(m1.length), m1, u32(m2.length), m2, u32(m3.length), m3));
        byte[] keys = hkdf(ka.generateSecret(), th, utf("ekran1"), 96);
        recvKey = new SecretKeySpec(cut(keys, 0, 32), "AES");
        sendKey = new SecretKeySpec(cut(keys, 32, 32), "AES");

        byte[] auth = receive();
        if (auth.length != 34 || auth[0] != 10) throw new IOException("auth");
        if (auth[1] == 1 && old != null && MessageDigest.isEqual(cut(auth, 2, 32), hmac(old, utf("mac"), th))) {
            send(join(new byte[] {11, 1}, hmac(old, utf("tab"), th)));
            return;
        }
        send(new byte[] {11, 0});
        long sas = ByteBuffer.wrap(sha(join(utf("sas"), th))).getInt() & 0xffffffffL;
        prompt.show(String.format(java.util.Locale.ROOT, "%06d", sas % 1_000_000), name);
        socket.setSoTimeout(90_000);
        byte[] ok = receive();                       // Mac-da kod düzgün yazıldı
        if (ok.length != 1 || ok[0] != 12) throw new IOException("code");
        if (!prompt.accepted()) throw new IOException("rejected");
        store.put(mac, cut(keys, 64, 32));
        send(new byte[] {13});
        socket.setSoTimeout(5000);
    }

    synchronized void send(byte[] d) throws IOException {
        try { writeRaw(crypt(Cipher.ENCRYPT_MODE, sendKey, sendCount++, d)); }
        catch (GeneralSecurityException e) { throw new IOException(e); }
    }

    byte[] receive() throws IOException {
        byte[] d = readRaw(MAX_FRAME);
        try { return crypt(Cipher.DECRYPT_MODE, recvKey, recvCount++, d); }
        catch (GeneralSecurityException e) { throw new IOException(e); }
    }

    @Override public void close() throws IOException { socket.close(); }

    private byte[] readRaw(int max) throws IOException {
        int n = in.readInt();
        if (n <= 0 || n > max) throw new IOException("length");
        byte[] d = new byte[n];
        in.readFully(d);
        return d;
    }
    private void writeRaw(byte[] d) throws IOException { out.write(join(u32(d.length), d)); out.flush(); }

    private static byte[] crypt(int mode, SecretKeySpec key, long count, byte[] d) throws GeneralSecurityException {
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(mode, key, new GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(count).array()));
        return c.doFinal(d);
    }

    // Açarın 65 baytlıq yazılışı: 04 + X + Y
    private static byte[] encode(ECPublicKey k) {
        return join(new byte[] {4}, fixed(k.getW().getAffineX()), fixed(k.getW().getAffineY()));
    }
    private static byte[] fixed(BigInteger v) {
        byte[] raw = v.toByteArray(), r = new byte[32];
        int n = Math.min(raw.length, 32);
        System.arraycopy(raw, raw.length - n, r, 32 - n, n);
        return r;
    }
    private static PublicKey decode(byte[] d, ECParameterSpec curve) throws GeneralSecurityException {
        BigInteger x = new BigInteger(1, cut(d, 1, 32)), y = new BigInteger(1, cut(d, 33, 32));
        BigInteger p = ((ECFieldFp) curve.getCurve().getField()).getP();
        BigInteger right = x.pow(3).add(curve.getCurve().getA().multiply(x)).add(curve.getCurve().getB()).mod(p);
        if (d[0] != 4 || x.compareTo(p) >= 0 || y.compareTo(p) >= 0 || !y.pow(2).mod(p).equals(right)) throw new InvalidKeyException("point");
        return KeyFactory.getInstance("EC").generatePublic(new ECPublicKeySpec(new ECPoint(x, y), curve));
    }

    private static byte[] hkdf(byte[] secret, byte[] salt, byte[] info, int n) throws GeneralSecurityException {
        byte[] prk = hmac(salt, secret), t = {}, r = {};
        for (byte i = 1; r.length < n; i++) { t = hmac(prk, t, info, new byte[] {i}); r = join(r, t); }
        return cut(r, 0, n);
    }
    private static byte[] hmac(byte[] key, byte[]... parts) throws GeneralSecurityException {
        Mac m = Mac.getInstance("HmacSHA256");
        m.init(new SecretKeySpec(key, "HmacSHA256"));
        for (byte[] p : parts) m.update(p);
        return m.doFinal();
    }
    private static byte[] sha(byte[] d) throws GeneralSecurityException { return MessageDigest.getInstance("SHA-256").digest(d); }
    static byte[] utf(String s) { return s.getBytes(StandardCharsets.UTF_8); }
    static byte[] cut(byte[] d, int from, int n) { return Arrays.copyOfRange(d, from, from + n); }
    static byte[] u32(int v) { return ByteBuffer.allocate(4).putInt(v).array(); }
    static byte[] u16(int v) { return ByteBuffer.allocate(2).putShort((short) v).array(); }
    static byte[] join(byte[]... parts) {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        for (byte[] p : parts) o.write(p, 0, p.length);
        return o.toByteArray();
    }
}
