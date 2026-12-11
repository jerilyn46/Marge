# Privacy Policy — Marge

**Effective date:** December 10, 2026  
**App:** Marge (Android), package `com.jerilynroberts.marge`  
**Developer:** Jerilyn Roberts  
**Contact:** jerilyn46@gmail.com

## What this app is

Marge is a casual dice pot game for adults (18+). Gameplay uses **virtual gems only**. Virtual gems have no cash value. You cannot deposit real money into a cashable balance, withdraw gems, sell or trade gems to other people, or cash out for money, gift cards, or any other prize of real-world value. There is no real-money gambling in this app.

Optional in-app purchases through Google Play Billing buy more virtual gems for use only in Marge. Google bills those purchases. We never receive your card number.

You can play offline (against bots, or pass-and-play on one phone) or online with friends, using a room code or by inviting friends you've added by username. There is **no chat** in Marge.

## Offline play

Offline, your player name, settings, offline gem balance, and progress are stored **on your phone only**. We don't receive them. (Crash reports, described below, are the one exception and can be sent even if you only play offline.)

## Crash reports and diagnostics (Firebase Crashlytics)

To find and fix crashes, Marge uses **Google Firebase Crashlytics**. It is on for everyone using the Play Store version of the app, including people who only play offline. When the app crashes or hits a serious error, Crashlytics sends Google:

- the crash or error details (stack trace) and the app version;
- device and system information, such as device model, Android version, available memory and disk space, and whether the device is rooted;
- a random **Crashlytics installation ID**, used to count how many devices a crash affects.

Crash reports don't include your display name, username, room codes, or gem balances, and we don't attach your online account ID to them. Google processes crash reports for us as our service provider and keeps them for **90 days**. We use them only to fix bugs and keep the app stable, never for advertising, and we don't sell them.

## Online play and your anonymous online account

When you choose to play online, Marge creates an **anonymous online account** using Google Firebase Authentication. We don't ask for your email, phone number, password, or real name. To run online games we use Google Firebase services (Authentication, Cloud Firestore, Cloud Functions, and Cloud Messaging), which process data for us on Google's servers.

For online play we store:

- **Your anonymous account ID**, created by Firebase.
- **Your display name.** You can choose one; if you don't, we show "Player" plus a few characters of your account ID. Other players in your room can see it.
- **Room information:** room codes, who is seated, and the moves, dice, pot, and results needed to run and settle each game.
- **Your online gem balance**, which is kept on our server so online games stay fair. It is separate from your offline gems.
- **A notification token** for your device, so we can send you "your turn" and game-invite notifications.
- **Basic technical logs** our server functions write to keep online play working and to catch errors or cheating.

We use this data only to run online games, deliver your-turn and invite notifications, keep gem balances fair, and protect the service from cheating and abuse. We don't use it for advertising and we don't sell it.

Don't put private information in your display name, because other players can see it.

## Friends and usernames

If you choose to use Friends, you pick a **username** (3–16 letters, numbers, or underscores).

- **Your username and display name are public to other Marge players.** Anyone playing online can **search** for usernames, and search results show the username and display name. Don't use your real name or anything private.
- **Friend lists and friend requests:** we store who you've added as a friend, requests you've sent and received, and when. Both people in a friendship can see it.
- **Blocks:** we store who you've blocked. Blocking someone removes them as a friend, cancels requests between you, and stops them from sending you requests or invites. We don't tell the other person they've been blocked.
- **Game invites:** when you invite a friend to a game, we store who sent it, who it's for, the room, and when it was sent. An invite **expires after about 10 minutes** and is deleted automatically, normally within 24 hours.
- **Abuse protection:** to limit spam and automated searches, our servers count requests using a scrambled (hashed) form of your IP address. These counters are deleted automatically within about an hour.

We use friends data only to run Friends and invites and to protect the service from spam and abuse. Like all online-play data, it stays in Google Firebase, isn't used for advertising, and isn't sold.

## Notifications

Marge can show "your turn" and game-invite notifications. In online games, our server sends them through Firebase Cloud Messaging using your device's notification token. Some reminders are created on your phone only. You can turn notifications off at any time in Android settings.

