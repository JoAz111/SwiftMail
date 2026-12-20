# UI ↔ FFI data contract (native shell)

The SwiftUI shell reads all mailbox data through **`ZenMailEngine`** and the **`MailThread`**
model. The concurrent FFI work owns `Models/MailModels.swift`; the UI does **not** edit it.
This file documents what the UI consumes so the FFI engine can satisfy it.

## Keep stable
- `protocol ZenMailEngine { func threads(in mailbox: Mailbox) async throws -> [MailThread] }`
- `MailThread: Identifiable, Equatable` returned from the engine.

## Fields the UI reads today (current `MailThread` shape — sufficient for the shell clone)
`id`, `sender`, `senderEmail`, `subject`, `snippet`, `dateLabel` (String), `categories`
(`[String]`), `avatarText`, `isUnread`, `bodyPreview`, `bodyHTML`.

The thread list currently groups by the `dateLabel` string and renders it per row.

## Nice-to-have for full fidelity (when the FFI model lands — additive, no UI breakage)
- **`date: Date`** (or epoch millis) — lets the list render Gmail-style group headers
  ("Today/Yesterday/Mar 12") *and* per-row time/short-date labels independently, instead
  of reusing one `dateLabel` string for both.
- **`messageCount: Int`** — for the "· N" count next to the sender on multi-message threads.
- **`attachments: [String]`** (filenames) or a count — for the row attachment chips.

If you add `date`, the UI will switch grouping/row labels to derive from it; until then it
uses `dateLabel`. Please keep additions **additive** (don't rename/remove the fields above)
so the shell keeps compiling while both workstreams are in flight.

## Settings surface (added 2026-07-01)

The settings pane reads/writes through additional `ZenMailEngine` methods (onboarding,
AI, signatures, vacation, meta key-value). All of them have **default
implementations** in a protocol extension (`ZenMailEngine.swift`) returning benign
values, so existing engine conformances and test fakes keep compiling unchanged.
Concrete engines override them, mapping service DTOs to UI-owned models in
`Models/SettingsModels.swift`.
Vacation timestamps cross the boundary as **epoch milliseconds** (Gmail convention);
the mapping and its tests live with the native Gmail settings service.
