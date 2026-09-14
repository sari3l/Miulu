# Playlist library and source mappings

The library uses `PlaylistEntry` membership in saved playlists and favorites.
Recently played, radio/mix queues and catalog caches do not confer membership.
Removing one entry leaves the song visible while another saved entry remains.

`LocalTrackRecord`, `LocalAlbumRecord` and `LocalArtistRecord` persist local UUIDs.
Their variants retain the original source and provider IDs. Playlist entries and
playback still reference provider `Track` models; the local records never replace
a provider ID with a display name or another service's ID.

Artwork is maintained on the local records. Artist portraits retain their
source and provider ID; missing portraits are fetched using an exact provider
identity match, never a name-only match. Linked variants share the persisted
portrait, and unsuccessful lookups are throttled for an hour.

Automatic recording matching requires exact normalized title, album and sorted
artist credits, plus positive durations within two seconds across all variants.
Version labels are retained. Multiple candidates, incomplete metadata and
same-source distinct IDs remain separate. Shared recordings provide evidence
for linking their album and artist variants. This deliberately does not infer
aliases, translated names or homonymous artists from names alone.

Library search and artist/album playback operate on the saved subset. Full album
navigation uses the provider snapshot; multiple sources offer a source choice.
The song menu can also play a chosen provider variant. Default playback retains
the earliest saved variant; no automatic cross-provider failover is introduced.

Play counts persist on provider tracks and are summed by local recording. The
existing once-per-playback-generation callback increments after playback starts;
pause/resume does not increment again. Existing tracks start at zero because
historical counts were not stored. Same-item seek/repeat is not a new generation.

Checks: `script/check_library_identity.sh` compiles the production SwiftData
models and aggregation code, exercises membership, cross-source linking,
version separation, source routes and counts, and reopens an on-disk store to
verify local UUID/count and artwork/provenance persistence. UI checks cover library search, artist
selection and the saved-album-to-full-album route.

Artist and album favorite flags persist independently on their local records;
merging records retains either favorite flag. Song favorites remain playlist
membership and are displayed across linked variants. Unfavoriting a recording
removes its variants from the local favorites playlist only.