## Ads (Google AdMob)

Marge shows ads using Google AdMob and, where required (including the EEA, UK, and Switzerland), Google's User Messaging Platform consent form.

Google may collect and process data as described in Google's policies, including:

- your advertising ID and other device identifiers
- your IP address, which may be used to estimate your approximate location
- app activity related to ads, such as app launches, taps, and ad or video views
- diagnostic and performance data about the app and the ads SDK

Google uses this data for advertising, ad measurement, analytics, and fraud prevention. It is shared with Google. We don't sell it.

You can reset or delete your advertising ID in Android settings. Where consent is required, we ask before showing personalized ads, and Settings includes a privacy and ad-consent option.

## In-app purchases

If you buy a gem pack, Google Play Billing processes the payment, and Google collects your payment details under Google's terms. The app receives only the purchase information it needs to give you the gems, such as the product ID and purchase status. We don't receive or store card numbers.

## Children

Marge is intended for **adults 18 and older**. It is not directed to children and is not part of Google Play's Designed for Families program. We don't knowingly collect personal information from children. If you believe a child has given us personal information, email jerilyn46@gmail.com and we will delete it.

## Who we share data with

- **Google Firebase** processes online-play, friends, and crash-report data for us as our service provider.
- **Google AdMob** receives ad-related data as described above.
- **Google Play** handles purchases.
- **Other players** see your username and display name (including in search), and players in your room see your game moves. Your friends see that you're friends, and a friend you invite sees the invite.
- We may disclose information if the law requires it, or to protect the rights, safety, or property of players or the developer.

We don't sell personal information.

## How long we keep data

- **Finished online games:** the room, including the display names shown on its results, is deleted automatically **within 24 hours** after the game ends.
- **Abandoned rooms:** a room nobody is using is deleted within about **1 hour**.
- **Game invites:** expire after about **10 minutes** and are deleted automatically, normally within 24 hours.
- **Abuse-protection counters (hashed IP):** deleted within about **1 hour**.
- **Crash reports:** kept by Google for **90 days**.
- **Your online account, display name, username, friends, requests, blocks, online gem balance, and notification token:** kept until you delete your online data (see below), or until we shut down online play.
- **On-phone data:** kept until you clear the app's storage or uninstall it.
- **Ad and purchase data:** kept by Google under Google's own policies.

Data sent to and from Firebase and AdMob is encrypted in transit. No method of storage or transfer is 100% secure.

## Deleting your data

**In the app:** go to **Settings → Delete my online data** (it's also in the online lobby). This permanently deletes your anonymous online account, display name, username, friend list, friend requests, blocks you've placed, invites, online gem balance, notification token, and your seat in any open rooms. You're also removed from other players' friend lists and requests.

If you're in a game that's in progress, you leave it: you keep the gems you had at the table, and you're out of that game. The game goes on if two or more players are still in; if only one is left, the game ends and that player wins the pot. Your name may still appear on the results of games that already finished until those rooms are deleted, within 24 hours. Offline play and your offline gems are not affected.

Two small things are kept briefly after you delete, for safety:

- **Your old username is held for 30 days.** During that time nobody else can take it, so no one can pretend to be you. Only the username itself is kept; it isn't linked to a profile or friends.
- **A "deleted account" marker is kept for about 2 hours**, so sign-in tokens issued before you deleted can't be used to reach the service.

**Uninstalling** deletes on-phone data, but it does **not** delete your online data. Please use Delete my online data before you uninstall. If you've already uninstalled, email jerilyn46@gmail.com. Because online accounts are anonymous, we may need details such as your username or display name and roughly when you last played online to find your data.

**Other choices:**

- Reset your advertising ID, or opt out of personalized ads, in Android settings and through the in-app privacy and ad-consent option.
- Manage Google Play purchase history and refunds in your Google account.
- To ask about crash reports linked to your device, email jerilyn46@gmail.com.

## Changes

We may update this policy. When we do, we will change the effective date above. If a change is significant, we will update this page before the new version of the app is offered on Google Play.

## Contact

Jerilyn Roberts  
jerilyn46@gmail.com
