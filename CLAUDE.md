# Guess My Pulse • iPhone prototipi 0.1

**Bu aşamanın tek hedefi** gerçek bir iPhone’da, saat gerektirmeden, arka kamera ve sürekli LED ışığıyla dinlenme nabzını tahmin etmek. Sinyal yetersizse sayı gösterme. Bu belge ilk prototip için önceki ürün planının kapsamını daraltır. Şimdilik yalnızca aşağıdaki akışı geliştir ve test et.

## 1. Mevcut projeden devam et

- Önce proje ağacını, mevcut kodu, testleri ve kaydedilmemiş değişiklikleri incele. Çalışan parçaları koru. İkinci bir proje oluşturma. Dosyaları gerekçesiz yeniden yazma.
- Bana Türkçe, sade ve adım adım anlat. Uygulama metinlerini İngilizce yaz. Geçici ürün adı tek yerden değiştirilebilsin.
- Önce mevcut durumu ve sıradaki küçük değişikliği özetle. Bilinmiyorsa Mac veya derleme ortamını, iPhone modeli ve iOS sürümünü, cihazda çalıştırma imkânını ve karşılaştırma cihazını sor. Yanıt gerektirmeyen kod ve test çalışmalarını sürdür.
- İlk teslimde bir iPhone’da baştan sona ölçümü deneyebileyim. Referans cihaz sadece testte kullanılır. Kullanıcıdan saat, hesap veya internet isteme.
- Her çalışmanın sonunda değişen dosyaları, gerçekten çalıştırılan testleri, kalan sorunları ve telefonda yapacağım bir sonraki deneyi yaz. Derleme, simülasyon ve fiziksel cihaz sonuçlarını ayrı bildir.

## 2. Tek ekranın davranışı

Dikey, siyah zeminli, okunaklı ve yüksek kontrastlı bir SwiftUI ekranı kur. Üstte kısa yönlendirme, ortada canlı PPG dalgası, altında sinyal kalitesi ve süre, altta büyük eylem düğmesi olsun. Ölçüm tamamlanana kadar BPM alanında “—” göster.

| Durum | Kullanıcının gördüğü | Uygulamanın yaptığı |
| --- | --- | --- |
| Hazır | “Measure pulse” | Kamera ve flaş kapalı. İlk dokunuşta kamera izni iste. |
| İzin yok | “Allow camera access in Settings.” | Ayarlar’a gitme ve geri dönme seçenekleri sun. |
| Parmak bekleniyor | “Gently cover the rear camera and flash.” | Flaş ve kamerayı başlat. Parmak yokken ilerleme ve BPM üretme. |
| Hazırlık | “Hold still. Don’t press hard.” | Yaklaşık 2 saniye ışığın dengelenmesini bekle. Bu örnekleri hesaba katma. |
| Ölçüm | “Measuring…” ve kalan süre | Gerçek filtrelenmiş dalgayı çiz. Yalnızca kullanılabilir sinyal süresini say. |
| Sinyal zayıf | “Keep still and rest your finger lightly.” | İlerlemeyi durdur. Bozuk örnekleri kullanma. |
| Başarılı | Büyük sonuç, BPM ve “Measure again” | Hesaplanan sonucu göster. Yeni denemede eski sonucu temizle. |
| Sonuç yok | “Couldn’t get a clear reading. Try again.” | Sayı gösterme. Tek dokunuşla yeniden deneme sun. |

**Zamanlama.** İlk deneme ayarları olarak 2 saniye hazırlık ve 28 saniye temiz veri hedefle. İyi koşullarda toplam yaklaşık 30 saniye sürsün. Parmak kalkarsa hemen örnek almayı kes, ölçüm tamponunu ve ilerlemeyi sıfırla. Yeniden temas edince hazırlıktan başla. Kısa sinyal bozulmalarında ayrı parçaların arasından atım süresi hesaplama. Flaş açıldıktan 45 saniye sonra, bekleme ve tekrarlar dahil, oturumu mutlaka bitir. Bunlar cihaz testleriyle ayarlanacak mühendislik değerleridir.

