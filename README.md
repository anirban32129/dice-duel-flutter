# Dice Duel Online (Flutter Android App)

Native Flutter Android client for **Dice Duel Online**, connected to the live multiplayer backend at `https://diceduel-arena.cloud.run` (`wss://diceduel-arena.cloud.run`).

## Features
- **Real-time multiplayer rooms:** Create or join rooms by 6-character code or invite link (cross-compatible with web players!)
- **All 4 game modes:** Numbers, Colors (12 distinct colors), Mixed, and Elimination
- **Free-to-play Play Coins (`PTS`):** Non-gambling virtual round entries, pool, and score tracker
- **Offline-forfeit winner rule:** If an online opponent leaves or disconnects (5-second reconnect grace), the match is dismissed and the remaining online player wins
- **Cosmetics & Themes Shop:** Dice skins (Classic, Cyber Gold, Crimson Obsidian, Neon Aurora), board themes (Midnight Neon, Royal Emerald, Vaporwave), VIP badge, and Rewarded Ad Preview for Cosmetic Coins
- **Live extras:** Coin Toss / Digital Draw, 10-second circular turn timer, online voting, room chat, match history, and auto-reconnect

## Download APK
Every push to `main` runs **GitHub Actions** (`.github/workflows/build-apk.yml`) to test and compile a release APK.
Go to **Actions → Build Dice Duel Flutter APK → latest run → Artifacts → `dice-duel-online-apk`**.

## Local Build
```bash
flutter pub get
flutter test
flutter build apk --release
```
Output: `build/app/outputs/flutter-apk/app-release.apk`
