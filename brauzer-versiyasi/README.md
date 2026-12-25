# Ekran yansıtma

Mac ekranını eyni Wi-Fi-dakı planşetin brauzerində göstərir. Vaxt limiti, reklam və əlavə paket yoxdur.

## İşə salmaq

1. Mac-da: `npm start`
2. Mac-da Chrome ilə `http://localhost:8090/send` aç, **Ekranı paylaş** bas, **Entire Screen** seç.
3. Planşetdə Chrome ilə terminalda görünən ünvanı aç (məsələn, `http://192.168.1.5:8090`) və PIN-i yaz.

Görüntüyə toxunanda tam ekran açılır və bağlanır. PIN hər işə salmada dəyişir.

## Necə işləyir

```
Mac (sender.js) --siqnal--> server.js --siqnal--> Planşet (viewer.js)
       \_____________ video (WebRTC, şifrəli) _____________/
```

| Fayl | Vəzifəsi |
|---|---|
| `server.js` | Səhifələri verir, PIN-i yoxlayır, iki cihazı tanış edir |
| `public/sender.js` | Ekranı götürür (`getDisplayMedia`) və göndərir |
| `public/viewer.js` | PIN ilə girir, görüntünü göstərir |
| `server.test.js` | Təhlükəsizlik testləri: `npm test` |

## Təhlükəsizlik

- Təsadüfi 6 rəqəmli PIN; 5 səhv cəhddən sonra 1 dəqiqəlik, cəmi 50-dən sonra tam bloklama.
- Göndərmə səhifəsi və PIN yalnız Mac-ın özündən açılır.
- `Host` və `Origin` yoxlanır (DNS rebinding və CSRF-ə qarşı).
- Yalnız yerli şəbəkə ünvanları qəbul edilir.

**Məlum zəiflik:** səhifə HTTP ilə açılır, ona görə eyni Wi-Fi-ı dinləyən biri PIN-i görə, trafikə müdaxilə edə bilər. Ev şəbəkəsində istifadə et, açıq Wi-Fi-da yox. Həlli: HTTPS.

## Vəziyyəti

Bu, ilk versiyadır və ayrıca işləyir. Avtomatik tapma, uçdan-uca yoxlanan şifrə və Android tətbiqi əsas versiyadadır (`../README.md`). Burada qalan işlər:

- [ ] HTTPS
- [ ] Səs
