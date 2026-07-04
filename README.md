# airstage — Fujitsu AIRSTAGE CLI

Control your Fujitsu **AIRSTAGE** (residential / "airstage light") air
conditioners from the terminal. It talks to the same cloud backend the AIRSTAGE
mobile app uses (`bke.euro.airstagelight.com` for EU, `bke.us.airstagelight.com`
for US), so anything you can do in the app — power, mode, fan, target
temperature — you can do here.

## How it works

The AIRSTAGE app authenticates against the AIRSTAGE cloud and controls units via
a small REST API:

| Action            | Request |
|-------------------|---------|
| Sign in           | `POST /apiv1/users/sign_in` → `{ accessToken, refreshToken, expiresIn }` |
| Refresh token     | `POST /apiv1/users/me/refresh_token` |
| List devices      | `GET  /apiv1/devices/all?limit=100` (Bearer token) |
| Change a setting  | `POST /apiv1/devices/{id}/set_parameters_request` |

Settings are exposed as Fujitsu's internal parameters (`iu_onoff`,
`iu_op_mode`, `iu_fan_spd`, `iu_set_tmp`, `iu_indoor_tmp`, …). This CLI maps
those to friendly values for you. Endpoints, request shapes, and parameter
encodings were derived from the open-source projects credited below.

The auth token bundle is stored at `~/.airstage/token.json` (mode `600`) and is
auto-refreshed with the stored refresh token when the access token expires.

## Build

Requires Elixir/OTP (built and tested with Elixir 1.16 / OTP 26).

```sh
mix deps.get
mix escript.build
```

This produces a self-contained `airstage` executable (the only dependency is
`jason`; HTTP/TLS use OTP built-ins, so there is nothing else to bundle).

Put it on your `PATH` if you like:

```sh
cp airstage /usr/local/bin/
```

## Usage

```sh
airstage login                 # prompts for email, password, country, region
airstage devices               # list your units
airstage status                # show current state
airstage on                    # turn on
airstage off                   # turn off
airstage mode cool             # auto | cool | dry | fan | heat
airstage temp 22.5             # target °C (16–30, 0.5 steps)
airstage fan quiet             # auto | quiet | low | medium | high
airstage set iu_economy 1      # set a raw parameter (advanced)
airstage logout
```

If you own more than one unit, target one with its name or id:

```sh
airstage status "Living Room"
airstage temp 21 -d "Bedroom"
```

### Non-interactive login

Credentials can come from flags or environment variables instead of prompts:

```sh
AIRSTAGE_EMAIL=you@example.com \
AIRSTAGE_PASSWORD=secret \
AIRSTAGE_COUNTRY=Italy \
AIRSTAGE_REGION=eu \
airstage login
```

## Notes

- Changes are applied **asynchronously** by the unit. After a `set`/`mode`/`temp`
  command, run `airstage status` to confirm the new state.
- The AIRSTAGE app uses Auth0 only for the web account/password-reset flow
  (`airstagelightprod.eu.auth0.com`). Device control itself goes through the
  `airstagelight.com` API above, which authenticates with your email/password.
- This is an unofficial tool, not affiliated with or endorsed by Fujitsu.

## Credits

API behaviour reverse-engineered by the community:

- [danielkaldheim/pyairstage](https://github.com/danielkaldheim/pyairstage) (MIT) — endpoints & parameter encodings
- [PatrickStankard/homebridge-fujitsu-airstage](https://github.com/PatrickStankard/homebridge-fujitsu-airstage) — region hostnames & request shapes
- [danielkaldheim/ha_airstage](https://github.com/danielkaldheim/ha_airstage) — Home Assistant integration
