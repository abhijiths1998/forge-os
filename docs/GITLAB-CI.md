# Builds on GitLab

https://gitlab.com/abhivarma362/forge-os builds with `.gitlab-ci.yml` and the
files in `.gitlab/ci/`.

| Build | Starts | Result |
|---|---|---|
| `release` | a tag like `build-2.0.2` (`build-2.1-early`; `+2` and up for another try), or by hand | the job's artifacts: `dist/` and `build.json.sigstore`, kept two weeks |
| `etch` | by hand | the job's artifacts |
| `etch-publish` | a push to `master` that changes Etch, or by hand | a GitLab release, `etch-v<version>-build.<n>` |
| `iso` | by hand | Deploy > Package registry, `iso` (too big for artifacts) |
| `etch-models` | by hand | Deploy > Package registry, `etch-models` |

By hand: Build > Pipelines > New pipeline, pick the branch and `BUILD`.

The free plan has 400 minutes a month. The medium Linux machine uses two for
every minute it runs, the Windows machine one.

## What a release build proves

The job signs `build.json`, which holds the checksum of every package, with a
certificate that Sigstore gives to that one job. It holds none of Forge's keys.
Signing writes a public, permanent entry with the project's address and the
commit. To check a downloaded build:

    cosign verify-blob build.json --bundle build.json.sigstore \
      --certificate-oidc-issuer https://gitlab.com \
      --certificate-identity 'https://gitlab.com/abhivarma362/forge-os//.gitlab-ci.yml@refs/tags/build-2.0.2'

and in the certificate: `1.3.6.1.4.1.57264.1.11` is `gitlab-hosted` (not
somebody's own machine), and `.13` and `.19` are the commit.

## Not moved yet

- Publishing (`utils/publish.sh`, `docs/PUBLISHING.md`) takes its builds from
  GitHub only.
- Computers get their updates from GitHub, so a release build compares with the
  release published there (`FEED_REPO` in `.gitlab/ci/release.yml`).
- Etch downloads its speech models from GitHub.
