# cubocta-ScreenTint — phone + desktop brainstorm

**Cheap in money. The real cost is time. iPhone is the one wall.**

---
---
---
---

## ⦿ Routes, by platform

**Each system needs its own tint code.**

♬ **Windows** — *keep the current PowerShell app.* *Already works.* *Costs nothing.*

♬♬ **Windows Store** *(optional)* — *free registration for individual developers.* *Microsoft signs the app for free.*

♬♬♬ **Android** — *a separate Kotlin app.* *It draws the tint over other apps* *("display over other apps" permission).* *Plus a quick-settings toggle* *and the same panel with the spinning cuboctahedron.* *Can be built on GitHub,* *like your other APK.*

♬♬♬♬ **Mac / Linux** — *possible later.* *Each needs its own native code* *for the overlay and the colour curve.*

♬♬♬♬♬ <sup>1</sup> **iPhone** — *no easy way.* *Apple has refused apps that change screen colours* *(report from 2016;* *nothing newer found saying it changed).* *Realistic route:* *a short guide to Apple's built-in Colour Filters* *and Reduce White Point.*

---
---
---
---

## ⦿⦿ Android limits

**Touch-through has a ceiling.**

♬ <sup>1</sup> **Tint cap: 80 %** *(not 85 %).* *Since Android 12,* *touches only pass through an overlay* *if it's 80 % opaque or less.*

♬♬ **Blue-light cut:** *n o t verified.* *As far as I know,* *ordinary Android apps can't change the screen's colour curve* *without root.* *If so,* *Android gets the tint only.*

---
---
---
---

## ⦿⦿⦿ Money

**Two of three are cheap.**

♬ **Microsoft Store** — *$0.*

♬♬ **Google Play** — *$25,* *one time.* *(Needed for your games anyway.)*

♬♬♬ **Apple** — *$99* *every year.* *Only for iPhone or Mac.*

---
---
---
---

## ⦿⦿⦿⦿ Time

**A rough guess, not verified.**

♬ *Android, tint only:* *a few weeks* *of part-time work.*

---
---
---
---

## ⦿⦿⦿⦿⦿ Cleanest start

**Share the spec, not the code.**

♬ *Write each version natively* *for its own system.*

♬♬ *Share only the "spec":* *settings.json format,* *presets,* *panel layout.*

♬♬♬ *Cross-platform tools (like Flutter)* *would only share the panel.* *The tint and colour-curve parts* *must be written separately per system anyway.*

---
---
---
---

## Sources

- [Free developer registration for individual developers on Microsoft Store — Windows Developer Blog](https://blogs.windows.com/windowsdeveloper/2025/09/10/free-developer-registration-for-individual-developers-on-microsoft-store/)
- [What's new for individual developers — Microsoft Learn](https://learn.microsoft.com/en-my/windows/apps/publish/whats-new-individual-developer)
- [Play Console developer account — Google Play Help](https://support.google.com/googleplay/android-developer/answer/6112435) ($25 one-time)
- [Microsoft Store drops fees for individual developers — Windows Central](https://www.windowscentral.com/microsoft/windows-11/microsoft-store-drops-fees-for-individual-developers-apple-still-charges-usd99-per-year) (Apple $99/year)
- [Untrusted Touch Events in Android — Android Developers](https://medium.com/androiddevelopers/untrusted-touch-events-2c0e0b9c374c) (0.8 opacity limit)
- [Android source: cap alpha to max](https://android.googlesource.com/platform/frameworks/base/+/a451d5bae2e2)
- [Apple pulls FlexBright — MacRumors, 2016](https://www.macrumors.com/2016/03/09/apps-adjusting-display-temperature-not-allowed/)
