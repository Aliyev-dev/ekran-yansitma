package az.ekran.yansitma;

import java.net.*;
import java.util.*;

/** Testin planşet tərəfi: əsl Link.java ilə ardıcıl bağlantıları qəbul edir. Hər arqument bir bağlantıdır: yes / no. */
final class TabletSide {
    public static void main(String[] args) throws Exception {
        check(Net.samePrefix(ip("2001:db8:1:2::5"), ip("2001:db8:1:2:aaaa::9"), 64), "eyni /64");
        check(!Net.samePrefix(ip("2001:db8:1:2::5"), ip("2001:db8:1:3::5"), 64), "başqa /64");
        check(!Net.samePrefix(ip("192.168.1.5"), ip("2001:db8::1"), 24), "IPv4 və IPv6");
        check(Net.isLocal(ip("192.168.1.5")) && Net.isLocal(ip("fd00::1")) && Net.isLocal(ip("fe80::1")), "yerli ünvanlar");
        check(!Net.isLocal(ip("8.8.8.8")), "internet ünvanı");

        Map<String, byte[]> known = new HashMap<>();
        byte[] me = new byte[16];
        me[0] = 7;
        try (ServerSocket server = new ServerSocket(0, 5, InetAddress.getLoopbackAddress())) {
            say("PORT " + server.getLocalPort());
            for (String answer : args) {
                try (Socket s = server.accept()) {
                    Link l = new Link(s, me, 240, 66, 0, new Link.Store() {
                        @Override public byte[] get(byte[] mac) { return known.get(Arrays.toString(mac)); }
                        @Override public void put(byte[] mac, byte[] key) { known.put(Arrays.toString(mac), key); }
                    }, new Link.Prompt() {
                        @Override public void show(String code, String mac) { say("CODE " + code + " " + mac); }
                        @Override public boolean accepted() { return answer.equals("yes"); }
                    });
                    say("OPEN");
                    while (true) l.send(java.security.MessageDigest.getInstance("SHA-256").digest(l.receive()));
                } catch (Exception e) { say("END " + e.getMessage()); }
            }
        }
    }
    private static InetAddress ip(String s) throws UnknownHostException { return InetAddress.getByName(s); }
    private static void say(String s) { System.out.println(s); System.out.flush(); }
    private static void check(boolean ok, String what) { if (!ok) { say("FAIL " + what); System.exit(1); } }
}
