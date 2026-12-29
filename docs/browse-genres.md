# Browse by genre (Search tab)

Status: working, first pass (2026-10-29). Written down so it can be optimized later.

## What was done today

1. **Sidebar:** removed the `AetherLockup` logo/name from the top of `SidebarView` to match native Apple sidebars. The asset is still in the catalog, unused.
2. **Genre tiles:** with an empty query, the Search tab shows a grid of genre tiles (like Apple Music's "Browse Categories") instead of the empty-state message.
3. **Genre page:** tapping a tile pushes a grid of Tidal's playlists for that genre. Tapping a playlist lists its tracks, with the same download flow as an album (selection or whole playlist, duplicate check via `requestEnqueue`).

## How it works

| Piece | Where |
| --- | --- |
| Tiles, genre page, playlist page, `GenreCatalog` cache | `Aether/Harvester/BrowseCategoriesView.swift` |
| Routing (`GenreRoute`, `TidalPlaylist` destinations) | `Aether/Harvester/HarvesterSearchView.swift` |
| `searchPlaylists`, `playlistTracks` | `Packages/AetherKit/Sources/HiFiClient/HiFiClient.swift` |
| `TidalPlaylist` model | `Packages/AetherKit/Sources/HiFiClient/TidalModels.swift` |

- **Which genres:** the user's 10 most-used genres from `HarvesterStore.history` (grouped case-insensitively), then `BrowseCategories.curated` (18 names) minus duplicates.
- **Data source:** hifi-api `GET /search/?p=<genre>` returns Tidal playlists. Editorial ones (`type == "EDITORIAL"`) are sorted first. `GET /playlist/?id=<uuid>` returns the tracks.
- **Tile art:** cover of the first playlist for that genre, greyscaled, multiplied with a tint. The tint is picked from an 8-colour palette by a stable hash of the genre name (not `hashValue`, which changes per launch).

## Things learned

- hifi-api has **no genre or category endpoint**; `search` returns an empty `genres` array. Searching albums by genre name (`al=`) only matches titles containing the word, which is why the first attempt returned "Reggaeton Viejo" and similar. Playlists are the closest thing to curated genre content.
- **Tidal caps playlist pages at 100 items.** `limit=500` answers `400 Bad Request` and the track list stays empty. `playlistTracks` pages 100 at a time, up to 500 tracks.
- The app shows "hifi-api no responde" when nothing listens on `127.0.0.1:8000`. Start it from the hifi-api folder: `.venv/bin/python -m uvicorn main:app --host 127.0.0.1 --port 8000`.

## Optimization ideas

- **Request fan-out:** every visible tile fires its own `/search/?p=` on first appearance (up to 28). Throttle or limit concurrency, and fetch with a small `limit` for tiles (only the first cover is used) while the genre page asks for 50.
- **Cache is memory-only** (`GenreCatalog`, per launch). Persist playlists and covers to disk with a TTL so the tab opens instantly and works offline-ish.
- **Tile art quality:** the first search hit is not always representative (e.g. "Latin"). Options: pick by `popularity`, prefer playlists whose title equals the genre, or let the user pin a cover per genre.
- **Genre matching is text search:** "House" also returns "Beach House Essentials" and artist playlists. Rank by title match, or filter out `ARTIST`/`USER` types by default.
- **Curated list is hard-coded:** move it to Preferences so the user can add, remove and reorder genres; the personal part could also weight by recency, not only count.
- **No playlist artwork on tracks:** playlist tracks come with `album` refs, but `TrackTable` loads nothing extra. Fine for now; check it if covers are added to rows.
- **Pagination:** the genre page shows the first 50 playlists only; `totalNumberOfItems` (e.g. 113 for "house") is ignored.
- **Blend modes** (`multiply`, `plusLighter`) were checked only visually by the user, not tuned. They may look washed out on light mode or very bright covers.
- **Tests:** none yet for `BrowseCategories.genres(from:)` (grouping, ordering, dedupe against curated) or for `playlistTracks` paging (`rawCount == 100` stop condition).
- **Local server:** hifi-api was started manually in the background; nothing in the app starts it or surfaces a clearer "start the server" hint.
