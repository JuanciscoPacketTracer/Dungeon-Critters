# Dungeon Critters Dex (GitHub Pages)

This repository now includes a static **Dungeon Critters Dex** site for GitHub Pages.

## Pages setup

1. Go to **Settings → Pages**.
2. Set **Source** to `Deploy from a branch`.
3. Select branch `main` and folder `/ (root)`.
4. Save.

The site URL is:

- `https://juanciscopackettracer.github.io/dungeon-critters/`

## Data source (no manual duplication)

The dex reads directly from existing repository data files:

- Critters: `Data/Studio/pokemon/*.json`
- Types / interactions: `Data/Studio/types/*.json`
- Triple type config: `scripts/00000 Plugins/00002 DMC_TripleTypes/00000 Config.rb`
- Sprites: `graphics/pokedex/pokefront/*.(gif|png)`

## Updating dex content

To update the dex, edit the existing game data files above. No extra dex-specific data files are required.

- Add/update critters in `Data/Studio/pokemon`
- Add/update type charts in `Data/Studio/types`
- Update third-type mappings in `DMC_TripleTypes` config
- Add sprites in `graphics/pokedex/pokefront`

The Pages site reads those files at runtime, so once changes are pushed, the dex reflects them.

## Headless tests

Install the test dependency once with `bundle install`, then run the complete
headless suite from the repository root:

```bash
bundle exec ruby test/run.rb
```

The suite never loads `Game.rb`, starts the graphical game, or accesses local
save files. Client tests can use `DungeonCritters::Online::ControlledTransport`
to queue API responses and inspect versioned requests without network access.

## Cloud persistence

The [cloud persistence deliverable](docs/persistencia-nube-entregable.md)
describes the remote data model, requirements, evidence, and outstanding gaps.

## Develop and run with PSDK

Open this project in Pokémon Studio and run it with the installed PSDK. Online
account, cloud-save history, and leaderboard code lives in the project's
numbered `scripts` folders and is loaded by the normal PSDK project loader.
No standalone APK or packaged executable is required for development.

Remote features require these environment variables to be present in the
Pokémon Studio process before it starts:

- `DUNGEON_CRITTERS_API_URL`: HTTPS base URL for a compatible API deployment.
- `DUNGEON_CRITTERS_CA_FILE`: path to a readable PEM CA bundle used to verify
  the HTTPS server certificate.
- `DUNGEON_CRITTERS_COMPATIBILITY_ID`: build identifier that exactly matches
  the server's configured game, PSDK, and compatibility versions.

Set these values in the local development environment or launch Pokémon Studio
from a shell that already has them. Do not put credentials, tokens, database
URLs, or private keys in the repository. The account session is stored locally
using Windows DPAPI. If the required client settings are absent, online
account and cloud operations remain unavailable; local play and local saves
continue to work.

The opaque-save API is a separate, opt-in server feature. Before remote cloud
saves can work, the deployment must have the additive
`server/db/20261208_opaque_saves.sql` migration applied and the server must be
configured with `DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED=true` and matching build
version variables. This repository change does not apply the migration or
deploy the server. Do not assume an existing deployment supports these routes.
