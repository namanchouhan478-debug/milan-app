# Milan · Google login + Play Billing setup

App ka code taiyaar hai. Ye 2 cheezein Google ki taraf se **aapko** chalu karni hain (sirf ek baar).
Har step ke baad Claude ko bata sakte ho, wo aage ka kaam (Supabase mein value daalna, check karna) kar dega.

App ID (package name): `com.namanchouhan.milan`
Testing APK ka SHA-1: `AA:70:F6:2D:1B:D8:42:B9:F9:AF:12:5D:4E:C6:9C:E9:E1:60:03:C8`
Upload key ka SHA-1: `63:25:8E:09:69:33:6B:EA:19:16:96:91:81:A1:8E:3D:3C:01:F8:F1`

---

## A. "Continue with Google" chalu karna (15 min, free)

1. **console.cloud.google.com** kholo → upar project list → **New project** → naam `Milan` → Create.
2. **APIs & Services → OAuth consent screen** → User type **External** → App name `Milan`, apni email → Save.
   Baad mein **Publish app** dabana (warna sirf test users login kar payenge).
3. **APIs & Services → Credentials → Create credentials → OAuth client ID**
   - Application type: **Web application**, naam `Milan web` → Create.
   - **Client ID** aur **Client secret** copy karke rakh lo.
4. Phir se **Create credentials → OAuth client ID**
   - Application type: **Android**
   - Package name: `com.namanchouhan.milan`
   - SHA-1: upar wala **Testing APK ka SHA-1** → Create.
   - (Play Store pe aane ke baad: Play Console → Setup → **App signing** ka SHA-1 lekar ek aur Android client banana.)
5. **Supabase → Authentication → Sign In / Providers → Google** → Enable
   - Client ID: step 3 wala **Web** Client ID
   - Client secret: step 3 wala secret → Save.
6. Web Client ID Claude ko bhej do → wo Supabase ki `app_config` table mein daal dega. Naya APK nahi banana padega.

## B. Google Play Billing (Milan Plus ₹39/month)

1. **play.google.com/console** pe developer account banao (ek baar ~₹2,100). Identity verification mein 1–3 din lag sakte hain.
2. **Create app** → naam `Milan` → App → Free.
3. **Payments profile** banao (Play Console → Settings → Payments profile). Iske bina paid subscription nahi bana sakte.
4. **AAB banwana:** GitHub repo `milan-app` → **Settings → Secrets and variables → Actions → New repository secret**, ye 4 secrets daalo
   (values Claude ne alag file mein di hain):
   - `MILAN_UPLOAD_KEYSTORE_B64`
   - `MILAN_UPLOAD_STORE_PASSWORD`
   - `MILAN_UPLOAD_KEY_ALIAS` = `milan-upload`
   - `MILAN_UPLOAD_KEY_PASSWORD` (store password jaisa hi)
   Phir **Actions → Build APK → Run workflow**. Releases mein `Milan.aab` aa jayega.
5. Play Console → **Testing → Internal testing** → Create release → `Milan.aab` upload → Testers mein apni Gmail daalo → Save & roll out.
   (Pehli baar "Use Play App Signing" maangega → accept.)
6. **Monetize → Products → Subscriptions → Create subscription**
   - Product ID: `milan_plus_monthly` (bilkul yahi)
   - Base plan: Auto-renewing, **Monthly**, price **₹39** → **Activate**.
7. **Service account (purchase check ke liye):**
   - Google Cloud (wahi `Milan` project) → **APIs & Services → Library** → "Google Play Android Developer API" → Enable.
   - **IAM & Admin → Service accounts → Create** → naam `milan-billing` → Done → us account pe → **Keys → Add key → JSON** → file download hogi.
   - Play Console → **Users and permissions → Invite new users** → service account ki email daalo →
     App permissions: Milan → **View financial data** + **Manage orders and subscriptions** → Invite.
8. **Supabase → Edge Functions → Secrets → Add new secret**
   - Name: `GOOGLE_SERVICE_ACCOUNT_JSON`
   - Value: step 7 wali JSON file ka **poora text**. (Ye file kisi ko mat bhejna, Claude ko bhi nahi.)
9. Play Console → **Settings → License testing** → apni Gmail add karo (test purchase free hogi).
10. Internal testing ka link phone pe kholo → Play Store se Milan install karo → Profile → Milan Plus → **Subscribe**.

## Kaise chalta hai (short)

- App Google Play ka payment page kholta hai. Payment ke baad app `play-verify` (Supabase Edge Function) ko purchase token bhejta hai.
- Function Google se confirm karta hai ki payment asli hai aur isi user ka hai, phir `entitlements.plus_until` set karta hai.
- Har baar app khulne par purchase dobara check hota hai, isliye monthly renewal apne aap chalta rehta hai.
- Koi bhi user khud se Plus nahi le sakta: `entitlements` table sirf server likh sakta hai.
