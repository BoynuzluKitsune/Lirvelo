<div align="center">
  <p><a href="README.md">English</a> · <strong>Türkçe</strong></p>
  <img src="assets/icon/logo.svg" width="104" height="104" alt="">
  <h1>Lirvelo</h1>
  <p><strong>Müziğin. Kendi alanın.</strong></p>
  <p>Android ve Windows için açık kaynaklı müzik çalar. Yerel arşivini hesap açmadan, reklamsız ve çevrimdışı dinle.</p>
  <p><strong><a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/latest">Son sürümü indir</a></strong> · Android ARM64 · Windows x64 · <a href="LICENSE">GPL-3.0</a></p>
</div>

<p align="center">
  <img src="docs/readme/screenshots/windows-albums.png" width="76%" alt="Windows albüm görünümü">
  <img src="docs/readme/screenshots/android-albums.jpg" width="19%" alt="Android albüm görünümü ve oynatma denetimleri">
</p>

## v1.6.1’de neler yeni?

- **Yedekleri geri yüklemeden önce incele.** Yedeğin içindeki parça, çalma listesi ve favori sayılarını görebilirsin. Onay verdiğinde Lirvelo önce mevcut arşivinin yerel bir yedeğini alır.
- **Windows’ta dosyaları aynı pencerede aç.** Lirvelo açıkken Dosya Gezgini’nden açtığın ses dosyası mevcut pencereye gönderilir.
- **Android Auto’da aynı arşiv filtrelerini kullan.** Minimum parça süresi, hariç tuttuğun klasörler ve kopyaları gizleme tercihin araçta gezinirken ve arama yaparken de geçerli.
- **Dinleme istatistikleri artık daha doğru.** Parçayı ileri sardığında atladığın süre artık dinleme istatistiklerine eklenmez. Harici dosyalar ve arşiv parçaları aynı sıradaysa Lirvelo arşiv parçalarını sonraki oturum için saklar.

[Tüm değişiklikler (İngilizce)](CHANGELOG.md)

## İndirme ve kurulum

[Son yayımlanan sürümden](https://github.com/BoynuzluKitsune/Lirvelo/releases/latest) cihazına uygun dosyayı seç. v1.6.1 için beklenen dosya adları aşağıda.

| Platform | Kurulum dosyası |
| --- | --- |
| Android 8.0 ve üzeri (ARM64) | `Lirvelo-v1.6.1-Android-arm64.apk` |
| Windows 10/11 (x64) | `Lirvelo-v1.6.1-Windows-x64-Setup.exe` |

**Android** için APK dosyasını aç. F-Droid veya IzzyOnDroid kullanıyorsan etkin depolarında `com.lirvelo.app` paketini ara. Yayın tarihleri ve imzalar değişebildiği için güncellemeleri aynı kaynaktan al.

**Windows** için aynı sürümün `SHA256SUMS.txt` dosyasını indir. İndirilenler klasöründe PowerShell’i açıp dosya adını indirdiğin sürüme göre düzenleyerek şu komutu çalıştır.

```powershell
Get-FileHash .\Lirvelo-v1.6.1-Windows-x64-Setup.exe -Algorithm SHA256
```

İmzalanmamış kurulum dosyası için SmartScreen uyarı verebilir. Yalnızca kaynağa güveniyorsan ve SHA-256 değerinin tamamı dosyanın listedeki değeriyle eşleşiyorsa kuruluma devam et.

## Müzik arşivin için

- **Dilediğin gibi dinle.** Kesintisiz çalma, çalan parçayı kesmeden sırayı karıştırma ve sesi giderek kısan, süresi ayarlanabilir uyku zamanlayıcısı. Beş bantlı ekolayzır, ses güçlendirici ve Opus desteği ile ön kazanç ayarı sunan ReplayGain ile sesi ayarla.
- **Arşivini düzenle.** Türkçe sıralamayla parça, albüm, sanatçı veya klasöre göre gezin. CSV, M3U, XSPF ve JSPF çalma listelerini içe aktar ve listedeki parçaları arşivindekilerle eşleştir.
- **Şarkı sözlerini takip et.** Gömülü sözleri ve yerel `.lrc` dosyalarını çevrimdışı oku. Eksik sözleri tek tek veya toplu olarak bulmak için çevrimiçi aramayı aç.
- **Görünümü kişiselleştir.** Albüm kapağına göre değişen temayı veya AMOLED saf siyah temayı seç. Köşe biçimini ve hareket ayarlarını değiştir, yazı tiplerini çevrimdışı kullan ve beş Android ana ekran widget’ıyla oynatmayı denetle.

## Gizlilik

Lirvelo’da reklam, hesap, izleyici, analiz aracı, Google Mobil Hizmetleri veya Firebase bulunmaz. Yerel arşivin ve çalma listelerin çevrimdışı çalışır. Çevrimiçi şarkı sözü araması, elle başlatılan parça bilgisi araması ve desteklenen çalma listesi bağlantılarından içe aktarma, izninle HTTPS üzerinden çalışır.

## Kaynak koddan derleme

<details>
<summary>Gerekli araçlar ve derleme komutları</summary>

Dart **3.14** ile Flutter **3.50**, JDK **17**, Android SDK Platform **36**, Build-Tools **36.0.0**, NDK **28.2.13676358** ve `rustup` ile kurulan kararlı Rust sürümü gerekir.

```sh
git clone https://github.com/BoynuzluKitsune/Lirvelo.git
cd Lirvelo
flutter doctor
flutter doctor --android-licenses
rustup target add --toolchain stable aarch64-linux-android
flutter pub get
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

Gradle, Rust kütüphanesini derler ve APK’yı `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` yoluna yazar. Sürüm imzalama yapılandırılmadıysa yerel derleme, hata ayıklama anahtarını kullanır. Windows x64 derlemesi ve kurulum paketi için [Windows rehberine](docs/windows.md), kontroller ve bağlayıcı kod üretimi için [katkı rehberine](CONTRIBUTING.md) bak.

</details>

## Proje bağlantıları

[Hata bildir veya özellik öner](https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose) · [Güvenlik açığını özel olarak bildir](SECURITY.md) · [Geliştirmeyi destekle](https://buymeacoffee.com/kitsunerei)

Lirvelo, [GPL-3.0](LICENSE) ile lisanslanır. [Üçüncü taraf lisansları ve bildirimleri](THIRD_PARTY_LICENSES.md) ayrıca listelenir. Renk paletleri, Sanzo Wada’nın *A Dictionary of Color Combinations* adlı eserinden uyarlanmıştır.
