# Milan – Dating App (Android)

Ye Android Studio project hai. Poora app `app/src/main/assets/index.html` mein hai, aur Android usko WebView mein chalata hai.

## APK kaise banayein

1. Computer pe **Android Studio** install karein (developer.android.com/studio).
2. Ye zip extract karein → Android Studio → **File > Open** → `MilanApp` folder chunein.
3. Pehli baar Gradle sync hoga (internet chahiye, 5–10 min lag sakte hain).
4. Phone USB se lagakar **Run ▶** dabayein, ya **Build > Build App Bundle(s) / APK(s) > Build APK(s)**.

## Bina computer ke APK (GitHub)

1. github.com pe naya repository banao (jaise "milan-app").
2. Is zip ke andar `MilanApp` folder ki saari files (".github" folder bhi) us repo mein upload karo.
3. Repo ke **Actions** tab mein "Build APK" chalega (5–10 min).
4. Khatam hone par usi run ke neeche **Artifacts → Milan-APK** download karo, unzip karo, aur `app-debug.apk` phone pe install karo.

## Play Store ke liye

- **Build > Generate Signed App Bundle** se `.aab` file banayein (keystore file ko safe rakhein, kho gayi to app update nahi hoga).
- `app/build.gradle` mein `applicationId` apni unique ID rakhein (jaise `com.yourname.milan`), publish ke baad ye badal nahi sakti.
- Har update pe `versionCode` 1 badhayein.

## App mein kya badalna ho to

`app/src/main/assets/index.html` edit karein. Naam, colours, demo profiles (`const P=[...]`), interests aur cities sab isi file mein hain.

## Supabase setup (sirf ek baar)

App aapke Supabase project se juda hai: `https://mnbgriesmwqtzsiuugcq.supabase.co`

1. supabase.com pe us account se login karo → apna project kholo.
2. **SQL Editor → New query** → `supabase/milan_setup.sql` file ka poora text paste karo → **Run**.
   Isse saari tables, security rules, 2 free chat ka limit, aur photos ka storage ban jayega.
3. **Authentication → Sign In / Providers → Email** mein **"Confirm email" band** kar do (testing ke liye).
   Chalu rakha to har naye user ko email confirm karna padega, aur Supabase ki free email limit (ghante mein kuch hi email) jaldi khatam ho jati hai.
4. App kholo → account banao → profile banao. 2 alag phones/emails se test karo: dono ek dusre ko like karein to match + chat.

Reports dekhne ke liye: **Table Editor → reports**. Kisi user ko Plus dena ho to **entitlements** table mein `plus_until` date daal do.

## Google login + Play Billing

Poore steps: `SETUP_GOOGLE_AND_PLAY.md`

## Abhi kya chalta hai

- Email + password login, profile, 3 photos, swipe (like/pass/undo), match, chat (har 3 second mein naye message), block, report, unmatch, account delete.
- 2 logon se chat free; uske baad Milan Plus chahiye (abhi "Coming soon" — Google Play Billing lagne ke baad kharid payenge).
- Video call aur coins: "Coming soon" (video calling service jaise Agora + Play Billing chahiye).

## Zaroori baat

Play Store pe daalne se pehle: privacy policy ka link, Play Console mein Data safety form, aur 18+ content rating bharna zaroori hai. Reports ko regularly check karte rehna.
