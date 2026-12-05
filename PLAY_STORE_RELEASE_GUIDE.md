# WavePass Android — Google Play Store Publishing Guide

WavePass CI already builds a signed Android App Bundle (`app-release.aab`) on every version tag (`vX.Y.Z+BUILD`) using your release keystore and publishes it alongside `app-release.apk` to `Icedmist/WavePass-App`.

## 1. Prerequisites Verified in This Repo
- **Application ID:** `com.wavepass.wavepass_mobile` (`android/app/build.gradle.kts`)
- **Signed Release Bundle:** `.github/workflows/release.yml` produces signed `app-release.aab`
- **Target & Compile SDK:** Managed by Flutter (`compileSdk = flutter.compileSdkVersion`, `targetSdk = flutter.targetSdkVersion`)
- **R8 / ProGuard:** Enabled in `release` build type (`proguard-android-optimize.txt` + `proguard-rules.pro`)
- **In-App Legal Screens:** Privacy Policy (`/privacy`) and Terms of Use (`/terms`) built in
- **Account Deletion:** In-app Delete Account flow present in Account Center (required by Google Play Data Safety policy)

## 2. Step-by-Step Google Play Console Upload
1. Download `app-release.aab` from the latest release on `https://github.com/Icedmist/WavePass-App/releases`.
2. Open [Google Play Console](https://play.google.com/console) → **Create app** (App name: `WavePass`, Default language: English, Free app).
3. Complete **App Content** declarations:
   - **Privacy Policy URL:** `https://nexawavepass.com/privacy`
   - **Data Safety:** Declare email, device diagnostics/network info, and Paystack payment reference metadata; confirm data is encrypted in transit (HTTPS/TLS) and users can request account deletion in-app.
   - **Permissions Justification:**
     - `CAMERA`: Scanning QR vouchers / barcode passes.
     - `ACCESS_FINE_LOCATION` / `NEARBY_WIFI_DEVICES`: Discovering local MikroTik routers on the operator's Wi-Fi LAN.
     - `POST_NOTIFICATIONS`: Instant payment, transfer approval, and subscription renewal alerts.
4. Prepare Store Listing assets:
   - **App Icon:** 512×512 PNG
   - **Feature Graphic:** 1024×500 PNG
   - **Phone Screenshots:** At least 2–4 screenshots (Dashboard, Sell Pass, Voucher Lifecycle, Router Setup)
5. **Release Track:**
   - Start with **Closed Testing** (or **Internal Testing** for instant verification with your own devices) → upload `app-release.aab`.
   - Enroll in **Play App Signing** (recommended: upload your existing release keystore or let Google manage the app signing key while keeping your GitHub keystore as the upload key).
   - Once tested, promote to **Production**.

## 3. Ongoing Releases
Every time you tag a release in `WavePass-Android` (e.g. `git tag -a v1.1.0+15 -m "..." && git push origin v1.1.0+15`):
1. GitHub Actions automatically runs tests, builds signed `app-release.apk` and `app-release.aab`, and publishes both to `Icedmist/WavePass-App`.
2. Upload the new `app-release.aab` to Play Console (sideloaded devices also automatically detect the new APK via the built-in in-app updater).
