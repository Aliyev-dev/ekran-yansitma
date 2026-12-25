package az.ekran.yansitma;

import java.net.*;
import java.util.Collections;

/** Qoşulan cihaz eyni yerli şəbəkədədirmi? Android-dən asılı deyil. */
final class Net {
    static boolean isLocal(InetAddress a) {
        if (a.isSiteLocalAddress() || a.isLinkLocalAddress() || a.isLoopbackAddress()) return true;
        if (a instanceof Inet6Address && (a.getAddress()[0] & 0xfe) == 0xfc) return true;       // fc00::/7
        // Ev şəbəkəsində qlobal IPv6 ünvanı da ola bilər: şəbəkə hissəsi bizimki ilə eynidirsə, yerlidir.
        try {
            for (NetworkInterface n : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                for (InterfaceAddress mine : n.getInterfaceAddresses()) {
                    if (samePrefix(a, mine.getAddress(), mine.getNetworkPrefixLength())) return true;
                }
            }
        } catch (SocketException e) { /* siyahı alınmadı: yerli saymırıq */ }
        return false;
    }

    static boolean samePrefix(InetAddress a, InetAddress b, int bits) {
        byte[] x = a.getAddress(), y = b.getAddress();
        if (x.length != y.length || bits <= 0 || bits > x.length * 8) return false;
        for (int i = 0; i < bits; i++) {
            if (((x[i / 8] ^ y[i / 8]) >> (7 - i % 8) & 1) != 0) return false;
        }
        return true;
    }
}
