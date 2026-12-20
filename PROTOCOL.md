# ManageMyApps mobile SDK protocol

All mobile SDKs (iOS, Android, React Native, Flutter) follow the same rules, so numbers from
different platforms can be compared. The server describes the format in its OpenAPI document at
`/v1/openapi.json`.

## Sending

- `POST {endpoint}/v1/events`, default endpoint `https://managemyapps.app`.
- Headers: `Authorization: Bearer mma_pub_…` and `Content-Type: application/json`.
- Body: `{"events": [ … ]}`, 1 to 100 events. The server always answers `202`.
- Only publishable keys (`mma_pub_`). An SDK refuses to start with any other key.
- Retry on network errors, `429` and `5xx`, with backoff of 5 s, 10 s, 20 s … up to 5 min.

## Events

| What          | `type`     | `name`                            | Other fields                                   |
| ------------- | ---------- | --------------------------------- | ---------------------------------------------- |
| Session start | `session`  | `start`                           | `props.sdk` = `"ios/0.1.0"` etc.               |
| Screen view   | `pageview` | –                                 | `screen` = screen name, at most 100 characters |
| Custom event  | `custom`   | snake_case, at most 50 characters | `props`                                        |
| Handled error | `error`    | `exception`                       | `props.message`, `props.kind`, `props.frame`   |
| Crash         | `error`    | `crash`                           | the same, plus `props.fatal = true`            |

Each event has `ts` (ISO 8601 UTC), `platform` (`ios` or `android`), `device` and, when known,
`app_version`.

- **Session:** a new session starts at launch, and when the app returns to the foreground after
  more than 30 minutes away.
- **Screen:** repeating the current screen is ignored.
- **Crash:** written to disk in the crash handler and sent on the next launch.

## Privacy

- **`device`:** 22 random characters from `[A-Za-z0-9]`, generated on the device and replaced
  when the UTC day changes. It is never derived from hardware ids, advertising ids or the user.
  The server stores only a salted daily hash.
- **Cleaning:** before sending, every string value (props, messages, screen names) has email
  addresses replaced by `[email]` and digit runs of 8 or more by `[number]`. Strings are capped at
  200 characters and props at 10 keys. The server rejects a batch that still contains such data.
- **Opt-out:** `setEnabled(false)` stops collection and empties the queue. The choice is stored.
- No IP addresses are stored. The server uses the address only to look up the country.

## Queue

- Events are kept in a queue of at most 500 (the oldest are dropped first) and saved to disk.
- The queue is sent every 15 seconds, when the app goes to the background, and right after a crash
  report is queued.
