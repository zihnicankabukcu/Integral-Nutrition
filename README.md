# Integral: Nutrition

iPhone ve iPad için Türkçe beslenme günlüğü. iOS 17 ve üzeri. Günlük ve içe aktarılan besinler cihazın uygulama dizininde saklanır. Cihazlar arası otomatik eşitleme yoktur.

## Katalog

Uygulama ile dağıtılan SQLite dosyası 2.300 besin ve 42 sütun içerir. G kodu sabittir. Ad, durum ve kod ile arama yapılır. Değerler tam ondalık metin olarak saklanır. Kaynaktaki 9.888 bilinmeyen alan SQL NULL olarak tutulur. Özetlerde eksik veri varsa yalnızca mevcut değerler toplanır ve uyarı gösterilir.

Hesaplama, birimi gram veya mililitre olan kayıtlarda 100 birim üzerinden yapılır. Kapsül bazındaki kayıtlar adetle çarpılır. Geçmişteki kayıtlar, sonradan içe aktarılan liste değişse de önceki değerlerini korur. Numbers çıktısında G kodlu tüketim satırları tarih, kod ve iki ondalıklı miktar olarak sekmelerle ayrılır.

## Derleme

IntegralNutrition.xcodeproj dosyasını Xcode 26 veya daha yeni sürümle açın. Şema IntegralNutrition. Yerel doğrulama için macOS üzerinde bash ci/verify.sh çalıştırın. Katalog kontrolü için python3 ci/catalog_test.py kullanılabilir.

main dalına gönderilen her değişiklik veri testlerini ve imzasız iOS derlemesini çalıştırır. Dahili dağıtım, başında [TestFlight] ve bir boşluk olan commit mesajıyla veya Actions sayfasında publish seçilerek başlatılır. Yalnızca güncel main dağıtılır. testflight ortamında ASC_ISSUER_ID, ASC_KEY_ID ve ASC_PRIVATE_KEY gerekir. Özel anahtarlar ve kullanıcı günlükleri kaynak koduna dahil edilmez.
