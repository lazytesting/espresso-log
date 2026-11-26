# Shot tasting & next-shot advice — Design

**Date:** 2026-11-25
**Status:** Approved 2026-11-26

**Mockups (approved):** design canvas
https://claude.ai/artifact/9zzz1tm3Ei14VzXWqhJDB7, row "Tasting v2 — app
theme": `HomeAdvice`, `ShotDone`, `TastingSheet` (interactive, runs the
advice rules), `ShotDetail`. They use the app's real theme (`lib/ui/theme.dart`).
The tasting sheet order is: balance, body, overall stars, flavour notes, live
advice card, Save. On the sheet a 5-star rating shows "Keep this recipe"; on
Home a 5-star shot shows no card.

## Intent

Let the user record how a shot tasted, and turn that into one concrete thing
to change on the next shot. The goal is faster dial-in: the user doesn't need
to remember the Espresso Compass, because the app applies it for them. The
advice shows on Home, right where the next shot is set up.

The app principle holds: no extra steps per shot. Tasting is optional and
never blocks saving or starting a shot.

The advice rules will be iterated on later, so they must be easy to find,
change and test.

Visual reference: the "How did it taste?" mockup in the design canvas
(https://claude.ai/artifact/9zzz1tm3Ei14VzXWqhJDB7, `Main.dc.html`). Only the
parts listed under Goals are in scope.

## Goals

- A tasting has four components:
  1. **Taste balance**: 5-step scale, -2..+2: Sour, Slightly sour, Balanced,
     Slightly bitter, Bitter.
  2. **Body**: 5-step scale, -2..+2: Watery, Light, Just right, Heavy,
     Overwhelming.
  3. **Overall rating**: 1-5 stars.
  4. **Flavour notes**: multi-select chips (optional). Fixed list for now:
     Sour, Salty, Sharp, Bitter, Dry / astringent, Harsh, Watery, Thin, Syrupy,
     Sweet, Delicious.
  Each component is optional on its own.
- Add a tasting to the shot just finished (shot-done screen).
- Add or edit a tasting on any saved shot (History detail).
- Show the tasting on the shot result view (shot done and History detail).
- Show next-shot advice on Home for the selected bean + grinder.
- Show the advice on the tasting sheet live while rating, and on the shot
  result view under the tasting.

## Non-goals

- From the mockup, these are out of scope: "Compared to your last shot",
  "Shot issues", the free-text note and the dial-in session / compass grid
  screen.
- No "Apply" button for the advice on Home: text only for now.
- No target yield in the app: yield advice is text the user acts on.
- No user-editable flavour note list.
- No tasting in History list rows (builder may add a star count if it fits
  the existing row without crowding it; not required).
- No deleting a tasting separately from its shot (clearing all fields is
  enough; see Data).

## Anti-goals

- Tasting must never be required to save a shot or start the next one.
- On Home, advice must never be shown for a shot other than the newest one
  of the selected bean + grinder (stale advice is worse than none). The
  shot result view (shot done, History detail) always shows the advice that
  shot's own tasting implies, labelled as advice after this shot; it does
  not check whether the shot is the newest.
- The Home advice is computed from the shot only. It does not compare
  against the current grind or dose on Home, and stays as computed until a
  newer shot of that bean + grinder replaces it (user's choice; may be
  revisited).
- Advice rules must not be spread over UI code: one domain function owns them.
- Cubits/UI must not depend on `drift` types.

## Constraints

- Domain layer stays free of storage packages (same as other repositories).
- Tastings live in a **new table** `Tastings`, not in `Shots` and not in
  `snapshot_json`.
- This is the first drift schema change: `schemaVersion` 1 → 2 with an
  `onUpgrade` that creates the `Tastings` table. Existing databases must
  upgrade without data loss. The generated `app_database.g.dart` is checked
  in and must be regenerated.
- Grind direction: setting `1` is finest. For coarse/fine grinders `1A` is
  finest; the coarse digit is the big step and the letter the fine step.
  So "finer" = `GrindSetting.stepped(-1)`, "coarser" = `stepped(+1)`.

## Approaches considered

- **A. Compute advice when shown (chosen).** A pure domain function maps a
  tasting plus shot context to advice. Nothing about advice is stored. Rule
  changes apply to all shots at once; editing an old tasting updates its
  advice. All rules in one tested file.
- **B. Store the advice with the tasting.** Simpler Home read, but every rule
  change leaves old tastings with old advice, and edits need re-sync. Works
  against iterating.
- **C. Rules as data (condition/action table).** Flexible but heavy for ~8
  rules; code in A is just as easy to change in this repo.

User picked A.

## Design

### Domain

`lib/domain/tasting/`:

- `Tasting`: `shotId`, `balance` (int? -2..2), `body` (int? -2..2),
  `rating` (int? 1..5), `flavourNotes` (`Set<FlavourNote>`), `updatedAt`.
  `isEmpty` when all are unset.
- `FlavourNote` enum with the 11 notes above; each note optionally implies a
  balance direction (Sour/Salty/Sharp → sour; Bitter/Dry/Harsh → bitter) or a
  body direction (Watery/Thin → thin; Syrupy → heavy). Sweet and Delicious
  imply nothing.
- `TastingRepository` port: `get(shotId)`, `save(Tasting)`,
  `delete(shotId)`.
- `next_shot_advice.dart`: the single place for the advice rules.
  `NextShotAdvice? nextShotAdvice({required Tasting tasting, required
  ShotContext shot})`, where `ShotContext` holds dose, final weight (yield),
  grind setting (`GrindSetting?`) of that shot. Returns null when there is
  nothing to advise. Step sizes are named constants at the top of the file.

`NextShotAdvice` is a small sealed type the UI turns into copy, e.g.
`GrindFiner(from, to)`, `GrindCoarser(from, to)`, `LongerYield(from, to)`,
`ShorterYield(from, to)`, `CheckPuckPrep`, `BalancedTryOtherVariable`,
plus a short reason string per type. The UI owns the wording; the domain owns
the decision.

### Advice rules (Espresso Compass)

Compass model: two axes. **Extraction** (sour ← → bitter), moved mainly by
grind; **strength** (watery ← → heavy), moved mainly by yield (ratio). A
longer yield moves towards more extraction *and* less strength; a shorter
yield the opposite. One change at a time.

Inputs: balance `b`, body `s`. When `b` or `s` is unset, it is filled from
selected flavour notes (majority direction); if still unset it counts as
"unknown".

In order, first match wins:

1. `rating == 5` → no advice.
2. Flavour notes include both a sour-type and a bitter-type note → `CheckPuckPrep`
   ("Sour and bitter together point to uneven extraction. Check distribution
   and tamping before changing grind or yield.").
3. `b` or `s` unknown → no advice (the sheet shows "Rate balance and body to
   get advice").
4. `b < 0 && s > 0` → longer yield.
5. `b > 0 && s < 0` → shorter yield.
6. `b < 0` → grind finer.
7. `b > 0` → grind coarser.
8. `s > 0` → longer yield.
9. `s < 0` → shorter yield.
10. Balanced and just right (`b == 0 && s == 0`), rating below 5 or unset →
    `BalancedTryOtherVariable` ("Taste is balanced. Try another dose or
    bean.").

Step sizes (constants): yield ±0.5 g from the shot's final weight; grind one
step (`stepped(±1)`: one number on numeric, one letter on coarse/fine).

Fallbacks:

- Grind advice but shot has no grinder/grind setting, or the setting is
  already at its limit (`stepped` returns the same setting) → use the yield
  rule for that direction instead (sour → longer yield, bitter → shorter
  yield).
- Yield advice but shot has no final weight → no advice.

Advice copy shows from → to, e.g. "Grind 3B (was 3C)", "Aim for 36.5 g out
(was 36.0 g)", plus the one-line reason.

### Data

- `Tastings` table: `shotId` (text, PK, references `Shots.id`, on delete
  cascade), `balance` int nullable, `body` int nullable, `rating` int
  nullable, `flavourNotes` text (comma-separated enum names; empty string for
  none), `updatedAt` int (micros, same converter as `Shots.recordedAt`).
- `DriftTastingRepository` in `lib/data/tasting/`.
- Saving an empty tasting deletes its row.
- Deleting a shot deletes its tasting (cascade; `PRAGMA foreign_keys = ON` is
  already set).
- `ShotRepository` gains `Future<ShotListItem?> latestFor({String? beanId,
  String? grinderId})`: newest shot matching that exact pair (null id matches
  null). Used by Home.
- Export JSON: `toExportJson` includes the tasting when there is one.
  `RecordedShot` itself does not carry the tasting (separate table).
  `formatVersion` stays 3 (tasting is an extra optional key).

### UI

- **Tasting sheet** (`lib/ui/tasting/`): a modal bottom sheet following the
  mockup's layout for the four components: shot summary line, Taste balance
  scale with the sour/bitter explainer line, Body scale, live advice card,
  Overall as 5 stars, Flavour notes chips, Save button, Skip/close. Picking a
  flavour note with a direction fills balance/body if still unset (as in the
  mockup).
- **Shot-done screen**: "Add tasting" action in the shot result view. If the
  shot is not saved yet, saving the tasting saves the shot first (same as the
  Save button), so the user never has to press both.
- **History detail** (`SavedShotScreen`): the result view shows the tasting
  (balance, body, stars, notes) and its advice, with "Add tasting" / "Edit
  tasting" opening the same sheet.
- **Shot result view**: new tasting section between the metric grid and the
  graph.
- **Home**: an advice card below the setup card, above "Start shot". A
  `NextShotAdviceCubit` (app-wide, constructed in `main()`) listens to
  `BeansCubit` and `GrindersCubit` selection changes and to tasting/shot
  saves, loads `latestFor(bean, grinder)` and its tasting, and emits the
  advice or nothing. The card shows nothing at all (no placeholder) when
  there is no advice. It also mentions which shot it's from (e.g. "From your
  08:42 shot").
- **Home refresh**: the cubit reloads when a shot or tasting is saved,
  edited or deleted. Builder chooses the mechanism (e.g. a change stream on
  the repositories, or explicit `refresh()` calls).

## Left to the builder

- Exact widget structure, star widget, chip styling (follow existing theme
  and `SectionHeader`/`MetricGrid` conventions; sentence case copy).
- Refresh mechanism for Home advice.
- Exact advice copy, within the shapes above.
- Whether History rows show a star count.
