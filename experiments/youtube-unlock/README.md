# YouTube unlock probe

The native provider is integrated into Settings → 备用音源 as an opt-in experimental channel. See [the channel design and limitations](../../docs/UnlockChannels.md).

```sh
./script/check_youtube_unlock.sh          # deterministic fixtures, no network
./script/check_youtube_unlock.sh --live   # live anonymous resolve + muted AVPlayer + seek
```

The provider and probe were ported from `codex/youtube-unlock-prototype` at `0345244`. Synthetic fixtures do not establish working live playback. Signature/n transforms, PO Tokens and authenticated playback remain unsupported. The current network can return region restrictions or bot verification; YouTube stays disabled by default.
