# Rulings: base status hub, playtest phase 1 (design and feel)

Source: `docs/playtests/base-status-hub-phase1.md`, D1-D11. These rulings do not cover bugs B1-B12, which the engineer is already fixing.
Test applied: act now only if the issue would mislead the user or cause an alert to be missed or wrongly dismissed. Spec edits are in revision 4 of `docs/features/base-status-hub.md` (sections 4, 4.1, 2.1, 5.1, 9, 11 A16/A21, 12).

| ID | Ruling | Change / reason |
|---|---|---|
| D1 Flood eats a crit | **Act now** | `crit` events are never flood-limited. `info` and `warn` each get their own 30-per-minute budget per source, so info can no longer use up the warn budget. Reason: a dropped crit is a missed alert. A drop counter stays a later idea. |
| D2a One-shot scripts lose events | **Act now** | `notify` sends every event at once (no 1 s gap) until `loop`/`tick` is first called. The hub already dedupes by `seq`. Reason: dropped warnings from scripts break "post in one line". |
| D2b One-shot `raise` never clears | **Act now (doc only)** | The spec and README must say that a condition raised by a script that never calls `loop`/`tick` stays until Forget. No behaviour change. Reason: it is a stuck alert, not a missed one, and Forget handles it. |
| D3 `sources 0/1` looks broken | **Act now** | The header counts online/**monitored** sources. One-shot sources are left out of the count but still listed in Sources. Reason: a healthy base must not show as partly down. Slots used by one-shot sources: **later** (the `SOURCES FULL` flag already shows when it happens). |
| D4 Pause gives false "offline" | **Later** | It is unverified in game, clears itself within seconds and only adds History noise. Nothing is missed. The engineer may add a clock-jump guard while fixing B2 if it is trivial. |
| D5a Ack hits an off-screen selection | **Act now** | Ack acts only when the selected row is visible on the current page; otherwise it does nothing. Reason: today an alert you cannot see can be wrongly dismissed. |
| D5b Rows shift, no page indicator | **Later** | Annoying but nothing is lost: the selection follows the record and D5a covers the risk. |
| D6a Acked condition stays acked when it reopens within 2 min | **Reject** | This is the intended flap suppression. Escalating severity still re-alerts, and an offline that lasts longer than 2 min creates a new record. |
| D6b Forget, then the condition returns acked | **Act now** | A condition cleared by Forget never reopens; it comes back as a new, unacked record. Reason: Forget is not an ack, so returning acked is a wrong dismissal. |
| D7a Ack All from History/Sources | **Act now** | Ack All works only in Active. Elsewhere it is drawn grey and does nothing. Reason: it can dismiss alerts the user cannot see. |
| D7b One-tap Ack All / Forget | **Act now** | Both need a second tap on `Confirm` within 5 s. Any other tap, a view change or 5 s cancels. Reason: one stray tap dismisses everything. |
| D7c No feedback for an Ack that does nothing | **Later** | Nothing is dismissed, so the alert visibly stays. |
| D8 History hard to read | **Later** | It is a readability issue and nothing is missed. |
| D9a Wrong key leaves no trace | **Act now** | The hub terminal logs `ignored: wrong key from computer <cid> (<src>)` (both sanitised), at most once per 30 s. Reason: a misconfigured sender otherwise loses all its alerts silently. |
| D9b Two computers, one source name | **Later** | Sources already shows the computer ID, and the names in section 7 are unique. |
| D10a Stale crit looks handled | **Act now** | Stale rows keep their severity colour unless acked, and end in `STALE` (`ACK STALE` if acked). Reason: a grey unacked crit reads as dealt with. |
| D10b Tab contrast | **Later** | Check it in game first. |
| D11 First monitor taken; basic monitor accepted | **Later** | The spec and README require one advanced monitor of at least 4x3. Add detection after the in-game check. |

## Needs the user's decision
None of the changes above touch the behaviours the user explicitly approved (acknowledge only at the monitor, shared-key security, warnings staying in the goggles until acked or expired). D1, D3, D5a, D6b, D7 and D10a do change spec rules that the user saw. They tighten safety and do not change intent, so they are listed for the user's information.

D6a was rejected to keep the approved spec as it is. If the user wants every recurrence to re-alert, that is their call.

## Notes for the engineer
- D2a: one-shot scripts in a tight loop can now send many messages, just as `crit` already can. Bear this in mind for the B2 fix (event queue overflow).
- New acceptance criterion A21 (phase 1, sim) covers D1, D2a, D3, D6b and D9a. A16 now also covers D5a, D7 and D10a.
