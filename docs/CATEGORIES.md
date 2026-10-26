# Category set (T-44)

| Name | Colour | Notes |
|---|---|---|
| Sen | `#8E2DE2` | unchanged |
| Złote Myśli | `#FFC83D` | gold, new |
| Mistyczne | `#FFFFFF` | white, new |
| Dziennik | `#E8D9A8` | paper; the old "Zapisy"/"Zapiski" renamed in place (same id) |
| Wdzięczność | `#36A547` | deep leaf green; existing row recoloured |

Defined once in `kCategorySet` (`lib/data/db/app_database.dart`).

## How it is applied

- Fresh install: `onCreate` seeds the set.
- Existing database: schema v2 -> v3 runs `applyCategorySet()`. It renames legacy names in place (entries keep their category), recolours, adds the missing ones, merges a legacy row into an already existing canonical one (entries moved first). Nothing with entries is ever deleted; custom categories are untouched; running it again changes nothing.
- Legacy import and backup restore: old names map to the new ones (`canonicalCategoryName`), set categories take the canonical colour.

## Applying it on the phone

Install the update and open the app once: the migration runs on open. No data is cleared. Back up first (Settings -> backup).

`docs/sample-categories-lucid-data.json` is the metadata backup (`lucid-data.json`) of a fresh database with exactly this set (no entries). Restoring it through Settings -> restore adds any missing categories by name; it does not recolour existing ones, which is what the migration is for.
