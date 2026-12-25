# Ekran Yansıtma

[English](README.md) | Azərbaycanca

Mac üçün simsiz ikinci ekran: Android planşeti eyni Wi-Fi üzərindən Mac-ın ayrıca ekranına çevirir. AirPlay istifadə etmir, ona görə televizor eyni vaxtda AirPlay ilə qoşulu qala bilir.

[![Mac tətbiqini yüklə](sekiller/mac-yukle.svg)](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma-Mac.zip) [![Android APK yüklə](sekiller/apk-yukle.svg)](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma.apk)

Hər iki tətbiq lazımdır: biri Mac-da (Apple Silicon, macOS 15+), biri planşetdə (Android 8+).

<p>
  <img src="sekiller/panel.png" width="340" alt="Mac paneli: sürət, gecikmə, planşetin yeri və görüntü seçimi">
  <img src="sekiller/kod.png" width="340" alt="Mac paneli: planşetdəki 6 rəqəmli kodun yazılması">
</p>

*Mac paneli, nümunə məlumatla.*

## Qurmaq

- **Planşet:** planşetdə [APK-nı yüklə](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma.apk), aç və quraşdır (Android 8+). Android brauzerdən quraşdırmaya icazə istəyəcək.
- **Mac:** [zip faylını yüklə](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma-Mac.zip), aç və **Ekran Yansitma** tətbiqini Applications qovluğuna köçür (Apple Silicon, macOS 15+).
- **Mac-da ilk açılış:** tətbiq Apple tərəfindən yoxlanmayıb (notarized deyil), ona görə macOS onu bloklayır. System Settings → Privacy & Security səhifəsində aşağı düş və **Open Anyway** bas. Bunu yalnız layihəyə güvənirsənsə et; istəsən, tətbiqi özün [yığa](#yığmaq) bilərsən.

## İstifadə

1. Planşetdə Ekran Yansıtma tətbiqini aç.
2. Mac-da tətbiqi aç. İkonu yuxarı menyu sətrində görünür.
3. İlk dəfə planşeti seç, planşetdəki 6 rəqəmli kodu Mac-da yaz, planşetdə **Qəbul et** bas. Sonra özü qoşulur.
4. **Planşetə göndər** siyahısından pəncərə seç və ya pəncərəni planşetə sürüşdür.

**Planşetin yeri:** paneldə Solda, Sağda, Yuxarıda və ya Aşağıda seç; pəncərəni o tərəfə sürüşdürəndə planşetə keçir.

**Görüntü** seçimi: “Axıcı” 1920×1200, “Ən aydın” 2560×1600 və ya 2304×1440 (Retina; planşetin video çipinin açdığı ən böyüyü seçilir).

Mac icazələri: **Ekran yazma** (planşet ekranını götürmək), **Erişilebilirlik** (yalnız pəncərəni bir kliklə göndərmək üçün, məcburi deyil).

## Kod

| Fayl | Vəzifəsi |
|---|---|
| `mac/App.swift` | Qoşulma, ekranın götürülməsi |
| `mac/Panel.swift` | Menyu panelinin görünüşü |
| `mac/TabletDisplay.swift`, `VirtualDisplay.h` | Planşet üçün virtual Mac ekranı |
| `mac/Side.swift` | Planşet ekranının Mac-a görə yeri |
| `mac/Windows.swift` | Pəncərə siyahısı və planşetə köçürmə |
| `mac/Streamer.swift` | H.264 kodlama və kadrların növbəsi |
| `mac/Link.swift` | Şifrəli bağlantı (Mac tərəfi) |
| `android/.../Link.java` | Şifrəli bağlantı (planşet tərəfi) |
| `android/.../Net.java` | Qoşulan cihazın yerli şəbəkədə olduğunu yoxlayır |
| `android/.../Player.java` | Görüntünün açılması |
| `android/.../MainActivity.java` | Planşet ekranı, şəbəkədə görünmə |
| `testler/` | Mac və planşet kodunun birgə testi |
| `brauzer-versiyasi/` | İlk versiya: WebRTC ilə brauzerdə göstərmə |

## Yığmaq

- `mac/build.sh`: Xcode lazımdır.
- `android/build.sh`: Android Studio, SDK 36 və build-tools 36.0.0 lazımdır.
- `testler/run.sh`: tanışlığı və şifrəni planşetsiz yoxlayır. `Link.swift` və ya `Link.java` dəyişəndə mütləq işə sal.

`android/dev.keystore` imza açarıdır, ilk yığmada özü yaranır. İtirmə və heç kimlə paylaşma: yeni APK köhnənin üstünə yalnız eyni açarla qurulur. `.gitignore` onu Git-dən kənarda saxlayır.

## Təhlükəsizlik

Hər bağlantıda yeni ECDH açarı yaranır, məlumat AES-GCM ilə şifrələnir. İlk tanışlıqda 6 rəqəmli kod ortada başqa cihaz olmadığını yoxlayır.

## Məhdudiyyətlər

- Səs planşetə getmir.
- Virtual ekran Apple-ın sənədləşdirmədiyi `CGVirtualDisplay` sinfindən istifadə edir, macOS yenilənəndə pozula bilər.
