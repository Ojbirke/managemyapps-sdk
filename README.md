# ManageMyApps SDKs

Mobile SDKs for [ManageMyApps](https://managemyapps.app): active users, screens, your own events and
crashes, for iOS, Android, React Native and Flutter.

- **Privacy:** no advertising ids and no persistent ids. The SDK makes a new random id every day.
  Email addresses and long numbers are removed on the device before sending, and the server never
  stores IP addresses.
- **Offline:** events wait in a queue on disk (up to 500) and are sent when the network is back.
- **Small:** no third-party dependencies on iOS and Android.

Create a **publishable key** (`mma_pub_…`) on your app's page in ManageMyApps, then follow the
steps for your platform. The rules all SDKs follow are in [PROTOCOL.md](PROTOCOL.md).

## iOS (Swift Package Manager)

In Xcode: **File › Add Package Dependencies…** and enter
`https://github.com/Ojbirke/managemyapps-sdk`.

```swift
import ManageMyApps

// In your App initializer or application(_:didFinishLaunchingWithOptions:)
ManageMyApps.start(key: "mma_pub_…")

SettingsView().trackScreen("Settings")          // SwiftUI
ManageMyApps.track("signup", props: ["plan": .string("pro")])
```

iOS 14 or later. Uncaught Objective-C exceptions are reported as crashes on the next launch.

## Android

Add JitPack and the SDK:

```kotlin
// settings.gradle.kts
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven("https://jitpack.io")
    }
}

// app/build.gradle.kts
dependencies {
    implementation("com.github.Ojbirke:managemyapps-sdk:0.1.0")
}
```

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        ManageMyApps.start(this, "mma_pub_…")
    }
}

ManageMyApps.screen("Settings")                 // e.g. in a Compose LaunchedEffect
ManageMyApps.track("signup", mapOf("plan" to "pro"))
```

Android 5.0 (API 21) or later. Uncaught exceptions are reported as crashes on the next launch.

## React Native

```sh
npm install github:Ojbirke/managemyapps-sdk#0.1.0 @react-native-async-storage/async-storage
```

```ts
import AsyncStorage from "@react-native-async-storage/async-storage";
import ManageMyApps, { trackNavigation } from "@managemyapps/react-native";

ManageMyApps.start("mma_pub_…", { storage: AsyncStorage, appVersion: "1.0.0" });

// React Navigation
<NavigationContainer ref={ref} onReady={() => trackNavigation(ref)} />

ManageMyApps.track("signup", { plan: "pro" });
```

Uncaught JavaScript errors are reported as crashes. The package is TypeScript source, which Metro
compiles.

## Flutter

```yaml
dependencies:
  managemyapps:
    git:
      url: https://github.com/Ojbirke/managemyapps-sdk
      path: flutter
      ref: 0.1.0
```

```dart
import 'package:managemyapps/managemyapps.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ManageMyApps.start('mma_pub_…', appVersion: '1.0.0');
  runApp(MaterialApp(navigatorObservers: [ManageMyApps.observer], home: const Home()));
}

ManageMyApps.track('signup', props: {'plan': 'pro'});
```

`ManageMyApps.observer` reports named routes as screens. Flutter and platform errors are reported
as crashes.

## Common options

|                      |                                                                                                            |
| -------------------- | ---------------------------------------------------------------------------------------------------------- |
| `endpoint`           | Your ManageMyApps address. Default `https://managemyapps.app`.                                             |
| `setEnabled(false)`  | Stops collection and empties the queue, e.g. from a privacy setting in your app. The choice is remembered. |
| `screen(name)`       | A screen view. Repeating the current screen is ignored.                                                    |
| `track(name, props)` | A custom event. Names become snake_case. Up to 10 properties.                                              |
| `error(…)`           | A handled error.                                                                                           |

## Development

This repository is published from the ManageMyApps monorepo. Each SDK has its own tests:
`swift test` in the repository root, `gradle -p android testDebugUnitTest`, `npx vitest run` and
`flutter test` in `flutter/`.

MIT licensed.
