# BikeSync 🚲📡

A private, offline-first iOS cycling intercom and heads-up navigation app designed for two cyclists to communicate and track each other **without cellular service**.

---

## Features

1. **Cell-Free Peer-to-Peer Intercom**:
   * Uses Apple's native `MultipeerConnectivity` over direct Wi-Fi & Bluetooth.
   * Streams low-latency voice audio directly between iPhones.
   * **Open-Mic Mode**: Hands-free conversation so you never take your hands off the handlebars.
   * **Push-to-Talk (PTT)**: Giant thumb-friendly walkie-talkie button to cut through heavy wind noise.
   * Automatically pairs with your Bluetooth cycling helmets or earpieces.

2. **Real-Time Partner Radar & GPS Sync**:
   * Broadcasts coordinates, heading, and speed every 1.5 seconds over the radio.
   * Live distance indicator (*"45 ft away"*).
   * Directional compass radar pointing straight to your partner (*"Ahead of you"*, *"Behind you"*).
   * Map showing both your dot and your partner's moving dot in real time.

3. **100% Free to Run ($0 Recurring)**:
   * No backend servers.
   * No monthly API bills.
   * No data usage.

---

## How It's Built from Windows (No Mac Required)

This repository is configured to be compiled and delivered to your iPhones automatically using **GitHub Actions’ free macOS cloud runners**.

### 1. Push Code to a Private GitHub Repo
On your Windows machine, inside this folder:
```powershell
git init
git add .
git commit -m "Initial BikeSync commit"
git branch -M main
git remote add origin https://github.com/YOUR_USERNAME/BikeSync.git
git push -u origin main
```

### 2. Add Your Apple Developer Secrets in GitHub
In your browser, go to **developer.apple.com / App Store Connect** -> **Users and Access** -> **Integrations (Keys)**:
1. Generate an **App Store Connect API Key** (Role: Developer or Admin).
2. Download the `.p8` file and note the **Key ID** and **Issuer ID**.
3. Note your **Apple Team ID** (found under your Apple Developer Account membership details).

In your GitHub repository, go to **Settings → Secrets and variables → Actions** and add:
* `APP_STORE_CONNECT_PRIVATE_KEY`: Content of the downloaded `.p8` key file.
* `APP_STORE_CONNECT_KEY_ID`: Your Key ID (e.g. `2X9R4HXF34`).
* `APP_STORE_CONNECT_ISSUER_ID`: Your Issuer ID (e.g. `57246542-96fe-1a63-e053-0824d011072a`).
* `APPLE_TEAM_ID`: Your 10-character Apple Team ID (e.g. `A1B2C3D4E5`).

### 3. Automatic TestFlight Deployment
Every time you push changes to `main`, GitHub Actions will:
1. Spin up a cloud Mac with Xcode.
2. Generate the project via `xcodegen`.
3. Build, sign, and upload the app to **TestFlight**.
4. Both of your iPhones will receive an over-the-air notification to install the update!
