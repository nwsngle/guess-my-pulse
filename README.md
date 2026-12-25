# Guess My Pulse, prototip 0.1

Parmak ucunu arka kamera ve flaşın üstüne koyarak dinlenme nabzını tahmin eden deneme uygulaması. Tıbbi cihaz değildir. Doğruluğu henüz test edilmedi.

## Telefona kurma (Windows, ücretsiz)

### Bir kez yapılacaklar
1. Bilgisayarda Microsoft Store'dan kurulmuş iTunes varsa kaldır. Sideloadly sitesindeki (sideloadly.io) bağlantılardan iTunes ve iCloud'un **web sürümünü** kur.
2. Sideloadly'yi kur.
3. İstersen bu iş için ayrı, ücretsiz bir Apple ID aç. Sideloadly kurulum sırasında Apple ID ve şifre ister.

### Her yeni sürümde
1. GitHub'da depoyu aç, **Actions** sekmesine gir, en üstteki yeşil çalışmaya tıkla.
2. Sayfanın altındaki **GuessMyPulse-ipa** dosyasını indir ve zip'i aç. İçinden `GuessMyPulse.ipa` çıkar.
3. iPhone'u kabloyla bağla, telefonda "Güven"e dokun.
4. Sideloadly'yi aç, `.ipa` dosyasını içine sürükle, Apple ID'ni yaz, **Start**'a bas.
5. İlk kurulumda telefonda iki ayar gerekir:
   - Ayarlar > Genel > VPN ve Aygıt Yönetimi > Apple ID'n > Güven
   - Ayarlar > Gizlilik ve Güvenlik > Geliştirici Modu > Aç (telefon yeniden başlar)

Ücretsiz Apple ID ile uygulama 7 gün çalışır, sonra aynı adımla yeniden kurulur. Aynı Apple ID'yi kullan. Uygulamayı silmezsen kayıtlar kalır; yine de önemli CSV'yi önce dışa aktar.

## Deneme
`docs/TEST-KAYDI.md` dosyasındaki adımları sırayla uygula.

## Dosyalar
| Yer | Ne yapar |
| --- | --- |
| `App.xcconfig` | Ürün adı. Değiştirilecek tek yer. |
| `PulseCore/Sources/PulseCore/PulseConfig.swift` | Bütün eşikler ve süreler |
| `FrameSample.swift`, `FingerDetector.swift` | Kareden renk ortalaması, parmak algılama |
| `SignalMath.swift`, `PulseEstimator.swift` | Filtre, iki nabız hesabı, son karar |
| `MeasurementEngine.swift` | Ölçüm durumları ve temiz süre |
| `SessionController.swift` | İzin, 45 saniye sınırı, tek temizleme yolu, mercek arama |
| `TestLog.swift` | CSV satırları |
| `App/CameraService.swift` | Kamera ve flaş |
| `App/PulseView.swift`, `PulseViewModel.swift` | Tek ekran |
| `App/DebugTools.swift` | Yalnız DEBUG: ayrıntı paneli ve test kaydı |
| `PulseCore/Tests` | Yapay sinyalli testler. Uygulamaya girmez. |

`GuessMyPulse.xcodeproj` dosyası `project.yml` dosyasından XcodeGen ile üretildi.

## CLAUDE.md'den bilerek ayrılan noktalar
| Belge | Uygulama | Neden |
| --- | --- | --- |
| iOS 17+ | iOS 16+ | Test telefonu iOS 16 |
| Sonuca kadar "—" | Sinyal temiz ve art arda üç hesap uyumluysa "BPM so far" | Kullanıcı kararı |
| Siyah zemin | Koyu kırmızı zemin | Kullanıcı kararı |
| Yalnız geniş açılı kamera | Parmağın örttüğü merceği arar | 13 Pro Max'te geniş açılı mercek altta, flaşa uzak |