**Kesintiler.** “Cancel” her aktif durumda görünür olsun. “The flash may feel warm. Lift your finger if uncomfortable.” notunu göster. İptal, sonuç, zaman aşımı, kilit, arka plan, arama, kamera hatası veya aşırı ısınmada aynı temizleme yolunu çalıştır. Flaş ve kamera kapansın, ekran uyku ayarı geri yüklensin. Dönüşte otomatik başlatma. Eski oturumdan geç gelen kareler yeni sonucu değiştirmesin.

## 3. Ölçüm motoru

Swift, SwiftUI, iOS 17+, AVFoundation ve gerektiğinde Accelerate/vDSP kullan. Önce mevcut eşdeğer modülleri değerlendir. Kamera ve sinyal işleme ana iş parçacığını bloke etmesin. Eşikleri tek bir yapılandırmada tut.

1. **CameraService** fiziksel arka geniş açılı kamerayı kullanır. Sürekli ışık desteğini ve o an kullanılabilir olduğunu kontrol eder. Düşük ışık gücüyle başlar. Düşük çözünürlükte 30 fps hedefler. Karelerin gerçek zaman damgalarını kullanır. Destekleniyorsa ışık dengelenince pozlama, odak ve beyaz dengesini sabitler.
2. **FingerDetector** birkaç görüntü bölgesinde RGB ortalamalarını, parlaklık dağılımını ve doygunluğu inceler. Tek bir kırmızı renk eşiğine güvenmez. Karanlık, kısmen kapalı veya tamamen doymuş görüntüleri ayıklar. Temas algısıyla nabız sinyali kalitesini ayrı değerlendirir.
3. **PulseEstimator** kullanılabilir bölge ve kanalı sinyal kalitesine göre seçer. Zaman damgalarından örnek aralıklarını hesaplar. Küçük sapmalarda 30 Hz’e yeniden örnekler, uzun boşlukları doldurmaz. Yavaş kaymayı giderir. Başlangıçta 0,5–4 Hz Butterworth bant geçiren filtreyi dene. Başlangıç geçişlerini dışla. Filtre sınırlarını doğrulanmış ölçüm aralığı gibi sunma.
4. **İki yöntemle kontrol.** Birinci tahmini geçerli tepeler arasındaki saniye cinsinden sürelerin ortancasından hesapla. BPM = 60 / ortanca süre. İkinci tahmin için otokorelasyon kullan. Yarım veya iki kat frekans hatasını, pencereler arası tutarlılığı ve gürültüyü kontrol et. Tahminler 5 BPM’den fazla ayrışıyorsa o pencereyi kabul etme. Yöntemlerin uyuşması tek başına yeterli değildir.
5. **MeasurementEngine** sinyal kalitesi, temas, süre ve geçerli atım sayısına göre karar verir. Yetersiz veride sonuç nil olur. Önceki sonuç, sabit varsayılan sayı veya tahmin oyunu girdisi kullanma. Gürültüyü nabız gibi çizme. Sinyal kalitesi etiketi ölçümü anlatır, kişinin sağlık durumunu yorumlamaz.

## 4. Test araçları ve gizlilik

- Sadece DEBUG sürümünde açılan panelde gerçek fps, seçili kanal ve bölge, sinyal kalitesi, iki tahmin, geçerli süre ve son ret nedeni görünsün. Referans BPM alanını oturum bitince aç. Bu değer algoritmaya asla girmesin.
- Test kaydında kişi adı yerine rastgele kod kullan. Yalnızca kullanıcı isterse yerel CSV oluştur. Her deneme için bir satır yaz.

```csv
session_id,attempt_no,participant_code,device_model,ios_version,build,condition,reference_device,reference_bpm,app_bpm,abs_error_bpm,valid_seconds,elapsed_seconds,outcome,rejection_reason
```

- Sonuç yoksa BPM ve hata alanlarını boş bırak. Başarısız denemeyi silme. Görüntüleri depolama, loglama veya gönderme. Ağ isteği, analitik ve kalıcı kullanıcı geçmişi ekleme.
- Kamera izin metni “The camera measures light changes in your fingertip to estimate your pulse. Images are never saved.”
- İlk ekranda kısa uyarı göster. “This app is not a medical device and is not for diagnosis or treatment. Talk to a doctor before making medical decisions. In an emergency, call your local emergency number.”

