<p align="right"><a href="README.md">English</a> · <strong>Türkçe</strong></p>

![Lirvelo — Android & Windows](docs/readme/brand/cover.png)

<p align="center"><strong>Android ve Windows için açık kaynaklı müzik çalar. Arşivini çevrimdışı, reklamsız ve hesap açmadan dinle.</strong></p>

<p align="center">
  <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/download/v1.7.0/Lirvelo-v1.7.0-Android-arm64.apk"><img src="docs/readme/brand/android.svg" width="36%" alt="Android APK dosyasını indir"></a>
  <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/download/v1.7.0/Lirvelo-v1.7.0-Windows-x64-Setup.exe"><img src="docs/readme/brand/windows.svg" width="36%" alt="Windows kurulum dosyasını indir"></a>
</p>
<p align="center"><sub>Android 8.0+ (ARM64) · Windows 10/11 (x64) · <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/tag/v1.7.0">v1.7.0</a> · <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/latest">Son sürüm</a></sub></p>

## Android ve Windows

![Android arşiv, albüm kapağı ve senkronize şarkı sözü ekranları](docs/readme/screenshots/android-gallery.webp)

<p align="center"><sub>Arşiv · Şimdi Çalıyor · Senkronize Sözler</sub></p>

![Windows masaüstü uygulamasında albüm ızgarası ve sabit oynatıcı çubuğu](docs/readme/screenshots/windows-albums.webp)

<p align="center"><sub>Arşivinde gezinirken çalan parçanın kapağı solda, oynatma kontrolleri altta kalsın.</sub></p>

## Beş oynatıcı teması

![Android’de beş farklı oynatıcı görünümü](docs/readme/brand/player-themes.png)

<p align="center"><sub>Klasik Plak · Tam Ekran Kapak · Ambiyans Ağ · Söz Odaklı · Minimal Odak</sub></p>

## Windows’ta senkronize şarkı sözleri

![Windows oynatıcısında albüm kapağı ve senkronize şarkı sözleri](docs/readme/screenshots/windows-lyrics.webp)

Şarkı sözlerini albüm kapağının yanında satır satır takip et. Parçaya gömülü sözler ve yerel `.lrc` dosyaları çevrimdışı çalışır. Eksik sözleri LRCLIB’de tek tek veya topluca arayabilirsin.

## Android widget’ları ve ekolayzır

![Beş ana ekran widget’ı ve beş bantlı ekolayzır](docs/readme/brand/android-controls.png)

Ana ekrandan parça değiştir, sıradaki şarkılara bak veya bir çalma listesi başlat. Oynatıcıda hazır bir ekolayzır ayarı seçebilir ya da beş frekans bandını ayrı ayrı ayarlayabilirsin.

## Müzik arşivin

Android ve Windows’ta tek bir dosyayı arşivine eklemeden dinleyebilirsin. Windows’ta Lirvelo zaten açıksa parça aynı pencerede çalar.

<table>
<tr>
<td width="50%" valign="top"><strong>Arşiv</strong><br>Parça, albüm, sanatçı veya klasöre göre gez. M3U, CSV, XSPF ve JSPF listelerini içe aktar, parçaları cihazındaki dosyalarla eşleştir.</td>
<td width="50%" valign="top"><strong>Oynatma</strong><br>Albümleri aralıksız dinle. Çalan parçayı kesmeden sırayı karıştır. Uyku zamanlayıcısı müziği durdurmadan önce sesi yavaşça kısar.</td>
</tr>
<tr>
<td width="50%" valign="top"><strong>Ses</strong><br>ReplayGain ve ön kazanç ayarıyla albümler arasındaki ses farkını dengele. ReplayGain, Opus dosyalarında da çalışır.</td>
<td width="50%" valign="top"><strong>Görünüm</strong><br>Renkleri albüm kapağına uydur veya saf siyah arka planı seç. Köşelerin yuvarlaklığını ve animasyon hızını ayarla.</td>
</tr>
<tr>
<td width="50%" valign="top"><strong>Android Auto</strong><br>Sesle ara veya albümlerine ve çalma listelerine göz at. Arşiv filtrelerin ve hariç tuttuğun klasörler araçta da geçerli.</td>
<td width="50%" valign="top"><strong>Yedekleme</strong><br>Geri yüklemeden önce parça, çalma listesi ve favori sayılarını kontrol et. Lirvelo önce mevcut arşivinin bir kopyasını cihazına kaydeder.</td>
</tr>
</table>

