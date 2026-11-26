# Shot Tasting & Next-Shot Advice Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the user rate a shot (balance, body, stars, flavour notes), store it in a new `Tastings` table, and show Espresso-Compass advice for the next shot on the tasting sheet, the shot result view and Home.

**Architecture:** A pure domain function `nextShotAdvice` turns a `Tasting` plus a `ShotContext` into a sealed `NextShotAdvice`; nothing about advice is stored. Tastings are a separate drift table (schema v2) behind a `TastingRepository` port. Home gets an app-wide `NextShotAdviceCubit` that loads the newest shot of the selected bean + grinder and its tasting.

**Tech Stack:** Flutter (FVM 3.47.9), flutter_bloc, drift, provider, go_router, flutter_test + mockito + bloc_test.

**Spec:** `docs/superpowers/specs/2026-11-25-shot-tasting-design.md` (mockups linked there: `TastingSheet`, `ShotDone`, `ShotDetail`, `HomeAdvice`).

## Global Constraints

- Prefix all Flutter/Dart commands with `fvm`.
- `lib/domain/` imports no drift/Flutter; cubits and widgets never import `drift` types.
- Balance and body are ints -2..2, rating is int 1..5, each nullable; flavour notes a set.
- Yield step `0.5` g; grind step `1` (`GrindSetting.stepped(-1)` = finer, `+1` = coarser; 1 / 1A is finest).
- Advice is never stored; it is always computed by `nextShotAdvice`.
- UI copy is sentence case; ratios `1:2.0`; times via `formatTime` from `lib/ui/history/history_format.dart`.
- Tasting never blocks saving a shot or starting one.
- `RecordedShot.formatVersion` stays 3.
- After schema change run `fvm dart run build_runner build --delete-conflicting-outputs` and commit `app_database.g.dart`.
- Each task ends with `fvm flutter analyze` clean and `fvm flutter test` green.

## Review Focus

1. Grind already at its limit (numeric `1`/`10`, coarse/fine `1A`/`10Z`): advice falls back to the yield rule for that direction, never "Grind 1A (was 1A)". Test in Task 2.
2. Shot without grinder, or grind text that no longer parses for the grinder's type: grind advice falls back to yield, no crash. Tests in Task 2 (null setting) and Task 7 (unparsable text gives null setting).
3. A stored flavour note name that is no longer in the enum: ignored on read, not a crash. Test in Task 3.
4. Deleting a shot that has a tasting: tasting row gone (cascade), Home advice cleared. Tests in Task 3 and Task 7.
5. Fast bean/grinder switching on Home: an older load must not overwrite advice for the newer selection. Test in Task 7.

---

### Task 1: Tasting domain model and port

**Files:**
- Create: `lib/domain/tasting/tasting.dart`, `lib/domain/tasting/flavour_note.dart`, `lib/domain/tasting/tasting_repository.dart`
- Create: `test/support/in_memory_tasting_repository.dart`
- Test: `test/domain/tasting/tasting_test.dart`

