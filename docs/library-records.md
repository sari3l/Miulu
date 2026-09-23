# Library entities and optional sources

`LocalTrackRecord`, `LocalArtistRecord` and `LocalAlbumRecord` are durable entities.
They own stable UUIDs, shared display metadata and their artist/album relationships.
Artist and album favorites live on their entities; song favorites and saved-library
membership come from `PlaylistEntry.record`. Lifetime play counts live on the song
entity. Recently played entries keep their own aggregated listen count.

Each entity has zero or more confirmed provider references. Song references contain
only provider/catalog/playback/lyrics IDs, media type and duration; artist and album
references contain provider IDs. Missing mappings are valid and never represented
by invented provider IDs. Matching retains version labels, requires recording
evidence for artist aliases and does not merge album editions on title alone.

`CatalogSearchImporter` persists one entity and known references, returning a
transient `Track` projection. Artist and album projections are transient too.
Browsing and unplayed queue entries do not import provider models or whole artist
catalogues. A projection uses the entity UUID, so choosing another provider does
not change membership, favorites or play counts. Account playlist entries retain
the exact original endpoint separately for remote add/remove operations.

## Migration and cache eviction

The existing `elk-v2` store uses additive SwiftData schema migration. Library
preparation reconciles old identities, copies metadata, moves entries to entities,
and transfers count deltas with a per-legacy-track migration marker. It freezes
legacy recent-history counts before deleting old `Track`, `Artist` and `Album`
rows. Deleting a provider row nullifies its old relationship; it cannot cascade
into playlist membership. Migration is idempotent and does not replace entity IDs.
Local audio URLs and embedded lyrics are preserved on their local entities.

Provider objects are no longer a second persistent music library. Catalogue detail
and lyrics responses use a disposable memory cache (16 MiB of payloads, at most
128 responses, expiry and LRU eviction). Search has bounded expiring page caches
(24 searches, 48 collection pages, 24 suggestion responses). Learned collaboration
evidence is capped at 1,000 recordings and 4 MiB and is included in cache clearing.
Clearing caches never removes entities, mappings, favorites, counts or entries.

## Provider availability and priority

`CatalogSource` preserves arbitrary string IDs through Codable. An unregistered
source remains in saved mappings and can work again when its adapter returns.
`MusicSourceRegistry` accepts adapters and an enabled-source set; capabilities are
queried through protocols, so adding a source does not require database migration
or scanning the library. Disabled sources are excluded from catalogue and playback
requests. Stored identifiers are never reinterpreted as another source.

`CatalogSourcePriority.weights` in `MusicModels.swift` is the release-owned policy:
QQ 300, NetEase 200, Joox 100. Higher weights win among available candidates. These
weights are not user settings or stored in the database. The existing source menu
can prefer one source for the current playback; the next song uses release policy.

Playback tries known official endpoints, then discovers missing official sources
one at a time, then uses unlock endpoints. Each stage follows priority. It tries a
discovered endpoint before searching another provider, stops on success and saves
only confirmed recording mappings. A higher-priority missing mapping does not
block an already-known endpoint. A source-less song can discover an endpoint lazily.

Artist collaboration browsing pages one working mapped provider; other mappings
are fallbacks. Artwork does not search extra catalogues just to complete a mapping.
Explicit multi-source searches still query the sources chosen for that search.

## Validation

`script/check_entity_persistence.sh` writes a database using the frozen pre-change
models in `script/fixtures/library-v2`, opens it with production models, migrates,
clears all provider rows and reopens it in a new process. It verifies IDs, favorites,
counts, history, remote mutation IDs, zero-mapping entities and cache eviction.
`script/check_source_registry.sh` verifies optional adapters, capability routing,
disabling sources and unknown-source ID preservation. The existing identity,
favorites, search, playback, collaboration and recent-history probes also run.