## Gizlilik

Arşivin ve çalma listelerin cihazında kalır. Lirvelo reklam göstermez, kullanım verisi toplamaz. İnternette şarkı sözü ve parça bilgisi aramak ya da bağlantıdan çalma listesi almak için iznin gerekir. Bu işlemler HTTPS üzerinden yapılır. Ayrıntılar için [PRIVACY.md](PRIVACY.md) dosyasına bak.

## Kurulum ve sürümler

<details>
<summary><strong>Kurulum ve dosya doğrulama</strong></summary>

**Android** için APK dosyasını aç. F-Droid veya IzzyOnDroid kullanıyorsan etkin depolarında `com.lirvelo.app` paketini ara. Yayın tarihleri ve imzalar değişebildiği için güncellemeleri aynı kaynaktan al.

**Windows** için aynı sürümün [SHA256SUMS.txt](https://github.com/BoynuzluKitsune/Lirvelo/releases/download/v1.7.0/SHA256SUMS.txt) dosyasını indir. İndirilenler klasöründe PowerShell’i açıp dosya adını indirdiğin sürüme göre düzenleyerek şu komutu çalıştır.

```powershell
Get-FileHash .\Lirvelo-v1.7.0-Windows-x64-Setup.exe -Algorithm SHA256
```

İmzalanmamış kurulum dosyası için SmartScreen uyarı verebilir. Yalnızca kaynağa güveniyorsan ve SHA-256 değerinin tamamı dosyanın listedeki değeriyle eşleşiyorsa kuruluma devam et.

</details>

<details>
<summary><strong>v1.7.0’da neler yeni?</strong></summary>

- **Arşivde kaldığın yeri bul.** Android’de her sekme, kaydırdığın konumu hatırlıyor. Windows’ta yan panelin genişliğini değiştirdiğinde albümler yeniden diziliyor ve baktığın yer korunuyor.
- **Oynatıcıyı seçmeden önce gör.** Ayarlar’da beş oynatıcı düzenini ve on renk paletini karşılaştır. Parçada ileri geri sarmak için yeni analog cetveli, yarı saydam bir görünüm için Liquid Glass’ı deneyebilirsin.
- **Şarkı sözlerini kendi hızında oku.** Başka bir kıtaya kaydırdığında otomatik takip duruyor. Hazır olduğunda çalan satıra dönebilirsin.
- **Kaldığın saniyeden devam et.** Sıradaki bazı dosyalara geçici olarak erişilemese bile Lirvelo dinlediğin konumu hatırlıyor. Widget’tan karıştırma ve otomatik devam da artık kopyaları gizleme tercihine uyuyor.

[Tüm değişiklikler (İngilizce)](CHANGELOG.md)

</details>

<a name="build-from-source"></a>

<details>
<summary><strong>Kaynaktan derleme</strong></summary>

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

## Geri bildirim ve destek

[Hata bildir veya özellik öner](https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose) · [Güvenlik açığını özel olarak bildir](SECURITY.md) · [Geliştirmeyi destekle](https://buymeacoffee.com/kitsunerei)

Lirvelo, [GPL-3.0](LICENSE) ile lisanslanır. [Üçüncü taraf lisansları ve bildirimleri](THIRD_PARTY_LICENSES.md) ayrıca listelenir. Renk paletleri, Sanzo Wada’nın *A Dictionary of Color Combinations* adlı eserinden uyarlanmıştır.
