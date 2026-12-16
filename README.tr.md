<div align="center">
  <p><a href="README.md">English</a> · <strong>Türkçe</strong></p>
  <img src="assets/icon/logo.svg" width="104" height="104" alt="">
  <h1>Lirvelo</h1>
  <p><strong>Müziğin. Kendi alanın.</strong></p>
  <p>Yerel müzik arşivin için Android ve Windows platformlarında açık kaynaklı, çevrimdışı öncelikli müzik çalar.</p>
  <p>
    <strong><a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/latest">Android APK ve Windows EXE İndir</a></strong>
  </p>
  <p><sub>Android 8.0+ (ARM64) · Windows 10/11 (x64 Kurulum) · <a href="LICENSE">GPL-3.0</a></sub></p>
</div>

<p align="center">
  <img src="docs/readme/screenshots/library.png" width="216" alt="Albüm kapaklarını ve parça listesini gösteren kütüphane ekranı">
  <img src="docs/readme/screenshots/now-playing.png" width="216" alt="Albüm kapağını ve oynatma denetimlerini gösteren Şimdi Çalıyor ekranı">
  <img src="docs/readme/screenshots/lyrics.png" width="216" alt="Çalan satırın vurgulandığı zaman eşlemeli şarkı sözleri">
</p>

## Müzik arşivin için

- **Dilediğin gibi dinle.** Kesintisiz çalma, çalan parçayı kesmeden sırayı karıştırma ve sesi giderek kısan, süresi ayarlanabilir uyku zamanlayıcısı. Beş bantlı ekolayzır, ses güçlendirici ve Opus desteği ile ön kazanç ayarı sunan ReplayGain ile sesi ayarla.
- **Arşivini düzenle.** Türkçe sıralamayla parça, albüm, sanatçı veya klasöre göre gezin. CSV, M3U, XSPF ve JSPF çalma listelerini içe aktar ve listedeki parçaları arşivindekilerle eşleştir.
- **Şarkı sözlerini takip et.** Gömülü sözleri ve yerel `.lrc` dosyalarını çevrimdışı oku. Eksik sözleri tek tek veya toplu olarak bulmak için çevrimiçi aramayı aç.
- **Görünümü kişiselleştir.** Albüm kapağına göre değişen temayı veya AMOLED saf siyah temayı seç. Köşe biçimini ve hareket ayarlarını değiştir, yazı tiplerini çevrimdışı kullan ve beş Android ana ekran widget’ıyla oynatmayı denetle.

<p align="center">
  <img src="docs/readme/screenshots/settings.png" width="216" alt="Oynatma ve görünüm kategorilerini gösteren Ayarlar ekranı">
  <img src="docs/readme/screenshots/about.png" width="216" alt="Lirvelo logosunu ve proje bilgilerini gösteren Hakkında ekranı">
</p>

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
flutter build apk --release --target-platform android-arm64
```

Gradle, Rust kütüphanesini derler ve APK’yı `build/app/outputs/flutter-apk/app-release.apk` yoluna yazar. Sürüm imzalama yapılandırılmadıysa yerel derleme, hata ayıklama anahtarını kullanır. Windows x64 derlemesi ve kurulum paketi için [Windows rehberine](docs/windows.md), kontroller ve bağlayıcı kod üretimi için [katkı rehberine](CONTRIBUTING.md) bak.

</details>

## Proje bağlantıları

[Hata bildir veya özellik öner](https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose) · [Güvenlik açığını özel olarak bildir](SECURITY.md) · [Geliştirmeyi destekle](https://buymeacoffee.com/kitsunerei)

Lirvelo, [GPL-3.0](LICENSE) ile lisanslanır. [Üçüncü taraf lisansları ve bildirimleri](THIRD_PARTY_LICENSES.md) ayrıca listelenir. Renk paletleri, Sanzo Wada’nın *A Dictionary of Color Combinations* adlı eserinden uyarlanmıştır.
