# Konuşma Yazıcı

Konuşmacıları önceden sesleriyle tanıtıp konuşmaları kaydeden ve bunları isimli bir diyalog olarak Türkçe metne çeviren bir Flutter uygulaması.
**Her şey telefonda çalışır.** Sunucu gerekmez, işlem için internet de gerekmez.

## Nasıl çalışır
- **Motor:** [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)
  - Konuşmayı metne çevirmek için Whisper small int8 kullanılır. İsteğe bağlı olarak large-v3-turbo seçilebilir.
  - Konuşma bölümleri Silero VAD ile ayrılır.
  - Konuşmacılar WeSpeaker ResNet34 ses izleriyle tanınır.
- **Modeller:** İlk açılışta bir kez indirilir (small için yaklaşık 400 MB, Wi-Fi önerilir). Telefonda `Application Support/models` klasörüne kaydedilir.
- **Veriler:** Sesler, kişiler ve metinler sadece telefonda tutulur. Klasör `Documents/KonusmaYazici`, Dosyalar uygulamasında da görünür.
  - `kisiler.json` ve `kisiler/{id}/ornek_NNN.wav` (tanıtım sesleri ve ses izleri)
  - `kayitlar.json` ve `kayitlar/{id}.wav` (kayıtlar ve metinleri)

## Kullanım
1. **Kişiler → Ekle:** Ekrandaki kısa cümleleri okuyun. En az 4 cümle gerekir.
2. **Kayıtlar → Yeni kayıt:** Konuşmayı kaydedin ya da bir WAV dosyası seçin.
3. Kayıt telefonda yazıya çevrilir. Tanınan kişiler isimleriyle, tanınmayanlar "Bilinmeyen N" olarak görünür. İsim etiketine dokunarak ismi değiştirebilirsiniz.

## Kısıtlar
- Dosyadan sadece 16-bit PCM WAV alınabilir.
- İşlem sürerken uygulama açık kalmalıdır. Bu sırada ekran açık tutulur.
- Dil Türkçeye sabittir; İngilizce konuşmalar bozuk yazılır.
- Ücretsiz Apple hesabıyla imzalanan sürüm 7 gün geçerlidir. Sonra Mac'ten yeniden kurmak gerekir.

## iPhone'a kurulum (Mac)
```bash
cd app && flutter build ios --config-only --release
cd ios && xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Release \
  -destination 'id=<UDID>' -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
xcrun devicectl device install app --device <UDID> ~/Library/Developer/Xcode/DerivedData/Runner-*/Build/Products/Release-iphoneos/Runner.app
```

`server/` klasörü eski sunucu sürümüdür. Uygulama artık onu kullanmaz.
