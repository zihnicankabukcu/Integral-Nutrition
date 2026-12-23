# Integral: Nutrition

iPhone ve iPad için Türkçe beslenme günlüğü. iOS 17 ve üzeri. Aynı Apple hesabında iCloud Drive açıkken günlük, kalibrasyon örnekleri ve özel besin listesi **Dosyalar → iCloud Drive → Integral Nutrition** klasöründe eşitlenir. Mevcut kayıtlar ilk açılışta otomatik aktarılır. Cihazda çevrimdışı kullanım için SQLite kopyası tutulur.

## Eşitleme

Günlük ekranındaki **… → iCloud Drive** menüsünde durum ve **Şimdi eşitle** bulunur. Uygulama açıldığında, değişikliklerden sonra ve ön planda 45 saniyede bir eşitleme dener. Aktarım süresini iCloud Drive belirler. Hesap değişirse önceki hesaba dönene kadar eşitleme durur.

Her kurulum ayrı bir JSON dosyası tutar. Aynı kimlikteki kaydın en yeni düzenlemesi geçerlidir. Silme önceliklidir. Bir öğünü iki cihazda elle ayrı ayrı kaydetmek iki kayıt oluşturur. Dosyaların içeriği kişiseldir. Dosyaları paylaşmayın veya elle düzenlemeyin. Kayıtları uygulamadan silin. API anahtarları, fotoğraflar ve sohbetler bu klasöre yazılmaz.

## Apple Sağlık

Günlük → … → Apple Sağlık üzerinden tek bir cihazda yazma izni verin. Mevcut ve sonraki günlük kayıtları izin verilen türlere aktarılır. Aynı öğün ve değer için sabit eşitleme kimliği kullanılır. Sağlık verileri okunmaz. Durdurma, Sağlık'a yazılan kayıtları yerinde bırakır. İzinleri Sağlık uygulamasından yönetebilirsiniz. İmzalama profili HealthKit ve Integral iCloud alanını birlikte kapsamalıdır.

## Katalog

Uygulama ile dağıtılan SQLite dosyası 2.300 besin ve 42 sütun içerir. G kodu sabittir. Ad, durum ve kod ile arama yapılır. Değerler tam ondalık metin olarak saklanır. Kaynaktaki 9.888 bilinmeyen alan SQL NULL olarak tutulur. Özetlerde eksik veri varsa yalnızca mevcut değerler toplanır ve uyarı gösterilir.

Hesaplama, birimi gram veya mililitre olan kayıtlarda 100 birim üzerinden yapılır. Kapsül bazındaki kayıtlar adetle çarpılır. Geçmişteki kayıtlar, sonradan içe aktarılan liste değişse de önceki değerlerini korur. Numbers çıktısında G kodlu tüketim satırları tarih, kod ve iki ondalıklı miktar olarak sekmelerle ayrılır.

## Derleme

IntegralNutrition.xcodeproj dosyasını Xcode 26 veya daha yeni sürümle açın. Şema IntegralNutrition. Yerel doğrulama için macOS üzerinde bash ci/verify.sh çalıştırın. Katalog kontrolü için python3 ci/catalog_test.py kullanılabilir.

main dalına gönderilen her değişiklik veri testlerini ve imzasız iOS derlemesini çalıştırır. Dahili dağıtım, başında [TestFlight] ve bir boşluk olan commit mesajıyla veya Actions sayfasında publish seçilerek başlatılır. Yalnızca güncel main dağıtılır.

## Dahili TestFlight dağıtımı

GitHub Actions içinde yalnızca bu deponun `testflight` ortamına aşağıdaki gizli değerleri ekleyin. Ortamı `main` dalıyla sınırlayın.

- `IOS_DISTRIBUTION_P12` için Apple Distribution sertifikasını ve özel anahtarını içeren, parolayla korunmuş P12 dosyasının Base64 karşılığını kullanın.
- `IOS_P12_PASSWORD` için P12 parolasını olduğu gibi girin.
- `IOS_ICLOUD_PROFILE` için `Integral Nutrition TestFlight` adlı App Store Connect dağıtım profilinin Base64 karşılığını kullanın. Profil, aynı sertifikayı ve `com.zihnicankabukcu.integralnutrition` uygulamasını kapsamalıdır.
- `ASC_ISSUER_ID`, `ASC_KEY_ID` ve `ASC_PRIVATE_KEY` yükleme için kullanılır. P8 anahtarı PEM veya Base64 biçiminde olabilir.

Dağıtım betiği geçici bir anahtar zinciri oluşturur. Profilin süresini, ekip ve uygulama kimliğini, sertifika eşleşmesini denetler. Arşiv ve yükleme aynı sertifika ve profil ile elle imzalanır. Betik çıkışta geçici anahtar zincirini, profili ve anahtar dosyalarını kaldırır. İmzalama dosyalarını, özel anahtarları ve kullanıcı günlüklerini kaynak koduna eklemeyin.