## 5. İlk cihaz denemesinden önce

Yapay sinyal kaynağı sadece test hedefinde veya açıkça işaretli simülatör modunda çalışsın. Fiziksel cihazda kamera başarısız olursa yapay veriye geçme.

- [ ] Temiz 45, 60, 75, 90, 120, 150 ve 180 BPM sinyallerinde her biri için hata en fazla 2 BPM.
- [ ] Orta gürültü ve yavaş kaymada hata en fazla 3 BPM veya sonuç yok. Ret oranını ayrıca yaz.
- [ ] Sabit sinyal, saf gürültü, doygun kare ve parmaksız testlerde sayı çıkmıyor.
- [ ] İkinci harmonik güçlü olduğunda 60 yerine 120 gösterilmiyor. Belirsizse sonuç reddediliyor.
- [ ] Atlanan kareler, zaman damgası sapmaları, parmak kaldırma ve yeniden başlatma test edildi.
- [ ] İptal, kesinti, ısınma ve zaman aşımı temizleme yolunu tetikliyor. Flaşın gerçekten söndüğünü fiziksel cihazda ayrıca doğrula.

## 6. Telefonda kabul testi

**İlk çalışan prototip.** Tek iPhone’da önce parmak koymadan bekle, sonra ölçümün ortasında parmağını kaldırarak kes. Tekrar başlatıp sabit tutarak tamamla. Son olarak iptal ve arka plana geçişi dene. Her denemede beklenen sonuçla gözlemi yan yana yaz. Bu adım geçince çalışan prototip var. Doğruluk henüz kanıtlanmış sayılmaz.

**İlk doğruluk deneyi.** En az 3 kişiyle dinlenme halinde toplam en az 30 ayrı ilk deneme yap. Referans olarak tercihen doğrulanmış göğüs bandı veya EKG kullan. Aynı zaman aralığındaki referans değerini al. Farklı bir cihaz kullanılırsa türünü ve sınırlamasını yaz. Referans yoksa doğruluğu “test edilmedi” olarak bırak. Yeniden denemeleri ayrı satırlarda tut. Yürüyüş sonrası denemeleri ayrı raporla.

| İlk denemeler için ölçüt | Prototip hedefi |
| --- | --- |
| Geçerli karşılaştırmalarda ortalama mutlak hata | En fazla 5 BPM |
| Mutlak hatası 5 BPM veya altında olan geçerli karşılaştırmalar | En az %85 |
| Mutlak hatası 15 BPM’yi aşan geçerli karşılaştırmalar | 0 |
| İlk denemede sonuç alınan oturumlar / tüm oturumlar | En az %80 |

Her oranın payını ve paydasını yaz. Referansı eksik sonuçları, retleri ve ret nedenlerini ayrıca say. En kötü hatayı göster. Eşikleri ayarladıktan sonra yeni denemelerle tekrar kontrol et. Hedef kaçarsa önce en sık hata nedenini düzelt.

**Stabil sürüm için sonraki hedef.** En az 5 iPhone modeli ve toplam en az 20 kişiye genişle. Dinlenmede ortalama mutlak hatayı 3 BPM’nin altına indirmeyi hedefle. Model bazında hatayı ve sonuç alınamayan denemeleri raporla. Bu hedefler ürün geliştirme içindir ve klinik doğrulama anlamına gelmez.

## 7. Burada dur

İlk teslimde çalışan proje, testler, cihazda çalıştırma adımları ve doldurulabilir test kaydı yeterli. Doğruluk deneyi tamamlanınca sonuçları bana sun ve sonraki aşama için kararımı bekle.

Nabız haritası, etiketler, geçmiş, 7 günlük keşif, tahmin oyunu, paylaşım kartı, abonelik, 10 dil, bildirimler, Apple Health bağlantısı ve mağaza hazırlığı sonraki ürün kararlarıdır. Şimdi bunlar için ekran, servis veya boş modül oluşturma. Mevcut kodda varsa silmeden ölçüm akışından ayrı tut. Stres, tansiyon, oksijen, kalp yaşı veya hastalık yorumu üretme.