**Interfaces:**
- Produces:
  - `enum FlavourNote { sour, salty, sharp, bitter, dryAstringent, harsh, watery, thin, syrupy, sweet, delicious }` with `String get label` (`'Sour'`, `'Salty'`, `'Sharp'`, `'Bitter'`, `'Dry / astringent'`, `'Harsh'`, `'Watery'`, `'Thin'`, `'Syrupy'`, `'Sweet'`, `'Delicious'`), `int? get balanceDirection` (-1 for sour/salty/sharp, +1 for bitter/dryAstringent/harsh, else null), `int? get bodyDirection` (-1 watery/thin, +1 syrupy, else null).
  - `class Tasting extends Equatable { final String shotId; final int? balance; final int? body; final int? rating; final Set<FlavourNote> flavourNotes; final DateTime updatedAt; bool get isEmpty; Tasting copyWith(...); }` — `copyWith` must be able to clear nullable fields (use `ValueGetter<int?>?` params or explicit `clearBalance` flags; implementer's choice). `toJson()` / `fromJson()` for export: keys `balance`, `body`, `rating`, `flavourNotes` (list of enum names), `updatedAt` (ISO 8601).
  - `abstract class TastingRepository { Future<Tasting?> get(String shotId); Future<void> save(Tasting tasting); Future<void> delete(String shotId); }` — `save` of an `isEmpty` tasting deletes it.
  - `InMemoryTastingRepository implements TastingRepository` (public `Map<String, Tasting> tastings`).

- [ ] **Step 1: Write failing tests** in `test/domain/tasting/tasting_test.dart`:
  - `isEmpty is true with no balance, body, rating or notes` / `false when only rating is set`.
  - `FlavourNote directions`: `expect(FlavourNote.salty.balanceDirection, -1)`, `expect(FlavourNote.harsh.balanceDirection, 1)`, `expect(FlavourNote.syrupy.bodyDirection, 1)`, `expect(FlavourNote.sweet.balanceDirection, isNull)`.
  - `toJson/fromJson round-trips` a tasting with `balance: -1, body: 0, rating: 3, flavourNotes: {sour, sweet}`.
  - `fromJson ignores unknown flavour note names` (`'flavourNotes': ['sour', 'smoky']` → `{FlavourNote.sour}`).
- [ ] **Step 2: Run** `fvm flutter test test/domain/tasting/tasting_test.dart` — expect FAIL (missing files).
- [ ] **Step 3: Implement** the three domain files and the in-memory fake.
- [ ] **Step 4: Run** the test — expect PASS.
- [ ] **Step 5: Commit** `feat: add tasting domain model`.

### Task 2: Next-shot advice rules

**Files:**
- Create: `lib/domain/tasting/next_shot_advice.dart`
- Test: `test/domain/tasting/next_shot_advice_test.dart`

**Interfaces:**
- Consumes: `Tasting`, `FlavourNote` (Task 1); `GrindSetting` (`lib/domain/grinder/grind_setting.dart`).
- Produces:
  - `const double yieldStepGrams = 0.5; const int grindSteps = 1;` (top of file).
  - `class ShotContext { final double? finalWeight; final GrindSetting? grindSetting; const ShotContext({this.finalWeight, this.grindSetting}); }`
  - `enum AdviceReason { sour, bitter, sourAndHeavy, bitterAndThin, heavy, thin }`
  - `sealed class NextShotAdvice { bool get showOnHome; }` with:
    - `ChangeGrind({required GrindSetting from, required GrindSetting to, required AdviceReason reason})` — showOnHome true
    - `ChangeYield({required double from, required double to, required AdviceReason reason})` — showOnHome true
    - `CheckPuckPrep()` — true
    - `TryOtherVariable()` — true (balanced + just right, rating < 5 or unset)
    - `KeepRecipe()` — false (rating 5)
    - `NeedsBalanceAndBody()` — false
    - `NoAdvice()` — false (yield advice but no final weight)
    All subclasses `Equatable`.
  - `NextShotAdvice nextShotAdvice({required Tasting tasting, required ShotContext shot})`

Rules, in order (from the spec; first match wins). Effective `b`/`s` = the tasting value, or if null the majority direction of selected notes (`balanceDirection`/`bodyDirection`; a tie or none stays null):
1. `rating == 5` → `KeepRecipe`.
2. Notes contain a note with `balanceDirection == -1` and one with `+1` → `CheckPuckPrep`.
3. `b == null || s == null` → `NeedsBalanceAndBody`.
4. `b < 0 && s > 0` → longer yield, reason `sourAndHeavy`.
5. `b > 0 && s < 0` → shorter yield, reason `bitterAndThin`.
6. `b < 0` → grind finer, reason `sour`.
7. `b > 0` → grind coarser, reason `bitter`.
8. `s > 0` → longer yield, reason `heavy`.
9. `s < 0` → shorter yield, reason `thin`.
10. otherwise → `TryOtherVariable`.

Grind fallback: if `shot.grindSetting == null` or `stepped(±grindSteps) == grindSetting`, use yield in the same direction (finer → longer yield, coarser → shorter yield), keeping the reason. Yield with `finalWeight == null` → `NoAdvice`. Yield `to` = `finalWeight ± yieldStepGrams`.

- [ ] **Step 1: Write failing tests**, one per rule plus fallbacks. Use `ShotContext(finalWeight: 36.0, grindSetting: GrindSetting.coarseFine(3, 'C'))` unless stated. Key assertions:
  - rating 5 with sour balance → `KeepRecipe()`.
  - notes `{sour, bitter}`, balance 0, body 0 → `CheckPuckPrep()`.
  - balance null, body 0, no notes → `NeedsBalanceAndBody()`.
  - balance null, notes `{sour}`, body 0 → `ChangeGrind(from: 3C, to: 3B, reason: sour)`.
  - balance -1, body 1 → `ChangeYield(from: 36.0, to: 36.5, reason: sourAndHeavy)`.
  - balance 2, body -2 → `ChangeYield(from: 36.0, to: 35.5, reason: bitterAndThin)`.
  - balance -1, body 0 → `ChangeGrind(from: 3C, to: 3B, reason: sour)`.
  - balance 1, body 0 → `ChangeGrind(from: 3C, to: 3D, reason: bitter)`.
  - balance 0, body 1 → `ChangeYield(36.0 → 36.5, heavy)`; body -1 → `ChangeYield(36.0 → 35.5, thin)`.
  - balance 0, body 0, rating 4 → `TryOtherVariable()`; rating null → `TryOtherVariable()`.
  - numeric grinder `GrindSetting.numeric(5)`, balance -1, body 0 → `ChangeGrind(5 → 4)`.
  - **Review Focus 1:** grind `1A`, balance -1, body 0 → `ChangeYield(36.0 → 36.5, sour)`; grind `10Z`, balance 1 → `ChangeYield(36.0 → 35.5, bitter)`; numeric `1` sour → yield.
  - **Review Focus 2:** `grindSetting: null`, balance -1, body 0 → `ChangeYield(36.0 → 36.5, sour)`.
  - `finalWeight: null`, balance 0, body 1 → `NoAdvice()`.
  - `showOnHome`: true for ChangeGrind/ChangeYield/CheckPuckPrep/TryOtherVariable, false for the rest.
- [ ] **Step 2: Run** `fvm flutter test test/domain/tasting/next_shot_advice_test.dart` — expect FAIL.
- [ ] **Step 3: Implement** `next_shot_advice.dart`.
- [ ] **Step 4: Run** — expect PASS.
- [ ] **Step 5: Commit** `feat: add espresso compass next-shot advice rules`.

### Task 3: Tastings table, migration and drift repository

**Files:**
- Modify: `lib/data/db/app_database.dart` (add `Tastings` table, `schemaVersion` 2, `onUpgrade`)
- Regenerate: `lib/data/db/app_database.g.dart`
- Create: `lib/data/tasting/drift_tasting_repository.dart`
- Test: `test/data/tasting/drift_tasting_repository_test.dart`, `test/data/db/app_database_migration_test.dart`

**Interfaces:**
- Consumes: `Tasting`, `FlavourNote`, `TastingRepository` (Task 1).
- Produces: `@DataClassName('TastingRow') class Tastings` — `shotId` text PK `references(Shots, #id, onDelete: KeyAction.cascade)`, `balance`/`body`/`rating` nullable int, `flavourNotes` text (comma-separated enum names, `''` for none), `updatedAt` int mapped with `_MicrosDateTime`. `DriftTastingRepository(AppDatabase db) implements TastingRepository`.

- [ ] **Step 1: Capture v1 DDL** before touching the schema: in a scratch test, open `AppDatabase.memory()`, run `SELECT sql FROM sqlite_master WHERE type='table'`, and paste the four `CREATE TABLE` statements as a `const v1Schema` list in `test/data/db/app_database_migration_test.dart`.
- [ ] **Step 2: Write failing tests.**
  - Migration test `upgrading a v1 database keeps shots and adds tastings`: `NativeDatabase.memory(setup: (raw) { for (s in v1Schema) raw.execute(s); raw.execute(<insert one shot row>); raw.userVersion = 1; })`, wrap in `AppDatabase(...)`, then assert the shot is still listed by `DriftShotRepository.list()` and `DriftTastingRepository.save/get` works.
  - Repository tests: `get returns null when none`, `save then get round-trips` (balance -1, body 0, rating 3, notes {sour, sweet}), `save overwrites`, `saving an empty tasting deletes the row`, `delete removes it`.
  - **Review Focus 3:** insert a row directly with `flavourNotes: 'sour,smoky'` → `get` returns `{FlavourNote.sour}`.
  - **Review Focus 4:** save shot + tasting, `DriftShotRepository.delete(shotId)` → tasting `get` returns null.
- [ ] **Step 3: Run** `fvm flutter test test/data/tasting test/data/db` — expect FAIL.
- [ ] **Step 4: Implement** table, `schemaVersion => 2`, `onUpgrade: (m, from, to) async { if (from < 2) await m.createTable(tastings); }` (keep existing `beforeOpen`), run build_runner, implement repository.
- [ ] **Step 5: Run** — expect PASS; also `fvm flutter test test/data` green.
- [ ] **Step 6: Commit** `feat: store tastings in sqlite (schema v2)`.

### Task 4: Latest shot per bean + grinder, export with tasting

**Files:**
- Modify: `lib/domain/shot/shot_repository.dart`, `lib/data/shot/drift_shot_repository.dart`, `test/support/in_memory_shot_repository.dart`, `lib/domain/shot/recorded_shot.dart`
- Test: `test/data/shot/drift_shot_repository_test.dart`, `test/domain/shot/recorded_shot_test.dart` (create if absent)

**Interfaces:**
- Produces:
  - `Future<ShotListItem?> ShotRepository.latestFor({String? beanId, String? grinderId})` — newest by `recordedAt` whose bean id and grinder id both equal the arguments; a null argument matches only null (`isNull`), not "any".
  - `Map<String, dynamic> RecordedShot.toExportJson({Bean? bean, Grinder? grinder, Tasting? tasting})` adds key `'tasting': tasting?.toJson()`.

- [ ] **Step 1: Write failing tests**: `latestFor returns newest shot of that pair`; `latestFor ignores shots of other pairs` (newer shot with other bean exists → still returns the older matching one); `latestFor with null bean matches only shots without bean`; `latestFor returns null when none`; `toExportJson includes tasting` / `has tasting: null when none`.
- [ ] **Step 2: Run** — expect FAIL.
- [ ] **Step 3: Implement** in the port, drift (`select ... where ... orderBy desc recordedAt limit 1`, reuse the summary-column mapping of `list()`), in-memory fake, and `toExportJson`.
- [ ] **Step 4: Run** `fvm flutter test test/data/shot test/domain/shot` — expect PASS.
- [ ] **Step 5: Commit** `feat: find latest shot per bean and grinder`.

### Task 5: Tasting sheet and advice copy

**Files:**
- Create: `lib/ui/tasting/tasting_sheet.dart`, `lib/ui/tasting/advice_copy.dart`, `lib/ui/tasting/advice_card.dart`
- Test: `test/ui/tasting/tasting_sheet_test.dart`, `test/ui/tasting/advice_copy_test.dart`

**Interfaces:**
- Consumes: Tasks 1–2.
- Produces:
  - `class AdviceCopy { final String title; final String body; }` and `AdviceCopy adviceCopy(NextShotAdvice advice)`. Titles fixed by the mockup: ChangeGrind → `'Grind ${to.text} (was ${from.text})'`; ChangeYield → `'Aim for ${to.toStringAsFixed(1)} g out (was ${from.toStringAsFixed(1)} g)'`; CheckPuckPrep → `'Check your puck prep'`; TryOtherVariable → `'Try another dose or bean'`; KeepRecipe → `'Keep this recipe'`; NeedsBalanceAndBody → `'Rate balance and body'`; NoAdvice → `'No tip for this shot'`. Bodies per reason as in `TastingSheet.dc.html` (e.g. sour + grind: "A finer grind extracts more and takes the sourness away.").
  - `class AdviceCard extends StatelessWidget { AdviceCard({required String label, required NextShotAdvice advice, String? footer}) }` — lightbulb icon, accent label (`'Next shot'` / `'After this shot'`), title, body, optional footer line; styled like the mockup (surface tinted with `colorScheme.primary`, no left border).
  - `Future<Tasting?> showTastingSheet(BuildContext context, {required String shotId, required ShotContext shot, required String summary, Tasting? initial})` — modal bottom sheet (`isScrollControlled: true`); returns the edited `Tasting` on "Save tasting", null on close. Layout order: title "How did it taste?" + "Everything is optional." + close button, summary line, Taste balance (5 dots, labels Sour / Balanced / Bitter, value label, explainer line), Body (5 dots, Watery / Just right / Overwhelming), Overall (5 star buttons, tapping the current star clears), Flavour notes (`FilterChip`s), live `AdviceCard` (label `'Next shot'`, shown for every advice type), "Save tasting" `FilledButton`. Tapping a dot that is selected clears it. Selecting a note with a direction fills balance/body when still null.

- [ ] **Step 1: Write failing tests.**
  - `advice_copy_test`: one expectation per subtype title, e.g. `adviceCopy(ChangeGrind(from: 3C, to: 3B, reason: sour)).title == 'Grind 3B (was 3C)'`, `ChangeYield(36.0 → 36.5).title == 'Aim for 36.5 g out (was 36.0 g)'`.
  - `tasting_sheet_test`: tapping "Slightly sour" dot, "Just right" dot and 3rd star, then "Save tasting" pops `Tasting(balance: -1, body: 0, rating: 3, …)`; live card shows `'Grind 3B (was 3C)'` after those taps; selecting chip "Sour" with balance unset sets balance -1; tapping 5th star shows `'Keep this recipe'`; close returns null; `initial` values are preselected.
- [ ] **Step 2: Run** `fvm flutter test test/ui/tasting` — expect FAIL.
- [ ] **Step 3: Implement** the three files (semantics labels on dots and stars like the mockup's `aria-label`s, touch targets ≥ 44 px).
- [ ] **Step 4: Run** — expect PASS.
- [ ] **Step 5: Commit** `feat: add tasting sheet with live advice`.

### Task 6: Tasting on shot result, shot done and History detail

**Files:**
- Modify: `lib/ui/shot/shot_result_view.dart`, `lib/ui/shot/shot_screen.dart`, `lib/ui/history/saved_shot_screen.dart`, `lib/main.dart` (provide `TastingRepository`)
- Create: `lib/ui/shot/shot_done_cubit.dart` (+ `shot_done_state.dart` as `part`)
- Test: `test/ui/shot/shot_result_view_test.dart`, `test/ui/shot/shot_done_cubit_test.dart`, `test/ui/shot/save_shot_button_test.dart`, `test/ui/history/saved_shot_screen_test.dart`

**Interfaces:**
- Consumes: Tasks 1–5; `NextShotAdviceCubit.refresh()` from Task 7 is called later — in this task, accept an optional `VoidCallback? onChanged` instead so this task does not depend on Task 7.
- Produces:
  - `ShotResultView` gains `Tasting? tasting`, `ShotContext shotContext`, `VoidCallback? onEditTasting`. Between `MetricGrid` and graph: when `tasting == null` a dashed card "How did it taste?" / "Rate it to get a tip for your next shot." with `OutlinedButton` "Add tasting"; else a "Tasting" card (Balance, Body, Overall stars, Notes chips, "Edit" button) plus `AdviceCard(label: 'After this shot', …)` when `advice.showOnHome`.
  - `ShotDoneCubit(ShotRepository shots, TastingRepository tastings, {VoidCallback? onChanged})` with state `ShotDoneState { RecordedShot? saved; Tasting? tasting; }`; `Future<RecordedShot> ensureSaved(RecordedShot Function() build)` (saves once, returns the same shot on later calls); `Future<void> saveTasting(Tasting t)`; `void reset()`. Provided by `ShotScreen` with `BlocProvider` (scoped to the `/shot` route) and reset when `ShotGraphCubit` restarts (the "New shot" button).
  - `SaveShotButton` uses `ShotDoneCubit.ensureSaved`; its "Saved" check comes from `state.saved != null`.
  - `TastingRepository` provided in `main()` as `Provider<TastingRepository>.value(DriftTastingRepository(db))`.

- [ ] **Step 1: Write failing tests.**
  - `shot_done_cubit_test`: `ensureSaved saves once` (two calls → one shot in `InMemoryShotRepository`, same id); `saveTasting before ensureSaved throws StateError`; `saveTasting stores tasting for the saved shot id`; widget test in `shot_screen_test`: tapping "Add tasting" then "Save tasting" on an unsaved shot leaves one shot and one tasting in the fakes; `reset clears saved and tasting`; `onChanged called after save and saveTasting`.
  - `shot_result_view_test`: no tasting → finds `'Add tasting'`; with tasting balance -1/body 0/rating 3 and `ShotContext(36.0, 3C)` → finds `'Slightly sour'`, `'After this shot'`, `'Grind 3B (was 3C)'`; rating 5 → no `'After this shot'`.
  - `save_shot_button_test`: existing tests still pass with the cubit provided.
  - `saved_shot_screen_test`: shot with tasting shows `'Edit'`; after saving the sheet with a changed rating the view shows the new rating (repository updated, screen reloaded); share JSON includes `tasting`.
- [ ] **Step 2: Run** `fvm flutter test test/ui/shot test/ui/history` — expect FAIL.
- [ ] **Step 3: Implement.** Shot-done "Add tasting": `final shot = await cubit.ensureSaved(build)`, then `showTastingSheet(shotId: shot.id, …)`, then `cubit.saveTasting`. `SavedShotScreen` becomes a `StatefulWidget` that reloads after the sheet saves; it loads the tasting with the shot. Build `ShotContext` from `snapshot.summary.finalWeight` and `GrindSetting.parse(grinder.settingType, grindSetting)` (null when grinder or text missing or unparsable).
- [ ] **Step 4: Run** — expect PASS; full `fvm flutter test` green.
- [ ] **Step 5: Commit** `feat: add and edit tastings on shots`.

### Task 7: Home next-shot advice

**Files:**
- Create: `lib/ui/home/next_shot_advice_cubit.dart` (+ `next_shot_advice_state.dart` as `part`), `lib/ui/home/next_shot_advice_card.dart`
- Modify: `lib/ui/home/home.dart`, `lib/main.dart`, `lib/ui/shot/shot_screen.dart` and `lib/ui/history/saved_shot_screen.dart` (pass `onChanged`/call `refresh()` after save, tasting save, delete), `CLAUDE.md`
- Test: `test/ui/home/next_shot_advice_cubit_test.dart`, `test/ui/home/home_test.dart`

**Interfaces:**
- Consumes: `ShotRepository.latestFor` (Task 4), `TastingRepository` (Task 1), `nextShotAdvice` (Task 2), `AdviceCard`/`adviceCopy` (Task 5), `BeansCubit`, `GrindersCubit` (selected ids, `selectedGrinder.settingType`).
- Produces:
  - `NextShotAdviceCubit(ShotRepository shots, TastingRepository tastings, BeansCubit beans, GrindersCubit grinders)` — listens to both cubits' streams, reloads only when `(selectedBeanId, selectedGrinderId)` changes; `Future<void> refresh()`. Uses a generation counter like `GrindersCubit._gen` so a stale load is dropped.
  - State `NextShotAdviceState { NextShotAdvice? advice; DateTime? shotRecordedAt; int? rating; }` — `advice` is null unless the newest shot of the pair has a tasting and `advice.showOnHome`.
  - `NextShotAdviceCard` — `BlocBuilder`; `SizedBox.shrink()` when `advice == null`; else `AdviceCard(label: 'Next shot', advice: …, footer: 'From your ${formatTime(at)} shot · $rating of 5 stars')` (omit the star part when rating null). Placed in `HomeScreen` between the setup card and "Start shot", 16 px gaps.

- [ ] **Step 1: Write failing tests** (`InMemoryShotRepository`, `InMemoryTastingRepository`, real `BeansCubit`/`GrindersCubit` with the existing fakes in `test/support/`):
  - `shows advice from newest shot of selected pair` (sour tasting, 3C → `ChangeGrind(3C → 3B)`).
  - `no advice when newest shot of the pair has no tasting` even though an older one does.
  - `ignores newer shots of other pairs`.
  - `no advice for 5-star shot`.
  - `switching bean reloads for the new pair`.
  - **Review Focus 5:** select bean A then immediately bean B (A's load delayed via a `Completer`-gated fake) → final state is B's advice.
  - **Review Focus 4:** `refresh after deleting the shot clears advice`.
  - **Review Focus 2:** shot grind text `'3C'` with selected grinder now `numeric` → `ChangeYield`, no exception.
  - `home_test`: card text `'Grind 3B (was 3C)'` and `'From your 08:42 shot · 3 of 5 stars'` visible when advice; no `'Next shot'` text when none.
- [ ] **Step 2: Run** `fvm flutter test test/ui/home` — expect FAIL.
- [ ] **Step 3: Implement** cubit, card, Home placement; construct the cubit in `main()` after `grindersCubit`, call `refresh()` once at start, provide with `BlocProvider.value`; wire `onChanged: adviceCubit.refresh` into `ShotDoneCubit` and call it after tasting save and delete in `SavedShotScreen`.
- [ ] **Step 4: Update `CLAUDE.md`**: add `lib/domain/tasting/` (Tasting, FlavourNote, TastingRepository, `nextShotAdvice` as the single place for advice rules), the `Tastings` table and schema v2, `ShotDoneCubit`, `NextShotAdviceCubit` and the Home advice card. Add "tastings with next-shot advice" to the "What this is" summary.
- [ ] **Step 5: Run** `fvm flutter analyze` and `fvm flutter test` — expect clean / all PASS.
- [ ] **Step 6: Manual check** with `fvm flutter run --dart-define USE_MOCK_SCALE=true --dart-define USE_MOCK_PRESSURE=true`: pull a shot, add a sour tasting, return Home → card shows "Grind … (was …)"; pull another shot without tasting → card gone.
- [ ] **Step 7: Commit** `feat: show next-shot advice on home`.
