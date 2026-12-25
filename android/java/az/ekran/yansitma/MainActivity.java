package az.ekran.yansitma;

import android.app.Activity;
import android.content.*;
import android.content.res.ColorStateList;
import android.graphics.*;
import android.graphics.drawable.*;
import android.net.nsd.*;
import android.net.wifi.WifiManager;
import android.os.*;
import android.provider.Settings;
import android.util.*;
import android.view.*;
import android.widget.*;
import java.io.IOException;
import java.net.*;
import java.security.SecureRandom;
import java.util.concurrent.*;

/** Şəbəkədə özünü elan edir, Mac-ı gözləyir və ekranını tam ekran göstərir. */
public class MainActivity extends Activity implements SurfaceHolder.Callback {
    private static final String TAG = "EkranYansitma";
    private final Handler ui = new Handler(Looper.getMainLooper());
    private FrameLayout root;
    private SurfaceView video;
    private LinearLayout panel;
    private TextView title, text, code;
    private LinearLayout buttons;
    private Button forget;
    private int videoW, videoH;

    private volatile ServerSocket server;
    private volatile Link link;
    private volatile Surface surface;
    private NsdManager.RegistrationListener advert;
    private WifiManager.WifiLock wifi;
    private SharedPreferences prefs;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        prefs = getSharedPreferences("pairings", MODE_PRIVATE);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (Build.VERSION.SDK_INT >= 28) {
            getWindow().getAttributes().layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
        }
        root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        video = new SurfaceView(this);
        video.getHolder().addCallback(this);
        root.addView(video, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        root.addOnLayoutChangeListener((v, l, t, r, bt, ol, ot, or, ob) -> { if (r - l != or - ol || bt - t != ob - ot) ui.post(this::fit); });

        panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setGravity(Gravity.CENTER);
        panel.setBackgroundColor(BACK);
        int pad = dp(32);
        panel.setPadding(pad, pad, pad, pad);
        ImageView icon = new ImageView(this);
        icon.setImageResource(R.drawable.icon);
        panel.addView(icon, new LinearLayout.LayoutParams(dp(72), dp(72)));
        title = label(28, Color.WHITE);
        title.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        text = label(18, Color.rgb(163, 176, 186));
        text.setLineSpacing(0, 1.2f);
        code = label(56, ACCENT);
        code.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
        code.setLetterSpacing(0.15f);
        code.setPadding(dp(32), dp(8), dp(24), dp(8));
        code.setBackground(rounded(CARD, 16));
        buttons = new LinearLayout(this);
        forget = button("Tanış Mac-ları unut", false);
        forget.setOnClickListener(v -> {
            String me = prefs.getString("me", null);
            prefs.edit().clear().putString("me", me).apply();
            Toast.makeText(this, "Növbəti dəfə yenidən kod istənəcək", Toast.LENGTH_SHORT).show();
        });
        for (View v : new View[] {title, text, code, buttons, forget}) {
            LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-2, -2);
            p.setMargins(0, dp(10), 0, dp(10));
            panel.addView(v, p);
        }
        root.addView(panel, new FrameLayout.LayoutParams(-1, -1));
        setContentView(root);
        waiting();
    }

    private int dp(int v) { return Math.round(v * getResources().getDisplayMetrics().density); }
    private TextView label(int sp, int color) {
        TextView t = new TextView(this);
        t.setTextSize(sp);
        t.setTextColor(color);
        t.setGravity(Gravity.CENTER);
        return t;
    }

    // ---- Görünüş

    private static final int BACK = Color.rgb(16, 20, 24), CARD = Color.rgb(32, 40, 48), ACCENT = Color.rgb(79, 195, 161);

    private GradientDrawable rounded(int color, int radius) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(radius));
        return d;
    }
    private Button button(String name, boolean main) {
        Button b = new Button(this);
        b.setText(name);
        b.setAllCaps(false);
        b.setTextSize(18);
        b.setTextColor(main ? Color.rgb(8, 37, 28) : Color.WHITE);
        b.setMinWidth(dp(160));
        b.setMinHeight(dp(56));
        b.setPadding(dp(24), 0, dp(24), 0);
        b.setStateListAnimator(null);
        b.setBackground(new RippleDrawable(ColorStateList.valueOf(Color.argb(70, 255, 255, 255)), rounded(main ? ACCENT : CARD, 14), null));
        return b;
    }

    private void waiting() {
        panel.setVisibility(View.VISIBLE);
        title.setText("Planşet hazırdır");
        text.setText("Mac-da Ekran Yansıtma tətbiqini aç və siyahıdan “" + name() + "” seç.\nİkisi eyni Wi-Fi-da olmalıdır.");
        code.setVisibility(View.GONE);
        buttons.setVisibility(View.GONE);
        forget.setVisibility(View.VISIBLE);
    }

    private void ask(String digits, String mac, BlockingQueue<Boolean> answer) {
        title.setText("“" + mac + "” ekranını göstərmək istəyir");
        text.setText("Bu kodu Mac-da yaz, sonra burada Qəbul et bas.");
        code.setText(digits);
        code.setVisibility(View.VISIBLE);
        forget.setVisibility(View.GONE);
        buttons.removeAllViews();
        for (boolean yes : new boolean[] {false, true}) {
            Button b = button(yes ? "Qəbul et" : "Rədd et", yes);
            b.setOnClickListener(v -> {
                answer.offer(yes);
                buttons.setVisibility(View.GONE);
                text.setText(yes ? "Kodu Mac-da yazıb təsdiqlə." : "");
                if (!yes) dropPending();
            });
            LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-2, -2);
            p.setMargins(dp(8), 0, dp(8), 0);
            buttons.addView(b, p);
        }
        buttons.setVisibility(View.VISIBLE);
    }

    /** Görüntünü nisbətini pozmadan ekranı dolduracaq ölçüyə gətirir. */
    private void fit() {
        if (videoW == 0 || root.getWidth() == 0) return;
        float k = Math.min((float) root.getWidth() / videoW, (float) root.getHeight() / videoH);
        int w = Math.round(videoW * k), h = Math.round(videoH * k);
        ViewGroup.LayoutParams p = video.getLayoutParams();
        if (p.width != w || p.height != h) { p.width = w; p.height = h; video.setLayoutParams(p); }
    }

    @Override public void onWindowFocusChanged(boolean focus) {
        if (!focus) return;
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
            WindowInsetsController c = getWindow().getInsetsController();
            c.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
            c.hide(WindowInsets.Type.systemBars());
        } else {
            root.setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                    | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
        }
    }

    @Override public void surfaceCreated(SurfaceHolder h) { surface = h.getSurface(); }
    @Override public void surfaceChanged(SurfaceHolder h, int f, int w, int he) { surface = h.getSurface(); }
    @Override public void surfaceDestroyed(SurfaceHolder h) { surface = null; dropPending(); }

    // ---- Şəbəkə: yalnız tətbiq ekranda olanda dinləyir

    @Override protected void onStart() {
        super.onStart();
        wifi = ((WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE)).createWifiLock(
                Build.VERSION.SDK_INT >= 29 ? WifiManager.WIFI_MODE_FULL_LOW_LATENCY : WifiManager.WIFI_MODE_FULL_HIGH_PERF, TAG);
        wifi.acquire();
        try {
            ServerSocket s = server = new ServerSocket(0);
            advertise(s.getLocalPort());
            new Thread(() -> serve(s), "server").start();
        } catch (IOException e) {
            text.setText("Şəbəkə açılmadı: " + e.getMessage());
        }
    }

    @Override protected void onStop() {
        super.onStop();
        if (advert != null) getSystemService(NsdManager.class).unregisterService(advert);
        advert = null;
        ServerSocket s = server;
        server = null;
        try { if (s != null) s.close(); } catch (IOException e) { Log.w(TAG, e); }
        dropPending();
        if (wifi.isHeld()) wifi.release();
    }

    private volatile Socket current;
    private void dropPending() {
        Socket s = current;
        // Soketi bağlamaq şəbəkə əməliyyatıdır, əsas axında olmaz.
        if (s != null) new Thread(() -> { try { s.close(); } catch (IOException e) { Log.w(TAG, e); } }).start();
    }

    private String name() {
        String n = Build.VERSION.SDK_INT >= 25 ? Settings.Global.getString(getContentResolver(), Settings.Global.DEVICE_NAME) : null;
        return n == null || n.isEmpty() ? Build.MODEL : n;
    }

    private void advertise(int port) {
        NsdServiceInfo info = new NsdServiceInfo();
        info.setServiceName(name());
        info.setServiceType("_ekranyansitma._tcp");
        info.setPort(port);
        advert = new NsdManager.RegistrationListener() {
            @Override public void onRegistrationFailed(NsdServiceInfo i, int e) { Log.e(TAG, "elan alınmadı " + e); }
            @Override public void onUnregistrationFailed(NsdServiceInfo i, int e) { }
            @Override public void onServiceRegistered(NsdServiceInfo i) { Log.i(TAG, "elan edildi"); }
            @Override public void onServiceUnregistered(NsdServiceInfo i) { }
        };
        getSystemService(NsdManager.class).registerService(info, NsdManager.PROTOCOL_DNS_SD, advert);
    }

    private byte[] me() {
        String s = prefs.getString("me", null);
        if (s == null) {
            byte[] id = new byte[16];
            new SecureRandom().nextBytes(id);
            prefs.edit().putString("me", s = Base64.encodeToString(id, Base64.NO_WRAP)).apply();
        }
        return Base64.decode(s, Base64.NO_WRAP);
    }

    private void serve(ServerSocket s) {
        int fast = Player.maxFps(1920, 1200), mid = Player.maxFps(2304, 1440), sharp = Player.maxFps(2560, 1600);
        Log.i(TAG, "dekoder: 1920x1200=" + fast + " 2304x1440=" + mid + " 2560x1600=" + sharp);
        while (server == s) {
            try (Socket c = s.accept()) {
                current = c;
                if (!Net.isLocal(c.getInetAddress())) continue;
                session(c, fast, mid, sharp);
            } catch (Exception e) {
                if (server == s) Log.i(TAG, "bağlantı bitdi: " + e);
            } finally {
                current = null;
                link = null;
                ui.post(this::waiting);
            }
        }
    }

    private void session(Socket c, int fast, int mid, int sharp) throws Exception {
        BlockingQueue<Boolean> answer = new LinkedBlockingQueue<>();
        Link l = link = new Link(c, me(), fast, mid, sharp, new Link.Store() {
            private String key(byte[] mac) { return "mac:" + Base64.encodeToString(mac, Base64.NO_WRAP); }
            @Override public byte[] get(byte[] mac) {
                String s = prefs.getString(key(mac), null);
                return s == null ? null : Base64.decode(s, Base64.NO_WRAP);
            }
            @Override public void put(byte[] mac, byte[] k) { prefs.edit().putString(key(mac), Base64.encodeToString(k, Base64.NO_WRAP)).apply(); }
        }, new Link.Prompt() {
            @Override public void show(String digits, String mac) { ui.post(() -> ask(digits, mac, answer)); }
            @Override public boolean accepted() throws InterruptedException { return Boolean.TRUE.equals(answer.poll(60, TimeUnit.SECONDS)); }
        });
        ui.post(() -> { waiting(); title.setText("Qoşuldu"); text.setText("Mac-da göstəriləcək ekranı və ya proqramı seç."); });

        Player player = null;
        try {
            while (true) {
                byte[] m = l.receive();
                if (m[0] == 4) l.send(new byte[] {7});
                if (m[0] == 1) {
                    int w = u16(m, 1), h = u16(m, 3), n = u16(m, 5);
                    if (player != null) player.close();
                    player = null;
                    Surface target = surface;
                    if (target == null || !target.isValid()) throw new IOException("ekran yoxdur");
                    player = new Player(target, w, h, Link.cut(m, 7, n), Link.cut(m, 7 + n, m.length - 7 - n), seq -> {
                        try { l.send(Link.join(new byte[] {5}, Link.u32(seq))); } catch (IOException e) { /* oxuyan axın görəcək */ }
                    });
                    ui.post(() -> { videoW = w; videoH = h; fit(); panel.setVisibility(View.GONE); });
                }
                if (m[0] == 2 && player != null) {
                    int seq = u16(m, 1) << 16 | u16(m, 3);
                    if (!player.feed(m, 5, seq)) {
                        Log.w(TAG, "dekoder yenidən açılır");
                        player.close();
                        player = null;
                        l.send(new byte[] {6});
                    }
                }
            }
        } finally { if (player != null) player.close(); }
    }
    private static int u16(byte[] m, int at) { return (m[at] & 0xff) << 8 | (m[at + 1] & 0xff); }
}
